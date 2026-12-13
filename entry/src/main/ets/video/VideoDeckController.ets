import { hilog } from '@kit.PerformanceAnalysisKit';
import { PostData } from '../core/FeedModels';
import { extractBridgeProxyTarget, rewrapBridgeMediaUrl, unwrapBridgeMediaUrl } from '../data/BridgePreferences';
import { videoSourceOrder } from '../web/VideoQuality';
import { X_ORIGIN } from '../web/XPage';
import { NativeVideoEngine } from './NativeVideoEngine';
import { VideoPrefetcher } from './VideoPrefetcher';

const TAG = 'QyxVideoDeck';
const MAX_WATCHED_HISTORY = 50;
const AWAITING_SOURCES_TIMEOUT_MS = 10000;

/**
 * 2-slot ping-pong Shorts video deck controller backed by X's ImmersiveMedia recommendation stream.
 * - Active slot plays the tapped video immediately with automatic HLS -> MP4 fallback on error
 * - Standby slot pre-warms frame 0 muted & paused; never promotes an unready/source-less slot
 * - Tracks foreground state strictly so async callbacks never leak audio in background
 * - Caps playlist history with O(1) ID deduplication for unbounded-session memory safety
 */
@ObservedV2
export class VideoDeckController {
  readonly engines: NativeVideoEngine[] = [new NativeVideoEngine(), new NativeVideoEngine()];
  private readonly prefetcher: VideoPrefetcher;
  private onNeedSources?: (post: PostData) => void;
  private onNeedMoreRecommendations?: () => void;

  @Trace open: boolean = false;
  @Trace initialUrl: string = '';
  @Trace feedWebAllowed: boolean = false;
  @Trace activeSlot: number = 0;
  @Trace currentIndex: number = 0;
  @Trace standbyIndex: number = -1;
  @Trace totalCount: number = 0;
  @Trace currentPost: PostData | null = null;
  @Trace prevPost: PostData | null = null;
  @Trace nextPost: PostData | null = null;
  @Trace preferredResolution: string = 'auto';
  @Trace awaitingSources: boolean = false;
  @Trace loadingRecommendations: boolean = false;
  @Trace recommendationsExhausted: boolean = false;
  @Trace recommendationLabel: string = '';
  @Trace muted: boolean = false;
  @Trace speed: number = 1.0;

  playlist: PostData[] = [];
  private readonly playlistById: Map<string, PostData> = new Map();
  private readonly slotCandidates: string[][] = [[], []];
  private readonly slotCandidateIdx: number[] = [0, 0];
  private readonly slotPostIndex: number[] = [-1, -1];
  private foreground: boolean = true;
  private bridgeMode: boolean = false;
  private bridgeFallbackRewriter?: (url: string) => string;
  private awaitingSourcesTimer: number = -1;
  private feedWebDelayTimer: number = -1;
  private lastNeedMoreAt: number = 0;

  constructor(prefetcher: VideoPrefetcher) {
    this.prefetcher = prefetcher;
  }

  configure(
    shaderCacheDir: string,
    onNeedSources: (post: PostData) => void,
    onNeedMoreRecommendations?: () => void
  ): void {
    this.onNeedSources = onNeedSources;
    this.onNeedMoreRecommendations = onNeedMoreRecommendations;
    this.engines[0].configure(
      shaderCacheDir,
      undefined,
      () => this.handleSlotStarted(0),
      () => this.handleSlotError(0)
    );
    this.engines[1].configure(
      shaderCacheDir,
      undefined,
      () => this.handleSlotStarted(1),
      () => this.handleSlotError(1)
    );
  }

  setBridgeMode(active: boolean, fallbackRewriter?: (url: string) => string): void {
    this.bridgeMode = active;
    this.bridgeFallbackRewriter = active ? fallbackRewriter : undefined;
  }

  activeEngine(): NativeVideoEngine {
    return this.engines[this.activeSlot];
  }

  standbySlot(): number {
    return 1 - this.activeSlot;
  }

  standbyEngine(): NativeVideoEngine {
    return this.engines[this.standbySlot()];
  }

