import { http } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { webview } from '@kit.ArkWeb';
import { QidSdk } from '@qmart/qid-sdk';
import {
  buildBridgeMediaProxyUrl,
  isBridgeConfigured,
  normalizeBridgeUrl
} from '../data/BridgePreferences';
import { PostData, ProfileData, QuotedData, ReplyTreeNode, ThreadData } from './FeedModels';
import { NotificationItem, NotificationKind } from './NotificationsNormalizer';
import { DmConversation, DmMessage, DmReaction } from './DirectMessageNormalizer';
import { BodyLinkRef } from './TextTokenizer';
import { VideoRelayServer } from '../video/VideoRelayServer';

type JsonMap = Record<string, Object | null | undefined>;

export interface BridgeAccountInfo {
  accountId: string;
  handle: string;
  name: string;
  avatar: string;
  userId: string;
  signedIn: boolean;
  e2eeUnlocked: boolean;
  isDefault: boolean;
  addedAt: number;
  lastUsedAt: number;
  feedCount: number;
  dmCount: number;
}

export interface BridgeAccountsResult {
  ok: boolean;
  authMethod: string;
  qidSub: string;
  defaultAccountId: string;
  accounts: BridgeAccountInfo[];
  error: string;
}

export interface BridgeStatusInfo {
  ok: boolean;
  service: string;
  version: string;
  otaCapable: boolean;
  otaActive: boolean;
  accountId: string;
  defaultAccountId: string;
  accountCount: number;
  accounts: BridgeAccountInfo[];
  domain: string;
  httpsConfigured: boolean;
  uptimeSec: number;
  nodeRssMb: number;
  dbSizeMb: number;
  gqlEndpointsCached: number;
  browserRunning: boolean;
  signedIn: boolean;
  handle: string;
  name: string;
  avatar: string;
  homeForYouCount: number;
  homeFollowingCount: number;
  notificationsCount: number;
  dmConversationsCount: number;
  threadsCount: number;
  profilesCount: number;
  ownProfileTabCounts: number[];
  pushEnabled: boolean;
  pushProvider: string;
  qpushConfigured: boolean;
  qidConnected: boolean;
  qidSub: string;
  qidEmail: string;
  qidHasRefreshToken: boolean;
  lastError: string;
}

export interface BridgeCloudUpgradeResult {
  ok: boolean;
  mode: string;
  fromVersion: string;
  toVersion: string;
  requiresDockerRebuild: boolean;
  error: string;
}

export interface BridgeClientTokenItem {
  id: string;
  label: string;
  prefix: string;
  last4: string;
  qidSub: string;
  createdAt: number;
  lastUsedAt: number;
  qidVerifiedAt: number;
}

export interface BridgeClientTokensResult {
  ok: boolean;
  isMasterToken: boolean;
  currentTokenId: string;
  qidSub: string;
  tokens: BridgeClientTokenItem[];
  error: string;
}

export interface BridgeCreateTokenResult {
  ok: boolean;
  token: string;
  item: BridgeClientTokenItem | null;
  tokens: BridgeClientTokenItem[];
  error: string;
}

export interface BridgePushConfigPayload {
  enabled: boolean;
  provider: string;
  qpushMode?: string;
  qpushBase?: string;
  qpushKey?: string;
  meowNick?: string;
  webhookUrl?: string;
  pollIntervalSec?: number;
  notifyMentionsReplies?: boolean;
  notifyLikesReposts?: boolean;
  notifyFollows?: boolean;
  notifyDms?: boolean;
}

export interface BridgeQidSyncPayload {
  qidSub: string;
  qidEmail?: string;
  qidName?: string;
  qidIdToken?: string;
  qidAccessToken?: string;
  expiresAtMs?: number;
  autoEnablePush?: boolean;
}

export interface BridgeQidExchangeResult {
  ok: boolean;
  qidSub: string;
  qidEmail: string;
  hasRefreshToken: boolean;
  pushEnabled: boolean;
}

export interface BridgeDmSendResult {
  ok: boolean;
  messageId: string;
  conversationId: string;
}

export interface BridgeCloudLoginResult {
  ok: boolean;
  status: string; // 'signed_in' | 'challenge' | 'captcha_required' | 'error' | 'idle'
  sessionId: string;
  challengeType: string; // '2fa' | 'verify_identifier' | 'choose_method' | ''
  prompt: string;
  message: string;
  choices: string[];
  canSwitchMethod: boolean;
  switchMethodLabel: string;
  handle: string;
  name: string;
  avatar: string;
  seededPosts: number;
}

export interface BridgeSyncResult {
  ok: boolean;
  signedIn: boolean;
  handle: string;
  name: string;
  avatar: string;
  seededPosts: number;
  error: string;
}

export interface BridgeHomeResult {
  tab: number;
  posts: PostData[];
  totalCached: number;
  updatedAt: number;
  fromCache: boolean;
  hasMore: boolean;
}

export interface BridgeProfileResult {
  profile: ProfileData | null;
  posts: PostData[];
  bottomCursor: string;
  totalCached: number;
  hasMore: boolean;
}

export interface BridgeSearchResult {
  posts: PostData[];
  users: ProfileData[];
  bottomCursor: string;
}

export interface BridgeTranslateItem {
  id: string;
  text: string;
}

export interface BridgeTranslationEntry {
  id: string;
  translation: string;
  translationLanguage: string;
  sourceLanguage: string;
  sameLanguage: boolean;
  fromCache: boolean;
}

export interface BridgeDmMessagesResult {
  conversationId: string;
  messages: DmMessage[];
  totalCached: number;
  hasOlder: boolean;
  backfillInProgress: boolean;
  fullySynced: boolean;
  pagesFetched: number;
  fromCache: boolean;
  locked: boolean;
  e2eeUnlocked: boolean;
}

export interface BridgeDmInboxResult {
  conversations: DmConversation[];
  e2eeUnlocked: boolean;
}

export interface BridgeDmUnlockResult {
  ok: boolean;
  unlocked: boolean;
  encryptedCount: number;
  conversations: DmConversation[];
  error: string;
}

export interface ExploreTabItem {
  id: string;
  label: string;
}

export interface ExploreTrendItem {
  id: string;
  rank: number;
  category: string;
  title: string;
  meta: string;
  query: string;
  thumbnail: string;
}

export interface BridgeExploreResult {
  tab: string;
  sectionTitle: string;
  tabs: ExploreTabItem[];
  hero: ExploreTrendItem | null;
  trends: ExploreTrendItem[];
  posts: PostData[];
  updatedAt: number;
  fromCache: boolean;
}

export interface BridgeActionResult {
  ok: boolean;
  tweetId: string;
  userId: string;
  handle: string;
  detail: string;
}

export interface BridgeMediaUploadResult {
  ok: boolean;
  mediaId: string;
  detail: string;
}

function asMap(v: Object | null | undefined): JsonMap | null {
  if (!v || typeof v !== 'object' || Array.isArray(v)) return null;
  return v as JsonMap;
}

function asArr(v: Object | null | undefined): Object[] {
  return Array.isArray(v) ? (v as Object[]) : [];
}

function getStr(m: JsonMap | null, k: string): string {
  if (!m) return '';
  const v = m[k];
  return typeof v === 'string' ? v : '';
}

function getNum(m: JsonMap | null, k: string): number {
  if (!m) return 0;
  const v = m[k];
  if (typeof v === 'number' && Number.isFinite(v)) return v;
  if (typeof v === 'string' && v.length > 0) {
    const n = Number(v);
    return Number.isFinite(n) ? n : 0;
  }
  return 0;
}

function getBool(m: JsonMap | null, k: string): boolean {
  return !!m && m[k] === true;
}

function getStrArr(m: JsonMap | null, k: string): string[] {
  const out: string[] = [];
  for (const item of asArr(m ? m[k] : undefined)) {
    if (typeof item === 'string' && item.length > 0) out.push(item);
  }
  return out;
}

