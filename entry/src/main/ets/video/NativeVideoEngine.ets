import mpvBridge from 'libqwitter_player.so';
import { media } from '@kit.MediaKit';
import { audio } from '@kit.AudioKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { VideoRelayServer } from './VideoRelayServer';

const TAG = 'QyxVideoEngine';

function toAvPlaybackSpeed(speed: number): media.PlaybackSpeed {
  if (speed <= 0.6) return media.PlaybackSpeed.SPEED_FORWARD_0_50_X;
  if (speed <= 0.85) return media.PlaybackSpeed.SPEED_FORWARD_0_75_X;
  if (speed <= 1.12) return media.PlaybackSpeed.SPEED_FORWARD_1_00_X;
  if (speed <= 1.37) return media.PlaybackSpeed.SPEED_FORWARD_1_25_X;
  if (speed <= 1.62) return media.PlaybackSpeed.SPEED_FORWARD_1_50_X;
  if (speed <= 1.87) return media.PlaybackSpeed.SPEED_FORWARD_1_75_X;
  return media.PlaybackSpeed.SPEED_FORWARD_2_00_X;
}

/**
 * Fine-grained reactive playback state (@ObservedV2).
 * Only the slim VideoScrubBar observes position/duration, keeping the parent video player
 * and quality menu completely free of frequent rebuilds.
 */
@ObservedV2
export class VideoPlaybackState {
  @Trace started: boolean = false;
  @Trace playing: boolean = false;
  @Trace buffering: boolean = true;
  @Trace position: number = 0;
  @Trace duration: number = 0;
  @Trace muted: boolean = false;
  @Trace speed: number = 1.0;
  @Trace aspect: number = 16 / 9;
  @Trace height: number = 0;
  @Trace errorText: string = '';
  @Trace engineName: string = 'mpv';
}

/**
 * Native libmpv + OHCodec player controller with hot-swap URL loading
 * (zero XComponent/surface recreation on swipe or quality switch), race-safe async audio control,
 * automatic fallback callback (HLS -> MP4), and complete AVPlayer fallback parity.
 */
export class NativeVideoEngine {
  readonly state: VideoPlaybackState = new VideoPlaybackState();
  private readonly relay = VideoRelayServer.shared();
  private mpvId: number = 0;
  private avPlayer?: media.AVPlayer;
  private avStartSec: number = 0;
  private avStartedFired: boolean = false;
  private usingFallback: boolean = false;
  private surfaceId: string = '';
  private surfaceW: number = 0;
  private surfaceH: number = 0;
  private shaderCacheDir: string = '';
  private pollTimer: number = -1;
  private unstartedPollTicks: number = 0;
  private wantsPlay: boolean = true;
  private currentLoop: boolean = true;
  private foreground: boolean = true;
  private disposed: boolean = false;
  private lastUpstream: string = '';
  private lastResolution: string = '';
  private pendingUpstream: string = '';
  private pendingResolution: string = '';
  private pendingStart: number = 0;
  private loadSeq: number = 0;
  private avResetChain: Promise<void> = Promise.resolve();
  private onCompleteCallback?: () => void;
  private onStartedCallback?: () => void;
  private onErrorCallback?: () => boolean;

  isWantsPlay(): boolean {
    return this.wantsPlay;
  }

  configure(
    shaderCacheDir: string,
    onComplete?: () => void,
    onStarted?: () => void,
    onError?: () => boolean
  ): void {
    this.shaderCacheDir = shaderCacheDir;
    this.onCompleteCallback = onComplete;
    this.onStartedCallback = onStarted;
    this.onErrorCallback = onError;
  }