  postAt(index: number): PostData | null {
    return index >= 0 && index < this.playlist.length ? this.playlist[index] : null;
  }

  indexOfPost(postId: string): number {
    if (!postId) return -1;
    for (let i = 0; i < this.playlist.length; i++) {
      if (this.playlist[i].id === postId) return i;
    }
    return -1;
  }

  openRecommendedStream(post: PostData, resolutionPref: string, initialQueue: PostData[] = []): void {
    if (this.open) {
      this.engines[0].stop();
      this.engines[1].stop();
    }
    this.clearAwaitingSourcesTimer();
    this.clearFeedWebDelayTimer();
    this.playlist = [post];
    this.playlistById.clear();
    if (post.id) this.playlistById.set(post.id, post);
    for (let i = 0; i < initialQueue.length; i++) {
      const item = initialQueue[i];
      if (!item || !item.id || this.playlistById.has(item.id)) continue;
      if (!item.video && item.videoSources.length === 0) continue;
      this.playlist.push(item);
      this.playlistById.set(item.id, item);
    }
    this.slotCandidates[0] = [];
    this.slotCandidates[1] = [];
    this.slotCandidateIdx[0] = 0;
    this.slotCandidateIdx[1] = 0;
    this.slotPostIndex[0] = -1;
    this.slotPostIndex[1] = -1;
    this.totalCount = this.playlist.length;
    this.currentIndex = 0;
    this.preferredResolution = (!resolutionPref || resolutionPref === 'auto') ? 'auto' : resolutionPref;
    this.activeSlot = 0;
    this.standbyIndex = -1;
    const isTweetId = /^\d+$/.test(post.id || '');
    this.loadingRecommendations = !this.bridgeMode && isTweetId && this.playlist.length <= 1;
    this.recommendationsExhausted = !isTweetId;
    this.recommendationLabel = '';
    // Defer mounting the hidden recommendation WebView until frame 0 renders (or 550ms fallback)
    // so 100% of CPU & bandwidth goes to instant startup of the tapped video!
    // In VPS Bridge mode, never arm the hidden mediaViewer WebView; warm upcoming queue videos instead.
    this.feedWebAllowed = false;
    if (isTweetId && !this.bridgeMode) {
      const prefix = post.handle ? '/' + post.handle : '/i/web';
      this.initialUrl = X_ORIGIN + prefix + '/status/' + post.id + '/mediaViewer';
      this.feedWebDelayTimer = setTimeout(() => {
        this.feedWebDelayTimer = -1;
        if (this.open && this.foreground) {
          this.feedWebAllowed = true;
          // Also begin pre-warming upcoming videos even if video #0 is on a slow connection.
          if (this.currentIndex + 1 < this.playlist.length) {
            this.prefetcher.scheduleForPosts(this.playlist, this.currentIndex + 1, this.preferredResolution, 4, true);
          }
        }
      }, 550);
    } else {
      this.initialUrl = '';
      if (this.currentIndex + 1 < this.playlist.length) {
        this.feedWebDelayTimer = setTimeout(() => {
          this.feedWebDelayTimer = -1;
          if (this.open && this.foreground && this.currentIndex + 1 < this.playlist.length) {
            this.prefetcher.scheduleForPosts(this.playlist, this.currentIndex + 1, this.preferredResolution, 4, true);
          }
        }, 550);
      }
    }
    this.syncAdjacentPosts();
    this.open = true;
    this.playIntoSlot(this.activeSlot, 0, true, 0);
  }