function getNumArr(m: JsonMap | null, k: string): number[] {
  const out: number[] = [];
  for (const item of asArr(m ? m[k] : undefined)) {
    if (typeof item === 'number' && Number.isFinite(item)) out.push(item);
  }
  return out;
}

function hydrateBodyLinks(m: JsonMap | null, k: string): BodyLinkRef[] {
  const out: BodyLinkRef[] = [];
  for (const item of asArr(m ? m[k] : undefined)) {
    const map = asMap(item);
    if (!map) continue;
    const label = getStr(map, 'label') || getStr(map, 'display');
    const target = getStr(map, 'target') || getStr(map, 'url');
    if (label && target) {
      out.push(new BodyLinkRef(label, target));
    }
  }
  return out;
}

export class RemoteBridgeClient {
  private enabled: boolean = false;
  private serverUrl: string = '';
  private token: string = '';
  private proxyMedia: boolean = false;
  private activeAccount: string = '';

  configure(enabled: boolean, serverUrl: string, token: string, proxyMedia: boolean, activeAccount?: string): void {
    this.enabled = enabled;
    this.serverUrl = normalizeBridgeUrl(serverUrl);
    this.token = (token || '').trim();
    this.proxyMedia = proxyMedia;
    if (activeAccount !== undefined) {
      this.activeAccount = activeAccount.trim().replace(/^@+/, '').toLowerCase();
    }
    VideoRelayServer.shared().setBridgeBaseUrl(this.isActive() ? this.serverUrl : '');
  }

  setActiveAccount(accountId: string): void {
    this.activeAccount = (accountId || '').trim().replace(/^@+/, '').toLowerCase();
  }

  getActiveAccount(): string {
    return this.activeAccount;
  }

  isActive(): boolean {
    return isBridgeConfigured(this.enabled, this.serverUrl, this.token);
  }

  isProxyMediaEnabled(): boolean {
    return this.proxyMedia;
  }

  getServerUrl(): string {
    return this.serverUrl;
  }

  getToken(): string {
    return this.token;
  }

  private rewriteMedia(url: string): string {
    return buildBridgeMediaProxyUrl(url, this.serverUrl, this.token, this.proxyMedia);
  }

  private hydrateQuoted(raw: Object | null | undefined): QuotedData | null {
    const m = asMap(raw);
    if (!m) return null;
    const q = new QuotedData();
    q.id = getStr(m, 'id');
    q.path = getStr(m, 'path');
    q.handle = getStr(m, 'handle');
    q.name = getStr(m, 'name');
    q.avatar = this.rewriteMedia(getStr(m, 'avatar'));
    q.verified = getBool(m, 'verified');
    q.time = getStr(m, 'time');
    q.createdAtMs = getNum(m, 'createdAtMs');
    q.body = getStr(m, 'body');
    q.truncated = getBool(m, 'truncated');
    q.bodyLinks = hydrateBodyLinks(m, 'bodyLinks');
    q.photo = this.rewriteMedia(getStr(m, 'photo'));
    q.photos = getStrArr(m, 'photos').map((u: string) => this.rewriteMedia(u));
    q.photoRatios = getNumArr(m, 'photoRatios');
    q.video = getBool(m, 'video');
    q.isGif = getBool(m, 'isGif');
    q.videoPoster = this.rewriteMedia(getStr(m, 'videoPoster'));
    q.videoSources = getStrArr(m, 'videoSources').map((u: string) => this.rewriteMedia(u));
    q.videoRatio = getNum(m, 'videoRatio');
    q.videoDuration = getStr(m, 'videoDuration');
    q.articlePath = getStr(m, 'articlePath');
    q.articleTitle = getStr(m, 'articleTitle');
    q.finalizeTokens();
    return q;
  }

  hydratePost(raw: Object | null | undefined): PostData | null {
    const m = asMap(raw);
    if (!m) return null;
    const id = getStr(m, 'id');
    if (!id) return null;
    const p = new PostData();
    p.id = id;
    p.rev = getNum(m, 'rev');
    p.partial = getBool(m, 'partial');
    p.replyToId = getStr(m, 'replyToId');
    p.replyToHandle = getStr(m, 'replyToHandle');
    p.conversationId = getStr(m, 'conversationId');
    p.threadGroupId = getStr(m, 'threadGroupId');
    p.connectedAbove = getBool(m, 'connectedAbove');
    p.connectedBelow = getBool(m, 'connectedBelow');
    p.handle = getStr(m, 'handle');
    p.name = getStr(m, 'name');
    p.avatar = this.rewriteMedia(getStr(m, 'avatar'));
    p.verified = getBool(m, 'verified');
    p.time = getStr(m, 'time');
    p.createdAtMs = getNum(m, 'createdAtMs');
    p.body = getStr(m, 'body');
    p.truncated = getBool(m, 'truncated');
    p.bodyLinks = hydrateBodyLinks(m, 'bodyLinks');
    p.translation = getStr(m, 'translation');
    p.translationLanguage = getStr(m, 'translationLanguage');
    p.sourceLanguage = getStr(m, 'sourceLanguage');
    p.articlePath = getStr(m, 'articlePath');
    p.articleTitle = getStr(m, 'articleTitle');
    p.articleCover = this.rewriteMedia(getStr(m, 'articleCover'));
    p.photos = getStrArr(m, 'photos').map((u: string) => this.rewriteMedia(u));
    p.photoRatios = getNumArr(m, 'photoRatios');
    p.video = getBool(m, 'video');
    p.isGif = getBool(m, 'isGif');
    p.videoPoster = this.rewriteMedia(getStr(m, 'videoPoster'));
    p.videoSources = getStrArr(m, 'videoSources').map((u: string) => this.rewriteMedia(u));
    p.videoRatio = getNum(m, 'videoRatio');
    p.videoDuration = getStr(m, 'videoDuration');
    p.videoDurationVerified = getBool(m, 'videoDurationVerified');
    p.quote = getBool(m, 'quote');
    p.quotedPost = this.hydrateQuoted(m['quotedPost']);
    p.context = getStr(m, 'context');
    p.replies = getStr(m, 'replies');
    p.reposts = getStr(m, 'reposts');
    p.reposted = getBool(m, 'reposted');
    p.likes = getStr(m, 'likes');
    p.liked = getBool(m, 'liked');
    p.bookmarked = getBool(m, 'bookmarked');
    p.bookmarks = getStr(m, 'bookmarks');
    p.views = getStr(m, 'views');
    p.finalizeTokens();
    return p;
  }

  hydrateProfile(raw: Object | null | undefined): ProfileData | null {
    const m = asMap(raw);
    if (!m) return null;
    const handle = getStr(m, 'handle');
    if (!handle) return null;
    const prof = new ProfileData();
    prof.userId = getStr(m, 'userId');
    prof.handle = handle;
    prof.name = getStr(m, 'name') || '@' + handle;
    prof.bio = getStr(m, 'bio');
    prof.avatar = this.rewriteMedia(getStr(m, 'avatar'));
    prof.banner = this.rewriteMedia(getStr(m, 'banner'));
    prof.verified = getBool(m, 'verified');
    prof.location = getStr(m, 'location');
    prof.website = getStr(m, 'website');
    prof.websiteUrl = getStr(m, 'websiteUrl');
    prof.birthday = getStr(m, 'birthday');
    prof.joined = getStr(m, 'joined');
    prof.following = getStr(m, 'following');
    prof.followers = getStr(m, 'followers');
    prof.isFollowing = getBool(m, 'isFollowing');
    prof.followedBy = getBool(m, 'followedBy');
    prof.isMuting = getBool(m, 'isMuting');
    prof.isBlocking = getBool(m, 'isBlocking');
    prof.followersPath = getStr(m, 'followersPath');
    prof.aboutPath = getStr(m, 'aboutPath');
    prof.editPath = getStr(m, 'editPath');
    prof.tabs = getStrArr(m, 'tabs');
    return prof;
  }

