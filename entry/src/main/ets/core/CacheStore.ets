import { common } from '@kit.AbilityKit';
import { relationalStore as rdb } from '@kit.ArkData';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { linkFeedThreads, PostData, ProfileData, QuotedData, ReplyTreeNode, ThreadData } from './FeedModels';
import { formatRelativeMs } from './GraphQLNormalizer';
import { BodyLinkRef } from './TextTokenizer';

const TAG = 'QyxCacheV2';
const DB_NAME = 'qyx-v2-cache.db';
const RETENTION_MS = 7 * 24 * 60 * 60 * 1000;
const FEED_TTL_MS = 24 * 60 * 60 * 1000;
const MAX_THREADS_PER_OWNER = 64;
const MAX_PROFILES_PER_OWNER = 80;
const MAX_PROFILE_POSTS_PER_OWNER = 40;
const MAX_ACCOUNTS = 16;
const MAX_REPLY_SERIALIZE_DEPTH = 6;

export class CachedAccount {
  handle: string = '';
  name: string = '';
  avatar: string = '';
  userId: string = '';
  seen: number = 0;
}

interface SerializedBodyLink {
  label: string;
  target: string;
}

interface SerializedQuoted {
  id: string;
  path: string;
  handle: string;
  name: string;
  avatar: string;
  verified: boolean;
  time: string;
  createdAtMs?: number;
  body: string;
  bodyLinks: SerializedBodyLink[];
  photo: string;
  photos: string[];
  photoRatios: number[];
  video: boolean;
  isGif?: boolean;
  videoPoster: string;
  videoSources: string[];
  videoRatio: number;
  videoDuration: string;
  articlePath?: string;
  articleTitle?: string;
}

interface SerializedPost {
  id: string;
  replyToId: string;
  replyToHandle: string;
  conversationId: string;
  threadGroupId: string;
  connectedAbove: boolean;
  connectedBelow: boolean;
  handle: string;
  name: string;
  avatar: string;
  verified: boolean;
  time: string;
  createdAtMs: number;
  body: string;
  bodyLinks: SerializedBodyLink[];
  translation: string;
  translationLanguage: string;
  sourceLanguage: string;
  articlePath: string;
  articleTitle: string;
  articleCover: string;
  photos: string[];
  photoRatios: number[];
  video: boolean;
  isGif?: boolean;
  videoPoster: string;
  videoSources: string[];
  videoRatio: number;
  videoDuration: string;
  videoDurationVerified: boolean;
  quote: boolean;
  quotedPost: SerializedQuoted | null;
  context: string;
  replies: string;
  reposts: string;
  reposted: boolean;
  likes: string;
  liked: boolean;
  bookmarked: boolean;
  bookmarks: string;
  views: string;
}

interface SerializedReplyNode {
  post: SerializedPost;
  children: SerializedReplyNode[];
}

interface SerializedThread {
  focalId: string;
  focal: SerializedPost | null;
  ancestors: SerializedPost[];
  roots: SerializedReplyNode[];
}