  appendRecommendations(candidates: PostData[], sourceLabel: string = ''): number {
    if (!this.open || !candidates.length) return 0;
    let added = 0;
    let enrichedCurrent = false;
    for (let i = 0; i < candidates.length; i++) {
      const item = candidates[i];
      if (!item || !item.id || (!item.video && item.videoSources.length === 0)) continue;
      const existing = this.playlistById.get(item.id);
      if (!existing) {
        this.playlist.push(item);
        this.playlistById.set(item.id, item);
        added++;
      } else if (item.videoSources.length > 0 && existing.videoSources.length === 0) {
        existing.videoSources = item.videoSources.slice();
        if (!existing.videoPoster && item.videoPoster) existing.videoPoster = item.videoPoster;
        if (!existing.videoDuration && item.videoDuration) existing.videoDuration = item.videoDuration;
        if (this.currentPost && this.currentPost.id === existing.id && this.awaitingSources) {
          enrichedCurrent = true;
        }
      }
    }
    if (enrichedCurrent) {
      this.clearAwaitingSourcesTimer();
      this.awaitingSources = false;
      this.playIntoSlot(this.activeSlot, this.currentIndex, true, 0);
    }
    if (added > 0) {
      this.trimWatchedHistory();
      this.totalCount = this.playlist.length;
      this.loadingRecommendations = false;
      this.recommendationLabel = sourceLabel;
      this.syncAdjacentPosts();
      hilog.info(0, TAG, 'Appended %{public}d X-recommended videos (total=%{public}d, label=%{public}s)',
        added, this.totalCount, sourceLabel || 'immersive');
      if (this.foreground) {
        if (this.activeEngine().state.started) {
          this.scheduleNextWarmup();
        } else if (this.currentIndex + 1 < this.playlist.length) {
          this.prefetcher.scheduleForPosts(this.playlist, this.currentIndex + 1, this.preferredResolution, 4, true);
        }
        if (this.playlist.length - 1 - this.currentIndex < 6 && !this.recommendationsExhausted) {
          this.triggerNeedMoreRecommendations();
        }
      }
    }
    return added;
  }

  requestMoreRecommendations(): void {
    if (!this.open || !this.foreground) return;
    this.recommendationsExhausted = false;
    this.loadingRecommendations = true;
    this.lastNeedMoreAt = Date.now();
    this.onNeedMoreRecommendations?.();
  }

  markRecommendationsExhausted(): void {
    this.loadingRecommendations = false;
    this.recommendationsExhausted = true;
  }

  /**
   * Stages an adjacent video into the standby slot when dragging or warming ahead.
   * Only records standbyIndex if the target actually has playable videoSources (preventing wrong-video promotion!).
   */
  stageAdjacent(targetIndex: number): void {
    if (!this.open || !this.foreground) return;
    if (targetIndex < 0 || targetIndex >= this.playlist.length) {
      if (targetIndex >= this.playlist.length && !this.recommendationsExhausted) {
        this.triggerNeedMoreRecommendations();
      }
      return;
    }
    if (targetIndex === this.currentIndex || targetIndex === this.standbyIndex) return;
    if (this.playlist.length - 1 - targetIndex <= 6 && !this.recommendationsExhausted) {
      this.triggerNeedMoreRecommendations();
    }
    const post = this.postAt(targetIndex);
    if (!post) return;
    const sources = this.resolveSources(post);
    if (sources.length === 0) {
      // Never mark an unready/source-less post as standbyIndex; commitSwitch will request sources properly!
      this.standbyIndex = -1;
      return;
    }
    const slot = this.standbySlot();
    this.standbyIndex = targetIndex;
    this.playIntoSlot(slot, targetIndex, false, 0);
  }

