import { PostData } from './FeedModels';

const OPTIMISTIC_LOCK_MS = 12000;

/**
 * Fine-grained per-post reactive state using ArkUI V2 @ObservedV2 / @Trace.
 * Toggling like/repost/bookmark/translation mutates ONLY this post's leaf UI.
 */
@ObservedV2
export class PostReactiveState {
  readonly id: string;
  @Trace liked: boolean = false;
  @Trace likes: string = '';
  @Trace reposted: boolean = false;
  @Trace reposts: string = '';
  @Trace bookmarked: boolean = false;
  @Trace bookmarks: string = '';
  @Trace replies: string = '';
  @Trace views: string = '';
  @Trace translation: string = '';
  @Trace translationLanguage: string = '';
  @Trace showOriginal: boolean = false;
  optimisticUntil: number = 0;

  constructor(id: string) {
    this.id = id;
  }

  markOptimistic(): void {
    this.optimisticUntil = Date.now() + OPTIMISTIC_LOCK_MS;
  }

  syncFrom(post: PostData, force: boolean = false): void {
    // Partial/stub posts (notification stubs, quoted previews) must never clobber real counts/flags!
    if (post.partial && !force) return;
    const locked = !force && Date.now() < this.optimisticUntil;
    if (!locked) {
      if (this.liked !== post.liked) this.liked = post.liked;
      if (this.likes !== post.likes) this.likes = post.likes;
      if (this.reposted !== post.reposted) this.reposted = post.reposted;
      if (this.reposts !== post.reposts) this.reposts = post.reposts;
      if (this.bookmarked !== post.bookmarked) this.bookmarked = post.bookmarked;
      if (this.bookmarks !== post.bookmarks) this.bookmarks = post.bookmarks;
      if (post.replies && this.replies !== post.replies) this.replies = post.replies;
    }
    if (post.views && this.views !== post.views) this.views = post.views;
    if (post.translation && post.translationLanguage && this.translation !== post.translation) {
      this.translation = post.translation;
      this.translationLanguage = post.translationLanguage;
    }
  }
}

export class PostStateRegistry {
  private readonly states: Map<string, PostReactiveState> = new Map();
  private readonly maxEntries: number = 2500;

  /**
   * Ingestion-time synchronization (call during data merge, NOT inside build()!).
   * Updates LRU order and syncs fresh server counts/flags on non-optimistic posts.
   */
  syncPost(post: PostData): PostReactiveState {
    let state = this.states.get(post.id);
    if (!state) {
      if (this.states.size >= this.maxEntries) {
        const oldest = this.states.keys().next();
        if (!oldest.done) this.states.delete(oldest.value);
      }
      state = new PostReactiveState(post.id);
      state.syncFrom(post, true);
      this.states.set(post.id, state);
    } else {
      // Refresh LRU order on access
      this.states.delete(post.id);
      this.states.set(post.id, state);
      state.syncFrom(post, false);
    }
    return state;
  }

  syncPosts(posts: PostData[]): void {
    for (let i = 0; i < posts.length; i++) {
      if (posts[i] && posts[i].id) {
        this.syncPost(posts[i]);
      }
    }
  }

  /**
   * Pure read-safe lookup for build(): returns existing state WITHOUT mutating @Trace properties
   * during ArkUI render! Creates a fresh entry only if never seen before.
   */
  getOrCreate(post: PostData): PostReactiveState {
    const existing = this.states.get(post.id);
    if (existing) return existing;
    if (this.states.size >= this.maxEntries) {
      const oldest = this.states.keys().next();
      if (!oldest.done) this.states.delete(oldest.value);
    }
    const state = new PostReactiveState(post.id);
    state.syncFrom(post, true);
    this.states.set(post.id, state);
    return state;
  }

  peek(id: string): PostReactiveState | undefined {
    return this.states.get(id);
  }

  clear(): void {
    this.states.clear();
  }
}