function serializePost(p: PostData): SerializedPost {
  const q = p.quotedPost;
  const serializedQuote: SerializedQuoted | null = q ? {
    id: q.id,
    path: q.path,
    handle: q.handle,
    name: q.name,
    avatar: q.avatar,
    verified: q.verified,
    time: q.time,
    createdAtMs: q.createdAtMs,
    body: q.body,
    bodyLinks: q.bodyLinks.map((l: BodyLinkRef): SerializedBodyLink => ({ label: l.label, target: l.target })),
    photo: q.photo,
    photos: q.photos,
    photoRatios: q.photoRatios,
    video: q.video,
    isGif: q.isGif,
    videoPoster: q.videoPoster,
    videoSources: q.videoSources,
    videoRatio: q.videoRatio,
    videoDuration: q.videoDuration,
    articlePath: q.articlePath,
    articleTitle: q.articleTitle
  } : null;

  return {
    id: p.id,
    replyToId: p.replyToId,
    replyToHandle: p.replyToHandle,
    conversationId: p.conversationId,
    threadGroupId: p.threadGroupId,
    connectedAbove: p.connectedAbove,
    connectedBelow: p.connectedBelow,
    handle: p.handle,
    name: p.name,
    avatar: p.avatar,
    verified: p.verified,
    time: p.time,
    createdAtMs: p.createdAtMs,
    body: p.body,
    bodyLinks: p.bodyLinks.map((l: BodyLinkRef): SerializedBodyLink => ({ label: l.label, target: l.target })),
    translation: p.translation,
    translationLanguage: p.translationLanguage,
    sourceLanguage: p.sourceLanguage,
    articlePath: p.articlePath,
    articleTitle: p.articleTitle,
    articleCover: p.articleCover,
    photos: p.photos,
    photoRatios: p.photoRatios,
    video: p.video,
    isGif: p.isGif,
    videoPoster: p.videoPoster,
    videoSources: p.videoSources,
    videoRatio: p.videoRatio,
    videoDuration: p.videoDuration,
    videoDurationVerified: p.videoDurationVerified,
    quote: p.quote,
    quotedPost: serializedQuote,
    context: p.context,
    replies: p.replies,
    reposts: p.reposts,
    reposted: p.reposted,
    likes: p.likes,
    liked: p.liked,
    bookmarked: p.bookmarked,
    bookmarks: p.bookmarks,
    views: p.views
  };
}

function deserializePost(raw: SerializedPost): PostData {
  const p = new PostData();
  p.id = raw.id || '';
  p.replyToId = raw.replyToId || '';
  p.replyToHandle = raw.replyToHandle || '';
  p.conversationId = raw.conversationId || '';
  p.threadGroupId = raw.threadGroupId || '';
  p.connectedAbove = !!raw.connectedAbove;
  p.connectedBelow = !!raw.connectedBelow;
  p.handle = raw.handle || '';
  p.name = raw.name || '';
  p.avatar = raw.avatar || '';
  p.verified = !!raw.verified;
  p.createdAtMs = raw.createdAtMs || 0;
  // Recompute relative timestamp from createdAtMs so cached posts don't show frozen "2m" days later!
  p.time = p.createdAtMs > 0 ? (formatRelativeMs(p.createdAtMs) || raw.time || '') : (raw.time || '');
  const rawBody = raw.body || '';
  const strippedBody = rawBody.replace(/[ \t\n]*(?:显示更多|顯示更多|Show more)$/i, '').trim();
  p.body = strippedBody;
  p.truncated = strippedBody.length < rawBody.trim().length;
  p.bodyLinks = Array.isArray(raw.bodyLinks) ?
    raw.bodyLinks.map((l: SerializedBodyLink) => new BodyLinkRef(l.label, l.target)) : [];
  p.translation = raw.translation || '';
  p.translationLanguage = raw.translationLanguage || '';
  p.sourceLanguage = raw.sourceLanguage || '';
  p.articlePath = raw.articlePath || '';
  p.articleTitle = raw.articleTitle || '';
  p.articleCover = raw.articleCover || '';
  p.photos = Array.isArray(raw.photos) ? raw.photos : [];
  p.photoRatios = Array.isArray(raw.photoRatios) ? raw.photoRatios : [];
  p.video = !!raw.video;
  p.isGif = !!raw.isGif;
  p.videoPoster = raw.videoPoster || '';
  p.videoSources = Array.isArray(raw.videoSources) ? raw.videoSources : [];
  p.videoRatio = raw.videoRatio || 0;
  p.videoDuration = raw.videoDuration || '';
  p.videoDurationVerified = !!raw.videoDurationVerified;
  p.quote = !!raw.quote;
  if (raw.quotedPost) {
    const rq = raw.quotedPost;
    const q = new QuotedData();
    q.id = rq.id || '';
    q.path = rq.path || '';
    q.handle = rq.handle || '';
    q.name = rq.name || '';
    q.avatar = rq.avatar || '';
    q.verified = !!rq.verified;
    q.createdAtMs = rq.createdAtMs || 0;
    q.time = q.createdAtMs > 0 ? (formatRelativeMs(q.createdAtMs) || rq.time || '') : (rq.time || '');
    q.body = rq.body || '';
    q.bodyLinks = Array.isArray(rq.bodyLinks) ?
      rq.bodyLinks.map((l: SerializedBodyLink) => new BodyLinkRef(l.label, l.target)) : [];
    q.photo = rq.photo || '';
    q.photos = Array.isArray(rq.photos) ? rq.photos : [];
    q.photoRatios = Array.isArray(rq.photoRatios) ? rq.photoRatios : [];
    q.video = !!rq.video;
    q.isGif = !!rq.isGif;
    q.videoPoster = rq.videoPoster || '';
    q.videoSources = Array.isArray(rq.videoSources) ? rq.videoSources : [];
    q.videoRatio = rq.videoRatio || 0;
    q.videoDuration = rq.videoDuration || '';
    q.articlePath = rq.articlePath || '';
    q.articleTitle = rq.articleTitle || '';
    q.finalizeTokens();
    p.quotedPost = q;
  }
  p.context = raw.context || '';
  p.replies = raw.replies || '';
  p.reposts = raw.reposts || '';
  p.reposted = !!raw.reposted;
  p.likes = raw.likes || '';
  p.liked = !!raw.liked;
  p.bookmarked = !!raw.bookmarked;
  p.bookmarks = raw.bookmarks || '';
  p.views = raw.views || '';
  p.finalizeTokens();
  return p;
}