  commitSwitch(targetIndex: number): void {
    if (!this.open || targetIndex < 0 || targetIndex >= this.playlist.length) return;
    if (targetIndex === this.currentIndex) return;

    const prevIndex = this.currentIndex;
    this.currentIndex = targetIndex;
    this.clearAwaitingSourcesTimer();
    this.syncAdjacentPosts();

    if (this.foreground && this.playlist.length - 1 - this.currentIndex <= 6 && !this.recommendationsExhausted) {
      this.loadingRecommendations = true;
      this.triggerNeedMoreRecommendations();
    }

    if (this.standbyIndex === targetIndex) {
      const oldActive = this.activeSlot;
      const promoted = this.standbySlot();
      // Silence & pause oldActive BEFORE unmuting/starting promoted slot to avoid OHAudio focus races & ghost audio!
      this.engines[oldActive].setMuted(true);
      this.engines[oldActive].setPlaying(false);
      this.activeSlot = promoted;
      const oldPlayable = this.slotCandidates[oldActive].length > 0 && !this.engines[oldActive].state.errorText;
      this.standbyIndex = oldPlayable ? prevIndex : -1;
      if (!oldPlayable) {
        this.engines[oldActive].stop();
        this.slotPostIndex[oldActive] = -1;
      }

      const engine = this.engines[promoted];
      engine.setForeground(this.foreground);
      engine.setMuted(this.muted);
      engine.setSpeed(this.speed);
      engine.setPlaying(this.foreground);
      this.awaitingSources = false;
      hilog.info(0, TAG, 'Promoted pre-warmed slot=%{public}d index=%{public}d started=%{public}d',
        promoted, targetIndex, engine.state.started ? 1 : 0);

      this.trimWatchedHistory();
      if (this.foreground) {
        if (engine.state.started) {
          this.scheduleNextWarmup();
        } else if (this.currentIndex + 1 < this.playlist.length) {
          this.prefetcher.scheduleForPosts(this.playlist, this.currentIndex + 1, this.preferredResolution, 4, true);
        }
      }
      return;
    }

    this.standbyIndex = -1;
    this.trimWatchedHistory();
    this.playIntoSlot(this.activeSlot, this.currentIndex, true, 0);
  }

  retryCurrent(): void {
    if (!this.open) return;
    const slot = this.activeSlot;
    const candidates = this.slotCandidates[slot];
    if (candidates.length > 1) {
      this.slotCandidateIdx[slot] = (this.slotCandidateIdx[slot] + 1) % candidates.length;
      this.startCandidateInSlot(slot, this.slotCandidateIdx[slot], true, 0);
      return;
    }
    this.playIntoSlot(this.activeSlot, this.currentIndex, true, 0);
  }

  setResolution(res: string): void {
    this.preferredResolution = (!res || res === 'auto') ? 'auto' : res;
    const active = this.activeEngine();
    const pos = active.state.position;
    const wasPlaying = active.isWantsPlay();
    this.standbyIndex = -1;
    this.playIntoSlot(this.activeSlot, this.currentIndex, wasPlaying, pos);
  }

  toggleMute(): void {
    this.muted = !this.muted;
    this.activeEngine().setMuted(this.muted);
  }

  setSpeed(speed: number): void {
    this.speed = speed;
    this.activeEngine().setSpeed(speed);
  }

  fulfillSources(postId: string, sources: string[]): void {
    if (!this.open || !sources.length) return;
    const existing = this.playlistById.get(postId);
    if (!existing) return;
    existing.videoSources = sources.slice();
    if (this.currentPost && this.currentPost.id === postId && this.awaitingSources) {
      this.clearAwaitingSourcesTimer();
      this.awaitingSources = false;
      this.playIntoSlot(this.activeSlot, this.currentIndex, true, 0);
    }
  }

  setForeground(active: boolean): void {
    this.foreground = active;
    if (!this.open) return;
    this.activeEngine().setForeground(active);
    if (!active) {
      // Truly stop standby slot & pause awaitingSources timer in background.
      this.clearAwaitingSourcesTimer();
      this.prefetcher.cancel();
      this.standbyEngine().stop();
      this.standbyIndex = -1;
      this.slotCandidates[this.standbySlot()] = [];
      this.slotPostIndex[this.standbySlot()] = -1;
    } else if (this.awaitingSources && this.currentPost) {
      this.armAwaitingSourcesTimer(this.currentPost.id);
    } else if (this.activeEngine().state.started) {
      this.scheduleNextWarmup();
    }
  }

  close(): void {
    this.open = false;
    this.clearAwaitingSourcesTimer();
    this.clearFeedWebDelayTimer();
    this.prefetcher.cancel();
    this.initialUrl = '';
    this.feedWebAllowed = false;
    this.currentPost = null;
    this.prevPost = null;
    this.nextPost = null;
    this.standbyIndex = -1;
    this.awaitingSources = false;
    this.loadingRecommendations = false;
    this.recommendationsExhausted = false;
    this.recommendationLabel = '';
    this.playlist = [];
    this.playlistById.clear();
    this.slotCandidates[0] = [];
    this.slotCandidates[1] = [];
    this.slotCandidateIdx[0] = 0;
    this.slotCandidateIdx[1] = 0;
    this.slotPostIndex[0] = -1;
    this.slotPostIndex[1] = -1;
    this.totalCount = 0;
    this.engines[0].stop();
    this.engines[1].stop();
  }

