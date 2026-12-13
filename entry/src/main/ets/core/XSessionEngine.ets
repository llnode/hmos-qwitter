import { common } from '@kit.AbilityKit';
import { webview } from '@kit.ArkWeb';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { util } from '@kit.ArkTS';
import { configureXWeb, decodeSnapshot, Snapshot, X_ORIGIN } from '../web/XPage';
import { decodeInbox, InboxPage } from '../web/InboxPage';
import { xLanguage } from '../i18n/LanguageSettings';

const TAG = 'QyxSessionV2';

// Non-content metadata ops that should NOT suppress DOM fallback for primary page content
// (e.g. UserByScreenName supplies profile header metadata, NOT the user's tweets!).
const METADATA_ONLY_OPS = new Set<string>([
  'Viewer',
  'ViewerV2',
  'VerifyCredentials',
  'AccountSettings',
  'DmUserUpdates',
  'UserByScreenName',
  'UserByRestId',
  'ProfileSpotlightsQuery',
  'TweetResultByRestId',
  'fetchNotificationBadgeCountsQuery'
]);

function supportedXOrigin(urlStr: string): string {
  const m = /^(https:\/\/(?:x\.com|www\.x\.com|mobile\.x\.com|chat\.x\.com|twitter\.com|www\.twitter\.com|mobile\.twitter\.com))(?:\/|\?|#|$)/i
    .exec(urlStr || '');
  return m ? m[1] : '';
}

function sameRouteFamily(a: string, b: string): boolean {
  const norm = (p: string): string => (p || '').split('?')[0].replace(/\/+$/, '').toLowerCase() || '/';
  const na = norm(a);
  const nb = norm(b);
  if (na === nb) return true;
  const isNotif = (p: string): boolean => p === '/notifications' || p.startsWith('/notifications/');
  if (isNotif(na) && isNotif(nb)) return true;
  const isChat = (p: string): boolean => p === '/messages' || p.startsWith('/messages/') || p === '/i/chat' || p.startsWith('/i/chat/');
  if (isChat(na) && isChat(nb)) return true;
  return false;
}

export interface GqlMessage {
  op: string;
  url: string;
  pagePath: string;
  pageSearch: string;
  hasCursor: boolean;
  ts: number;
  body: string;
}

export interface AuthProbeResult {
  path: string;
  search: string;
  signedIn: boolean;
  signedOut: boolean;
  userId?: string;
  handle: string;
  name: string;
  avatar: string;
}

interface PortEnvelope {
  kind?: string;
  op?: string;
  url?: string;
  pagePath?: string;
  pageSearch?: string;
  hasCursor?: boolean;
  epoch?: number;
  ts?: number;
  body?: string;
  path?: string;
  search?: string;
  reqId?: string;
  status?: string;
}

interface PendingInteract {
  resolve: (status: string) => void;
  timer: number;
}

export interface SessionEngineCallbacks {
  onGql: (msg: GqlMessage, epoch: number) => void;
  onFallbackSnapshot: (snapshot: Snapshot, epoch: number, isLoadMore: boolean, isFastProbe?: boolean) => void;
  onRouteChanged: (path: string, search: string) => void;
  onAuthChecked: (auth: AuthProbeResult) => void;
  onNetworkError: (detail: string) => void;
  onPageLoaded?: (url: string) => void;
  onHomeTabNeedsHome?: (tabIndex: number) => void;
  onXChatSync?: (op: string) => void;
}

/**
 * Single resident ArkWeb session controller with:
 * - Static shared rawfile scripts & memoized ScriptItem[] (zero duplicate file reads / per-build allocs)
 * - Request-time epoch tagging preventing stale GraphQL payloads from poisoning newer routes
 * - 3-tier SPA navigation with 450ms Redux-cache fast probe & cached document read-page compiler
 * - Automatic idle WebView parking (`onInactive()`) guarded against mid-load & pagination activity
 */
export class XSessionEngine {
  // Shared rawfile scripts across Home / Chat / VideoFeed instances (loaded once per process).
  private static sharedHookScript: string = '';
  private static sharedFallbackScript: string = '';
  private static sharedInboxScript: string = '';
  private static sharedComposerScript: string = '';
  private static sharedDocStartScripts: ScriptItem[] = [];
  private static scriptsLoaded: boolean = false;
  private static lastCookieSaveAt: number = 0;

  static saveCookiesThrottled(force: boolean = false): void {
    const now = Date.now();
    if (!force && now - XSessionEngine.lastCookieSaveAt < 10000) return;
    XSessionEngine.lastCookieSaveAt = now;
    webview.WebCookieManager.saveCookieAsync().catch(() => {});
  }

  static composerScript(): string {
    return XSessionEngine.sharedComposerScript;
  }

  controller: webview.WebviewController = new webview.WebviewController();
  private port?: webview.WebMessagePort;
  private attached: boolean = false;
  private ready: boolean = false;
  private portConnectedForDoc: boolean = false;
  private portAckedForDoc: boolean = false;
  private portConnectInFlight: boolean = false;
  private portConnectGeneration: number = 0;
  private portRetryTimer: number = -1;
  private pageLoadedNotifiedForDoc: boolean = false;
  private readPageCachedForDoc: boolean = false;
  private currentPath: string = '';
  private pendingPath: string = '';
  private pendingAbsoluteUrl: string = '';
  private pendingForceReload: boolean = false;
  private routeEpoch: number = 0;
  private gotGqlForEpoch: boolean = false;
  private gqlCountForEpoch: number = 0;
  private loadMoreInFlight: boolean = false;
  private fallbackTimer: number = -1;
  private fastProbeTimer: number = -1;
  private homeTabRetryTimer: number = -1;
  private loadMoreFallbackTimer: number = -1;
  private homeRefreshFallbackTimer: number = -1;
  private videoAdvanceFallbackTimer: number = -1;
  private idleParkTimer: number = -1;
  private idleParkEnabled: boolean = false;
  private parked: boolean = false;
  private lastScrollAt: number = 0;
  private lastVideoAdvanceAt: number = 0;
  private foreground: boolean = true;
  private lastOrigin: string = X_ORIGIN;
  private interactSeq: number = 0;
  private homeRefreshReqSeq: number = 0;
  private activeHomeRefreshReqId: string = '';
  private pendingInteracts: Map<string, PendingInteract> = new Map();
  private callbacks?: SessionEngineCallbacks;

  setIdleParkEnabled(enabled: boolean): void {
    this.idleParkEnabled = enabled;
    if (!enabled) {
      this.clearIdleParkTimer();
      this.ensureActive();
    }
  }

  async init(context: common.UIAbilityContext, callbacks: SessionEngineCallbacks): Promise<void> {
    this.callbacks = callbacks;
    if (XSessionEngine.scriptsLoaded) return;
    const decoder = util.TextDecoder.create('utf-8');
    try {
      const hookBytes = await context.resourceManager.getRawFileContent('x-net-hook.js');
      XSessionEngine.sharedHookScript = decoder.decodeToString(hookBytes);
      XSessionEngine.sharedDocStartScripts = XSessionEngine.sharedHookScript ? [{
        script: XSessionEngine.sharedHookScript,
        scriptRules: [X_ORIGIN, 'https://www.x.com', 'https://mobile.x.com', 'https://chat.x.com', 'https://twitter.com']
      }] : [];
    } catch (err) {
      hilog.error(0, TAG, 'Failed to load x-net-hook.js: %{public}s', String(err));
    }
    try {
      const readBytes = await context.resourceManager.getRawFileContent('read-page.js');
      XSessionEngine.sharedFallbackScript = decoder.decodeToString(readBytes);
    } catch (err) {
      hilog.warn(0, TAG, 'Failed to load fallback read-page.js: %{public}s', String(err));
    }
    try {
      const inboxBytes = await context.resourceManager.getRawFileContent('read-inbox.js');
      XSessionEngine.sharedInboxScript = decoder.decodeToString(inboxBytes);
    } catch (err) {
      hilog.warn(0, TAG, 'Failed to load read-inbox.js: %{public}s', String(err));
    }
    try {
      const composerBytes = await context.resourceManager.getRawFileContent('write-composer.js');
      XSessionEngine.sharedComposerScript = decoder.decodeToString(composerBytes);
    } catch (err) {
      hilog.warn(0, TAG, 'Failed to load write-composer.js: %{public}s', String(err));
    }
    XSessionEngine.scriptsLoaded = true;
  }

  getDocumentStartScripts(): ScriptItem[] {
    return XSessionEngine.sharedDocStartScripts;
  }

  epoch(): number {
    return this.routeEpoch;
  }

  path(): string {
    return this.currentPath;
  }

  isAttached(): boolean {
    return this.attached;
  }

  isReady(): boolean {
    return this.attached && this.ready;
  }

  private clearPortRetryTimer(): void {
    if (this.portRetryTimer >= 0) {
      clearTimeout(this.portRetryTimer);
      this.portRetryTimer = -1;
    }
  }

  private schedulePortRetryIfUnacked(origin: string, gen: number): void {
    if (this.portAckedForDoc || this.portRetryTimer >= 0) return;
    this.portRetryTimer = setTimeout(() => {
      this.portRetryTimer = -1;
      if (!this.attached || gen !== this.portConnectGeneration || this.portAckedForDoc || this.portConnectInFlight) return;
      this.portConnectedForDoc = true;
      this.injectAndConnectPort(origin, gen);
    }, 650);
  }

  private loadUrlWithLocale(url: string): void {
    // Synchronously mark document not-ready before async onPageBegin so queued navigations never SPA-push onto a dying doc.
    this.ready = false;
    this.portConnectedForDoc = false;
    this.portAckedForDoc = false;
    this.portConnectInFlight = false;
    this.portConnectGeneration++;
    this.clearPortRetryTimer();
    this.pageLoadedNotifiedForDoc = false;
    this.readPageCachedForDoc = false;
    const locale = AppStorage.get<string>('qyxLocale') || 'zh-Hans';
    const headers: Array<webview.WebHeader> = [
      { headerKey: 'Accept-Language', headerValue: xLanguage(locale) }
    ];
    try {
      this.controller.loadUrl(url, headers);
    } catch (_) {
      this.controller.loadUrl(url);
    }
  }

  private pushEpochToWeb(epoch: number): void {
    if (!this.attached) return;
    this.controller.runJavaScript(
      'window.__qyxV2 && window.__qyxV2.setEpoch ? window.__qyxV2.setEpoch(' + epoch.toString() + ') : ""'
    ).catch(() => {});
  }

  onControllerAttached(): void {
    this.attached = true;
    this.parked = false;
    configureXWeb(this.controller, true, false);
    if (!this.foreground) {
      try {
        this.controller.pauseAllMedia();
        this.controller.onInactive();
      } catch (_) {}
      return;
    }
    if (this.pendingAbsoluteUrl) {
      const targetUrl = this.pendingAbsoluteUrl;
      this.pendingAbsoluteUrl = '';
      this.pendingPath = '';
      this.pendingForceReload = false;
      this.currentPath = '';
      try {
        this.loadUrlWithLocale(targetUrl);
      } catch (err) {
        hilog.warn(0, TAG, 'pending loadAbsoluteUrl failed: %{public}s', String(err));
      }
      return;
    }
    if (this.pendingPath) {
      const target = this.pendingPath;
      const reload = this.pendingForceReload;
      this.pendingPath = '';
      this.pendingForceReload = false;
      this.navigate(target, reload);
    }
  }

  onPageBegin(urlStr: string): void {
    this.ready = false;
    this.portConnectedForDoc = false;
    this.portAckedForDoc = false;
    this.portConnectInFlight = false;
    this.portConnectGeneration++;
    this.clearPortRetryTimer();
    this.pageLoadedNotifiedForDoc = false;
    this.readPageCachedForDoc = false;
    this.loadMoreInFlight = false;
    this.clearActionTimers();
    this.clearIdleParkTimer();
    this.rejectAllPendingInteracts('navigated');
    this.closePort();
    const origin = supportedXOrigin(urlStr);
    if (origin) {
      this.lastOrigin = origin;
      const slash = urlStr.indexOf('/', origin.length);
      this.currentPath = slash >= 0 ? urlStr.slice(slash) : '/';
    }
  }

  onPageVisible(urlStr: string): void {
    const origin = supportedXOrigin(urlStr);
    if (!origin) return;
    this.lastOrigin = origin;
    const slash = urlStr.indexOf('/', origin.length);
    this.currentPath = slash >= 0 ? urlStr.slice(slash) : '/';
    this.ready = true;
    const gen = this.portConnectGeneration;
    if (!this.portConnectedForDoc && !this.portConnectInFlight) {
      this.portConnectedForDoc = true;
      this.injectAndConnectPort(origin, gen);
    } else if (!this.portAckedForDoc) {
      this.schedulePortRetryIfUnacked(origin, gen);
    } else {
      this.pushEpochToWeb(this.routeEpoch);
    }
    if (!origin.includes('chat.x.com') && !this.gotGqlForEpoch && this.fallbackTimer < 0) {
      this.scheduleFallbackOnce(this.routeEpoch, 1750);
    }
    if (!this.pageLoadedNotifiedForDoc) {
      this.pageLoadedNotifiedForDoc = true;
      this.callbacks?.onPageLoaded?.(urlStr);
    }
  }

  onProgressChange(progress: number): void {
    // Pre-attach MessagePort once per document; never clobber an in-flight/flushing port from onPageVisible/onPageEnd.
    if (!this.attached || !this.foreground || progress < 25 || this.portConnectedForDoc || this.portConnectInFlight) return;
    let urlStr = '';
    try {
      urlStr = this.controller.getUrl();
    } catch (_) {
      return;
    }
    const origin = supportedXOrigin(urlStr);
    if (!origin) return;
    this.lastOrigin = origin;
    this.portConnectedForDoc = true;
    this.injectAndConnectPort(origin, this.portConnectGeneration);
  }

  onPageEnd(urlStr: string): void {
    const origin = supportedXOrigin(urlStr);
    if (!origin) return;
    this.lastOrigin = origin;
    const slash = urlStr.indexOf('/', origin.length);
    this.currentPath = slash >= 0 ? urlStr.slice(slash) : '/';
    this.ready = true;
    const gen = this.portConnectGeneration;
    if (!this.portConnectedForDoc && !this.portConnectInFlight) {
      this.portConnectedForDoc = true;
      this.injectAndConnectPort(origin, gen);
    } else if (!this.portAckedForDoc) {
      this.schedulePortRetryIfUnacked(origin, gen);
    } else {
      this.pushEpochToWeb(this.routeEpoch);
    }
    if (!origin.includes('chat.x.com')) {
      this.checkAuth();
      if (!this.gotGqlForEpoch && this.fallbackTimer < 0) {
        this.scheduleFallbackOnce(this.routeEpoch, 1500);
      }
    }
    if (!this.pageLoadedNotifiedForDoc) {
      this.pageLoadedNotifiedForDoc = true;
      this.callbacks?.onPageLoaded?.(urlStr);
    }
    XSessionEngine.saveCookiesThrottled(false);
    this.scheduleIdlePark(4500);
  }

  loadAbsoluteUrl(fullUrl: string, enableFallback: boolean = false): number {
    this.routeEpoch++;
    const epoch = this.routeEpoch;
    this.gotGqlForEpoch = !enableFallback;
    this.gqlCountForEpoch = 0;
    this.loadMoreInFlight = false;
    this.clearActionTimers();
    if (!this.attached) {
      this.pendingAbsoluteUrl = fullUrl;
      this.pendingPath = '';
      return epoch;
    }
    this.ensureActive();
    this.currentPath = '';
    try {
      this.loadUrlWithLocale(fullUrl);
    } catch (err) {
      hilog.warn(0, TAG, 'loadAbsoluteUrl failed: %{public}s', String(err));
    }
    return epoch;
  }

  advanceVideoFeed(withFallbackRead: boolean = false): void {
    if (!this.attached || !this.ready || !this.foreground) return;
    this.ensureActive();
    const now = Date.now();
    if (now - this.lastVideoAdvanceAt < 350) return;
    this.lastVideoAdvanceAt = now;
    const epoch = this.routeEpoch;
    const beforeGqlCount = this.gqlCountForEpoch;
    this.controller.runJavaScript(
      'window.__qyxV2 && window.__qyxV2.advanceVideoFeed ? window.__qyxV2.advanceVideoFeed() : "missing"'
    ).catch(() => {});
    if (withFallbackRead) {
      if (this.videoAdvanceFallbackTimer >= 0) clearTimeout(this.videoAdvanceFallbackTimer);
      this.videoAdvanceFallbackTimer = setTimeout(() => {
        this.videoAdvanceFallbackTimer = -1;
        if (this.foreground && epoch === this.routeEpoch && this.gqlCountForEpoch === beforeGqlCount) {
          this.runFallbackReadOnce(epoch, true);
        }
      }, 1100);
    }
  }

  detach(): void {
    this.routeEpoch++;
    this.clearActionTimers();
    this.clearIdleParkTimer();
    this.rejectAllPendingInteracts('detached');
    this.closePort();
    if (this.attached) {
      try {
        this.controller.pauseAllMedia();
        this.controller.onInactive();
        this.controller.loadUrl('about:blank');
      } catch (_) {}
    }
    this.attached = false;
    this.ready = false;
    this.portConnectedForDoc = false;
    this.portAckedForDoc = false;
    this.portConnectInFlight = false;
    this.portConnectGeneration++;
    this.clearPortRetryTimer();
    this.pageLoadedNotifiedForDoc = false;
    this.readPageCachedForDoc = false;
    this.loadMoreInFlight = false;
    this.parked = false;
    // Always restore foreground=true on detach so a subsequent mount (e.g. Video #2 or Chat #2) is never stuck false!
    this.foreground = true;
    this.currentPath = '';
    this.pendingPath = '';
    this.pendingAbsoluteUrl = '';
    this.pendingForceReload = false;
    this.gotGqlForEpoch = false;
    this.gqlCountForEpoch = 0;
    this.controller = new webview.WebviewController();
  }

  async readInbox(notificationCategory: string = '', openKey: string = ''): Promise<InboxPage | null> {
    if (!this.attached || !this.ready || !XSessionEngine.sharedInboxScript || !this.foreground) return null;
    this.ensureActive();
    const prefix = notificationCategory ?
      'var qyxNotificationCategory = ' + JSON.stringify(notificationCategory) + '; var qyxInboxOpenKey = undefined;\n' :
      openKey ?
        'var qyxNotificationCategory = undefined; var qyxInboxOpenKey = ' + JSON.stringify(openKey) + ';\n' :
        'var qyxNotificationCategory = undefined; var qyxInboxOpenKey = undefined;\n';
    try {
      const raw = await this.controller.runJavaScript(
        'JSON.stringify((() => { ' + prefix + ' return ' + XSessionEngine.sharedInboxScript + '; })())'
      );
      const unwrapped = this.unquote(raw);
      if (!unwrapped || unwrapped === 'null' || unwrapped[0] !== '{') return null;
      return decodeInbox(JSON.parse(unwrapped) as InboxPage);
    } catch (err) {
      hilog.warn(0, TAG, 'readInbox failed: %{public}s', String(err));
      return null;
    } finally {
      this.scheduleIdlePark(3500);
    }
  }

  // Evaluates live open conversation via read-inbox.js atomically inside the same JS call so
  // write-composer.js's target conversation guard can NEVER be bypassed by a stale caller-passed ID!
  async runChatComposer(requestJson: string): Promise<string> {
    if (!this.attached || !this.ready || !XSessionEngine.sharedComposerScript ||
        !XSessionEngine.sharedInboxScript || !this.foreground) {
      return 'unavailable';
    }
    this.ensureActive();
    try {
      const script = '(() => { ' +
        'var qyxNotificationCategory = undefined; var qyxInboxOpenKey = undefined; ' +
        'var __liveInbox = (() => { return ' + XSessionEngine.sharedInboxScript + '; })(); ' +
        'var qyxComposeConversation = (__liveInbox && !__liveInbox.locked && typeof __liveInbox.conversation === "string") ? __liveInbox.conversation : ""; ' +
        'var qyxComposeRequest = ' + requestJson + '; ' +
        'return ' + XSessionEngine.sharedComposerScript + '; })()';
      const raw = await this.controller.runJavaScript(script);
      return this.unquote(raw) || 'unavailable';
    } catch (err) {
      hilog.warn(0, TAG, 'runChatComposer failed: %{public}s', String(err));
      return 'error';
    }
  }

  onErrorReceive(description: string, isMainFrame: boolean, errorCode: number = 0): void {
    if (!isMainFrame) return;
    if (errorCode === -3 || /ERR_ABORTED/i.test(description || '')) return;
    this.callbacks?.onNetworkError(description);
  }

  setForeground(active: boolean): void {
    this.foreground = active;
    if (!this.attached) return;
    try {
      if (active) {
        this.parked = false;
        this.controller.onActive();
        this.scheduleIdlePark(4000);
      } else {
        this.loadMoreInFlight = false;
        this.clearActionTimers();
        this.clearIdleParkTimer();
        this.parked = true;
        this.controller.pauseAllMedia();
        this.controller.onInactive();
      }
    } catch (_) {}
  }

  parkNow(): void {
    this.clearIdleParkTimer();
    if (!this.attached || this.parked) return;
    this.parked = true;
    try {
      this.controller.pauseAllMedia();
      this.controller.onInactive();
    } catch (_) {}
  }

  ensureActive(): void {
    this.clearIdleParkTimer();
    if (!this.attached || !this.foreground) return;
    if (this.parked) {
      this.parked = false;
      try {
        this.controller.onActive();
      } catch (_) {}
    }
  }

  loadHome(forceReload: boolean = false): number {
    return this.navigate('/home', forceReload);
  }

  /**
   * Smart Home PTR refresh: sends live GraphQL pull-to-refresh (`requestContext: "ptr"`, `count: 40`,
   * `seenTweetIds`) inside the active session without wiping SPA state; automatically falls back to
   * full `/home` reload only if direct PTR & SPA trigger cannot deliver fresh data.
   */
  refreshHomeSmart(tabIndex: number, seenIds: string[]): number {
    if (!this.attached || !this.ready || !this.foreground) {
      return this.loadHome(true);
    }
    this.ensureActive();
    this.routeEpoch++;
    const epoch = this.routeEpoch;
    this.gotGqlForEpoch = false;
    this.gqlCountForEpoch = 0;
    this.loadMoreInFlight = false;
    this.clearActionTimers();
    const reqId = 'hr' + (++this.homeRefreshReqSeq).toString();
    this.activeHomeRefreshReqId = reqId;
    const armFallback = (delayMs: number): void => {
      if (this.homeRefreshFallbackTimer >= 0) clearTimeout(this.homeRefreshFallbackTimer);
      this.homeRefreshFallbackTimer = setTimeout(() => {
        this.homeRefreshFallbackTimer = -1;
        if (this.foreground && epoch === this.routeEpoch && !this.gotGqlForEpoch) {
          this.activeHomeRefreshReqId = '';
          this.loadHome(true);
        }
      }, delayMs);
    };
    armFallback(3200);
    const seenArg = JSON.stringify(seenIds.slice(0, 100));
    this.controller.runJavaScript(
      'window.__qyxV2 && window.__qyxV2.refreshHomeFeed ? window.__qyxV2.refreshHomeFeed(' +
        JSON.stringify(reqId) + ',' + tabIndex.toString() + ',' + seenArg + ',' + epoch.toString() + ') : "missing"'
    ).then((raw: string) => {
      if (epoch !== this.routeEpoch || this.gotGqlForEpoch) return;
      const mode = this.unquote(raw);
      if (mode === 'missing' || mode === 'need-reload') {
        this.activeHomeRefreshReqId = '';
        this.clearHomeRefreshFallbackTimer();
        this.loadHome(true);
      } else if (mode === 'spa-triggered') {
        armFallback(2200);
      }
    }).catch(() => {
      if (epoch === this.routeEpoch && !this.gotGqlForEpoch) {
        this.activeHomeRefreshReqId = '';
        this.clearHomeRefreshFallbackTimer();
        this.loadHome(true);
      }
    });
    return epoch;
  }

  navigate(targetPath: string, forceReload: boolean = false): number {
    const clean = targetPath.startsWith('/') ? targetPath : '/' + targetPath;
    this.routeEpoch++;
    const epoch = this.routeEpoch;
    this.gotGqlForEpoch = false;
    this.gqlCountForEpoch = 0;
    this.loadMoreInFlight = false;
    this.clearActionTimers();

    if (!this.attached) {
      this.currentPath = clean;
      this.pendingPath = clean;
      this.pendingForceReload = forceReload;
      return epoch;
    }

    this.ensureActive();

    if (forceReload || !this.ready || !this.currentPath) {
      this.currentPath = clean;
      try {
        this.loadUrlWithLocale(X_ORIGIN + clean);
      } catch (err) {
        hilog.warn(0, TAG, 'loadUrl failed: %{public}s', String(err));
      }
      return epoch;
    }

    this.currentPath = clean;
    this.controller.runJavaScript(
      'window.__qyxV2 ? window.__qyxV2.navigate(' + JSON.stringify(clean) + ',' + epoch.toString() + ') : "missing"'
    ).then((raw: string) => {
      if (epoch !== this.routeEpoch) return;
      const mode = this.unquote(raw);
      if (mode === 'need-load' || mode === 'failed' || mode === 'missing' || mode === 'invalid') {
        try {
          this.loadUrlWithLocale(X_ORIGIN + clean);
        } catch (_) {}
      } else if (mode === 'same') {
        this.scheduleFallbackOnce(epoch, 280);
      } else {
        // SPA transition succeeded (<10ms): probe Redux-cached render quickly at 450ms if X fired no network fetch,
        // while keeping a 1700ms fallback safety net if X did issue a slow network request.
        this.scheduleFastReduxProbe(epoch, 450);
        this.scheduleFallbackOnce(epoch, 1700);
      }
    }).catch(() => {
      if (epoch !== this.routeEpoch) return;
      try {
        this.loadUrlWithLocale(X_ORIGIN + clean);
      } catch (_) {}
    });
    return epoch;
  }

  selectHomeTab(index: number, retryAttempt: number = 0): void {
    if (!this.attached || !this.ready || !this.foreground) return;
    this.ensureActive();
    if (retryAttempt === 0) {
      this.routeEpoch++;
      this.gotGqlForEpoch = false;
      this.gqlCountForEpoch = 0;
      this.loadMoreInFlight = false;
      this.clearActionTimers();
    }
    const epoch = this.routeEpoch;
    this.controller.runJavaScript(
      'window.__qyxV2 ? window.__qyxV2.selectHomeTab(' + index.toString() + ',' + epoch.toString() + ') : "missing"'
    ).then((raw: string) => {
      if (epoch !== this.routeEpoch) return;
      const res = this.unquote(raw);
      if (res === 'not-home') {
        this.callbacks?.onHomeTabNeedsHome?.(index);
        this.navigate('/home', false);
        return;
      }
      if (res === 'missing' && retryAttempt < 6) {
        if (this.homeTabRetryTimer >= 0) clearTimeout(this.homeTabRetryTimer);
        this.homeTabRetryTimer = setTimeout(() => {
          this.homeTabRetryTimer = -1;
          if (epoch === this.routeEpoch && this.foreground) {
            this.selectHomeTab(index, retryAttempt + 1);
          }
        }, 400);
        return;
      }
      if (res === 'already' || res === 'missing') {
        this.scheduleFallbackOnce(epoch, 450);
      } else {
        this.scheduleFastReduxProbe(epoch, 450);
        this.scheduleFallbackOnce(epoch, 1500);
      }
    }).catch(() => {});
  }

  loadMore(isDetail: boolean = false, bypassThrottle: boolean = false): boolean {
    if (!this.attached || !this.ready || !this.foreground) return false;
    const wasParked = this.parked;
    this.ensureActive();
    const now = Date.now();
    if (!bypassThrottle && now - this.lastScrollAt < 500) return false;
    this.lastScrollAt = now;
    this.loadMoreInFlight = true;
    const epoch = this.routeEpoch;
    const beforeGqlCount = this.gqlCountForEpoch;
    const runPump = (): void => {
      if (!this.attached || !this.ready || !this.foreground || epoch !== this.routeEpoch) return;
      this.controller.runJavaScript(
        'window.__qyxV2 ? window.__qyxV2.scrollNext(' + (isDetail ? 'true' : 'false') + ',' + epoch.toString() + ') : "missing"'
      ).then((raw: string) => {
        hilog.warn(0, TAG, 'scrollNext res=%{public}s ep=%{public}d path=%{public}s', this.unquote(raw), epoch, this.currentPath);
      }).catch(() => {});
    };
    if (wasParked) {
      // Give Chromium a brief frame to resume compositor & IntersectionObserver after onActive().
      setTimeout(runPump, 80);
    } else {
      runPump();
    }
    if (this.loadMoreFallbackTimer >= 0) clearTimeout(this.loadMoreFallbackTimer);
    this.scheduleLoadMoreFallbackCheck(epoch, beforeGqlCount, 2200, 0);
    return true;
  }

  private scheduleLoadMoreFallbackCheck(epoch: number, beforeGqlCount: number, delayMs: number, deferCount: number): void {
    if (this.loadMoreFallbackTimer >= 0) clearTimeout(this.loadMoreFallbackTimer);
    this.loadMoreFallbackTimer = setTimeout(() => {
      this.loadMoreFallbackTimer = -1;
      if (!this.foreground || epoch !== this.routeEpoch || this.gqlCountForEpoch !== beforeGqlCount) {
        this.loadMoreInFlight = false;
        this.scheduleIdlePark(3500);
        return;
      }
      if (deferCount < 2 && this.attached && this.ready) {
        this.controller.runJavaScript(
          'window.__qyxV2 && window.__qyxV2.hasInFlightRequests ? window.__qyxV2.hasInFlightRequests() : "0"'
        ).then((raw: string) => {
          if (!this.foreground || epoch !== this.routeEpoch || this.gqlCountForEpoch !== beforeGqlCount) {
            this.loadMoreInFlight = false;
            return;
          }
          if (this.unquote(raw) === '1') {
            // Cursor fetch is still actively in flight over network — defer DOM fallback instead of aborting early!
            this.scheduleLoadMoreFallbackCheck(epoch, beforeGqlCount, 1200, deferCount + 1);
            return;
          }
          this.loadMoreInFlight = false;
          this.runFallbackReadOnce(epoch, true, false);
          this.scheduleIdlePark(3500);
        }).catch(() => {
          this.loadMoreInFlight = false;
          this.runFallbackReadOnce(epoch, true, false);
          this.scheduleIdlePark(3500);
        });
        return;
      }
      this.loadMoreInFlight = false;
      this.runFallbackReadOnce(epoch, true, false);
      this.scheduleIdlePark(3500);
    }, delayMs);
  }

  scrollTop(): void {
    if (!this.attached || !this.ready || !this.foreground) return;
    this.ensureActive();
    this.controller.runJavaScript('window.__qyxV2 && window.__qyxV2.scrollTop()').catch(() => {});
    this.scheduleIdlePark(3000);
  }

  async scrollChatOlder(): Promise<string> {
    if (!this.attached || !this.ready || !this.foreground) return '';
    this.ensureActive();
    try {
      const raw = await this.controller.runJavaScript(
        'window.__qyxV2 && window.__qyxV2.scrollChatOlder ? window.__qyxV2.scrollChatOlder() : ""'
      );
      return this.unquote(raw);
    } catch (_) {
      return '';
    }
  }

  async scrollChatBottom(): Promise<void> {
    if (!this.attached || !this.ready || !this.foreground) return;
    this.ensureActive();
    try {
      await this.controller.runJavaScript(
        'window.__qyxV2 && window.__qyxV2.scrollChatBottom ? window.__qyxV2.scrollChatBottom() : ""'
      );
    } catch (_) {}
  }

  interact(postId: string, kind: 'like' | 'repost' | 'bookmark', desired: boolean): Promise<string> {
    if (!this.attached || !this.ready) return Promise.resolve('unavailable');
    this.ensureActive();
    const reqId = 'i' + (++this.interactSeq).toString();
    return new Promise<string>((resolve) => {
      const timer = setTimeout(() => {
        this.pendingInteracts.delete(reqId);
        this.scheduleIdlePark(3500);
        resolve('timeout');
      }, 4000);
      this.pendingInteracts.set(reqId, {
        resolve: (status: string) => {
          clearTimeout(timer);
          this.scheduleIdlePark(3500);
          resolve(status);
        },
        timer
      });
      this.controller.runJavaScript(
        'window.__qyxV2 && window.__qyxV2.interactAsync ? window.__qyxV2.interactAsync(' +
          JSON.stringify(reqId) + ',' + JSON.stringify(postId) + ',' + JSON.stringify(kind) + ',' +
          (desired ? 'true' : 'false') + ') : "missing"'
      ).then((raw: string) => {
        const quick = this.unquote(raw);
        if (quick === 'missing' || quick === 'invalid' || quick === 'clicked' || quick === 'confirmed') {
          const entry = this.pendingInteracts.get(reqId);
          if (entry) {
            this.pendingInteracts.delete(reqId);
            entry.resolve(quick);
          }
        }
      }).catch(() => {
        const entry = this.pendingInteracts.get(reqId);
        if (entry) {
          this.pendingInteracts.delete(reqId);
          entry.resolve('error');
        }
      });
    });
  }

  checkAuth(): void {
    if (!this.attached || !this.ready || !this.foreground) return;
    this.ensureActive();
    this.controller.runJavaScript('window.__qyxV2 ? window.__qyxV2.readAuth() : ""').then((raw: string) => {
      const text = this.unquote(raw);
      if (!text || text[0] !== '{') return;
      try {
        const parsed = JSON.parse(text) as AuthProbeResult;
        this.callbacks?.onAuthChecked(parsed);
      } catch (_) {}
    }).catch(() => {});
  }

  destroy(): void {
    this.detach();
  }

  private scheduleIdlePark(delayMs: number = 3500): void {
    if (!this.idleParkEnabled || !this.foreground || !this.attached) return;
    if (!this.gotGqlForEpoch || this.fallbackTimer >= 0 || this.fastProbeTimer >= 0 ||
        this.loadMoreFallbackTimer >= 0 || this.loadMoreInFlight || this.pendingInteracts.size > 0) {
      return;
    }
    this.clearIdleParkTimer();
    this.idleParkTimer = setTimeout(() => {
      this.idleParkTimer = -1;
      if (this.idleParkEnabled && this.foreground && this.attached && !this.parked &&
          this.gotGqlForEpoch && this.fallbackTimer < 0 && this.fastProbeTimer < 0 &&
          this.loadMoreFallbackTimer < 0 && !this.loadMoreInFlight && this.pendingInteracts.size === 0) {
        this.parkNow();
      }
    }, delayMs);
  }

  private clearIdleParkTimer(): void {
    if (this.idleParkTimer >= 0) {
      clearTimeout(this.idleParkTimer);
      this.idleParkTimer = -1;
    }
  }

  private rejectAllPendingInteracts(reason: string): void {
    this.pendingInteracts.forEach((entry: PendingInteract) => {
      clearTimeout(entry.timer);
      entry.resolve(reason);
    });
    this.pendingInteracts.clear();
  }

  private injectAndConnectPort(targetOrigin: string = X_ORIGIN, gen: number = this.portConnectGeneration): void {
    if (!this.attached) return;
    this.portConnectInFlight = true;
    const ensureHook = XSessionEngine.sharedHookScript ?
      this.controller.runJavaScript('window.__qyxV2Installed ? "1" : ""').then((installed: string) => {
        if (this.unquote(installed) === '1') return '';
        return this.controller.runJavaScript(XSessionEngine.sharedHookScript).catch(() => '');
      }).catch(() => '') :
      Promise.resolve('');
    ensureHook.then(() => {
      if (gen !== this.portConnectGeneration) return;
      this.portConnectInFlight = false;
      if (!this.attached) return;
      try {
        // Always close any prior port before creating a fresh MessagePort pair!
        this.closePort();
        const ports = this.controller.createWebMessagePorts(false);
        this.port = ports[0];
        this.port.onMessageEvent((message: webview.WebMessage) => {
          if (typeof message !== 'string') return;
          this.handlePortMessage(message);
        });
        this.controller.postMessage('qyx-v2-port', [ports[1]], targetOrigin);
        this.pushEpochToWeb(this.routeEpoch);
      } catch (err) {
        hilog.warn(0, TAG, 'WebMessagePort attach failed: %{public}s', String(err));
      }
    }).catch(() => {
      if (gen === this.portConnectGeneration) {
        this.portConnectInFlight = false;
      }
    });
  }

  private handlePortMessage(raw: string): void {
    let env: PortEnvelope | null = null;
    try {
      env = JSON.parse(raw) as PortEnvelope;
    } catch (_) {
      return;
    }
    if (!env || !env.kind) return;

    if (env.kind === 'ready') {
      this.portAckedForDoc = true;
      this.clearPortRetryTimer();
      return;
    }

    if (env.kind === 'diag') {
      hilog.warn(0, TAG, 'Unmatched inbox API path=%{public}s op=%{public}s', env.path || '', env.op || '');
      return;
    }

    if (env.kind === 'xchat-sync' && env.op) {
      this.callbacks?.onXChatSync?.(env.op);
      return;
    }

    if (env.kind === 'home-refresh-result' && env.reqId) {
      if (env.reqId === this.activeHomeRefreshReqId && !this.gotGqlForEpoch) {
        if (env.status === 'need-reload') {
          this.activeHomeRefreshReqId = '';
          this.clearHomeRefreshFallbackTimer();
          this.loadHome(true);
        } else if (env.status === 'spa-triggered') {
          if (this.homeRefreshFallbackTimer >= 0) clearTimeout(this.homeRefreshFallbackTimer);
          const ep = this.routeEpoch;
          this.homeRefreshFallbackTimer = setTimeout(() => {
            this.homeRefreshFallbackTimer = -1;
            if (this.foreground && ep === this.routeEpoch && !this.gotGqlForEpoch) {
              this.activeHomeRefreshReqId = '';
              this.loadHome(true);
            }
          }, 2200);
        }
      }
      return;
    }

    if (env.kind === 'interact-result' && env.reqId) {
      const pending = this.pendingInteracts.get(env.reqId);
      if (pending) {
        this.pendingInteracts.delete(env.reqId);
        pending.resolve(env.status || 'missing');
      }
      return;
    }

    if (env.kind === 'gql' && env.op && env.body) {
      let msgEpoch: number;
      if (typeof env.epoch === 'number' && env.epoch > 0) {
        msgEpoch = env.epoch;
      } else {
        // Early-document epoch=0 payloads inherit routeEpoch on initial load or matching/related route family.
        const pagePath = env.pagePath || '';
        const curBase = (this.currentPath || '').split('?')[0];
        if (this.routeEpoch <= 1 || !pagePath || !curBase || sameRouteFamily(pagePath, curBase)) {
          msgEpoch = this.routeEpoch;
        } else {
          msgEpoch = 0;
        }
      }
      const isCurrentEpoch = msgEpoch === this.routeEpoch;
      const isMetadata = METADATA_ONLY_OPS.has(env.op);
      if (isCurrentEpoch && !isMetadata) {
        this.gotGqlForEpoch = true;
        this.gqlCountForEpoch++;
        this.loadMoreInFlight = false;
        this.clearFallbackTimer();
        this.clearFastProbeTimer();
        this.clearHomeRefreshFallbackTimer();
        this.activeHomeRefreshReqId = '';
        if (this.loadMoreFallbackTimer >= 0) {
          clearTimeout(this.loadMoreFallbackTimer);
          this.loadMoreFallbackTimer = -1;
        }
      }
      this.callbacks?.onGql({
        op: env.op,
        url: env.url || '',
        pagePath: env.pagePath || '',
        pageSearch: env.pageSearch || '',
        hasCursor: env.hasCursor === true,
        ts: env.ts || Date.now(),
        body: env.body
      }, msgEpoch);
      if (!isMetadata && isCurrentEpoch) {
        this.scheduleIdlePark(3500);
      }
      return;
    }

    if (env.kind === 'route' && typeof env.path === 'string') {
      this.currentPath = env.path + (env.search || '');
      this.callbacks?.onRouteChanged(env.path, env.search || '');
    }
  }

  private scheduleFastReduxProbe(epoch: number, delayMs: number): void {
    this.clearFastProbeTimer();
    if (!this.foreground) return;
    this.fastProbeTimer = setTimeout(() => {
      this.fastProbeTimer = -1;
      if (epoch !== this.routeEpoch || this.gotGqlForEpoch || !this.foreground || !this.attached || !this.ready) return;
      this.controller.runJavaScript(
        'window.__qyxV2 && window.__qyxV2.hasTimelineRequestStarted ? window.__qyxV2.hasTimelineRequestStarted(' +
          epoch.toString() + ') : "0"'
      ).then((raw: string) => {
        if (epoch !== this.routeEpoch || this.gotGqlForEpoch || !this.foreground) return;
        if (this.unquote(raw) !== '1') {
          this.runFallbackReadOnce(epoch, false, true);
        }
      }).catch(() => {});
    }, delayMs);
  }

  private scheduleFallbackOnce(epoch: number, delayMs: number = 1700, deferCount: number = 0): void {
    this.clearFallbackTimer();
    if (!this.foreground) return;
    this.fallbackTimer = setTimeout(() => {
      this.fallbackTimer = -1;
      if (epoch !== this.routeEpoch || this.gotGqlForEpoch || !this.foreground) return;
      if (deferCount < 2 && this.attached && this.ready) {
        this.controller.runJavaScript(
          'window.__qyxV2 && window.__qyxV2.hasInFlightRequests ? window.__qyxV2.hasInFlightRequests() : "0"'
        ).then((raw: string) => {
          if (epoch !== this.routeEpoch || this.gotGqlForEpoch || !this.foreground) return;
          if (this.unquote(raw) === '1') {
            this.scheduleFallbackOnce(epoch, 1400, deferCount + 1);
            return;
          }
          this.runFallbackReadOnce(epoch, false, false);
        }).catch(() => {
          if (epoch === this.routeEpoch && !this.gotGqlForEpoch && this.foreground) {
            this.runFallbackReadOnce(epoch, false, false);
          }
        });
        return;
      }
      this.runFallbackReadOnce(epoch, false, false);
    }, delayMs);
  }

  runFallbackReadOnce(epoch: number = this.routeEpoch, isLoadMore: boolean = false, isFastProbe: boolean = false): void {
    if (!this.attached || !this.ready || !XSessionEngine.sharedFallbackScript || !this.foreground) return;
    this.ensureActive();
    const translationLocale = AppStorage.get<string>('qyxTranslationLanguage') || '';
    const invokeCached = 'window.__qyxReadPage(' + JSON.stringify(translationLocale) + ')';
    const scriptPromise = this.readPageCachedForDoc ?
      this.controller.runJavaScript('typeof window.__qyxReadPage === "function" ? ' + invokeCached + ' : ""') :
      Promise.resolve('""');
    scriptPromise.then((firstRaw: string) => {
      const unwrapped = this.unquote(firstRaw);
      if (unwrapped && unwrapped[0] === '{') return firstRaw;
      const installAndRun = 'window.__qyxReadPage = function(tLoc) { var qyxTranslationLocale = tLoc || ""; return ' +
        XSessionEngine.sharedFallbackScript + '; }; ' + invokeCached;
      return this.controller.runJavaScript(installAndRun).then((res: string) => {
        this.readPageCachedForDoc = true;
        return res;
      });
    }).then((raw: string) => {
      if (epoch !== this.routeEpoch) return;
      const snap = decodeSnapshot(raw);
      if (snap) {
        this.callbacks?.onFallbackSnapshot(snap, epoch, isLoadMore, isFastProbe);
      }
      this.scheduleIdlePark(3500);
    }).catch(() => {});
  }

  private clearFallbackTimer(): void {
    if (this.fallbackTimer >= 0) {
      clearTimeout(this.fallbackTimer);
      this.fallbackTimer = -1;
    }
  }

  private clearFastProbeTimer(): void {
    if (this.fastProbeTimer >= 0) {
      clearTimeout(this.fastProbeTimer);
      this.fastProbeTimer = -1;
    }
  }

  private clearHomeRefreshFallbackTimer(): void {
    if (this.homeRefreshFallbackTimer >= 0) {
      clearTimeout(this.homeRefreshFallbackTimer);
      this.homeRefreshFallbackTimer = -1;
    }
  }

  private clearActionTimers(): void {
    this.clearFallbackTimer();
    this.clearFastProbeTimer();
    this.clearHomeRefreshFallbackTimer();
    this.activeHomeRefreshReqId = '';
    if (this.homeTabRetryTimer >= 0) {
      clearTimeout(this.homeTabRetryTimer);
      this.homeTabRetryTimer = -1;
    }
    if (this.loadMoreFallbackTimer >= 0) {
      clearTimeout(this.loadMoreFallbackTimer);
      this.loadMoreFallbackTimer = -1;
    }
    if (this.videoAdvanceFallbackTimer >= 0) {
      clearTimeout(this.videoAdvanceFallbackTimer);
      this.videoAdvanceFallbackTimer = -1;
    }
  }

  private closePort(): void {
    try {
      this.port?.close();
    } catch (_) {}
    this.port = undefined;
  }

  private unquote(raw: string): string {
    if (!raw) return '';
    try {
      const parsed = JSON.parse(raw) as Object;
      return typeof parsed === 'string' ? parsed : raw;
    } catch (_) {
      return raw;
    }
  }
}