function serializeReplyNode(node: ReplyTreeNode, depth: number = 0): SerializedReplyNode {
  return {
    post: serializePost(node.post),
    children: depth < MAX_REPLY_SERIALIZE_DEPTH ?
      node.children.slice(0, 20).map((c: ReplyTreeNode) => serializeReplyNode(c, depth + 1)) : []
  };
}

function deserializeReplyNode(raw: SerializedReplyNode): ReplyTreeNode {
  const node = new ReplyTreeNode(deserializePost(raw.post));
  if (Array.isArray(raw.children)) {
    for (let i = 0; i < raw.children.length; i++) {
      node.children.push(deserializeReplyNode(raw.children[i]));
    }
  }
  return node;
}

function feedSliceFingerprint(slice: PostData[]): string {
  const parts: string[] = [];
  for (let i = 0; i < slice.length; i++) {
    const p = slice[i];
    parts.push(p.id + ':' + p.likes + ':' + p.reposts + ':' + p.replies + ':' +
      (p.liked ? '1' : '0') + (p.reposted ? '1' : '0') + (p.bookmarked ? '1' : '0') + ':' +
      p.videoSources.length.toString() + ':' + (p.quotedPost ? p.quotedPost.id : '') + ':' +
      p.translation.length.toString());
  }
  return parts.join('|');
}

/**
 * Debounced encrypted SQLite store with row caps, unchanged-write suppression,
 * account userId persistence, and safe write-chain teardown.
 */
export class CacheStore {
  private db?: rdb.RdbStore;
  private owner: string = '_default';
  private pendingTimers: Map<string, number> = new Map();
  private lastFeedFingerprint: Map<string, string> = new Map();
  private lastAccountSig: Map<string, string> = new Map();
  private writeChain: Promise<void> = Promise.resolve();