  private hydrateReplyNode(raw: Object | null | undefined): ReplyTreeNode | null {
    const m = asMap(raw);
    if (!m) return null;
    const post = this.hydratePost(m['post']);
    if (!post) return null;
    const node = new ReplyTreeNode(post);
    node.hasMore = getBool(m, 'hasMore');
    node.moreCursor = getStr(m, 'moreCursor');
    for (const childRaw of asArr(m['children'])) {
      const child = this.hydrateReplyNode(childRaw);
      if (child) node.children.push(child);
    }
    return node;
  }

  private hydrateNotification(raw: Object | null | undefined): NotificationItem | null {
    const m = asMap(raw);
    if (!m) return null;
    const id = getStr(m, 'id');
    if (!id) return null;
    const item = new NotificationItem();
    item.id = id;
    const rawKind = getStr(m, 'kind');
    if (rawKind === 'like' || rawKind === 'repost' || rawKind === 'reply' ||
      rawKind === 'mention' || rawKind === 'follow' || rawKind === 'quote') {
      item.kind = rawKind as NotificationKind;
    } else {
      item.kind = 'generic';
    }
    item.headline = getStr(m, 'headline');
    item.body = getStr(m, 'body');
    item.actorName = getStr(m, 'actorName');
    item.actorHandle = getStr(m, 'actorHandle');
    item.actorAvatars = getStrArr(m, 'actorAvatars').map((u: string) => this.rewriteMedia(u));
    item.targetPath = getStr(m, 'targetPath');
    item.targetPost = this.hydratePost(m['targetPost']);
    item.mediaPreview = this.rewriteMedia(getStr(m, 'mediaPreview'));
    item.time = getStr(m, 'time');
    item.timestampMs = getNum(m, 'timestampMs');
    item.unread = getBool(m, 'unread');
    return item;
  }

  private hydrateDmConversation(raw: Object | null | undefined): DmConversation | null {
    const m = asMap(raw);
    if (!m) return null;
    const id = getStr(m, 'id');
    if (!id) return null;
    const c = new DmConversation();
    c.id = id;
    c.domKey = getStr(m, 'domKey');
    c.title = getStr(m, 'title');
    c.handle = getStr(m, 'handle');
    c.avatar = this.rewriteMedia(getStr(m, 'avatar'));
    c.snippet = getStr(m, 'snippet');
    c.time = getStr(m, 'time');
    c.sortTimestampMs = getNum(m, 'sortTimestampMs');
    c.unread = getBool(m, 'unread');
    c.path = getStr(m, 'path');
    c.isGroup = getBool(m, 'isGroup');
    return c;
  }

  private hydrateDmReaction(raw: Object | null | undefined): DmReaction | null {
    const m = asMap(raw);
    if (!m) return null;
    const emoji = getStr(m, 'emoji');
    if (!emoji) return null;
    const r = new DmReaction();
    r.id = getStr(m, 'id');
    r.emoji = emoji;
    r.reactionKey = getStr(m, 'reactionKey') || 'emoji';
    r.senderId = getStr(m, 'senderId');
    r.senderHandle = getStr(m, 'senderHandle');
    r.senderName = getStr(m, 'senderName');
    r.mine = getBool(m, 'mine');
    r.timestampMs = getNum(m, 'timestampMs');
    return r;
  }

  private hydrateDmMessage(raw: Object | null | undefined): DmMessage | null {
    const m = asMap(raw);
    if (!m) return null;
    const id = getStr(m, 'id');
    if (!id) return null;
    const msg = new DmMessage();
    msg.id = id;
    msg.conversationId = getStr(m, 'conversationId');
    msg.senderId = getStr(m, 'senderId');
    msg.senderName = getStr(m, 'senderName');
    msg.senderHandle = getStr(m, 'senderHandle');
    msg.senderAvatar = this.rewriteMedia(getStr(m, 'senderAvatar'));
    msg.text = getStr(m, 'text');
    msg.mediaUrl = this.rewriteMedia(getStr(m, 'mediaUrl'));
    msg.videoSources = getStrArr(m, 'videoSources').map((u: string) => this.rewriteMedia(u));
    msg.isSticker = getBool(m, 'isSticker');
    msg.isGif = getBool(m, 'isGif');
    msg.stickerName = getStr(m, 'stickerName');
    msg.cardTitle = getStr(m, 'cardTitle');
    msg.cardDescription = getStr(m, 'cardDescription');
    msg.cardDomain = getStr(m, 'cardDomain');
    msg.cardUrl = getStr(m, 'cardUrl');
    msg.replyToMessageId = getStr(m, 'replyToMessageId');
    msg.replyToSenderName = getStr(m, 'replyToSenderName');
    msg.replyToText = getStr(m, 'replyToText');
    const reactions: DmReaction[] = [];
    for (const rawR of asArr(m['reactions'])) {
      const r = this.hydrateDmReaction(rawR);
      if (r) reactions.push(r);
    }
    msg.reactions = reactions;
    msg.edited = getBool(m, 'edited');
    msg.sharedTweetPath = getStr(m, 'sharedTweetPath');
    msg.time = getStr(m, 'time');
    msg.timestampMs = getNum(m, 'timestampMs');
    msg.outgoing = getBool(m, 'outgoing');
    msg.pending = getBool(m, 'pending');
    return msg;
  }

  private hydrateAccountInfo(raw: Object | null | undefined): BridgeAccountInfo | null {
    const m = asMap(raw);
    if (!m) return null;
    const accountId = getStr(m, 'accountId') || getStr(m, 'id') || getStr(m, 'handle');
    if (!accountId) return null;
    return {
      accountId,
      handle: getStr(m, 'handle'),
      name: getStr(m, 'name'),
      avatar: this.rewriteMedia(getStr(m, 'avatar')),
      userId: getStr(m, 'userId'),
      signedIn: getBool(m, 'signedIn'),
      e2eeUnlocked: getBool(m, 'e2eeUnlocked'),
      isDefault: getBool(m, 'isDefault'),
      addedAt: getNum(m, 'addedAt'),
      lastUsedAt: getNum(m, 'lastUsedAt'),
      feedCount: getNum(m, 'feedCount'),
      dmCount: getNum(m, 'dmCount')
    };
  }

  private hydrateAccountList(rawArr: Object[]): BridgeAccountInfo[] {
    const out: BridgeAccountInfo[] = [];
    for (let i = 0; i < rawArr.length; i++) {
      const a = this.hydrateAccountInfo(rawArr[i]);
      if (a) out.push(a);
    }
    return out;
  }

  private async requestJson(
    method: http.RequestMethod,
    path: string,
    bodyObj?: Object,
    overrideUrl?: string,
    overrideToken?: string,
    timeoutMs: number = 25000,
    overrideAccount?: string
  ): Promise<JsonMap> {
    const base = normalizeBridgeUrl(overrideUrl !== undefined ? overrideUrl : this.serverUrl);
    const tok = (overrideToken !== undefined ? overrideToken : this.token).trim();
    if (!base || !tok) {
      throw new Error('Bridge 未配置服务器地址或访问令牌');
    }
    const client = http.createHttp();
    try {
      const headers: Record<string, string> = {
        'Accept': 'application/json',
        'Authorization': 'Bearer ' + tok
      };
      try {
        const qidTok = await QidSdk.getBearerToken();
        if (qidTok && qidTok.trim().length >= 12) {
          headers['X-Qid-Token'] = qidTok.trim();
        }
      } catch (_) {}
      const acct = (overrideAccount !== undefined ? overrideAccount : this.activeAccount).trim();
      if (acct) {
        headers['X-Qwitter-Account'] = acct;
      }
      let extraData: string | undefined = undefined;
      if (bodyObj !== undefined) {
        headers['Content-Type'] = 'application/json';
        extraData = JSON.stringify(bodyObj);
      }
      const resp = await client.request(base + path, {
        method,
        header: headers,
        extraData,
        connectTimeout: 10000,
        readTimeout: timeoutMs
      });
      const rawText = typeof resp.result === 'string' ? resp.result : '';
      let parsed: JsonMap | null = null;
      try {
        parsed = asMap(JSON.parse(rawText) as Object);
      } catch (_) {}
      const errCode = parsed ? (getStr(parsed, 'error') || getStr(parsed, 'detail')) : '';
      if (errCode === 'qid_required_for_client_token' || errCode === 'missing_qid_token') {
        throw new Error('该操作/令牌绑定了 QID，请先在本机登录同一个 QID 账号');
      }
      if (errCode === 'qid_sub_mismatch') {
        throw new Error('QID 账号不匹配：仅允许同一个 QID 下的终端操作或接入');
      }
      if (errCode === 'qid_not_bound_on_vps') {
        throw new Error('服务端尚未绑定 QID，请先在已配置设备上登录 QID 并同步到 VPS');
      }
      if (errCode === 'invalid_qid_token' || errCode === 'invalid_qid_userinfo') {
        throw new Error('本机 QID 登录态已过期，请重新登录 QID 后重试');
      }
      if (errCode === 'cannot_revoke_current_token') {
        throw new Error('不能吊销本机当前正在使用的令牌');
      }
      if (errCode === 'max_client_tokens_reached') {
        throw new Error('已达多终端令牌上限（20 个），请先吊销不再使用的令牌');
      }
      if (resp.responseCode === 401) {
        throw new Error('访问令牌无效（401）');
      }
      if (resp.responseCode === 409) {
        throw new Error('VPS 尚未同步 X 登录态，请先在设置中同步登录态');
      }
      if (resp.responseCode < 200 || resp.responseCode >= 300 || !parsed) {
        throw new Error(errCode || ('VPS 请求失败（HTTP ' + resp.responseCode.toString() + '）'));
      }
      return parsed;
    } finally {
      client.destroy();
    }
  }

