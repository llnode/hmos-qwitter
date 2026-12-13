import { BodyLinkRef, TextToken, tokenizePostBody } from './TextTokenizer';

export class QuotedData {
  id: string = '';
  path: string = '';
  handle: string = '';
  name: string = '';
  avatar: string = '';
  verified: boolean = false;
  time: string = '';
  createdAtMs: number = 0;
  body: string = '';
  truncated: boolean = false;
  bodyLinks: BodyLinkRef[] = [];
  tokens: TextToken[] = [];
  photo: string = '';
  photos: string[] = [];
  photoRatios: number[] = [];
  video: boolean = false;
  isGif: boolean = false;
  videoPoster: string = '';
  videoSources: string[] = [];
  videoRatio: number = 0;
  videoDuration: string = '';
  articlePath: string = '';
  articleTitle: string = '';

  finalizeTokens(): void {
    if (this.body && !this.tokens.length) {
      this.tokens = tokenizePostBody(this.body, this.bodyLinks);
    }
  }
}

export class PostData {
  id: string = '';
  rev: number = 0;
  partial: boolean = false;
  replyToId: string = '';
  replyToHandle: string = '';
  conversationId: string = '';
  threadGroupId: string = '';
  connectedAbove: boolean = false;
  connectedBelow: boolean = false;

  handle: string = '';
  name: string = '';
  avatar: string = '';
  verified: boolean = false;
  time: string = '';
  createdAtMs: number = 0;

  body: string = '';
  truncated: boolean = false;
  bodyLinks: BodyLinkRef[] = [];
  tokens: TextToken[] = [];

  translation: string = '';
  translationLanguage: string = '';
  sourceLanguage: string = '';

  articlePath: string = '';
  articleTitle: string = '';
  articleCover: string = '';

  photos: string[] = [];
  photoRatios: number[] = [];

  video: boolean = false;
  isGif: boolean = false;
  videoPoster: string = '';
  videoSources: string[] = [];
  videoRatio: number = 0;
  videoDuration: string = '';
  videoDurationVerified: boolean = false;

  quote: boolean = false;
  quotedPost: QuotedData | null = null;
  context: string = '';

  replies: string = '';
  reposts: string = '';
  reposted: boolean = false;
  likes: string = '';
  liked: boolean = false;
  bookmarked: boolean = false;
  bookmarks: string = '';
  views: string = '';

  finalizeTokens(): void {
    if (this.body && !this.tokens.length) {
      this.tokens = tokenizePostBody(this.body, this.bodyLinks);
    }
    if (this.quotedPost) {
      this.quotedPost.finalizeTokens();
    }
  }

  statusPath(): string {
    if (!this.id) return '';
    return '/' + (this.handle || 'i/web') + '/status/' + this.id;
  }

  toQuotedFocusPost(): PostData | null {
    const q = this.quotedPost;
    if (!q || !q.id) return null;
    const post = new PostData();
    post.id = q.id;
    post.partial = true;
    post.handle = q.handle;
    post.name = q.name || (q.handle ? '@' + q.handle : '');
    post.avatar = q.avatar;
    post.verified = q.verified;
    post.time = q.time;
    post.createdAtMs = q.createdAtMs;
    post.body = q.body;
    post.bodyLinks = q.bodyLinks;
    post.tokens = q.tokens.length ? q.tokens : tokenizePostBody(q.body, q.bodyLinks);
    post.articlePath = q.articlePath;
    post.articleTitle = q.articleTitle;
    post.photos = q.photos.length ? q.photos.slice() : (q.photo ? [q.photo] : []);
    post.photoRatios = q.photoRatios.slice();
    post.video = q.video;
    post.isGif = q.isGif;
    post.videoPoster = q.videoPoster;
    post.videoSources = q.videoSources.slice();
    post.videoRatio = q.videoRatio;
    post.videoDuration = q.videoDuration;
    post.videoDurationVerified = !!q.videoDuration;
    return post;
  }