  async open(context: common.UIAbilityContext): Promise<void> {
    if (this.db) return;
    try {
      const db = await rdb.getRdbStore(context, {
        name: DB_NAME,
        securityLevel: rdb.SecurityLevel.S2,
        encrypt: true
      });
      await db.executeSql('CREATE TABLE IF NOT EXISTS feed_cache (' +
        'owner TEXT NOT NULL, tab INTEGER NOT NULL, saved_at INTEGER NOT NULL, payload TEXT NOT NULL, ' +
        'PRIMARY KEY(owner, tab))');
      await db.executeSql('CREATE TABLE IF NOT EXISTS thread_cache (' +
        'owner TEXT NOT NULL, focal_id TEXT NOT NULL, saved_at INTEGER NOT NULL, payload TEXT NOT NULL, ' +
        'PRIMARY KEY(owner, focal_id))');
      await db.executeSql('CREATE TABLE IF NOT EXISTS profile_cache (' +
        'owner TEXT NOT NULL, handle TEXT NOT NULL, saved_at INTEGER NOT NULL, payload TEXT NOT NULL, ' +
        'PRIMARY KEY(owner, handle))');
      await db.executeSql('CREATE TABLE IF NOT EXISTS profile_posts_cache (' +
        'owner TEXT NOT NULL, handle TEXT NOT NULL, tab TEXT NOT NULL, saved_at INTEGER NOT NULL, payload TEXT NOT NULL, ' +
        'PRIMARY KEY(owner, handle, tab))');
      await db.executeSql('CREATE TABLE IF NOT EXISTS accounts (' +
        'handle TEXT NOT NULL PRIMARY KEY, name TEXT NOT NULL, avatar TEXT NOT NULL, seen INTEGER NOT NULL, ' +
        "user_id TEXT NOT NULL DEFAULT '')");
      try {
        await db.executeSql("ALTER TABLE accounts ADD COLUMN user_id TEXT NOT NULL DEFAULT ''");
      } catch (_) {
        // Column already exists on fresh or migrated DB.
      }
      const cutoff = Date.now() - RETENTION_MS;
      const feedCutoff = Date.now() - FEED_TTL_MS;
      await db.executeSql('DELETE FROM feed_cache WHERE saved_at < ?', [feedCutoff]);
      await db.executeSql('DELETE FROM profile_posts_cache WHERE saved_at < ?', [feedCutoff]);
      await db.executeSql('DELETE FROM thread_cache WHERE saved_at < ?', [cutoff]);
      await db.executeSql('DELETE FROM profile_cache WHERE saved_at < ?', [cutoff]);
      this.db = db;
    } catch (err) {
      hilog.error(0, TAG, 'Open failed: %{public}s', String(err));
    }
  }

  setOwner(handle: string): void {
    const clean = (handle || '').trim().toLowerCase();
    this.owner = clean || '_default';
  }

  private scheduleDebounced(key: string, delayMs: number, task: () => Promise<void>): void {
    const existing = this.pendingTimers.get(key);
    if (existing !== undefined) clearTimeout(existing);
    const timer = setTimeout(() => {
      this.pendingTimers.delete(key);
      this.writeChain = this.writeChain.then(task).catch((err: Object) => {
        hilog.warn(0, TAG, 'Write %{public}s failed: %{public}s', key, String(err));
      });
    }, delayMs);
    this.pendingTimers.set(key, timer);
  }

  deleteFeed(tab: number): void {
    if (!this.db) return;
    const owner = this.owner;
    const cacheKey = 'feed:' + owner + ':' + tab.toString();
    const prev = this.pendingTimers.get(cacheKey);
    if (prev !== undefined) {
      clearTimeout(prev);
      this.pendingTimers.delete(cacheKey);
    }
    this.lastFeedFingerprint.delete(cacheKey);
    this.writeChain = this.writeChain.then(async () => {
      if (!this.db) return;
      await this.db.executeSql('DELETE FROM feed_cache WHERE owner = ? AND tab = ?', [owner, tab]);
    }).catch(() => {});
  }

  deleteProfilePosts(handle: string, tab: string): void {
    if (!this.db || !handle) return;
    const owner = this.owner;
    const cleanHandle = handle.trim().toLowerCase();
    const cleanTab = (tab || 'posts').trim().toLowerCase();
    const cacheKey = 'pposts:' + owner + ':' + cleanHandle + ':' + cleanTab;
    const prev = this.pendingTimers.get(cacheKey);
    if (prev !== undefined) {
      clearTimeout(prev);
      this.pendingTimers.delete(cacheKey);
    }
    this.lastFeedFingerprint.delete(cacheKey);
    this.writeChain = this.writeChain.then(async () => {
      if (!this.db) return;
      await this.db.executeSql(
        'DELETE FROM profile_posts_cache WHERE owner = ? AND handle = ? AND tab = ?',
        [owner, cleanHandle, cleanTab]
      );
    }).catch(() => {});
  }