  async testStatus(overrideUrl?: string, overrideToken?: string): Promise<BridgeStatusInfo> {
    const data = await this.requestJson(http.RequestMethod.GET, '/api/v1/status', undefined, overrideUrl, overrideToken, 12000, '');
    const session = asMap(data['session']);
    const cache = asMap(data['cache']);
    const push = asMap(data['push']);
    const accounts = this.hydrateAccountList(asArr(data['accounts']));
    return {
      ok: getBool(data, 'ok'),
      service: getStr(data, 'service'),
      version: getStr(data, 'version'),
      otaCapable: getBool(data, 'otaCapable'),
      otaActive: getBool(data, 'otaActive'),
      accountId: getStr(data, 'accountId'),
      defaultAccountId: getStr(data, 'defaultAccountId'),
      accountCount: getNum(data, 'accountCount') || accounts.length,
      accounts,
      domain: getStr(data, 'domain'),
      httpsConfigured: getBool(data, 'httpsConfigured'),
      uptimeSec: getNum(data, 'uptimeSec'),
      nodeRssMb: getNum(data, 'nodeRssMb'),
      dbSizeMb: getNum(data, 'dbSizeMb'),
      gqlEndpointsCached: getNum(data, 'gqlEndpointsCached'),
      browserRunning: getBool(data, 'browserRunning'),
      signedIn: getBool(session, 'signedIn'),
      handle: getStr(session, 'handle'),
      name: getStr(session, 'name'),
      avatar: this.rewriteMedia(getStr(session, 'avatar')),
      homeForYouCount: getNum(cache, 'homeForYouCount'),
      homeFollowingCount: getNum(cache, 'homeFollowingCount'),
      notificationsCount: getNum(cache, 'notificationsCount'),
      dmConversationsCount: getNum(cache, 'dmConversationsCount'),
      threadsCount: getNum(cache, 'threadsCount'),
      profilesCount: getNum(cache, 'profilesCount'),
      ownProfileTabCounts: getNumArr(cache, 'ownProfileTabCounts'),
      pushEnabled: getBool(push, 'enabled'),
      pushProvider: getStr(push, 'provider') || 'qpush',
      qpushConfigured: getBool(push, 'qpushConfigured'),
      qidConnected: getBool(push, 'qidConnected'),
      qidSub: getStr(push, 'qidSub'),
      qidEmail: getStr(push, 'qidEmail'),
      qidHasRefreshToken: getBool(push, 'qidHasRefreshToken'),
      lastError: getStr(data, 'lastError')
    };
  }

  async fetchHealthVersion(overrideUrl?: string): Promise<string> {
    const base = normalizeBridgeUrl(overrideUrl !== undefined ? overrideUrl : this.serverUrl);
    if (!base) return '';
    const client = http.createHttp();
    try {
      const resp = await client.request(base + '/api/v1/health', {
        method: http.RequestMethod.GET,
        header: { 'Accept': 'application/json' },
        connectTimeout: 5000,
        readTimeout: 5000
      });
      if (resp.responseCode !== 200 || typeof resp.result !== 'string') return '';
      const parsed = asMap(JSON.parse(resp.result) as Object);
      return parsed && getBool(parsed, 'ok') ? getStr(parsed, 'version') : '';
    } catch (_) {
      return '';
    } finally {
      client.destroy();
    }
  }

  async upgradeViaCloudApi(
    bundleBytes: Uint8Array,
    overrideUrl?: string,
    overrideToken?: string,
    onStage?: (msg: string) => void
  ): Promise<BridgeCloudUpgradeResult> {
    const base = normalizeBridgeUrl(overrideUrl !== undefined ? overrideUrl : this.serverUrl);
    const tok = (overrideToken !== undefined ? overrideToken : this.token).trim();
    if (!base || !tok) {
      return { ok: false, mode: 'ota', fromVersion: '', toVersion: '', requiresDockerRebuild: false, error: '未配置服务器地址或访问令牌' };
    }
    if (!bundleBytes || bundleBytes.byteLength < 100) {
      return { ok: false, mode: 'ota', fromVersion: '', toVersion: '', requiresDockerRebuild: false, error: '内置服务端升级包无效' };
    }
    if (onStage) onStage('正在通过加密 HTTPS 接口上传最新服务端代码包…');
    const client = http.createHttp();
    let respCode = 0;
    let parsed: JsonMap | null = null;
    try {
      const copyBuf = bundleBytes.buffer.slice(bundleBytes.byteOffset, bundleBytes.byteOffset + bundleBytes.byteLength);
      const otaHeaders: Record<string, string> = {
        'Accept': 'application/json',
        'Authorization': 'Bearer ' + tok,
        'Content-Type': 'application/gzip'
      };
      try {
        const qidTok = await QidSdk.getBearerToken();
        if (qidTok && qidTok.trim().length >= 12) {
          otaHeaders['X-Qid-Token'] = qidTok.trim();
        }
      } catch (_) {}
      const resp = await client.request(base + '/api/v1/system/upgrade', {
        method: http.RequestMethod.POST,
        header: otaHeaders,
        extraData: copyBuf,
        connectTimeout: 12000,
        readTimeout: 35000
      });
      respCode = resp.responseCode;
      const rawText = typeof resp.result === 'string' ? resp.result : '';
      try {
        parsed = asMap(JSON.parse(rawText) as Object);
      } catch (_) {}
    } catch (err) {
      return {
        ok: false,
        mode: 'ota',
        fromVersion: '',
        toVersion: '',
        requiresDockerRebuild: false,
        error: (err as Error)?.message || '云端热更新请求失败'
      };
    } finally {
      client.destroy();
    }

    if (respCode === 404) {
      return {
        ok: false,
        mode: 'ota',
        fromVersion: '',
        toVersion: '',
        requiresDockerRebuild: true,
        error: '当前 VPS 版本尚不支持云端免 SSH 热更新，需通过 SSH 或终端升级一次至 v1.6.2+'
      };
    }
    if (respCode === 409) {
      const needRebuild = parsed ? getBool(parsed, 'requiresDockerRebuild') : true;
      const errMsg = parsed ? getStr(parsed, 'error') : '';
      return {
        ok: false,
        mode: 'ota',
        fromVersion: '',
        toVersion: '',
        requiresDockerRebuild: needRebuild,
        error: errMsg || '本次更新需要重建容器，请通过 SSH 或终端完成升级'
      };
    }
    if (respCode < 200 || respCode >= 300 || !parsed || !getBool(parsed, 'ok')) {
      const errMsg = parsed ? getStr(parsed, 'error') : '';
      return {
        ok: false,
        mode: 'ota',
        fromVersion: '',
        toVersion: '',
        requiresDockerRebuild: false,
        error: errMsg || (`云端热更新失败（HTTP ${respCode}）`)
      };
    }

    const fromVersion = getStr(parsed, 'fromVersion');
    const toVersion = getStr(parsed, 'toVersion');
    if (onStage) onStage(`服务端正在无感热重启至 v${toVersion || '新版'}…`);

    // Wait briefly and poll /api/v1/health until the reloaded server is live
    let liveVersion = '';
    for (let attempt = 0; attempt < 15; attempt++) {
      await new Promise<void>((r) => setTimeout(r, attempt === 0 ? 900 : 800));
      const hv = await this.fetchHealthVersion(base);
      if (hv) {
        liveVersion = hv;
        if (!toVersion || hv === toVersion) break;
      }
    }

    return {
      ok: true,
      mode: 'ota',
      fromVersion,
      toVersion: liveVersion || toVersion,
      requiresDockerRebuild: false,
      error: ''
    };
  }

