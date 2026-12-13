#include "third_party/mpv/client.h"

#include <dlfcn.h>
#include <hilog/log.h>
#include <multimedia/player_framework/native_avcapability.h>
#include <multimedia/player_framework/native_avcodec_base.h>
#include <napi/native_api.h>

#include <algorithm>
#include <cmath>
#include <condition_variable>
#include <cstring>
#include <deque>
#include <map>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

namespace {
constexpr unsigned int kLogDomain = 0;
constexpr const char* kLogTag = "QyxMpv";

struct MpvApi {
    decltype(&mpv_create) create = nullptr;
    decltype(&mpv_initialize) initialize = nullptr;
    decltype(&mpv_terminate_destroy) terminate = nullptr;
    decltype(&mpv_set_option_string) option = nullptr;
    decltype(&mpv_set_property) setPropertySync = nullptr;
    decltype(&mpv_set_property_async) property = nullptr;
    decltype(&mpv_command) commandSync = nullptr;
    decltype(&mpv_command_async) command = nullptr;
    decltype(&mpv_wait_event) wait = nullptr;
    decltype(&mpv_observe_property) observe = nullptr;
    decltype(&mpv_request_log_messages) requestLogs = nullptr;
    decltype(&mpv_error_string) error = nullptr;

    bool Load()
    {
        if (!dlopen("libqwitter_mpv_shim.so", RTLD_NOW | RTLD_GLOBAL)) {
            OH_LOG_Print(LOG_APP, LOG_WARN, kLogDomain, kLogTag, "Optional OHCodec shim not loaded: %{public}s", dlerror());
        }
        void* library = dlopen("libqwitter_mpv.so", RTLD_NOW | RTLD_LOCAL);
        if (!library) {
            OH_LOG_Print(LOG_APP, LOG_ERROR, kLogDomain, kLogTag, "MPV load: %{public}s", dlerror());
            return false;
        }
        return Symbol(library, create, "mpv_create") &&
            Symbol(library, initialize, "mpv_initialize") &&
            Symbol(library, terminate, "mpv_terminate_destroy") &&
            Symbol(library, option, "mpv_set_option_string") &&
            Symbol(library, setPropertySync, "mpv_set_property") &&
            Symbol(library, property, "mpv_set_property_async") &&
            Symbol(library, commandSync, "mpv_command") &&
            Symbol(library, command, "mpv_command_async") &&
            Symbol(library, wait, "mpv_wait_event") &&
            Symbol(library, observe, "mpv_observe_property") &&
            Symbol(library, requestLogs, "mpv_request_log_messages") &&
            Symbol(library, error, "mpv_error_string");
    }

    template<class T>
    bool Symbol(void* library, T& target, const char* name)
    {
        target = reinterpret_cast<T>(dlsym(library, name));
        return target != nullptr;
    }
};

MpvApi mpv;

// Single serial background teardown queue prevents unbounded detached threads and OHCodec decoder exhaustion.
class RetireQueue {
public:
    void Enqueue(mpv_handle* handle)
    {
        if (!handle) {
            return;
        }
        std::lock_guard<std::mutex> lock(mu_);
        if (!started_) {
            started_ = true;
            std::thread([this] { WorkerLoop(); }).detach();
        }
        queue_.push_back(handle);
        cv_.notify_one();
    }

private:
    void WorkerLoop()
    {
        for (;;) {
            mpv_handle* handle = nullptr;
            {
                std::unique_lock<std::mutex> lock(mu_);
                cv_.wait(lock, [this] { return !queue_.empty(); });
                handle = queue_.front();
                queue_.pop_front();
            }
            if (handle) {
                mpv.terminate(handle);
            }
        }
    }

