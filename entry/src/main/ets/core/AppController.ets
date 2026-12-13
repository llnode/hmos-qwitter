import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { webview } from '@kit.ArkWeb';
import { pasteboard } from '@kit.BasicServicesKit';
import { fileIo } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { QmartBugSdk } from '@qmart/bug-sdk';
import { DEFAULT_ACCENT, DEFAULT_TAB_HEIGHT, DEFAULT_TAB_MATERIAL } from '../data/AppearancePreferences';
import {
  BRIDGE_ACCOUNTS_SYNC_SEQ_KEY,
  BRIDGE_ACTIVE_ACCOUNT_KEY,
  BRIDGE_API_UPDATE_AVAILABLE_KEY,
  BRIDGE_OTA_CAPABLE_KEY,
  BRIDGE_REMOTE_API_VERSION_KEY,
  BRIDGE_SSH_HOST_KEY,
  BRIDGE_SSH_PASSWORD_KEY,
  BRIDGE_SSH_USER_KEY,
  buildBridgeMediaProxyUrl,
  saveBridgeSettings,
  unwrapBridgeMediaUrl
} from '../data/BridgePreferences';
import {
  BUNDLED_BRIDGE_API_VERSION,
  hasSavedVpsSshCredentials,
  isBridgeApiUpgradeAvailable,
  upgradeBridgeServiceViaSsh
} from './VpsDeployService';
import {
  isCompactLandscape,
  PC_DECOR_HEIGHT_VP,
  PC_DECOR_RIGHT_AVOID_VP,
  shouldUseSideRail,
  shouldUseSplitPane
} from './DisplayLayoutPolicy';
import { WindowDisplayAdapter } from './WindowDisplayAdapter';
import { CachedAccount, CacheStore } from './CacheStore';
import {
  BridgeAccountInfo,
  BridgeAccountsResult,
  BridgeActionResult,
  BridgeDmInboxResult,
  BridgeDmMessagesResult,
  BridgeDmUnlockResult,
  BridgeExploreResult,
  BridgeHomeResult,
  BridgeProfileResult,
  BridgeSearchResult,
  BridgeStatusInfo,
  BridgeSyncResult,
  BridgeTranslateItem,
  BridgeTranslationEntry,
  ExploreTrendItem,
  RemoteBridgeClient
} from './RemoteBridgeClient';
import {
  linkFeedThreads,
  mergeFeedLists,
  PostData,
  ProfileData,
  QuotedData,
  ReplyTreeNode,
  ThreadData
} from './FeedModels';
import { DEFAULT_FEED_DENSITY, FeedDensity } from './FeedDensityPolicy';
import {
  DmConversation,
  DmMessage,
  DmReaction,
  extractParticipantUserIds,
  mergeDmConversations,
  mergeDmMessages,
  parseDmRestPayload,
  parseXChatUsersGraphQL,
  toggleReactionOnMessage,
  XChatUserInfo
} from './DirectMessageNormalizer';
import { QidPushService } from './QidPushService';
import {
  mergeNotificationLists,
  NotificationItem,
  NotificationKind,
  parseNotificationsGraphQL,
  parseNotificationsV2Rest
} from './NotificationsNormalizer';
import { parseTimelineGraphQL, parseTweetByRestIdGraphQL, parseTweetDetailGraphQL } from './GraphQLNormalizer';
import { IncrementalDataSource } from './IncrementalDataSource';
import { legacyProfileToProfileData, snapshotToFeedPosts, snapshotToThread } from './LegacyBridge';
import { PostReactiveState, PostStateRegistry } from './PostInteractionStore';
import { AuthProbeResult, GqlMessage, XSessionEngine } from './XSessionEngine';
import { ReaderStore } from '../data/ReaderStore';
import { DiscoveryRow } from '../web/Discovery';
import { SessionReset } from '../web/SessionReset';
import { chatConversationUrl, InboxPage, InboxRow } from '../web/InboxPage';
import { PostAttachment } from '../web/PostComposerMedia';
import { normalizeSearchMode, searchModeFilter, Snapshot, X_LOGIN, X_ORIGIN } from '../web/XPage';
import { VideoDeckController } from '../video/VideoDeckController';
import { VideoPrefetcher } from '../video/VideoPrefetcher';
import { VideoRelayServer } from '../video/VideoRelayServer';

const TAG = 'QyxAppCtrl';
const MAX_DM_CACHE_CONVERSATIONS = 30;
const MAX_DETAIL_STACK = 12;
const MAX_PROFILE_STACK = 16;
const MAX_SEEDED_VIDEOS = 200;

@ObservedV2
export class UiThemeState {
  @Trace accent: string = DEFAULT_ACCENT;
  @Trace accentInk: string = DEFAULT_ACCENT;
  @Trace launcherIcon: string = '';
  @Trace locale: string = 'zh-Hans';
  @Trace translationLanguage: string = '';
  @Trace imageQuality: string = 'orig';
  @Trace videoQuality: string = '';
  @Trace statusInset: number = 0;
  @Trace bottomInset: number = 0;
  @Trace leftInset: number = 0;
  @Trace rightInset: number = 0;
  @Trace keyboardInset: number = 0;
  @Trace tabHeight: number = DEFAULT_TAB_HEIGHT;
  @Trace tabLabels: boolean = false;
  @Trace tabMaterial: number = DEFAULT_TAB_MATERIAL;
  @Trace feedDensity: FeedDensity = DEFAULT_FEED_DENSITY;
  @Trace composeGrip: boolean = false;
  @Trace foreground: boolean = true;
  @Trace viewportWidth: number = 0;
  @Trace viewportHeight: number = 0;
  @Trace bigScreenLandscape: boolean = false;
  @Trace externalCastDetected: boolean = false;
  @Trace pcBorderless: boolean = false;
  @Trace dark: boolean = false;
  @Trace bridgeActive: boolean = false;
  @Trace activeOverlay: string = 'none'; // 'none' | 'detail' | 'profile'

  @Computed
  get sideRail(): boolean {
    return shouldUseSideRail(this.viewportWidth, this.viewportHeight);
  }

  @Computed
  get splitPane(): boolean {
    return shouldUseSplitPane(this.viewportWidth, this.viewportHeight);
  }

  @Computed
  get compact(): boolean {
    return isCompactLandscape(this.viewportWidth, this.viewportHeight);
  }

  usesSideRail(): boolean {
    return this.sideRail;
  }

  usesSplitPane(): boolean {
    return this.splitPane;
  }

  compactLandscape(): boolean {
    return this.compact;
  }

  pcDecorHeight(): number {
    return this.pcBorderless ? PC_DECOR_HEIGHT_VP : 0;
  }

  pcRightAvoid(atWindowRightEdge: boolean = true): number {
    return this.pcBorderless && atWindowRightEdge ? PC_DECOR_RIGHT_AVOID_VP : 0;
  }
}

@ObservedV2
export class HomeFeedState {
  @Trace activeTab: number = 0;
  @Trace loading: boolean = true;
  @Trace refreshing0: boolean = false;
  @Trace refreshing1: boolean = false;
  @Trace loadingMore0: boolean = false;
  @Trace loadingMore1: boolean = false;
  @Trace newPostCount: number = 0;
  @Trace errorText: string = '';
  @Trace count0: number = 0;
  @Trace count1: number = 0;
  @Trace scrollToTopSeq: number = 0;
  @Trace refreshTriggerSeq: number = 0;
  readonly sources: IncrementalDataSource<PostData>[] = [
    new IncrementalDataSource<PostData>(
      (p: PostData) => p.id,
      (p: PostData) => p.id + ':' + p.rev.toString() + ':' + (p.connectedAbove ? '1' : '0') + (p.connectedBelow ? '1' : '0')
    ),
    new IncrementalDataSource<PostData>(
      (p: PostData) => p.id,
      (p: PostData) => p.id + ':' + p.rev.toString() + ':' + (p.connectedAbove ? '1' : '0') + (p.connectedBelow ? '1' : '0')
    )
  ];
  pendingNewPosts: PostData[] = [];

  isLoadingMore(tab: number): boolean {
    return tab === 1 ? this.loadingMore1 : this.loadingMore0;
  }

  setLoadingMore(tab: number, val: boolean): void {
    if (tab === 1) this.loadingMore1 = val;
    else this.loadingMore0 = val;
  }

  isRefreshing(tab: number): boolean {
    return tab === 1 ? this.refreshing1 : this.refreshing0;
  }

  setRefreshing(tab: number, val: boolean): void {
    if (tab === 1) this.refreshing1 = val;
    else this.refreshing0 = val;
  }

  get refreshing(): boolean {
    return this.refreshing0 || this.refreshing1;
  }

  set refreshing(val: boolean) {
    if (!val) {
      this.refreshing0 = false;
      this.refreshing1 = false;
    } else if (this.activeTab === 1) {
      this.refreshing1 = true;
    } else {
      this.refreshing0 = true;
    }
  }
}

export class DetailFrame {
  focalId: string = '';
  focal: PostData | null = null;
  thread: ThreadData | null = null;

  constructor(focalId: string, focal: PostData | null) {
    this.focalId = focalId;
    this.focal = focal;
  }
}

export class ProfileFrame {
  handle: string = '';
  activeTab: string = '';
  mediaFilter: string = 'all';

  constructor(handle: string, activeTab: string = '', mediaFilter: string = 'all') {
    this.handle = handle;
    this.activeTab = activeTab;
    this.mediaFilter = mediaFilter;
  }
}

@ObservedV2
export class DetailState {
  @Trace open: boolean = false;
  @Trace focalId: string = '';
  @Trace focal: PostData | null = null;
  @Trace ancestors: PostData[] = [];
  @Trace replyCount: number = 0;
  @Trace loading: boolean = false;
  @Trace refreshing: boolean = false;
  @Trace loadingMore: boolean = false;
  @Trace errorText: string = '';
  @Trace expandedRev: number = 0;
  readonly expandedReplyIds: Set<string> = new Set();
  readonly repliesSource: IncrementalDataSource<ReplyTreeNode> =
    new IncrementalDataSource<ReplyTreeNode>(
      (n: ReplyTreeNode) => n.post.id,
      (n: ReplyTreeNode) => n.post.id + ':' + n.post.rev.toString() + ':' + n.descendantCount().toString()
    );

  isReplyExpanded(id: string): boolean {
    const _v = this.expandedRev;
    return _v >= 0 && this.expandedReplyIds.has(id);
  }

  toggleReplyExpanded(id: string): void {
    if (!id) return;
    if (this.expandedReplyIds.has(id)) {
      this.expandedReplyIds.delete(id);
    } else {
      this.expandedReplyIds.add(id);
    }
    this.expandedRev++;
  }
}

@ObservedV2
export class ProfileState {
  @Trace open: boolean = false;
  @Trace handle: string = '';
  @Trace profile: ProfileData | null = null;
  @Trace activeTab: string = '';
  @Trace mediaFilter: string = 'all'; // 'all' | 'photos' | 'videos'
  @Trace loading: boolean = false;
  @Trace refreshing: boolean = false;
  @Trace loadingMore: boolean = false;
  @Trace errorText: string = '';
  @Trace postCount: number = 0;
  rawPosts: PostData[] = [];
  readonly postsSource: IncrementalDataSource<PostData> =
    new IncrementalDataSource<PostData>((p: PostData) => p.id);
}

@ObservedV2
export class SearchState {
  @Trace query: string = '';
  @Trace submittedQuery: string = '';
  @Trace mode: string = 'top';
  @Trace loading: boolean = false;
  @Trace loadingMore: boolean = false;
  @Trace errorText: string = '';
  @Trace postCount: number = 0;
  @Trace userCount: number = 0;
  @Trace exploreTab: string = 'for_you';
  @Trace exploreSectionTitle: string = '为你推荐';
  @Trace exploreHero: ExploreTrendItem | null = null;
  @Trace exploreTrends: ExploreTrendItem[] = [];
  @Trace explorePostCount: number = 0;
  @Trace exploreLoading: boolean = false;
  @Trace exploreRefreshing: boolean = false;
  @Trace exploreError: string = '';
  readonly postsSource: IncrementalDataSource<PostData> =
    new IncrementalDataSource<PostData>((p: PostData) => p.id);
  readonly usersSource: IncrementalDataSource<ProfileData> =
    new IncrementalDataSource<ProfileData>((u: ProfileData) => u.handle.toLowerCase());
  readonly explorePostsSource: IncrementalDataSource<PostData> =
    new IncrementalDataSource<PostData>((p: PostData) => p.id);
}

@ObservedV2
export class NotificationsState {
  @Trace categoryIndex: number = 0; // 0=all, 1=verified, 2=mentions
  @Trace loading0: boolean = false;
  @Trace loading1: boolean = false;
  @Trace loading2: boolean = false;
  @Trace refreshing0: boolean = false;
  @Trace refreshing1: boolean = false;
  @Trace refreshing2: boolean = false;
  @Trace loadingMore: boolean = false;
  @Trace errorText: string = '';
  @Trace count0: number = 0;
  @Trace count1: number = 0;
  @Trace count2: number = 0;
  readonly sources: IncrementalDataSource<NotificationItem>[] = [
    new IncrementalDataSource<NotificationItem>((n: NotificationItem) => n.id),
    new IncrementalDataSource<NotificationItem>((n: NotificationItem) => n.id),
    new IncrementalDataSource<NotificationItem>((n: NotificationItem) => n.id)
  ];

  isLoading(index: number = this.categoryIndex): boolean {
    if (index === 1) return this.loading1;
    if (index === 2) return this.loading2;
    return this.loading0;
  }

  setLoading(index: number, val: boolean): void {
    if (index === 1) this.loading1 = val;
    else if (index === 2) this.loading2 = val;
    else this.loading0 = val;
  }

  get loading(): boolean {
    return this.isLoading(this.categoryIndex);
  }

  set loading(val: boolean) {
    if (!val) {
      this.loading0 = false;
      this.loading1 = false;
      this.loading2 = false;
    } else {
      this.setLoading(this.categoryIndex, true);
    }
  }

  get refreshing(): boolean {
    return this.refreshing0 || this.refreshing1 || this.refreshing2;
  }

  set refreshing(val: boolean) {
    if (!val) {
      this.refreshing0 = false;
      this.refreshing1 = false;
      this.refreshing2 = false;
    } else if (this.categoryIndex === 1) {
      this.refreshing1 = true;
    } else if (this.categoryIndex === 2) {
      this.refreshing2 = true;
    } else {
      this.refreshing0 = true;
    }
  }

  categoryPath(index: number = this.categoryIndex): string {
    if (index === 1) return '/notifications/verified';
    if (index === 2) return '/notifications/mentions';
    return '/notifications';
  }

  countFor(index: number): number {
    if (index === 1) return this.count1;
    if (index === 2) return this.count2;
    return this.count0;
  }

  setCount(index: number, count: number): void {
    if (index === 1) this.count1 = count;
    else if (index === 2) this.count2 = count;
    else this.count0 = count;
  }
}

@ObservedV2
export class ChatState {
  @Trace chatEverOpened: boolean = false;
  @Trace loading: boolean = false;
  @Trace refreshing: boolean = false;
  @Trace locked: boolean = false;
  @Trace e2eeUnlocked: boolean = false;
  @Trace e2eeUnlocking: boolean = false;
  @Trace embeddedChat: boolean = false;
  @Trace interactiveWeb: boolean = false;
  @Trace sending: boolean = false;
  @Trace errorText: string = '';
  @Trace conversationCount: number = 0;
  @Trace activeConversation: DmConversation | null = null;
  @Trace messageCount: number = 0;
  @Trace messagesLoading: boolean = false;
  @Trace loadingOlderMessages: boolean = false;
  @Trace hasOlderMessages: boolean = false;
  @Trace backfillInProgress: boolean = false;
  @Trace fullySynced: boolean = false;
  @Trace totalCachedMessages: number = 0;
  readonly conversationsSource: IncrementalDataSource<DmConversation> =
    new IncrementalDataSource<DmConversation>((c: DmConversation) => c.id);
  readonly messagesSource: IncrementalDataSource<DmMessage> =
    new IncrementalDataSource<DmMessage>(
      (m: DmMessage) => m.id,
      (m: DmMessage) => m.id + ':' + (m.pending ? '1' : '0') + ':' + m.text + ':' +
        m.reactions.map((r: DmReaction) => r.emoji + (r.mine ? '*' : '')).join(',')
    );
}

@ObservedV2
export class ComposeState {
  @Trace open: boolean = false;
  @Trace replyTarget: PostData | null = null;
  @Trace quoteTarget: PostData | null = null;
  @Trace seq: number = 0;
  @Trace submitting: boolean = false;
}

export type PostMenuKind = 'delete' | 'follow' | 'mute' | 'block' | 'quote';

export interface PostMenuAction {
  token: string;
  postId: string;
  handle: string;
  statusPath: string;
  kind: PostMenuKind;
}

@ObservedV2
export class PostMenuState {
  @Trace active: boolean = false;
  @Trace action: PostMenuAction | null = null;
}

@ObservedV2
export class PhotoOverlayState {
  @Trace open: boolean = false;
  @Trace photos: string[] = [];
  @Trace index: number = 0;
}

@ObservedV2
export class WebSheetState {
  @Trace open: boolean = false;
  @Trace title: string = '';
  @Trace url: string = '';
  @Trace isLogin: boolean = false;
}

@ObservedV2
export class SessionState {
  @Trace signedIn: boolean = false;
  @Trace needsLogin: boolean = false;
  @Trace activeNavTab: number = 0; // 0=Home, 1=Search, 2=Notifications, 3=Chat
  @Trace drawerOpen: boolean = false;
  @Trace settingsOpen: boolean = false;
  @Trace ownUserId: string = '';
  @Trace ownHandle: string = '';
  @Trace ownName: string = '';
  @Trace ownAvatar: string = '';
  @Trace ownProfile: ProfileData | null = null;
  @Trace accounts: CachedAccount[] = [];
  @Trace cloudAccounts: BridgeAccountInfo[] = [];
  @Trace switchingAccount: string = '';
  @Trace toastText: string = '';
}

@ObservedV2
export class BridgeUpgradeState {
  @Trace remoteVersion: string = '';
  @Trace targetVersion: string = BUNDLED_BRIDGE_API_VERSION;
  @Trace updateAvailable: boolean = false;
  @Trace otaCapable: boolean = false;
  @Trace hasServerInfo: boolean = false;
  // 'idle' | 'prompt' | 'upgrading' | 'done' | 'error'
  @Trace phase: string = 'idle';
  @Trace stage: string = '';
  @Trace errorText: string = '';
  @Trace dismissedForVersion: string = '';
}

function extractFocalIdFromGqlUrl(rawUrl: string): string {
  if (!rawUrl) return '';
  try {
    const varIdx = rawUrl.indexOf('variables=');
    if (varIdx >= 0) {
      let encoded = rawUrl.slice(varIdx + 10);
      const amp = encoded.indexOf('&');
      if (amp >= 0) encoded = encoded.slice(0, amp);
      const decoded = decodeURIComponent(encoded);
      const m = /"focalTweetId"\s*:\s*"(\d{1,24})"/.exec(decoded);
      if (m) return m[1];
    }
  } catch (_) {}
  const fallback = /focalTweetId(?:%22|")(?::|%3A)(?:%22|")(\d{1,24})/i.exec(rawUrl);
  return fallback ? fallback[1] : '';
}

function extractUserIdFromGqlUrl(rawUrl: string): string {
  if (!rawUrl) return '';
  try {
    const varIdx = rawUrl.indexOf('variables=');
    if (varIdx >= 0) {
      let encoded = rawUrl.slice(varIdx + 10);
      const amp = encoded.indexOf('&');
      if (amp >= 0) encoded = encoded.slice(0, amp);
      const decoded = decodeURIComponent(encoded);
      const m = /"userId"\s*:\s*"(\d{1,24})"/.exec(decoded);
      if (m) return m[1];
    }
  } catch (_) {}
  const fallback = /userId(?:%22|")(?::|%3A)(?:%22|")(\d{1,24})/i.exec(rawUrl);
  return fallback ? fallback[1] : '';
}

function mergeProfileData(existing: ProfileData | null, incoming: ProfileData): ProfileData {
  if (!existing || existing.handle.toLowerCase() !== incoming.handle.toLowerCase()) {
    return incoming;
  }
  const merged = new ProfileData();
  merged.userId = incoming.userId || existing.userId;
  merged.handle = incoming.handle || existing.handle;
  merged.name = incoming.name || existing.name;
  merged.avatar = incoming.avatar || existing.avatar;
  merged.banner = incoming.banner || existing.banner;
  merged.bio = incoming.bio || existing.bio;
  merged.verified = incoming.verified || existing.verified;
  merged.location = incoming.location || existing.location;
  merged.website = incoming.website || existing.website;
  merged.websiteUrl = incoming.websiteUrl || existing.websiteUrl;
  merged.birthday = incoming.birthday || existing.birthday;
  merged.joined = incoming.joined || existing.joined;
  merged.following = incoming.following || existing.following;
  merged.followers = incoming.followers || existing.followers;
  const incomingHasRelationship = Boolean(incoming.userId || incoming.bio || incoming.followers ||
    incoming.isFollowing || incoming.followedBy || incoming.isMuting || incoming.isBlocking);
  merged.isFollowing = incomingHasRelationship ? incoming.isFollowing : existing.isFollowing;
  merged.followedBy = incomingHasRelationship ? incoming.followedBy : existing.followedBy;
  merged.isMuting = incomingHasRelationship ? incoming.isMuting : existing.isMuting;
  merged.isBlocking = incomingHasRelationship ? incoming.isBlocking : existing.isBlocking;
  merged.followersPath = incoming.followersPath || existing.followersPath;
  merged.aboutPath = incoming.aboutPath || existing.aboutPath;
  merged.editPath = incoming.editPath || existing.editPath;
  merged.tabs = incoming.tabs.length > 0 ? incoming.tabs.slice() : existing.tabs.slice();
  return merged;
}