  async fetchAccounts(overrideUrl?: string, overrideToken?: string): Promise<BridgeAccountsResult> {
    const data = await this.requestJson(http.RequestMethod.GET, '/api/v1/accounts', undefined, overrideUrl, overrideToken, 12000, '');
    return {
      ok: getBool(data, 'ok'),
      authMethod: 'bridge_token',
      qidSub: '',
      defaultAccountId: getStr(data, 'defaultAccountId'),
      accounts: this.hydrateAccountList(asArr(data['accounts'])),
      error: getStr(data, 'error')
    };
  }

  async fetchAccountsViaQid(serverUrl: string, qidBearerToken: string): Promise<BridgeAccountsResult> {
    const base = normalizeBridgeUrl(serverUrl || this.serverUrl);
    const tok = (qidBearerToken || '').trim();
    if (!base || !tok) {
      return { ok: false, authMethod: 'qid', qidSub: '', defaultAccountId: '', accounts: [], error: '未配置服务器地址或 QID 登录态' };
    }
    const client = http.createHttp();
    try {
      const resp = await client.request(base + '/api/v1/qid/accounts', {
        method: http.RequestMethod.GET,
        header: {
          'Accept': 'application/json',
          'Authorization': 'Bearer ' + tok
        },
        connectTimeout: 10000,
        readTimeout: 12000
      });
      const rawText = typeof resp.result === 'string' ? resp.result : '';
      let parsed: JsonMap | null = null;
      try {
        parsed = asMap(JSON.parse(rawText) as Object);
      } catch (_) {}
      if (resp.responseCode < 200 || resp.responseCode >= 300 || !parsed) {
        const errCode = parsed ? getStr(parsed, 'error') : '';
        let msg = errCode || ('HTTP ' + resp.responseCode.toString());
        if (errCode === 'qid_not_bound_on_vps') msg = 'VPS 尚未绑定当前 QID，请先在设置中同步一次 QID';
        else if (errCode === 'qid_sub_mismatch') msg = '当前登录的 QID 与该 VPS 绑定的所有者不一致';
        else if (resp.responseCode === 401) msg = 'QID 登录令牌已失效，请重新登录 QID';
        return { ok: false, authMethod: 'qid', qidSub: '', defaultAccountId: '', accounts: [], error: msg };
      }
      return {
        ok: getBool(parsed, 'ok'),
        authMethod: getStr(parsed, 'authMethod') || 'qid',
        qidSub: getStr(parsed, 'qidSub'),
        defaultAccountId: getStr(parsed, 'defaultAccountId'),
        accounts: this.hydrateAccountList(asArr(parsed['accounts'])),
        error: getStr(parsed, 'error')
      };
    } catch (err) {
      return {
        ok: false,
        authMethod: 'qid',
        qidSub: '',
        defaultAccountId: '',
        accounts: [],
        error: (err as Error)?.message || '连接私有云端失败'
      };
    } finally {
      client.destroy();
    }
  }

  async switchAccount(accountId: string, overrideUrl?: string, overrideToken?: string): Promise<BridgeAccountsResult> {
    const body: Record<string, Object> = { 'accountId': (accountId || '').trim().replace(/^@+/, '') };
    const data = await this.requestJson(http.RequestMethod.POST, '/api/v1/accounts/switch', body, overrideUrl, overrideToken, 12000, '');
    const defId = getStr(data, 'defaultAccountId');
    if (defId) this.setActiveAccount(defId);
    return {
      ok: getBool(data, 'ok'),
      authMethod: 'bridge_token',
      qidSub: '',
      defaultAccountId: defId,
      accounts: this.hydrateAccountList(asArr(data['accounts'])),
      error: getStr(data, 'error')
    };
  }

  async removeAccount(accountId: string, overrideUrl?: string, overrideToken?: string): Promise<BridgeAccountsResult> {
    const body: Record<string, Object> = { 'accountId': (accountId || '').trim().replace(/^@+/, '') };
    const data = await this.requestJson(http.RequestMethod.POST, '/api/v1/accounts/remove', body, overrideUrl, overrideToken, 20000, '');
    const defId = getStr(data, 'defaultAccountId');
    if (this.activeAccount && this.activeAccount === (accountId || '').trim().replace(/^@+/, '').toLowerCase()) {
      this.setActiveAccount(defId);
    }
    return {
      ok: getBool(data, 'ok'),
      authMethod: 'bridge_token',
      qidSub: '',
      defaultAccountId: defId,
      accounts: this.hydrateAccountList(asArr(data['accounts'])),
      error: getStr(data, 'error')
    };
  }

  async syncCookiesFromWebView(
    handle: string = '',
    name: string = '',
    avatar: string = '',
    overrideUrl?: string,
    overrideToken?: string
  ): Promise<BridgeSyncResult> {
    let cookieHeader = '';
    try {
      cookieHeader = webview.WebCookieManager.fetchCookieSync('https://x.com') || '';
    } catch (_) {}
    if (!cookieHeader.includes('auth_token=')) {
      try {
        const alt = webview.WebCookieManager.fetchCookieSync('https://twitter.com') || '';
        if (alt.includes('auth_token=')) cookieHeader = alt;
      } catch (_) {}
    }
    if (!cookieHeader.includes('auth_token=')) {
      return {
        ok: false,
        signedIn: false,
        handle: '',
        name: '',
        avatar: '',
        seededPosts: 0,
        error: '本机尚未登录 X，请先登录后再同步到 VPS'
      };
    }
    const payload: Record<string, Object> = {
      'cookieHeader': cookieHeader,
      'handle': handle,
      'name': name,
      'avatar': avatar,
      'mode': 'add'
    };
    const data = await this.requestJson(http.RequestMethod.POST, '/api/v1/session/sync', payload, overrideUrl, overrideToken, 30000, '');
    const sess = asMap(data['session']);
    const accId = getStr(data, 'accountId') || getStr(sess, 'handle');
    if (accId) this.setActiveAccount(accId);
    return {
      ok: getBool(data, 'ok'),
      signedIn: getBool(sess, 'signedIn'),
      handle: getStr(sess, 'handle'),
      name: getStr(sess, 'name'),
      avatar: this.rewriteMedia(getStr(sess, 'avatar')),
      seededPosts: getNum(data, 'seededPosts'),
      error: getStr(data, 'error')
    };
  }

  async logoutSession(): Promise<void> {
    if (!this.isActive()) return;
    const emptyBody: Record<string, Object> = {};
    await this.requestJson(http.RequestMethod.POST, '/api/v1/session/logout', emptyBody);
  }