  attachSurface(surfaceId: string, width: number, height: number): void {
    const prevSurfaceId = this.surfaceId;
    this.surfaceId = surfaceId;
    const inW = Math.max(0, Math.round(width));
    const inH = Math.max(0, Math.round(height));
    // Preserve positive dimensions from an earlier onSizeChange rather than clobbering with 0 or hardcoded portrait.
    if (inW > 0 && inH > 0) {
      this.surfaceW = inW;
      this.surfaceH = inH;
    } else if (this.surfaceW <= 0 || this.surfaceH <= 0) {
      this.surfaceW = 1080;
      this.surfaceH = 1920;
    }

    // If XComponent recreated a new surface while an active player was bound to an old one, rebind/recreate.
    if (prevSurfaceId && prevSurfaceId !== surfaceId) {
      if (this.mpvId > 0) {
        const resumeUrl = this.lastUpstream;
        const resumeRes = this.lastResolution;
        const resumePos = this.state.position;
        mpvBridge.release(this.mpvId);
        this.mpvId = 0;
        if (resumeUrl) {
          this.playSource(resumeUrl, resumeRes, resumePos, this.currentLoop, this.wantsPlay).catch(() => {});
          return;
        }
      } else if (this.avPlayer) {
        try { this.avPlayer.surfaceId = surfaceId; } catch (_) {}
      }
    } else if (this.mpvId > 0 && this.surfaceW > 0 && this.surfaceH > 0) {
      mpvBridge.resize(this.mpvId, this.surfaceW, this.surfaceH);
    }

    if (this.pendingUpstream) {
      const urlStr = this.pendingUpstream;
      const res = this.pendingResolution;
      const start = this.pendingStart;
      this.pendingUpstream = '';
      // Always use live this.wantsPlay (never a stale captured autoplay flag).
      this.playSource(urlStr, res, start, this.currentLoop, this.wantsPlay).catch(() => {});
    }
  }

  detachSurface(surfaceId: string): void {
    if (surfaceId && this.surfaceId && this.surfaceId !== surfaceId) return;
    this.surfaceId = '';
    if (!this.disposed && this.lastUpstream) {
      // Stash active source so a recreated XComponent (layout/display rebuild) resumes cleanly instead of black screen.
      this.pendingUpstream = this.lastUpstream;
      this.pendingResolution = this.lastResolution;
      this.pendingStart = this.state.position;
      this.state.started = false;
      this.state.playing = false;
    }
    if (this.mpvId > 0) {
      // Release mpv BEFORE ArkUI destroys the underlying OHNativeWindow to prevent Vulkan surface UAF.
      mpvBridge.release(this.mpvId);
      this.mpvId = 0;
      this.stopPoll();
    }
    if (this.avPlayer) {
      const player = this.avPlayer;
      this.avResetChain = this.avResetChain.then(() => player.reset()).catch(() => {});
    }
  }

  resizeSurface(width: number, height: number): void {
    const nextW = Math.max(0, Math.round(width));
    const nextH = Math.max(0, Math.round(height));
    if (nextW <= 0 || nextH <= 0) return;
    if (nextW === this.surfaceW && nextH === this.surfaceH) return;
    this.surfaceW = nextW;
    this.surfaceH = nextH;
    if (this.mpvId > 0) {
      mpvBridge.resize(this.mpvId, this.surfaceW, this.surfaceH);
    }
  }