  clone(): PostData {
    const p = new PostData();
    p.id = this.id;
    p.rev = this.rev;
    p.partial = this.partial;
    p.replyToId = this.replyToId;
    p.replyToHandle = this.replyToHandle;
    p.conversationId = this.conversationId;
    p.threadGroupId = this.threadGroupId;
    p.connectedAbove = this.connectedAbove;
    p.connectedBelow = this.connectedBelow;
    p.handle = this.handle;
    p.name = this.name;
    p.avatar = this.avatar;
    p.verified = this.verified;
    p.time = this.time;
    p.createdAtMs = this.createdAtMs;
    p.body = this.body;
    p.truncated = this.truncated;
    p.bodyLinks = this.bodyLinks;
    p.tokens = this.tokens;
    p.translation = this.translation;
    p.translationLanguage = this.translationLanguage;
    p.sourceLanguage = this.sourceLanguage;
    p.articlePath = this.articlePath;
    p.articleTitle = this.articleTitle;
    p.articleCover = this.articleCover;
    p.photos = this.photos;
    p.photoRatios = this.photoRatios;
    p.video = this.video;
    p.isGif = this.isGif;
    p.videoPoster = this.videoPoster;
    p.videoSources = this.videoSources;
    p.videoRatio = this.videoRatio;
    p.videoDuration = this.videoDuration;
    p.videoDurationVerified = this.videoDurationVerified;
    p.quote = this.quote;
    p.quotedPost = this.quotedPost;
    p.context = this.context;
    p.replies = this.replies;
    p.reposts = this.reposts;
    p.reposted = this.reposted;
    p.likes = this.likes;
    p.liked = this.liked;
    p.bookmarked = this.bookmarked;
    p.bookmarks = this.bookmarks;
    p.views = this.views;
    return p;
  }
}

export class ReplyTreeNode {
  readonly post: PostData;
  readonly children: ReplyTreeNode[] = [];
  hasMore: boolean = false;
  moreCursor: string = '';

  constructor(post: PostData) {
    this.post = post;
  }

  descendantCount(): number {
    let total = 0;
    const stack: ReplyTreeNode[] = this.children.slice();
    while (stack.length > 0) {
      const cur = stack.pop()!;
      total++;
      for (let i = 0; i < cur.children.length; i++) {
        stack.push(cur.children[i]);
      }
    }
    return total;
  }
}

export class ThreadData {
  readonly focalId: string;
  focal: PostData | null = null;
  ancestors: PostData[] = [];
  roots: ReplyTreeNode[] = [];
  bottomCursor: string = '';

  constructor(focalId: string) {
    this.focalId = focalId;
  }
}

export class ProfileData {
  userId: string = '';
  handle: string = '';
  name: string = '';
  bio: string = '';
  avatar: string = '';
  banner: string = '';
  verified: boolean = false;
  isFollowing: boolean = false;
  followedBy: boolean = false;
  isMuting: boolean = false;
  isBlocking: boolean = false;
  location: string = '';
  website: string = '';
  websiteUrl: string = '';
  birthday: string = '';
  joined: string = '';
  following: string = '';
  followers: string = '';
  followersPath: string = '';
  aboutPath: string = '';
  editPath: string = '';
  tabs: string[] = [];
}

export class TimelineBatch {
  readonly op: string;
  readonly posts: PostData[] = [];
  readonly users: ProfileData[] = [];
  readonly authors: ProfileData[] = [];
  profile: ProfileData | null = null;
  bottomCursor: string = '';
  topCursor: string = '';

  constructor(op: string) {
    this.op = op;
  }
}

/**
 * Links consecutive feed posts that belong to the same conversation thread
 * (either via explicit module group ID or direct replyToId === prev.id).
 * Clones any PostData whose connectedAbove/connectedBelow actually changes so IncrementalDataSource
 * reference checks (`prev[i] !== next[i]`) accurately emit DataOperationType.CHANGE!
 */