  saveFeed(tab: number, posts: PostData[]): void {
    if (!this.db || !posts.length) return;
    const owner = this.owner;
    const slice = posts.slice(0, 80);
    const cacheKey = 'feed:' + owner + ':' + tab.toString();
    const fp = feedSliceFingerprint(slice);
    if (this.lastFeedFingerprint.get(cacheKey) === fp) return;
    this.lastFeedFingerprint.set(cacheKey, fp);
    this.scheduleDebounced(cacheKey, 550, async () => {
      if (!this.db) return;
      const payload = JSON.stringify(slice.map((p: PostData) => serializePost(p)));
      await this.db.executeSql(
        'INSERT OR REPLACE INTO feed_cache (owner, tab, saved_at, payload) VALUES (?, ?, ?, ?)',
        [owner, tab, Date.now(), payload]
      );
    });
  }

  async loadFeed(tab: number): Promise<PostData[]> {
    if (!this.db) return [];
    const owner = this.owner;
    try {
      const rs = await this.db.querySql(
        'SELECT payload FROM feed_cache WHERE owner = ? AND tab = ? AND saved_at >= ?',
        [owner, tab, Date.now() - FEED_TTL_MS]
      );
      try {
        if (!rs.goToFirstRow()) return [];
        const list = JSON.parse(rs.getString(0)) as SerializedPost[];
        if (!Array.isArray(list)) return [];
        const out = linkFeedThreads(list.map((item: SerializedPost) => deserializePost(item)));
        this.lastFeedFingerprint.set('feed:' + owner + ':' + tab.toString(), feedSliceFingerprint(out.slice(0, 80)));
        return out;
      } finally {
        rs.close();
      }
    } catch (_) {
      return [];
    }
  }

  saveThread(thread: ThreadData): void {
    if (!this.db || !thread.focalId) return;
    const owner = this.owner;
    const focalId = thread.focalId;
    this.scheduleDebounced('thread:' + owner + ':' + focalId, 500, async () => {
      if (!this.db) return;
      const data: SerializedThread = {
        focalId,
        focal: thread.focal ? serializePost(thread.focal) : null,
        ancestors: thread.ancestors.map((a: PostData) => serializePost(a)),
        roots: thread.roots.slice(0, 80).map((r: ReplyTreeNode) => serializeReplyNode(r, 0))
      };
      await this.db.executeSql(
        'INSERT OR REPLACE INTO thread_cache (owner, focal_id, saved_at, payload) VALUES (?, ?, ?, ?)',
        [owner, focalId, Date.now(), JSON.stringify(data)]
      );
      await this.db.executeSql(
        'DELETE FROM thread_cache WHERE owner = ? AND focal_id NOT IN (' +
        'SELECT focal_id FROM thread_cache WHERE owner = ? ORDER BY saved_at DESC LIMIT ?)',
        [owner, owner, MAX_THREADS_PER_OWNER]
      );
    });
  }