  async playSource(
    upstreamUrl: string,
    preferredResolution: string = '',
    startSec: number = 0,
    loop: boolean = true,
    autoplay: boolean = true
  ): Promise<void> {
    if (this.disposed || !upstreamUrl) return;
    this.lastUpstream = upstreamUrl;
    this.lastResolution = preferredResolution;
    this.currentLoop = loop;
    this.wantsPlay = autoplay;
    this.unstartedPollTicks = 0;
    this.avStartedFired = false;
    this.state.started = false;
    this.state.playing = false;
    this.state.buffering = true;
    this.state.errorText = '';
    this.state.position = Math.max(0, startSec);
    this.state.duration = 0;

    if (!this.surfaceId) {
      this.pendingUpstream = upstreamUrl;
      this.pendingResolution = preferredResolution;
      this.pendingStart = startSec;
      return;
    }

    const seq = ++this.loadSeq;
    let localUrl = '';
    try {
      localUrl = await this.relay.localUrlFor(upstreamUrl, preferredResolution);
    } catch (_) {
      localUrl = '';
    }
    if (this.disposed || seq !== this.loadSeq || !this.surfaceId) return;
    const playUrl = localUrl || upstreamUrl;
    // Compute play & mute AFTER await using live wantsPlay/foreground/muted so mid-await swipes never leak ghost audio!
    const shouldPlay = this.wantsPlay && this.foreground;
    const shouldMute = this.state.muted || !this.wantsPlay;

    if (!this.usingFallback) {
      if (this.mpvId > 0) {
        // Silence/set volume BEFORE loadfile so hot-swap never emits an unmuted burst!
        mpvBridge.setVolume(this.mpvId, shouldMute ? 0 : 100);
        mpvBridge.setSpeed(this.mpvId, this.state.speed);
        const ok = mpvBridge.load(this.mpvId, playUrl, shouldPlay, startSec, loop);
        if (ok) {
          this.schedulePoll();
          return;
        }
        mpvBridge.release(this.mpvId);
        this.mpvId = 0;
      }

      // Rely on C++ HwDecCodecsWhitelist() + vd-lavc-software-fallback=yes across all device types (incl. 2in1/TV).
      const created = mpvBridge.create(
        playUrl,
        this.surfaceId,
        shouldPlay,
        startSec,
        this.surfaceW,
        this.surfaceH,
        true,
        shouldMute,
        loop,
        this.shaderCacheDir
      );
      if (created > 0) {
        this.mpvId = created;
        this.state.engineName = 'mpv';
        hilog.info(0, TAG, 'libmpv started id=%{public}d pref=%{public}s play=%{public}d',
          created, preferredResolution || 'auto', shouldPlay ? 1 : 0);
        mpvBridge.setSpeed(this.mpvId, this.state.speed);
        this.schedulePoll();
        return;
      }
      hilog.warn(0, TAG, 'libmpv unavailable, falling back to reused AVPlayer');
      this.usingFallback = true;
    }

    await this.playViaAvPlayer(playUrl, startSec, loop, seq);
  }

  togglePlay(): void {
    this.setPlaying(!this.state.playing);
  }

  setPlaying(play: boolean): void {
    this.wantsPlay = play;
    const effectivePlay = play && this.foreground;
    this.state.playing = effectivePlay;
    if (this.mpvId > 0) {
      if (effectivePlay) {
        mpvBridge.setVolume(this.mpvId, this.state.muted ? 0 : 100);
        mpvBridge.setPlaying(this.mpvId, true);
        this.schedulePoll();
      } else {
        mpvBridge.setPlaying(this.mpvId, false);
        mpvBridge.setVolume(this.mpvId, 0);
      }
      return;
    }
    if (this.avPlayer) {
      if (effectivePlay) {
        try { this.avPlayer.setVolume(this.state.muted ? 0 : 1); } catch (_) {}
        this.avPlayer.play().catch(() => {});
      } else {
        this.avPlayer.pause().catch(() => {});
      }
    }
  }

  setMuted(muted: boolean): void {
    this.state.muted = muted;
    const shouldMute = muted || !this.wantsPlay;
    if (this.mpvId > 0) {
      mpvBridge.setVolume(this.mpvId, shouldMute ? 0 : 100);
      return;
    }
    if (this.avPlayer) {
      try { this.avPlayer.setVolume(shouldMute ? 0 : 1); } catch (_) {}
    }
  }

  setSpeed(speed: number): void {
    this.state.speed = speed;
    if (this.mpvId > 0) {
      mpvBridge.setSpeed(this.mpvId, speed);
      return;
    }
    if (this.avPlayer) {
      try { this.avPlayer.setSpeed(toAvPlaybackSpeed(speed)); } catch (_) {}
    }
  }

  seek(seconds: number): void {
    const clamped = Math.max(0, this.state.duration > 0 ? Math.min(seconds, this.state.duration) : seconds);
    this.state.position = clamped;
    if (this.mpvId > 0) {
      mpvBridge.seek(this.mpvId, clamped);
      if (this.foreground) this.schedulePoll();
      return;
    }
    if (this.avPlayer) {
      try { this.avPlayer.seek(Math.round(clamped * 1000)); } catch (_) {}
    }
  }