  async fetchHome(
    tab: number,
    refresh: boolean,
    loadMore: boolean,
    offset: number = 0,
    limit: number = 60,
    translateLang: string = ''
  ): Promise<BridgeHomeResult> {
    const cleanTab = tab === 1 ? 1 : 0;
    const tl = (translateLang || '').trim();
    const qs = `/api/v1/feed/home?tab=${cleanTab}&limit=${limit}&offset=${Math.max(0, offset)}` +
      `&refresh=${refresh ? 1 : 0}&loadMore=${loadMore ? 1 : 0}` +
      (tl ? `&translateLang=${encodeURIComponent(tl)}` : '');
    const data = await this.requestJson(http.RequestMethod.GET, qs, undefined, undefined, undefined, 28000);
    const posts: PostData[] = [];
    for (const raw of asArr(data['posts'])) {
      const p = this.hydratePost(raw);
      if (p) posts.push(p);
    }
    return {
      tab: cleanTab,
      posts,
      totalCached: getNum(data, 'totalCached'),
      updatedAt: getNum(data, 'updatedAt'),
      fromCache: getBool(data, 'fromCache'),
      hasMore: getBool(data, 'hasMore')
    };
  }

  async fetchTweetDetail(
    tweetId: string,
    refresh: boolean = false,
    translateLang: string = '',
    cursor: string = ''
  ): Promise<ThreadData | null> {
    const cleanId = (tweetId || '').replace(/[^0-9]/g, '');
    if (!cleanId) return null;
    const tl = (translateLang || '').trim();
    const cur = (cursor || '').trim();
    const data = await this.requestJson(
      http.RequestMethod.GET,
      `/api/v1/tweet/${cleanId}?refresh=${refresh ? 1 : 0}` +
        (cur ? `&cursor=${encodeURIComponent(cur)}` : '') +
        (tl ? `&translateLang=${encodeURIComponent(tl)}` : ''),
      undefined, undefined, undefined, 25000
    );
    const thread = new ThreadData(getStr(data, 'focalId') || cleanId);
    thread.focal = this.hydratePost(data['focal']);
    for (const rawAnc of asArr(data['ancestors'])) {
      const anc = this.hydratePost(rawAnc);
      if (anc) thread.ancestors.push(anc);
    }
    for (const rawRoot of asArr(data['roots'])) {
      const node = this.hydrateReplyNode(rawRoot);
      if (node) thread.roots.push(node);
    }
    thread.bottomCursor = getStr(data, 'bottomCursor');
    return thread;
  }

  async fetchProfile(
    handle: string,
    tab: number = 0,
    refresh: boolean = false,
    loadMore: boolean = false,
    offset: number = 0,
    limit: number = 60,
    translateLang: string = ''
  ): Promise<BridgeProfileResult> {
    const clean = (handle || '').replace(/^@/, '').trim();
    const tl = (translateLang || '').trim();
    const qs = `/api/v1/profile/${encodeURIComponent(clean)}?tab=${tab}&offset=${Math.max(0, offset)}&limit=${limit}` +
      `&refresh=${refresh ? 1 : 0}&loadMore=${loadMore ? 1 : 0}` +
      (tl ? `&translateLang=${encodeURIComponent(tl)}` : '');
    const data = await this.requestJson(http.RequestMethod.GET, qs, undefined, undefined, undefined, 25000);
    const posts: PostData[] = [];
    for (const raw of asArr(data['posts'])) {
      const p = this.hydratePost(raw);
      if (p) posts.push(p);
    }
    return {
      profile: this.hydrateProfile(data['profile']),
      posts,
      bottomCursor: getStr(data, 'bottomCursor'),
      totalCached: getNum(data, 'totalCached'),
      hasMore: getBool(data, 'hasMore')
    };
  }

  async fetchSearch(
    query: string,
    mode: string = 'top',
    loadMore: boolean = false,
    cursor: string = '',
    translateLang: string = ''
  ): Promise<BridgeSearchResult> {
    const tl = (translateLang || '').trim();
    const qs = `/api/v1/search?q=${encodeURIComponent(query)}&mode=${encodeURIComponent(mode)}&loadMore=${loadMore ? 1 : 0}` +
      (cursor ? `&cursor=${encodeURIComponent(cursor)}` : '') +
      (tl ? `&translateLang=${encodeURIComponent(tl)}` : '');
    const data = await this.requestJson(http.RequestMethod.GET, qs, undefined, undefined, undefined, 25000);
    const posts: PostData[] = [];
    for (const raw of asArr(data['posts'])) {
      const p = this.hydratePost(raw);
      if (p) posts.push(p);
    }
    const users: ProfileData[] = [];
    for (const rawU of asArr(data['users'])) {
      const u = this.hydrateProfile(rawU);
      if (u) users.push(u);
    }
    return { posts, users, bottomCursor: getStr(data, 'bottomCursor') };
  }

  private hydrateExploreTrend(raw: Object | null | undefined): ExploreTrendItem | null {
    const m = asMap(raw);
    if (!m) return null;
    const title = getStr(m, 'title');
    if (!title) return null;
    return {
      id: getStr(m, 'id') || title,
      rank: getNum(m, 'rank'),
      category: getStr(m, 'category'),
      title,
      meta: getStr(m, 'meta'),
      query: getStr(m, 'query') || title,
      thumbnail: this.rewriteMedia(getStr(m, 'thumbnail'))
    };
  }

  async fetchExplore(tab: string = 'for_you', refresh: boolean = false, translateLang: string = ''): Promise<BridgeExploreResult> {
    const tl = (translateLang || '').trim();
    const qs = `/api/v1/explore?tab=${encodeURIComponent(tab)}&refresh=${refresh ? 1 : 0}` +
      (tl ? `&translateLang=${encodeURIComponent(tl)}` : '');
    const data = await this.requestJson(http.RequestMethod.GET, qs, undefined, undefined, undefined, 25000);
    const tabs: ExploreTabItem[] = [];
    for (const rawT of asArr(data['tabs'])) {
      const tm = asMap(rawT);
      if (!tm) continue;
      const tid = getStr(tm, 'id');
      const label = getStr(tm, 'label');
      if (tid && label) tabs.push({ id: tid, label });
    }
    const trends: ExploreTrendItem[] = [];
    for (const rawTr of asArr(data['trends'])) {
      const tr = this.hydrateExploreTrend(rawTr);
      if (tr) trends.push(tr);
    }
    const posts: PostData[] = [];
    for (const rawP of asArr(data['posts'])) {
      const p = this.hydratePost(rawP);
      if (p) posts.push(p);
    }
    return {
      tab: getStr(data, 'tab') || tab,
      sectionTitle: getStr(data, 'sectionTitle'),
      tabs,
      hero: this.hydrateExploreTrend(data['hero']),
      trends,
      posts,
      updatedAt: getNum(data, 'updatedAt'),
      fromCache: getBool(data, 'fromCache')
    };
  }

  async translatePosts(items: BridgeTranslateItem[], targetLang: string): Promise<BridgeTranslationEntry[]> {
    const tl = (targetLang || '').trim();
    if (!tl || items.length === 0) return [];
    const payloadItems: Object[] = [];
    for (let i = 0; i < items.length && i < 30; i++) {
      const item = items[i];
      if (!item || !item.id || !item.text) continue;
      const row: Record<string, Object> = {
        'id': item.id,
        'text': item.text.slice(0, 1800)
      };
      payloadItems.push(row);
    }
    if (payloadItems.length === 0) return [];
    const body: Record<string, Object> = {
      'targetLang': tl,
      'items': payloadItems
    };
    const data = await this.requestJson(http.RequestMethod.POST, '/api/v1/translate', body, undefined, undefined, 18000);
    const out: BridgeTranslationEntry[] = [];
    for (const raw of asArr(data['translations'])) {
      const m = asMap(raw);
      if (!m) continue;
      const id = getStr(m, 'id');
      if (!id) continue;
      out.push({
        id,
        translation: getStr(m, 'translation'),
        translationLanguage: getStr(m, 'translationLanguage') || tl,
        sourceLanguage: getStr(m, 'sourceLanguage'),
        sameLanguage: getBool(m, 'sameLanguage'),
        fromCache: getBool(m, 'fromCache')
      });
    }
    return out;
  }