  async loadThread(focalId: string): Promise<ThreadData | null> {
    if (!this.db || !focalId) return null;
    const owner = this.owner;
    try {
      const rs = await this.db.querySql(
        'SELECT payload FROM thread_cache WHERE owner = ? AND focal_id = ? AND saved_at >= ?',
        [owner, focalId, Date.now() - RETENTION_MS]
      );
      try {
        if (!rs.goToFirstRow()) return null;
        const raw = JSON.parse(rs.getString(0)) as SerializedThread;
        const thread = new ThreadData(raw.focalId || focalId);
        thread.focal = raw.focal ? deserializePost(raw.focal) : null;
        thread.ancestors = Array.isArray(raw.ancestors) ?
          linkFeedThreads(raw.ancestors.map((a: SerializedPost) => deserializePost(a))) : [];
        const pruneHollow = (nodes: ReplyTreeNode[]): ReplyTreeNode[] => {
          const out: ReplyTreeNode[] = [];
          for (let i = 0; i < nodes.length; i++) {
            const n = nodes[i];
            const p = n.post;
            const keptChildren = n.children.length > 0 ? pruneHollow(n.children) : [];
            const hollow = !p.body && p.photos.length === 0 && !p.video && !p.quotedPost &&
              !p.articlePath && !p.avatar && !p.time;
            if (!hollow) {
              n.children.splice(0, n.children.length, ...keptChildren);
              out.push(n);
            } else {
              for (let c = 0; c < keptChildren.length; c++) out.push(keptChildren[c]);
            }
          }
          return out;
        };
        thread.roots = Array.isArray(raw.roots) ?
          pruneHollow(raw.roots.map((r: SerializedReplyNode) => deserializeReplyNode(r))) : [];
        return thread;
      } finally {
        rs.close();
      }
    } catch (_) {
      return null;
    }
  }

  saveProfile(profile: ProfileData): void {
    if (!this.db || !profile.handle) return;
    const owner = this.owner;
    const key = profile.handle.toLowerCase();
    this.scheduleDebounced('profile:' + owner + ':' + key, 400, async () => {
      if (!this.db) return;
      await this.db.executeSql(
        'INSERT OR REPLACE INTO profile_cache (owner, handle, saved_at, payload) VALUES (?, ?, ?, ?)',
        [owner, key, Date.now(), JSON.stringify(profile)]
      );
      await this.db.executeSql(
        'DELETE FROM profile_cache WHERE owner = ? AND handle NOT IN (' +
        'SELECT handle FROM profile_cache WHERE owner = ? ORDER BY saved_at DESC LIMIT ?)',
        [owner, owner, MAX_PROFILES_PER_OWNER]
      );
    });
  }

  async loadProfile(handle: string): Promise<ProfileData | null> {
    if (!this.db || !handle) return null;
    try {
      const rs = await this.db.querySql(
        'SELECT payload FROM profile_cache WHERE owner = ? AND handle = ? AND saved_at >= ?',
        [this.owner, handle.toLowerCase(), Date.now() - RETENTION_MS]
      );
      try {
        if (!rs.goToFirstRow()) return null;
        const parsed = JSON.parse(rs.getString(0)) as ProfileData;
        if (parsed.handle && parsed.handle.toLowerCase() !== handle.toLowerCase()) {
          return null;
        }
        const out = new ProfileData();
        out.userId = parsed.userId || '';
        out.handle = parsed.handle || handle;
        out.name = parsed.name || '';
        out.bio = parsed.bio || '';
        out.avatar = parsed.avatar || '';
        out.banner = parsed.banner || '';
        out.verified = !!parsed.verified;
        out.location = parsed.location || '';
        out.website = parsed.website || '';
        out.websiteUrl = parsed.websiteUrl || '';
        out.birthday = parsed.birthday || '';
        out.joined = parsed.joined || '';
        out.following = parsed.following || '';
        out.followers = parsed.followers || '';
        out.isFollowing = !!parsed.isFollowing;
        out.followedBy = !!parsed.followedBy;
        out.isMuting = !!parsed.isMuting;
        out.isBlocking = !!parsed.isBlocking;
        out.followersPath = parsed.followersPath || ('/' + out.handle + '/followers');
        out.aboutPath = parsed.aboutPath || ('/' + out.handle + '/about');
        out.editPath = parsed.editPath || '/settings/profile';
        out.tabs = Array.isArray(parsed.tabs) ? parsed.tabs : [];
        return out;
      } finally {
        rs.close();
      }
    } catch (_) {
      return null;
    }
  }