  /**
   * Immediately pauses decoding & disables video output on backgrounding.
   * On foreground resume, re-presents frame if paused so video never shows a black screen.
   */
  setForeground(active: boolean): void {
    if (this.foreground === active) return;
    this.foreground = active;
    if (this.mpvId > 0) {
      if (!active) {
        mpvBridge.setPlaying(this.mpvId, false);
        mpvBridge.setVolume(this.mpvId, 0);
        mpvBridge.setVideoOutput(this.mpvId, false);
        this.state.playing = false;
        this.stopPoll();
      } else {
        mpvBridge.setVideoOutput(this.mpvId, true);
        if (this.wantsPlay) {
          this.state.playing = true;
          mpvBridge.setVolume(this.mpvId, this.state.muted ? 0 : 100);
          mpvBridge.setPlaying(this.mpvId, true);
        } else if (this.state.started) {
          // Force mpv to decode & present the paused frame cleanly after vid=no -> vid=auto.
          mpvBridge.seek(this.mpvId, Math.max(0, this.state.position));
        }
        this.schedulePoll();
      }
      return;
    }
    if (this.avPlayer) {
      if (!active) {
        this.avPlayer.pause().catch(() => {});
        this.state.playing = false;
      } else if (this.wantsPlay) {
        this.state.playing = true;
        this.avPlayer.play().catch(() => {});
      }
    }
  }

  stop(): void {
    this.loadSeq++;
    this.stopPoll();
    this.usingFallback = false;
    this.pendingUpstream = '';
    this.lastUpstream = '';
    this.lastResolution = '';
    this.wantsPlay = false;
    this.unstartedPollTicks = 0;
    this.avStartedFired = false;
    this.state.playing = false;
    this.state.started = false;
    this.state.buffering = false;
    this.state.errorText = '';
    this.state.position = 0;
    this.state.duration = 0;
    if (this.mpvId > 0) {
      mpvBridge.release(this.mpvId);
      this.mpvId = 0;
    }
    if (this.avPlayer) {
      const player = this.avPlayer;
      this.avResetChain = this.avResetChain.then(() => player.reset()).catch(() => {});
    }
  }

  release(): void {
    this.disposed = true;
    this.stop();
    this.surfaceId = '';
    if (this.avPlayer) {
      const p = this.avPlayer;
      this.avPlayer = undefined;
      p.release().catch(() => {});
    }
  }

  private schedulePoll(): void {
    this.stopPoll();
    if (this.disposed || this.mpvId <= 0 || !this.foreground) return;
    let delay = 160;
    if (!this.state.started) {
      // Start ultra-responsive at 25ms for fast first-frame reveal, then back off so standby burns ~0 CPU.
      delay = this.unstartedPollTicks < 40 ? 25 : (this.unstartedPollTicks < 75 ? 160 : 400);
    }
    this.pollTimer = setTimeout(() => this.pollMpv(), delay);
  }

  private stopPoll(): void {
    if (this.pollTimer >= 0) {
      clearTimeout(this.pollTimer);
      this.pollTimer = -1;
    }
  }

  private handlePlaybackError(reason: string): void {
    this.stopPoll();
    if (this.onErrorCallback && this.onErrorCallback()) {
      // Deck switched to the next fallback candidate (e.g. HLS -> MP4).
      return;
    }
    this.state.buffering = false;
    this.state.playing = false;
    this.state.errorText = reason;
  }

  private pollMpv(): void {
    if (this.disposed || this.mpvId <= 0) return;
    const sample = mpvBridge.poll(this.mpvId);
    if (sample.error < 0) {
      hilog.warn(0, TAG, 'libmpv playback error %{public}d', sample.error);
      this.handlePlaybackError('视频加载失败，点击重试');
      return;
    }
    if (sample.height > 0) this.state.height = sample.height;
    if (sample.aspect > 0) this.state.aspect = sample.aspect;
    if (sample.duration > 0) this.state.duration = sample.duration;
    const wasStarted = this.state.started;
    if (sample.started) {
      this.unstartedPollTicks = 0;
      this.state.started = true;
      this.state.position = sample.position;
      this.state.buffering = sample.buffering;
      // Honor external OHAudio focus pause AND focus regain so subsequent unmute/quality switch stays synced.
      if (wasStarted && this.wantsPlay && sample.paused && !sample.buffering) {
        this.wantsPlay = false;
      } else if (wasStarted && !this.wantsPlay && !sample.paused && this.foreground) {
        this.wantsPlay = true;
      }
      this.state.playing = !sample.paused;
      if (!wasStarted) {
        this.onStartedCallback?.();
      }
      // Standby/paused engine already decoded frame 0 — drop to a gentle 1500ms drain tick so
      // mpv's event queue never overflows during long pauses while burning ~0 CPU.
      if (!this.wantsPlay && sample.paused) {
        this.stopPoll();
        if (!this.disposed && this.mpvId > 0 && this.foreground) {
          this.pollTimer = setTimeout(() => this.pollMpv(), 1500);
        }
        return;
      }
    } else {
      this.unstartedPollTicks++;
    }
    if (sample.completed && !this.currentLoop) {
      this.state.playing = false;
      this.onCompleteCallback?.();
      return;
    }
    this.schedulePoll();
  }