function normalizeDomConvId(rawId: string, path: string): string {
  const pathMatch = /\/(?:messages|i\/chat)\/([^/?#]+)/i.exec(path || '');
  if (pathMatch && pathMatch[1]) return pathMatch[1];
  if (rawId.startsWith('c:')) return rawId.slice(2);
  return rawId;
}

const MAX_AUTHOR_PROFILES = 300;
const MAX_PROFILE_POSTS_MEM = 40;
const RESERVED_X_PATHS = new Set<string>([
  'home', 'explore', 'notifications', 'messages', 'search', 'settings', 'bookmarks',
  'lists', 'compose', 'intent', 'login', 'logout', 'account', 'i', 'tos', 'privacy',
  'premium', 'grok', 'creators', 'spaces', 'communities', 'hashtag'
]);

function pathsEquivalent(a: string, b: string): boolean {
  const norm = (p: string): string => {
    const clean = (p || '').trim();
    if (!clean) return '';
    const qIdx = clean.indexOf('?');
    if (qIdx >= 0) {
      const base = clean.slice(0, qIdx).replace(/\/+$/, '') || '/';
      return base.toLowerCase() + clean.slice(qIdx);
    }
    return (clean.replace(/\/+$/, '') || '/').toLowerCase();
  };
  return norm(a) === norm(b);
}

function profileOpMatchesTab(op: string, activeTab: string): boolean {
  if (op === 'UserTweets') return activeTab === '';
  if (op === 'UserTweetsAndReplies') return activeTab === 'with_replies';
  if (op === 'UserMedia') return activeTab === 'media' || activeTab === 'photos' || activeTab === 'videos';
  if (op === 'UserHighlightsTweets') return activeTab === 'highlights';
  if (op === 'UserArticlesTweets') return activeTab === 'articles';
  if (op === 'UserReposts') return activeTab === 'reposts';
  if (op === 'Likes' || op === 'UserLikes') return activeTab === 'likes';
  return true;
}

export class AppController {
  readonly theme = new UiThemeState();
  readonly home = new HomeFeedState();
  readonly detail = new DetailState();
  readonly profile = new ProfileState();
  readonly search = new SearchState();
  readonly notifications = new NotificationsState();
  readonly chat = new ChatState();
  readonly compose = new ComposeState();
  readonly postMenu = new PostMenuState();
  readonly photoOverlay = new PhotoOverlayState();
  readonly webSheet = new WebSheetState();
  readonly sessionState = new SessionState();

  readonly postStates = new PostStateRegistry();
  readonly session = new XSessionEngine();
  readonly chatSession = new XSessionEngine();
  readonly videoFeedSession = new XSessionEngine();
  readonly cache = new CacheStore();
  readonly legacyStore = new ReaderStore();
  readonly videoPrefetcher = new VideoPrefetcher();
  readonly videoDeck: VideoDeckController = new VideoDeckController(this.videoPrefetcher);

  private context?: common.UIAbilityContext;
  private legacyStoreOpened: boolean = false;
  private readonly sessionReset = new SessionReset();
  private readonly detailStack: DetailFrame[] = [];
  private readonly profileStack: ProfileFrame[] = [];
  private readonly overlayHistory: Array<'detail' | 'profile'> = [];
  private currentThread: ThreadData | null = null;
  private detailLiveLoaded: boolean = false;
  private homeScrolledDown: boolean[] = [false, false];
  private homeLastVisibleIndex: number[] = [0, 0];
  private lastHomeLoadMoreAt: number[] = [0, 0];
  private homeAutoContinueHops: number[] = [0, 0];
  private homeRefreshRetryUsed: boolean[] = [false, false];
  private homeRefreshNewAccum: number[] = [0, 0];
  private homeRefreshSeenIds: string[][] = [[], []];
  private profileAutoContinueHops: number = 0;
  private searchAutoContinueHops: number = 0;
  private autoContinueTimer: number = -1;
  private pendingHomeTabAfterLoad: number = -1;
  private lastSearchPath: string = '';
  private webSheetReason: 'login' | 'compose' | 'chat' | 'other' = 'other';
  private chatHasRestApi: boolean = false;
  private readonly chatRestConvIds: Set<string> = new Set();
  private chatRedirectedToChatHost: boolean = false;
  private chatUsesXChat: boolean = false;
  private chatFallbackToIChatTried: boolean = false;
  private notifFallbackRetried: boolean = false;
  private pendingChatOpenKey: string = '';
  private lastDmSendConfirmedAt: number = 0;
  private pendingVideoSourcePostId: string = '';
  private videoSourceDetoured: boolean = false;
  private pendingVideoSourceTimer: number = -1;
  private accountSwitchMinHomeEpoch: number = 0;
  private awaitingAccountVerification: boolean = false;
  private accountVerifyTimer: number = -1;
  private deferredHomeTab: number = -1;
  private deferredHomePosts: PostData[] = [];
  private profileHeaderHydratedFromApi: boolean = false;
  private notifHasApi: boolean[] = [false, false, false];
  private readonly authorProfileCache: Map<string, ProfileData> = new Map();
  private readonly handleToUserId: Map<string, string> = new Map();
  private readonly profilePostsMemCache: Map<string, PostData[]> = new Map();
  private readonly interactionTokens: Map<string, number> = new Map();
  private interactionSeq: number = 0;
  private postMenuSeq: number = 0;

  private detailRequestEpoch: number = 0;
  private profileRequestEpoch: number = 0;
  private searchRequestEpoch: number = 0;
  private notifRequestEpoch: number = 0;

  private toastTimer: number = -1;
  private homeRefreshTimer: number = -1;
  private homeLoadMoreTimer: number = -1;
  private detailLoadTimer: number = -1;
  private detailLoadMoreTimer: number = -1;
  private profileLoadTimer: number = -1;
  private profileLoadMoreTimer: number = -1;
  private searchLoadTimer: number = -1;
  private searchLoadMoreTimer: number = -1;
  private notifRefreshTimer: number = -1;
  private notifLoadMoreTimer: number = -1;
  private profileFallbackRetried: boolean = false;
  private notifFallbackTimer: number = -1;
  private notifGeneration: number = 0;
  private chatReadTimer: number = -1;
  private chatSyncTimer: number = -1;
  private chatSyncFollowupTimer: number = -1;
  private chatGeneration: number = 0;
  private chatHarvestGen: number = 0;
  private readonly chatHarvestedConvIds: Set<string> = new Set();
  private readonly xchatUsersById: Map<string, XChatUserInfo> = new Map();
  private readonly xchatUsersByName: Map<string, XChatUserInfo> = new Map();
  private activeChatMountId: number = 0;
  private videoFeedTimer: number = -1;
  private videoFeedPumpTimer: number = -1;
  private videoFeedLoadDelayTimer: number = -1;
  private videoFeedPumpActive: boolean = false;
  private videoFeedParked: boolean = false;
  private videoFeedGeneration: number = 0;
  private videoFeedStage: number = 0; // 0=mediaViewer, 1=/i/video, 2=/home
  private videoFeedStallCount: number = 0;
  private videoFeedTotalAdded: number = 0;
  private videoFeedLastAddedAt: number = 0;
  private readonly seededVideoIds: Set<string> = new Set();
  private readonly dmMessagesCache: Map<string, DmMessage[]> = new Map();
  private activeRouteKind: string = 'home';
  readonly bridge: RemoteBridgeClient = new RemoteBridgeClient();
  readonly bridgeUpgrade: BridgeUpgradeState = new BridgeUpgradeState();
  private bridgeBootSeq: number = 0;
  private bridgeApiLastCheckAt: number = 0;
  private bridgeApiAutoTriedKey: string = '';
  private bridgeUpgradeDoneTimer: number = -1;
  private bridgeHomeReqSeq: number[] = [0, 0];
  private bridgeDetailReqSeq: number = 0;
  private bridgeProfileReqSeq: number = 0;
  private bridgeSearchReqSeq: number = 0;
  private bridgeExploreReqSeq: number = 0;
  private bridgeSearchCursor: string = '';
  private bridgeNotifReqSeq: number = 0;
  private bridgeChatReqSeq: number = 0;
  private bridgeDmBackfillTimer: number = -1;
  private readonly bridgeTranslatedKeys: Set<string> = new Set();
  private readonly bridgeTranslatingKeys: Set<string> = new Set();
  private localNotifBaselineSynced: boolean = false;
  private localDmBaselineSynced: boolean = false;

  async start(context: common.UIAbilityContext): Promise<void> {
    this.context = context;
    // Warm up local Keep-Alive video relay socket early so first video tap has 0ms server startup overhead.
    VideoRelayServer.shared().ensureOpen().catch(() => {});
    // Auto-park hidden Home & non-interactive Chat WebViews after feed settles to cut idle CPU/heat!
    this.session.setIdleParkEnabled(true);
    this.chatSession.setIdleParkEnabled(true);
    const shaderDir = AppStorage.get<string>('qyxShaderCacheDir') || '';
    this.videoDeck.configure(
      shaderDir,
      (post: PostData) => {
        if (!this.theme.foreground) return;
        if (this.theme.bridgeActive) {
          this.bridge.fetchTweetDetail(post.id, false).then((thread: ThreadData | null) => {
            if (!this.videoDeck.open) return;
            const focalSources = thread?.focal?.videoSources || [];
            if (focalSources.length > 0) {
              this.videoDeck.fulfillSources(post.id, focalSources);
              return;
            }
            const quotedSources = thread?.focal?.quotedPost?.videoSources || [];
            if (quotedSources.length > 0) {
              this.videoDeck.fulfillSources(post.id, quotedSources);
            }
          }).catch(() => {});
          return;
        }
        this.pendingVideoSourcePostId = post.id;
        this.videoSourceDetoured = true;
        this.clearPendingVideoSourceTimer();
        this.session.setForeground(true);
        this.session.navigate(post.statusPath());
        this.pendingVideoSourceTimer = setTimeout(() => {
          this.pendingVideoSourceTimer = -1;
          if (this.videoDeck.open && this.pendingVideoSourcePostId === post.id) {
            this.pendingVideoSourcePostId = '';
            this.syncSessionForegroundStates();
          }
        }, 6000);
      },
      () => this.requestMoreVideoRecommendations()
    );

    await Promise.all([
      this.cache.open(context),
      this.session.init(context, {
        onGql: (msg: GqlMessage, epoch: number) => this.handleGql(msg, epoch),
        onFallbackSnapshot: (snap: Snapshot, epoch: number, isLoadMore: boolean, isFastProbe?: boolean) =>
          this.handleFallbackSnapshot(snap, epoch, isLoadMore, isFastProbe === true),
        onRouteChanged: (path: string, search: string) => this.handleRouteChanged(path, search),
        onAuthChecked: (auth: AuthProbeResult) => this.handleAuth(auth),
        onNetworkError: (detail: string) => this.handleNetworkError(detail),
        onPageLoaded: (url: string) => this.handlePageLoaded(url),
        onHomeTabNeedsHome: (tabIndex: number) => {
          this.pendingHomeTabAfterLoad = tabIndex === 1 ? 1 : -1;
        }
      }),
      this.chatSession.init(context, {
        onGql: (msg: GqlMessage, _epoch: number) => this.handleChatApi(msg, true),
        onFallbackSnapshot: () => {},
        onRouteChanged: (path: string) => this.handleChatRouteChanged(path),
        onAuthChecked: (auth: AuthProbeResult) => this.handleAuth(auth),
        onNetworkError: (detail: string) => {
          QmartBugSdk.recordError(detail || 'Chat network error', 'AppController.chatSession');
          if (this.chat.conversationCount === 0) {
            this.chat.errorText = detail || '私信加载失败，请重试';
            this.chat.loading = false;
          }
          this.chat.refreshing = false;
        },
        onPageLoaded: (url: string) => this.handleChatPageLoaded(url),
        onXChatSync: (op: string) => this.handleXChatSync(op)
      }),
      this.videoFeedSession.init(context, {
        onGql: (msg: GqlMessage, _epoch: number) => this.handleVideoFeedGql(msg),
        onFallbackSnapshot: (snap: Snapshot, _epoch: number, _isLoadMore: boolean) =>
          this.handleVideoFeedSnapshot(snap),
        onRouteChanged: () => {},
        onAuthChecked: () => {},
        onNetworkError: () => this.escalateVideoFeedStage(),
        onPageLoaded: (url: string) => this.handleVideoFeedPageLoaded(url)
      })
    ]);

    const pendingReset = await this.sessionReset.open(context).catch(() => false);
    if (pendingReset) {
      // Clear ALL accounts & cached timelines when recovering from an interrupted logout!
      await this.cache.clearAllData();
      await this.legacyStore.clear(context).catch(() => {});
      await this.sessionReset.clear(this.session.controller).catch(() => {});
      this.sessionState.signedIn = false;
      this.sessionState.needsLogin = true;
      this.home.loading = false;
      return;
    }

    const useProxy = this.theme.bridgeActive && this.bridge.isProxyMediaEnabled();
    const bridgeUrl = this.bridge.getServerUrl();
    const bridgeTok = this.bridge.getToken();

    const remembered = await this.cache.loadAccounts();
    this.sessionState.accounts = remembered;
    if (remembered.length > 0 && !this.sessionState.ownHandle) {
      this.sessionState.ownHandle = remembered[0].handle;
      this.sessionState.ownName = remembered[0].name;
      this.sessionState.ownAvatar = remembered[0].avatar ?
        buildBridgeMediaProxyUrl(unwrapBridgeMediaUrl(remembered[0].avatar), bridgeUrl, bridgeTok, useProxy) : '';
      this.sessionState.ownUserId = remembered[0].userId || '';
      this.cache.setOwner(remembered[0].handle);
      this.legacyStore.setAccount(remembered[0].handle);
    }

    const cached0Raw = await this.cache.loadFeed(0);
    if (cached0Raw.length > 0) {
      const cached0 = cached0Raw.map((p: PostData) => this.rewritePostMediaUrls(p, useProxy, bridgeUrl, bridgeTok));
      this.postStates.syncPosts(cached0);
      this.home.sources[0].update(cached0);
      this.home.count0 = cached0.length;
      this.home.loading = false;
      this.sessionState.signedIn = true;
      this.prefetchVisibleHome(0);
    }
    const cached1Raw = await this.cache.loadFeed(1);
    if (cached1Raw.length > 0) {
      const cached1 = cached1Raw.map((p: PostData) => this.rewritePostMediaUrls(p, useProxy, bridgeUrl, bridgeTok));
      this.postStates.syncPosts(cached1);
      this.home.sources[1].update(cached1);
      this.home.count1 = cached1.length;
    }
  }

  ensureLegacyStoreOpen(): void {
    if (this.legacyStoreOpened || !this.context) return;
    this.legacyStoreOpened = true;
    this.legacyStore.open(this.context).then(() => {
      if (this.sessionState.ownHandle) {
        this.legacyStore.setAccount(this.sessionState.ownHandle);
      }
    }).catch(() => {
      this.legacyStoreOpened = false;
    });
  }

  openSettings(): void {
    this.sessionState.drawerOpen = false;
    const isLoginGate = this.sessionState.needsLogin && this.home.count0 === 0 && this.home.count1 === 0;
    if (isLoginGate) {
      this.sessionState.settingsOpen = true;
      this.syncSessionForegroundStates();
    } else {
      this.selectNavTab(4, false);
    }
    QmartBugSdk.addBreadcrumb('nav', 'Opened settings');
  }

  closeSettings(): void {
    this.sessionState.settingsOpen = false;
    this.syncSessionForegroundStates();
  }

  destroy(): void {
    this.clearToastTimer();
    this.clearHomeRefreshTimer();
    this.clearLoadMoreTimers();
    this.clearDetailLoadTimer();
    this.clearProfileLoadTimer();
    this.clearSearchLoadTimer();
    this.clearNotifRefreshTimer();
    this.clearAccountVerifyTimer();
    this.clearPendingVideoSourceTimer();
    this.clearBridgeDmBackfillTimer();
    this.cancelInboxReads();
    this.cancelVideoFeedTimer();
    this.videoPrefetcher.cancel();
    this.videoDeck.release();
    WindowDisplayAdapter.setVideoPlaying(false);
    VideoRelayServer.shared().shutdown();
    this.session.destroy();
    this.chatSession.destroy();
    this.videoFeedSession.destroy();
    this.cache.destroy();
    this.dmMessagesCache.clear();
    this.chatRestConvIds.clear();
    this.chatHarvestedConvIds.clear();
    this.xchatUsersById.clear();
    this.xchatUsersByName.clear();
    this.authorProfileCache.clear();
    this.handleToUserId.clear();
    this.profilePostsMemCache.clear();
    this.interactionTokens.clear();
    this.detailStack.length = 0;
    this.profileStack.length = 0;
    this.overlayHistory.length = 0;
    this.seededVideoIds.clear();
  }

  private syncSessionForegroundStates(): void {
    if (this.theme.bridgeActive) {
      const fg = this.theme.foreground;
      const modalPaused = this.sessionState.settingsOpen || this.webSheet.open || this.compose.open;
      this.session.setForeground(false);
      this.chatSession.setForeground(fg && this.chat.interactiveWeb && !this.videoDeck.open && !modalPaused);
      this.videoFeedSession.setForeground(false);
      return;
    }
    const fg = this.theme.foreground;
    const modalPaused = this.sessionState.settingsOpen || this.webSheet.open || this.compose.open;
    const mainShouldRun = fg && !this.videoDeck.open && !modalPaused &&
      (this.awaitingAccountVerification || this.sessionState.activeNavTab !== 3 || this.profile.open || this.detail.open);
    const chatShouldRun = fg && !this.awaitingAccountVerification && this.sessionState.activeNavTab === 3 &&
      !this.videoDeck.open && !modalPaused && !this.profile.open && !this.detail.open;
    const videoFeedShouldRun = fg && this.videoDeck.open && !this.videoFeedParked;
    this.session.setForeground(mainShouldRun);
    this.chatSession.setForeground(chatShouldRun);
    this.videoFeedSession.setForeground(videoFeedShouldRun);
  }

  private rewritePostMediaUrls(post: PostData, useProxy: boolean, serverUrl: string, token: string): PostData {
    const mapUrl = (raw: string): string => {
      if (!raw) return raw;
      const canonical = unwrapBridgeMediaUrl(raw);
      return buildBridgeMediaProxyUrl(canonical, serverUrl, token, useProxy);
    };
    const cloned = post.clone();
    cloned.avatar = mapUrl(cloned.avatar);
    cloned.articleCover = mapUrl(cloned.articleCover);
    cloned.photos = cloned.photos.map((u: string) => mapUrl(u));
    cloned.videoPoster = mapUrl(cloned.videoPoster);
    cloned.videoSources = cloned.videoSources.map((u: string) => mapUrl(u));
    if (cloned.quotedPost) {
      const q = cloned.quotedPost;
      q.avatar = mapUrl(q.avatar);
      q.photo = mapUrl(q.photo);
      q.photos = q.photos.map((u: string) => mapUrl(u));
      q.videoPoster = mapUrl(q.videoPoster);
      q.videoSources = q.videoSources.map((u: string) => mapUrl(u));
    }
    cloned.rev++;
    return cloned;
  }

  private rewriteLoadedHomeMediaUrls(useProxy: boolean, serverUrl: string, token: string): void {
    for (let tab = 0; tab <= 1; tab++) {
      const existing = this.home.sources[tab].all();
      if (existing.length === 0) continue;
      const rewritten = existing.map((p: PostData) => this.rewritePostMediaUrls(p, useProxy, serverUrl, token));
      this.home.sources[tab].update(rewritten);
      this.cache.saveFeed(tab, rewritten);
    }
    if (this.sessionState.ownAvatar) {
      const canonicalAvatar = unwrapBridgeMediaUrl(this.sessionState.ownAvatar);
      this.sessionState.ownAvatar = buildBridgeMediaProxyUrl(canonicalAvatar, serverUrl, token, useProxy);
    }
  }

  configureBridge(enabled: boolean, serverUrl: string, token: string, proxyMedia: boolean): void {
    const prevActive = this.theme.bridgeActive;
    const prevUrl = this.bridge.getServerUrl();
    const prevTok = this.bridge.getToken();
    const prevProxy = this.bridge.isProxyMediaEnabled();
    const savedAcct = (AppStorage.get<string>(BRIDGE_ACTIVE_ACCOUNT_KEY) || '').trim();
    this.bridge.configure(enabled, serverUrl, token, proxyMedia, savedAcct);
    const nextActive = this.bridge.isActive();
    this.theme.bridgeActive = nextActive;
    const nextUrl = this.bridge.getServerUrl();
    const nextTok = this.bridge.getToken();
    const fallbackRewriter = nextActive && !proxyMedia
      ? (u: string): string => buildBridgeMediaProxyUrl(u, nextUrl, nextTok, true)
      : undefined;
    this.videoDeck.setBridgeMode(nextActive, fallbackRewriter);

    const configChanged = prevActive !== nextActive || prevUrl !== nextUrl || prevTok !== nextTok || prevProxy !== proxyMedia;
    if (!configChanged) return;

    this.rewriteLoadedHomeMediaUrls(nextActive && proxyMedia, nextUrl, nextTok);
    this.videoPrefetcher.clearHistory();
    this.syncSessionForegroundStates();
    if (nextActive) {
      if (!prevActive || prevUrl !== nextUrl || prevTok !== nextTok) {
        QmartBugSdk.addBreadcrumb('bridge', 'Enabled VPS Bridge mode');
        this.bootstrapBridgeSession();
      } else {
        this.loadHomeFromBridge(this.home.activeTab, false, false);
      }
    } else if (prevActive && this.context) {
      QmartBugSdk.addBreadcrumb('bridge', 'Switched back to local mode');
      this.session.loadHome(false);
    }
  }

  private applyCloudAccountsList(list: BridgeAccountInfo[]): void {
    this.sessionState.cloudAccounts = list.slice();
    const cachedList: CachedAccount[] = [];
    for (let i = 0; i < list.length; i++) {
      const item = list[i];
      const handle = (item.handle || item.accountId || '').replace(/^@+/, '').trim();
      if (!handle) continue;
      const ca = new CachedAccount();
      ca.handle = handle;
      ca.name = item.name || ('@' + handle);
      ca.avatar = item.avatar || '';
      ca.userId = item.userId || '';
      ca.seen = item.lastUsedAt || item.addedAt || Date.now();
      cachedList.push(ca);
    }
    if (cachedList.length > 0) {
      this.sessionState.accounts = cachedList;
    }
    // Self-heal active account's handle / name / avatar if VPS resolved a previously missing or uid_* identity
    const curActive = (this.bridge.getActiveAccount() || this.sessionState.ownHandle || '').trim().toLowerCase();
    const curUid = (this.sessionState.ownUserId || '').trim();
    if (curActive || curUid) {
      const matched = list.find((a: BridgeAccountInfo) =>
        (curActive && (
          a.accountId.toLowerCase() === curActive ||
          (a.handle && a.handle.toLowerCase() === curActive) ||
          (a.userId && ('uid_' + a.userId.toLowerCase() === curActive || a.userId.toLowerCase() === curActive))
        )) ||
        (curUid && a.userId === curUid)
      );
      if (matched) {
        const realHandle = (matched.handle || '').replace(/^@+/, '').trim();
        if (realHandle && (!this.sessionState.ownHandle || /^uid_\d+$/i.test(this.sessionState.ownHandle) || this.sessionState.ownHandle.toLowerCase() !== realHandle.toLowerCase())) {
          this.sessionState.ownHandle = realHandle;
          this.cache.setOwner(realHandle);
        }
        if (matched.name && (!this.sessionState.ownName || this.sessionState.ownName.startsWith('@'))) {
          this.sessionState.ownName = matched.name;
        }
        if (matched.avatar && !this.sessionState.ownAvatar) {
          this.sessionState.ownAvatar = matched.avatar;
        }
        if (matched.userId && !this.sessionState.ownUserId) {
          this.sessionState.ownUserId = matched.userId;
        }
        if (matched.accountId && matched.accountId.toLowerCase() !== this.bridge.getActiveAccount().toLowerCase()) {
          this.bridge.setActiveAccount(matched.accountId);
          if (this.context) {
            saveBridgeSettings(this.context, { activeAccount: matched.accountId }).catch(() => {});
          }
        }
      }
    }
  }

  async refreshBridgeAccounts(): Promise<BridgeAccountInfo[]> {
    if (!this.theme.bridgeActive) return [];
    try {
      const res: BridgeAccountsResult = await this.bridge.fetchAccounts();
      if (res.ok) {
        this.applyCloudAccountsList(res.accounts);
        return res.accounts;
      }
    } catch (_) {}
    return this.sessionState.cloudAccounts;
  }

  private bootstrapBridgeSession(): void {
    if (!this.theme.bridgeActive) return;
    const seq = ++this.bridgeBootSeq;
    this.bridge.testStatus().then((status: BridgeStatusInfo) => {
      if (seq !== this.bridgeBootSeq || !this.theme.bridgeActive) return;
      this.evaluateBridgeApiVersion(status.version, status.otaCapable, true);
      if (status.accounts && status.accounts.length > 0) {
        this.applyCloudAccountsList(status.accounts);
      }
      const savedAcct = (AppStorage.get<string>(BRIDGE_ACTIVE_ACCOUNT_KEY) || '').trim().toLowerCase();
      const matchedSaved = savedAcct ? status.accounts.find((a: BridgeAccountInfo) =>
        a.accountId.toLowerCase() === savedAcct ||
        a.handle.toLowerCase() === savedAcct ||
        (a.userId && ('uid_' + a.userId.toLowerCase() === savedAcct || a.userId.toLowerCase() === savedAcct))
      ) : undefined;
      const chosen = matchedSaved ||
        status.accounts.find((a: BridgeAccountInfo) => a.isDefault && a.signedIn) ||
        status.accounts.find((a: BridgeAccountInfo) => a.signedIn);

      if (chosen && chosen.signedIn) {
        const chosenId = chosen.accountId || chosen.handle;
        this.bridge.setActiveAccount(chosenId);
        if (this.context && savedAcct && chosenId.toLowerCase() !== savedAcct) {
          saveBridgeSettings(this.context, { activeAccount: chosenId }).catch(() => {});
        }
        this.sessionState.signedIn = true;
        this.sessionState.needsLogin = false;
        const h = (chosen.handle || chosenId).replace(/^@+/, '');
        this.sessionState.ownHandle = h;
        this.sessionState.ownName = chosen.name || ('@' + h);
        this.sessionState.ownAvatar = chosen.avatar || '';
        this.sessionState.ownUserId = chosen.userId || '';
        this.cache.setOwner(h);
        this.loadHomeFromBridge(this.home.activeTab, false, false);
        return;
      }

      if (status.signedIn) {
        const accId = status.accountId || status.handle;
        if (accId) this.bridge.setActiveAccount(accId);
        this.sessionState.signedIn = true;
        this.sessionState.needsLogin = false;
        if (status.handle) {
          this.sessionState.ownHandle = status.handle;
          this.cache.setOwner(status.handle);
        }
        if (status.name) this.sessionState.ownName = status.name;
        if (status.avatar) this.sessionState.ownAvatar = status.avatar;
        this.loadHomeFromBridge(this.home.activeTab, false, false);
      } else {
        this.home.loading = false;
        this.sessionState.signedIn = false;
        this.sessionState.needsLogin = true;
        this.showToast('VPS 已连接，请先在云端或本机登录 X 账号');
      }
    }).catch((err: Error) => {
      if (seq !== this.bridgeBootSeq || !this.theme.bridgeActive) return;
      this.home.loading = false;
      this.home.errorText = err?.message || '无法连接到私人中继服务器';
      QmartBugSdk.recordError(this.home.errorText, 'AppController.bridgeBootstrap');
    });
  }

  evaluateBridgeApiVersion(remoteVersion: string, otaCapable: boolean = false, allowAutoUpgrade: boolean = true): void {
    const cleanRemote = (remoteVersion || '').trim().replace(/^v/i, '');
    this.bridgeApiLastCheckAt = Date.now();
    this.bridgeUpgrade.remoteVersion = cleanRemote;
    this.bridgeUpgrade.targetVersion = BUNDLED_BRIDGE_API_VERSION;
    this.bridgeUpgrade.otaCapable = otaCapable;
    AppStorage.setOrCreate(BRIDGE_REMOTE_API_VERSION_KEY, cleanRemote);
    AppStorage.setOrCreate(BRIDGE_OTA_CAPABLE_KEY, otaCapable);

    const needsUpgrade = isBridgeApiUpgradeAvailable(cleanRemote, BUNDLED_BRIDGE_API_VERSION);
    this.bridgeUpgrade.updateAvailable = needsUpgrade;
    AppStorage.setOrCreate(BRIDGE_API_UPDATE_AVAILABLE_KEY, needsUpgrade);

    const sshHost = (AppStorage.get<string>(BRIDGE_SSH_HOST_KEY) || '').trim();
    const sshUser = (AppStorage.get<string>(BRIDGE_SSH_USER_KEY) || 'root').trim();
    const sshPwd = AppStorage.get<string>(BRIDGE_SSH_PASSWORD_KEY) || '';
    const hasSsh = hasSavedVpsSshCredentials(sshHost, sshUser, sshPwd);
    this.bridgeUpgrade.hasServerInfo = hasSsh;

    if (!needsUpgrade) {
      if (this.bridgeUpgrade.phase === 'prompt' || this.bridgeUpgrade.phase === 'error') {
        this.bridgeUpgrade.phase = 'idle';
        this.bridgeUpgrade.errorText = '';
      }
      return;
    }

    if (this.bridgeUpgrade.phase === 'upgrading') {
      return;
    }

    const pairKey = `${cleanRemote}->${BUNDLED_BRIDGE_API_VERSION}`;
    // Priority 1: Cloud API OTA hot-reload (ZERO SSH required!)
    // Priority 2: Local saved SSH credentials (for legacy <= v1.6.1 servers or container rebuilds)
    if (allowAutoUpgrade && (otaCapable || hasSsh)) {
      if (this.bridgeApiAutoTriedKey !== pairKey) {
        this.bridgeApiAutoTriedKey = pairKey;
        this.startBridgeApiAutoUpgrade().catch(() => {});
      }
      return;
    }

    if (this.bridgeUpgrade.dismissedForVersion !== pairKey) {
      this.bridgeUpgrade.phase = 'prompt';
      this.bridgeUpgrade.errorText = '';
    }
  }

  async checkBridgeApiUpdateNow(allowAutoUpgrade: boolean = true): Promise<void> {
    if (!this.theme.bridgeActive || !this.bridge.isActive()) return;
    try {
      const status = await this.bridge.testStatus();
      this.evaluateBridgeApiVersion(status.version, status.otaCapable, allowAutoUpgrade);
    } catch (_) {}
  }

  dismissBridgeUpgradeBanner(): void {
    if (this.bridgeUpgrade.remoteVersion) {
      this.bridgeUpgrade.dismissedForVersion = `${this.bridgeUpgrade.remoteVersion}->${this.bridgeUpgrade.targetVersion}`;
    }
    this.bridgeUpgrade.phase = 'idle';
    this.bridgeUpgrade.errorText = '';
  }

  async startBridgeApiAutoUpgrade(
    overrideHost?: string,
    overrideUser?: string,
    overridePassword?: string
  ): Promise<boolean> {
    if (this.bridgeUpgrade.phase === 'upgrading' || !this.context) {
      return false;
    }
    const explicitSshOverride = overrideHost !== undefined || overridePassword !== undefined;
    const sshHost = (overrideHost !== undefined ? overrideHost : (AppStorage.get<string>(BRIDGE_SSH_HOST_KEY) || '')).trim();
    const sshUser = (overrideUser !== undefined ? overrideUser : (AppStorage.get<string>(BRIDGE_SSH_USER_KEY) || 'root')).trim() || 'root';
    const sshPwd = overridePassword !== undefined ? overridePassword : (AppStorage.get<string>(BRIDGE_SSH_PASSWORD_KEY) || '');
    const hasSsh = hasSavedVpsSshCredentials(sshHost, sshUser, sshPwd);
    const canTryCloudOta = !explicitSshOverride && this.bridgeUpgrade.otaCapable && this.bridge.isActive();

    if (!canTryCloudOta && !hasSsh) {
      this.bridgeUpgrade.hasServerInfo = false;
      this.bridgeUpgrade.phase = 'prompt';
      this.showToast('当前服务端尚未开启云端热更新且未保存 SSH 信息，请前往设置完成一次升级');
      return false;
    }

    this.bridgeUpgrade.hasServerInfo = hasSsh;
    this.bridgeUpgrade.phase = 'upgrading';
    this.bridgeUpgrade.errorText = '';
    this.bridgeUpgrade.stage = canTryCloudOta
      ? '正在通过云端 API 免 SSH 热更新服务端…'
      : '正在连接服务器并上传最新服务端代码…';
    if (this.bridgeUpgradeDoneTimer >= 0) {
      clearTimeout(this.bridgeUpgradeDoneTimer);
      this.bridgeUpgradeDoneTimer = -1;
    }

    try {
      let upgradedVersion = '';
      let needSshFallback = !canTryCloudOta;

      // Priority 1: Cloud API OTA (POST /api/v1/system/upgrade, zero SSH!)
      if (canTryCloudOta) {
        const bundleBytes = await this.context.resourceManager.getRawFileContent('qwitter-bridge.tar.gz');
        const otaRes = await this.bridge.upgradeViaCloudApi(
          bundleBytes,
          undefined,
          undefined,
          (msg: string) => { this.bridgeUpgrade.stage = msg; }
        );
        if (otaRes.ok) {
          upgradedVersion = otaRes.toVersion || BUNDLED_BRIDGE_API_VERSION;
          needSshFallback = false;
        } else if (otaRes.requiresDockerRebuild && hasSsh) {
          this.bridgeUpgrade.stage = '检测到依赖变更，自动切换本机 SSH 重建容器…';
          needSshFallback = true;
        } else {
          this.bridgeUpgrade.phase = otaRes.requiresDockerRebuild ? 'prompt' : 'error';
          this.bridgeUpgrade.errorText = otaRes.error || '云端热更新失败';
          this.bridgeUpgrade.stage = '';
          return false;
        }
      }

      // Priority 2: Local SSH upgrade fallback (for legacy <= 1.6.1 or Docker dependency updates)
      if (needSshFallback) {
        const out = await upgradeBridgeServiceViaSsh(
          this.context,
          sshHost,
          sshUser,
          sshPwd,
          (line: string) => {
            const clean = (line || '').trim();
            if (clean.includes('[STEP]')) {
              this.bridgeUpgrade.stage = clean.replace(/^.*\[STEP\]\s*/, '');
            }
          }
        );
        if (!out.ok) {
          this.bridgeUpgrade.phase = 'error';
          this.bridgeUpgrade.errorText = out.error || '自动升级失败，请检查 SSH 信息或手动升级';
          this.bridgeUpgrade.stage = '';
          return false;
        }
        upgradedVersion = out.version || BUNDLED_BRIDGE_API_VERSION;
      }

      this.bridgeUpgrade.stage = '升级完成，正在验证新版本 API…';
      let verifiedVersion = upgradedVersion || BUNDLED_BRIDGE_API_VERSION;
      let verifiedOtaCapable = this.bridgeUpgrade.otaCapable;
      try {
        const st = await this.bridge.testStatus();
        if (st.version) verifiedVersion = st.version;
        verifiedOtaCapable = st.otaCapable;
        if (st.accounts && st.accounts.length > 0) {
          this.applyCloudAccountsList(st.accounts);
        }
      } catch (_) {}

      const stillOutdated = isBridgeApiUpgradeAvailable(verifiedVersion, BUNDLED_BRIDGE_API_VERSION);
      this.bridgeUpgrade.remoteVersion = verifiedVersion;
      this.bridgeUpgrade.otaCapable = verifiedOtaCapable;
      this.bridgeUpgrade.updateAvailable = stillOutdated;
      AppStorage.setOrCreate(BRIDGE_REMOTE_API_VERSION_KEY, verifiedVersion);
      AppStorage.setOrCreate(BRIDGE_OTA_CAPABLE_KEY, verifiedOtaCapable);
      AppStorage.setOrCreate(BRIDGE_API_UPDATE_AVAILABLE_KEY, stillOutdated);
      this.bridgeUpgrade.stage = '';
      this.bridgeUpgrade.errorText = '';
      this.bridgeUpgrade.phase = 'done';
      this.showToast(`✓ 私人中继 API 已升级至 v${verifiedVersion}`);

      const curSeq = AppStorage.get<number>(BRIDGE_ACCOUNTS_SYNC_SEQ_KEY) || 0;
      AppStorage.setOrCreate(BRIDGE_ACCOUNTS_SYNC_SEQ_KEY, curSeq + 1);
      if (this.theme.bridgeActive) {
        this.loadHomeFromBridge(this.home.activeTab, false, false);
      }

      this.bridgeUpgradeDoneTimer = setTimeout(() => {
        this.bridgeUpgradeDoneTimer = -1;
        if (this.bridgeUpgrade.phase === 'done') {
          this.bridgeUpgrade.phase = 'idle';
        }
      }, 4500);
      return true;
    } catch (err) {
      this.bridgeUpgrade.phase = 'error';
      this.bridgeUpgrade.errorText = (err as Error)?.message || '自动升级 VPS API 发生异常';
      this.bridgeUpgrade.stage = '';
      return false;
    }
  }

  onBridgeSessionSynced(handle: string, name: string, avatar: string): void {
    const clean = (handle || '').replace(/^@+/, '').trim();
    const prevHandle = this.sessionState.ownHandle.toLowerCase();
    const switching = !!clean && !!prevHandle && prevHandle !== clean.toLowerCase();
    if (switching) {
      this.resetAccountRuntimeState();
    }
    this.sessionState.signedIn = true;
    this.sessionState.needsLogin = false;
    if (clean) {
      this.bridge.setActiveAccount(clean);
      this.sessionState.ownHandle = clean;
      this.cache.setOwner(clean);
      if (this.context) {
        saveBridgeSettings(this.context, { activeAccount: clean }).catch(() => {});
      }
    }
    if (name) this.sessionState.ownName = name;
    if (avatar) this.sessionState.ownAvatar = avatar;
    if (this.theme.bridgeActive) {
      this.refreshBridgeAccounts().catch(() => {});
      this.loadHomeFromBridge(this.home.activeTab, true, false);
    }
    const curSeq = AppStorage.get<number>(BRIDGE_ACCOUNTS_SYNC_SEQ_KEY) || 0;
    AppStorage.setOrCreate(BRIDGE_ACCOUNTS_SYNC_SEQ_KEY, curSeq + 1);
  }

  async switchBridgeAccount(targetHandleOrId: string): Promise<boolean> {
    if (!this.theme.bridgeActive) return false;
    const clean = (targetHandleOrId || '').replace(/^@+/, '').trim();
    if (!clean) return false;
    if (this.sessionState.switchingAccount) return false;
    this.sessionState.switchingAccount = clean.toLowerCase();
    try {
      const res: BridgeAccountsResult = await this.bridge.switchAccount(clean);
      if (!res.ok) {
        this.showToast(res.error || '切换云端账号失败');
        return false;
      }
      this.applyCloudAccountsList(res.accounts);
      const picked = res.accounts.find((a: BridgeAccountInfo) =>
        a.accountId.toLowerCase() === res.defaultAccountId.toLowerCase() ||
        a.handle.toLowerCase() === clean.toLowerCase()
      );
      const nextId = picked ? picked.accountId : (res.defaultAccountId || clean);
      const nextHandle = (picked?.handle || nextId).replace(/^@+/, '');
      this.bridge.setActiveAccount(nextId);
      if (this.context) {
        await saveBridgeSettings(this.context, { activeAccount: nextId }).catch(() => {});
      }
      this.resetAccountRuntimeState();
      this.sessionState.drawerOpen = false;
      this.sessionState.signedIn = true;
      this.sessionState.needsLogin = false;
      this.sessionState.ownHandle = nextHandle;
      this.sessionState.ownName = picked?.name || ('@' + nextHandle);
      this.sessionState.ownAvatar = picked?.avatar || '';
      this.sessionState.ownUserId = picked?.userId || '';
      this.sessionState.ownProfile = null;
      this.cache.setOwner(nextHandle);
      this.sessionState.activeNavTab = 0;
      this.activeRouteKind = 'home';
      this.home.loading = true;
      this.loadHomeFromBridge(this.home.activeTab, false, false);
      this.showToast('已切换至 @' + nextHandle);
      return true;
    } catch (err) {
      this.showToast((err as Error)?.message || '切换云端账号失败');
      return false;
    } finally {
      this.sessionState.switchingAccount = '';
    }
  }

  async removeBridgeAccount(targetHandleOrId: string): Promise<boolean> {
    if (!this.theme.bridgeActive) return false;
    const clean = (targetHandleOrId || '').replace(/^@+/, '').trim();
    if (!clean) return false;
    try {
      const res: BridgeAccountsResult = await this.bridge.removeAccount(clean);
      if (!res.ok) {
        this.showToast(res.error || '移除账号失败');
        return false;
      }
      this.applyCloudAccountsList(res.accounts);
      const wasActive = this.sessionState.ownHandle.toLowerCase() === clean.toLowerCase() ||
        this.bridge.getActiveAccount().toLowerCase() === clean.toLowerCase();
      if (wasActive) {
        if (res.accounts.length > 0 && res.defaultAccountId) {
          await this.switchBridgeAccount(res.defaultAccountId);
        } else {
          this.resetAccountRuntimeState();
          this.bridge.setActiveAccount('');
          if (this.context) {
            await saveBridgeSettings(this.context, { activeAccount: '' }).catch(() => {});
          }
          this.sessionState.signedIn = false;
          this.sessionState.needsLogin = true;
          this.sessionState.ownHandle = '';
          this.sessionState.ownName = '';
          this.sessionState.ownAvatar = '';
          this.sessionState.ownUserId = '';
          this.sessionState.accounts = [];
        }
      }
      this.showToast('已移除账号 @' + clean);
      return true;
    } catch (err) {
      this.showToast((err as Error)?.message || '移除账号失败');
      return false;
    }
  }

  openLocalWebLoginForNewAccount(): void {
    this.sessionState.drawerOpen = false;
    if (this.theme.bridgeActive) {
      // Clear ONLY local WebView cookies so X presents a clean login screen for Account #2/#3/#4/#5
      // without touching any already-synced accounts on the user's private VPS!
      try {
        webview.WebCookieManager.clearAllCookiesSync();
      } catch (_) {}
      this.openWebSheet('本机网页登录并同步到 VPS', X_LOGIN, true);
    } else {
      this.openWebSheet('添加账号', '/account/switch', true);
    }
  }

  onTranslationLanguageChanged(lang: string): void {
    const clean = (lang || '').trim();
    if (this.theme.translationLanguage === clean) return;
    this.theme.translationLanguage = clean;
    if (!this.theme.bridgeActive || !clean) return;
    const toTranslate: PostData[] = [];
    const homeSlice = this.home.sources[this.home.activeTab].slice(0, 20);
    for (let i = 0; i < homeSlice.length; i++) toTranslate.push(homeSlice[i]);
    if (this.detail.open && this.currentThread) {
      if (this.currentThread.focal) toTranslate.push(this.currentThread.focal);
      this.collectThreadPosts(this.currentThread.roots, toTranslate);
    }
    if (this.profile.open) {
      const profSlice = this.profile.postsSource.slice(0, 16);
      for (let i = 0; i < profSlice.length; i++) toTranslate.push(profSlice[i]);
    }
    if (this.activeRouteKind === 'search') {
      const sSlice = this.search.submittedQuery
        ? this.search.postsSource.slice(0, 16)
        : this.search.explorePostsSource.slice(0, 16);
      for (let i = 0; i < sSlice.length; i++) toTranslate.push(sSlice[i]);
    }
    this.requestBridgeTranslations(toTranslate);
  }

  private collectThreadPosts(nodes: ReplyTreeNode[], out: PostData[]): void {
    for (let i = 0; i < nodes.length; i++) {
      const n = nodes[i];
      if (!n) continue;
      if (n.post) out.push(n.post);
      if (n.children && n.children.length > 0) {
        this.collectThreadPosts(n.children, out);
      }
    }
  }

  private requestBridgeTranslations(posts: PostData[]): void {
    const targetLang = (this.theme.translationLanguage || '').trim();
    if (!this.theme.bridgeActive || !targetLang || posts.length === 0) return;

    const langLower = targetLang.toLowerCase();
    const byId = new Map<string, PostData>();
    const items: BridgeTranslateItem[] = [];
    for (let i = 0; i < posts.length && items.length < 24; i++) {
      const p = posts[i];
      if (!p || !p.id || !p.body) continue;
      const cleanBody = p.body.trim();
      if (cleanBody.length < 2) continue;
      const key = langLower + ':' + p.id;
      if (this.bridgeTranslatedKeys.has(key) || this.bridgeTranslatingKeys.has(key)) continue;
      const st = this.postStates.peek(p.id);
      if (st && st.translation && st.translationLanguage.toLowerCase() === langLower) {
        this.bridgeTranslatedKeys.add(key);
        continue;
      }
      if (p.translation && p.translationLanguage.toLowerCase() === langLower) {
        this.postStates.syncPost(p);
        this.bridgeTranslatedKeys.add(key);
        continue;
      }
      this.bridgeTranslatingKeys.add(key);
      byId.set(p.id, p);
      items.push({ id: p.id, text: cleanBody });
    }
    if (items.length === 0) return;

    // Split into batches of 12 so first screen updates super fast
    for (let start = 0; start < items.length; start += 12) {
      const batch = items.slice(start, start + 12);
      this.bridge.translatePosts(batch, targetLang).then((entries: BridgeTranslationEntry[]) => {
        for (let j = 0; j < batch.length; j++) {
          this.bridgeTranslatingKeys.delete(langLower + ':' + batch[j].id);
        }
        if (!this.theme.bridgeActive || this.theme.translationLanguage.toLowerCase() !== langLower) return;
        for (let k = 0; k < entries.length; k++) {
          const entry = entries[k];
          if (!entry || !entry.id) continue;
          this.bridgeTranslatedKeys.add(langLower + ':' + entry.id);
          if (!entry.sameLanguage && entry.translation) {
            const p = byId.get(entry.id);
            if (p) {
              p.translation = entry.translation;
              p.translationLanguage = entry.translationLanguage || targetLang;
              if (entry.sourceLanguage) p.sourceLanguage = entry.sourceLanguage;
              const st = this.postStates.getOrCreate(p);
              st.translation = entry.translation;
              st.translationLanguage = entry.translationLanguage || targetLang;
              st.showOriginal = false;
            } else {
              const st = this.postStates.peek(entry.id);
              if (st) {
                st.translation = entry.translation;
                st.translationLanguage = entry.translationLanguage || targetLang;
                st.showOriginal = false;
              }
            }
          }
        }
      }).catch(() => {
        for (let j = 0; j < batch.length; j++) {
          this.bridgeTranslatingKeys.delete(langLower + ':' + batch[j].id);
        }
      });
    }
  }

  private loadHomeFromBridge(tab: number, refresh: boolean, loadMore: boolean): void {
    const cleanTab = tab === 1 ? 1 : 0;
    const seq = ++this.bridgeHomeReqSeq[cleanTab];
    const currentList = this.home.sources[cleanTab].all();
    if (refresh) {
      this.home.setRefreshing(cleanTab, true);
      this.home.refreshTriggerSeq++;
    } else if (loadMore) {
      this.home.setLoadingMore(cleanTab, true);
    } else if (currentList.length === 0) {
      this.home.loading = true;
    }
    this.home.errorText = '';
    const offset = loadMore ? currentList.length : 0;
    this.bridge.fetchHome(cleanTab, refresh, loadMore, offset, 60, this.theme.translationLanguage).then((res: BridgeHomeResult) => {
      if (seq !== this.bridgeHomeReqSeq[cleanTab] || !this.theme.bridgeActive) return;
      if (res.posts.length > 0) {
        this.postStates.syncPosts(res.posts);
        const merged = linkFeedThreads(
          mergeFeedLists(this.home.sources[cleanTab].all(), res.posts, !loadMore, 1200)
        );
        this.home.sources[cleanTab].update(merged);
        if (cleanTab === 1) this.home.count1 = merged.length;
        else this.home.count0 = merged.length;
        this.cache.saveFeed(cleanTab, merged);
        this.prefetchVisibleHome(cleanTab);
        this.requestBridgeTranslations(res.posts.slice(0, 20));
      }
      this.home.loading = false;
      this.home.setRefreshing(cleanTab, false);
      this.home.setLoadingMore(cleanTab, false);
    }).catch((err: Error) => {
      if (seq !== this.bridgeHomeReqSeq[cleanTab] || !this.theme.bridgeActive) return;
      this.home.loading = false;
      this.home.setRefreshing(cleanTab, false);
      this.home.setLoadingMore(cleanTab, false);
      const msg = err?.message || '从 VPS 加载时间线失败';
      if (this.home.sources[cleanTab].totalCount() === 0) {
        this.home.errorText = msg;
      } else {
        this.showToast(msg);
      }
      QmartBugSdk.recordError(msg, 'AppController.bridgeHome');
    });
  }

  private loadDetailFromBridge(focalId: string, forceReload: boolean, cursor: string = ''): void {
    const seq = ++this.bridgeDetailReqSeq;
    const isLoadMore = !!cursor;
    if (isLoadMore) {
      this.detail.loadingMore = true;
    }
    this.bridge.fetchTweetDetail(focalId, forceReload, this.theme.translationLanguage, cursor).then((thread: ThreadData | null) => {
      if (seq !== this.bridgeDetailReqSeq || !this.detail.open || this.detail.focalId !== focalId) return;
      this.detail.loading = false;
      this.detail.refreshing = false;
      this.detail.loadingMore = false;
      if (thread) {
        this.detailLiveLoaded = true;
        this.applyThread(thread, true);
        const allThreadPosts: PostData[] = [];
        if (thread.focal) allThreadPosts.push(thread.focal);
        for (let i = 0; i < thread.ancestors.length; i++) allThreadPosts.push(thread.ancestors[i]);
        this.collectThreadPosts(thread.roots, allThreadPosts);
        this.requestBridgeTranslations(allThreadPosts);
      } else if (!isLoadMore && this.detail.replyCount === 0) {
        this.detail.errorText = '暂时无法获取帖子详情，请重试';
      }
    }).catch((err: Error) => {
      if (seq !== this.bridgeDetailReqSeq || !this.detail.open || this.detail.focalId !== focalId) return;
      this.detail.loading = false;
      this.detail.refreshing = false;
      this.detail.loadingMore = false;
      if (!isLoadMore) {
        this.detail.errorText = err?.message || '从 VPS 加载详情失败';
      }
      QmartBugSdk.recordError(err?.message || 'bridgeDetail', 'AppController.bridgeDetail');
    });
  }

  private profileTabToBridgeIndex(tab: string): number {
    if (tab === 'with_replies') return 1;
    if (tab === 'media' || tab === 'photos') return 2;
    if (tab === 'highlights') return 3;
    if (tab === 'videos') return 4;
    if (tab === 'likes') return 5;
    return 0;
  }

  private loadProfileFromBridge(handle: string, tab: string, forceReload: boolean, loadMore: boolean): void {
    const seq = ++this.bridgeProfileReqSeq;
    const targetLower = handle.toLowerCase();
    const tabIndex = this.profileTabToBridgeIndex(tab);
    const offset = loadMore ? this.profile.rawPosts.length : 0;
    if (loadMore) this.profile.loadingMore = true;
    this.bridge.fetchProfile(handle, tabIndex, forceReload, loadMore, offset, 60, this.theme.translationLanguage).then((res: BridgeProfileResult) => {
      if (seq !== this.bridgeProfileReqSeq || !this.profile.open || this.profile.handle.toLowerCase() !== targetLower) {
        return;
      }
      const matchesUidAlias = !!(res.profile && res.profile.userId && targetLower === 'uid_' + res.profile.userId.toLowerCase());
      if (res.profile && res.profile.handle && (res.profile.handle.toLowerCase() === targetLower || matchesUidAlias)) {
        if (matchesUidAlias) {
          this.profile.handle = res.profile.handle;
          if (/^uid_\d+$/i.test(this.sessionState.ownHandle)) {
            this.sessionState.ownHandle = res.profile.handle;
            if (res.profile.name) this.sessionState.ownName = res.profile.name;
            if (res.profile.avatar) this.sessionState.ownAvatar = res.profile.avatar;
            this.cache.setOwner(res.profile.handle);
          }
        }
        this.profile.profile = res.profile;
        this.profileHeaderHydratedFromApi = true;
        this.authorProfileCache.set(res.profile.handle.toLowerCase(), res.profile);
        if (res.profile.userId) {
          this.rememberHandleUserId(res.profile.handle, res.profile.userId);
        }
        if (this.sessionState.ownHandle && res.profile.handle.toLowerCase() === this.sessionState.ownHandle.toLowerCase()) {
          this.sessionState.ownProfile = res.profile;
          if (res.profile.name) this.sessionState.ownName = res.profile.name;
          if (res.profile.avatar) this.sessionState.ownAvatar = res.profile.avatar;
        }
        this.cache.saveProfile(res.profile);
      }
      if (res.posts.length > 0) {
        this.postStates.syncPosts(res.posts);
        const base = loadMore ? this.profile.rawPosts : [];
        const merged = linkFeedThreads(mergeFeedLists(base, res.posts, !loadMore, 400));
        this.profile.rawPosts = merged;
        this.profilePostsMemCache.set(this.profilePostsCacheKey(handle, tab), merged.slice(0, 120));
        this.refreshFilteredProfilePosts();
        this.cache.saveProfilePosts(handle, tab, merged);
        this.requestBridgeTranslations(res.posts.slice(0, 20));
      } else if (!loadMore && forceReload) {
        this.profile.rawPosts = [];
        this.refreshFilteredProfilePosts();
      }
      this.profile.loading = false;
      this.profile.refreshing = false;
      this.profile.loadingMore = false;
    }).catch((err: Error) => {
      if (seq !== this.bridgeProfileReqSeq || !this.profile.open) return;
      this.profile.loading = false;
      this.profile.refreshing = false;
      this.profile.loadingMore = false;
      const msg = err?.message || '从 VPS 加载个人资料失败';
      if (this.profile.postCount === 0) this.profile.errorText = msg;
      else this.showToast(msg);
      QmartBugSdk.recordError(msg, 'AppController.bridgeProfile');
    });
  }

  private loadSearchFromBridge(query: string, mode: string, loadMore: boolean): void {
    if (!loadMore) {
      this.bridgeSearchCursor = '';
    } else if (!this.bridgeSearchCursor) {
      this.search.loadingMore = false;
      return;
    }
    const seq = ++this.bridgeSearchReqSeq;
    const cursorToUse = loadMore ? this.bridgeSearchCursor : '';
    if (loadMore) this.search.loadingMore = true;
    this.bridge.fetchSearch(query, mode, loadMore, cursorToUse, this.theme.translationLanguage).then((res: BridgeSearchResult) => {
      if (seq !== this.bridgeSearchReqSeq || this.activeRouteKind !== 'search') return;
      this.bridgeSearchCursor = res.bottomCursor || '';
      if (res.posts.length > 0) {
        this.postStates.syncPosts(res.posts);
        const merged = mergeFeedLists(loadMore ? this.search.postsSource.all() : [], res.posts, false, 400);
        this.search.postsSource.update(merged);
        this.search.postCount = merged.length;
        this.requestBridgeTranslations(res.posts.slice(0, 20));
      }
      if (res.users.length > 0) {
        const mergedUsers = loadMore ? this.search.usersSource.all().concat(res.users) : res.users;
        this.search.usersSource.update(mergedUsers);
        this.search.userCount = mergedUsers.length;
      }
      this.search.loading = false;
      this.search.loadingMore = false;
    }).catch((err: Error) => {
      if (seq !== this.bridgeSearchReqSeq) return;
      this.search.loading = false;
      this.search.loadingMore = false;
      this.search.errorText = err?.message || 'VPS 搜索失败，请重试';
      QmartBugSdk.recordError(this.search.errorText, 'AppController.bridgeSearch');
    });
  }

  loadExploreFromBridge(tab: string = this.search.exploreTab, forceReload: boolean = false): void {
    if (!this.theme.bridgeActive) return;
    const cleanTab = tab || 'for_you';
    const switchedTab = this.search.exploreTab !== cleanTab;
    this.search.exploreTab = cleanTab;
    const seq = ++this.bridgeExploreReqSeq;
    if (forceReload) {
      this.search.exploreRefreshing = true;
    } else if (switchedTab || (this.search.exploreTrends.length === 0 && this.search.explorePostCount === 0)) {
      this.search.exploreLoading = true;
    }
    this.search.exploreError = '';
    this.bridge.fetchExplore(cleanTab, forceReload, this.theme.translationLanguage).then((res: BridgeExploreResult) => {
      if (seq !== this.bridgeExploreReqSeq || !this.theme.bridgeActive) return;
      this.search.exploreSectionTitle = res.sectionTitle || '为你推荐';
      this.search.exploreHero = res.hero;
      this.search.exploreTrends = res.trends;
      if (res.posts.length > 0) {
        this.postStates.syncPosts(res.posts);
        this.search.explorePostsSource.update(res.posts);
        this.search.explorePostCount = res.posts.length;
        this.requestBridgeTranslations(res.posts.slice(0, 16));
      } else {
        this.search.explorePostsSource.clear();
        this.search.explorePostCount = 0;
      }
      this.search.exploreLoading = false;
      this.search.exploreRefreshing = false;
    }).catch((err: Error) => {
      if (seq !== this.bridgeExploreReqSeq) return;
      this.search.exploreLoading = false;
      this.search.exploreRefreshing = false;
      this.search.exploreError = err?.message || '加载官方发现页失败，请重试';
      QmartBugSdk.recordError(this.search.exploreError, 'AppController.bridgeExplore');
    });
  }

  clearSearchQuery(): void {
    this.search.query = '';
    this.search.submittedQuery = '';
    this.search.loading = false;
    this.search.loadingMore = false;
    this.search.errorText = '';
    this.search.postsSource.clear();
    this.search.postCount = 0;
    this.search.usersSource.clear();
    this.search.userCount = 0;
    this.bridgeSearchCursor = '';
    this.lastSearchPath = '';
    if (this.theme.bridgeActive && this.search.exploreTrends.length === 0 && this.search.explorePostCount === 0) {
      this.loadExploreFromBridge(this.search.exploreTab, false);
    }
  }

  private loadNotificationsFromBridge(idx: number, forceReload: boolean, loadMore: boolean = false): void {
    const seq = ++this.bridgeNotifReqSeq;
    const offset = loadMore ? this.notifications.sources[idx].totalCount() : 0;
    if (loadMore) this.notifications.loadingMore = true;
    this.bridge.fetchNotifications(idx, forceReload, 80, offset).then((items: NotificationItem[]) => {
      if (seq !== this.bridgeNotifReqSeq || this.notifications.categoryIndex !== idx) return;
      const base = forceReload ? [] : this.notifications.sources[idx].all();
      const merged = mergeNotificationLists(base, items, !loadMore);
      this.notifications.sources[idx].update(merged);
      this.notifications.setCount(idx, merged.length);
      this.notifications.setLoading(idx, false);
      this.notifications.refreshing = false;
      this.notifications.loadingMore = false;
    }).catch((err: Error) => {
      if (seq !== this.bridgeNotifReqSeq) return;
      this.notifications.setLoading(idx, false);
      this.notifications.refreshing = false;
      this.notifications.loadingMore = false;
      if (!loadMore) {
        this.notifications.errorText = err?.message || '从 VPS 加载通知失败';
      }
      QmartBugSdk.recordError(err?.message || 'bridgeNotif', 'AppController.bridgeNotif');
    });
  }

  private loadChatFromBridge(forceReload: boolean): void {
    const seq = ++this.bridgeChatReqSeq;
    this.bridge.fetchDmInbox(forceReload).then((res: BridgeDmInboxResult) => {
      if (seq !== this.bridgeChatReqSeq) return;
      this.chat.e2eeUnlocked = res.e2eeUnlocked;
      const base = (forceReload || res.conversations.length > 0) ? [] : this.chat.conversationsSource.all();
      const merged = mergeDmConversations(base, res.conversations);
      this.chat.conversationsSource.update(merged);
      this.chat.conversationCount = merged.length;
      if (this.chat.activeConversation) {
        const refreshed = merged.find((c: DmConversation) => c.id === this.chat.activeConversation!.id);
        if (refreshed) this.chat.activeConversation = refreshed;
      }
      this.chat.loading = false;
      this.chat.refreshing = false;
    }).catch((err: Error) => {
      if (seq !== this.bridgeChatReqSeq) return;
      this.chat.loading = false;
      this.chat.refreshing = false;
      this.chat.errorText = err?.message || '从 VPS 加载私信失败';
      QmartBugSdk.recordError(this.chat.errorText, 'AppController.bridgeChat');
    });
  }

  async unlockChatE2ee(passcode: string): Promise<string> {
    const clean = (passcode || '').trim();
    if (!clean) return '请输入 XChat 加密密码（PIN）';
    if (!this.theme.bridgeActive) return '请先启用私人中继服务器（VPS）';
    if (this.chat.e2eeUnlocking) return '正在解锁中，请稍候…';
    this.chat.e2eeUnlocking = true;
    try {
      const res: BridgeDmUnlockResult = await this.bridge.unlockDmE2ee(clean);
      this.chat.e2eeUnlocking = false;
      if (res.ok && res.unlocked) {
        this.chat.e2eeUnlocked = true;
        this.chat.locked = false;
        if (res.conversations.length > 0) {
          const merged = mergeDmConversations([], res.conversations);
          this.chat.conversationsSource.update(merged);
          this.chat.conversationCount = merged.length;
          if (this.chat.activeConversation) {
            const refreshed = merged.find((c: DmConversation) => c.id === this.chat.activeConversation!.id);
            if (refreshed) this.chat.activeConversation = refreshed;
          }
        }
        if (this.chat.activeConversation) {
          this.loadChatMessagesFromBridge(this.chat.activeConversation, true);
        }
        this.showToast(res.encryptedCount > 0
          ? `加密私信已解锁，已同步 ${res.encryptedCount} 个加密会话`
          : '加密私信已在云端解锁');
        return '';
      }
      return res.error || '加密密码验证失败，请确认后重试';
    } catch (err) {
      this.chat.e2eeUnlocking = false;
      return (err as Error)?.message || '云端解锁请求失败，请检查网络连接';
    }
  }

  private clearBridgeDmBackfillTimer(): void {
    if (this.bridgeDmBackfillTimer >= 0) {
      clearTimeout(this.bridgeDmBackfillTimer);
      this.bridgeDmBackfillTimer = -1;
    }
  }

  private scheduleBridgeDmBackfillPoll(convId: string, seq: number, delayMs: number = 2200): void {
    this.clearBridgeDmBackfillTimer();
    this.bridgeDmBackfillTimer = setTimeout(() => {
      this.bridgeDmBackfillTimer = -1;
      if (seq !== this.bridgeChatReqSeq || !this.theme.bridgeActive || !this.theme.foreground ||
          this.activeRouteKind !== 'chat' || !this.chat.activeConversation ||
          this.chat.activeConversation.id !== convId) {
        return;
      }
      this.bridge.fetchDmMessages(convId, false, 120, 0).then((res: BridgeDmMessagesResult) => {
        if (seq !== this.bridgeChatReqSeq || !this.chat.activeConversation ||
            this.chat.activeConversation.id !== convId) {
          return;
        }
        const cur = this.dmMessagesCache.get(convId) || [];
        const hasDomUpdate = res.messages.some((m: DmMessage) => m.id.startsWith('m:'));
        const base = hasDomUpdate ? cur.filter((m: DmMessage) => !m.id.startsWith('m:')) : cur;
        const merged = mergeDmMessages(base, res.messages);
        const curFirst = cur.length > 0 ? cur[0].id : '';
        const curLast = cur.length > 0 ? cur[cur.length - 1].id : '';
        const newFirst = merged.length > 0 ? merged[0].id : '';
        const newLast = merged.length > 0 ? merged[merged.length - 1].id : '';
        if (merged.length !== cur.length || curFirst !== newFirst || curLast !== newLast) {
          this.dmMessagesCache.set(convId, merged);
          this.chat.messagesSource.update(merged);
          this.chat.messageCount = merged.length;
        }
        if (merged.length > 0 || !res.backfillInProgress) {
          this.chat.messagesLoading = false;
        }
        this.chat.locked = res.locked;
        this.chat.hasOlderMessages = res.hasOlder || res.totalCached > this.chat.messageCount;
        this.chat.backfillInProgress = res.backfillInProgress;
        this.chat.fullySynced = res.fullySynced;
        this.chat.totalCachedMessages = Math.max(res.totalCached, this.chat.messageCount);

        // If user currently has < 100 messages rendered and VPS just backfilled more, smoothly prepend!
        if (this.chat.messageCount < 100 && res.totalCached > this.chat.messageCount &&
            !this.chat.loadingOlderMessages && merged.length > 0 && merged[0].timestampMs > 0) {
          this.loadOlderChatMessagesFromBridge(convId, seq, true);
        }
        if (res.backfillInProgress) {
          this.scheduleBridgeDmBackfillPoll(convId, seq, merged.length === 0 ? 1500 : 2200);
        }
      }).catch(() => {
        if (seq === this.bridgeChatReqSeq && this.chat.backfillInProgress) {
          this.scheduleBridgeDmBackfillPoll(convId, seq, 3000);
        }
      });
    }, delayMs);
  }

  private loadOlderChatMessagesFromBridge(convId: string, seq: number, silent: boolean = false): void {
    if (!this.theme.bridgeActive || !convId) return;
    const cur = this.chat.messagesSource.all();
    const beforeTs = cur.length > 0 ? cur[0].timestampMs : 0;
    if (beforeTs <= 0) return;
    if (!silent) this.chat.loadingOlderMessages = true;
    this.bridge.fetchDmMessages(convId, false, 80, beforeTs).then((res: BridgeDmMessagesResult) => {
      if (seq !== this.bridgeChatReqSeq || !this.chat.activeConversation ||
          this.chat.activeConversation.id !== convId) {
        return;
      }
      if (res.messages.length > 0) {
        const latestCur = this.dmMessagesCache.get(convId) || this.chat.messagesSource.all();
        const merged = mergeDmMessages(res.messages, latestCur);
        this.dmMessagesCache.set(convId, merged);
        this.chat.messagesSource.update(merged);
        this.chat.messageCount = merged.length;
      }
      this.chat.hasOlderMessages = res.hasOlder;
      this.chat.backfillInProgress = res.backfillInProgress;
      this.chat.fullySynced = res.fullySynced;
      this.chat.totalCachedMessages = Math.max(res.totalCached, this.chat.messageCount);
      if (!silent) this.chat.loadingOlderMessages = false;
      if (res.backfillInProgress && !res.fullySynced && this.bridgeDmBackfillTimer < 0) {
        this.scheduleBridgeDmBackfillPoll(convId, seq);
      }
    }).catch(() => {
      if (!silent) this.chat.loadingOlderMessages = false;
    });
  }

  private loadChatMessagesFromBridge(conv: DmConversation, forceReload: boolean): void {
    const seq = ++this.bridgeChatReqSeq;
    this.clearBridgeDmBackfillTimer();
    this.bridge.fetchDmMessages(conv.id, forceReload, 120, 0).then((res: BridgeDmMessagesResult) => {
      if (seq !== this.bridgeChatReqSeq || !this.chat.activeConversation || this.chat.activeConversation.id !== conv.id) {
        return;
      }
      const prevMsgs = this.dmMessagesCache.get(conv.id) || [];
      const hasDomIncoming = res.messages.some((m: DmMessage) => m.id.startsWith('m:'));
      // Drop stale DOM-scraped `m:*` rows whenever fresh XChat rows arrive or forceReload runs
      const baseMsgs = (forceReload || hasDomIncoming)
        ? prevMsgs.filter((m: DmMessage) => !m.id.startsWith('m:'))
        : prevMsgs;
      const merged = mergeDmMessages(baseMsgs, res.messages);
      this.dmMessagesCache.set(conv.id, merged);
      this.chat.messagesSource.update(merged);
      this.chat.messageCount = merged.length;
      // Keep loading indicator active if VPS is still decrypting the very first batch in background
      this.chat.messagesLoading = merged.length === 0 && res.backfillInProgress && !res.locked;
      this.chat.locked = res.locked;
      this.chat.e2eeUnlocked = res.e2eeUnlocked || this.chat.e2eeUnlocked;
      this.chat.hasOlderMessages = res.hasOlder || res.totalCached > merged.length;
      this.chat.backfillInProgress = res.backfillInProgress;
      this.chat.fullySynced = res.fullySynced;
      this.chat.totalCachedMessages = Math.max(res.totalCached, merged.length);
      if (conv.unread && merged.length > 0) {
        const lastId = merged[merged.length - 1].id;
        this.bridge.markDmRead(conv.id, lastId).catch(() => {});
      }
      if (res.backfillInProgress) {
        this.scheduleBridgeDmBackfillPoll(conv.id, seq, merged.length === 0 ? 1500 : 2200);
      }
    }).catch((err: Error) => {
      if (seq !== this.bridgeChatReqSeq) return;
      this.chat.messagesLoading = false;
      this.showToast(err?.message || '从 VPS 加载聊天记录失败');
    });
  }

  setForeground(active: boolean): void {
    this.theme.foreground = active;
    try {
      if (active) {
        webview.WebviewController.resumeAllTimers();
      } else {
        webview.WebviewController.pauseAllTimers();
      }
    } catch (_) {}

    this.syncSessionForegroundStates();
    this.videoDeck.setForeground(active);

    if (active) {
      if (this.theme.bridgeActive && this.bridge.isActive() &&
          this.bridgeUpgrade.phase !== 'upgrading' &&
          Date.now() - this.bridgeApiLastCheckAt > 10 * 60 * 1000) {
        this.checkBridgeApiUpdateNow(true).catch(() => {});
      }
      if (!this.theme.bridgeActive && this.videoDeck.open && this.pendingVideoSourcePostId && this.videoDeck.currentPost &&
          this.videoDeck.currentPost.id === this.pendingVideoSourcePostId) {
        const target = this.videoDeck.currentPost;
        this.videoSourceDetoured = true;
        this.clearPendingVideoSourceTimer();
        this.session.setForeground(true);
        this.session.navigate(target.statusPath());
        this.pendingVideoSourceTimer = setTimeout(() => {
          this.pendingVideoSourceTimer = -1;
          if (this.videoDeck.open && this.pendingVideoSourcePostId === target.id) {
            this.pendingVideoSourcePostId = '';
            this.syncSessionForegroundStates();
          }
        }, 6000);
      }
      if (this.videoDeck.open && !this.videoFeedParked && this.remainingRecommendedVideos() < 8) {
        this.startVideoFeedPump();
      }
      return;
    }

    this.clearHomeRefreshTimer();
    this.clearLoadMoreTimers();
    this.clearDetailLoadTimer();
    this.clearProfileLoadTimer();
    this.clearSearchLoadTimer();
    this.clearNotifRefreshTimer();
    this.clearPendingVideoSourceTimer();
    this.cancelInboxReads();
    this.cancelVideoFeedTimer();
    this.home.refreshing = false;
    this.home.loadingMore0 = false;
    this.home.loadingMore1 = false;
    this.detail.loadingMore = false;
    this.profile.loadingMore = false;
    this.search.loadingMore = false;
    this.notifications.refreshing = false;
    this.notifications.loadingMore = false;
    this.chat.refreshing = false;
    this.videoPrefetcher.cancel();
    VideoRelayServer.shared().closeIdleConnections();
    XSessionEngine.saveCookiesThrottled(true);
  }

  stateForPost(post: PostData): PostReactiveState {
    return this.postStates.getOrCreate(post);
  }

  showToast(message: string, durationMs: number = 2200): void {
    this.clearToastTimer();
    this.sessionState.toastText = message;
    this.toastTimer = setTimeout(() => {
      this.toastTimer = -1;
      this.sessionState.toastText = '';
    }, durationMs);
  }

  private clearToastTimer(): void {
    if (this.toastTimer >= 0) {
      clearTimeout(this.toastTimer);
      this.toastTimer = -1;
    }
  }

  private clearHomeRefreshTimer(): void {
    if (this.homeRefreshTimer >= 0) {
      clearTimeout(this.homeRefreshTimer);
      this.homeRefreshTimer = -1;
    }
  }

  private clearDetailLoadTimer(): void {
    if (this.detailLoadTimer >= 0) {
      clearTimeout(this.detailLoadTimer);
      this.detailLoadTimer = -1;
    }
  }

  private clearPendingVideoSourceTimer(): void {
    if (this.pendingVideoSourceTimer >= 0) {
      clearTimeout(this.pendingVideoSourceTimer);
      this.pendingVideoSourceTimer = -1;
    }
  }

  private clearLoadMoreTimers(): void {
    if (this.homeLoadMoreTimer >= 0) {
      clearTimeout(this.homeLoadMoreTimer);
      this.homeLoadMoreTimer = -1;
    }
    if (this.detailLoadMoreTimer >= 0) {
      clearTimeout(this.detailLoadMoreTimer);
      this.detailLoadMoreTimer = -1;
    }
    if (this.profileLoadMoreTimer >= 0) {
      clearTimeout(this.profileLoadMoreTimer);
      this.profileLoadMoreTimer = -1;
    }
    if (this.searchLoadMoreTimer >= 0) {
      clearTimeout(this.searchLoadMoreTimer);
      this.searchLoadMoreTimer = -1;
    }
    if (this.notifLoadMoreTimer >= 0) {
      clearTimeout(this.notifLoadMoreTimer);
      this.notifLoadMoreTimer = -1;
    }
    if (this.autoContinueTimer >= 0) {
      clearTimeout(this.autoContinueTimer);
      this.autoContinueTimer = -1;
    }
  }

  private clearSearchLoadTimer(): void {
    if (this.searchLoadTimer >= 0) {
      clearTimeout(this.searchLoadTimer);
      this.searchLoadTimer = -1;
    }
  }

  private clearNotifRefreshTimer(): void {
    if (this.notifRefreshTimer >= 0) {
      clearTimeout(this.notifRefreshTimer);
      this.notifRefreshTimer = -1;
    }
  }

  private clearAccountVerifyTimer(): void {
    if (this.accountVerifyTimer >= 0) {
      clearTimeout(this.accountVerifyTimer);
      this.accountVerifyTimer = -1;
    }
  }

  // ==================== NAVIGATION & TABS ====================

  handleBackOverlay(): boolean {
    while (this.overlayHistory.length > 0) {
      const top = this.overlayHistory[this.overlayHistory.length - 1];
      if (top === 'detail' && this.detail.open) {
        this.closeDetail();
        return true;
      }
      if (top === 'profile' && this.profile.open) {
        this.closeProfile();
        return true;
      }
      this.overlayHistory.pop();
    }
    if (this.detail.open) {
      this.closeDetail();
      return true;
    }
    if (this.profile.open) {
      this.closeProfile();
      return true;
    }
    return false;
  }

  private removeLastOverlayEntry(kind: 'detail' | 'profile'): void {
    for (let i = this.overlayHistory.length - 1; i >= 0; i--) {
      if (this.overlayHistory[i] === kind) {
        this.overlayHistory.splice(i, 1);
        return;
      }
    }
  }

  selectNavTab(tabIndex: number, allowSameTabRefresh: boolean = false): void {
    const wasSettingsOpen = this.sessionState.settingsOpen;
    this.sessionState.drawerOpen = false;
    if (wasSettingsOpen) {
      this.sessionState.settingsOpen = false;
    }
    const prevTab = this.sessionState.activeNavTab;
    const sameTab = prevTab === tabIndex && !wasSettingsOpen;

    // Close overlays cleanly without firing a redundant underlying navigate (we're navigating right below).
    this.overlayHistory.length = 0;
    if (this.detail.open) this.closeAllDetails(false);
    if (this.profile.open) this.closeAllProfiles(false);
    this.theme.activeOverlay = 'none';

    if (prevTab === 3 && tabIndex !== 3) {
      // ChatView unmount owns chatSession.detach() cleanly via onChatViewDisappear(mountId).
      this.cancelChatReads();
    }

    this.sessionState.activeNavTab = tabIndex;
    this.syncSessionForegroundStates();
    if (!sameTab) {
      QmartBugSdk.addBreadcrumb('nav', 'Tab: ' + tabIndex.toString());
    }

    if (tabIndex === 0) {
      this.cancelInboxReads();
      this.activeRouteKind = 'home';
      if (sameTab) {
        this.home.scrollToTopSeq++;
        if (allowSameTabRefresh) {
          this.refreshHome();
        }
      } else {
        const activeCount = this.home.activeTab === 1 ? this.home.count1 : this.home.count0;
        if (this.theme.bridgeActive) {
          if (activeCount === 0) {
            this.loadHomeFromBridge(this.home.activeTab, false, false);
          }
          return;
        }
        if (activeCount === 0 || !pathsEquivalent(this.session.path(), '/home')) {
          this.pendingHomeTabAfterLoad = this.home.activeTab === 1 ? 1 : -1;
          this.session.loadHome(false);
        }
      }
      return;
    }
    if (tabIndex === 1) {
      this.cancelInboxReads();
      this.activeRouteKind = 'search';
      if (this.theme.bridgeActive) {
        if (sameTab && this.search.submittedQuery) {
          this.executeSearch(this.search.submittedQuery, this.search.mode);
        } else if (!this.search.submittedQuery &&
            (sameTab || (this.search.exploreTrends.length === 0 && this.search.explorePostCount === 0))) {
          this.loadExploreFromBridge(this.search.exploreTab, sameTab);
        }
        return;
      }
      if (sameTab && this.search.submittedQuery) {
        this.executeSearch(this.search.submittedQuery, this.search.mode);
      } else if (this.lastSearchPath && !pathsEquivalent(this.session.path(), this.lastSearchPath)) {
        this.searchRequestEpoch = this.session.navigate(this.lastSearchPath, false);
      }
      return;
    }
    if (tabIndex === 2) {
      this.openNotifications(this.notifications.categoryIndex, sameTab);
      return;
    }
    if (tabIndex === 3) {
      this.openChat(sameTab);
      return;
    }
    if (tabIndex === 4) {
      this.cancelInboxReads();
      this.activeRouteKind = 'settings';
      return;
    }
  }

  // ==================== NOTIFICATIONS ====================

  openNotifications(categoryIndex: number = 0, forceReload: boolean = false): void {
    const idx = categoryIndex >= 0 && categoryIndex <= 2 ? categoryIndex : 0;
    this.cancelNotifFallback();
    this.clearNotifRefreshTimer();
    this.notifFallbackRetried = false;
    this.activeRouteKind = 'notifications';
    this.notifications.categoryIndex = idx;
    this.notifications.errorText = '';
    const path = this.notifications.categoryPath(idx);
    const hasExisting = this.notifications.countFor(idx) > 0;
    this.notifications.setLoading(idx, !hasExisting);
    this.notifications.refreshing = forceReload;
    this.notifications.loadingMore = false;
    if (this.theme.bridgeActive) {
      this.loadNotificationsFromBridge(idx, forceReload);
      return;
    }
    this.notifRequestEpoch = this.session.navigate(path, forceReload);
    hilog.warn(0, TAG, 'Notif open idx=%{public}d path=%{public}s reload=%{public}s epoch=%{public}d',
      idx, path, forceReload ? '1' : '0', this.notifRequestEpoch);
    if (this.notifHasApi[idx] && hasExisting) {
      // Do NOT run the DOM fallback when API already populated items (avoids prematurely clearing refreshing=false).
      if (forceReload) {
        this.notifRefreshTimer = setTimeout(() => {
          this.notifRefreshTimer = -1;
          this.notifications.refreshing = false;
          this.notifications.setLoading(idx, false);
        }, 7000);
      }
    } else {
      this.scheduleNotifFallback(idx, path, 0, 0);
    }
  }

  refreshNotifications(): void {
    this.openNotifications(this.notifications.categoryIndex, true);
  }

  onNotificationsScrollState(idx: number, _firstVisibleIndex: number, lastVisibleIndex: number): void {
    if (idx !== this.notifications.categoryIndex) return;
    const count = this.notifications.countFor(idx);
    if (count > 0 && lastVisibleIndex >= Math.max(0, count - 6)) {
      this.loadMoreNotifications(idx);
    }
  }

  loadMoreNotifications(idx: number = this.notifications.categoryIndex): void {
    if (this.activeRouteKind !== 'notifications' || idx !== this.notifications.categoryIndex ||
        this.notifications.loadingMore) {
      return;
    }
    if (this.theme.bridgeActive) {
      this.loadNotificationsFromBridge(idx, false, true);
      return;
    }
    const dispatched = this.session.loadMore(false);
    if (!dispatched) return;
    this.notifications.loadingMore = true;
    if (this.notifLoadMoreTimer >= 0) clearTimeout(this.notifLoadMoreTimer);
    this.notifLoadMoreTimer = setTimeout(() => {
      this.notifLoadMoreTimer = -1;
      this.notifications.loadingMore = false;
    }, 3500);
    if (!this.notifHasApi[idx]) {
      this.scheduleNotifFallback(idx, this.notifications.categoryPath(idx), 1);
    }
  }

  openNotificationItem(item: NotificationItem): void {
    if (!item) return;
    if (item.targetPost && item.targetPost.id) {
      this.openPost(item.targetPost);
      return;
    }
    if (!item.targetPath) return;
    const statusMatch = /^\/(?:([A-Za-z0-9_]{1,15})|i\/web)\/status\/(\d{1,24})$/.exec(item.targetPath);
    if (statusMatch) {
      const stub = new PostData();
      stub.id = statusMatch[2];
      stub.handle = statusMatch[1] || '';
      stub.name = item.actorName || (stub.handle ? '@' + stub.handle : '');
      stub.avatar = item.actorAvatars.length ? item.actorAvatars[0] : '';
      stub.body = item.body || item.headline;
      stub.partial = true;
      stub.finalizeTokens();
      this.openPost(stub);
      return;
    }
    const profileMatch = /^\/([A-Za-z0-9_]{1,15})$/.exec(item.targetPath);
    if (profileMatch && !RESERVED_X_PATHS.has(profileMatch[1].toLowerCase())) {
      this.openProfile(profileMatch[1]);
      return;
    }
    this.openWebSheet(item.headline || '通知', item.targetPath, false);
  }

  private ingestNotifications(categoryIdx: number, incoming: NotificationItem[], prepend: boolean, fromApi: boolean = false): void {
    if (!fromApi && this.notifHasApi[categoryIdx]) {
      this.notifications.setLoading(categoryIdx, false);
      this.notifications.refreshing = false;
      this.notifications.loadingMore = false;
      return;
    }
    this.cancelNotifFallback();
    this.clearNotifRefreshTimer();
    if (fromApi) {
      this.notifHasApi[categoryIdx] = true;
    }
    let base = this.notifications.sources[categoryIdx].all();
    // Replace synthetic DOM fallback items when authoritative API notifications arrive (eliminates duplicates).
    if (fromApi && base.some((n: NotificationItem) => n.id.startsWith('dom:'))) {
      base = base.filter((n: NotificationItem) => !n.id.startsWith('dom:'));
    }
    const prevIds = new Set<string>(base.map((n: NotificationItem) => n.id));
    const merged = mergeNotificationLists(base, incoming, prepend);
    this.notifications.sources[categoryIdx].update(merged);
    this.notifications.setCount(categoryIdx, merged.length);
    this.notifications.setLoading(categoryIdx, false);
    this.notifications.refreshing = false;
    this.notifications.loadingMore = false;
    this.notifications.errorText = '';
    // Local-mode X API -> Q Push auto-forwarding (skip baseline & VPS mode to avoid duplicates)
    if (fromApi && categoryIdx === 0 && !this.theme.bridgeActive) {
      if (!this.localNotifBaselineSynced) {
        this.localNotifBaselineSynced = true;
      } else {
        for (let i = 0; i < Math.min(incoming.length, 5); i++) {
          const item = incoming[i];
          if (!item.id || prevIds.has(item.id) || !item.unread) continue;
          if (item.kind === 'reply' || item.kind === 'mention' || item.kind === 'quote' || item.kind === 'follow') {
            const title = item.headline || (item.actorName ? item.actorName + ' 互动了你' : 'Qwitter 新通知');
            const body = item.body || (item.targetPost ? item.targetPost.body : '') || title;
            QidPushService.forwardLocalXEventIfEnabled(
              'notif:' + item.id,
              title,
              body,
              item.kind,
              item.targetPath,
              '',
              item.actorHandle
            );
          }
        }
      }
    }
  }

  private cancelNotifFallback(): void {
    this.notifGeneration++;
    if (this.notifFallbackTimer >= 0) {
      clearTimeout(this.notifFallbackTimer);
      this.notifFallbackTimer = -1;
    }
  }

  private scheduleNotifFallback(categoryIdx: number, path: string, attempt: number, waitReadyTicks: number = 0): void {
    const delays = [700, 1200, 1800, 2400, 3200, 4000];
    if (attempt >= delays.length) {
      hilog.warn(0, TAG, 'Notif DOM exhausted idx=%{public}d path=%{public}s cur=%{public}s count=%{public}d',
        categoryIdx, path, this.session.path(), this.notifications.countFor(categoryIdx));
      this.notifications.setLoading(categoryIdx, false);
      this.notifications.refreshing = false;
      this.notifications.loadingMore = false;
      return;
    }
    const gen = this.notifGeneration;
    if (this.notifFallbackTimer >= 0) clearTimeout(this.notifFallbackTimer);
    const delayMs = !this.session.isReady() && waitReadyTicks < 16 ? 450 : delays[attempt];
    this.notifFallbackTimer = setTimeout(() => {
      this.notifFallbackTimer = -1;
      if (gen !== this.notifGeneration || !this.theme.foreground || this.activeRouteKind !== 'notifications') return;
      if (this.notifHasApi[categoryIdx] && this.notifications.countFor(categoryIdx) > 0) {
        this.notifications.setLoading(categoryIdx, false);
        this.notifications.refreshing = false;
        this.notifications.loadingMore = false;
        return;
      }
      if (!this.session.isReady() && waitReadyTicks < 16) {
        this.scheduleNotifFallback(categoryIdx, path, attempt, waitReadyTicks + 1);
        return;
      }
      this.session.readInbox(path, '').then((page: InboxPage | null) => {
        if (gen !== this.notifGeneration) return;
        hilog.warn(0, TAG, 'Notif DOM attempt=%{public}d rows=%{public}d empty=%{public}s cur=%{public}s',
          attempt, page ? page.rows.length : -1, page && page.empty ? '1' : '0', this.session.path());
        if (page && page.rows.length > 0) {
          const items = page.rows.map((r: InboxRow) => this.inboxRowToNotification(r));
          this.ingestNotifications(categoryIdx, items, !this.notifications.loadingMore, false);
          return;
        }
        if (page && page.empty) {
          this.notifications.setLoading(categoryIdx, false);
          this.notifications.refreshing = false;
          this.notifications.loadingMore = false;
          return;
        }
        if (attempt === 2 && !this.notifFallbackRetried && !this.notifHasApi[categoryIdx] &&
            this.notifications.countFor(categoryIdx) === 0) {
          this.notifFallbackRetried = true;
          hilog.warn(0, TAG, 'Notif SPA stalled, forcing full load path=%{public}s', path);
          this.notifRequestEpoch = this.session.navigate(path, true);
          this.scheduleNotifFallback(categoryIdx, path, attempt + 1, 0);
          return;
        }
        this.scheduleNotifFallback(categoryIdx, path, attempt + 1, waitReadyTicks);
      }).catch(() => {
        if (gen === this.notifGeneration) {
          this.scheduleNotifFallback(categoryIdx, path, attempt + 1, waitReadyTicks);
        }
      });
    }, delayMs);
  }

  private inboxRowToNotification(row: InboxRow): NotificationItem {
    const item = new NotificationItem();
    item.id = 'dom:' + row.id;
    item.headline = row.title || row.text;
    item.body = row.title && row.text && row.text !== row.title ? row.text : '';
    item.targetPath = row.path || '';
    item.time = row.time || '';
    item.unread = row.unread;
    if (row.avatar) item.actorAvatars = [row.avatar];
    let kind: NotificationKind = 'generic';
    if (row.kind === 'notification-post') kind = 'reply';
    else if (/liked|喜欢|喜歡/i.test(item.headline)) kind = 'like';
    else if (/reposted|转帖|轉帖|转发|轉發/i.test(item.headline)) kind = 'repost';
    else if (/followed|关注|關注/i.test(item.headline)) kind = 'follow';
    item.kind = kind;
    return item;
  }

  // ==================== DIRECT MESSAGES / CHAT ====================

  openChat(forceReload: boolean = false): void {
    this.cancelChatReads();
    this.activeRouteKind = 'chat';
    this.chat.chatEverOpened = true;
    this.chat.activeConversation = null;
    this.chat.interactiveWeb = false;
    this.chatFallbackToIChatTried = false;
    // Keep Chat WebView active while loading/hydrating XChat so 4.5s idle-park never freezes IndexedDB/decryption!
    this.chatSession.setIdleParkEnabled(false);
    this.chat.errorText = '';
    if (this.chat.conversationCount === 0) {
      this.chat.loading = true;
    } else {
      this.chat.loading = false;
    }
    this.chat.refreshing = forceReload;
    this.syncSessionForegroundStates();
    if (this.theme.bridgeActive) {
      this.loadChatFromBridge(forceReload);
      return;
    }
    if (forceReload) {
      this.chatHasRestApi = false;
      this.chatRedirectedToChatHost = false;
      const targetUrl = this.chat.embeddedChat ? 'https://chat.x.com/' :
        (this.chatUsesXChat ? X_ORIGIN + '/i/chat' : X_ORIGIN + '/messages');
      this.chatSession.loadAbsoluteUrl(targetUrl);
    } else if (this.chatSession.isReady()) {
      this.chatSession.ensureActive();
    }
    hilog.warn(0, TAG, 'Chat open reload=%{public}s embedded=%{public}s xchat=%{public}s convs=%{public}d',
      forceReload ? '1' : '0', this.chat.embeddedChat ? '1' : '0',
      this.chatUsesXChat ? '1' : '0', this.chat.conversationCount);
    this.scheduleChatDomRead('list', '', 0, 0);
  }

  refreshChatList(): void {
    this.cancelChatReads();
    this.chat.chatEverOpened = true;
    this.chat.refreshing = true;
    this.chat.errorText = '';
    if (this.theme.bridgeActive) {
      this.loadChatFromBridge(true);
      return;
    }
    this.chatHasRestApi = false;
    this.chatRedirectedToChatHost = false;
    this.chatFallbackToIChatTried = false;
    this.chatSession.setIdleParkEnabled(false);
    const targetUrl = this.chat.embeddedChat ? 'https://chat.x.com/' :
      (this.chatUsesXChat ? X_ORIGIN + '/i/chat' : X_ORIGIN + '/messages');
    this.chatSession.loadAbsoluteUrl(targetUrl);
    this.scheduleChatDomRead('list', '', 0, 0);
  }

  refreshChat(): void {
    if (this.chat.activeConversation) {
      if (this.theme.bridgeActive) {
        this.chat.backfillInProgress = true;
        this.loadChatMessagesFromBridge(this.chat.activeConversation, true);
        return;
      }
      this.openChatConversation(this.chat.activeConversation);
      return;
    }
    this.openChat(true);
  }

  loadMoreChatConversations(): void {
    if (this.activeRouteKind !== 'chat' || (!this.theme.usesSideRail() && this.chat.activeConversation)) return;
    if (this.theme.bridgeActive) return;
    this.chatSession.loadMore(false);
    if (!this.chatHasRestApi) {
      this.scheduleChatDomRead('list', '', 0, 0);
    }
  }

  openChatConversation(conv: DmConversation): void {
    if (!conv) return;
    this.cancelChatReads();
    this.activeRouteKind = 'chat';
    this.chat.activeConversation = conv;
    this.chat.interactiveWeb = false;
    this.chat.loadingOlderMessages = false;
    this.chat.hasOlderMessages = false;
    this.chat.backfillInProgress = false;
    this.chat.fullySynced = false;
    this.chat.totalCachedMessages = 0;
    this.chatSession.setIdleParkEnabled(false);
    this.syncSessionForegroundStates();
    const cachedMsgs = this.dmMessagesCache.get(conv.id) || [];
    this.chat.messagesSource.update(cachedMsgs);
    this.chat.messageCount = cachedMsgs.length;
    this.chat.messagesLoading = cachedMsgs.length === 0;
    this.chat.backfillInProgress = false;
    this.chat.fullySynced = false;
    this.chat.totalCachedMessages = cachedMsgs.length;
    if (this.theme.bridgeActive) {
      if (conv.unread) {
        conv.unread = false;
        this.bridge.markDmRead(conv.id).catch(() => {});
      }
      // Instant SQLite cache open (<100ms, never blocks on Playwright); VPS streams full E2EE backfill in background!
      this.loadChatMessagesFromBridge(conv, false);
      return;
    }

    const directUrl = chatConversationUrl(conv.path);
    const isSameOriginPath = conv.path.startsWith('/i/chat/') || conv.path.startsWith('/messages/');
    if (isSameOriginPath && this.chatSession.isReady() && !this.chat.embeddedChat) {
      // Instant React Router SPA navigation (<300ms) keeps XChat's in-memory E2EE keys & hydrated state alive!
      this.pendingChatOpenKey = '';
      this.chatSession.navigate(conv.path, false);
      this.scheduleChatDomRead('detail', '', 0, 0);
    } else if (directUrl) {
      this.pendingChatOpenKey = '';
      this.chatSession.loadAbsoluteUrl(directUrl);
      this.scheduleChatDomRead('detail', '', 0, 0);
    } else {
      const key = conv.domKey || (conv.id.startsWith('c:') ? conv.id : 'c:' + conv.id);
      this.pendingChatOpenKey = key;
      this.scheduleChatDomRead('detail', key, 0, 0);
    }
  }

  closeChatConversation(): void {
    const prev = this.chat.activeConversation;
    this.cancelChatReads();
    this.pendingChatOpenKey = '';
    this.chat.activeConversation = null;
    this.chat.interactiveWeb = false;
    this.chatSession.setIdleParkEnabled(true);
    this.chat.messagesSource.clear();
    this.chat.messageCount = 0;
    this.chat.messagesLoading = false;
    this.chat.loadingOlderMessages = false;
    this.chat.hasOlderMessages = false;
    this.chat.backfillInProgress = false;
    this.chat.fullySynced = false;
    this.chat.totalCachedMessages = 0;
    // On single-pane portrait layouts without REST API, return hidden WebView to inbox list via fast SPA nav.
    if (prev && !this.chatHasRestApi && !this.theme.usesSideRail() && this.chatSession.isAttached()) {
      if (!this.chat.embeddedChat && this.chatSession.isReady()) {
        this.chatSession.navigate(this.chatUsesXChat ? '/i/chat' : '/messages', false);
      } else {
        this.chatSession.loadAbsoluteUrl(this.chat.embeddedChat ? 'https://chat.x.com/' : X_ORIGIN + '/i/chat');
      }
    }
  }

  toggleChatInteractiveWeb(show: boolean): void {
    this.chat.interactiveWeb = show;
    this.chatSession.setIdleParkEnabled(!show);
    if (this.chatSession.isAttached()) {
      try {
        this.chatSession.controller.setAudioMuted(!show);
        this.chatSession.controller.runJavaScript(
          'window.__qyxAllowWebVideo = ' + (show ? 'true' : 'false') + ';'
        ).catch(() => {});
      } catch (_) {}
    }
    this.syncSessionForegroundStates();
    if (!show && this.activeRouteKind === 'chat') {
      this.scheduleChatDomRead(this.chat.activeConversation ? 'detail' : 'list', '', 0, 0);
    }
  }

  async sendChatMessage(rawText: string, replyToMessage: DmMessage | null = null, mediaId: string = '', mediaPreviewUri: string = ''): Promise<boolean> {
    const conv = this.chat.activeConversation;
    const text = (rawText || '').trim();
    const cleanMediaId = (mediaId || '').trim();
    if (!conv || (!text && !cleanMediaId) || this.chat.sending) return false;
    if (this.chat.locked) {
      this.showToast('加密私信需先输入密码解锁');
      return false;
    }

    const convId = conv.id;
    const convKey = conv.domKey || (conv.id.startsWith('c:') ? conv.id : 'c:' + conv.id);
    const beforeList = this.chat.messagesSource.all();
    const isDomTimestampMode = beforeList.length > 0 && !beforeList.some((m: DmMessage) => m.timestampMs > 0);
    const optimistic = new DmMessage();
    optimistic.id = 'pending:' + Date.now().toString();
    optimistic.conversationId = convId;
    optimistic.senderId = this.sessionState.ownUserId;
    optimistic.senderHandle = this.sessionState.ownHandle;
    optimistic.senderName = this.sessionState.ownName || this.sessionState.ownHandle;
    optimistic.senderAvatar = this.sessionState.ownAvatar;
    optimistic.text = text;
    if (mediaPreviewUri) optimistic.mediaUrl = mediaPreviewUri;
    if (replyToMessage && replyToMessage.id) {
      optimistic.replyToMessageId = replyToMessage.id;
      optimistic.replyToSenderName = replyToMessage.outgoing ? '你' : (replyToMessage.senderName || conv.title);
      optimistic.replyToText = replyToMessage.text || (replyToMessage.isSticker ? '[贴纸]' : (replyToMessage.mediaUrl ? '[媒体]' : ''));
    }
    optimistic.time = '发送中…';
    // Keep timestampMs=0 in DOM-only threads so mergeDmMessages never sorts peer replies (ts=0) above sent messages!
    optimistic.timestampMs = isDomTimestampMode ? 0 : Date.now();
    optimistic.outgoing = true;
    optimistic.pending = true;

    const withPending = beforeList.concat([optimistic]);
    this.chat.messagesSource.update(withPending);
    this.chat.messageCount = withPending.length;
    this.chat.sending = true;

    // Fast VPS Bridge direct DM send (supports quoted reply_to_dm_id, media_id, and unlocked E2EE XChat!)
    if (this.theme.bridgeActive) {
      try {
        const res = await this.bridge.sendDmMessage(convId, text, replyToMessage ? replyToMessage.id : '', cleanMediaId);
        this.chat.sending = false;
        if (res.ok) {
          if (this.chat.activeConversation?.id === convId) {
            const current = this.chat.messagesSource.all().map((m: DmMessage) => {
              if (m.id !== optimistic.id) return m;
              const done = new DmMessage();
              done.id = res.messageId || m.id;
              done.conversationId = m.conversationId;
              done.senderId = m.senderId;
              done.senderName = m.senderName;
              done.senderHandle = m.senderHandle;
              done.senderAvatar = m.senderAvatar;
              done.text = m.text;
              done.mediaUrl = m.mediaUrl;
              done.replyToMessageId = m.replyToMessageId;
              done.replyToSenderName = m.replyToSenderName;
              done.replyToText = m.replyToText;
              done.time = '刚刚';
              done.timestampMs = m.timestampMs;
              done.outgoing = true;
              done.pending = false;
              return done;
            });
            this.chat.messagesSource.update(current);
            this.chat.messageCount = current.length;
            this.putDmMessagesCache(convId, current);
            this.loadChatMessagesFromBridge(conv, true);
          }
          return true;
        }
      } catch (err) {
        this.chat.sending = false;
        const msg = (err as Error)?.message || '通过 VPS 发送私信失败';
        this.showToast(msg);
      }
      if (this.chat.activeConversation?.id === convId) {
        const rolledBack = this.chat.messagesSource.all().filter((m: DmMessage) => m.id !== optimistic.id);
        this.chat.messagesSource.update(rolledBack);
        this.chat.messageCount = rolledBack.length;
      }
      return false;
    }

    this.chatSession.setIdleParkEnabled(false);
    this.chatSession.ensureActive();

    const waitMs = (ms: number): Promise<void> => new Promise<void>((resolve) => {
      setTimeout(() => resolve(), ms);
    });
    const sendStartedAt = Date.now();
    const reqKey = 'dm-' + sendStartedAt.toString();
    const runStep = async (step: string): Promise<string> => {
      const payload = JSON.stringify({
        mode: 'chat',
        step,
        key: reqKey,
        target: convKey,
        text
      });
      // Atomically verify live open conversation inside the WebView (never bypass with caller-passed convKey!).
      return this.chatSession.runChatComposer(payload);
    };

    let stage = '';
    let submitted = false;
    try {
      const deadline = Date.now() + 9000;
      while (Date.now() < deadline && this.chat.activeConversation?.id === convId) {
        stage = await runStep('prepare');
        if (stage === 'prepared' || stage === 'submitted') {
          if (stage !== 'submitted') stage = await runStep('submit');
          if (stage === 'submitted') {
            submitted = true;
            break;
          }
        }
        await waitMs(250);
      }
      if (submitted) {
        const verifyUntil = Date.now() + 6500;
        while (Date.now() < verifyUntil && this.chat.activeConversation?.id === convId) {
          if (this.lastDmSendConfirmedAt >= sendStartedAt) {
            stage = 'confirmed';
            break;
          }
          stage = await runStep('verify');
          if (stage === 'confirmed') break;
          await waitMs(350);
        }
      }
    } catch (_) {
      stage = 'error';
    } finally {
      this.chat.sending = false;
      this.chatSession.setIdleParkEnabled(!this.chat.interactiveWeb);
    }

    const stillOnSameConv = this.chat.activeConversation?.id === convId;
    const confirmed = stage === 'confirmed' || this.lastDmSendConfirmedAt >= sendStartedAt;
    if (confirmed) {
      if (stillOnSameConv) {
        const current = this.chat.messagesSource.all().map((m: DmMessage) => {
          if (m.id !== optimistic.id) return m;
          const done = new DmMessage();
          done.id = m.id;
          done.conversationId = m.conversationId;
          done.senderId = m.senderId;
          done.senderName = m.senderName;
          done.senderHandle = m.senderHandle;
          done.senderAvatar = m.senderAvatar;
          done.text = m.text;
          done.time = '刚刚';
          done.timestampMs = m.timestampMs;
          done.outgoing = true;
          done.pending = false;
          return done;
        });
        this.chat.messagesSource.update(current);
        this.chat.messageCount = current.length;
        this.putDmMessagesCache(convId, current);
        this.scheduleChatDomRead('detail', '', 0, 0);
      }
      return true;
    }

    if (stillOnSameConv) {
      const rolledBack = this.chat.messagesSource.all().filter((m: DmMessage) => m.id !== optimistic.id);
      this.chat.messagesSource.update(rolledBack);
      this.chat.messageCount = rolledBack.length;
      if (submitted) {
        this.scheduleChatDomRead('detail', '', 0, 0);
        this.showToast('消息已提交但尚未确认，请稍候刷新查看');
        return true;
      }
    }
    this.showToast('私信发送失败，可点击右上角网页模式发送');
    return false;
  }

  async toggleChatReaction(targetMsg: DmMessage, emoji: string): Promise<void> {
    const conv = this.chat.activeConversation;
    const cleanEmoji = (emoji || '').trim();
    if (!conv || !targetMsg || !targetMsg.id || !cleanEmoji) return;
    if (targetMsg.pending || targetMsg.id.startsWith('pending:') || targetMsg.id.startsWith('dom:')) {
      this.showToast('该消息暂不支持表情回应');
      return;
    }
    const convId = conv.id;
    const prevList = this.chat.messagesSource.all();
    const toggled = toggleReactionOnMessage(
      targetMsg,
      cleanEmoji,
      this.sessionState.ownUserId,
      this.sessionState.ownHandle,
      this.sessionState.ownName || this.sessionState.ownHandle
    );
    const optimisticList = prevList.map((m: DmMessage) => (m.id === targetMsg.id ? toggled.next : m));
    this.chat.messagesSource.update(optimisticList);
    this.putDmMessagesCache(convId, optimisticList);

    let ok = false;
    try {
      if (this.theme.bridgeActive) {
        ok = await this.bridge.sendDmReaction(convId, targetMsg.id, cleanEmoji, !toggled.added);
      } else if (this.chatSession.isAttached()) {
        const endpoint = toggled.added
          ? '/i/api/1.1/dm/reaction/new.json'
          : '/i/api/1.1/dm/reaction/delete.json';
        const js = `(async()=>{try{const m=document.cookie.match(/(?:^|;\\s*)ct0=([^;]+)/);const ct0=m?decodeURIComponent(m[1]):'';const qs=new URLSearchParams({dm_id:${JSON.stringify(targetMsg.id)},conversation_id:${JSON.stringify(convId)},reaction_key:'emoji',emoji_reaction:${JSON.stringify(cleanEmoji)}});const r=await fetch(${JSON.stringify(endpoint)}+'?'+qs.toString(),{method:'POST',credentials:'include',headers:{'authorization':'Bearer AAAAAAAAAAAAAAAAAAAAANRILgAAAAAAnNwIzUejRCOuH5E6I8xnZz4puTs%3D1Zv7ttfk8LF81IUq16cHjhLTvJu4FA33AGWWjCpTnA','x-csrf-token':ct0,'x-twitter-auth-type':'OAuth2Session','x-twitter-active-user':'yes'}});return r.ok?'ok':('http_'+r.status);}catch(e){return 'err';}})()`;
        const res = await this.chatSession.controller.runJavaScript(js);
        ok = res === '"ok"' || res === 'ok';
      }
    } catch (_) {
      ok = false;
    }

    if (!ok) {
      if (this.chat.activeConversation?.id === convId) {
        this.chat.messagesSource.update(prevList);
        this.putDmMessagesCache(convId, prevList);
      }
      this.showToast('表情回应同步失败，请稍后重试');
    }
  }

  async sendChatMediaAttachment(att: PostAttachment, caption: string = '', replyToMessage: DmMessage | null = null): Promise<boolean> {
    const conv = this.chat.activeConversation;
    if (!conv || !att || !this.theme.bridgeActive || this.chat.sending) return false;
    if (att.size > 25 * 1024 * 1024) {
      this.showToast('媒体文件超过 25MB 上限');
      return false;
    }
    this.chat.sending = true;
    this.showToast('正在上传私信媒体…');
    try {
      const opened = fileIo.openSync(att.uri, fileIo.OpenMode.READ_ONLY);
      let b64 = '';
      try {
        const buf = new ArrayBuffer(att.size);
        let offset = 0;
        while (offset < att.size) {
          const readLen = fileIo.readSync(opened.fd, buf, { offset, length: att.size - offset });
          if (readLen <= 0) break;
          offset += readLen;
        }
        const bytes = offset === att.size ? new Uint8Array(buf) : new Uint8Array(buf, 0, offset);
        b64 = new util.Base64Helper().encodeToStringSync(bytes);
      } finally {
        try { fileIo.closeSync(opened); } catch (_) {}
      }
      const cat = att.type === 'image/gif' ? 'dm_gif' : (att.type.startsWith('video/') ? 'dm_video' : 'dm_image');
      const upRes = await this.bridge.uploadMedia(b64, att.type, cat);
      this.chat.sending = false;
      if (!upRes.ok || !upRes.mediaId) {
        this.showToast(upRes.detail || '私信媒体上传失败');
        return false;
      }
      return await this.sendChatMessage(caption, replyToMessage, upRes.mediaId, att.type.startsWith('image/') ? att.uri : '');
    } catch (err) {
      this.chat.sending = false;
      this.showToast((err as Error)?.message || '私信媒体发送失败');
      return false;
    }
  }

  async deleteChatMessage(targetMsg: DmMessage): Promise<void> {
    const conv = this.chat.activeConversation;
    if (!conv || !targetMsg || !targetMsg.id || !this.theme.bridgeActive) return;
    if (!/^\d{1,24}$/.test(targetMsg.id)) {
      this.showToast('当前消息暂不支持删除');
      return;
    }
    const convId = conv.id;
    const prevList = this.chat.messagesSource.all();
    const filtered = prevList.filter((m: DmMessage) => m.id !== targetMsg.id);
    this.chat.messagesSource.update(filtered);
    this.chat.messageCount = filtered.length;
    this.putDmMessagesCache(convId, filtered);
    try {
      const ok = await this.bridge.deleteDmMessage(convId, targetMsg.id);
      if (ok) {
        this.showToast('已删除消息');
      } else {
        this.chat.messagesSource.update(prevList);
        this.chat.messageCount = prevList.length;
        this.putDmMessagesCache(convId, prevList);
        this.showToast('删除消息失败，请重试');
      }
    } catch (_) {
      this.chat.messagesSource.update(prevList);
      this.chat.messageCount = prevList.length;
      this.putDmMessagesCache(convId, prevList);
      this.showToast('删除消息失败，请重试');
    }
  }

  handleDeepLink(rawUri: string): void {
    const uri = (rawUri || '').trim();
    if (!uri || !uri.toLowerCase().startsWith('qwitter://')) return;
    const withoutScheme = uri.slice('qwitter://'.length).replace(/^\/+/, '');
    const qIdx = withoutScheme.indexOf('?');
    const pathPart = qIdx >= 0 ? withoutScheme.slice(0, qIdx) : withoutScheme;
    const parts = pathPart.split('/').filter((s: string) => s.length > 0);
    const host = (parts[0] || '').toLowerCase();
    const arg = parts[1] ? decodeURIComponent(parts[1]) : '';

    if (host === 'auth') return; // Handled by QID OAuth callback
    this.sessionState.settingsOpen = false;
    this.sessionState.drawerOpen = false;

    if (host === 'notifications') {
      if (this.detail.open) this.closeAllDetails(false);
      if (this.profile.open) this.closeAllProfiles(false);
      this.selectNavTab(2, true);
      return;
    }
    if (host === 'chat') {
      if (this.detail.open) this.closeAllDetails(false);
      if (this.profile.open) this.closeAllProfiles(false);
      this.selectNavTab(3, false);
      if (arg) {
        const existing = this.chat.conversationsSource.all().find((c: DmConversation) => c.id === arg);
        if (existing) {
          this.openChatConversation(existing);
        } else {
          const stub = new DmConversation();
          stub.id = arg;
          stub.title = '私信对话';
          stub.path = '/messages/' + arg;
          this.openChatConversation(stub);
        }
      }
      return;
    }
    if (host === 'tweet' && /^\d{1,24}$/.test(arg)) {
      this.openBodyLink(X_ORIGIN + '/i/web/status/' + arg);
      return;
    }
    if (host === 'profile' && arg) {
      this.openProfile(arg.replace(/^@/, ''));
      return;
    }
    if (host === 'home' || host === 'open') {
      if (this.detail.open) this.closeAllDetails(false);
      if (this.profile.open) this.closeAllProfiles(false);
      this.selectNavTab(0, false);
    }
  }

  onChatViewAppear(mountId: number): void {
    this.activeChatMountId = mountId;
    this.syncSessionForegroundStates();
  }

  onChatViewDisappear(mountId: number): void {
    if (mountId !== this.activeChatMountId) return;
    this.cancelChatReads();
    this.chatSession.detach();
    this.chatHasRestApi = false;
    this.chatRedirectedToChatHost = false;
  }

  private cancelChatReads(): void {
    this.chatGeneration++;
    this.chatHarvestGen++;
    this.clearBridgeDmBackfillTimer();
    this.chat.loadingOlderMessages = false;
    if (this.chatReadTimer >= 0) {
      clearTimeout(this.chatReadTimer);
      this.chatReadTimer = -1;
    }
    if (this.chatSyncTimer >= 0) {
      clearTimeout(this.chatSyncTimer);
      this.chatSyncTimer = -1;
    }
    if (this.chatSyncFollowupTimer >= 0) {
      clearTimeout(this.chatSyncFollowupTimer);
      this.chatSyncFollowupTimer = -1;
    }
  }

  private cancelInboxReads(): void {
    this.cancelNotifFallback();
    this.cancelChatReads();
  }

  private putDmMessagesCache(convId: string, msgs: DmMessage[]): void {
    if (!convId) return;
    this.dmMessagesCache.delete(convId);
    this.dmMessagesCache.set(convId, msgs);
    while (this.dmMessagesCache.size > MAX_DM_CACHE_CONVERSATIONS) {
      const oldest = this.dmMessagesCache.keys().next();
      if (oldest.done) break;
      this.dmMessagesCache.delete(oldest.value);
    }
  }

  private scheduleChatDomRead(mode: 'list' | 'detail', openKey: string, attempt: number, waitReadyTicks: number = 0): void {
    const delays = [500, 1000, 1500, 2200, 3000, 4000];
    if (attempt >= delays.length) {
      hilog.warn(0, TAG, 'Chat DOM exhausted mode=%{public}s path=%{public}s convs=%{public}d msgs=%{public}d locked=%{public}s',
        mode, this.chatSession.path(), this.chat.conversationCount, this.chat.messageCount, this.chat.locked ? '1' : '0');
      this.chat.loading = false;
      this.chat.refreshing = false;
      this.chat.messagesLoading = false;
      this.chatSession.setIdleParkEnabled(!this.chat.interactiveWeb);
      return;
    }
    const gen = this.chatGeneration;
    if (this.chatReadTimer >= 0) clearTimeout(this.chatReadTimer);
    const delayMs = !this.chatSession.isReady() && waitReadyTicks < 20 ? 450 : delays[attempt];
    this.chatReadTimer = setTimeout(() => {
      this.chatReadTimer = -1;
      if (gen !== this.chatGeneration || !this.theme.foreground || this.activeRouteKind !== 'chat') return;
      // Do not burn DOM read attempts while cold ChatView WebView is still booting/redirecting!
      if (!this.chatSession.isReady() && waitReadyTicks < 20) {
        this.scheduleChatDomRead(mode, openKey, attempt, waitReadyTicks + 1);
        return;
      }
      this.chatSession.readInbox('', openKey).then((page: InboxPage | null) => {
        if (gen !== this.chatGeneration) return;
        hilog.warn(0, TAG, 'Chat DOM mode=%{public}s att=%{public}d rows=%{public}d msgs=%{public}d lock=%{public}s emb=%{public}s empty=%{public}s path=%{public}s diag=%{public}s',
          mode, attempt, page ? page.rows.length : -1, page ? page.messages.length : -1,
          page && page.locked ? '1' : '0', page && page.embeddedChat ? '1' : '0',
          page && page.empty ? '1' : '0', this.chatSession.path(), page ? page.diag : '');
        if (page && page.opened && openKey) {
          this.pendingChatOpenKey = '';
        }
        const settled = this.applyChatDomPage(mode, page);
        if (settled) {
          // XChat streams/decrypts conversation rows & messages progressively: don't stop after only a tiny initial batch!
          const activeId = this.chat.activeConversation?.id || '';
          const keepHydratingList = mode === 'list' && !this.chatHasRestApi && page !== null &&
            !page.locked && !page.empty && !page.embeddedChat &&
            this.chat.conversationCount > 0 && this.chat.conversationCount < 12 && attempt < 4;
          const keepHydratingDetail = mode === 'detail' && !!activeId && !this.chatRestConvIds.has(activeId) &&
            page !== null && !page.locked && this.chat.messageCount > 0 && this.chat.messageCount < 16 && attempt < 4;
          if (keepHydratingList) {
            this.scheduleChatDomRead('list', '', attempt + 1, waitReadyTicks);
            return;
          }
          if (keepHydratingDetail) {
            if (page.hasOlderMessages && !this.chatHarvestedConvIds.has(activeId)) {
              this.chatHarvestedConvIds.add(activeId);
              this.harvestOlderXChatMessages(activeId, 4, true).catch(() => {});
            } else {
              this.scheduleChatDomRead('detail', '', attempt + 1, waitReadyTicks);
            }
            return;
          }
          if (mode === 'detail' && activeId && page !== null && !page.locked &&
              !this.chatRestConvIds.has(activeId) && page.hasOlderMessages &&
              this.chat.messageCount < 16 && !this.chatHarvestedConvIds.has(activeId)) {
            this.chatHarvestedConvIds.add(activeId);
            this.harvestOlderXChatMessages(activeId, 4, true).catch(() => {});
            return;
          }
          if (!this.chat.loading && !this.chat.messagesLoading) {
            this.chatSession.setIdleParkEnabled(!this.chat.interactiveWeb);
          }
          return;
        }
        // If /messages stayed blank with neither REST API nor rows/lock/embed, try navigating directly to /i/chat once!
        if (mode === 'list' && attempt === 2 && !this.chatHasRestApi && !this.chatFallbackToIChatTried &&
            this.chat.conversationCount === 0 && (!page || (!page.rows.length && !page.locked && !page.empty && !page.embeddedChat))) {
          const cur = this.chatSession.path().toLowerCase();
          if (!cur.startsWith('/i/chat')) {
            this.chatFallbackToIChatTried = true;
            hilog.warn(0, TAG, 'Chat /messages blank, trying /i/chat directly');
            this.chatSession.loadAbsoluteUrl(X_ORIGIN + '/i/chat');
            this.scheduleChatDomRead('list', '', attempt + 1, 0);
            return;
          }
        }
        // If openKey failed because WebView is stuck on a prior conversation without list rows, return to inbox root once!
        if (openKey && page && !page.opened && page.rows.length === 0 && page.conversation && attempt === 1) {
          this.chatSession.loadAbsoluteUrl(this.chat.embeddedChat ? 'https://chat.x.com/' : X_ORIGIN + '/i/chat');
        }
        const nextKey = page && page.opened ? '' : openKey;
        this.scheduleChatDomRead(mode, nextKey, attempt + 1, waitReadyTicks);
      }).catch(() => {
        if (gen === this.chatGeneration) {
          this.scheduleChatDomRead(mode, openKey, attempt + 1, waitReadyTicks);
        }
      });
    }, delayMs);
  }

  private lookupXChatUser(convId: string, title: string, handle: string): XChatUserInfo | null {
    const ownId = (this.sessionState.ownUserId || '').trim();
    const ownHandleLower = (this.sessionState.ownHandle || '').trim().toLowerCase();
    const ids = extractParticipantUserIds(convId);
    for (let i = 0; i < ids.length; i++) {
      const uid = ids[i];
      if (ownId && uid === ownId) continue;
      const hit = this.xchatUsersById.get(uid);
      if (hit && (!ownHandleLower || hit.handle.toLowerCase() !== ownHandleLower)) {
        return hit;
      }
    }
    const cleanHandle = (handle || '').replace(/^@/, '').trim().toLowerCase();
    if (cleanHandle) {
      const cached = this.authorProfileCache.get(cleanHandle);
      if (cached && cached.avatar) {
        const info = new XChatUserInfo();
        info.handle = cached.handle;
        info.name = cached.name;
        info.avatar = cached.avatar;
        return info;
      }
    }
    const titleKey = (title || '').trim().toLowerCase();
    if (titleKey) {
      const byName = this.xchatUsersByName.get(titleKey);
      if (byName) return byName;
      if (titleKey.startsWith('@')) {
        const byAt = this.authorProfileCache.get(titleKey.slice(1));
        if (byAt && byAt.avatar) {
          const info = new XChatUserInfo();
          info.handle = byAt.handle;
          info.name = byAt.name;
          info.avatar = byAt.avatar;
          return info;
        }
      }
    }
    return null;
  }

  private enrichDmConversation(c: DmConversation): boolean {
    let changed = false;
    const info = this.lookupXChatUser(c.id, c.title, c.handle);
    if (info) {
      if (!c.avatar && info.avatar) {
        c.avatar = info.avatar;
        changed = true;
      }
      if (!c.handle && info.handle) {
        c.handle = info.handle;
        changed = true;
      }
      if ((!c.title || c.title === '私信对话') && info.name) {
        c.title = info.name;
        changed = true;
      }
    }
    return changed;
  }

  private reEnrichChatAvatars(): void {
    const existingConvs = this.chat.conversationsSource.all();
    let anyConvChanged = false;
    const nextConvs: DmConversation[] = [];
    for (let i = 0; i < existingConvs.length; i++) {
      const prev = existingConvs[i];
      const info = this.lookupXChatUser(prev.id, prev.title, prev.handle);
      if (info && ((!prev.avatar && info.avatar) || (!prev.handle && info.handle))) {
        const copy = new DmConversation();
        copy.id = prev.id;
        copy.domKey = prev.domKey;
        copy.title = prev.title || info.name || '私信对话';
        copy.handle = prev.handle || info.handle;
        copy.avatar = prev.avatar || info.avatar;
        copy.snippet = prev.snippet;
        copy.time = prev.time;
        copy.sortTimestampMs = prev.sortTimestampMs;
        copy.unread = prev.unread;
        copy.path = prev.path;
        copy.isGroup = prev.isGroup;
        nextConvs.push(copy);
        anyConvChanged = true;
      } else {
        nextConvs.push(prev);
      }
    }
    if (anyConvChanged) {
      this.chat.conversationsSource.update(nextConvs);
      this.chat.conversationCount = nextConvs.length;
    }
    const active = this.chat.activeConversation;
    if (active) {
      const info = this.lookupXChatUser(active.id, active.title, active.handle);
      if (info && ((!active.avatar && info.avatar) || (!active.handle && info.handle))) {
        const updated = new DmConversation();
        updated.id = active.id;
        updated.domKey = active.domKey;
        updated.title = active.title || info.name || '私信对话';
        updated.handle = active.handle || info.handle;
        updated.avatar = active.avatar || info.avatar;
        updated.snippet = active.snippet;
        updated.time = active.time;
        updated.sortTimestampMs = active.sortTimestampMs;
        updated.unread = active.unread;
        updated.path = active.path;
        updated.isGroup = active.isGroup;
        this.chat.activeConversation = updated;
      }
    }
  }

  private applyHeaderAvatarToActiveConv(headerAvatar: string): void {
    const active = this.chat.activeConversation;
    if (!active || !headerAvatar || active.avatar === headerAvatar) return;
    const updated = new DmConversation();
    updated.id = active.id;
    updated.domKey = active.domKey;
    updated.title = active.title;
    updated.handle = active.handle;
    updated.avatar = headerAvatar;
    updated.snippet = active.snippet;
    updated.time = active.time;
    updated.sortTimestampMs = active.sortTimestampMs;
    updated.unread = active.unread;
    updated.path = active.path;
    updated.isGroup = active.isGroup;
    this.chat.activeConversation = updated;
    const list = this.chat.conversationsSource.all();
    const merged = mergeDmConversations(list, [updated]);
    this.chat.conversationsSource.update(merged);
    this.chat.conversationCount = merged.length;
  }

  loadOlderChatMessages(): void {
    const active = this.chat.activeConversation;
    if (!active || this.activeRouteKind !== 'chat' || this.chat.loadingOlderMessages ||
        this.chat.messagesLoading || this.chat.locked) {
      return;
    }
    if (this.theme.bridgeActive) {
      this.loadOlderChatMessagesFromBridge(active.id, this.bridgeChatReqSeq, false);
      return;
    }
    this.harvestOlderXChatMessages(active.id, 3, false).catch(() => {});
  }

  private async harvestOlderXChatMessages(convId: string, maxSteps: number, restoreBottomAfter: boolean): Promise<void> {
    if (!convId || this.chat.activeConversation?.id !== convId || this.chat.loadingOlderMessages) return;
    const gen = ++this.chatHarvestGen;
    this.chat.loadingOlderMessages = true;
    this.chatSession.setIdleParkEnabled(false);
    const waitMs = (ms: number): Promise<void> => new Promise<void>((resolve) => {
      setTimeout(() => resolve(), ms);
    });
    let noGrowthStreak = 0;
    try {
      for (let step = 0; step < maxSteps; step++) {
        if (gen !== this.chatHarvestGen || !this.theme.foreground || this.activeRouteKind !== 'chat' ||
            this.chat.activeConversation?.id !== convId) {
          return;
        }
        const beforeCount = this.chat.messageCount;
        const scrollRaw = await this.chatSession.scrollChatOlder();
        let atTop = false;
        let scrolled = false;
        if (scrollRaw && scrollRaw[0] === '{') {
          try {
            const parsed = JSON.parse(scrollRaw) as Record<string, Object>;
            atTop = parsed['atTop'] === true;
            scrolled = parsed['scrolled'] === true;
          } catch (_) {}
        }
        await waitMs(scrolled ? 380 : 650);
        if (gen !== this.chatHarvestGen || this.chat.activeConversation?.id !== convId) return;
        const page = await this.chatSession.readInbox('', '');
        if (gen !== this.chatHarvestGen || this.chat.activeConversation?.id !== convId) return;
        if (page) {
          hilog.warn(0, TAG, 'Chat harvest step=%{public}d msgs=%{public}d total=%{public}d older=%{public}s diag=%{public}s',
            step, page.messages.length, this.chat.messageCount, page.hasOlderMessages ? '1' : '0', page.diag);
          this.applyChatDomPage('detail', page, true);
        }
        const grew = this.chat.messageCount > beforeCount;
        if (!grew) noGrowthStreak++;
        else noGrowthStreak = 0;
        if ((atTop && !grew) || noGrowthStreak >= 2 || (restoreBottomAfter && this.chat.messageCount >= 24)) {
          if (atTop && !grew) {
            this.chat.hasOlderMessages = false;
          }
          break;
        }
      }
      if (restoreBottomAfter && gen === this.chatHarvestGen && this.chat.activeConversation?.id === convId) {
        await this.chatSession.scrollChatBottom();
      }
    } finally {
      if (gen === this.chatHarvestGen) {
        this.chat.loadingOlderMessages = false;
        if (!this.chat.loading && !this.chat.messagesLoading) {
          this.chatSession.setIdleParkEnabled(!this.chat.interactiveWeb);
        }
      }
    }
  }

  private applyChatDomPage(mode: 'list' | 'detail', page: InboxPage | null, prependMessages: boolean = false): boolean {
    if (!page) return false;
    if (page.embeddedChat) {
      this.chat.embeddedChat = true;
      if (!this.chatRedirectedToChatHost && this.chat.activeConversation === null) {
        this.chatRedirectedToChatHost = true;
        this.chatSession.loadAbsoluteUrl('https://chat.x.com/');
        this.scheduleChatDomRead(mode, '', 0, 0);
        return true;
      }
    }
    this.chat.locked = page.locked;
    if (mode === 'list') {
      // Once REST DM API has supplied structured conversations with real timestamps, don't mix DOM synthetic rows!
      if (this.chatHasRestApi && this.chat.conversationCount > 0) {
        this.chat.loading = false;
        this.chat.refreshing = false;
        return true;
      }
      if (page.rows.length > 0) {
        const converted = page.rows.map((r: InboxRow, idx: number) => {
          const c = this.inboxRowToDmConversation(r, idx);
          this.enrichDmConversation(c);
          return c;
        });
        const merged = mergeDmConversations(this.chat.conversationsSource.all(), converted);
        this.chat.conversationsSource.update(merged);
        this.chat.conversationCount = merged.length;
        this.chat.loading = false;
        this.chat.refreshing = false;
        this.chat.errorText = '';
        return true;
      }
      if (page.locked || page.empty) {
        this.chat.loading = false;
        this.chat.refreshing = false;
        return true;
      }
      return false;
    }

    if (page.headerAvatar) {
      this.applyHeaderAvatarToActiveConv(page.headerAvatar);
    }
    if (page.messages.length > 0) {
      const activeConv = this.chat.activeConversation;
      const convId = activeConv?.id || '';
      if (!activeConv || !convId) return false;
      // Strictly verify DOM conversation matches activeConversation to prevent cross-conversation message poisoning!
      const expectedKey = activeConv.domKey || (convId.startsWith('c:') ? convId : 'c:' + convId);
      const actualConv = page.conversation || '';
      if (actualConv && actualConv !== expectedKey && actualConv !== convId && actualConv !== 'c:' + convId) {
        return false;
      }
      const existing = this.chat.messagesSource.all();
      // Do not overwrite/duplicate authoritative REST timestamped messages for this conversation with timestampMs=0 DOM messages.
      if (this.chatRestConvIds.has(convId) && existing.some((m: DmMessage) => m.timestampMs > 0 && !m.pending && !m.id.startsWith('pending:'))) {
        this.chat.messagesLoading = false;
        return true;
      }
      const peerAvatar = activeConv.avatar || page.headerAvatar || '';
      const converted = page.messages.map((r: InboxRow) => {
        const m = this.inboxRowToDmMessage(r, convId);
        if (!m.outgoing && !m.senderAvatar && peerAvatar) {
          m.senderAvatar = peerAvatar;
        }
        return m;
      });
      const nonPending = existing.filter((m: DmMessage) => !m.pending && !m.id.startsWith('pending:'));
      const merged = mergeDmMessages(nonPending, converted, prependMessages);
      this.chat.messagesSource.update(merged);
      this.chat.messageCount = merged.length;
      this.chat.hasOlderMessages = page.hasOlderMessages || this.chat.hasOlderMessages;
      this.putDmMessagesCache(convId, merged);
      this.chat.messagesLoading = false;
      return true;
    }
    if (page.locked) {
      this.chat.messagesLoading = false;
      return true;
    }
    return false;
  }

  private inboxRowToDmConversation(row: InboxRow, idx: number): DmConversation {
    const c = new DmConversation();
    c.id = normalizeDomConvId(row.id, row.path);
    c.domKey = row.id;
    c.title = row.title || '私信对话';
    c.avatar = row.avatar || '';
    c.snippet = row.text || '';
    c.time = row.time || '';
    c.unread = row.unread;
    c.path = chatConversationUrl(row.path) ? row.path : '';
    // Preserve stable low synthetic timestamps so DOM rows never jump ahead of real REST timestamps.
    c.sortTimestampMs = Math.max(1, 10000 - idx);
    return c;
  }

  private inboxRowToDmMessage(row: InboxRow, convId: string): DmMessage {
    const m = new DmMessage();
    m.id = row.id;
    m.conversationId = convId;
    m.senderName = row.title || '';
    m.senderAvatar = row.avatar || '';
    m.text = row.text || '';
    m.mediaUrl = row.mediaUrl || '';
    m.sharedTweetPath = row.sharedTweetPath || '';
    m.time = row.time || '';
    m.outgoing = row.outgoing;
    return m;
  }

  private handleChatApi(msg: GqlMessage, fromChatSession: boolean = false): void {
    hilog.warn(0, TAG, 'Chat API op=%{public}s chatSession=%{public}s len=%{public}d',
      msg.op, fromChatSession ? '1' : '0', msg.body.length);
    if (msg.op.startsWith('XChatUsers:')) {
      const users = parseXChatUsersGraphQL(msg.body);
      if (users.length > 0) {
        hilog.warn(0, TAG, 'Chat XUsers op=%{public}s count=%{public}d withAvatar=%{public}d',
          msg.op, users.length, users.filter((u: XChatUserInfo) => !!u.avatar).length);
        for (let i = 0; i < users.length; i++) {
          const u = users[i];
          if (u.id) {
            const prev = this.xchatUsersById.get(u.id);
            if (prev) {
              if (u.avatar) prev.avatar = u.avatar;
              if (u.handle) prev.handle = u.handle;
              if (u.name) prev.name = u.name;
            } else {
              this.xchatUsersById.set(u.id, u);
            }
          }
          if (u.name) {
            this.xchatUsersByName.set(u.name.trim().toLowerCase(), u);
          }
          if (u.handle) {
            this.xchatUsersByName.set(u.handle.trim().toLowerCase(), u);
            this.xchatUsersByName.set('@' + u.handle.trim().toLowerCase(), u);
            const prof = new ProfileData();
            prof.handle = u.handle;
            prof.name = u.name || '@' + u.handle;
            prof.avatar = u.avatar;
            this.cacheAuthorProfile(prof);
          }
        }
        this.reEnrichChatAvatars();
      }
      return;
    }
    if (msg.op === 'DmInboxInitial' || msg.op === 'DmInboxTimeline' ||
        msg.op === 'DmUserUpdates' || msg.op === 'DmConversation' || msg.op === 'DmSend') {
      if (msg.op === 'DmSend') {
        this.lastDmSendConfirmedAt = Date.now();
      }
      const parsed = parseDmRestPayload(msg.body, this.sessionState.ownUserId, this.sessionState.ownHandle);
      if (!parsed) {
        if (msg.op === 'DmSend' && this.chat.activeConversation) {
          this.scheduleChatDomRead('detail', '', 0, 0);
        }
        return;
      }
      const isFullInboxRest = fromChatSession &&
        (msg.op === 'DmInboxInitial' || msg.op === 'DmInboxTimeline');
      if (parsed.conversations.length > 0) {
        if (isFullInboxRest) {
          this.chatHasRestApi = true;
          this.cancelChatReads();
          this.chatSession.setIdleParkEnabled(!this.chat.interactiveWeb);
        }
        // Only drop synthetic DOM rows when authoritative full REST inbox is active (never wipe DOM inbox on sparse DmUserUpdates!).
        const baseConvs = (isFullInboxRest || this.chatHasRestApi) ?
          this.chat.conversationsSource.all().filter((c: DmConversation) => c.sortTimestampMs >= 100000) :
          this.chat.conversationsSource.all();
        const prevConvMap = new Map<string, DmConversation>();
        for (let i = 0; i < baseConvs.length; i++) {
          prevConvMap.set(baseConvs[i].id, baseConvs[i]);
        }
        const merged = mergeDmConversations(baseConvs, parsed.conversations);
        this.chat.conversationsSource.update(merged);
        this.chat.conversationCount = merged.length;
        this.chat.loading = false;
        this.chat.refreshing = false;
        this.chat.errorText = '';
        // Local-mode X DM API -> Q Push auto-forwarding (skip baseline & VPS mode)
        if (!this.theme.bridgeActive && parsed.conversations.length > 0) {
          if (!this.localDmBaselineSynced) {
            this.localDmBaselineSynced = true;
          } else {
            for (let i = 0; i < Math.min(parsed.conversations.length, 3); i++) {
              const c = parsed.conversations[i];
              if (!c.id || !c.unread) continue;
              const prev = prevConvMap.get(c.id);
              const isNewer = !prev || c.sortTimestampMs > prev.sortTimestampMs || c.snippet !== prev.snippet;
              if (isNewer) {
                QidPushService.forwardLocalXEventIfEnabled(
                  'dm:' + c.id + ':' + c.sortTimestampMs.toString(),
                  '私信 · ' + (c.title || (c.handle ? '@' + c.handle : '新消息')),
                  c.snippet || '你收到一条新私信',
                  'dm',
                  '',
                  c.id,
                  c.handle
                );
              }
            }
          }
        }
      }
      const isFullConvHistory = fromChatSession && (msg.op === 'DmConversation' || msg.op === 'DmInboxInitial');
      parsed.messagesByConversation.forEach((msgs: DmMessage[], convId: string) => {
        if (isFullConvHistory) {
          this.chatRestConvIds.add(convId);
        }
        const convIsRestBacked = isFullConvHistory || this.chatRestConvIds.has(convId);
        // For incremental DmSend / DmUserUpdates on a DOM-only conversation, preserve existing DOM history!
        if (!convIsRestBacked) {
          const existingDom = this.dmMessagesCache.get(convId) || [];
          if (existingDom.some((m: DmMessage) => m.timestampMs === 0 && !m.pending)) {
            if (msg.op === 'DmSend' && this.chat.activeConversation?.id === convId) {
              this.scheduleChatDomRead('detail', '', 0, 0);
            }
            return;
          }
        }
        const existing = (this.dmMessagesCache.get(convId) || [])
          .filter((m: DmMessage) => m.timestampMs > 0 && !m.pending && !m.id.startsWith('pending:'));
        const merged = mergeDmMessages(existing, msgs);
        this.putDmMessagesCache(convId, merged);
        if (this.chat.activeConversation && this.chat.activeConversation.id === convId) {
          if (convIsRestBacked) {
            this.cancelChatReads();
            this.chatSession.setIdleParkEnabled(!this.chat.interactiveWeb);
          }
          this.chat.messagesSource.update(merged);
          this.chat.messageCount = merged.length;
          this.chat.messagesLoading = false;
        }
      });
      return;
    }
    if (msg.op === 'VerifyCredentials' || msg.op === 'AccountSettings' || msg.op === 'Viewer' || msg.op === 'ViewerV2') {
      this.extractAccountFromApi(msg.op, msg.body);
    }
  }

  private handlePageLoaded(urlStr: string): void {
    if (this.activeRouteKind === 'notifications' && urlStr.includes('/notifications')) {
      const idx = this.notifications.categoryIndex;
      hilog.warn(0, TAG, 'Notif pageLoaded url=%{public}s hasApi=%{public}s count=%{public}d',
        urlStr.slice(0, 100), this.notifHasApi[idx] ? '1' : '0', this.notifications.countFor(idx));
      if (!this.notifHasApi[idx] || this.notifications.countFor(idx) === 0) {
        this.scheduleNotifFallback(idx, this.notifications.categoryPath(idx), 0, 0);
      }
      return;
    }
    if (this.activeRouteKind === 'home' && this.pendingHomeTabAfterLoad === 1 && urlStr.includes('/home')) {
      this.pendingHomeTabAfterLoad = -1;
      setTimeout(() => {
        if (this.activeRouteKind === 'home' && this.home.activeTab === 1 && this.theme.foreground) {
          this.session.selectHomeTab(1);
        }
      }, 350);
    }
  }

  private handleXChatSync(op: string): void {
    this.chatUsesXChat = true;
    if (this.activeRouteKind !== 'chat' || !this.theme.foreground || this.chat.interactiveWeb) return;
    const isDetail = !!this.chat.activeConversation;
    const relevant = isDetail ?
      (/Conversation|UsersByIds/i.test(op)) :
      (/InitialXChat|InboxPage|UsersByIds|Conversation/i.test(op));
    if (!relevant) return;
    const gen = this.chatGeneration;
    const runRead = (tagSuffix: string): void => {
      if (gen !== this.chatGeneration || this.activeRouteKind !== 'chat' || !this.theme.foreground) return;
      const mode: 'list' | 'detail' = this.chat.activeConversation ? 'detail' : 'list';
      this.chatSession.readInbox('', '').then((page: InboxPage | null) => {
        if (gen !== this.chatGeneration || this.activeRouteKind !== 'chat') return;
        hilog.warn(0, TAG, 'Chat XSync%{public}s op=%{public}s mode=%{public}s rows=%{public}d msgs=%{public}d lock=%{public}s diag=%{public}s',
          tagSuffix, op, mode, page ? page.rows.length : -1, page ? page.messages.length : -1,
          page && page.locked ? '1' : '0', page ? page.diag : '');
        this.applyChatDomPage(mode, page);
        const activeId = this.chat.activeConversation?.id || '';
        if (mode === 'detail' && activeId && page && !page.locked && !this.chatRestConvIds.has(activeId) &&
            page.hasOlderMessages && this.chat.messageCount > 0 && this.chat.messageCount < 16 &&
            !this.chatHarvestedConvIds.has(activeId)) {
          this.chatHarvestedConvIds.add(activeId);
          this.harvestOlderXChatMessages(activeId, 4, true).catch(() => {});
        }
      }).catch(() => {});
    };
    if (this.chatSyncTimer >= 0) clearTimeout(this.chatSyncTimer);
    this.chatSyncTimer = setTimeout(() => {
      this.chatSyncTimer = -1;
      runRead('');
    }, 280);
    // XChat decrypts fetched E2EE batches asynchronously via WebCrypto before React commits DOM updates.
    if (/Conversation|InitialXChat|InboxPage/i.test(op)) {
      if (this.chatSyncFollowupTimer >= 0) clearTimeout(this.chatSyncFollowupTimer);
      this.chatSyncFollowupTimer = setTimeout(() => {
        this.chatSyncFollowupTimer = -1;
        runRead('+');
      }, 1150);
    }
  }

  private handleChatRouteChanged(path: string): void {
    hilog.warn(0, TAG, 'Chat route=%{public}s active=%{public}s', path, this.activeRouteKind);
    if (path.startsWith('/i/chat')) {
      this.chatUsesXChat = true;
    }
    if (this.activeRouteKind !== 'chat') return;
    if (/\/(?:pin|passcode|recovery)(?:\/|$)/i.test(path)) {
      this.chat.locked = true;
      this.chat.loading = false;
      this.chat.refreshing = false;
      this.chat.messagesLoading = false;
      return;
    }
    if (this.chat.activeConversation) {
      if (!this.chatRestConvIds.has(this.chat.activeConversation.id) && this.chat.messagesLoading) {
        this.scheduleChatDomRead('detail', this.pendingChatOpenKey, 0, 0);
      }
    } else if (!this.chatHasRestApi && this.chat.conversationCount === 0) {
      this.scheduleChatDomRead('list', '', 0, 0);
    }
  }

  private handleChatPageLoaded(urlStr: string): void {
    hilog.warn(0, TAG, 'Chat pageLoaded url=%{public}s', urlStr.slice(0, 120));
    if (this.activeRouteKind === 'chat' &&
        (urlStr.includes('/i/chat') || urlStr.includes('/messages') || urlStr.startsWith('https://chat.x.com'))) {
      const activeId = this.chat.activeConversation?.id || '';
      if (activeId && !this.chatRestConvIds.has(activeId)) {
        // Preserve any pending openKey click rather than clobbering it with ''!
        this.scheduleChatDomRead('detail', this.pendingChatOpenKey, 0, 0);
      } else if (!activeId && !this.chatHasRestApi && this.chat.conversationCount === 0) {
        this.scheduleChatDomRead('list', '', 0, 0);
      }
    }
  }

  selectHomeTab(tabIndex: number): void {
    if (tabIndex !== 0 && tabIndex !== 1) return;
    if (this.home.activeTab === tabIndex) {
      this.refreshHome();
      return;
    }
    this.home.activeTab = tabIndex;
    this.home.newPostCount = 0;
    this.home.pendingNewPosts = [];
    this.activeRouteKind = 'home';
    const currentCount = this.home.sources[tabIndex].totalCount();
    this.home.loading = currentCount === 0;
    if (this.theme.bridgeActive) {
      this.loadHomeFromBridge(tabIndex, false, false);
      return;
    }
    if (this.session.path() !== '/home') {
      this.pendingHomeTabAfterLoad = tabIndex === 1 ? 1 : -1;
      this.session.loadHome(false);
    } else {
      this.session.selectHomeTab(tabIndex);
    }
  }

  requestHomeScrollTop(andRefresh: boolean = false): void {
    this.home.scrollToTopSeq++;
    if (andRefresh) {
      this.refreshHome();
    }
  }

  private collectHomeSeenIds(tab: number, extraIds: string[] = []): string[] {
    const seen = new Set<string>();
    const out: string[] = [];
    const pushId = (id: string): void => {
      if (!id || seen.has(id) || !/^\d{1,24}$/.test(id)) return;
      seen.add(id);
      out.push(id);
    };
    for (let i = 0; i < extraIds.length && out.length < 100; i++) {
      pushId(extraIds[i]);
    }
    const current = this.home.sources[tab].all();
    for (let i = 0; i < current.length && out.length < 100; i++) {
      pushId(current[i].id);
    }
    return out;
  }

  refreshHome(isFollowUpPass: boolean = false): void {
    this.clearHomeRefreshTimer();
    const tab = this.home.activeTab;
    this.activeRouteKind = 'home';
    if (this.theme.bridgeActive) {
      QmartBugSdk.addBreadcrumb('feed', 'Bridge refresh home tab=' + tab.toString());
      this.loadHomeFromBridge(tab, true, false);
      return;
    }
    this.lastHomeLoadMoreAt[tab] = 0;
    this.homeAutoContinueHops[tab] = 0;
    if (!isFollowUpPass) {
      this.homeRefreshRetryUsed[tab] = false;
      this.homeRefreshNewAccum[tab] = 0;
      this.homeRefreshSeenIds[tab] = this.collectHomeSeenIds(tab);
      this.home.refreshTriggerSeq++;
      QmartBugSdk.addBreadcrumb('feed', 'Refresh home tab=' + tab.toString());
    } else {
      this.homeRefreshSeenIds[tab] = this.collectHomeSeenIds(tab, this.homeRefreshSeenIds[tab]);
    }
    this.home.setRefreshing(tab, true);
    this.home.errorText = '';
    this.home.newPostCount = 0;
    this.home.pendingNewPosts = [];
    this.pendingHomeTabAfterLoad = tab === 1 ? 1 : -1;
    this.session.scrollTop();
    this.session.refreshHomeSmart(tab, this.homeRefreshSeenIds[tab]);
    this.homeRefreshTimer = setTimeout(() => {
      this.homeRefreshTimer = -1;
      this.home.setRefreshing(tab, false);
      this.home.loading = false;
    }, 6500);
  }

  applyPendingNewPosts(): void {
    const tab = this.home.activeTab;
    if (!this.home.pendingNewPosts.length) return;
    const merged = mergeFeedLists(this.home.sources[tab].all(), this.home.pendingNewPosts, true);
    this.postStates.syncPosts(merged);
    this.home.sources[tab].update(merged);
    if (tab === 0) this.home.count0 = merged.length;
    else this.home.count1 = merged.length;
    this.home.pendingNewPosts = [];
    this.home.newPostCount = 0;
    this.cache.saveFeed(tab, merged);
  }

  onHomeScrollState(tab: number, firstVisibleIndex: number, lastVisibleIndex: number = firstVisibleIndex): void {
    this.homeScrolledDown[tab] = firstVisibleIndex > 1;
    this.homeLastVisibleIndex[tab] = Math.max(0, firstVisibleIndex);
    const total = this.home.sources[tab].totalCount();
    if (total > 0) {
      const triggerEdge = Math.max(firstVisibleIndex, lastVisibleIndex);
      // Preload well before the last post so scrolling does not stall at the bottom.
      if (triggerEdge >= Math.max(0, total - 15) && !this.home.isLoadingMore(tab)) {
        this.loadMoreHome(tab);
      }
    }
  }

  onHomeScrollIdle(tab: number): void {
    const total = this.home.sources[tab].totalCount();
    if (total <= 0) return;
    const start = Math.max(0, this.homeLastVisibleIndex[tab] || 0);
    const windowSlice = this.home.sources[tab].slice(start, start + 6);
    if (windowSlice.length > 0) {
      this.videoPrefetcher.scheduleForPosts(windowSlice, 0, this.theme.videoQuality);
    }
    if (this.theme.bridgeActive && this.theme.translationLanguage) {
      const translateSlice = this.home.sources[tab].slice(Math.max(0, start - 2), start + 12);
      if (translateSlice.length > 0) {
        this.requestBridgeTranslations(translateSlice);
      }
    }
  }

  loadMoreHome(tab: number = this.home.activeTab, isAutoContinue: boolean = false): void {
    if (this.activeRouteKind !== 'home' || tab !== this.home.activeTab) {
      if (isAutoContinue) this.home.setLoadingMore(tab, false);
      return;
    }
    if (!isAutoContinue && this.home.isLoadingMore(tab)) return;
    if (this.theme.bridgeActive) {
      this.loadHomeFromBridge(tab, false, true);
      return;
    }
    if (!isAutoContinue) {
      this.homeAutoContinueHops[tab] = 0;
    }
    if (!pathsEquivalent(this.session.path(), '/home')) {
      this.lastHomeLoadMoreAt[tab] = Date.now();
      this.home.setLoadingMore(tab, true);
      if (this.homeLoadMoreTimer >= 0) clearTimeout(this.homeLoadMoreTimer);
      this.homeLoadMoreTimer = setTimeout(() => {
        this.homeLoadMoreTimer = -1;
        this.home.setLoadingMore(tab, false);
      }, 3500);
      this.pendingHomeTabAfterLoad = tab === 1 ? 1 : -1;
      this.session.loadHome(false);
      return;
    }
    const dispatched = this.session.loadMore(false, isAutoContinue);
    if (!dispatched) {
      if (isAutoContinue) this.home.setLoadingMore(tab, false);
      return;
    }
    this.lastHomeLoadMoreAt[tab] = Date.now();
    this.home.setLoadingMore(tab, true);
    hilog.warn(0, TAG, 'HomeLoadMore tab=%{public}d auto=%{public}d total=%{public}d hops=%{public}d',
      tab, isAutoContinue ? 1 : 0, this.home.sources[tab].totalCount(), this.homeAutoContinueHops[tab]);
    if (this.homeLoadMoreTimer >= 0) clearTimeout(this.homeLoadMoreTimer);
    this.homeLoadMoreTimer = setTimeout(() => {
      this.homeLoadMoreTimer = -1;
      this.home.setLoadingMore(tab, false);
    }, 3500);
  }

  private prefetchVisibleHome(tab: number): void {
    const list = this.home.sources[tab].all();
    if (list.length > 0) {
      const startIdx = Math.min(this.homeLastVisibleIndex[tab] || 0, Math.max(0, list.length - 1));
      this.videoPrefetcher.scheduleForPosts(list, startIdx, this.theme.videoQuality);
    }
  }

  // ==================== POST DETAIL & QUOTED POSTS ====================

  openPost(post: PostData): void {
    if (!post.id) return;
    if (this.sessionState.settingsOpen) {
      this.sessionState.settingsOpen = false;
    }
    if (this.detail.open && this.detail.focalId === post.id && this.theme.activeOverlay === 'detail') {
      return;
    }
    // Push frame whenever detail is already open (even same focalId when another overlay like Profile sat on top!).
    if (this.detail.open && this.detail.focalId) {
      const frame = new DetailFrame(this.detail.focalId, this.detail.focal);
      frame.thread = this.currentThread;
      this.detailStack.push(frame);
      while (this.detailStack.length > MAX_DETAIL_STACK) {
        this.detailStack.shift();
      }
      // Drop heavy comment trees on deep background frames (they hydrate cleanly from SQLite on pop).
      if (this.detailStack.length > 4) {
        this.detailStack[this.detailStack.length - 5].thread = null;
      }
    }
    this.overlayHistory.push('detail');
    if (this.overlayHistory.length > MAX_DETAIL_STACK + MAX_PROFILE_STACK) {
      this.overlayHistory.shift();
    }
    this.activateDetail(post.id, post, post.statusPath(), false);
  }

  openQuotedPost(outer: PostData, quote: QuotedData): void {
    const focus = outer.toQuotedFocusPost();
    if (focus && quote.path) {
      this.openPost(focus);
      return;
    }
    if (quote.path) {
      const m = /\/status\/(\d{1,24})/.exec(quote.path);
      if (m) {
        const stub = new PostData();
        stub.id = m[1];
        stub.handle = quote.handle;
        stub.name = quote.name;
        stub.avatar = quote.avatar;
        stub.body = quote.body;
        stub.tokens = quote.tokens;
        stub.partial = true;
        stub.finalizeTokens();
        this.openPost(stub);
        return;
      }
    }
    this.openPost(outer);
  }

  reloadDetail(): void {
    if (!this.detail.open || !this.detail.focalId) return;
    const path = this.detail.focal ? this.detail.focal.statusPath() : ('/i/web/status/' + this.detail.focalId);
    this.activateDetail(this.detail.focalId, this.detail.focal, path, true);
  }

  refreshDetail(): void {
    if (!this.detail.open || !this.detail.focalId) return;
    this.detail.refreshing = true;
    if (this.theme.bridgeActive) {
      this.loadDetailFromBridge(this.detail.focalId, true);
      return;
    }
    const path = this.detail.focal ? this.detail.focal.statusPath() : ('/i/web/status/' + this.detail.focalId);
    this.activateDetail(this.detail.focalId, this.detail.focal, path, true);
    setTimeout(() => { this.detail.refreshing = false; }, 1200);
  }

  private activateDetail(focalId: string, initialFocal: PostData | null, path: string, forceReload: boolean = false): void {
    this.clearDetailLoadTimer();
    this.detailLiveLoaded = false;
    this.activeRouteKind = 'detail';
    this.theme.activeOverlay = 'detail';
    this.currentThread = new ThreadData(focalId);
    this.currentThread.focal = initialFocal;

    this.detail.open = true;
    this.detail.focalId = focalId;
    this.detail.focal = initialFocal;
    this.detail.ancestors = [];
    this.detail.expandedReplyIds.clear();
    this.detail.expandedRev++;
    this.detail.repliesSource.clear();
    this.detail.replyCount = 0;
    this.detail.loading = true;
    this.detail.loadingMore = false;
    this.detail.errorText = '';
    this.syncSessionForegroundStates();
    if (initialFocal) this.postStates.syncPost(initialFocal);

    this.cache.loadThread(focalId).then((cached: ThreadData | null) => {
      if (!cached || this.detailLiveLoaded || !this.detail.open || this.detail.focalId !== focalId) return;
      if (this.detail.replyCount === 0 && (cached.roots.length > 0 || cached.ancestors.length > 0)) {
        this.applyThread(cached, false);
      }
    }).catch(() => {});

    if (this.theme.bridgeActive) {
      this.loadDetailFromBridge(focalId, forceReload);
      return;
    }

    this.detailRequestEpoch = this.session.navigate(path || '/i/web/status/' + focalId, forceReload);
    const reqEpoch = this.detailRequestEpoch;
    this.detailLoadTimer = setTimeout(() => {
      this.detailLoadTimer = -1;
      if (this.detail.open && this.detail.focalId === focalId && this.detailRequestEpoch === reqEpoch && this.detail.loading) {
        this.detail.loading = false;
        if (this.detail.replyCount === 0 && (!this.detail.focal || this.detail.focal.partial)) {
          this.detail.errorText = '加载超时，请点击重试';
        }
      }
    }, 12000);
  }

  closeDetail(): void {
    this.clearDetailLoadTimer();
    this.removeLastOverlayEntry('detail');
    const nextTop = this.overlayHistory.length > 0 ? this.overlayHistory[this.overlayHistory.length - 1] : '';
    if (this.detailStack.length > 0) {
      const prev = this.detailStack.pop()!;
      this.currentThread = prev.thread;
      this.detailLiveLoaded = !!prev.thread;
      this.detail.focalId = prev.focalId;
      this.detail.focal = prev.focal;
      this.detail.loadingMore = false;
      this.detail.expandedReplyIds.clear();
      this.detail.expandedRev++;
      if (prev.thread) {
        this.applyThread(prev.thread, false);
      } else {
        this.detail.ancestors = [];
        this.detail.repliesSource.clear();
        this.detail.replyCount = 0;
        this.detail.loading = nextTop !== 'profile';
        this.cache.loadThread(prev.focalId).then((cached: ThreadData | null) => {
          if (cached && !this.detailLiveLoaded && this.detail.open && this.detail.focalId === prev.focalId) {
            this.applyThread(cached, false);
          }
        }).catch(() => {});
      }
      // If an interleaved Profile sits directly below Detail 2 (e.g. Detail 1 -> Profile A -> Detail 2 -> Back),
      // restore Detail 1 silently in background and return focus/WebView to Profile A!
      if (nextTop === 'profile' && this.profile.open) {
        this.restoreUnderlyingRouteKind(true);
        this.syncSessionForegroundStates();
        return;
      }
      this.activeRouteKind = 'detail';
      this.theme.activeOverlay = 'detail';
      if (!this.theme.bridgeActive) {
        const prevPath = prev.focal ? prev.focal.statusPath() : ('/i/web/status/' + prev.focalId);
        if (prevPath && !pathsEquivalent(this.session.path(), prevPath)) {
          this.detailRequestEpoch = this.session.navigate(prevPath, false);
        }
      } else if (!prev.thread) {
        this.loadDetailFromBridge(prev.focalId, false);
      }
      if (!prev.thread) {
        const reqEpoch = this.detailRequestEpoch;
        const popId = prev.focalId;
        this.detailLoadTimer = setTimeout(() => {
          this.detailLoadTimer = -1;
          if (this.detail.open && this.detail.focalId === popId && this.detailRequestEpoch === reqEpoch && this.detail.loading) {
            this.detail.loading = false;
            if (this.detail.replyCount === 0 && (!this.detail.focal || this.detail.focal.partial)) {
              this.detail.errorText = '加载超时，请点击重试';
            }
          }
        }, 12000);
      }
      this.syncSessionForegroundStates();
      return;
    }
    this.closeAllDetails(true);
  }

  closeAllDetails(restoreWebView: boolean = true): void {
    this.clearDetailLoadTimer();
    this.detailStack.length = 0;
    this.currentThread = null;
    this.detailLiveLoaded = false;
    this.detail.open = false;
    this.detail.focalId = '';
    this.detail.focal = null;
    this.detail.ancestors = [];
    this.detail.expandedReplyIds.clear();
    this.detail.expandedRev++;
    this.detail.repliesSource.clear();
    this.detail.replyCount = 0;
    this.detail.loading = false;
    this.detail.loadingMore = false;
    this.detail.errorText = '';
    this.restoreUnderlyingRouteKind(restoreWebView);
    this.syncSessionForegroundStates();
  }

  onDetailScrollState(_firstVisibleIndex: number, lastVisibleIndex: number): void {
    if (this.detail.replyCount > 0 && lastVisibleIndex >= Math.max(0, this.detail.replyCount - 4)) {
      this.loadMoreReplies();
    }
  }

  loadMoreReplies(): void {
    if (!this.detail.open || this.detail.loading || this.detail.loadingMore) return;
    if (this.theme.bridgeActive) {
      const cursor = this.currentThread?.bottomCursor || '';
      if (!cursor) return;
      this.loadDetailFromBridge(this.detail.focalId, true, cursor);
      return;
    }
    const dispatched = this.session.loadMore(true);
    if (!dispatched) return;
    this.detail.loadingMore = true;
    if (this.detailLoadMoreTimer >= 0) clearTimeout(this.detailLoadMoreTimer);
    this.detailLoadMoreTimer = setTimeout(() => {
      this.detailLoadMoreTimer = -1;
      this.detail.loadingMore = false;
    }, 3500);
  }

  private applyThread(thread: ThreadData, persist: boolean): void {
    this.clearDetailLoadTimer();
    if (persist) this.detailLiveLoaded = true;
    this.currentThread = thread;
    if (thread.focal) {
      this.detail.focal = thread.focal;
      this.postStates.syncPost(thread.focal);
    }
    if (thread.ancestors.length > 0) {
      this.postStates.syncPosts(thread.ancestors);
    }
    const walkReplies = (nodes: ReplyTreeNode[]): void => {
      for (let i = 0; i < nodes.length; i++) {
        this.postStates.syncPost(nodes[i].post);
        if (nodes[i].children.length > 0) walkReplies(nodes[i].children);
      }
    };
    walkReplies(thread.roots);

    this.detail.ancestors = thread.ancestors;
    this.detail.repliesSource.update(thread.roots);
    this.detail.replyCount = thread.roots.length;
    this.detail.loading = false;
    this.detail.loadingMore = false;
    this.detail.errorText = '';
    if (persist) {
      this.cache.saveThread(thread);
    }
  }

  // ==================== PROFILE ====================

  private cacheAuthorProfile(profile: ProfileData | null): void {
    if (!profile || !profile.handle) return;
    const key = profile.handle.toLowerCase();
    const existing = this.authorProfileCache.get(key) || null;
    const merged = mergeProfileData(existing, profile);
    this.authorProfileCache.delete(key);
    this.authorProfileCache.set(key, merged);
    while (this.authorProfileCache.size > MAX_AUTHOR_PROFILES) {
      const oldest = this.authorProfileCache.keys().next();
      if (oldest.done) break;
      this.authorProfileCache.delete(oldest.value);
    }
  }

  private rememberHandleUserId(handle: string, userId: string): void {
    if (!handle || !userId || !/^\d{1,24}$/.test(userId)) return;
    const key = handle.trim().toLowerCase();
    this.handleToUserId.delete(key);
    this.handleToUserId.set(key, userId);
    while (this.handleToUserId.size > MAX_AUTHOR_PROFILES) {
      const oldest = this.handleToUserId.keys().next();
      if (oldest.done) break;
      this.handleToUserId.delete(oldest.value);
    }
  }

  private cacheAuthorProfiles(profiles: ProfileData[]): void {
    for (let i = 0; i < profiles.length; i++) {
      this.cacheAuthorProfile(profiles[i]);
    }
  }

  private profilePostsCacheKey(handle: string, tab: string): string {
    return handle.trim().toLowerCase() + ':' + (tab || 'posts').trim().toLowerCase();
  }

  private putProfilePostsMem(handle: string, tab: string, posts: PostData[]): void {
    if (!handle || !posts.length) return;
    const key = this.profilePostsCacheKey(handle, tab);
    this.profilePostsMemCache.delete(key);
    this.profilePostsMemCache.set(key, posts.slice(0, 120));
    while (this.profilePostsMemCache.size > MAX_PROFILE_POSTS_MEM) {
      const oldest = this.profilePostsMemCache.keys().next();
      if (oldest.done) break;
      this.profilePostsMemCache.delete(oldest.value);
    }
  }

  openProfile(handle: string): void {
    this.sessionState.drawerOpen = false;
    if (this.sessionState.settingsOpen) {
      this.sessionState.settingsOpen = false;
    }
    const clean = (handle || '').replace(/^@/, '').trim();
    if (!clean) return;
    if (this.profile.open && this.profile.handle.toLowerCase() === clean.toLowerCase() &&
        this.theme.activeOverlay === 'profile') {
      return;
    }
    // Always push current profile frame when open (even same handle when returning under an interleaved Detail!).
    if (this.profile.open && this.profile.handle) {
      this.profileStack.push(new ProfileFrame(this.profile.handle, this.profile.activeTab, this.profile.mediaFilter));
      while (this.profileStack.length > MAX_PROFILE_STACK) {
        this.profileStack.shift();
      }
    }
    this.overlayHistory.push('profile');
    if (this.overlayHistory.length > MAX_DETAIL_STACK + MAX_PROFILE_STACK) {
      this.overlayHistory.shift();
    }
    this.activateProfile(clean, '', false);
  }

  selectProfileTab(tab: string): void {
    if (!this.profile.handle || tab === this.profile.activeTab) return;
    this.activateProfile(this.profile.handle, tab, false);
  }

  reloadProfile(): void {
    if (!this.profile.handle) return;
    this.activateProfile(this.profile.handle, this.profile.activeTab, true);
  }

  refreshProfile(): void {
    if (!this.profile.open || !this.profile.handle) return;
    this.profile.refreshing = true;
    if (this.theme.bridgeActive) {
      this.loadProfileFromBridge(this.profile.handle, this.profile.activeTab, true, false);
      return;
    }
    this.activateProfile(this.profile.handle, this.profile.activeTab, true);
    setTimeout(() => { this.profile.refreshing = false; }, 1200);
  }

  onProfileScrollState(firstVisibleIndex: number, lastVisibleIndex: number): void {
    if (this.profile.loading || firstVisibleIndex <= 0) return;
    if (this.profile.postCount > 0 && lastVisibleIndex >= Math.max(0, this.profile.postCount - 8)) {
      this.loadMoreProfile(false);
    }
  }

  loadMoreProfile(isAutoContinue: boolean = false): void {
    if (!this.profile.open || this.activeRouteKind !== 'profile') {
      if (isAutoContinue) this.profile.loadingMore = false;
      return;
    }
    if (!isAutoContinue && this.profile.loadingMore) return;
    if (this.theme.bridgeActive) {
      this.loadProfileFromBridge(this.profile.handle, this.profile.activeTab, false, true);
      return;
    }
    if (!isAutoContinue) {
      this.profileAutoContinueHops = 0;
    }
    const dispatched = this.session.loadMore(false, isAutoContinue);
    if (!dispatched) {
      if (isAutoContinue) this.profile.loadingMore = false;
      return;
    }
    this.profile.loadingMore = true;
    if (this.profileLoadMoreTimer >= 0) clearTimeout(this.profileLoadMoreTimer);
    this.profileLoadMoreTimer = setTimeout(() => {
      this.profileLoadMoreTimer = -1;
      this.profile.loadingMore = false;
    }, 3500);
  }

  setProfileMediaFilter(filter: string): void {
    const clean = filter === 'photos' || filter === 'videos' ? filter : 'all';
    this.profile.mediaFilter = clean;
    this.refreshFilteredProfilePosts();
  }

  private clearProfileLoadTimer(): void {
    if (this.profileLoadTimer >= 0) {
      clearTimeout(this.profileLoadTimer);
      this.profileLoadTimer = -1;
    }
  }

  private seedProfileFromKnownPosts(handle: string): ProfileData | null {
    const target = handle.toLowerCase();
    const cachedAuthor = this.authorProfileCache.get(target);
    if (cachedAuthor) return cachedAuthor;
    const users = this.search.usersSource.all();
    for (let i = 0; i < users.length; i++) {
      if (users[i].handle && users[i].handle.toLowerCase() === target) return users[i];
    }
    const scan = (posts: PostData[]): ProfileData | null => {
      for (let i = 0; i < posts.length; i++) {
        const post = posts[i];
        if (post.handle && post.handle.toLowerCase() === target) {
          const p = new ProfileData();
          p.handle = post.handle;
          p.name = post.name || '@' + post.handle;
          p.avatar = post.avatar ? post.avatar.replace('_bigger.', '_400x400.') : '';
          p.verified = post.verified;
          p.followersPath = '/' + post.handle + '/followers';
          p.aboutPath = '/' + post.handle + '/about';
          p.editPath = '/settings/profile';
          p.tabs = ['with_replies', 'media', 'likes'];
          return p;
        }
        if (post.quotedPost && post.quotedPost.handle && post.quotedPost.handle.toLowerCase() === target) {
          const q = post.quotedPost;
          const p = new ProfileData();
          p.handle = q.handle;
          p.name = q.name || '@' + q.handle;
          p.avatar = q.avatar ? q.avatar.replace('_bigger.', '_400x400.') : '';
          p.verified = q.verified;
          p.followersPath = '/' + q.handle + '/followers';
          p.aboutPath = '/' + q.handle + '/about';
          p.editPath = '/settings/profile';
          p.tabs = ['with_replies', 'media', 'likes'];
          return p;
        }
      }
      return null;
    };
    if (this.detail.focal) {
      const f = scan([this.detail.focal]);
      if (f) return f;
    }
    return scan(this.home.sources[0].all()) ||
      scan(this.home.sources[1].all()) ||
      scan(this.search.postsSource.all()) ||
      scan(this.detail.ancestors);
  }

  private refreshFilteredProfilePosts(): void {
    let list = this.profile.rawPosts;
    if (this.profile.activeTab === 'media') {
      if (this.profile.mediaFilter === 'photos') {
        list = list.filter((p: PostData) => p.photos.length > 0);
      } else if (this.profile.mediaFilter === 'videos') {
        list = list.filter((p: PostData) => p.video || p.videoSources.length > 0);
      }
    }
    this.profile.postsSource.update(list);
    this.profile.postCount = list.length;
  }

  private activateProfile(handle: string, tab: string, forceReload: boolean = false, initialMediaFilter: string = 'all'): void {
    const handleChanged = this.profile.handle.toLowerCase() !== handle.toLowerCase();
    this.clearProfileLoadTimer();
    this.profileFallbackRetried = false;
    this.profileAutoContinueHops = 0;
    // Keep hydrated API profile header intact across same-profile tab switches (X does not re-fetch UserByScreenName).
    if (handleChanged || forceReload) {
      this.profileHeaderHydratedFromApi = false;
    }
    this.activeRouteKind = 'profile';
    this.theme.activeOverlay = 'profile';
    this.profile.open = true;
    this.profile.handle = handle;
    if (handleChanged) {
      this.profile.profile = this.seedProfileFromKnownPosts(handle);
    } else if (!this.profile.profile) {
      this.profile.profile = this.seedProfileFromKnownPosts(handle);
    }
    this.profile.activeTab = tab;
    this.profile.mediaFilter = initialMediaFilter;
    this.profile.loadingMore = false;
    this.profile.errorText = '';

    // Instantly hydrate posts from RAM LRU cache if visited before (zero spinner flicker!).
    const memKey = this.profilePostsCacheKey(handle, tab);
    const memPosts = !forceReload ? this.profilePostsMemCache.get(memKey) : undefined;
    if (memPosts && memPosts.length > 0) {
      this.postStates.syncPosts(memPosts);
      this.profile.rawPosts = memPosts.slice();
      this.refreshFilteredProfilePosts();
      this.profile.loading = false;
    } else {
      this.profile.rawPosts = [];
      this.profile.postsSource.clear();
      this.profile.postCount = 0;
      this.profile.loading = true;
    }

    // Ensure main WebView is guaranteed active (even when opening a profile from Chat or after Settings/WebSheet).
    this.syncSessionForegroundStates();

    const targetLower = handle.toLowerCase();
    this.cache.loadProfile(handle).then((cached: ProfileData | null) => {
      if (!cached || !this.profile.open || this.profile.handle.toLowerCase() !== targetLower) return;
      if (this.profileHeaderHydratedFromApi) return;
      const current = this.profile.profile;
      if (!current || (!current.bio && !current.followers && !current.banner)) {
        this.profile.profile = cached;
      }
    }).catch(() => {});

    if (!forceReload && (!memPosts || !memPosts.length)) {
      this.cache.loadProfilePosts(handle, tab).then((cachedPosts: PostData[]) => {
        if (!cachedPosts.length || !this.profile.open ||
            this.profile.handle.toLowerCase() !== targetLower || this.profile.activeTab !== tab) return;
        const ownLower = this.sessionState.ownHandle.toLowerCase();
        const looksPoisoned = tab === '' && !!ownLower && ownLower !== targetLower &&
          cachedPosts.every((p: PostData) => !p.context && p.handle.toLowerCase() === ownLower);
        if (looksPoisoned) return;
        if (this.profile.rawPosts.length === 0) {
          this.postStates.syncPosts(cachedPosts);
          this.profile.rawPosts = cachedPosts;
          this.refreshFilteredProfilePosts();
          this.profile.loading = false;
        }
      }).catch(() => {});
    }

    if (this.theme.bridgeActive) {
      this.loadProfileFromBridge(handle, tab, forceReload, false);
      return;
    }

    const path = '/' + handle + (tab ? '/' + tab : '');
    // Prefer instant SPA navigation (<10ms via React Router Fiber) unless explicitly force-reloading!
    this.profileRequestEpoch = this.session.navigate(path, forceReload);
    const reqEpoch = this.profileRequestEpoch;
    this.profileLoadTimer = setTimeout(() => {
      this.profileLoadTimer = -1;
      if (this.profile.open && this.profileRequestEpoch === reqEpoch && this.profile.loading) {
        this.profile.loading = false;
        if (this.profile.postCount === 0) {
          this.profile.errorText = '加载超时，请点击重试';
        }
      }
    }, 12000);
  }

  closeProfile(): void {
    this.clearProfileLoadTimer();
    this.removeLastOverlayEntry('profile');
    const nextTop = this.overlayHistory.length > 0 ? this.overlayHistory[this.overlayHistory.length - 1] : '';
    if (this.profileStack.length > 0) {
      const prev = this.profileStack.pop()!;
      // If an interleaved Detail sits directly below Profile B (e.g. Profile A -> Detail 1 -> Profile B -> Back),
      // restore Profile A silently in background without stealing activeOverlay or WebView from Detail 1!
      if (nextTop === 'detail' && this.detail.open) {
        this.profile.handle = prev.handle;
        this.profile.activeTab = prev.activeTab;
        this.profile.mediaFilter = prev.mediaFilter;
        this.profile.profile = this.seedProfileFromKnownPosts(prev.handle);
        const memPosts = this.profilePostsMemCache.get(this.profilePostsCacheKey(prev.handle, prev.activeTab));
        if (memPosts && memPosts.length > 0) {
          this.profile.rawPosts = memPosts.slice();
          this.refreshFilteredProfilePosts();
        } else {
          this.profile.rawPosts = [];
          this.profile.postsSource.clear();
          this.profile.postCount = 0;
        }
        this.profile.loading = false;
        this.profile.loadingMore = false;
        this.restoreUnderlyingRouteKind(true);
        this.syncSessionForegroundStates();
        return;
      }
      this.activateProfile(prev.handle, prev.activeTab, false, prev.mediaFilter);
      return;
    }
    this.closeAllProfiles(true);
  }

  closeAllProfiles(restoreWebView: boolean = true): void {
    this.clearProfileLoadTimer();
    this.profileStack.length = 0;
    this.profile.open = false;
    this.profile.handle = '';
    this.profile.profile = null;
    this.profile.mediaFilter = 'all';
    this.profile.loading = false;
    this.profile.loadingMore = false;
    this.profile.errorText = '';
    this.profile.rawPosts = [];
    this.profile.postsSource.clear();
    this.profile.postCount = 0;
    this.restoreUnderlyingRouteKind(restoreWebView);
    this.syncSessionForegroundStates();
  }

  private cloneProfileWithPatch(src: ProfileData, isFollowing?: boolean, isMuting?: boolean, isBlocking?: boolean): ProfileData {
    const next = new ProfileData();
    next.userId = src.userId;
    next.handle = src.handle;
    next.name = src.name;
    next.bio = src.bio;
    next.avatar = src.avatar;
    next.banner = src.banner;
    next.verified = src.verified;
    next.location = src.location;
    next.website = src.website;
    next.websiteUrl = src.websiteUrl;
    next.birthday = src.birthday;
    next.joined = src.joined;
    next.following = src.following;
    next.followers = src.followers;
    next.isFollowing = isFollowing !== undefined ? isFollowing : src.isFollowing;
    next.followedBy = src.followedBy;
    next.isMuting = isMuting !== undefined ? isMuting : src.isMuting;
    next.isBlocking = isBlocking !== undefined ? isBlocking : src.isBlocking;
    next.followersPath = src.followersPath;
    next.aboutPath = src.aboutPath;
    next.editPath = src.editPath;
    next.tabs = src.tabs.slice();
    return next;
  }

  toggleProfileFollow(handle: string): void {
    const clean = (handle || '').replace(/^@/, '').trim();
    if (!clean) return;
    const cur = this.profile.profile;
    if (!this.theme.bridgeActive) {
      this.openWebSheet('个人资料', '/' + clean);
      return;
    }
    const prevFollowing = cur ? cur.isFollowing : false;
    const desired = !prevFollowing;
    const targetLower = clean.toLowerCase();
    const uid = (cur && cur.userId) ? cur.userId : (this.handleToUserId.get(targetLower) || '');

    if (cur && cur.handle.toLowerCase() === targetLower) {
      const updated = this.cloneProfileWithPatch(cur, desired, undefined, desired ? false : undefined);
      this.profile.profile = updated;
      this.authorProfileCache.set(targetLower, updated);
    }

    this.bridge.performAction(desired ? 'follow' : 'unfollow', '', '', clean, [], '', uid).then((res: BridgeActionResult) => {
      if (res.ok) {
        if (this.profile.profile && this.profile.profile.handle.toLowerCase() === targetLower) {
          this.cache.saveProfile(this.profile.profile);
        }
        this.showToast(desired ? ('已关注 @' + clean) : ('已取消关注 @' + clean));
      } else {
        if (this.profile.profile && this.profile.profile.handle.toLowerCase() === targetLower) {
          const reverted = this.cloneProfileWithPatch(this.profile.profile, prevFollowing);
          this.profile.profile = reverted;
          this.authorProfileCache.set(targetLower, reverted);
        }
        this.showToast(desired ? '关注未同步，请重试' : '取消关注失败，请重试');
      }
    }).catch(() => {
      if (this.profile.profile && this.profile.profile.handle.toLowerCase() === targetLower) {
        const reverted = this.cloneProfileWithPatch(this.profile.profile, prevFollowing);
        this.profile.profile = reverted;
        this.authorProfileCache.set(targetLower, reverted);
      }
      this.showToast('操作失败，请检查网络连接');
    });
  }

  runProfileRelationAction(handle: string, kind: string): void {
    const clean = (handle || '').replace(/^@/, '').trim();
    if (!clean) return;
    if (kind !== 'mute' && kind !== 'unmute' && kind !== 'block' && kind !== 'unblock') return;
    if (!this.theme.bridgeActive) {
      this.openWebSheet('个人资料', '/' + clean);
      return;
    }
    const cur = this.profile.profile;
    const targetLower = clean.toLowerCase();
    const uid = (cur && cur.userId) ? cur.userId : (this.handleToUserId.get(targetLower) || '');
    this.showToast('正在处理…');
    this.bridge.performAction(kind, '', '', clean, [], '', uid).then((res: BridgeActionResult) => {
      if (!res.ok) {
        this.showToast('操作未完成，请重试');
        return;
      }
      if (this.profile.profile && this.profile.profile.handle.toLowerCase() === targetLower) {
        const nextFollow = kind === 'block' ? false : undefined;
        const nextMute = kind === 'mute' ? true : (kind === 'unmute' ? false : undefined);
        const nextBlock = kind === 'block' ? true : (kind === 'unblock' ? false : undefined);
        const updated = this.cloneProfileWithPatch(this.profile.profile, nextFollow, nextMute, nextBlock);
        this.profile.profile = updated;
        this.authorProfileCache.set(targetLower, updated);
        this.cache.saveProfile(updated);
      }
      if (kind === 'mute' || kind === 'block') {
        this.removePostsMatching((p: PostData) => p.handle.toLowerCase() === targetLower);
      }
      if (kind === 'mute') this.showToast('已隐藏 @' + clean);
      else if (kind === 'unmute') this.showToast('已取消隐藏 @' + clean);
      else if (kind === 'block') this.showToast('已屏蔽 @' + clean);
      else this.showToast('已取消屏蔽 @' + clean);
    }).catch(() => {
      this.showToast('操作失败，请重试');
    });
  }

  copyProfileLink(handle: string): void {
    const clean = (handle || '').replace(/^@/, '').trim();
    if (!clean) return;
    const urlStr = X_ORIGIN + '/' + clean;
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, urlStr);
      pasteboard.getSystemPasteboard().setDataSync(data);
      this.showToast('已复制个人资料链接');
    } catch (_) {
      this.showToast(urlStr);
    }
  }

  // ==================== SEARCH ====================

  executeSearch(query: string, mode: string = this.search.mode): void {
    const clean = query.trim();
    const normMode = normalizeSearchMode(mode);
    this.search.query = clean;
    this.search.mode = normMode;
    if (!clean) return;
    this.clearSearchLoadTimer();
    this.searchAutoContinueHops = 0;
    this.activeRouteKind = 'search';
    this.search.submittedQuery = clean;
    this.search.loading = true;
    this.search.loadingMore = false;
    this.search.errorText = '';
    this.search.postsSource.clear();
    this.search.postCount = 0;
    this.search.usersSource.clear();
    this.search.userCount = 0;
    const effectiveQuery = normMode === 'photos' && !/(?:^|\s)filter:images(?:\s|$)/i.test(clean) ?
      clean + ' filter:images' : clean;
    const filter = searchModeFilter(normMode);
    const path = '/search?q=' + encodeURIComponent(effectiveQuery) + '&src=typed_query' +
      (filter ? '&f=' + filter : '');
    this.lastSearchPath = path;
    if (this.theme.bridgeActive) {
      this.loadSearchFromBridge(clean, normMode, false);
      return;
    }
    this.searchRequestEpoch = this.session.navigate(path);
    const reqEpoch = this.searchRequestEpoch;
    this.searchLoadTimer = setTimeout(() => {
      this.searchLoadTimer = -1;
      if (this.activeRouteKind === 'search' && this.searchRequestEpoch === reqEpoch && this.search.loading) {
        this.search.loading = false;
        if (this.search.postCount === 0 && this.search.userCount === 0) {
          this.search.errorText = '搜索超时，请点击重试';
        }
      }
    }, 12000);
  }

  onSearchScrollState(_firstVisibleIndex: number, lastVisibleIndex: number): void {
    if (this.search.loading) return;
    const count = this.search.mode === 'people' ? this.search.userCount : this.search.postCount;
    if (count > 0 && lastVisibleIndex >= Math.max(0, count - 6)) {
      this.loadMoreSearch(false);
    }
  }

  loadMoreSearch(isAutoContinue: boolean = false): void {
    if (this.activeRouteKind !== 'search' || !this.search.submittedQuery) {
      if (isAutoContinue) this.search.loadingMore = false;
      return;
    }
    if (!isAutoContinue && this.search.loadingMore) return;
    if (this.theme.bridgeActive) {
      this.loadSearchFromBridge(this.search.submittedQuery, this.search.mode, true);
      return;
    }
    if (!isAutoContinue) {
      this.searchAutoContinueHops = 0;
    }
    const dispatched = this.session.loadMore(false, isAutoContinue);
    if (!dispatched) {
      if (isAutoContinue) this.search.loadingMore = false;
      return;
    }
    this.search.loadingMore = true;
    if (this.searchLoadMoreTimer >= 0) clearTimeout(this.searchLoadMoreTimer);
    this.searchLoadMoreTimer = setTimeout(() => {
      this.searchLoadMoreTimer = -1;
      this.search.loadingMore = false;
    }, 3500);
  }

  // ==================== VIDEO PLAYBACK ====================

  private buildInitialVideoQueue(post: PostData, contextPosts: PostData[]): PostData[] {
    const queue: PostData[] = [];
    const seen = new Set<string>();
    if (post.id) seen.add(post.id);
    const hasPlayableVideo = (item: PostData | null | undefined): boolean => {
      if (!item || !item.id || seen.has(item.id)) return false;
      if (item.videoSources.length > 0) return true;
      return !!item.video && /\/tweet_video_thumb\/[\w-]+/.test(item.videoPoster || '');
    };
    const pushVideo = (item: PostData): void => {
      if (!hasPlayableVideo(item) || queue.length >= 12) return;
      seen.add(item.id);
      queue.push(item);
    };
    if (contextPosts.length > 0) {
      const idx = post.id ? contextPosts.findIndex((p: PostData) => p && p.id === post.id) : -1;
      const start = idx >= 0 ? idx + 1 : 0;
      for (let i = start; i < contextPosts.length && queue.length < 12; i++) {
        pushVideo(contextPosts[i]);
      }
      for (let i = 0; i < start && queue.length < 12; i++) {
        pushVideo(contextPosts[i]);
      }
    }
    // Supplement with upcoming videos from active Home timeline so opening from single-post views
    // also has instant Shorts-style lookahead while X ImmersiveMedia recommendations stream in.
    if (queue.length < 6) {
      const homeList = this.home.sources[this.home.activeTab].all();
      const homeIdx = post.id ? homeList.findIndex((p: PostData) => p && p.id === post.id) : -1;
      const start = homeIdx >= 0 ? homeIdx + 1 : Math.max(0, this.homeLastVisibleIndex[this.home.activeTab] || 0);
      for (let i = start; i < homeList.length && queue.length < 12; i++) {
        pushVideo(homeList[i]);
      }
      for (let i = 0; i < start && queue.length < 12; i++) {
        pushVideo(homeList[i]);
      }
    }
    return queue;
  }

  openVideo(post: PostData, contextPosts: PostData[] = []): void {
    this.cancelVideoFeedTimer();
    this.clearPendingVideoSourceTimer();
    this.videoSourceDetoured = false;
    this.videoFeedGeneration++;
    this.videoFeedStage = 0;
    this.videoFeedStallCount = 0;
    this.videoFeedTotalAdded = 0;
    this.videoFeedLastAddedAt = Date.now();
    this.videoFeedParked = false;
    this.seededVideoIds.clear();
    if (post.id) this.seededVideoIds.add(post.id);
    this.videoFeedSession.detach();
    this.videoFeedSession.setForeground(!this.theme.bridgeActive && this.theme.foreground);
    // Park both background Home & Chat WebViews while fullscreen video plays -> cuts phone CPU & heat!
    this.session.setForeground(false);
    this.chatSession.setForeground(false);
    const initialQueue = this.buildInitialVideoQueue(post, contextPosts);
    QmartBugSdk.addBreadcrumb('video', 'Open video queue=' + initialQueue.length.toString());
    this.videoDeck.openRecommendedStream(post, this.theme.videoQuality, initialQueue);
    WindowDisplayAdapter.setVideoPlaying(true);
    if (!this.theme.bridgeActive && /^\d+$/.test(post.id || '')) {
      this.scheduleVideoFeedWatchdog(this.videoFeedGeneration, 5500);
    }
  }

  closeVideo(): void {
    this.cancelVideoFeedTimer();
    this.clearPendingVideoSourceTimer();
    this.videoFeedGeneration++;
    this.videoFeedParked = false;
    this.videoFeedStallCount = 0;
    const hadDetour = !!this.pendingVideoSourcePostId || this.videoSourceDetoured;
    this.pendingVideoSourcePostId = '';
    this.videoSourceDetoured = false;
    this.seededVideoIds.clear();
    this.videoDeck.close();
    this.videoFeedSession.detach();
    VideoRelayServer.shared().abortAllAndCloseIdle();
    this.syncSessionForegroundStates();
    if (hadDetour) {
      this.restoreUnderlyingRouteKind(true);
    }
    WindowDisplayAdapter.setVideoPlaying(false);
  }

  private cancelVideoFeedTimer(): void {
    if (this.videoFeedTimer >= 0) {
      clearTimeout(this.videoFeedTimer);
      this.videoFeedTimer = -1;
    }
    if (this.videoFeedPumpTimer >= 0) {
      clearTimeout(this.videoFeedPumpTimer);
      this.videoFeedPumpTimer = -1;
    }
    if (this.videoFeedLoadDelayTimer >= 0) {
      clearTimeout(this.videoFeedLoadDelayTimer);
      this.videoFeedLoadDelayTimer = -1;
    }
    this.videoFeedPumpActive = false;
  }

  private videoFeedLabelForStage(stage: number): string {
    if (stage === 1) return 'X 视频推荐';
    if (stage === 2) return '为你推荐';
    return '';
  }

  private remainingRecommendedVideos(): number {
    return Math.max(0, this.videoDeck.totalCount - 1 - this.videoDeck.currentIndex);
  }

  private parkVideoFeedIfHealthy(): void {
    if (!this.videoDeck.open) return;
    if (this.remainingRecommendedVideos() >= 8) {
      this.cancelVideoFeedTimer();
      if (!this.videoFeedParked) {
        this.videoFeedParked = true;
        this.videoFeedSession.setForeground(false);
      }
    }
  }

  private wakeVideoFeed(): void {
    if (!this.videoDeck.open || !this.theme.foreground) return;
    this.videoFeedParked = false;
    this.videoFeedSession.setForeground(true);
  }

  private startVideoFeedPump(): void {
    if (!this.videoDeck.open || !this.theme.foreground || this.videoDeck.recommendationsExhausted) return;
    if (this.remainingRecommendedVideos() >= 8) {
      this.parkVideoFeedIfHealthy();
      return;
    }
    this.wakeVideoFeed();
    if (this.videoFeedPumpActive) return;
    this.videoFeedPumpActive = true;
    const gen = this.videoFeedGeneration;
    let lastAdded = this.videoFeedTotalAdded;
    let drySteps = 0;
    let step = 0;

    const tick = (): void => {
      this.videoFeedPumpTimer = -1;
      if (gen !== this.videoFeedGeneration || !this.videoDeck.open || !this.theme.foreground) {
        this.videoFeedPumpActive = false;
        return;
      }
      if (this.remainingRecommendedVideos() >= 8) {
        this.videoFeedPumpActive = false;
        this.parkVideoFeedIfHealthy();
        return;
      }
      if (step > 0) {
        if (this.videoFeedTotalAdded > lastAdded) {
          lastAdded = this.videoFeedTotalAdded;
          drySteps = 0;
        } else {
          drySteps++;
        }
      }
      if (step >= 8 || drySteps >= 5) {
        this.videoFeedPumpActive = false;
        if (this.remainingRecommendedVideos() < 8) {
          this.escalateVideoFeedStage();
        } else {
          this.parkVideoFeedIfHealthy();
        }
        return;
      }
      step++;
      this.videoFeedSession.advanceVideoFeed(step === 3 || step === 7);
      this.videoFeedPumpTimer = setTimeout(tick, 800);
    };

    tick();
  }

  private scheduleVideoFeedWatchdog(gen: number, delayMs: number): void {
    if (this.videoFeedTimer >= 0) {
      clearTimeout(this.videoFeedTimer);
      this.videoFeedTimer = -1;
    }
    const beforeAdded = this.videoFeedTotalAdded;
    this.videoFeedTimer = setTimeout(() => {
      this.videoFeedTimer = -1;
      if (gen !== this.videoFeedGeneration || !this.videoDeck.open || !this.theme.foreground) return;
      if (this.videoFeedTotalAdded > beforeAdded) {
        if (this.remainingRecommendedVideos() <= 6) {
          this.startVideoFeedPump();
        } else {
          this.parkVideoFeedIfHealthy();
        }
        return;
      }
      this.startVideoFeedPump();
    }, delayMs);
  }

  private pickNextVideoSeed(): PostData | null {
    const list = this.videoDeck.playlist;
    for (let i = list.length - 1; i >= 0; i--) {
      const candidate = list[i];
      if (candidate && candidate.id && !this.seededVideoIds.has(candidate.id)) {
        return candidate;
      }
    }
    return null;
  }

  private escalateVideoFeedStage(): void {
    if (!this.videoDeck.open || !this.theme.foreground) return;
    this.videoFeedStallCount++;
    if (this.videoFeedStallCount > 3) {
      this.cancelVideoFeedTimer();
      this.videoDeck.loadingRecommendations = false;
      this.videoFeedParked = true;
      this.videoFeedSession.setForeground(false);
      hilog.info(0, TAG, 'VideoFeed paused after 3 empty rotations (will resume on next swipe)');
      return;
    }

    this.cancelVideoFeedTimer();
    this.videoFeedGeneration++;
    const gen = this.videoFeedGeneration;
    this.wakeVideoFeed();

    const freshSeed = this.pickNextVideoSeed();
    if (freshSeed) {
      this.seededVideoIds.add(freshSeed.id);
      if (this.seededVideoIds.size > MAX_SEEDED_VIDEOS) {
        const oldest = this.seededVideoIds.values().next();
        if (!oldest.done) this.seededVideoIds.delete(oldest.value);
      }
      this.videoFeedStage = 0;
      const prefix = freshSeed.handle ? '/' + freshSeed.handle : '/i/web';
      const seedUrl = X_ORIGIN + prefix + '/status/' + freshSeed.id + '/mediaViewer';
      hilog.info(0, TAG, 'Re-seeding X ImmersiveMedia from tail video id=%{public}s', freshSeed.id);
      this.videoFeedSession.loadAbsoluteUrl(seedUrl, true);
      this.scheduleVideoFeedWatchdog(gen, 5000);
      return;
    }

    this.videoFeedStage = this.videoFeedStage === 1 ? 2 : 1;
    const nextUrl = this.videoFeedStage === 1 ? X_ORIGIN + '/i/video' : X_ORIGIN + '/home';
    hilog.info(0, TAG, 'Rotating X video recommendation surface to stage=%{public}d', this.videoFeedStage);
    this.videoFeedSession.loadAbsoluteUrl(nextUrl, true);
    this.scheduleVideoFeedWatchdog(gen, 5500);
  }

  private requestMoreVideoRecommendations(): void {
    if (!this.videoDeck.open || !this.theme.foreground) return;
    if (this.theme.bridgeActive) {
      const gen = this.videoFeedGeneration;
      const tab = this.home.activeTab === 1 ? 1 : 0;
      const offset = this.home.sources[tab].totalCount();
      this.bridge.fetchHome(tab, false, true, offset, 60).then((res: BridgeHomeResult) => {
        if (gen !== this.videoFeedGeneration || !this.videoDeck.open) return;
        const videos = res.posts.filter((p: PostData) => p.video || p.videoSources.length > 0);
        const added = videos.length > 0 ? this.videoDeck.appendRecommendations(videos, '为你推荐') : 0;
        if (added === 0) {
          this.videoDeck.markRecommendationsExhausted();
        }
      }).catch(() => {
        if (gen === this.videoFeedGeneration && this.videoDeck.open) {
          this.videoDeck.loadingRecommendations = false;
        }
      });
      return;
    }
    if (this.videoFeedStallCount > 3) {
      this.videoFeedStallCount = 0;
    }
    if (this.remainingRecommendedVideos() >= 8) {
      this.parkVideoFeedIfHealthy();
      return;
    }
    this.startVideoFeedPump();
  }

  private handleVideoFeedPageLoaded(urlStr: string): void {
    if (!this.videoDeck.open || !this.theme.foreground) return;
    hilog.info(0, TAG, 'VideoFeed page loaded url=%{public}s stage=%{public}d', urlStr, this.videoFeedStage);
    const gen = this.videoFeedGeneration;
    if (this.videoFeedLoadDelayTimer >= 0) clearTimeout(this.videoFeedLoadDelayTimer);
    this.videoFeedLoadDelayTimer = setTimeout(() => {
      this.videoFeedLoadDelayTimer = -1;
      if (gen !== this.videoFeedGeneration || !this.videoDeck.open || !this.theme.foreground) return;
      if (this.remainingRecommendedVideos() < 6) {
        this.startVideoFeedPump();
      } else {
        this.parkVideoFeedIfHealthy();
      }
    }, 900);
  }

  private handleVideoFeedGql(msg: GqlMessage): void {
    if (!this.videoDeck.open) return;
    const batch = parseTimelineGraphQL(msg.op, msg.body);
    if (!batch || !batch.posts.length) return;
    const videos = batch.posts.filter((p: PostData) => p.video || p.videoSources.length > 0);
    if (!videos.length) return;
    const added = this.videoDeck.appendRecommendations(videos, this.videoFeedLabelForStage(this.videoFeedStage));
    if (added > 0) {
      this.videoFeedStallCount = 0;
      this.videoFeedTotalAdded += added;
      this.videoFeedLastAddedAt = Date.now();
      this.parkVideoFeedIfHealthy();
    }
  }

  private handleVideoFeedSnapshot(snap: Snapshot): void {
    if (!this.videoDeck.open || !snap || !snap.posts.length) return;
    const posts = snapshotToFeedPosts(snap);
    const videos = posts.filter((p: PostData) => p.video || p.videoSources.length > 0);
    if (!videos.length) return;
    const added = this.videoDeck.appendRecommendations(videos, this.videoFeedLabelForStage(this.videoFeedStage));
    if (added > 0) {
      this.videoFeedStallCount = 0;
      this.videoFeedTotalAdded += added;
      this.videoFeedLastAddedAt = Date.now();
      this.parkVideoFeedIfHealthy();
    }
  }

  // ==================== MEDIA / INTERACTIONS / WEB SHEETS ====================

  openPhotos(photos: string[], index: number): void {
    if (!photos.length) return;
    this.photoOverlay.photos = photos.slice();
    this.photoOverlay.index = Math.max(0, Math.min(index, photos.length - 1));
    this.photoOverlay.open = true;
    // Only park main WebView if no timeline/profile/detail fetch is actively loading!
    if (!this.home.loading && !this.profile.loading && !this.detail.loading && !this.search.loading) {
      this.session.parkNow();
    }
  }

  closePhotos(): void {
    this.photoOverlay.open = false;
    this.photoOverlay.photos = [];
    this.syncSessionForegroundStates();
  }

  openWebSheet(title: string, urlOrPath: string, isLogin: boolean = false): void {
    const fullUrl = urlOrPath.startsWith('http://') || urlOrPath.startsWith('https://') ?
      urlOrPath : X_ORIGIN + (urlOrPath.startsWith('/') ? urlOrPath : '/' + urlOrPath);
    const normalizedPath = fullUrl.startsWith(X_ORIGIN) ? fullUrl.slice(X_ORIGIN.length) :
      fullUrl.startsWith('https://www.x.com') ? fullUrl.slice('https://www.x.com'.length) : urlOrPath;
    const treatAsLogin = isLogin || normalizedPath.startsWith('/account/switch');
    if (treatAsLogin) {
      this.webSheetReason = 'login';
    } else if (normalizedPath.startsWith('/compose/') || normalizedPath.startsWith('/intent/post')) {
      this.webSheetReason = 'compose';
    } else if (normalizedPath.startsWith('/messages') || normalizedPath.startsWith('/i/chat') || fullUrl.startsWith('https://chat.x.com')) {
      this.webSheetReason = 'chat';
    } else {
      this.webSheetReason = 'other';
    }
    this.webSheet.title = title;
    this.webSheet.url = fullUrl;
    this.webSheet.isLogin = treatAsLogin;
    this.webSheet.open = true;
    this.syncSessionForegroundStates();
    if (normalizedPath.startsWith('/settings')) {
      QmartBugSdk.addBreadcrumb('nav', 'Opened X web settings');
    }
  }

  private localWebViewHasXAuthCookie(): boolean {
    try {
      const c1 = webview.WebCookieManager.fetchCookieSync('https://x.com') || '';
      if (/(?:^|;\s*)auth_token=[^;\s]+/.test(c1)) return true;
      const c2 = webview.WebCookieManager.fetchCookieSync('https://twitter.com') || '';
      if (/(?:^|;\s*)auth_token=[^;\s]+/.test(c2)) return true;
    } catch (_) {}
    return false;
  }

  closeWebSheet(completed: boolean = false): void {
    const reason = this.webSheetReason;
    this.webSheetReason = 'other';
    this.webSheet.open = false;
    this.webSheet.url = '';
    this.webSheet.isLogin = false;
    if (reason === 'login') {
      if (this.theme.bridgeActive) {
        const shouldSync = completed || this.localWebViewHasXAuthCookie();
        if (shouldSync) {
          this.showToast('正在将新 X 账号同步到私人 VPS…');
          // Pass empty handle/name/avatar hints so VPS probes the true X identity of the newly logged-in WebView cookies!
          this.bridge.syncCookiesFromWebView('', '', '').then((res: BridgeSyncResult) => {
            if (res.ok) {
              this.onBridgeSessionSynced(res.handle, res.name, res.avatar);
              this.showToast(res.handle ? ('已同步 @' + res.handle + ' 到私人 VPS') : 'X 登录态已同步到 VPS');
            } else {
              this.showToast(res.error || '同步 X 登录态到 VPS 失败');
            }
          }).catch(() => {
            this.showToast('同步 X 登录态到 VPS 失败');
          });
        }
        this.syncSessionForegroundStates();
        return;
      }
      if (completed || !this.sessionState.signedIn) {
        if (completed) {
          this.sessionState.needsLogin = false;
          // Gate HomeTimeline ingestion until auth identity is verified so switching from Tab 3 works AND
          // Account B's HomeTimeline never poisons Account A's SQLite cache before checkAuth() finishes!
          this.awaitingAccountVerification = true;
          this.deferredHomeTab = -1;
          this.deferredHomePosts = [];
          this.clearAccountVerifyTimer();
          this.overlayHistory.length = 0;
          if (this.detail.open) this.closeAllDetails(false);
          if (this.profile.open) this.closeAllProfiles(false);
          this.theme.activeOverlay = 'none';
          this.cancelChatReads();
          this.chatSession.detach();
          this.sessionState.activeNavTab = 0;
          this.activeRouteKind = 'home';
          this.accountVerifyTimer = setTimeout(() => {
            this.accountVerifyTimer = -1;
            if (this.awaitingAccountVerification) {
              this.finishAccountVerification();
            }
          }, 4500);
        }
        this.syncSessionForegroundStates();
        this.accountSwitchMinHomeEpoch = this.session.loadHome(true);
      } else {
        this.syncSessionForegroundStates();
      }
      return;
    }
    this.syncSessionForegroundStates();
    if (reason === 'compose') {
      if (this.detail.open && this.detail.focalId) {
        this.reloadDetail();
      } else if (this.activeRouteKind === 'home') {
        this.refreshHome();
      }
    } else if (reason === 'chat' && this.activeRouteKind === 'chat') {
      this.refreshChat();
    }
  }

  private finishAccountVerification(): void {
    this.clearAccountVerifyTimer();
    this.awaitingAccountVerification = false;
    if (this.deferredHomeTab >= 0 && this.deferredHomePosts.length > 0) {
      const tab = this.deferredHomeTab;
      const posts = this.deferredHomePosts;
      this.deferredHomeTab = -1;
      this.deferredHomePosts = [];
      this.ingestHomePosts(tab, posts, false);
    } else {
      this.deferredHomeTab = -1;
      this.deferredHomePosts = [];
    }
    this.syncSessionForegroundStates();
  }

  openCompose(replyTarget: PostData | null = null, quoteTarget: PostData | null = null): void {
    this.sessionState.drawerOpen = false;
    this.compose.replyTarget = replyTarget;
    this.compose.quoteTarget = quoteTarget;
    this.compose.submitting = false;
    this.compose.seq++;
    this.compose.open = true;
    this.syncSessionForegroundStates();
  }

  closeCompose(): void {
    this.compose.open = false;
    this.compose.submitting = false;
    this.compose.replyTarget = null;
    this.compose.quoteTarget = null;
    this.syncSessionForegroundStates();
  }

  onComposeSubmitted(replyTarget: PostData | null, body: string, confirmedId: string): void {
    this.closeCompose();
    this.showToast(replyTarget ? '回复已发送' : '帖子已发布');
    if (replyTarget) {
      const st = this.postStates.getOrCreate(replyTarget);
      st.replies = this.bumpCount(st.replies, 1);
      st.markOptimistic();
      replyTarget.replies = st.replies;
      if (this.detail.open && this.currentThread) {
        const inCurrentThread = this.detail.focalId === replyTarget.id ||
          this.currentThread.ancestors.some((a: PostData) => a.id === replyTarget.id) ||
          this.threadContainsReplyId(this.currentThread.roots, replyTarget.id);
        if (inCurrentThread) {
          if (body) {
            const created = new PostData();
            created.id = confirmedId || ('local-reply-' + Date.now().toString());
            created.handle = this.sessionState.ownHandle;
            created.name = this.sessionState.ownName || this.sessionState.ownHandle;
            created.avatar = this.sessionState.ownAvatar;
            created.body = body;
            created.time = '刚刚';
            created.createdAtMs = Date.now();
            created.replyToId = replyTarget.id;
            created.replyToHandle = replyTarget.handle;
            created.conversationId = this.detail.focalId;
            created.finalizeTokens();
            const newNode = new ReplyTreeNode(created);
            if (replyTarget.id === this.detail.focalId) {
              this.currentThread.roots = [newNode].concat(this.currentThread.roots);
            } else {
              const parentNode = this.findReplyNodeById(this.currentThread.roots, replyTarget.id);
              if (parentNode) {
                parentNode.children.push(newNode);
                parentNode.post.rev++;
                // Clone top-level root reference containing parentNode so IncrementalDataSource emits CHANGE immediately!
                this.currentThread.roots = this.currentThread.roots.map((root: ReplyTreeNode) => {
                  if (root === parentNode || this.findReplyNodeById(root.children, replyTarget.id) !== null) {
                    const copy = new ReplyTreeNode(root.post.clone());
                    copy.post.rev++;
                    for (let c = 0; c < root.children.length; c++) {
                      copy.children.push(root.children[c]);
                    }
                    return copy;
                  }
                  return root;
                });
              } else {
                this.currentThread.roots = [newNode].concat(this.currentThread.roots);
              }
            }
            this.detail.repliesSource.update(this.currentThread.roots.slice());
            this.detail.replyCount = this.currentThread.roots.length;
            if (confirmedId && /^\d{1,24}$/.test(confirmedId)) {
              this.cache.saveThread(this.currentThread);
            }
          }
          // Non-destructive background refresh: keep current replies & optimistic bubble visible while live TweetDetail merges in!
          if (this.theme.bridgeActive) {
            this.loadDetailFromBridge(this.detail.focalId, true);
          } else {
            const path = this.detail.focal ? this.detail.focal.statusPath() : ('/i/web/status/' + this.detail.focalId);
            this.detailRequestEpoch = this.session.navigate(path, true);
          }
        }
      }
    } else if (this.activeRouteKind === 'home') {
      this.refreshHome();
    } else if (this.profile.open && this.theme.bridgeActive &&
      this.profile.handle.toLowerCase() === this.sessionState.ownHandle.toLowerCase()) {
      this.loadProfileFromBridge(this.profile.handle, this.profile.activeTab, true, false);
    }
  }

  private threadContainsReplyId(nodes: ReplyTreeNode[], id: string): boolean {
    return this.findReplyNodeById(nodes, id) !== null;
  }

  private findReplyNodeById(nodes: ReplyTreeNode[], id: string): ReplyTreeNode | null {
    for (let i = 0; i < nodes.length; i++) {
      if (nodes[i].post.id === id) return nodes[i];
      if (nodes[i].children.length > 0) {
        const hit = this.findReplyNodeById(nodes[i].children, id);
        if (hit) return hit;
      }
    }
    return null;
  }

  fallbackComposeToWeb(url: string, title: string): void {
    this.closeCompose();
    this.openWebSheet(title, url, false);
  }

  runPostMenuAction(post: PostData, kind: PostMenuKind): void {
    if (!post || !post.id || !post.handle) return;
    if (kind === 'quote') {
      this.openCompose(null, post);
      return;
    }
    if (this.postMenu.active) {
      this.showToast('请等待上一个操作完成');
      return;
    }
    const token = 'pm-' + (++this.postMenuSeq).toString() + '-' + Date.now().toString();
    this.postMenu.action = {
      token,
      postId: post.id,
      handle: post.handle,
      statusPath: post.statusPath(),
      kind
    };
    this.postMenu.active = true;
    this.showToast('正在处理…');

    // In VPS Bridge mode, execute delete / follow / mute / block directly via Cloud API (zero local WebView!)
    if (this.theme.bridgeActive) {
      const targetLower = post.handle.toLowerCase();
      const cachedProf = this.authorProfileCache.get(targetLower);
      const uid = (cachedProf && cachedProf.userId) ? cachedProf.userId : (this.handleToUserId.get(targetLower) || '');
      this.bridge.performAction(kind, post.id, '', post.handle, [], '', uid).then((res: BridgeActionResult) => {
        if (!this.postMenu.action || this.postMenu.action.token !== token) return;
        if (res.ok) {
          if (cachedProf) {
            const nextF = kind === 'follow' ? true : (kind === 'block' ? false : undefined);
            const nextM = kind === 'mute' ? true : undefined;
            const nextB = kind === 'block' ? true : undefined;
            const updated = this.cloneProfileWithPatch(cachedProf, nextF, nextM, nextB);
            this.authorProfileCache.set(targetLower, updated);
            if (this.profile.open && this.profile.profile && this.profile.handle.toLowerCase() === targetLower) {
              this.profile.profile = updated;
            }
          }
          this.finishPostMenuAction(res.detail === 'already' ? 'already' : 'done');
        } else {
          this.finishPostMenuAction('failed');
        }
      }).catch(() => {
        if (this.postMenu.action && this.postMenu.action.token === token) {
          this.finishPostMenuAction('failed');
        }
      });
    }
  }

  finishPostMenuAction(stage: string): void {
    const action = this.postMenu.action;
    this.postMenu.active = false;
    this.postMenu.action = null;
    if (!action) return;

    if (stage === 'done' || stage === 'already') {
      if (action.kind === 'delete') {
        this.removePostsMatching((p: PostData) => p.id === action.postId);
        if (this.detail.open && this.detail.focalId === action.postId) {
          this.closeDetail();
        }
        this.showToast('已删除帖子');
      } else if (action.kind === 'mute') {
        const target = action.handle.toLowerCase();
        this.removePostsMatching((p: PostData) => p.handle.toLowerCase() === target);
        this.showToast('已隐藏 @' + action.handle);
      } else if (action.kind === 'block') {
        const target = action.handle.toLowerCase();
        this.removePostsMatching((p: PostData) => p.handle.toLowerCase() === target);
        this.showToast('已屏蔽 @' + action.handle);
      } else {
        this.showToast(stage === 'already' ? '此前已关注 @' + action.handle : '已关注 @' + action.handle);
      }
      return;
    }
    if (stage === 'no-delete') {
      this.showToast('仅支持删除自己的帖子');
    } else if (stage === 'no-item') {
      this.showToast('当前帖子不支持此操作');
    } else {
      this.showToast('操作未完成，请重试');
    }
  }

  private filterReplyTree(nodes: ReplyTreeNode[], predicate: (post: PostData) => boolean): ReplyTreeNode[] {
    const out: ReplyTreeNode[] = [];
    for (let i = 0; i < nodes.length; i++) {
      const node = nodes[i];
      if (predicate(node.post)) continue;
      if (node.children.length > 0) {
        const filteredChildren = this.filterReplyTree(node.children, predicate);
        const childrenChanged = filteredChildren.length !== node.children.length ||
          filteredChildren.some((c: ReplyTreeNode, idx: number) => c !== node.children[idx]);
        if (childrenChanged) {
          const copy = new ReplyTreeNode(node.post.clone());
          copy.post.rev++;
          for (let c = 0; c < filteredChildren.length; c++) {
            copy.children.push(filteredChildren[c]);
          }
          out.push(copy);
          continue;
        }
      }
      out.push(node);
    }
    return out;
  }

  private removePostsMatching(predicate: (post: PostData) => boolean): void {
    for (let t = 0; t < 2; t++) {
      const before = this.home.sources[t].all();
      const next = before.filter((p: PostData) => !predicate(p));
      if (next.length !== before.length) {
        this.home.sources[t].update(next);
        if (t === 0) this.home.count0 = next.length;
        else this.home.count1 = next.length;
        if (next.length > 0) this.cache.saveFeed(t, next);
        else this.cache.deleteFeed(t);
      }
    }
    if (this.profile.open && this.profile.rawPosts.length > 0) {
      const nextProf = this.profile.rawPosts.filter((p: PostData) => !predicate(p));
      if (nextProf.length !== this.profile.rawPosts.length) {
        this.profile.rawPosts = nextProf;
        this.refreshFilteredProfilePosts();
        if (nextProf.length > 0) this.cache.saveProfilePosts(this.profile.handle, this.profile.activeTab, nextProf);
        else this.cache.deleteProfilePosts(this.profile.handle, this.profile.activeTab);
      }
    }
    // Also prune in-memory profile post caches and update/delete SQLite for affected entries so deleted/blocked posts don't reappear!
    this.profilePostsMemCache.forEach((cachedPosts: PostData[], key: string) => {
      const filtered = cachedPosts.filter((p: PostData) => !predicate(p));
      if (filtered.length !== cachedPosts.length) {
        this.profilePostsMemCache.set(key, filtered);
        const sep = key.indexOf(':');
        if (sep > 0) {
          const h = key.slice(0, sep);
          const tab = key.slice(sep + 1);
          const normTab = tab === 'posts' ? '' : tab;
          if (filtered.length > 0) this.cache.saveProfilePosts(h, normTab, filtered);
          else this.cache.deleteProfilePosts(h, normTab);
        }
      }
    });
    if (this.detail.open && this.currentThread) {
      const nextAncestors = this.currentThread.ancestors.filter((p: PostData) => !predicate(p));
      const nextRoots = this.filterReplyTree(this.currentThread.roots, predicate);
      const rootsChanged = nextRoots.length !== this.currentThread.roots.length ||
        nextRoots.some((r: ReplyTreeNode, idx: number) => r !== this.currentThread!.roots[idx]);
      if (nextAncestors.length !== this.currentThread.ancestors.length || rootsChanged) {
        this.currentThread.ancestors = nextAncestors;
        this.currentThread.roots = nextRoots;
        this.detail.ancestors = nextAncestors;
        this.detail.repliesSource.update(nextRoots);
        this.detail.replyCount = nextRoots.length;
        this.cache.saveThread(this.currentThread);
      }
    }
    if (this.search.postCount > 0) {
      const beforeSearch = this.search.postsSource.all();
      const nextSearch = beforeSearch.filter((p: PostData) => !predicate(p));
      if (nextSearch.length !== beforeSearch.length) {
        this.search.postsSource.update(nextSearch);
        this.search.postCount = nextSearch.length;
      }
    }
  }

  openBodyLink(target: string): void {
    if (!target) return;
    if (target.startsWith('@')) {
      this.openProfile(target.slice(1));
      return;
    }
    if (target.startsWith('#')) {
      this.overlayHistory.length = 0;
      if (this.detail.open) this.closeAllDetails(false);
      if (this.profile.open) this.closeAllProfiles(false);
      this.theme.activeOverlay = 'none';
      this.sessionState.activeNavTab = 1;
      this.syncSessionForegroundStates();
      this.executeSearch(target, 'top');
      return;
    }
    const statusUrl = /^https?:\/\/(?:(?:www|mobile)\.)?(?:x|twitter)\.com\/(?:([A-Za-z0-9_]{1,15})|i\/web)\/status\/(\d{1,24})(?:[/?#]|$)/i.exec(target);
    if (statusUrl) {
      const stub = new PostData();
      stub.id = statusUrl[2];
      stub.handle = statusUrl[1] || '';
      stub.name = stub.handle ? '@' + stub.handle : '';
      stub.partial = true;
      stub.finalizeTokens();
      this.openPost(stub);
      return;
    }
    const profileUrl = /^https?:\/\/(?:(?:www|mobile)\.)?(?:x|twitter)\.com\/([A-Za-z0-9_]{1,15})\/?(?:[?#].*)?$/i.exec(target);
    if (profileUrl && !RESERVED_X_PATHS.has(profileUrl[1].toLowerCase())) {
      this.openProfile(profileUrl[1]);
      return;
    }
    this.openWebSheet('网页', target, false);
  }

  private persistPostMutation(post: PostData): void {
    const st = this.postStates.getOrCreate(post);
    for (let t = 0; t < 2; t++) {
      const list = this.home.sources[t].all();
      let matched = false;
      for (let i = 0; i < list.length; i++) {
        if (list[i].id === post.id) {
          matched = true;
          list[i].liked = st.liked;
          list[i].likes = st.likes;
          list[i].reposted = st.reposted;
          list[i].reposts = st.reposts;
          list[i].bookmarked = st.bookmarked;
          list[i].bookmarks = st.bookmarks;
          list[i].replies = st.replies;
        }
      }
      if (matched) {
        this.cache.saveFeed(t, list);
      }
    }
    if (this.currentThread && this.detail.open && this.detail.focalId === post.id) {
      if (this.currentThread.focal) {
        this.currentThread.focal.liked = st.liked;
        this.currentThread.focal.likes = st.likes;
        this.currentThread.focal.reposted = st.reposted;
        this.currentThread.focal.reposts = st.reposts;
        this.currentThread.focal.bookmarked = st.bookmarked;
        this.currentThread.focal.bookmarks = st.bookmarks;
        this.currentThread.focal.replies = st.replies;
      }
      this.cache.saveThread(this.currentThread);
    }
  }

  toggleLike(post: PostData): void {
    const st = this.postStates.getOrCreate(post);
    const prevLiked = st.liked;
    const prevLikes = st.likes;
    const desired = !prevLiked;
    const key = 'like:' + post.id;
    const token = ++this.interactionSeq;
    this.interactionTokens.set(key, token);
    st.liked = desired;
    st.likes = this.bumpCount(prevLikes, desired ? 1 : -1);
    st.markOptimistic();
    const likeReq = this.theme.bridgeActive ?
      this.bridge.performAction(desired ? 'like' : 'unlike', post.id).then((r: BridgeActionResult) => r.ok ? 'confirmed' : 'failed') :
      this.session.interact(post.id, 'like', desired);
    likeReq.then((res: string) => {
      if (this.interactionTokens.get(key) !== token) return;
      if (res === 'clicked' || res === 'confirmed') {
        post.liked = desired;
        post.likes = st.likes;
        this.persistPostMutation(post);
        if (this.sessionState.ownHandle) {
          this.profilePostsMemCache.delete(this.profilePostsCacheKey(this.sessionState.ownHandle, 'likes'));
          this.cache.deleteProfilePosts(this.sessionState.ownHandle, 'likes');
          if (this.theme.bridgeActive && this.profile.open &&
              this.profile.handle.toLowerCase() === this.sessionState.ownHandle.toLowerCase() &&
              this.profile.activeTab === 'likes') {
            this.loadProfileFromBridge(this.profile.handle, 'likes', true, false);
          }
        }
      } else {
        st.liked = prevLiked;
        st.likes = prevLikes;
        st.optimisticUntil = 0;
        this.showToast('点赞未同步，请进入帖子详情重试');
      }
    }).catch(() => {
      if (this.interactionTokens.get(key) !== token) return;
      st.liked = prevLiked;
      st.likes = prevLikes;
      st.optimisticUntil = 0;
      this.showToast('点赞失败，请重试');
    });
  }

  toggleRepost(post: PostData): void {
    const st = this.postStates.getOrCreate(post);
    const prevReposted = st.reposted;
    const prevReposts = st.reposts;
    const desired = !prevReposted;
    const key = 'repost:' + post.id;
    const token = ++this.interactionSeq;
    this.interactionTokens.set(key, token);
    st.reposted = desired;
    st.reposts = this.bumpCount(prevReposts, desired ? 1 : -1);
    st.markOptimistic();
    const repostReq = this.theme.bridgeActive ?
      this.bridge.performAction(desired ? 'retweet' : 'unretweet', post.id).then((r: BridgeActionResult) => r.ok ? 'confirmed' : 'failed') :
      this.session.interact(post.id, 'repost', desired);
    repostReq.then((res: string) => {
      if (this.interactionTokens.get(key) !== token) return;
      if (res === 'clicked' || res === 'confirmed') {
        post.reposted = desired;
        post.reposts = st.reposts;
        this.persistPostMutation(post);
      } else {
        st.reposted = prevReposted;
        st.reposts = prevReposts;
        st.optimisticUntil = 0;
        this.showToast('转帖未同步，请进入帖子详情重试');
      }
    }).catch(() => {
      if (this.interactionTokens.get(key) !== token) return;
      st.reposted = prevReposted;
      st.reposts = prevReposts;
      st.optimisticUntil = 0;
      this.showToast('转帖失败，请重试');
    });
  }

  toggleBookmark(post: PostData): void {
    const st = this.postStates.getOrCreate(post);
    const prevBookmarked = st.bookmarked;
    const desired = !prevBookmarked;
    const key = 'bookmark:' + post.id;
    const token = ++this.interactionSeq;
    this.interactionTokens.set(key, token);
    st.bookmarked = desired;
    st.markOptimistic();
    const bookmarkReq = this.theme.bridgeActive ?
      this.bridge.performAction(desired ? 'bookmark' : 'unbookmark', post.id).then((r: BridgeActionResult) => r.ok ? 'confirmed' : 'failed') :
      this.session.interact(post.id, 'bookmark', desired);
    bookmarkReq.then((res: string) => {
      if (this.interactionTokens.get(key) !== token) return;
      if (res === 'clicked' || res === 'confirmed') {
        post.bookmarked = desired;
        this.persistPostMutation(post);
        this.showToast(desired ? '已加入书签' : '已取消书签');
      } else {
        st.bookmarked = prevBookmarked;
        st.optimisticUntil = 0;
        this.showToast('书签未同步，请进入帖子详情重试');
      }
    }).catch(() => {
      if (this.interactionTokens.get(key) !== token) return;
      st.bookmarked = prevBookmarked;
      st.optimisticUntil = 0;
      this.showToast('书签操作失败，请重试');
    });
  }

  copyPostLink(post: PostData): void {
    const urlStr = X_ORIGIN + post.statusPath();
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, urlStr);
      pasteboard.getSystemPasteboard().setDataSync(data);
      this.showToast('已复制链接');
    } catch (_) {
      this.showToast(urlStr);
    }
  }

  private resetAccountRuntimeState(): void {
    this.bridgeHomeReqSeq[0]++;
    this.bridgeHomeReqSeq[1]++;
    this.bridgeDetailReqSeq++;
    this.bridgeProfileReqSeq++;
    this.bridgeSearchReqSeq++;
    this.bridgeExploreReqSeq++;
    this.bridgeNotifReqSeq++;
    this.bridgeChatReqSeq++;
    this.bridgeTranslatedKeys.clear();
    this.bridgeTranslatingKeys.clear();
    this.clearHomeRefreshTimer();
    this.clearLoadMoreTimers();
    this.clearDetailLoadTimer();
    this.clearProfileLoadTimer();
    this.clearSearchLoadTimer();
    this.clearNotifRefreshTimer();
    this.clearAccountVerifyTimer();
    this.clearPendingVideoSourceTimer();
    this.clearBridgeDmBackfillTimer();
    this.cancelInboxReads();
    this.cancelVideoFeedTimer();
    this.postMenu.active = false;
    this.postMenu.action = null;
    if (this.compose.open) this.closeCompose();
    if (this.videoDeck.open) this.closeVideo();
    if (this.photoOverlay.open) this.closePhotos();
    this.overlayHistory.length = 0;
    this.closeAllDetails(false);
    this.closeAllProfiles(false);
    this.theme.activeOverlay = 'none';
    this.deferredHomeTab = -1;
    this.deferredHomePosts = [];
    this.videoSourceDetoured = false;
    this.homeAutoContinueHops = [0, 0];
    this.profileAutoContinueHops = 0;
    this.searchAutoContinueHops = 0;

    this.home.sources[0].clear();
    this.home.sources[1].clear();
    this.home.count0 = 0;
    this.home.count1 = 0;
    this.home.loadingMore0 = false;
    this.home.loadingMore1 = false;
    this.home.pendingNewPosts = [];
    this.home.newPostCount = 0;
    this.home.errorText = '';
    this.homeScrolledDown = [false, false];
    this.homeLastVisibleIndex = [0, 0];
    this.lastHomeLoadMoreAt = [0, 0];

    for (let i = 0; i < 3; i++) {
      this.notifications.sources[i].clear();
      this.notifications.setCount(i, 0);
      this.notifHasApi[i] = false;
    }
    this.notifications.loading = false;
    this.notifications.refreshing = false;
    this.notifications.loadingMore = false;
    this.notifications.errorText = '';

    this.chat.chatEverOpened = false;
    this.chat.activeConversation = null;
    this.chat.interactiveWeb = false;
    this.chat.locked = false;
    this.chat.e2eeUnlocked = false;
    this.chat.e2eeUnlocking = false;
    this.chat.embeddedChat = false;
    this.chat.sending = false;
    this.chat.conversationsSource.clear();
    this.chat.messagesSource.clear();
    this.chat.conversationCount = 0;
    this.chat.messageCount = 0;
    this.chat.loading = false;
    this.chat.refreshing = false;
    this.chat.messagesLoading = false;
    this.chat.loadingOlderMessages = false;
    this.chat.hasOlderMessages = false;
    this.chat.backfillInProgress = false;
    this.chat.fullySynced = false;
    this.chat.totalCachedMessages = 0;
    this.chat.errorText = '';
    this.chatHasRestApi = false;
    this.chatRestConvIds.clear();
    this.chatHarvestedConvIds.clear();
    this.xchatUsersById.clear();
    this.xchatUsersByName.clear();
    this.chatRedirectedToChatHost = false;
    this.chatUsesXChat = false;
    this.chatFallbackToIChatTried = false;
    this.notifFallbackRetried = false;
    this.pendingChatOpenKey = '';
    this.dmMessagesCache.clear();
    this.chatSession.detach();

    this.search.postsSource.clear();
    this.search.usersSource.clear();
    this.search.postCount = 0;
    this.search.userCount = 0;
    this.search.query = '';
    this.search.submittedQuery = '';
    this.search.loading = false;
    this.search.loadingMore = false;
    this.search.errorText = '';
    this.lastSearchPath = '';

    this.postStates.clear();
    this.authorProfileCache.clear();
    this.handleToUserId.clear();
    this.profilePostsMemCache.clear();
    this.interactionTokens.clear();
    this.seededVideoIds.clear();
    this.videoPrefetcher.clearHistory();
    VideoRelayServer.shared().clearCache();
    this.sessionState.ownUserId = '';
    this.sessionState.ownName = '';
    this.sessionState.ownAvatar = '';
    this.sessionState.ownProfile = null;
  }

  async logout(): Promise<void> {
    if (!this.context) return;
    this.sessionState.settingsOpen = false;
    this.sessionState.drawerOpen = false;
    // Immediately block & blank main WebView and reset runtime state BEFORE awaiting storage wipes so
    // in-flight GraphQL/Auth callbacks cannot re-write Account A's data back into SQLite mid-logout!
    await this.sessionReset.markPending().catch(() => {});
    this.awaitingAccountVerification = false;
    this.accountSwitchMinHomeEpoch = this.session.epoch() + 2;
    this.session.setForeground(false);
    this.session.loadAbsoluteUrl('about:blank', false);
    this.resetAccountRuntimeState();
    this.cache.setOwner('');
    this.sessionState.signedIn = false;
    this.sessionState.needsLogin = true;
    this.sessionState.ownHandle = '';
    this.sessionState.ownName = '';
    this.sessionState.ownAvatar = '';
    this.sessionState.activeNavTab = 0;
    this.activeRouteKind = 'home';

    if (this.theme.bridgeActive) {
      const curHandle = this.sessionState.ownHandle || this.bridge.getActiveAccount();
      if (curHandle) {
        await this.removeBridgeAccount(curHandle);
      } else {
        await this.bridge.logoutSession().catch(() => {});
        this.sessionState.signedIn = false;
        this.sessionState.needsLogin = true;
      }
      return;
    }
    // Wipe ALL accounts & cached timelines to match global WebCookieManager.clearAllCookies()!
    await this.cache.clearAllData();
    await this.legacyStore.clear(this.context).catch(() => {});
    await this.sessionReset.clear(this.session.controller).catch(() => {});
    this.sessionState.accounts = await this.cache.loadAccounts();
    if (!this.theme.bridgeActive) {
      this.openWebSheet('登录 X', X_LOGIN, true);
    } else {
      this.chat.e2eeUnlocked = false;
      this.showToast('已退出登录，请在下方使用 VPS 云端登录');
    }
  }

  // ==================== GRAPHQL & FALLBACK EVENT HANDLERS ====================

  private handleGql(msg: GqlMessage, epoch: number): void {
    hilog.info(0, TAG, 'GQL event op=%{public}s path=%{public}s', msg.op, msg.pagePath);
    if (epoch < this.accountSwitchMinHomeEpoch) return;

    if (msg.op === 'Viewer' || msg.op === 'ViewerV2' || msg.op === 'VerifyCredentials' || msg.op === 'AccountSettings') {
      this.extractAccountFromApi(msg.op, msg.body);
      return;
    }

    if (msg.op === 'TweetResultByRestId') {
      const parsed = parseTweetByRestIdGraphQL(msg.body);
      if (parsed && this.detail.open && parsed.id === this.detail.focalId && epoch >= this.detailRequestEpoch) {
        this.detail.focal = parsed;
        if (this.currentThread) this.currentThread.focal = parsed;
        this.postStates.syncPost(parsed);
      }
      if (parsed && this.videoDeck.open && parsed.videoSources.length > 0) {
        this.videoDeck.fulfillSources(parsed.id, parsed.videoSources);
      }
      return;
    }

    // 1. TweetDetail -> Match strictly against requested focalTweetId (never poison Post B with Post A!)
    if (msg.op === 'TweetDetail') {
      const urlFocalId = extractFocalIdFromGqlUrl(msg.url);
      const pathMatch = /\/status\/(\d{1,24})/.exec(msg.pagePath);
      const requestedId = urlFocalId || (pathMatch ? pathMatch[1] : '') ||
        this.pendingVideoSourcePostId || (this.detail.open ? this.detail.focalId : '');
      const matchesOpenDetail = this.detail.open && !!requestedId &&
        requestedId === this.detail.focalId && epoch >= this.detailRequestEpoch;
      const thread = parseTweetDetailGraphQL(requestedId, msg.body, matchesOpenDetail ? this.currentThread : null);
      hilog.warn(0, TAG, 'DetailGQL id=%{public}s len=%{public}d match=%{public}d focal=%{public}d roots=%{public}d',
        requestedId || '-', msg.body.length, matchesOpenDetail ? 1 : 0, thread?.focal ? 1 : 0, thread ? thread.roots.length : -1);
      if (thread) {
        if (matchesOpenDetail && thread.focalId === this.detail.focalId) {
          this.applyThread(thread, true);
        }
        if (this.videoDeck.open && thread.focal && thread.focal.videoSources.length > 0) {
          this.videoDeck.fulfillSources(thread.focal.id, thread.focal.videoSources);
          if (this.pendingVideoSourcePostId === thread.focal.id) {
            this.pendingVideoSourcePostId = '';
            this.clearPendingVideoSourceTimer();
            // Immediately re-park main WebView once video source has been fulfilled!
            this.session.setForeground(false);
          }
        }
      } else if (matchesOpenDetail) {
        this.clearDetailLoadTimer();
        this.detail.loading = false;
        this.detail.loadingMore = false;
      }
      return;
    }

    // 2. Profile metadata
    if (msg.op === 'UserByScreenName' || msg.op === 'UserByRestId' || msg.op === 'ProfileSpotlightsQuery') {
      const batch = parseTimelineGraphQL(msg.op, msg.body);
      if (batch && batch.profile) {
        const isAuthoritativeHeader = msg.op === 'UserByScreenName' || msg.op === 'UserByRestId';
        // Capture handle -> userId mapping so subsequent UserTweets/UserMedia calls can verify target userId!
        const uidMatch = /"rest_id"\s*:\s*"(\d{1,24})"/.exec(msg.body);
        if (uidMatch) {
          this.rememberHandleUserId(batch.profile.handle, uidMatch[1]);
        }
        const existingCached = this.authorProfileCache.get(batch.profile.handle.toLowerCase()) || null;
        const mergedProfile = mergeProfileData(existingCached, batch.profile);
        this.cacheAuthorProfile(mergedProfile);
        if (isAuthoritativeHeader) {
          this.cache.saveProfile(mergedProfile);
        }
        if (this.profile.open && batch.profile.handle.toLowerCase() === this.profile.handle.toLowerCase()) {
          if (isAuthoritativeHeader) {
            this.profileHeaderHydratedFromApi = true;
          }
          this.profile.profile = mergeProfileData(this.profile.profile, mergedProfile);
          this.profile.errorText = '';
        }
        if (isAuthoritativeHeader && this.sessionState.ownHandle &&
            batch.profile.handle.toLowerCase() === this.sessionState.ownHandle.toLowerCase()) {
          this.sessionState.ownProfile = mergedProfile;
          if (mergedProfile.avatar) {
            this.updateSignedInAccount(mergedProfile.handle, mergedProfile.name, mergedProfile.avatar);
          }
        }
      }
      return;
    }

    // 3. HomeTimeline / HomeLatestTimeline
    if (msg.op === 'HomeTimeline' || msg.op === 'HomeLatestTimeline') {
      const batch = parseTimelineGraphQL(msg.op, msg.body);
      let imgPosts = 0;
      let vidPosts = 0;
      if (batch) {
        for (let i = 0; i < batch.posts.length; i++) {
          if (batch.posts[i].photos.length > 0) imgPosts++;
          if (batch.posts[i].video) vidPosts++;
        }
      }
      hilog.warn(0, TAG, 'HomeGQL op=%{public}s len=%{public}d posts=%{public}d img=%{public}d vid=%{public}d cur=%{public}d',
        msg.op, msg.body.length, batch ? batch.posts.length : -1, imgPosts, vidPosts, msg.hasCursor ? 1 : 0);
      this.sessionState.signedIn = true;
      this.sessionState.needsLogin = false;
      const tab = msg.op === 'HomeLatestTimeline' ? 1 : 0;
      if (tab === this.home.activeTab) {
        this.clearHomeRefreshTimer();
      }
      this.home.setLoadingMore(tab, false);
      if (!batch || !batch.posts.length) {
        if (tab === this.home.activeTab) {
          this.home.loading = false;
          this.home.setRefreshing(tab, false);
        }
        return;
      }
      if (this.awaitingAccountVerification) {
        // Hold HomeTimeline briefly until checkAuth/Viewer confirms active account so Account A's SQLite cache isn't poisoned!
        this.deferredHomeTab = tab;
        this.deferredHomePosts = batch.posts;
        return;
      }
      this.cacheAuthorProfiles(batch.authors);
      const isPagination = msg.hasCursor || msg.url.includes('%22cursor%22') || msg.url.includes('"cursor"');
      this.ingestHomePosts(tab, batch.posts, isPagination, false);
      return;
    }

    // 4. SearchTimeline (posts + People users!)
    if (msg.op === 'SearchTimeline') {
      if (this.activeRouteKind !== 'search' || epoch < this.searchRequestEpoch) return;
      this.clearSearchLoadTimer();
      const batch = parseTimelineGraphQL(msg.op, msg.body);
      this.search.loadingMore = false;
      if (!batch) {
        this.search.loading = false;
        return;
      }
      this.cacheAuthorProfiles(batch.authors);
      const isPagination = msg.hasCursor || msg.url.includes('%22cursor%22') || msg.url.includes('"cursor"');
      let netAddedPosts = 0;
      if (batch.posts.length > 0) {
        const beforeLen = this.search.postsSource.totalCount();
        const merged = mergeFeedLists(this.search.postsSource.all(), batch.posts, false);
        netAddedPosts = merged.length - beforeLen;
        this.postStates.syncPosts(merged);
        this.search.postsSource.update(merged);
        this.search.postCount = merged.length;
      }
      if (batch.users.length > 0) {
        const existingUsers = this.search.usersSource.all();
        const seen = new Set<string>(existingUsers.map((u: ProfileData) => u.handle.toLowerCase()));
        const nextUsers = existingUsers.slice();
        for (let i = 0; i < batch.users.length; i++) {
          const u = batch.users[i];
          const key = u.handle.toLowerCase();
          if (!seen.has(key)) {
            seen.add(key);
            nextUsers.push(u);
          }
        }
        this.search.usersSource.update(nextUsers);
        this.search.userCount = nextUsers.length;
      }
      this.search.loading = false;
      this.search.errorText = '';
      if (isPagination && batch.posts.length > 0 && netAddedPosts < 6 && this.searchAutoContinueHops < 2 && this.theme.foreground) {
        this.searchAutoContinueHops++;
        this.scheduleAutoContinue(() => this.loadMoreSearch(true));
      }
      return;
    }

    // 5. Profile timelines (covers UserTweets / UserTweetsAndReplies / UserReposts / UserMedia / UserHighlightsTweets / UserArticlesTweets / Likes)
    if ((msg.op.startsWith('User') && !msg.op.startsWith('UserBy')) || msg.op === 'Likes') {
      if (!this.profile.open || epoch < this.profileRequestEpoch) return;
      if (!profileOpMatchesTab(msg.op, this.profile.activeTab)) return;
      const targetHandleLower = this.profile.handle.toLowerCase();
      // Reject cross-profile contamination via pagePath or GraphQL variables.userId!
      if (msg.pagePath) {
        const pLower = msg.pagePath.toLowerCase();
        if (pLower.includes('/status/')) return;
        const expectedPrefix = '/' + targetHandleLower;
        if (pLower !== expectedPrefix && !pLower.startsWith(expectedPrefix + '/')) return;
      }
      const reqUserId = extractUserIdFromGqlUrl(msg.url);
      const knownUserId = this.handleToUserId.get(targetHandleLower) || '';
      if (reqUserId && knownUserId && reqUserId !== knownUserId) return;

      this.clearProfileLoadTimer();
      this.profile.loadingMore = false;
      const batch = parseTimelineGraphQL(msg.op, msg.body);
      if (!batch) {
        this.profile.loading = false;
        return;
      }
      this.cacheAuthorProfiles(batch.authors);
      const ownerFromBatch = (batch.profile && batch.profile.handle.toLowerCase() === targetHandleLower) ?
        batch.profile :
        (batch.authors.find((a: ProfileData) => a.handle.toLowerCase() === targetHandleLower) || null);
      if (ownerFromBatch) {
        const mergedOwner = mergeProfileData(this.authorProfileCache.get(targetHandleLower) || null, ownerFromBatch);
        this.cacheAuthorProfile(mergedOwner);
        if (!this.profileHeaderHydratedFromApi) {
          this.profile.profile = mergeProfileData(this.profile.profile, mergedOwner);
          this.cache.saveProfile(this.profile.profile);
        }
      }
      const isPagination = msg.hasCursor || msg.url.includes('%22cursor%22') || msg.url.includes('"cursor"');
      let netAdded = 0;
      if (batch.posts.length > 0) {
        const beforeLen = this.profile.rawPosts.length;
        const merged = mergeFeedLists(this.profile.rawPosts, batch.posts, false);
        netAdded = merged.length - beforeLen;
        this.postStates.syncPosts(merged);
        this.profile.rawPosts = merged;
        this.refreshFilteredProfilePosts();
        this.putProfilePostsMem(this.profile.handle, this.profile.activeTab, merged);
        this.cache.saveProfilePosts(this.profile.handle, this.profile.activeTab, merged);
      }
      this.profile.loading = false;
      this.profile.errorText = '';
      if (isPagination && batch.posts.length > 0 && netAdded < 8 && this.profileAutoContinueHops < 2 && this.theme.foreground) {
        this.profileAutoContinueHops++;
        this.scheduleAutoContinue(() => this.loadMoreProfile(true));
      }
      return;
    }

    // 6. Notifications APIs
    if (msg.op.startsWith('NotificationsV2:')) {
      const sub = msg.op.slice('NotificationsV2:'.length);
      const catIdx = sub === 'verified' ? 1 : (sub === 'mentions' ? 2 : 0);
      const batch = parseNotificationsV2Rest(this.notifications.categoryPath(catIdx), msg.body);
      hilog.warn(0, TAG, 'Notif REST op=%{public}s cat=%{public}d items=%{public}d',
        msg.op, catIdx, batch ? batch.items.length : -1);
      if (batch) {
        this.notifHasApi[catIdx] = true;
        this.clearNotifRefreshTimer();
        if (batch.items.length > 0) {
          const isPaginated = msg.hasCursor || msg.url.includes('cursor=');
          this.ingestNotifications(catIdx, batch.items, !isPaginated, true);
        } else {
          this.notifications.setLoading(catIdx, false);
          this.notifications.refreshing = false;
          this.notifications.loadingMore = false;
        }
      }
      return;
    }
    if (msg.op.includes('Notification') || (msg.op === 'GenericTimelineById' && this.activeRouteKind === 'notifications')) {
      if (this.activeRouteKind !== 'notifications' || epoch < this.notifRequestEpoch) {
        hilog.warn(0, TAG, 'Notif GQL skipped op=%{public}s route=%{public}s ep=%{public}d req=%{public}d',
          msg.op, this.activeRouteKind, epoch, this.notifRequestEpoch);
        return;
      }
      let catIdx = this.notifications.categoryIndex;
      if (/Verified/i.test(msg.op) || msg.pagePath.includes('/verified')) catIdx = 1;
      else if (/Mentions/i.test(msg.op) || msg.pagePath.includes('/mentions')) catIdx = 2;
      else if (msg.pagePath === '/notifications' || msg.pagePath === '/notifications/') catIdx = 0;
      const batch = parseNotificationsGraphQL(this.notifications.categoryPath(catIdx), msg.body);
      hilog.warn(0, TAG, 'Notif GQL op=%{public}s cat=%{public}d items=%{public}d len=%{public}d',
        msg.op, catIdx, batch ? batch.items.length : -1, msg.body.length);
      // Only clear loading/refreshing when payload actually contained timeline instructions (batch !== null)!
      if (batch) {
        this.clearNotifRefreshTimer();
        if (batch.items.length > 0) {
          const isPaginated = msg.hasCursor || msg.url.includes('%22cursor%22') || msg.url.includes('"cursor"');
          this.ingestNotifications(catIdx, batch.items, !isPaginated, true);
        } else {
          this.notifications.setLoading(catIdx, false);
          this.notifications.refreshing = false;
          this.notifications.loadingMore = false;
        }
      }
      return;
    }

    // 7. DM REST payloads
    if (msg.op === 'DmInboxInitial' || msg.op === 'DmInboxTimeline' ||
        msg.op === 'DmUserUpdates' || msg.op === 'DmConversation' || msg.op === 'DmSend') {
      this.handleChatApi(msg, false);
    }
  }

  private extractAccountFromApi(op: string, rawJson: string): void {
    try {
      const parsed = JSON.parse(rawJson) as Record<string, Object>;
      if (op === 'AccountSettings') {
        const sn = typeof parsed['screen_name'] === 'string' ? parsed['screen_name'] as string : '';
        if (sn) this.updateSignedInAccount(sn, '', '');
        return;
      }
      if (op === 'VerifyCredentials') {
        const uid = typeof parsed['id_str'] === 'string' ? parsed['id_str'] as string : '';
        const sn = typeof parsed['screen_name'] === 'string' ? parsed['screen_name'] as string : '';
        const nm = typeof parsed['name'] === 'string' ? parsed['name'] as string : '';
        const av = typeof parsed['profile_image_url_https'] === 'string' ?
          (parsed['profile_image_url_https'] as string).replace('_normal.', '_bigger.') : '';
        if (uid) this.sessionState.ownUserId = uid;
        if (sn || av) this.updateSignedInAccount(sn || this.sessionState.ownHandle, nm, av, uid);
        return;
      }
      const data = parsed['data'] as Record<string, Object> | undefined;
      const viewer = (data?.['viewer_v2'] || data?.['viewer']) as Record<string, Object> | undefined;
      const uRes = (viewer?.['user_results'] as Record<string, Object> | undefined)?.['result'] as Record<string, Object> | undefined;
      if (!uRes) return;
      const uid = typeof uRes['rest_id'] === 'string' ? uRes['rest_id'] as string : '';
      const core = uRes['core'] as Record<string, Object> | undefined;
      const legacy = uRes['legacy'] as Record<string, Object> | undefined;
      const avObj = uRes['avatar'] as Record<string, Object> | undefined;
      const sn = (typeof core?.['screen_name'] === 'string' ? core['screen_name'] as string : '') ||
        (typeof legacy?.['screen_name'] === 'string' ? legacy['screen_name'] as string : '');
      const nm = (typeof core?.['name'] === 'string' ? core['name'] as string : '') ||
        (typeof legacy?.['name'] === 'string' ? legacy['name'] as string : '');
      const rawAv = (typeof avObj?.['image_url'] === 'string' ? avObj['image_url'] as string : '') ||
        (typeof legacy?.['profile_image_url_https'] === 'string' ? legacy['profile_image_url_https'] as string : '');
      const av = rawAv ? rawAv.replace('_normal.', '_bigger.') : '';
      if (uid) this.sessionState.ownUserId = uid;
      if (sn || av) this.updateSignedInAccount(sn || this.sessionState.ownHandle, nm, av, uid);
    } catch (_) {}
  }

  private isNewerSnowflake(candidateId: string, baselineId: string): boolean {
    if (!candidateId || !baselineId) return false;
    if (candidateId.length !== baselineId.length) return candidateId.length > baselineId.length;
    return candidateId > baselineId;
  }

  private scheduleAutoContinue(action: () => void): void {
    if (this.autoContinueTimer >= 0) clearTimeout(this.autoContinueTimer);
    this.autoContinueTimer = setTimeout(() => {
      this.autoContinueTimer = -1;
      if (this.theme.foreground) action();
    }, 280);
  }

  private ingestHomePosts(
    tab: number,
    incoming: PostData[],
    isPagination: boolean = false,
    _fromDomFallback: boolean = false
  ): void {
    const existing = this.home.sources[tab].all();
    const recentLoadMore = Date.now() - this.lastHomeLoadMoreAt[tab] < 5000;
    const treatAsPagination = isPagination || recentLoadMore;

    // Never siphon paginated or load-more posts into the "New Posts" pill (fixes Tab 0 "For You" pagination stall!).
    if (!treatAsPagination && existing.length > 0 && this.homeScrolledDown[tab] &&
        !this.home.refreshing && tab === this.home.activeTab) {
      const topId = existing[0].id;
      const existingIds = new Set<string>(existing.map((p: PostData) => p.id));
      const freshTop: PostData[] = [];
      const tailItems: PostData[] = [];
      for (let i = 0; i < incoming.length; i++) {
        const p = incoming[i];
        if (!existingIds.has(p.id) && this.isNewerSnowflake(p.id, topId)) {
          freshTop.push(p);
        } else {
          tailItems.push(p);
        }
      }
      if (freshTop.length > 0 && tailItems.length === 0) {
        this.home.pendingNewPosts = mergeFeedLists(this.home.pendingNewPosts, freshTop, true, 60);
        this.home.newPostCount = this.home.pendingNewPosts.length;
        return;
      }
      if (freshTop.length > 0) {
        this.home.pendingNewPosts = mergeFeedLists(this.home.pendingNewPosts, freshTop, true, 60);
        this.home.newPostCount = this.home.pendingNewPosts.length;
        incoming = tailItems;
      }
    }

    const beforeLen = existing.length;
    const wasRefreshing = this.home.isRefreshing(tab);
    // Non-paginated batches while at top prepend cleanly WITHOUT wiping existing tweets.
    const prepend = !treatAsPagination && (wasRefreshing || !this.homeScrolledDown[tab]);
    let orderedIncoming = incoming;
    let brandNewCount = 0;
    if (wasRefreshing && !treatAsPagination && existing.length > 0) {
      const existingIds = new Set<string>(existing.map((p: PostData) => p.id));
      const brandNew: PostData[] = [];
      const seenAgain: PostData[] = [];
      for (let i = 0; i < incoming.length; i++) {
        const p = incoming[i];
        if (!existingIds.has(p.id)) brandNew.push(p);
        else seenAgain.push(p);
      }
      brandNewCount = brandNew.length;
      if (brandNew.length > 0 && seenAgain.length > 0) {
        // Surface genuinely unseen refresh posts right at the top instead of hiding them below already-read items!
        orderedIncoming = [...brandNew, ...seenAgain];
      }
    }
    const merged = mergeFeedLists(existing, orderedIncoming, prepend);
    const netAdded = merged.length - beforeLen;
    hilog.warn(0, TAG, 'HomeIngest tab=%{public}d src=%{public}s page=%{public}d pre=%{public}d in=%{public}d net=%{public}d total=%{public}d',
      tab, _fromDomFallback ? 'dom' : 'gql', treatAsPagination ? 1 : 0, prepend ? 1 : 0, incoming.length, netAdded, merged.length);
    this.postStates.syncPosts(merged);
    this.home.sources[tab].update(merged);
    if (tab === 0) this.home.count0 = merged.length;
    else this.home.count1 = merged.length;
    this.home.loading = false;
    this.home.errorText = '';
    this.cache.saveFeed(tab, merged);
    if (tab === this.home.activeTab) {
      this.prefetchVisibleHome(tab);
    }

    // If a PTR refresh overlapped heavily with already-seen posts (< 8 net-new), run ONE follow-up PTR pass
    // with the expanded seenTweetIds list so a single refresh reliably delivers a rich batch of fresh posts!
    if (wasRefreshing && !treatAsPagination && !_fromDomFallback && tab === this.home.activeTab && this.theme.foreground) {
      this.homeRefreshNewAccum[tab] += Math.max(netAdded, brandNewCount);
      if (this.homeRefreshNewAccum[tab] < 8 && !this.homeRefreshRetryUsed[tab]) {
        this.homeRefreshRetryUsed[tab] = true;
        this.scheduleAutoContinue(() => this.refreshHome(true));
        return;
      }
      this.home.setRefreshing(tab, false);
    } else if (wasRefreshing) {
      this.home.setRefreshing(tab, false);
    }

    // If a pagination pull overlapped heavily with cached posts (< 8 net-new), auto-continue up to 3 hops
    // so ONE user pull reliably delivers a generous batch instead of 0-4 tweets!
    if (treatAsPagination && incoming.length > 0 && netAdded < 8 && this.homeAutoContinueHops[tab] < 3 &&
        this.activeRouteKind === 'home' && tab === this.home.activeTab && this.theme.foreground) {
      this.homeAutoContinueHops[tab]++;
      this.scheduleAutoContinue(() => this.loadMoreHome(tab, true));
    } else {
      this.home.setLoadingMore(tab, false);
    }
  }

  private discoveryToProfile(d: DiscoveryRow): ProfileData | null {
    const rawPath = (d.path || '').replace(/^\/+/, '').split('/')[0] || '';
    const handle = rawPath.replace(/^@/, '').trim();
    if (!handle) return null;
    const p = new ProfileData();
    p.handle = handle;
    p.name = d.title || '@' + handle;
    p.bio = d.subtitle || '';
    p.avatar = d.avatar || '';
    p.verified = d.verified === true;
    p.followersPath = '/' + handle + '/followers';
    p.aboutPath = '/' + handle + '/about';
    p.editPath = '/settings/profile';
    return p;
  }

  private handleFallbackSnapshot(snap: Snapshot, epoch: number, isLoadMore: boolean = false, isFastProbe: boolean = false): void {
    if (epoch < this.accountSwitchMinHomeEpoch) return;
    if (snap.signedOut) {
      this.sessionState.signedIn = false;
      this.sessionState.needsLogin = true;
      this.home.loading = false;
      return;
    }
    if (snap.ownHandle) {
      this.updateSignedInAccount(snap.ownHandle, snap.ownName, snap.ownAvatar);
    }
    const snapPath = (snap.path || '').replace(/\/+$/, '').toLowerCase();

    if (this.activeRouteKind === 'detail' && this.detail.open && this.detail.focalId) {
      if (epoch < this.detailRequestEpoch) return;
      if (snapPath && !snapPath.includes('/status/' + this.detail.focalId.toLowerCase())) return;
      // Never let an empty in-flight fast/fallback DOM snapshot overwrite SQLite thread_cache with 0 replies!
      if (!snap.posts || snap.posts.length === 0) {
        if (!isFastProbe && (snap.empty || snap.pageError)) {
          this.clearDetailLoadTimer();
          this.detail.loading = false;
          this.detail.loadingMore = false;
        }
        return;
      }
      const prevFocal = this.currentThread?.focal || this.detail.focal;
      const thread = snapshotToThread(this.detail.focalId, snap, this.currentThread);
      if (snap.detailDiag || thread.roots.length === 0) {
        hilog.warn(0, TAG, 'DetailDOM id=%{public}s posts=%{public}d roots=%{public}d diag=%{public}s',
          this.detail.focalId, snap.posts.length, thread.roots.length, snap.detailDiag || 'none');
      }
      if (isFastProbe && thread.roots.length === 0 && !!snap.detailDiag) {
        return;
      }
      // Never downgrade a rich GraphQL focal (with videoSources / bodyLinks / createdAtMs) using a DOM fallback!
      if (prevFocal && !prevFocal.partial && prevFocal.id === this.detail.focalId &&
          (prevFocal.videoSources.length > 0 || prevFocal.createdAtMs > 0)) {
        if (thread.focal && thread.focal.translation && !prevFocal.translation) {
          prevFocal.translation = thread.focal.translation;
          prevFocal.translationLanguage = thread.focal.translationLanguage;
        }
        thread.focal = prevFocal;
      }
      if (thread.focal || thread.roots.length > 0 || thread.ancestors.length > 0) {
        this.applyThread(thread, true);
      }
      return;
    }
    if (this.activeRouteKind === 'profile' && this.profile.open) {
      if (epoch < this.profileRequestEpoch) return;
      const handleLower = this.profile.handle.toLowerCase();
      const tabLower = this.profile.activeTab.toLowerCase();
      const expectedPath = '/' + handleLower + (tabLower ? '/' + tabLower : '');
      const matchesExactRoute = snapPath === expectedPath ||
        (tabLower === 'media' && snapPath === expectedPath + '/grid');
      if (snapPath && !matchesExactRoute) {
        if (!isFastProbe && !this.profileFallbackRetried) {
          this.profileFallbackRetried = true;
          const targetPath = '/' + this.profile.handle + (this.profile.activeTab ? '/' + this.profile.activeTab : '');
          this.profileRequestEpoch = this.session.navigate(targetPath, true);
        }
        return;
      }
      const prof = legacyProfileToProfileData(snap.profile);
      if (prof && prof.handle.toLowerCase() === handleLower) {
        this.cacheAuthorProfile(prof);
        if (!this.profileHeaderHydratedFromApi) {
          this.profile.profile = mergeProfileData(this.profile.profile, prof);
          this.cache.saveProfile(this.profile.profile);
        }
      }
      const posts = snapshotToFeedPosts(snap);
      if (posts.length > 0) {
        const merged = mergeFeedLists(this.profile.rawPosts, posts, false);
        this.postStates.syncPosts(merged);
        this.profile.rawPosts = merged;
        this.refreshFilteredProfilePosts();
        this.putProfilePostsMem(this.profile.handle, this.profile.activeTab, merged);
        this.cache.saveProfilePosts(this.profile.handle, this.profile.activeTab, merged);
      }
      // On a 450ms fast Redux probe, NEVER abort an active SPA into a cold loadUrl reload and NEVER flash empty state!
      if (isFastProbe && posts.length === 0 && !snap.empty) {
        return;
      }
      if (!prof && posts.length === 0 && !snap.empty && !this.profileFallbackRetried && !isLoadMore) {
        this.profileFallbackRetried = true;
        const targetPath = '/' + this.profile.handle + (this.profile.activeTab ? '/' + this.profile.activeTab : '');
        this.profileRequestEpoch = this.session.navigate(targetPath, true);
        return;
      }
      this.clearProfileLoadTimer();
      this.profile.loading = false;
      this.profile.loadingMore = false;
      return;
    }
    if (this.activeRouteKind === 'search') {
      if (epoch < this.searchRequestEpoch) return;
      if (snapPath && !snapPath.startsWith('/search')) return;
      let gotAny = false;
      if (this.search.mode === 'people' && snap.discovery && snap.discovery.length > 0) {
        const existingUsers = this.search.usersSource.all();
        const seen = new Set<string>(existingUsers.map((u: ProfileData) => u.handle.toLowerCase()));
        const nextUsers = existingUsers.slice();
        for (let i = 0; i < snap.discovery.length; i++) {
          const section = snap.discovery[i];
          if (!section || section.kind !== 'people' || !section.rows) continue;
          for (let j = 0; j < section.rows.length; j++) {
            const u = this.discoveryToProfile(section.rows[j]);
            if (u) {
              this.cacheAuthorProfile(u);
              const k = u.handle.toLowerCase();
              if (!seen.has(k)) {
                seen.add(k);
                nextUsers.push(u);
              }
              gotAny = true;
            }
          }
        }
        if (nextUsers.length > existingUsers.length) {
          this.search.usersSource.update(nextUsers);
          this.search.userCount = nextUsers.length;
        }
      }
      const posts = snapshotToFeedPosts(snap);
      if (posts.length > 0) {
        gotAny = true;
        const merged = mergeFeedLists(this.search.postsSource.all(), posts, false);
        this.postStates.syncPosts(merged);
        this.search.postsSource.update(merged);
        this.search.postCount = merged.length;
      }
      if (isFastProbe && !gotAny && !snap.empty) {
        return;
      }
      this.clearSearchLoadTimer();
      this.search.loading = false;
      this.search.loadingMore = false;
      return;
    }
    if (this.activeRouteKind === 'notifications' || this.activeRouteKind === 'chat') {
      return;
    }
    if (this.awaitingAccountVerification) return;
    // Home fallback — validate snapPath is actually /home (never inject Detail/Profile posts into Home!)
    if (snapPath && snapPath !== '/home' && snapPath !== '') {
      this.home.loading = false;
      this.home.refreshing = false;
      this.home.loadingMore0 = false;
      this.home.loadingMore1 = false;
      return;
    }
    const posts = snapshotToFeedPosts(snap);
    if (posts.length > 0) {
      const tab = snap.homeTab === 0 ? 0 : (snap.homeTab === 1 ? 1 : this.home.activeTab);
      this.ingestHomePosts(tab, posts, isLoadMore, true);
    } else if (!isFastProbe) {
      this.home.loading = false;
      this.home.refreshing = false;
      this.home.loadingMore0 = false;
      this.home.loadingMore1 = false;
    }
  }

  private handleRouteChanged(path: string, _search: string): void {
    if (/^\/(?:i\/flow\/login|login)\b/.test(path)) {
      this.sessionState.needsLogin = true;
      this.sessionState.signedIn = false;
      this.home.loading = false;
      return;
    }
    if (this.activeRouteKind === 'home' && this.pendingHomeTabAfterLoad === 1 && pathsEquivalent(path, '/home')) {
      this.pendingHomeTabAfterLoad = -1;
      setTimeout(() => {
        if (this.activeRouteKind === 'home' && this.home.activeTab === 1 && this.theme.foreground) {
          this.session.selectHomeTab(1);
        }
      }, 280);
    }
  }

  private handleAuth(auth: AuthProbeResult): void {
    if (auth.signedOut) {
      this.awaitingAccountVerification = false;
      this.clearAccountVerifyTimer();
      this.deferredHomeTab = -1;
      this.deferredHomePosts = [];
      this.sessionState.signedIn = false;
      this.sessionState.needsLogin = true;
      this.home.loading = false;
      this.home.refreshing = false;
      return;
    }
    if (auth.signedIn) {
      this.sessionState.signedIn = true;
      this.sessionState.needsLogin = false;
    }
    // During post-switch account verification, require a confirmed non-empty handle (never fall back to
    // stale Account A handle or overwrite ownUserId before checking whether the account actually switched!).
    if (this.awaitingAccountVerification) {
      if (auth.handle) {
        this.updateSignedInAccount(auth.handle, auth.name, auth.avatar, auth.userId || '');
      }
      return;
    }
    if (auth.userId) {
      this.sessionState.ownUserId = auth.userId;
    }
    if (auth.handle || auth.avatar) {
      this.updateSignedInAccount(auth.handle || this.sessionState.ownHandle, auth.name, auth.avatar, auth.userId || '');
    }
  }

  private updateSignedInAccount(handle: string, name: string, avatar: string, userId: string = ''): void {
    const clean = (handle || '').trim();
    const hadPrevious = !!this.sessionState.ownHandle;
    const handleChanged = hadPrevious && !!clean &&
      this.sessionState.ownHandle.toLowerCase() !== clean.toLowerCase();
    const userIdChanged = !!this.sessionState.ownUserId && !!userId &&
      this.sessionState.ownUserId !== userId;
    const switchedAccount = handleChanged || userIdChanged;

    if (switchedAccount) {
      // Isolate Account A's timelines, notifications, DMs, and caches completely from Account B!
      this.resetAccountRuntimeState();
      this.sessionState.activeNavTab = 0;
      this.activeRouteKind = 'home';
    }

    if (userId) this.sessionState.ownUserId = userId;
    if (name) this.sessionState.ownName = name;
    if (avatar) this.sessionState.ownAvatar = avatar;
    this.sessionState.signedIn = true;
    this.sessionState.needsLogin = false;
    if (!clean) {
      if (this.awaitingAccountVerification) this.finishAccountVerification();
      return;
    }

    const changed = this.sessionState.ownHandle.toLowerCase() !== clean.toLowerCase();
    this.sessionState.ownHandle = clean;
    this.cache.setOwner(clean);
    this.legacyStore.setAccount(clean);
    if (changed) {
      this.cache.rememberAccountNow(
        clean,
        name || this.sessionState.ownName,
        avatar || this.sessionState.ownAvatar,
        userId || this.sessionState.ownUserId
      ).then(() => this.cache.loadAccounts()).then((list: CachedAccount[]) => {
        this.sessionState.accounts = list;
      }).catch(() => {});
    } else {
      this.cache.rememberAccount(
        clean,
        name || this.sessionState.ownName,
        avatar || this.sessionState.ownAvatar,
        userId || this.sessionState.ownUserId
      );
    }

    if (switchedAccount) {
      this.awaitingAccountVerification = false;
      this.clearAccountVerifyTimer();
      this.syncSessionForegroundStates();
      const targetHandle = clean.toLowerCase();
      this.accountSwitchMinHomeEpoch = this.session.loadHome(true);
      Promise.all([this.cache.loadFeed(0), this.cache.loadFeed(1)]).then((feeds: [PostData[], PostData[]]) => {
        if (this.sessionState.ownHandle.toLowerCase() !== targetHandle) return;
        if (feeds[0].length > 0 && this.home.count0 === 0) {
          this.postStates.syncPosts(feeds[0]);
          this.home.sources[0].update(feeds[0]);
          this.home.count0 = feeds[0].length;
          this.home.loading = false;
        }
        if (feeds[1].length > 0 && this.home.count1 === 0) {
          this.postStates.syncPosts(feeds[1]);
          this.home.sources[1].update(feeds[1]);
          this.home.count1 = feeds[1].length;
        }
      }).catch(() => {});
    } else if (this.awaitingAccountVerification) {
      this.finishAccountVerification();
    }
  }

  private handleNetworkError(detail: string): void {
    const msg = detail || '网络连接失败，请重试';
    QmartBugSdk.recordError(msg, 'AppController.network.' + this.activeRouteKind);
    if (this.activeRouteKind === 'detail') {
      this.clearDetailLoadTimer();
      this.detail.loading = false;
      this.detail.loadingMore = false;
      if (this.detail.open && this.detail.replyCount === 0) this.detail.errorText = msg;
      return;
    }
    if (this.activeRouteKind === 'profile') {
      this.clearProfileLoadTimer();
      this.profile.loading = false;
      this.profile.loadingMore = false;
      if (this.profile.postCount === 0) this.profile.errorText = msg;
      return;
    }
    if (this.activeRouteKind === 'search') {
      this.search.loading = false;
      this.search.loadingMore = false;
      if (this.search.postCount === 0 && this.search.userCount === 0) this.search.errorText = msg;
      return;
    }
    if (this.activeRouteKind === 'notifications') {
      const idx = this.notifications.categoryIndex;
      this.notifications.setLoading(idx, false);
      this.notifications.refreshing = false;
      this.notifications.loadingMore = false;
      if (this.notifications.countFor(idx) === 0) this.notifications.errorText = msg;
      return;
    }
    if (this.home.count0 === 0 && this.home.count1 === 0) {
      this.home.errorText = msg;
    }
    this.home.loading = false;
    this.home.refreshing = false;
    this.home.loadingMore0 = false;
    this.home.loadingMore1 = false;
  }

  private restoreUnderlyingRouteKind(syncWebView: boolean = true): void {
    const canSyncLocalWeb = syncWebView && !this.theme.bridgeActive;
    const topOverlay = this.overlayHistory.length > 0 ?
      this.overlayHistory[this.overlayHistory.length - 1] : '';
    const preferProfile = topOverlay === 'profile' && this.profile.open;
    if (!preferProfile && this.detail.open) {
      this.activeRouteKind = 'detail';
      this.theme.activeOverlay = 'detail';
      if (canSyncLocalWeb && this.detail.focalId) {
        const p = this.detail.focal ? this.detail.focal.statusPath() : ('/i/web/status/' + this.detail.focalId);
        if (!pathsEquivalent(this.session.path(), p)) this.detailRequestEpoch = this.session.navigate(p, false);
      }
      return;
    }
    if (this.profile.open) {
      this.activeRouteKind = 'profile';
      this.theme.activeOverlay = 'profile';
      if (canSyncLocalWeb && this.profile.handle) {
        const p = '/' + this.profile.handle + (this.profile.activeTab ? '/' + this.profile.activeTab : '');
        if (!pathsEquivalent(this.session.path(), p)) this.profileRequestEpoch = this.session.navigate(p, false);
      }
      return;
    }
    if (this.detail.open) {
      this.activeRouteKind = 'detail';
      this.theme.activeOverlay = 'detail';
      if (canSyncLocalWeb && this.detail.focalId) {
        const p = this.detail.focal ? this.detail.focal.statusPath() : ('/i/web/status/' + this.detail.focalId);
        if (!pathsEquivalent(this.session.path(), p)) this.detailRequestEpoch = this.session.navigate(p, false);
      }
      return;
    }
    this.theme.activeOverlay = 'none';
    if (this.sessionState.activeNavTab === 0) {
      this.activeRouteKind = 'home';
      if (canSyncLocalWeb && !pathsEquivalent(this.session.path(), '/home')) {
        this.pendingHomeTabAfterLoad = this.home.activeTab === 1 ? 1 : -1;
        this.session.loadHome(false);
      }
    } else if (this.sessionState.activeNavTab === 1) {
      this.activeRouteKind = 'search';
      if (canSyncLocalWeb && this.lastSearchPath && !pathsEquivalent(this.session.path(), this.lastSearchPath)) {
        this.searchRequestEpoch = this.session.navigate(this.lastSearchPath, false);
      }
    } else if (this.sessionState.activeNavTab === 2) {
      this.activeRouteKind = 'notifications';
      const p = this.notifications.categoryPath();
      if (canSyncLocalWeb && !pathsEquivalent(this.session.path(), p)) {
        this.notifRequestEpoch = this.session.navigate(p, false);
      }
    } else {
      this.activeRouteKind = 'chat';
    }
  }

  private bumpCount(raw: string, delta: number): string {
    const trimmed = (raw || '').trim();
    if (!trimmed) return delta > 0 ? '1' : '';
    if (/^\d+$/.test(trimmed)) {
      const next = Math.max(0, Number(trimmed) + delta);
      return next > 0 ? next.toString() : '';
    }
    return trimmed;
  }
}