  saveProfilePosts(handle: string, tab: string, posts: PostData[]): void {
    if (!this.db || !handle || !posts.length) return;
    const owner = this.owner;
    const cleanHandle = handle.trim().toLowerCase();
    const cleanTab = (tab || 'posts').trim().toLowerCase();
    const slice = posts.slice(0, 60);
    const cacheKey = 'pposts:' + owner + ':' + cleanHandle + ':' + cleanTab;
    const fp = feedSliceFingerprint(slice);
    if (this.lastFeedFingerprint.get(cacheKey) === fp) return;
    this.lastFeedFingerprint.set(cacheKey, fp);
    this.scheduleDebounced(cacheKey, 450, async () => {
      if (!this.db) return;
      const payload = JSON.stringify(slice.map((p: PostData) => serializePost(p)));
      await this.db.executeSql(
        'INSERT OR REPLACE INTO profile_posts_cache (owner, handle, tab, saved_at, payload) VALUES (?, ?, ?, ?, ?)',
        [owner, cleanHandle, cleanTab, Date.now(), payload]
      );
      await this.db.executeSql(
        'DELETE FROM profile_posts_cache WHERE owner = ? AND (handle || \':\' || tab) NOT IN (' +
        'SELECT (handle || \':\' || tab) FROM profile_posts_cache WHERE owner = ? ORDER BY saved_at DESC LIMIT ?)',
        [owner, owner, MAX_PROFILE_POSTS_PER_OWNER]
      );
    });
  }

  async loadProfilePosts(handle: string, tab: string): Promise<PostData[]> {
    if (!this.db || !handle) return [];
    const owner = this.owner;
    const cleanHandle = handle.trim().toLowerCase();
    const cleanTab = (tab || 'posts').trim().toLowerCase();
    try {
      const rs = await this.db.querySql(
        'SELECT payload FROM profile_posts_cache WHERE owner = ? AND handle = ? AND tab = ? AND saved_at >= ?',
        [owner, cleanHandle, cleanTab, Date.now() - FEED_TTL_MS]
      );
      try {
        if (!rs.goToFirstRow()) return [];
        const list = JSON.parse(rs.getString(0)) as SerializedPost[];
        if (!Array.isArray(list)) return [];
        const out = linkFeedThreads(list.map((item: SerializedPost) => deserializePost(item)));
        this.lastFeedFingerprint.set(
          'pposts:' + owner + ':' + cleanHandle + ':' + cleanTab,
          feedSliceFingerprint(out.slice(0, 60))
        );
        return out;
      } finally {
        rs.close();
      }
    } catch (_) {
      return [];
    }
  }

  rememberAccount(handle: string, name: string, avatar: string, userId: string = ''): void {
    if (!this.db || !handle) return;
    const clean = handle.toLowerCase();
    const sig = (name || '@' + clean) + '|' + (avatar || '') + '|' + (userId || '');
    if (this.lastAccountSig.get(clean) === sig) return;
    this.lastAccountSig.set(clean, sig);
    this.scheduleDebounced('acct:' + clean, 300, async () => {
      if (!this.db) return;
      await this.db.executeSql(
        'INSERT OR REPLACE INTO accounts (handle, name, avatar, seen, user_id) VALUES (?, ?, ?, ?, ?)',
        [clean, name || '@' + clean, avatar || '', Date.now(), userId || '']
      );
      await this.db.executeSql(
        'DELETE FROM accounts WHERE handle NOT IN (SELECT handle FROM accounts ORDER BY seen DESC LIMIT ?)',
        [MAX_ACCOUNTS]
      );
    });
  }

  async rememberAccountNow(handle: string, name: string, avatar: string, userId: string = ''): Promise<void> {
    if (!this.db || !handle) return;
    const clean = handle.toLowerCase();
    const key = 'acct:' + clean;
    const existing = this.pendingTimers.get(key);
    if (existing !== undefined) {
      clearTimeout(existing);
      this.pendingTimers.delete(key);
    }
    const sig = (name || '@' + clean) + '|' + (avatar || '') + '|' + (userId || '');
    this.lastAccountSig.set(clean, sig);
    const task = async (): Promise<void> => {
      if (!this.db) return;
      await this.db.executeSql(
        'INSERT OR REPLACE INTO accounts (handle, name, avatar, seen, user_id) VALUES (?, ?, ?, ?, ?)',
        [clean, name || '@' + clean, avatar || '', Date.now(), userId || '']
      );
      await this.db.executeSql(
        'DELETE FROM accounts WHERE handle NOT IN (SELECT handle FROM accounts ORDER BY seen DESC LIMIT ?)',
        [MAX_ACCOUNTS]
      );
    };
    this.writeChain = this.writeChain.then(task).catch((err: Object) => {
      hilog.warn(0, TAG, 'rememberAccountNow failed: %{public}s', String(err));
    });
    await this.writeChain;
  }

