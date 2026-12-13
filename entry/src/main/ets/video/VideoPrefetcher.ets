import { PostData } from '../core/FeedModels';
import { rewrapBridgeMediaUrl, unwrapBridgeMediaUrl } from '../data/BridgePreferences';
import { videoSourceOrder } from '../web/VideoQuality';
import { VideoRelayServer } from './VideoRelayServer';

const WARM_TTL_MS = 160 * 1000;

/**
 * Feed & Shorts-deck video prefetcher.
 * Uses direct videoSources extracted from GraphQL to pre-warm MP4 opening chunks (256 KiB)
 * or single-variant HLS master/variant/audio playlists & initial segments before the user taps or swipes.
 */
export class VideoPrefetcher {
  private readonly relay = VideoRelayServer.shared();
  private readonly warmed = new Map<string, number>();
  private debounceTimer: number = -1;
  private generation: number = 0;

  scheduleForPosts(
    posts: PostData[],
    startIndex: number,
    qualityPref: string = 'auto',
    maxCount: number = 3,
    immediate: boolean = false
  ): void {
    if (this.debounceTimer >= 0) {
      clearTimeout(this.debounceTimer);
      this.debounceTimer = -1;
    }
    this.generation++;
    const gen = this.generation;
    const targetCount = Math.max(1, Math.min(6, maxCount));
    if (immediate) {
      this.warmRange(posts, startIndex, qualityPref, targetCount, gen);
      return;
    }
    this.debounceTimer = setTimeout(() => {
      this.debounceTimer = -1;
      if (gen !== this.generation) return;
      this.warmRange(posts, startIndex, qualityPref, targetCount, gen);
    }, 120);
  }

  cancel(): void {
    this.generation++;
    if (this.debounceTimer >= 0) {
      clearTimeout(this.debounceTimer);
      this.debounceTimer = -1;
    }
    this.relay.abortPrefetches();
  }

  clearHistory(): void {
    this.cancel();
    this.warmed.clear();
  }

  private resolveBestUrl(post: PostData, qualityPref: string): string {
    const sources = post.videoSources.length ? post.videoSources :
      (post.quotedPost && post.quotedPost.videoSources.length ? post.quotedPost.videoSources : []);
    if (sources.length > 0) {
      const ordered = videoSourceOrder(sources, '', qualityPref);
      return ordered.length ? ordered[0] : sources[0];
    }
    const poster = post.videoPoster || (post.quotedPost ? post.quotedPost.videoPoster : '');
    const gifMatch = /\/tweet_video_thumb\/([\w-]+)/.exec(unwrapBridgeMediaUrl(poster));
    if (gifMatch) {
      return rewrapBridgeMediaUrl(poster, 'https://video.twimg.com/tweet_video/' + gifMatch[1] + '.mp4');
    }
    return '';
  }

  private warmRange(posts: PostData[], startIndex: number, qualityPref: string, maxCount: number, gen: number): void {
    const normalizedPref = qualityPref === 'auto' ? '' : qualityPref;
    const now = Date.now();
    const candidates: string[] = [];
    const seenUrls = new Set<string>();
    const from = Math.max(0, startIndex);
    const to = Math.min(posts.length, from + Math.max(10, maxCount * 3));
    for (let i = from; i < to && candidates.length < maxCount; i++) {
      const post = posts[i];
      if (!post) continue;
      const best = this.resolveBestUrl(post, normalizedPref);
      if (!best || seenUrls.has(best)) continue;
      seenUrls.add(best);
      const key = best + '|' + normalizedPref;
      const warmedAt = this.warmed.get(key) || 0;
      if (now - warmedAt > WARM_TTL_MS) {
        candidates.push(best);
      }
    }
    const keep = new Set<string>(candidates);
    this.relay.abortPrefetches(keep);
    for (let i = 0; i < candidates.length; i++) {
      const urlStr = candidates[i];
      if (gen !== this.generation) return;
      const key = urlStr + '|' + normalizedPref;
      this.relay.prefetchSource(urlStr, normalizedPref).then((ok: boolean) => {
        if (!ok || gen !== this.generation) return;
        this.warmed.delete(key);
        this.warmed.set(key, Date.now());
        if (this.warmed.size > 120) {
          const first = this.warmed.keys().next();
          if (!first.done) this.warmed.delete(first.value);
        }
      }).catch(() => {});
    }
  }
}