  async fetchNotifications(tab: number = 0, refresh: boolean = false, limit: number = 120, offset: number = 0): Promise<NotificationItem[]> {
    const qs = `/api/v1/notifications?tab=${tab}&refresh=${refresh ? 1 : 0}&limit=${Math.max(1, limit)}&offset=${Math.max(0, offset)}`;
    const data = await this.requestJson(http.RequestMethod.GET, qs, undefined, undefined, undefined, 25000);
    const items: NotificationItem[] = [];
    for (const raw of asArr(data['items'])) {
      const n = this.hydrateNotification(raw);
      if (n) items.push(n);
    }
    return items;
  }

  async fetchDmInbox(refresh: boolean = false): Promise<BridgeDmInboxResult> {
    const qs = `/api/v1/dm/conversations?refresh=${refresh ? 1 : 0}`;
    const data = await this.requestJson(http.RequestMethod.GET, qs, undefined, undefined, undefined, 40000);
    const out: DmConversation[] = [];
    for (const raw of asArr(data['conversations'])) {
      const c = this.hydrateDmConversation(raw);
      if (c) out.push(c);
    }
    return {
      conversations: out,
      e2eeUnlocked: getBool(data, 'e2eeUnlocked')
    };
  }

  async fetchDmConversations(refresh: boolean = false): Promise<DmConversation[]> {
    const res = await this.fetchDmInbox(refresh);
    return res.conversations;
  }

  async unlockDmE2ee(passcode: string): Promise<BridgeDmUnlockResult> {
    const body: Record<string, Object> = { 'passcode': (passcode || '').trim() };
    const data = await this.requestJson(http.RequestMethod.POST, '/api/v1/dm/unlock', body, undefined, undefined, 62000);
    const out: DmConversation[] = [];
    for (const raw of asArr(data['conversations'])) {
      const c = this.hydrateDmConversation(raw);
      if (c) out.push(c);
    }
    return {
      ok: getBool(data, 'ok'),
      unlocked: getBool(data, 'unlocked'),
      encryptedCount: getNum(data, 'encryptedCount'),
      conversations: out,
      error: getStr(data, 'error')
    };
  }

  async fetchDmMessages(
    convId: string,
    refresh: boolean = false,
    limit: number = 120,
    beforeTs: number = 0
  ): Promise<BridgeDmMessagesResult> {
    const qs = `/api/v1/dm/conversations/${encodeURIComponent(convId)}/messages?refresh=${refresh ? 1 : 0}` +
      `&limit=${Math.max(1, limit)}` +
      (beforeTs > 0 ? `&beforeTs=${Math.floor(beforeTs)}` : '');
    const data = await this.requestJson(http.RequestMethod.GET, qs, undefined, undefined, undefined, 45000);
    const out: DmMessage[] = [];
    for (const raw of asArr(data['messages'])) {
      const m = this.hydrateDmMessage(raw);
      if (m) out.push(m);
    }
    return {
      conversationId: getStr(data, 'conversationId') || convId,
      messages: out,
      totalCached: getNum(data, 'totalCached') || out.length,
      hasOlder: getBool(data, 'hasOlder'),
      backfillInProgress: getBool(data, 'backfillInProgress'),
      fullySynced: getBool(data, 'fullySynced'),
      pagesFetched: getNum(data, 'pagesFetched'),
      fromCache: getBool(data, 'fromCache'),
      locked: getBool(data, 'locked'),
      e2eeUnlocked: getBool(data, 'e2eeUnlocked')
    };
  }

  async performAction(
    action: string,
    tweetId: string = '',
    text: string = '',
    handle: string = '',
    mediaIds: string[] = [],
    quoteUrl: string = '',
    userId: string = ''
  ): Promise<BridgeActionResult> {
    const payload: Record<string, Object> = {};
    if (tweetId) payload['tweetId'] = tweetId;
    if (text) payload['text'] = text;
    if (handle) payload['handle'] = handle;
    if (userId) payload['userId'] = userId;
    if (quoteUrl) payload['quoteUrl'] = quoteUrl;
    if (mediaIds && mediaIds.length > 0) payload['mediaIds'] = mediaIds;
    const isComposeAction = action === 'tweet' || action === 'reply' || action === 'quote';
    const timeoutMs = isComposeAction ? 55000 : 25000;
    const startedAt = Date.now();
    try {
      const data = await this.requestJson(http.RequestMethod.POST, `/api/v1/actions/${encodeURIComponent(action)}`, payload, undefined, undefined, timeoutMs);
      const res: BridgeActionResult = {
        ok: getBool(data, 'ok'),
        tweetId: getStr(data, 'tweetId'),
        userId: getStr(data, 'userId'),
        handle: getStr(data, 'handle'),
        detail: getStr(data, 'detail')
      };
      if (isComposeAction || !res.ok) {
        hilog.warn(0, 'QyxBridge', 'performAction action=%{public}s target=%{public}s ok=%{public}s tweetId=%{public}s detail=%{public}s ms=%{public}d',
          action, tweetId || '-', res.ok ? 'true' : 'false', res.tweetId || '-', res.detail || '-', Date.now() - startedAt);
      }
      return res;
    } catch (err) {
      hilog.warn(0, 'QyxBridge', 'performAction error action=%{public}s target=%{public}s ms=%{public}d err=%{public}s',
        action, tweetId || '-', Date.now() - startedAt, (err as Error)?.message || String(err));
      throw err as Error;
    }
  }

  async uploadMedia(dataBase64: string, mimeType: string, mediaCategory: string = ''): Promise<BridgeMediaUploadResult> {
    const payload: Record<string, Object> = {
      'dataBase64': dataBase64,
      'mimeType': mimeType || 'image/jpeg'
    };
    if (mediaCategory) payload['mediaCategory'] = mediaCategory;
    const data = await this.requestJson(http.RequestMethod.POST, '/api/v1/media/upload', payload, undefined, undefined, 60000);
    return {
      ok: getBool(data, 'ok'),
      mediaId: getStr(data, 'mediaId'),
      detail: getStr(data, 'error') || getStr(data, 'detail')
    };
  }

  async savePushConfig(cfg: BridgePushConfigPayload, overrideUrl?: string, overrideToken?: string): Promise<boolean> {
    const data = await this.requestJson(http.RequestMethod.PUT, '/api/v1/push/config', cfg as Object, overrideUrl, overrideToken, 12000);
    return getBool(data, 'ok');
  }

  async sendTestPush(cfg: BridgePushConfigPayload, overrideUrl?: string, overrideToken?: string): Promise<string> {
    const data = await this.requestJson(http.RequestMethod.POST, '/api/v1/push/test', cfg as Object, overrideUrl, overrideToken, 15000);
    return getBool(data, 'ok') ? 'ok' : (getStr(data, 'detail') || 'failed');
  }

  async syncQidPushState(payload: BridgeQidSyncPayload, overrideUrl?: string, overrideToken?: string): Promise<boolean> {
    const data = await this.requestJson(http.RequestMethod.POST, '/api/v1/qid/sync', payload as Object, overrideUrl, overrideToken, 12000);
    return getBool(data, 'ok');
  }

  async exchangeVpsQidAuthCode(
    code: string,
    codeVerifier: string,
    redirectUri: string,
    autoEnablePush: boolean = true,
    overrideUrl?: string,
    overrideToken?: string
  ): Promise<BridgeQidExchangeResult> {
    const body: Record<string, Object> = {
      'code': code,
      'codeVerifier': codeVerifier,
      'redirectUri': redirectUri,
      'autoEnablePush': autoEnablePush
    };
    const data = await this.requestJson(http.RequestMethod.POST, '/api/v1/qid/exchange-vps-token', body, overrideUrl, overrideToken, 15000);
    return {
      ok: getBool(data, 'ok'),
      qidSub: getStr(data, 'qidSub'),
      qidEmail: getStr(data, 'qidEmail'),
      hasRefreshToken: getBool(data, 'hasRefreshToken'),
      pushEnabled: getBool(data, 'pushEnabled')
    };
  }