  async loadAccounts(): Promise<CachedAccount[]> {
    if (!this.db) return [];
    try {
      const rs = await this.db.querySql('SELECT handle, name, avatar, seen, user_id FROM accounts ORDER BY seen DESC LIMIT 8');
      const out: CachedAccount[] = [];
      try {
        while (rs.goToNextRow()) {
          const item = new CachedAccount();
          item.handle = rs.getString(0);
          item.name = rs.getString(1);
          item.avatar = rs.getString(2);
          item.seen = rs.getLong(3);
          item.userId = rs.getString(4) || '';
          out.push(item);
        }
      } finally {
        rs.close();
      }
      return out;
    } catch (_) {
      return [];
    }
  }

  async clearOwnerData(): Promise<void> {
    if (!this.db) return;
    const owner = this.owner;
    const ownerTag = ':' + owner + ':';
    const acctKey = 'acct:' + owner;
    const timerKeys: string[] = [];
    this.pendingTimers.forEach((timer: number, key: string) => {
      if (key.includes(ownerTag) || key === acctKey) {
        clearTimeout(timer);
        timerKeys.push(key);
      }
    });
    for (let i = 0; i < timerKeys.length; i++) {
      this.pendingTimers.delete(timerKeys[i]);
    }
    const fpKeys: string[] = [];
    this.lastFeedFingerprint.forEach((_fp: string, key: string) => {
      if (key.includes(ownerTag)) fpKeys.push(key);
    });
    for (let i = 0; i < fpKeys.length; i++) {
      this.lastFeedFingerprint.delete(fpKeys[i]);
    }
    if (owner && owner !== '_default') {
      this.lastAccountSig.delete(owner);
    }
    const task = async (): Promise<void> => {
      if (!this.db) return;
      try {
        await this.db.executeSql('DELETE FROM feed_cache WHERE owner = ?', [owner]);
        await this.db.executeSql('DELETE FROM thread_cache WHERE owner = ?', [owner]);
        await this.db.executeSql('DELETE FROM profile_cache WHERE owner = ?', [owner]);
        await this.db.executeSql('DELETE FROM profile_posts_cache WHERE owner = ?', [owner]);
        if (owner && owner !== '_default') {
          await this.db.executeSql('DELETE FROM accounts WHERE handle = ?', [owner]);
        }
      } catch (_) {}
    };
    this.writeChain = this.writeChain.then(task).catch(() => {});
    await this.writeChain;
  }

  async clearAllData(): Promise<void> {
    if (!this.db) return;
    this.pendingTimers.forEach((timer: number) => clearTimeout(timer));
    this.pendingTimers.clear();
    this.lastFeedFingerprint.clear();
    this.lastAccountSig.clear();
    const task = async (): Promise<void> => {
      if (!this.db) return;
      try {
        await this.db.executeSql('DELETE FROM feed_cache');
        await this.db.executeSql('DELETE FROM thread_cache');
        await this.db.executeSql('DELETE FROM profile_cache');
        await this.db.executeSql('DELETE FROM profile_posts_cache');
        await this.db.executeSql('DELETE FROM accounts');
      } catch (_) {}
    };
    this.writeChain = this.writeChain.then(task).catch(() => {});
    await this.writeChain;
  }

  destroy(): void {
    this.pendingTimers.forEach((timer: number) => clearTimeout(timer));
    this.pendingTimers.clear();
    const store = this.db;
    this.db = undefined;
    if (store) {
      this.writeChain.finally(() => {
        store.close().catch(() => {});
      });
    }
  }
}