  release(): void {
    this.open = false;
    this.clearAwaitingSourcesTimer();
    this.clearFeedWebDelayTimer();
    this.prefetcher.cancel();
    this.engines[0].release();
    this.engines[1].release();
  }

  private triggerNeedMoreRecommendations(): void {
    const now = Date.now();
    if (now - this.lastNeedMoreAt < 800) return;
    this.lastNeedMoreAt = now;
    this.onNeedMoreRecommendations?.();
  }

  private clearAwaitingSourcesTimer(): void {
    if (this.awaitingSourcesTimer >= 0) {
      clearTimeout(this.awaitingSourcesTimer);
      this.awaitingSourcesTimer = -1;
    }
  }

  private clearFeedWebDelayTimer(): void {
    if (this.feedWebDelayTimer >= 0) {
      clearTimeout(this.feedWebDelayTimer);
      this.feedWebDelayTimer = -1;
    }
  }

  private trimWatchedHistory(): void {
    if (this.currentIndex <= MAX_WATCHED_HISTORY + 10) return;
    const drop = this.currentIndex - MAX_WATCHED_HISTORY;
    if (drop <= 0) return;
    const removed = this.playlist.splice(0, drop);
    for (let i = 0; i < removed.length; i++) {
      if (removed[i].id) this.playlistById.delete(removed[i].id);
    }
    this.currentIndex -= drop;
    if (this.standbyIndex >= 0) {
      this.standbyIndex = this.standbyIndex >= drop ? this.standbyIndex - drop : -1;
    }
    for (let s = 0; s < 2; s++) {
      if (this.slotPostIndex[s] >= 0) {
        this.slotPostIndex[s] = this.slotPostIndex[s] >= drop ? this.slotPostIndex[s] - drop : -1;
      }
    }
    this.totalCount = this.playlist.length;
    this.syncAdjacentPosts();
  }

  private handleSlotStarted(slot: number): void {
    if (!this.open || !this.foreground || slot !== this.activeSlot) return;
    this.clearFeedWebDelayTimer();
    if (this.initialUrl && !this.feedWebAllowed) {
      this.feedWebAllowed = true;
    }
    this.scheduleNextWarmup();
  }

  private handleSlotError(slot: number): boolean {
    if (!this.open) return false;
    const candidates = this.slotCandidates[slot];
    const nextIdx = this.slotCandidateIdx[slot] + 1;
    if (nextIdx < candidates.length) {
      this.slotCandidateIdx[slot] = nextIdx;
      const isActive = slot === this.activeSlot;
      hilog.warn(0, TAG, 'Slot %{public}d failing over to candidate %{public}d/%{public}d',
        slot, nextIdx + 1, candidates.length);
      this.startCandidateInSlot(slot, nextIdx, isActive && this.foreground, 0);
      return true;
    }
    // Exhausted standby slot: reset standbyIndex so swiping doesn't promote a dead errored engine.
    if (slot !== this.activeSlot) {
      this.engines[slot].stop();
      if (this.standbyIndex === this.slotPostIndex[slot]) {
        this.standbyIndex = -1;
      }
      this.slotPostIndex[slot] = -1;
    }
    return false;
  }

  private scheduleNextWarmup(): void {
    if (!this.foreground) return;
    const nextIdx = this.currentIndex + 1;
    if (nextIdx < this.playlist.length && this.standbyIndex !== nextIdx) {
      this.stageAdjacent(nextIdx);
    }
    // Pre-buffer next 4 upcoming videos immediately (Shorts-style lookahead) into VideoRelayServer LRU cache!
    if (nextIdx < this.playlist.length) {
      this.prefetcher.scheduleForPosts(this.playlist, nextIdx, this.preferredResolution, 4, true);
    }
  }