export function linkFeedThreads(posts: PostData[]): PostData[] {
  const out = posts.slice();
  const nextAbove: boolean[] = new Array<boolean>(out.length).fill(false);
  const nextBelow: boolean[] = new Array<boolean>(out.length).fill(false);
  const nextReplyTo: string[] = new Array<string>(out.length);
  const nextGroup: string[] = new Array<string>(out.length);
  for (let i = 0; i < out.length; i++) {
    nextReplyTo[i] = out[i].replyToId;
    nextGroup[i] = out[i].threadGroupId;
  }
  for (let i = 1; i < out.length; i++) {
    const prev = out[i - 1];
    const curr = out[i];
    const sameModule = !!nextGroup[i - 1] && nextGroup[i - 1] === nextGroup[i];
    const directReply = !!nextReplyTo[i] && nextReplyTo[i] === prev.id;
    if (sameModule || directReply) {
      nextBelow[i - 1] = true;
      nextAbove[i] = true;
      if (!nextReplyTo[i]) {
        nextReplyTo[i] = prev.id;
      }
      if (!nextGroup[i]) {
        const gid = nextGroup[i - 1] || ('chain-' + prev.id);
        nextGroup[i - 1] = gid;
        nextGroup[i] = gid;
      }
    }
  }
  for (let i = 0; i < out.length; i++) {
    const p = out[i];
    if (p.connectedAbove !== nextAbove[i] || p.connectedBelow !== nextBelow[i] ||
        p.replyToId !== nextReplyTo[i] || p.threadGroupId !== nextGroup[i]) {
      const cloned = p.clone();
      cloned.connectedAbove = nextAbove[i];
      cloned.connectedBelow = nextBelow[i];
      cloned.replyToId = nextReplyTo[i];
      cloned.threadGroupId = nextGroup[i];
      cloned.rev++;
      out[i] = cloned;
    }
  }
  return out;
}

/**
 * Merges incoming feed posts with existing feed while preserving order, deduplicating by ID,
 * cloning mutated items (so IncrementalDataSource detects changes cleanly), and ALWAYS letting
 * `incoming` win for fresh server counts/flags regardless of `prepend`.
 */
export function mergeFeedLists(existing: PostData[], incoming: PostData[], prepend: boolean, maxCount: number = 1200): PostData[] {
  const indexById = new Map<string, number>();
  const ordered: PostData[] = [];

  const mergeIntoCloned = (base: PostData, other: PostData, otherIsNewer: boolean): PostData => {
    // Separate structural/card-content updates (which require LazyForEach item redraw via rev++)
    // from reactive engagement counts/flags (already observed via PostReactiveState) & minor timestamp ticks
    // so live timeline merges NEVER tear down visible ListItems mid-swipe!
    let cardChanged = false;
    const nextVideoSources = !base.videoSources.length && other.videoSources.length ? other.videoSources.slice() : null;
    if (nextVideoSources) cardChanged = true;
    const nextVideoDuration = !base.videoDuration && other.videoDuration ? other.videoDuration : '';
    if (nextVideoDuration) cardChanged = true;
    const nextVideoPoster = !base.videoPoster && other.videoPoster ? other.videoPoster : '';
    if (nextVideoPoster) cardChanged = true;
    const nextIsGif = !base.isGif && other.isGif;
    if (nextIsGif) cardChanged = true;
    const nextAvatar = !base.avatar && other.avatar ? other.avatar : '';
    if (nextAvatar) cardChanged = true;
    const nextReplyToId = !base.replyToId && other.replyToId ? other.replyToId : '';
    if (nextReplyToId) cardChanged = true;
    const nextReplyToHandle = !base.replyToHandle && other.replyToHandle ? other.replyToHandle : '';
    if (nextReplyToHandle) cardChanged = true;
    const nextThreadGroupId = !base.threadGroupId && other.threadGroupId ? other.threadGroupId : '';
    if (nextThreadGroupId) cardChanged = true;
    const nextQuoted = other.quotedPost && (!base.quotedPost || (!base.quotedPost.path && other.quotedPost.path)) ?
      other.quotedPost : null;
    if (nextQuoted) cardChanged = true;
    const nextLongerBody = !!other.body && (
      (base.truncated && !other.truncated && other.body.length >= base.body.length) ||
      (otherIsNewer && !other.truncated && other.body.length > base.body.length)
    );
    if (nextLongerBody) cardChanged = true;

    const applyReactiveFields = (target: PostData): void => {
      if (otherIsNewer) {
        if (other.likes && other.likes !== target.likes) target.likes = other.likes;
        if (other.reposts && other.reposts !== target.reposts) target.reposts = other.reposts;
        if (other.replies && other.replies !== target.replies) target.replies = other.replies;
        if (other.views && other.views !== target.views) target.views = other.views;
        if (!other.partial) {
          if (target.liked !== other.liked) target.liked = other.liked;
          if (target.reposted !== other.reposted) target.reposted = other.reposted;
          if (target.bookmarked !== other.bookmarked) target.bookmarked = other.bookmarked;
          target.partial = false;
        }
        if (other.time && other.time !== target.time) target.time = other.time;
      } else {
        if (!target.likes && other.likes) target.likes = other.likes;
        if (!target.reposts && other.reposts) target.reposts = other.reposts;
        if (!target.replies && other.replies) target.replies = other.replies;
        if (!target.views && other.views) target.views = other.views;
      }
    };

    if (!cardChanged) {
      applyReactiveFields(base);
      return base;
    }

    const next = base.clone();
    if (nextVideoSources) next.videoSources = nextVideoSources;
    if (nextVideoDuration) {
      next.videoDuration = nextVideoDuration;
      next.videoDurationVerified = other.videoDurationVerified;
    }
    if (nextVideoPoster) next.videoPoster = nextVideoPoster;
    if (nextIsGif) next.isGif = true;
    if (nextAvatar) next.avatar = nextAvatar;
    if (nextReplyToId) next.replyToId = nextReplyToId;
    if (nextReplyToHandle) next.replyToHandle = nextReplyToHandle;
    if (nextThreadGroupId) next.threadGroupId = nextThreadGroupId;
    if (nextQuoted) {
      next.quotedPost = nextQuoted;
      next.quote = true;
    }
    if (nextLongerBody) {
      next.body = other.body;
      next.truncated = other.truncated;
      next.bodyLinks = other.bodyLinks;
      next.tokens = other.tokens;
    }
    applyReactiveFields(next);
    next.rev++;
    return next;
  };

  const pushUnique = (list: PostData[], isIncoming: boolean): void => {
    for (let i = 0; i < list.length; i++) {
      const post = list[i];
      if (!post.id) continue;
      const prevIdx = indexById.get(post.id);
      if (prevIdx !== undefined) {
        ordered[prevIdx] = mergeIntoCloned(ordered[prevIdx], post, isIncoming);
      } else {
        indexById.set(post.id, ordered.length);
        ordered.push(post);
      }
    }
  };

  if (prepend) {
    pushUnique(incoming, true);
    pushUnique(existing, false);
  } else {
    pushUnique(existing, false);
    pushUnique(incoming, true);
  }

  const trimmed = ordered.length > maxCount ? ordered.slice(0, maxCount) : ordered;
  return linkFeedThreads(trimmed);
}