  async logoutQidPush(overrideUrl?: string, overrideToken?: string): Promise<void> {
    const emptyBody: Record<string, Object> = {};
    await this.requestJson(http.RequestMethod.POST, '/api/v1/qid/logout', emptyBody, overrideUrl, overrideToken, 10000);
  }

  private hydrateClientTokenItem(raw: Object): BridgeClientTokenItem | null {
    const m = asMap(raw);
    if (!m) return null;
    const id = getStr(m, 'id');
    if (!id) return null;
    return {
      id,
      label: getStr(m, 'label') || '其他终端',
      prefix: getStr(m, 'prefix'),
      last4: getStr(m, 'last4'),
      qidSub: getStr(m, 'qidSub'),
      createdAt: getNum(m, 'createdAt'),
      lastUsedAt: getNum(m, 'lastUsedAt'),
      qidVerifiedAt: getNum(m, 'qidVerifiedAt')
    };
  }

  private hydrateClientTokenList(rawArr: Object[]): BridgeClientTokenItem[] {
    const out: BridgeClientTokenItem[] = [];
    for (let i = 0; i < rawArr.length; i++) {
      const item = this.hydrateClientTokenItem(rawArr[i]);
      if (item) out.push(item);
    }
    return out;
  }

  async listClientTokens(overrideUrl?: string, overrideToken?: string): Promise<BridgeClientTokensResult> {
    const data = await this.requestJson(http.RequestMethod.GET, '/api/v1/tokens', undefined, overrideUrl, overrideToken, 12000, '');
    return {
      ok: getBool(data, 'ok'),
      isMasterToken: getBool(data, 'isMasterToken'),
      currentTokenId: getStr(data, 'currentTokenId'),
      qidSub: getStr(data, 'qidSub'),
      tokens: this.hydrateClientTokenList(asArr(data['tokens'])),
      error: getStr(data, 'error')
    };
  }

  async createClientToken(
    label: string = '',
    overrideUrl?: string,
    overrideToken?: string
  ): Promise<BridgeCreateTokenResult> {
    const body: Record<string, Object> = {
      'label': (label || '').trim().slice(0, 40)
    };
    const data = await this.requestJson(http.RequestMethod.POST, '/api/v1/tokens', body, overrideUrl, overrideToken, 12000, '');
    const rawItem = data['item'];
    return {
      ok: getBool(data, 'ok'),
      token: getStr(data, 'token'),
      item: rawItem ? this.hydrateClientTokenItem(rawItem) : null,
      tokens: this.hydrateClientTokenList(asArr(data['tokens'])),
      error: getStr(data, 'error')
    };
  }

  async revokeClientToken(
    tokenId: string,
    overrideUrl?: string,
    overrideToken?: string
  ): Promise<BridgeClientTokenItem[]> {
    const body: Record<string, Object> = {
      'id': (tokenId || '').trim()
    };
    const data = await this.requestJson(http.RequestMethod.POST, '/api/v1/tokens/revoke', body, overrideUrl, overrideToken, 12000, '');
    return this.hydrateClientTokenList(asArr(data['tokens']));
  }

  async sendDmMessage(
    convId: string,
    text: string,
    replyToMessageId: string = '',
    mediaId: string = ''
  ): Promise<BridgeDmSendResult> {
    const body: Record<string, Object> = {
      'convId': convId,
      'text': text
    };
    if (replyToMessageId) body['replyToMessageId'] = replyToMessageId;
    if (mediaId) body['mediaId'] = mediaId;
    const data = await this.requestJson(http.RequestMethod.POST, '/api/v1/dm/send', body, undefined, undefined, 45000);
    return {
      ok: getBool(data, 'ok'),
      messageId: getStr(data, 'messageId'),
      conversationId: getStr(data, 'conversationId') || convId
    };
  }

  async deleteDmMessage(convId: string, messageId: string): Promise<boolean> {
    const body: Record<string, Object> = {
      'convId': convId,
      'messageId': messageId
    };
    const data = await this.requestJson(http.RequestMethod.POST, '/api/v1/dm/delete', body, undefined, undefined, 15000);
    return getBool(data, 'ok');
  }

  async markDmRead(convId: string, lastReadEventId: string = ''): Promise<boolean> {
    const body: Record<string, Object> = { 'convId': convId };
    if (lastReadEventId) body['lastReadEventId'] = lastReadEventId;
    const data = await this.requestJson(http.RequestMethod.POST, '/api/v1/dm/read', body, undefined, undefined, 12000);
    return getBool(data, 'ok');
  }

  async sendDmReaction(convId: string, messageId: string, emoji: string, remove: boolean = false): Promise<boolean> {
    const body: Record<string, Object> = {
      'convId': convId,
      'messageId': messageId,
      'emoji': emoji,
      'remove': remove
    };
    const method = remove ? http.RequestMethod.DELETE : http.RequestMethod.POST;
    const data = await this.requestJson(method, '/api/v1/dm/reaction', body, undefined, undefined, 35000);
    return getBool(data, 'ok');
  }

  private parseCloudLoginResponse(data: JsonMap): BridgeCloudLoginResult {
    const sess = asMap(data['session']);
    return {
      ok: getBool(data, 'ok'),
      status: getStr(data, 'status') || (getBool(data, 'ok') ? 'signed_in' : 'error'),
      sessionId: getStr(data, 'sessionId'),
      challengeType: getStr(data, 'challengeType'),
      prompt: getStr(data, 'prompt'),
      message: getStr(data, 'message') || getStr(data, 'error'),
      choices: getStrArr(data, 'choices'),
      canSwitchMethod: getBool(data, 'canSwitchMethod'),
      switchMethodLabel: getStr(data, 'switchMethodLabel'),
      handle: getStr(sess, 'handle'),
      name: getStr(sess, 'name'),
      avatar: getStr(sess, 'avatar'),
      seededPosts: getNum(data, 'seededPosts')
    };
  }

  async startCloudLogin(
    identifier: string,
    password: string,
    overrideUrl?: string,
    overrideToken?: string,
    addAccount: boolean = true
  ): Promise<BridgeCloudLoginResult> {
    const body: Record<string, Object> = {
      'identifier': (identifier || '').trim(),
      'password': password || '',
      'addAccount': addAccount
    };
    const data = await this.requestJson(
      http.RequestMethod.POST,
      '/api/v1/auth/login/start',
      body,
      overrideUrl,
      overrideToken,
      60000,
      ''
    );
    return this.parseCloudLoginResponse(data);
  }

  async submitCloudLoginChallenge(
    sessionId: string,
    answer: string,
    overrideUrl?: string,
    overrideToken?: string,
    action: string = ''
  ): Promise<BridgeCloudLoginResult> {
    const body: Record<string, Object> = {
      'sessionId': sessionId,
      'answer': (answer || '').trim()
    };
    if (action) {
      body['action'] = action;
    }
    const data = await this.requestJson(
      http.RequestMethod.POST,
      '/api/v1/auth/login/submit',
      body,
      overrideUrl,
      overrideToken,
      60000
    );
    return this.parseCloudLoginResponse(data);
  }

  async cancelCloudLogin(overrideUrl?: string, overrideToken?: string): Promise<void> {
    const emptyBody: Record<string, Object> = {};
    await this.requestJson(
      http.RequestMethod.POST,
      '/api/v1/auth/login/cancel',
      emptyBody,
      overrideUrl,
      overrideToken,
      10000
    ).catch(() => {});
  }

  async checkPublicHealth(serverUrl: string): Promise<boolean> {
    const base = normalizeBridgeUrl(serverUrl);
    if (!base) return false;
    const client = http.createHttp();
    try {
      const resp = await client.request(base + '/api/v1/health', {
        method: http.RequestMethod.GET,
        header: { 'Accept': 'application/json' },
        connectTimeout: 8000,
        readTimeout: 8000
      });
      return resp.responseCode >= 200 && resp.responseCode < 300;
    } catch (_) {
      return false;
    } finally {
      client.destroy();
    }
  }
}