  private syncAdjacentPosts(): void {
    this.currentPost = this.postAt(this.currentIndex);
    this.prevPost = this.postAt(this.currentIndex - 1);
    this.nextPost = this.postAt(this.currentIndex + 1);
  }

  private startCandidateInSlot(slot: number, candidateIdx: number, autoplay: boolean, startSec: number): void {
    const candidates = this.slotCandidates[slot];
    if (candidateIdx < 0 || candidateIdx >= candidates.length) return;
    const engine = this.engines[slot];
    engine.setForeground(this.foreground);
    // Keep active slot's muted flag strictly aligned with deck.muted even when paused/buffering!
    engine.setMuted(slot === this.activeSlot ? this.muted : true);
    engine.setSpeed(this.speed);
    const pref = this.preferredResolution === 'auto' ? '' : this.preferredResolution;
    engine.playSource(candidates[candidateIdx], pref, startSec, true, autoplay && this.foreground).catch(() => {});
  }

  private armAwaitingSourcesTimer(waitingId: string): void {
    this.clearAwaitingSourcesTimer();
    this.awaitingSourcesTimer = setTimeout(() => {
      this.awaitingSourcesTimer = -1;
      if (this.open && this.foreground && this.awaitingSources && this.currentPost && this.currentPost.id === waitingId) {
        this.awaitingSources = false;
        this.activeEngine().state.buffering = false;
        this.activeEngine().state.errorText = '视频源解析超时，点击重试';
      }
    }, AWAITING_SOURCES_TIMEOUT_MS);
  }

  private playIntoSlot(slot: number, index: number, autoplay: boolean, startSec: number): void {
    const post = this.postAt(index);
    if (!post) return;
    const sources = this.resolveSources(post);
    this.slotPostIndex[slot] = index;
    this.slotCandidates[slot] = sources;
    this.slotCandidateIdx[slot] = 0;

    if (sources.length > 0) {
      if (slot === this.activeSlot) {
        this.clearAwaitingSourcesTimer();
        this.awaitingSources = false;
      }
      this.startCandidateInSlot(slot, 0, autoplay, startSec);
      return;
    }
    if (slot === this.activeSlot) {
      // Stop the previous video IMMEDIATELY so audio/video from the prior post never plays under the new caption!
      this.engines[slot].stop();
      this.engines[slot].state.buffering = true;
      this.awaitingSources = true;
      this.onNeedSources?.(post);
      this.armAwaitingSourcesTimer(post.id);
    }
  }

  resolveSourcesForPost(post: PostData): string[] {
    return this.resolveSources(post);
  }

  private appendBridgeFallbacks(ordered: string[]): string[] {
    const rewriter = this.bridgeFallbackRewriter;
    if (!rewriter || ordered.length === 0) return ordered;
    const out = ordered.slice();
    const seen = new Set<string>(out);
    let added = 0;
    for (let i = 0; i < ordered.length && added < 3; i++) {
      const cand = ordered[i];
      if (extractBridgeProxyTarget(cand)) continue;
      const proxied = rewriter(cand);
      if (proxied && proxied !== cand && !seen.has(proxied)) {
        seen.add(proxied);
        out.push(proxied);
        added++;
      }
    }
    return out;
  }

  private resolveSources(post: PostData): string[] {
    if (post.videoSources.length > 0) {
      const pref = this.preferredResolution === 'auto' ? '' : this.preferredResolution;
      const ordered = videoSourceOrder(post.videoSources, '', pref);
      return this.appendBridgeFallbacks(ordered);
    }
    const rawPoster = unwrapBridgeMediaUrl(post.videoPoster || '');
    const gifMatch = /\/tweet_video_thumb\/([\w-]+)/.exec(rawPoster);
    if (gifMatch) {
      const rawGif = 'https://video.twimg.com/tweet_video/' + gifMatch[1] + '.mp4';
      const primary = rewrapBridgeMediaUrl(post.videoPoster || '', rawGif);
      return this.appendBridgeFallbacks([primary]);
    }
    return [];
  }
}