/**
 * Strictly builds a deduplicated comment tree for a focal post.
 * Guarantees a comment's sub-reply is ONLY nested under its parent comment
 * and NEVER duplicated as a standalone top-level comment on the main tweet.
 */
export function buildDeduplicatedThread(
  focalId: string,
  focal: PostData | null,
  ancestors: PostData[],
  rawReplies: PostData[],
  moduleGroups: Map<string, string[]>,
  existing?: ThreadData | null
): ThreadData {
  const result = new ThreadData(focalId);
  result.focal = focal || existing?.focal || null;

  const seen = new Set<string>();
  if (focalId) seen.add(focalId);

  // 1. Preserve unique ancestors above the focal post.
  const mergedAncestors: PostData[] = [];
  const addAncestor = (a: PostData): void => {
    if (!a.id || seen.has(a.id)) return;
    seen.add(a.id);
    mergedAncestors.push(a);
  };
  if (existing) {
    for (let i = 0; i < existing.ancestors.length; i++) addAncestor(existing.ancestors[i]);
  }
  for (let i = 0; i < ancestors.length; i++) addAncestor(ancestors[i]);
  result.ancestors = linkFeedThreads(mergedAncestors);

  // 2. Collect all reply posts (existing + incoming), letting fresh live incoming fields update duplicates!
  const allPosts: PostData[] = [];
  const postById = new Map<string, PostData>();
  const indexById = new Map<string, number>();
  const collect = (p: PostData, isIncoming: boolean): void => {
    if (!p.id || seen.has(p.id)) return;
    const prevIdx = indexById.get(p.id);
    if (prevIdx !== undefined) {
      const prev = allPosts[prevIdx];
      const next = prev.clone();
      if (!next.replyToId && p.replyToId) next.replyToId = p.replyToId;
      if (!next.threadGroupId && p.threadGroupId) next.threadGroupId = p.threadGroupId;
      if (!next.videoSources.length && p.videoSources.length) next.videoSources = p.videoSources.slice();
      if (isIncoming) {
        if (p.body && p.body.length > next.body.length) {
          next.body = p.body;
          next.bodyLinks = p.bodyLinks;
          next.tokens = p.tokens;
        }
        if (p.quotedPost && !next.quotedPost) { next.quotedPost = p.quotedPost; next.quote = true; }
        if (p.likes) next.likes = p.likes;
        if (p.reposts) next.reposts = p.reposts;
        if (p.replies) next.replies = p.replies;
        if (p.views) next.views = p.views;
        if (p.time) next.time = p.time;
        if (!p.partial) {
          next.liked = p.liked;
          next.reposted = p.reposted;
          next.bookmarked = p.bookmarked;
          next.partial = false;
        }
      }
      next.rev++;
      allPosts[prevIdx] = next;
      postById.set(p.id, next);
      return;
    }
    const copy = p.clone();
    indexById.set(copy.id, allPosts.length);
    postById.set(copy.id, copy);
    allPosts.push(copy);
  };

  if (existing) {
    const walkExisting = (nodes: ReplyTreeNode[]): void => {
      for (let i = 0; i < nodes.length; i++) {
        collect(nodes[i].post, false);
        walkExisting(nodes[i].children);
      }
    };
    walkExisting(existing.roots);
  }
  for (let i = 0; i < rawReplies.length; i++) collect(rawReplies[i], true);

  // 3. Apply conversation-thread module ordering (including TimelineAddToModule continuation!).
  //    Seed firstValidId/prevValidId from existing members carrying the same moduleKey so paginated
  //    TimelineAddToModule sub-replies nest under the existing conversation thread instead of floating as roots!
  moduleGroups.forEach((memberIds: string[], moduleKey: string) => {
    let firstValidId = '';
    let prevValidId = '';
    if (moduleKey) {
      const incomingSet = new Set<string>(memberIds);
      for (let i = 0; i < allPosts.length; i++) {
        const existingPost = allPosts[i];
        if (existingPost.threadGroupId === moduleKey && !incomingSet.has(existingPost.id)) {
          if (!firstValidId) firstValidId = existingPost.id;
          prevValidId = existingPost.id;
        }
      }
    }
    for (let i = 0; i < memberIds.length; i++) {
      const id = memberIds[i];
      const item = postById.get(id);
      if (!item) continue;
      if (!firstValidId) {
        firstValidId = id;
        if (!item.replyToId) item.replyToId = focalId;
      } else {
        if (!item.replyToId || item.replyToId === focalId) {
          item.replyToId = prevValidId || firstValidId;
        }
      }
      prevValidId = id;
    }
  });

  // 4. Create ReplyTreeNode for every unique reply ID (guaranteed 1 node per ID).
  const nodeById = new Map<string, ReplyTreeNode>();
  for (let i = 0; i < allPosts.length; i++) {
    nodeById.set(allPosts[i].id, new ReplyTreeNode(allPosts[i]));
  }

  // 5. Wire strict parent -> child tree without cycles or duplicates.
  const placed = new Set<string>();
  const isAncestor = (candidateParentId: string, childId: string): boolean => {
    let cur = candidateParentId;
    let guard = 0;
    while (cur && guard < 32) {
      if (cur === childId) return true;
      const p = postById.get(cur);
      if (!p) break;
      cur = p.replyToId;
      guard++;
    }
    return false;
  };

  for (let i = 0; i < allPosts.length; i++) {
    const post = allPosts[i];
    if (placed.has(post.id)) continue;
    placed.add(post.id);
    const node = nodeById.get(post.id)!;
    const parentId = post.replyToId;
    if (parentId && parentId !== focalId && nodeById.has(parentId) && !isAncestor(parentId, post.id)) {
      nodeById.get(parentId)!.children.push(node);
    } else {
      result.roots.push(node);
    }
  }

  return result;
}