    std::mutex mu_;
    std::condition_variable cv_;
    std::deque<mpv_handle*> queue_;
    bool started_ = false;
};

RetireQueue& GetRetireQueue()
{
    static auto* queue = new RetireQueue();
    return *queue;
}

struct Player {
    mpv_handle* handle = nullptr;
    double position = 0;
    double duration = 0;
    int64_t droppedFrames = 0;
    int64_t decoderDroppedFrames = 0;
    bool started = false;
    bool paused = false;
    bool buffering = false;
    bool completed = false;
    int error = 0;
    int64_t height = 0;
    int64_t width = 0;
    int64_t displayHeight = 0;
    bool hdrOutput = false;
    uint64_t loadGeneration = 1;
    bool loadReplyPending = true;
    int64_t expectedEntryId = -1;
    bool awaitingStart = true;
    int64_t activeEntryId = -1;
    uint64_t pauseSeq = 0;
    uint64_t pendingPauseSeq = 0;
};

std::mutex playersMutex;
std::map<int32_t, Player> players;
int32_t nextPlayer = 0;

napi_value Number(napi_env env, double value)
{
    napi_value result;
    napi_create_double(env, value, &result);
    return result;
}

napi_value Boolean(napi_env env, bool value)
{
    napi_value result;
    napi_get_boolean(env, value, &result);
    return result;
}

std::string String(napi_env env, napi_value value)
{
    size_t length = 0;
    if (napi_get_value_string_utf8(env, value, nullptr, 0, &length) != napi_ok || length > 4096) {
        return {};
    }
    std::vector<char> data(length + 1);
    napi_get_value_string_utf8(env, value, data.data(), data.size(), &length);
    return std::string(data.data(), length);
}

int32_t Int(napi_env env, napi_value value)
{
    int32_t number = 0;
    napi_get_value_int32(env, value, &number);
    return number;
}

// Synchronously silence audio, pause playback, and detach VO from OHNativeWindow before enqueuing
// mpv_terminate_destroy onto the serial background worker queue so ArkUI XComponent.onDestroy never
// races with Vulkan presentation or leaks a post-close audio tail.
void Retire(mpv_handle* handle, bool initialized = true)
{
    if (!handle) {
        return;
    }
    if (!initialized) {
        GetRetireQueue().Enqueue(handle);
        return;
    }
    int pauseFlag = 1;
    mpv.setPropertySync(handle, "pause", MPV_FORMAT_FLAG, &pauseFlag);
    double zeroVol = 0.0;
    mpv.setPropertySync(handle, "volume", MPV_FORMAT_DOUBLE, &zeroVol);
    const char* vidNo = "no";
    mpv.setPropertySync(handle, "vid", MPV_FORMAT_STRING, &vidNo);
    const char* voNull = "null";
    mpv.setPropertySync(handle, "vo", MPV_FORMAT_STRING, &voNull);
    const char* stopCmd[] = {"stop", nullptr};
    mpv.commandSync(handle, stopCmd);
    GetRetireQueue().Enqueue(handle);
}

bool IsPrivatePath(const std::string& path)
{
    return path.rfind("/data/storage/", 0) == 0 && path.find("/../") == std::string::npos;
}

bool IsAllowedVideoUrl(const std::string& url)
{
    return url.rfind("http://127.0.0.1:", 0) == 0 ||
        url.rfind("https://video.twimg.com/", 0) == 0 ||
        IsPrivatePath(url);
}

const char* HwDecCodecsWhitelist()
{
    static const std::string list = [] {
        const std::pair<const char*, const char*> codecs[] = {
            {OH_AVCODEC_MIMETYPE_VIDEO_AVC, "h264"},
            {OH_AVCODEC_MIMETYPE_VIDEO_HEVC, "hevc"},
            {OH_AVCODEC_MIMETYPE_VIDEO_VP8, "vp8"},
            {OH_AVCODEC_MIMETYPE_VIDEO_VP9, "vp9"},
            {OH_AVCODEC_MIMETYPE_VIDEO_AV1, "av1"}
        };
        std::string supported;
        for (const auto& [mime, name] : codecs) {
            if (mime && OH_AVCodec_GetCapabilityByCategory(mime, false, HARDWARE) != nullptr) {
                if (!supported.empty()) {
                    supported += ',';
                }
                supported += name;
            }
        }
        if (supported.empty()) {
            supported = "h264,hevc";
        }
        OH_LOG_Print(LOG_APP, LOG_INFO, kLogDomain, kLogTag, "Probed hwdec-codecs=%{public}s", supported.c_str());
        return supported;
    }();
    return list.c_str();
}

int64_t ExtractPlaylistEntryId(const mpv_event_command* cmd)
{
    if (!cmd || cmd->result.format != MPV_FORMAT_NODE_MAP || !cmd->result.u.list) {
        return -1;
    }
    const auto* list = cmd->result.u.list;
    for (int i = 0; i < list->num; ++i) {
        if (list->keys && list->keys[i] && std::strcmp(list->keys[i], "playlist_entry_id") == 0 &&
            list->values[i].format == MPV_FORMAT_INT64) {
            return list->values[i].u.int64;
        }
    }
    return -1;
}

void ReadProperty(Player& player, const mpv_event_property* property, uint64_t id)
{
    if (!property || !property->data) {
        return;
    }
    if (id == 1 && property->format == MPV_FORMAT_DOUBLE) {
        player.position = std::max(0.0, *static_cast<double*>(property->data));
    } else if (id == 2 && property->format == MPV_FORMAT_FLAG) {
        if (player.pendingPauseSeq == 0) {
            player.paused = *static_cast<int*>(property->data) != 0;
        }
    } else if (id == 3 && property->format == MPV_FORMAT_FLAG) {
        player.buffering = *static_cast<int*>(property->data) != 0;
    } else if (id == 4 && property->format == MPV_FORMAT_INT64) {
        player.droppedFrames = *static_cast<int64_t*>(property->data);
    } else if (id == 6 && property->format == MPV_FORMAT_INT64) {
        player.height = *static_cast<int64_t*>(property->data);
    } else if (id == 7 && property->format == MPV_FORMAT_INT64) {
        player.width = *static_cast<int64_t*>(property->data);
    } else if (id == 8 && property->format == MPV_FORMAT_INT64) {
        player.displayHeight = *static_cast<int64_t*>(property->data);
    } else if (id == 10 && property->format == MPV_FORMAT_STRING) {
        const char* transfer = *static_cast<char**>(property->data);
        player.hdrOutput = transfer && (std::string(transfer) == "pq" || std::string(transfer) == "hlg");
    } else if (id == 11 && property->format == MPV_FORMAT_INT64) {
        player.decoderDroppedFrames = *static_cast<int64_t*>(property->data);
    } else if (id == 15 && property->format == MPV_FORMAT_DOUBLE) {
        const double dur = *static_cast<double*>(property->data);
        if (std::isfinite(dur) && dur > 0) {
            player.duration = dur;
        }
    }
}

void Drain(Player& player)
{
    for (int count = 0; count < 512; ++count) {
        const auto* event = mpv.wait(player.handle, 0);
        if (!event || event->event_id == MPV_EVENT_NONE) {
            break;
        }
        if (event->event_id == MPV_EVENT_SHUTDOWN) {
            player.error = -1;
            break;
        }
        if (event->event_id == MPV_EVENT_SET_PROPERTY_REPLY) {
            if (event->reply_userdata != 0 && event->reply_userdata == player.pendingPauseSeq) {
                player.pendingPauseSeq = 0;
            }
            continue;
        }
        if (event->event_id == MPV_EVENT_COMMAND_REPLY) {
            if (event->reply_userdata == player.loadGeneration) {
                player.loadReplyPending = false;
                if (event->error < 0) {
                    OH_LOG_Print(LOG_APP, LOG_ERROR, kLogDomain, kLogTag, "loadfile error=%{public}d", event->error);
                    player.error = event->error;
                    player.awaitingStart = false;
                } else {
                    const int64_t entryId = ExtractPlaylistEntryId(static_cast<mpv_event_command*>(event->data));
                    if (entryId >= 0) {
                        player.expectedEntryId = entryId;
                        if (player.activeEntryId == entryId) {
                            player.awaitingStart = false;
                        }
                    }
                }
            }
            continue;
        }
        if (event->event_id == MPV_EVENT_START_FILE) {
            const auto* sf = static_cast<mpv_event_start_file*>(event->data);
            const int64_t entryId = sf ? sf->playlist_entry_id : -1;
            if (player.loadReplyPending) {
                // Record entryId in case START_FILE precedes COMMAND_REPLY on the same file,
                // but keep awaitingStart=true until COMMAND_REPLY confirms our latest loadGeneration.
                player.activeEntryId = entryId;
                continue;
            }
            if (player.expectedEntryId >= 0 && entryId >= 0 && entryId != player.expectedEntryId) {
                // Stale START_FILE from an earlier superseded loadfile.
                continue;
            }
            player.activeEntryId = entryId;
            player.awaitingStart = false;
            continue;
        }
        if (event->event_id == MPV_EVENT_LOG_MESSAGE) {
            const auto* log = static_cast<mpv_event_log_message*>(event->data);
            if (log && log->prefix && log->text) {
                OH_LOG_Print(LOG_APP, LOG_WARN, kLogDomain, kLogTag, "[%{public}s] %{public}s",
                    log->prefix, log->text);
            }
            continue;
        }
        if (event->event_id == MPV_EVENT_END_FILE) {
            const auto* end = static_cast<mpv_event_end_file*>(event->data);
            if (!end) {
                continue;
            }
            // Ignore stale end_file events from the previous video during hot-swap.
            if (player.awaitingStart || (player.activeEntryId >= 0 && end->playlist_entry_id != player.activeEntryId)) {
                continue;
            }
            OH_LOG_Print(LOG_APP, LOG_INFO, kLogDomain, kLogTag, "end_file reason=%{public}d err=%{public}d",
                static_cast<int>(end->reason), end->error);
            if (end->reason == MPV_END_FILE_REASON_EOF) {
                player.completed = true;
            } else if (end->reason == MPV_END_FILE_REASON_ERROR) {
                player.error = end->error < 0 ? end->error : -1;
            }
            continue;
        }
        if (player.awaitingStart) {
            // Still accept un-shadowed external pause changes while awaiting start; discard stale media props.
            if (event->event_id == MPV_EVENT_PROPERTY_CHANGE && event->reply_userdata == 2) {
                ReadProperty(player, static_cast<mpv_event_property*>(event->data), 2);
            }
            continue;
        }
        if (event->event_id == MPV_EVENT_PROPERTY_CHANGE) {
            ReadProperty(player, static_cast<mpv_event_property*>(event->data), event->reply_userdata);
        } else if (event->event_id == MPV_EVENT_PLAYBACK_RESTART) {
            player.started = true;
            player.buffering = false;
            OH_LOG_Print(LOG_APP, LOG_INFO, kLogDomain, kLogTag, "playback restarted duration=%{public}.2f", player.duration);
        }
    }
}

napi_value Create(napi_env env, napi_callback_info info)
{
    size_t count = 10;
    napi_value args[10];
    napi_get_cb_info(env, info, &count, args, nullptr, nullptr);
    if (count < 7) {
        return Number(env, 0);
    }
    const auto url = String(env, args[0]);
    const auto surface = String(env, args[1]);
    if (!IsAllowedVideoUrl(url) || surface.empty() ||
        surface.find_first_not_of("0123456789") != std::string::npos) {
        return Number(env, 0);
    }
    static const bool available = mpv.Load();
    if (!available) {
        return Number(env, 0);
    }

    bool playing = true;
    napi_get_value_bool(env, args[2], &playing);
    bool hardwareDecode = true;
    napi_get_value_bool(env, args[6], &hardwareDecode);
    bool muted = false;
    if (count >= 8) {
        napi_get_value_bool(env, args[7], &muted);
    }
    bool loop = true;
    if (count >= 9) {
        napi_get_value_bool(env, args[8], &loop);
    }
    const std::string shaderCacheDir = count >= 10 ? String(env, args[9]) : std::string();

    auto* handle = mpv.create();
    if (!handle) {
        return Number(env, 0);
    }

    // Tuned HarmonyOS Vulkan + OHCodec low-latency pipeline with bounded memory/readahead budget.
    const std::pair<const char*, const char*> options[] = {
        {"wid", surface.c_str()},
        {"vo", "gpu-next"},
        {"gpu-api", "vulkan"},
        {"gpu-context", "ohosvk"},
        {"target-colorspace-hint", "yes"},
        {"target-colorspace-hint-mode", "source"},
        {"ao", "ohaudio"},
        {"hwdec", hardwareDecode ? "ohcodec-copy" : "no"},
        {"vd-lavc-software-fallback", "yes"},
        {"hwdec-codecs", HwDecCodecsWhitelist()},
        {"video-sync", "audio"},
        {"framedrop", "vo"},
        {"scale", "bilinear"},
        {"cscale", "bilinear"},
        {"dscale", "bilinear"},
        {"dither", "no"},
        {"deband", "no"},
        {"correct-downscaling", "no"},
        {"linear-downscaling", "no"},
        {"sigmoid-upscaling", "no"},
        {"hdr-compute-peak", "no"},
        {"gpu-shader-cache", "yes"},
        {"vd-lavc-skiploopfilter", "nonref"},
        {"audio-buffer", "0.18"},
        {"demuxer-readahead-secs", "6"},
        {"demuxer-max-bytes", "12MiB"},
        {"demuxer-max-back-bytes", "4MiB"},
        {"demuxer-lavf-analyzeduration", "2.0"},
        {"demuxer-lavf-probesize", "2097152"},
        {"network-timeout", "12"},
        {"cache", "auto"},
        {"hr-seek", "yes"},
        {"hr-seek-demuxer-offset", "0"},
        {"keep-open", loop ? "yes" : "no"},
        {"loop-file", loop ? "inf" : "no"},
        {"pause", playing ? "no" : "yes"},
        {"aid", playing ? "auto" : "no"},
        {"mute", muted ? "yes" : "no"},
        {"idle", "yes"},
        {"config", "no"},
        {"load-scripts", "no"},
        {"ytdl", "no"},
        {"osc", "no"},
        {"input-default-bindings", "no"},
        {"input-vo-keyboard", "no"},
        {"audio-display", "no"},
        {"referrer", "https://x.com/"},
        {"volume", muted ? "0" : "100"}
    };
    for (const auto& [name, value] : options) {
        mpv.option(handle, name, value);
    }
    if (!shaderCacheDir.empty() && IsPrivatePath(shaderCacheDir)) {
        mpv.option(handle, "gpu-shader-cache-dir", shaderCacheDir.c_str());
    }
    double offset = 0;
    const bool hasOffset = napi_get_value_double(env, args[3], &offset) == napi_ok &&
        std::isfinite(offset) && offset > 0.05;
    const int width = Int(env, args[4]);
    const int height = Int(env, args[5]);
    if (width > 0 && height > 0) {
        const auto size = std::to_string(width) + "x" + std::to_string(height);
        mpv.option(handle, "ohos-surface-size", size.c_str());
    }
    if (mpv.initialize(handle) < 0) {
        OH_LOG_Print(LOG_APP, LOG_ERROR, kLogDomain, kLogTag, "mpv_initialize failed");
        Retire(handle, false);
        return Number(env, 0);
    }
    mpv.requestLogs(handle, "error");
    OH_LOG_Print(LOG_APP, LOG_INFO, kLogDomain, kLogTag, "mpv create surface=%{public}s size=%{public}dx%{public}d",
        surface.c_str(), width, height);

    mpv.observe(handle, 1, "time-pos", MPV_FORMAT_DOUBLE);
    mpv.observe(handle, 2, "pause", MPV_FORMAT_FLAG);
    mpv.observe(handle, 3, "paused-for-cache", MPV_FORMAT_FLAG);
    mpv.observe(handle, 4, "frame-drop-count", MPV_FORMAT_INT64);
    mpv.observe(handle, 6, "height", MPV_FORMAT_INT64);
    mpv.observe(handle, 7, "dwidth", MPV_FORMAT_INT64);
    mpv.observe(handle, 8, "dheight", MPV_FORMAT_INT64);
    mpv.observe(handle, 10, "video-out-params/gamma", MPV_FORMAT_STRING);
    mpv.observe(handle, 11, "decoder-frame-drop-count", MPV_FORMAT_INT64);
    mpv.observe(handle, 15, "duration", MPV_FORMAT_DOUBLE);

    int loadRc = -1;
    if (hasOffset) {
        // Pass start as a per-file loadfile option so global start never leaks into hot-swapped videos.
        const auto startOpt = "start=" + std::to_string(offset);
        const char* command[] = {"loadfile", url.c_str(), "replace", "-1", startOpt.c_str(), nullptr};
        loadRc = mpv.command(handle, 1, command);
    } else {
        const char* command[] = {"loadfile", url.c_str(), "replace", nullptr};
        loadRc = mpv.command(handle, 1, command);
    }
    if (loadRc < 0) {
        Retire(handle, true);
        return Number(env, 0);
    }
    std::lock_guard<std::mutex> lock(playersMutex);
    const int32_t id = ++nextPlayer;
    Player player;
    player.handle = handle;
    player.paused = !playing;
    player.position = hasOffset ? offset : 0.0;
    player.loadGeneration = 1;
    player.loadReplyPending = true;
    player.expectedEntryId = -1;
    player.awaitingStart = true;
    player.activeEntryId = -1;
    players.emplace(id, player);
    return Number(env, id);
}

// Hot-swap video URL on the existing mpv instance + Vulkan XComponent surface!
napi_value Load(napi_env env, napi_callback_info info)
{
    size_t count = 5;
    napi_value args[5];
    napi_get_cb_info(env, info, &count, args, nullptr, nullptr);
    if (count < 2) {
        return Boolean(env, false);
    }
    const int32_t id = Int(env, args[0]);
    const auto url = String(env, args[1]);
    if (!IsAllowedVideoUrl(url)) {
        return Boolean(env, false);
    }
    bool playing = true;
    if (count >= 3) {
        napi_get_value_bool(env, args[2], &playing);
    }
    double start = 0;
    if (count >= 4) {
        napi_get_value_double(env, args[3], &start);
    }
    bool loop = true;
    if (count >= 5) {
        napi_get_value_bool(env, args[4], &loop);
    }

    std::lock_guard<std::mutex> lock(playersMutex);
    const auto it = players.find(id);
    if (it == players.end()) {
        return Boolean(env, false);
    }

    auto& player = it->second;
    // Drain stale queued events from the previous video before resetting metrics and issuing loadfile.
    Drain(player);
    player.loadGeneration++;
    player.loadReplyPending = true;
    player.expectedEntryId = -1;
    player.position = std::max(0.0, std::isfinite(start) ? start : 0.0);
    player.duration = 0;
    player.width = 0;
    player.height = 0;
    player.displayHeight = 0;
    player.hdrOutput = false;
    player.droppedFrames = 0;
    player.decoderDroppedFrames = 0;
    player.started = false;
    player.completed = false;
    player.error = 0;
    player.paused = !playing;
    player.buffering = true;
    player.awaitingStart = true;
    player.activeEntryId = -1;

    const char* keepOpenVal = loop ? "yes" : "no";
    mpv.property(player.handle, 0, "keep-open", MPV_FORMAT_STRING, &keepOpenVal);
    const char* loopVal = loop ? "inf" : "no";
    mpv.property(player.handle, 0, "loop-file", MPV_FORMAT_STRING, &loopVal);
    // Keep standby hot-swaps detached from OHAudio (aid=no) until promoted to active playback!
    const char* aidVal = playing ? "auto" : "no";
    mpv.setPropertySync(player.handle, "aid", MPV_FORMAT_STRING, &aidVal);
    int pauseFlag = playing ? 0 : 1;
    const uint64_t pSeq = ++player.pauseSeq;
    player.pendingPauseSeq = pSeq;
    mpv.property(player.handle, pSeq, "pause", MPV_FORMAT_FLAG, &pauseFlag);

    if (std::isfinite(start) && start > 0.05) {
        const auto startOpt = "start=" + std::to_string(start);
        const char* cmd[] = {"loadfile", url.c_str(), "replace", "-1", startOpt.c_str(), nullptr};
        return Boolean(env, mpv.command(player.handle, player.loadGeneration, cmd) >= 0);
    }
    const char* cmd[] = {"loadfile", url.c_str(), "replace", "-1", "start=none", nullptr};
    return Boolean(env, mpv.command(player.handle, player.loadGeneration, cmd) >= 0);
}

napi_value Poll(napi_env env, napi_callback_info info)
{
    size_t count = 1;
    napi_value args[1];
    napi_value result;
    napi_create_object(env, &result);
    napi_get_cb_info(env, info, &count, args, nullptr, nullptr);
    std::lock_guard<std::mutex> lock(playersMutex);
    const auto it = players.find(count ? Int(env, args[0]) : 0);
    if (it == players.end()) {
        napi_set_named_property(env, result, "error", Number(env, -1));
        return result;
    }
    auto& player = it->second;
    Drain(player);
    napi_set_named_property(env, result, "position", Number(env, player.position));
    napi_set_named_property(env, result, "duration", Number(env, player.duration));
    napi_set_named_property(env, result, "started", Boolean(env, player.started));
    napi_set_named_property(env, result, "paused", Boolean(env, player.paused));
    napi_set_named_property(env, result, "buffering", Boolean(env, player.buffering));
    napi_set_named_property(env, result, "completed", Boolean(env, player.completed));
    napi_set_named_property(env, result, "droppedFrames", Number(env, player.droppedFrames));
    napi_set_named_property(env, result, "decoderDroppedFrames", Number(env, player.decoderDroppedFrames));
    napi_set_named_property(env, result, "height", Number(env, player.height));
    napi_set_named_property(env, result, "hdrOutput", Boolean(env, player.hdrOutput));
    const double aspect = player.displayHeight > 0 ? static_cast<double>(player.width) / player.displayHeight : 0;
    napi_set_named_property(env, result, "aspect", Number(env, aspect));
    napi_set_named_property(env, result, "error", Number(env, player.error));
    return result;
}

napi_value Playing(napi_env env, napi_callback_info info)
{
    size_t count = 2;
    napi_value args[2];
    napi_get_cb_info(env, info, &count, args, nullptr, nullptr);
    bool playing = false;
    if (count != 2 || napi_get_value_bool(env, args[1], &playing) != napi_ok) {
        return Boolean(env, false);
    }
    std::lock_guard<std::mutex> lock(playersMutex);
    const auto it = players.find(Int(env, args[0]));
    if (it == players.end()) {
        return Boolean(env, false);
    }
    Drain(it->second);
    it->second.paused = !playing;
    int pause = playing ? 0 : 1;
    if (!playing) {
        // Synchronously pause and detach OHAudio BEFORE any promoted standby slot acquires audio focus!
        it->second.pendingPauseSeq = 0;
        mpv.setPropertySync(it->second.handle, "pause", MPV_FORMAT_FLAG, &pause);
        double zeroVol = 0.0;
        mpv.setPropertySync(it->second.handle, "volume", MPV_FORMAT_DOUBLE, &zeroVol);
        const char* aidNo = "no";
        mpv.setPropertySync(it->second.handle, "aid", MPV_FORMAT_STRING, &aidNo);
        return Boolean(env, true);
    }
    const char* aidAuto = "auto";
    mpv.setPropertySync(it->second.handle, "aid", MPV_FORMAT_STRING, &aidAuto);
    const uint64_t pSeq = ++it->second.pauseSeq;
    it->second.pendingPauseSeq = pSeq;
    return Boolean(env, mpv.property(it->second.handle, pSeq, "pause", MPV_FORMAT_FLAG, &pause) >= 0);
}

napi_value SetVolume(napi_env env, napi_callback_info info)
{
    size_t count = 2;
    napi_value args[2];
    napi_get_cb_info(env, info, &count, args, nullptr, nullptr);
    double volume = 0;
    if (count != 2 || napi_get_value_double(env, args[1], &volume) != napi_ok ||
        !std::isfinite(volume) || volume < 0 || volume > 100) {
        return Boolean(env, false);
    }
    std::lock_guard<std::mutex> lock(playersMutex);
    const auto it = players.find(Int(env, args[0]));
    if (it == players.end()) {
        return Boolean(env, false);
    }
    Drain(it->second);
    int muteFlag = volume <= 0.01 ? 1 : 0;
    mpv.setPropertySync(it->second.handle, "mute", MPV_FORMAT_FLAG, &muteFlag);
    return Boolean(env, mpv.setPropertySync(it->second.handle, "volume", MPV_FORMAT_DOUBLE, &volume) >= 0);
}

napi_value SetSpeed(napi_env env, napi_callback_info info)
{
    size_t count = 2;
    napi_value args[2];
    napi_get_cb_info(env, info, &count, args, nullptr, nullptr);
    double speed = 0;
    if (count != 2 || napi_get_value_double(env, args[1], &speed) != napi_ok ||
        !std::isfinite(speed) || speed < 0.25 || speed > 3.0) {
        return Boolean(env, false);
    }
    std::lock_guard<std::mutex> lock(playersMutex);
    const auto it = players.find(Int(env, args[0]));
    if (it == players.end()) {
        return Boolean(env, false);
    }
    Drain(it->second);
    return Boolean(env, mpv.property(it->second.handle, 0, "speed", MPV_FORMAT_DOUBLE, &speed) >= 0);
}

napi_value Resize(napi_env env, napi_callback_info info)
{
    size_t count = 3;
    napi_value args[3];
    napi_get_cb_info(env, info, &count, args, nullptr, nullptr);
    if (count != 3) {
        return Boolean(env, false);
    }
    const int width = Int(env, args[1]);
    const int height = Int(env, args[2]);
    if (width <= 0 || height <= 0) {
        return Boolean(env, false);
    }
    std::lock_guard<std::mutex> lock(playersMutex);
    const auto it = players.find(Int(env, args[0]));
    if (it == players.end()) {
        return Boolean(env, false);
    }
    Drain(it->second);
    const auto size = std::to_string(width) + "x" + std::to_string(height);
    const char* value = size.c_str();
    return Boolean(env, mpv.property(it->second.handle, 0, "ohos-surface-size", MPV_FORMAT_STRING, &value) >= 0);
}

napi_value SetVideoOutput(napi_env env, napi_callback_info info)
{
    size_t count = 2;
    napi_value args[2];
    napi_get_cb_info(env, info, &count, args, nullptr, nullptr);
    bool enabled = true;
    if (count != 2 || napi_get_value_bool(env, args[1], &enabled) != napi_ok) {
        return Boolean(env, false);
    }
    std::lock_guard<std::mutex> lock(playersMutex);
    const auto it = players.find(Int(env, args[0]));
    if (it == players.end()) {
        return Boolean(env, false);
    }
    Drain(it->second);
    const char* value = enabled ? "auto" : "no";
    return Boolean(env, mpv.property(it->second.handle, 0, "vid", MPV_FORMAT_STRING, &value) >= 0);
}

napi_value Seek(napi_env env, napi_callback_info info)
{
    size_t count = 2;
    napi_value args[2];
    napi_get_cb_info(env, info, &count, args, nullptr, nullptr);
    double seconds = 0;
    if (count != 2 || napi_get_value_double(env, args[1], &seconds) != napi_ok ||
        !std::isfinite(seconds) || seconds < 0) {
        return Boolean(env, false);
    }
    std::lock_guard<std::mutex> lock(playersMutex);
    const auto it = players.find(Int(env, args[0]));
    if (it == players.end()) {
        return Boolean(env, false);
    }
    Drain(it->second);
    it->second.position = seconds;
    const auto target = std::to_string(seconds);
    const char* command[] = {"seek", target.c_str(), "absolute", nullptr};
    return Boolean(env, mpv.command(it->second.handle, 0, command) >= 0);
}

napi_value Release(napi_env env, napi_callback_info info)
{
    size_t count = 1;
    napi_value args[1];
    napi_get_cb_info(env, info, &count, args, nullptr, nullptr);
    mpv_handle* handleToRetire = nullptr;
    {
        std::lock_guard<std::mutex> lock(playersMutex);
        const auto it = players.find(count ? Int(env, args[0]) : 0);
        if (it != players.end()) {
            handleToRetire = it->second.handle;
            players.erase(it);
        }
    }
    if (handleToRetire) {
        Retire(handleToRetire, true);
    }
    return Boolean(env, true);
}

napi_value Register(napi_env env, napi_value exports)
{
    napi_property_descriptor bindings[] = {
        {"create", nullptr, Create, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"load", nullptr, Load, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"poll", nullptr, Poll, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setPlaying", nullptr, Playing, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setVolume", nullptr, SetVolume, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setSpeed", nullptr, SetSpeed, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"resize", nullptr, Resize, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setVideoOutput", nullptr, SetVideoOutput, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"seek", nullptr, Seek, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"release", nullptr, Release, nullptr, nullptr, nullptr, napi_default, nullptr}
    };
    napi_define_properties(env, exports, sizeof(bindings) / sizeof(*bindings), bindings);
    return exports;
}
} // namespace

static napi_module module = {
    1, 0, nullptr, Register, "qwitter_player", nullptr, {nullptr}
};

extern "C" __attribute__((constructor)) void RegisterQwitterPlayer()
{
    napi_module_register(&module);
}