  private async playViaAvPlayer(urlStr: string, startSec: number, _loop: boolean, seq: number): Promise<void> {
    this.state.engineName = 'avplayer';
    this.avStartSec = Math.max(0, startSec);
    try {
      if (!this.avPlayer) {
        const player = await media.createAVPlayer();
        if (this.disposed || seq !== this.loadSeq || !this.surfaceId) {
          player.release().catch(() => {});
          return;
        }
        player.on('stateChange', (state: string) => {
          if (this.disposed) return;
          if (state === 'initialized') {
            if (!this.surfaceId) return;
            player.surfaceId = this.surfaceId;
            player.videoScaleType = media.VideoScaleType.VIDEO_SCALE_TYPE_SCALED_ASPECT;
            player.prepare().catch(() => {});
          } else if (state === 'prepared') {
            player.videoScaleType = media.VideoScaleType.VIDEO_SCALE_TYPE_SCALED_ASPECT;
            this.state.duration = player.duration > 0 ? player.duration / 1000 : 0;
            player.loop = this.currentLoop;
            const shouldMute = this.state.muted || !this.wantsPlay;
            try { player.setVolume(shouldMute ? 0 : 1); } catch (_) {}
            try { player.setSpeed(toAvPlaybackSpeed(this.state.speed)); } catch (_) {}
            if (this.avStartSec > 0) {
              try { player.seek(Math.round(this.avStartSec * 1000)); } catch (_) {}
            }
            if (this.foreground && this.wantsPlay) {
              player.play().catch(() => {});
            } else {
              this.state.started = true;
              this.state.buffering = false;
              if (!this.avStartedFired) {
                this.avStartedFired = true;
                this.onStartedCallback?.();
              }
            }
          } else if (state === 'playing') {
            this.state.started = true;
            this.state.playing = true;
            this.state.buffering = false;
            if (!this.avStartedFired) {
              this.avStartedFired = true;
              this.onStartedCallback?.();
            }
          } else if (state === 'paused') {
            this.state.playing = false;
          } else if (state === 'completed') {
            this.state.playing = false;
            this.onCompleteCallback?.();
          }
        });
        player.on('timeUpdate', (ms: number) => {
          if (!this.disposed && ms >= 0) this.state.position = ms / 1000;
        });
        player.on('audioInterrupt', (info: audio.InterruptEvent) => {
          if (this.disposed) return;
          if (info.forceType === audio.InterruptForceType.INTERRUPT_FORCE &&
              (info.hintType === audio.InterruptHint.INTERRUPT_HINT_PAUSE ||
               info.hintType === audio.InterruptHint.INTERRUPT_HINT_STOP)) {
            this.wantsPlay = false;
            this.state.playing = false;
            player.pause().catch(() => {});
          }
        });
        player.on('error', () => {
          if (this.disposed) return;
          this.handlePlaybackError('视频加载失败，点击重试');
        });
        this.avPlayer = player;
      } else {
        const existingPlayer = this.avPlayer;
        this.avResetChain = this.avResetChain.then(() => existingPlayer.reset()).catch(() => {});
        await this.avResetChain;
        if (this.disposed || seq !== this.loadSeq || !this.surfaceId) return;
      }
      this.avPlayer.url = urlStr;
    } catch (err) {
      hilog.error(0, TAG, 'AVPlayer fallback failed: %{public}s', String(err));
      this.handlePlaybackError('视频播放失败');
    }
  }
}
