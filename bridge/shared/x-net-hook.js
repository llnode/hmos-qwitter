(() => {
  if (window !== window.top) return;
  const HOST_OK = /^https:\/\/(?:x\.com|www\.x\.com|mobile\.x\.com|chat\.x\.com|twitter\.com|www\.twitter\.com|mobile\.twitter\.com)$/;
  if (!HOST_OK.test(location.origin)) return;
  if (window.__qyxV2Installed) return;
  window.__qyxV2Installed = true;

  // 1. Fix ArkWeb initial navigator.onLine false positive.
  if (!navigator.onLine) {
    let online = true;
    try {
      Object.defineProperty(navigator, 'onLine', { configurable: true, get: () => online });
      window.addEventListener('online', () => { online = true; });
      window.addEventListener('offline', () => { online = false; });
    } catch (_) {}
  }

  // 2. Hard-block hidden WebView media playback & MSE buffer appends at document start
  //    so invisible ArkWeb never decodes video/audio concurrently with native libmpv!
  try {
    const origPlay = HTMLMediaElement.prototype.play;
    const origLoad = HTMLMediaElement.prototype.load;
    HTMLMediaElement.prototype.play = function() {
      if (!window.__qyxAllowWebVideo) {
        try {
          this.muted = true;
          this.autoplay = false;
          if (!this.paused) this.pause();
        } catch (_) {}
        return Promise.resolve();
      }
      return origPlay.apply(this, arguments);
    };
    HTMLMediaElement.prototype.load = function() {
      if (!window.__qyxAllowWebVideo) {
        try {
          this.muted = true;
          this.autoplay = false;
        } catch (_) {}
        return;
      }
      return origLoad.apply(this, arguments);
    };
    if (typeof SourceBuffer !== 'undefined' && SourceBuffer.prototype && SourceBuffer.prototype.appendBuffer) {
      const origAppend = SourceBuffer.prototype.appendBuffer;
      SourceBuffer.prototype.appendBuffer = function() {
        if (!window.__qyxAllowWebVideo) return;
        return origAppend.apply(this, arguments);
      };
    }
  } catch (_) {}

  // 3. Hide X mobile bottom bar so web overlays remain clean.
  const injectStyle = () => {
    if (document.getElementById('qyx-v2-style')) return;
    const style = document.createElement('style');
    style.id = 'qyx-v2-style';
    style.textContent = '[data-testid="BottomBar"], ' +
      'nav:has(a[href^="/home"]):has(a[href^="/notifications"]) { display:none !important; }';
    (document.head || document.documentElement)?.appendChild(style);
  };
  if (document.documentElement) injectStyle();
  else document.addEventListener('DOMContentLoaded', injectStyle, { once: true });

  // 4. Event-driven MessagePort channel with bounded byte budget (6 MiB max) and reconnect replay ring.
  const MAX_QUEUE = 24;
  const MAX_QUEUE_BYTES = 6 * 1024 * 1024;
  const MAX_PAYLOAD_LEN = 4 * 1024 * 1024;
  const MAX_RECENT_GQL = 6;
  const MAX_RECENT_BYTES = 2 * 1024 * 1024;
  const queue = [];
  let queueBytes = 0;
  const recentGql = [];
  let recentBytes = 0;
  let port = null;
  window.__qyxEpoch = 0;
  let inFlightTimelineCount = 0;
  let inFlightProfileMetaCount = 0;
  let lastTimelineReqEpoch = -1;
  let lastRouteActivityEpoch = -1;
  let lastCursorReqTs = 0;
  let capturedBearer = '';
  const capturedMutations = Object.create(null);
  const capturedHomeTemplates = Object.create(null);
  const METADATA_OPS = new Set([
    'Viewer',
    'ViewerV2',
    'VerifyCredentials',
    'AccountSettings',
    'DmUserUpdates',
    'UserByScreenName',
    'UserByRestId',
    'ProfileSpotlightsQuery',
    'TweetResultByRestId'
  ]);
  const PROFILE_META_OPS = new Set([
    'UserByScreenName',
    'UserByRestId',
    'ProfileSpotlightsQuery'
  ]);
  const MUTATION_OPS = new Set([
    'FavoriteTweet',
    'UnfavoriteTweet',
    'CreateRetweet',
    'DeleteRetweet',
    'CreateBookmark',
    'DeleteBookmark'
  ]);

  const emit = (payload) => {
    try {
      const serialized = typeof payload === 'string' ? payload : JSON.stringify(payload);
      if (serialized.length > MAX_PAYLOAD_LEN) return;
      if (payload && typeof payload === 'object' && payload.kind === 'gql' && serialized.length <= MAX_RECENT_BYTES) {
        const now = Date.now();
        while ((recentGql.length >= MAX_RECENT_GQL || recentBytes + serialized.length > MAX_RECENT_BYTES) && recentGql.length > 0) {
          const old = recentGql.shift();
          recentBytes -= old ? old.msg.length : 0;
        }
        recentGql.push({ ts: now, msg: serialized });
        recentBytes += serialized.length;
      }
      if (port) {
        port.postMessage(serialized);
      } else {
        while ((queue.length >= MAX_QUEUE || queueBytes + serialized.length > MAX_QUEUE_BYTES) && queue.length > 0) {
          const dropped = queue.shift();
          queueBytes -= dropped ? dropped.length : 0;
        }
        queue.push(serialized);
        queueBytes += serialized.length;
      }
    } catch (_) {}
  };

  window.addEventListener('message', (event) => {
    if (event.data === 'qyx-v2-port' && event.ports && event.ports[0]) {
      const reconnecting = !!port && port !== event.ports[0];
      if (reconnecting) {
        try { port.close(); } catch (_) {}
      }
      port = event.ports[0];
      port.onmessage = () => {};
      const sent = new Set();
      while (queue.length) {
        const msg = queue.shift();
        queueBytes = Math.max(0, queueBytes - (msg ? msg.length : 0));
        sent.add(msg);
        try { port.postMessage(msg); } catch (_) { break; }
      }
      if (reconnecting && recentGql.length > 0) {
        const cutoff = Date.now() - 12000;
        for (const item of recentGql) {
          if (item && item.ts >= cutoff && !sent.has(item.msg)) {
            try { port.postMessage(item.msg); } catch (_) { break; }
          }
        }
      }
      emit({ kind: 'ready', path: location.pathname, search: location.search, origin: location.origin });
      scanEmbeddedTweetDetail();
    }
  });

  // 5. Passive read-only GraphQL / REST v2 / DM API observer (fetch + XHR).
  const WATCHED_OPS = new Set([
    'HomeTimeline',
    'HomeLatestTimeline',
    'TweetDetail',
    'TweetResultByRestId',
    'UserTweets',
    'UserTweetsAndReplies',
    'UserReposts',
    'UserMedia',
    'UserHighlightsTweets',
    'UserArticlesTweets',
    'Likes',
    'Bookmarks',
    'SearchTimeline',
    'UserByScreenName',
    'UserByRestId',
    'ProfileSpotlightsQuery',
    'NotificationsTimeline',
    'NotificationTimeline',
    'NotificationsVerifiedTimeline',
    'NotificationsMentionsTimeline',
    'GenericTimelineById',
    'Viewer',
    'ViewerV2',
    'ExplorePage',
    'ImmersiveMedia',
    'ExploreImmersive',
    'ImmersiveTimeline',
    'VideoTimeline',
    'ExploreVideoTimeline',
    'MediaViewerTimeline',
    'RecommendedMedia',
    'AdaptiveMedia',
    'MediaTimeline'
  ]);

  const VIDEO_FEED_ALLOW = /(?:Immersive|VideoTimeline|ExploreVideo|MediaViewer|RecommendedVideo|RelatedVideo|RecommendedMedia|AdaptiveMedia|MediaTimeline|ExplorePage|ExploreSidebar|GenericTimelineById|Timeline)/i;
  const IGNORED_VIDEO_FEED_OPS = /^(?:Create|Delete|Favorite|Unfavorite|Retweet|Bookmark|Pin|Mute|Block|Log|Event|Analytics|Badge|Unread|Viewer|Settings|Config|Feature|UserBy|AudioSpace)/i;

  const isVideoFeedPage = (pathname) => /\/mediaViewer\/?$/i.test(pathname) || /^\/i\/video(?:\/|$)/i.test(pathname);

  const captureHomeTemplate = (op, rawUrl, method, bodyStr) => {
    if (op !== 'HomeTimeline' && op !== 'HomeLatestTimeline') return;
    try {
      const parsed = new URL(rawUrl, location.origin);
      const upperMethod = String(method || (bodyStr ? 'POST' : 'GET')).toUpperCase();
      capturedHomeTemplates[op] = {
        url: parsed.href,
        pathname: parsed.pathname,
        method: upperMethod,
        body: typeof bodyStr === 'string' ? bodyStr : ''
      };
    } catch (_) {}
  };

  const captureAuthHeader = (headers) => {
    if (!headers || capturedBearer) return;
    try {
      let auth = '';
      if (typeof headers.get === 'function') {
        auth = headers.get('authorization') || headers.get('Authorization') || '';
      } else if (Array.isArray(headers)) {
        for (const pair of headers) {
          if (Array.isArray(pair) && /^authorization$/i.test(String(pair[0] || ''))) {
            auth = String(pair[1] || '');
            break;
          }
        }
      } else if (typeof headers === 'object') {
        for (const k of Object.keys(headers)) {
          if (/^authorization$/i.test(k)) {
            auth = String(headers[k] || '');
            break;
          }
        }
      }
      if (/^Bearer\s+\S+/i.test(auth)) capturedBearer = auth.trim();
    } catch (_) {}
  };

  const extractOperation = (rawUrl, pathname) => {
    if (!rawUrl || typeof rawUrl !== 'string') return '';
    try {
      const parsed = new URL(rawUrl, location.origin);
      if (!/(?:^|\.)(?:x|twitter)\.com$/i.test(parsed.hostname)) return '';
      const p = parsed.pathname;

      const gql = /(?:\/i\/api)?\/graphql\/([^/?#]+)\/([A-Za-z0-9_]+)/.exec(p);
      if (gql) {
        const opName = gql[2];
        if (MUTATION_OPS.has(opName)) {
          capturedMutations[opName] = parsed.pathname;
        }
        if (WATCHED_OPS.has(opName)) return opName;
        if (/^HomeLatestTimeline/i.test(opName)) return 'HomeLatestTimeline';
        if (/^HomeTimeline/i.test(opName)) return 'HomeTimeline';
        if (/^TweetDetail/i.test(opName)) return 'TweetDetail';
        if (/^TweetResultByRestId/i.test(opName)) return 'TweetResultByRestId';
        if (/\/status\/\d+/.test(pathname) &&
            /(?:Conversation|Thread|Replies|TweetDetail)/i.test(opName) &&
            !/^(?:Create|Delete|Favorite|Unfavorite|Retweet|Bookmark|Pin|Mute|Block|Log|Event|Analytics|Badge|Unread|Viewer|Settings|Config|Feature|AudioSpace|Hide|Moderate)/i.test(opName)) {
          return 'TweetDetail';
        }
        if (/^User(?:Tweets|Reposts|Media|Likes|Highlights|Articles|ByScreenName|ByRestId)/i.test(opName)) return opName;
        if (/Notification/i.test(opName) &&
            !/^(?:Mark|Clear|Update|Delete|Set|Create|Log|Badge|Unread|Settings|Mute|Push|Device)/i.test(opName) &&
            !/(?:Badge|Unread|Count)/i.test(opName)) {
          return opName;
        }
        if (/(?:Immersive|VideoTimeline|ExploreVideo|MediaViewer|RecommendedVideo|RelatedVideo|RecommendedMedia|AdaptiveMedia|MediaTimeline)/i.test(opName)) {
          return 'VideoFeed:' + opName;
        }
        if (isVideoFeedPage(pathname) && VIDEO_FEED_ALLOW.test(opName) && !IGNORED_VIDEO_FEED_OPS.test(opName)) {
          return 'VideoFeed:' + opName;
        }
        if (/^(?:GetInitialXChatPageQuery|GetInboxPageRequestQuery|GetUsersByIdsForXChat|GetConversationPageQuery|GetXChat|XChat)/i.test(opName)) {
          return 'XChatSync:' + opName;
        }
        if (/^\/(?:notifications|messages|i\/chat)(?:\/|$)/i.test(pathname) || location.origin === 'https://chat.x.com') {
          emit({ kind: 'diag', path: pathname, op: 'gql:' + opName });
        } else if ((pathname === '/home' || pathname === '/' || /\/status\/\d+/.test(pathname)) &&
            !/^(?:Badge|Unread|Jot|Log|Analytics|Config|Feature|Settings|AudioSpace|DataSaver|Viewer|Account|Create|Delete|Favorite|Unfavorite|Retweet|Bookmark)/i.test(opName)) {
          emit({ kind: 'diag', path: pathname, op: 'gql:' + opName });
        }
      }

      const notif = /(?:\/i\/api)?\/2\/notifications\/(?:view\/)?(all|verified|mentions)(?:\.json)?$/i.exec(p);
      if (notif) return 'NotificationsV2:' + notif[1].toLowerCase();

      if (isVideoFeedPage(pathname) && /(?:\/i\/api)?\/2\/(?:timeline|guide|explore|video)/i.test(p)) {
        return 'VideoFeedRest';
      }

      if (/(?:\/i\/api)?\/1\.1\/dm\/inbox_initial_state\.json$/i.test(p)) return 'DmInboxInitial';
      if (/(?:\/i\/api)?\/1\.1\/dm\/inbox_timeline\/[^/]+\.json$/i.test(p)) return 'DmInboxTimeline';
      if (/(?:\/i\/api)?\/1\.1\/dm\/user_updates\.json$/i.test(p)) return 'DmUserUpdates';
      if (/(?:\/i\/api)?\/1\.1\/dm\/conversation\/[^/]+\.json$/i.test(p)) return 'DmConversation';
      if (/(?:\/i\/api)?\/1\.1\/dm\/new2\.json$/i.test(p)) return 'DmSend';

      if (/(?:\/i\/api)?\/1\.1\/account\/verify_credentials\.json$/i.test(p)) return 'VerifyCredentials';
      if (/(?:\/i\/api)?\/1\.1\/account\/settings\.json$/i.test(p)) return 'AccountSettings';

      if ((/^\/(?:notifications|messages|i\/chat)(?:\/|$)/i.test(pathname) || location.origin === 'https://chat.x.com') &&
          /\/(?:notifications|dm|chat|messages)/i.test(p) && !/\/jot\/|\/badge/i.test(p)) {
        emit({ kind: 'diag', path: pathname, op: 'rest:' + p.slice(0, 96) });
      }
    } catch (_) {}
    return '';
  };

  const detectCursor = (rawUrl, bodyArg) => {
    if (typeof rawUrl === 'string') {
      if (/(?:%22cursor%22|"cursor")\s*(?:%3A|:)\s*(?:%22|")[^"%&]{2,}/i.test(rawUrl)) return true;
      if (/[?&](?:cursor|max_id)=[^&]{2,}/i.test(rawUrl)) return true;
    }
    if (typeof bodyArg === 'string' && /"cursor"\s*:\s*"[^"]{2,}"/.test(bodyArg)) return true;
    return false;
  };

  const forwardBody = (op, url, text, reqPath, reqSearch, hasCursor, reqEpoch) => {
    if (!op) return;
    if (op.startsWith('XChatSync:')) {
      const subOp = op.slice('XChatSync:'.length);
      // Forward unencrypted XChat user metadata (avatars / handles / names) while keeping lightweight xchat-sync signal!
      if (text && text.length <= 1024 * 1024 && (text[0] === '{' || text[0] === '[') &&
          (/UsersByIds/i.test(subOp) || text.includes('profile_image') || text.includes('pbs.twimg.com/profile_images'))) {
        emit({
          kind: 'gql',
          op: 'XChatUsers:' + subOp,
          url: String(url || '').slice(0, 1200),
          pagePath: reqPath,
          pageSearch: reqSearch,
          hasCursor: false,
          epoch: reqEpoch,
          ts: Date.now(),
          body: text
        });
      }
      // Lightweight event-driven signal when XChat finishes fetching encrypted inbox/users/messages into React state.
      emit({ kind: 'xchat-sync', op: subOp, path: reqPath, ts: Date.now() });
      return;
    }
    if (!text || text.length > MAX_PAYLOAD_LEN) return;
    if (text[0] !== '{' && text[0] !== '[') return;
    emit({
      kind: 'gql',
      op,
      url: String(url || '').slice(0, 1200),
      pagePath: reqPath,
      pageSearch: reqSearch,
      hasCursor: !!hasCursor,
      epoch: reqEpoch,
      ts: Date.now(),
      body: text
    });
  };

  let lastSsrDetailKey = '';
  const scanEmbeddedTweetDetail = () => {
    try {
      const m = /\/status\/(\d{1,24})(?:\/|$)/.exec(location.pathname || '');
      if (!m) return;
      const statusId = m[1];
      const reqEpoch = Number(window.__qyxEpoch || 0);
      const scripts = document.scripts || [];
      for (let i = 0; i < scripts.length; i++) {
        const script = scripts[i];
        const content = script && script.textContent ? script.textContent : '';
        if (!content || !content.includes('threaded_conversation_with_injections_v2')) continue;
        if (script.type === 'application/json' && content.trim().startsWith('{')) {
          const key = statusId + ':json:' + content.length;
          if (key === lastSsrDetailKey) return;
          lastSsrDetailKey = key;
          forwardBody('TweetDetail', location.href, content, location.pathname, location.search, false, reqEpoch);
          return;
        }
        for (const match of content.matchAll(/value:("(?:\\.|[^"\\])*")/g)) {
          if (!match[1] || !match[1].includes('threaded_conversation_with_injections_v2')) continue;
          try {
            const decoded = JSON.parse(match[1]);
            if (typeof decoded === 'string' && decoded.startsWith('{')) {
              const key = statusId + ':rsc:' + decoded.length;
              if (key === lastSsrDetailKey) return;
              lastSsrDetailKey = key;
              forwardBody('TweetDetail', location.href, decoded, location.pathname, location.search, false, reqEpoch);
              return;
            }
          } catch (_) {}
        }
      }
    } catch (_) {}
  };
  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', scanEmbeddedTweetDetail, { once: true });
  } else {
    setTimeout(scanEmbeddedTweetDetail, 0);
  }

  const origFetch = window.fetch;
  if (typeof origFetch === 'function') {
    window.fetch = function(input, init) {
      const reqUrl = typeof input === 'string' ? input : (input && input.url) || '';
      if (init && init.headers) captureAuthHeader(init.headers);
      else if (input && typeof input === 'object' && input.headers) captureAuthHeader(input.headers);
      // Snapshot route, epoch & cursor AT request invocation time (not asynchronously on response resolve!).
      const reqPath = location.pathname;
      const reqSearch = location.search;
      const reqEpoch = Number(window.__qyxEpoch || 0);
      const op = extractOperation(reqUrl, reqPath);
      const bodyStr = init && typeof init.body === 'string' ? init.body : '';
      const reqMethod = (init && init.method) || (input && typeof input === 'object' && input.method) || (bodyStr ? 'POST' : 'GET');
      if (op === 'HomeTimeline' || op === 'HomeLatestTimeline') {
        captureHomeTemplate(op, reqUrl, reqMethod, bodyStr);
      }
      const hasCursor = op ? detectCursor(reqUrl, bodyStr) : false;
      const isContentOp = !!op && !METADATA_OPS.has(op);
      const isProfileMetaOp = !!op && PROFILE_META_OPS.has(op);
      if (isContentOp) {
        inFlightTimelineCount++;
        lastTimelineReqEpoch = reqEpoch;
        lastRouteActivityEpoch = reqEpoch;
        if (hasCursor) lastCursorReqTs = Date.now();
      } else if (isProfileMetaOp) {
        inFlightProfileMetaCount++;
        lastRouteActivityEpoch = reqEpoch;
      }
      const promise = origFetch.apply(this, arguments);
      if (op) {
        let finished = false;
        const done = () => {
          if (finished) return;
          finished = true;
          if (isContentOp) inFlightTimelineCount = Math.max(0, inFlightTimelineCount - 1);
          if (isProfileMetaOp) inFlightProfileMetaCount = Math.max(0, inFlightProfileMetaCount - 1);
        };
        promise.then((response) => {
          done();
          if (!response || !response.ok) return;
          response.clone().text().then((text) => forwardBody(op, reqUrl, text, reqPath, reqSearch, hasCursor, reqEpoch)).catch(() => {});
        }).catch(() => { done(); });
      }
      return promise;
    };
  }

  const origOpen = XMLHttpRequest.prototype.open;
  const origSetHeader = XMLHttpRequest.prototype.setRequestHeader;
  const origSend = XMLHttpRequest.prototype.send;
  XMLHttpRequest.prototype.open = function(method, url) {
    // Decrement prior in-flight count BEFORE clearing flags in case an active XHR is reused/aborted by open().
    if (this.__qyxCounted) {
      this.__qyxCounted = false;
      inFlightTimelineCount = Math.max(0, inFlightTimelineCount - 1);
    }
    if (this.__qyxMetaCounted) {
      this.__qyxMetaCounted = false;
      inFlightProfileMetaCount = Math.max(0, inFlightProfileMetaCount - 1);
    }
    this.__qyxUrl = typeof url === 'string' ? url : String(url || '');
    this.__qyxMethod = String(method || 'GET').toUpperCase();
    this.__qyxPath = location.pathname;
    this.__qyxSearch = location.search;
    this.__qyxEpoch = Number(window.__qyxEpoch || 0);
    this.__qyxOp = extractOperation(this.__qyxUrl, this.__qyxPath);
    this.__qyxHasCursor = false;
    return origOpen.apply(this, arguments);
  };
  XMLHttpRequest.prototype.setRequestHeader = function(name, value) {
    if (/^authorization$/i.test(String(name || '')) && /^Bearer\s+\S+/i.test(String(value || ''))) {
      capturedBearer = String(value).trim();
    }
    return origSetHeader.apply(this, arguments);
  };
  XMLHttpRequest.prototype.send = function(body) {
    if (this.__qyxOp) {
      const bodyStr = typeof body === 'string' ? body : '';
      if (this.__qyxOp === 'HomeTimeline' || this.__qyxOp === 'HomeLatestTimeline') {
        captureHomeTemplate(this.__qyxOp, this.__qyxUrl, this.__qyxMethod || (bodyStr ? 'POST' : 'GET'), bodyStr);
      }
      this.__qyxHasCursor = detectCursor(this.__qyxUrl, bodyStr);
      const isContentOp = !METADATA_OPS.has(this.__qyxOp);
      const isProfileMetaOp = PROFILE_META_OPS.has(this.__qyxOp);
      if (isContentOp) {
        this.__qyxCounted = true;
        inFlightTimelineCount++;
        lastTimelineReqEpoch = this.__qyxEpoch || 0;
        lastRouteActivityEpoch = this.__qyxEpoch || 0;
        if (this.__qyxHasCursor) lastCursorReqTs = Date.now();
      } else if (isProfileMetaOp) {
        this.__qyxMetaCounted = true;
        inFlightProfileMetaCount++;
        lastRouteActivityEpoch = this.__qyxEpoch || 0;
      }
      if (!this.__qyxBound) {
        this.__qyxBound = true;
        this.addEventListener('loadend', () => {
          if (this.__qyxCounted) {
            this.__qyxCounted = false;
            inFlightTimelineCount = Math.max(0, inFlightTimelineCount - 1);
          }
          if (this.__qyxMetaCounted) {
            this.__qyxMetaCounted = false;
            inFlightProfileMetaCount = Math.max(0, inFlightProfileMetaCount - 1);
          }
        });
        this.addEventListener('load', () => {
          try {
            if (!this.__qyxOp) return;
            if (this.status >= 200 && this.status < 300) {
              let payloadText = '';
              if (!this.responseType || this.responseType === 'text') {
                payloadText = this.responseText || '';
              } else if (this.responseType === 'json' && this.response && typeof this.response === 'object') {
                payloadText = JSON.stringify(this.response);
              }
              if (payloadText) {
                forwardBody(this.__qyxOp, this.__qyxUrl, payloadText,
                  this.__qyxPath || location.pathname, this.__qyxSearch || location.search,
                  this.__qyxHasCursor, this.__qyxEpoch || 0);
              }
            }
          } catch (_) {}
        });
      }
    }
    return origSend.apply(this, arguments);
  };

  // 6. Lightweight capturing play listener (replaces whole-body MutationObserver CPU overhead).
  document.addEventListener('play', (e) => {
    if (e.target && e.target.tagName === 'VIDEO' && !window.__qyxAllowWebVideo) {
      try {
        e.target.muted = true;
        e.target.autoplay = false;
        if (!e.target.paused) e.target.pause();
      } catch (_) {}
    }
  }, true);

  // 7. Track SPA route changes passively.
  const notifyRoute = () => emit({ kind: 'route', path: location.pathname, search: location.search, origin: location.origin });
  const wrapHistory = (name) => {
    const orig = history[name];
    if (typeof orig !== 'function') return;
    history[name] = function() {
      const res = orig.apply(this, arguments);
      notifyRoute();
      return res;
    };
  };
  wrapHistory('pushState');
  wrapHistory('replaceState');
  window.addEventListener('popstate', notifyRoute);

  // 8. Imperative bridge (on-demand only, zero timers).
  const textOf = (el, max = 120) => ((el && (el.innerText || el.textContent)) || '').trim().slice(0, max);
  const pathOf = (a) => {
    try {
      const u = new URL(a.getAttribute('href') || '', location.origin);
      return u.origin === location.origin ? (u.pathname.replace(/\/$/, '') || '/') : '';
    } catch (_) { return ''; }
  };
  const profileImgUrl = (img) => {
    if (!img) return '';
    const candidates = [img.currentSrc, img.src, img.getAttribute('data-src')];
    for (const c of candidates) {
      if (typeof c === 'string' && /^https:\/\/pbs\.twimg\.com\/(?:profile_images|default_profile_images)\//.test(c)) {
        return c.replace('_normal.', '_bigger.');
      }
    }
    return '';
  };

  const extractInitialStateUser = () => {
    try {
      const state = window.__INITIAL_STATE__;
      const uid = state?.session?.user_id || state?.session?.userId || '';
      const users = state?.entities?.users?.entities;
      if (uid && users && users[uid]) {
        const u = users[uid];
        return {
          userId: String(uid),
          handle: String(u.screen_name || ''),
          name: String(u.name || ''),
          avatar: String(u.profile_image_url_https || '').replace('_normal.', '_bigger.')
        };
      }
    } catch (_) {}
    try {
      for (const s of document.scripts) {
        const txt = s.textContent || '';
        if (!txt.includes('__INITIAL_STATE__') || !txt.includes('user_id')) continue;
        const uidM = /"user_id"\s*:\s*"(\d{1,24})"/.exec(txt);
        if (!uidM) continue;
        const uid = uidM[1];
        const idx = txt.indexOf('"' + uid + '":{');
        if (idx < 0) continue;
        const chunk = txt.slice(idx, idx + 2500);
        const sn = /"screen_name"\s*:\s*"([A-Za-z0-9_]{1,15})"/.exec(chunk)?.[1] || '';
        const nm = /"name"\s*:\s*"((?:\\.|[^"\\]){1,120})"/.exec(chunk)?.[1] || '';
        const av = /"profile_image_url_https"\s*:\s*"(https:[^"]+)"/.exec(chunk)?.[1] || '';
        if (sn || av) {
          let decodedName = nm;
          try { if (nm) decodedName = JSON.parse('"' + nm + '"'); } catch (_) {}
          return {
            userId: uid,
            handle: sn,
            name: decodedName,
            avatar: av.replace(/\\\//g, '/').replace('_normal.', '_bigger.')
          };
        }
      }
    } catch (_) {}
    return { userId: '', handle: '', name: '', avatar: '' };
  };

  const findReactRouterHistory = () => {
    if (window.__qyxRouterHistory && typeof window.__qyxRouterHistory.push === 'function') {
      return window.__qyxRouterHistory;
    }
    try {
      const rootEl = document.getElementById('react-root') || document.body?.firstElementChild;
      if (!rootEl) return null;
      const containerKey = Object.keys(rootEl).find((k) =>
        k.startsWith('__reactContainer$') || k.startsWith('__reactFiber$')
      );
      let rootFiber = containerKey ? rootEl[containerKey] : null;
      if (rootFiber && rootFiber.stateNode && rootFiber.stateNode.current) {
        rootFiber = rootFiber.stateNode.current;
      }
      if (!rootFiber) return null;
      const queue = [rootFiber];
      let visited = 0;
      while (queue.length > 0 && visited < 1200) {
        const node = queue.shift();
        if (!node) continue;
        visited++;
        const props = node.memoizedProps || node.pendingProps;
        if (props && typeof props === 'object') {
          const hist = props.history || (props.value && props.value.history);
          if (hist && typeof hist.push === 'function' && typeof hist.listen === 'function' && hist.location) {
            window.__qyxRouterHistory = hist;
            return hist;
          }
        }
        const state = node.memoizedState;
        if (state && typeof state === 'object' && state.history &&
            typeof state.history.push === 'function' && typeof state.history.listen === 'function') {
          window.__qyxRouterHistory = state.history;
          return state.history;
        }
        if (node.child) queue.push(node.child);
        if (node.sibling) queue.push(node.sibling);
      }
    } catch (_) {}
    return null;
  };

  const getCsrfToken = () => {
    const m = /(?:^|;\s*)ct0=([^;]+)/.exec(document.cookie || '');
    return m ? decodeURIComponent(m[1]) : '';
  };

  const fallbackApiInteract = async (postId, kind, desired) => {
    const ct0 = getCsrfToken();
    if (!ct0 || !capturedBearer) return 'missing';
    const baseHeaders = {
      'authorization': capturedBearer,
      'x-csrf-token': ct0,
      'x-twitter-auth-type': 'OAuth2Session',
      'x-twitter-active-user': 'yes'
    };
    const opName = kind === 'like' ? (desired ? 'FavoriteTweet' : 'UnfavoriteTweet') :
      kind === 'repost' ? (desired ? 'CreateRetweet' : 'DeleteRetweet') :
      (desired ? 'CreateBookmark' : 'DeleteBookmark');
    const gqlPath = capturedMutations[opName];
    if (gqlPath) {
      try {
        const qidMatch = /\/graphql\/([^/?#]+)\//.exec(gqlPath);
        const queryId = qidMatch ? qidMatch[1] : '';
        const variables = opName === 'DeleteRetweet' ?
          { source_tweet_id: postId, dark_request: false } :
          { tweet_id: postId, dark_request: false };
        const bodyObj = queryId ? { variables, queryId } : { variables };
        const res = await origFetch.call(window, location.origin + gqlPath, {
          method: 'POST',
          credentials: 'include',
          headers: Object.assign({ 'content-type': 'application/json' }, baseHeaders),
          body: JSON.stringify(bodyObj)
        });
        if (res && res.ok) {
          try {
            const json = await res.json();
            if (!json || !Array.isArray(json.errors) || json.errors.length === 0) return 'confirmed';
          } catch (_) {
            return 'confirmed';
          }
        }
      } catch (_) {}
    }
    if (kind === 'like') {
      try {
        const endpoint = desired ? '/i/api/1.1/favorites/create.json' : '/i/api/1.1/favorites/destroy.json';
        const res = await origFetch.call(window, location.origin + endpoint, {
          method: 'POST',
          credentials: 'include',
          headers: Object.assign({ 'content-type': 'application/x-www-form-urlencoded' }, baseHeaders),
          body: 'id=' + encodeURIComponent(postId)
        });
        if (res && res.ok) return 'confirmed';
      } catch (_) {}
    } else if (kind === 'repost') {
      try {
        const endpoint = desired ?
          '/i/api/1.1/statuses/retweet/' + encodeURIComponent(postId) + '.json' :
          '/i/api/1.1/statuses/unretweet/' + encodeURIComponent(postId) + '.json';
        const res = await origFetch.call(window, location.origin + endpoint, {
          method: 'POST',
          credentials: 'include',
          headers: baseHeaders
        });
        if (res && res.ok) return 'confirmed';
      } catch (_) {}
    }
    return 'missing';
  };

  window.__qyxV2 = {
    setEpoch(epoch) {
      window.__qyxEpoch = Number(epoch) || 0;
      if (window.__qyxScrollPump) {
        clearTimeout(window.__qyxScrollPump);
        window.__qyxScrollPump = 0;
      }
      scanEmbeddedTweetDetail();
      return 'ok';
    },

    hasTimelineRequestStarted(epoch) {
      const target = Number(epoch);
      return (lastTimelineReqEpoch === target || lastRouteActivityEpoch === target ||
        inFlightTimelineCount > 0 || inFlightProfileMetaCount > 0) ? '1' : '0';
    },

    hasInFlightRequests() {
      return (inFlightTimelineCount > 0 || inFlightProfileMetaCount > 0) ? '1' : '0';
    },

    readAuth() {
      const path = location.pathname;
      const loginPath = /^\/(?:i\/flow\/login|login|i\/flow\/signup)\b/.test(path);
      const hasLoginForm = !!document.querySelector('input[autocomplete="username"], input[name="text"], [data-testid="loginButton"]');
      const hasLoginCta = !!document.querySelector('a[data-testid="login"], a[href="/login"], a[href="/i/flow/login"]');

      const ssr = extractInitialStateUser();
      let userId = ssr.userId;
      let handle = ssr.handle;
      let name = ssr.name;
      let avatar = ssr.avatar;

      const navProfile = document.querySelector('a[data-testid="AppTabBar_Profile_Link"]');
      const accountSwitcher = document.querySelector('[data-testid="SideNav_AccountSwitcher_Button"]');
      const composeBtn = document.querySelector('[data-testid="SideNav_NewTweet_Button"], a[href="/compose/post"]');
      const mobileTrigger = document.querySelector(
        '[data-testid="DashButton_ProfileIcon_Link"], header [aria-label*="Account"], header [aria-label*="个人资料"], header [aria-label*="帳號"], header [aria-label*="账号"]'
      );

      if (!handle && navProfile) {
        const m = /^\/([A-Za-z0-9_]{1,15})$/.exec(pathOf(navProfile));
        if (m) handle = m[1];
      }
      if (!handle && accountSwitcher) {
        const m = /@([A-Za-z0-9_]{1,15})\b/.exec(textOf(accountSwitcher, 200));
        if (m) handle = m[1];
      }
      if (!avatar && accountSwitcher) {
        avatar = profileImgUrl(accountSwitcher.querySelector('img'));
      }
      if (!name && accountSwitcher) {
        const lines = textOf(accountSwitcher, 200).split('\n').map((s) => s.trim()).filter(Boolean);
        name = lines.find((s) => !s.startsWith('@')) || '';
      }
      if (!avatar && mobileTrigger) {
        const img = mobileTrigger.tagName === 'IMG' ? mobileTrigger : mobileTrigger.querySelector('img');
        avatar = profileImgUrl(img);
        if (!avatar) {
          const styled = mobileTrigger.querySelector?.('[style*="profile_images"]') || mobileTrigger;
          const bg = styled?.style?.backgroundImage || '';
          const m = /url\(\s*['"]?(https:\/\/pbs\.twimg\.com\/[^'"()\s]+)['"]?\s*\)/.exec(bg);
          if (m) avatar = m[1].replace('_normal.', '_bigger.');
        }
      }
      if (!handle && (accountSwitcher || mobileTrigger || composeBtn)) {
        const avatarContainer = document.querySelector('header [data-testid^="UserAvatar-Container-"], nav [data-testid^="UserAvatar-Container-"]');
        const tid = avatarContainer?.getAttribute('data-testid') || '';
        const m = /^UserAvatar-Container-([A-Za-z0-9_]{1,15})$/.exec(tid);
        if (m) handle = m[1];
      }

      const hasAuthedChrome = !!(userId || handle || accountSwitcher || navProfile || composeBtn || mobileTrigger);
      const signedIn = !loginPath && !hasLoginForm && hasAuthedChrome;
      const signedOut = loginPath || hasLoginForm || (hasLoginCta && !hasAuthedChrome);
      return JSON.stringify({
        path,
        search: location.search,
        signedIn,
        signedOut,
        userId,
        handle,
        name,
        avatar
      });
    },

    selectHomeTab(index, epoch) {
      if (epoch !== undefined) window.__qyxEpoch = Number(epoch) || 0;
      if (location.pathname !== '/home') return 'not-home';
      const tabs = Array.from(document.querySelectorAll('[data-testid="primaryColumn"] [role="tab"], [role="tablist"] [role="tab"]'))
        .filter((t) => !t.closest('article, [hidden]'));
      if (tabs.length < 2 || index < 0 || index >= tabs.length) return 'missing';
      const target = tabs[index];
      if (target.getAttribute('aria-selected') === 'true') return 'already';
      target.click();
      return 'clicked';
    },

    refreshHomeFeed(reqId, tabIndex, seenIds, epoch) {
      const reqEpoch = epoch !== undefined ? Number(epoch) || 0 : Number(window.__qyxEpoch || 0);
      window.__qyxEpoch = reqEpoch;
      if (window.__qyxScrollPump) {
        clearTimeout(window.__qyxScrollPump);
        window.__qyxScrollPump = 0;
      }
      const done = (status) => emit({ kind: 'home-refresh-result', reqId, status, epoch: reqEpoch });
      const targetOp = tabIndex === 1 ? 'HomeLatestTimeline' : 'HomeTimeline';
      const cleanSeen = Array.isArray(seenIds) ?
        seenIds.filter((id) => typeof id === 'string' && /^\d{1,24}$/.test(id)).slice(0, 100) : [];

      const triggerSpaPtr = () => {
        try {
          if (location.pathname !== '/home') return false;
          window.scrollTo(0, 0);
          const tabs = Array.from(document.querySelectorAll('[data-testid="primaryColumn"] [role="tab"], [role="tablist"] [role="tab"]'))
            .filter((t) => !t.closest('article, [hidden]'));
          if (tabs.length >= 2 && tabIndex >= 0 && tabIndex < tabs.length) {
            if (tabs[tabIndex].getAttribute('aria-selected') !== 'true') {
              tabs[tabIndex].click();
              return true;
            }
          }
          // Click "Show N posts" pill if present in the live timeline first.
          const pills = Array.from(document.querySelectorAll('[data-testid="primaryColumn"] [role="button"], [data-testid="primaryColumn"] button'));
          for (const btn of pills) {
            if (btn.closest('article')) continue;
            const lbl = textOf(btn, 60);
            if (/^(?:show\s+\d+\s+posts?|显示\s*\d+\s*条(?:新)?帖|顯示\s*\d+\s*則(?:新)?貼文|see\s+new\s+posts?)$/i.test(lbl)) {
              btn.click();
              return true;
            }
          }
          // Trigger X's native SPA pull-to-refresh via Home nav link (preserves X's live seenTweetIds & headers!).
          const homeLink = document.querySelector('a[data-testid="AppTabBar_Home_Link"], nav a[href="/home"]');
          if (homeLink) {
            homeLink.click();
            return true;
          }
        } catch (_) {}
        return false;
      };

      const tpl = capturedHomeTemplates[targetOp];
      const ct0 = getCsrfToken();
      if (tpl && capturedBearer && ct0 && typeof origFetch === 'function') {
        const headers = {
          'authorization': capturedBearer,
          'x-csrf-token': ct0,
          'x-twitter-auth-type': 'OAuth2Session',
          'x-twitter-active-user': 'yes'
        };
        let fetchUrl = tpl.url;
        let fetchInit = { method: tpl.method, credentials: 'include', headers };
        let built = false;
        try {
          if (tpl.method === 'POST' && tpl.body) {
            const payload = JSON.parse(tpl.body);
            const vars = Object.assign({}, payload.variables || {});
            vars.count = 40;
            vars.requestContext = 'ptr';
            vars.includePromotedContent = false;
            delete vars.cursor;
            if (cleanSeen.length > 0) vars.seenTweetIds = cleanSeen;
            payload.variables = vars;
            headers['content-type'] = 'application/json';
            fetchInit.body = JSON.stringify(payload);
            built = true;
          } else {
            const parsed = new URL(tpl.url, location.origin);
            const rawVars = parsed.searchParams.get('variables');
            const vars = rawVars ? JSON.parse(rawVars) : {};
            vars.count = 40;
            vars.requestContext = 'ptr';
            vars.includePromotedContent = false;
            delete vars.cursor;
            if (cleanSeen.length > 0) vars.seenTweetIds = cleanSeen;
            parsed.searchParams.set('variables', JSON.stringify(vars));
            fetchUrl = parsed.href;
            built = true;
          }
        } catch (_) {
          built = false;
        }
        if (built) {
          inFlightTimelineCount++;
          lastTimelineReqEpoch = reqEpoch;
          lastRouteActivityEpoch = reqEpoch;
          origFetch.call(window, fetchUrl, fetchInit).then((res) => {
            inFlightTimelineCount = Math.max(0, inFlightTimelineCount - 1);
            if (!res || !res.ok) {
              done(triggerSpaPtr() ? 'spa-triggered' : 'need-reload');
              return;
            }
            return res.text().then((text) => {
              if (text && (text.includes('instructions') || text.includes('home_timeline') || text.includes('entries'))) {
                forwardBody(targetOp, fetchUrl, text, '/home', '', false, reqEpoch);
                done('fetched');
              } else {
                done(triggerSpaPtr() ? 'spa-triggered' : 'need-reload');
              }
            });
          }).catch(() => {
            inFlightTimelineCount = Math.max(0, inFlightTimelineCount - 1);
            done(triggerSpaPtr() ? 'spa-triggered' : 'need-reload');
          });
          return 'pending';
        }
      }

      if (triggerSpaPtr()) {
        done('spa-triggered');
        return 'spa-triggered';
      }
      done('need-reload');
      return 'need-reload';
    },

    navigate(targetPath, epoch) {
      if (epoch !== undefined) window.__qyxEpoch = Number(epoch) || 0;
      if (window.__qyxScrollPump) {
        clearTimeout(window.__qyxScrollPump);
        window.__qyxScrollPump = 0;
      }
      if (!targetPath || typeof targetPath !== 'string' || !targetPath.startsWith('/')) return 'invalid';
      const curFull = (location.pathname.replace(/\/$/, '') || '/') + location.search;
      const cleanTarget = targetPath.includes('?') ?
        (targetPath.split('?')[0].replace(/\/$/, '') || '/') + '?' + targetPath.split('?').slice(1).join('?') :
        (targetPath.replace(/\/$/, '') || '/');
      if (curFull.toLowerCase() === cleanTarget.toLowerCase()) return 'same';
      const normalizedPath = (cleanTarget.split('?')[0].replace(/\/$/, '') || '/').toLowerCase();

      // Tier 1: React Router Fiber history.push — instant (<10ms) SPA transition without full document reload!
      const routerHist = findReactRouterHistory();
      if (routerHist) {
        try {
          routerHist.push(cleanTarget);
          const afterFull = ((location.pathname.replace(/\/$/, '') || '/') + location.search).toLowerCase();
          const afterPath = (location.pathname.replace(/\/$/, '') || '/').toLowerCase();
          if (afterFull === cleanTarget.toLowerCase() || (!cleanTarget.includes('?') && afterPath === normalizedPath)) {
            return 'spa-pushed';
          }
        } catch (_) {}
      }

      // Tier 2: visible matching <a href> click inside SPA.
      if (!cleanTarget.includes('?')) {
        const links = Array.from(document.querySelectorAll('a[href]')).filter((a) =>
          !a.closest('[hidden], [aria-hidden="true"], [inert]') && pathOf(a).toLowerCase() === normalizedPath
        );
        for (const link of links) {
          try {
            link.click();
            if ((location.pathname.replace(/\/$/, '') || '/').toLowerCase() === normalizedPath) {
              return 'clicked';
            }
          } catch (_) {}
        }
      }
      return 'need-load';
    },

    scrollNext(isDetail, epoch) {
      const reqEpoch = epoch !== undefined ? Number(epoch) || 0 : Number(window.__qyxEpoch || 0);
      if (isDetail) {
        const buttons = Array.from(document.querySelectorAll('[data-testid="primaryColumn"] [role="button"], [data-testid="primaryColumn"] button'));
        for (const btn of buttons) {
          if (btn.closest('article')) continue;
          const label = textOf(btn, 90);
          if (/^(?:show more replies|show replies|show additional replies\b|show probable spam|show more|显示更多回复|显示可能为垃圾信息的回复|顯示更多回覆|更多回复|查看更多回复)(?:\s*\(\d+\))?$/i.test(label)) {
            btn.click();
            return 'clicked-more';
          }
        }
      }
      if (window.__qyxScrollPump) {
        clearTimeout(window.__qyxScrollPump);
        window.__qyxScrollPump = 0;
      }
      const startedAt = Date.now();
      let ticks = 0;
      let highestScrollY = Math.max(0, window.scrollY || document.documentElement.scrollTop || 0);
      const clickRetryOrMore = () => {
        try {
          const btns = document.querySelectorAll('[data-testid="primaryColumn"] [role="button"], [data-testid="primaryColumn"] button');
          for (const btn of btns) {
            if (btn.closest('article')) continue;
            const label = textOf(btn, 60);
            if (/^(?:retry|try again|重试|重試|load more|加载更多|載入更多)$/i.test(label)) {
              btn.click();
              return true;
            }
          }
        } catch (_) {}
        return false;
      };
      const stepScroll = () => {
        window.__qyxScrollPump = 0;
        if (Number(window.__qyxEpoch || 0) !== reqEpoch) return;
        if (ticks > 0 && lastCursorReqTs > startedAt) return;
        ticks++;
        if (ticks === 1 || ticks === 5) clickRetryOrMore();
        const docEl = document.documentElement || document.body;
        const vh = Math.max(window.innerHeight || 0, 720);
        const maxScrollY = Math.max(0, (docEl ? docEl.scrollHeight : 0) - vh);
        const step = Math.max(vh * 2.2, 1600);
        const curY = window.scrollY || document.documentElement.scrollTop || 0;
        // Never use scrollIntoView on cells[length-1]: X VirtualizedList recycles DOM nodes out of vertical order!
        const nextY = Math.min(maxScrollY, Math.max(highestScrollY, curY) + step);
        if (maxScrollY > 0 && nextY >= maxScrollY && curY >= maxScrollY - 24 && ticks > 1) {
          // Nudge up > 1.5x viewport height so X's bottom IntersectionObserver sentinel genuinely leaves
          // and then re-enters the viewport (a 200px nudge stays inside the viewport and never re-triggers!).
          const backY = Math.max(0, maxScrollY - Math.max(Math.round(vh * 1.6), 1500));
          window.scrollTo(0, backY);
          try { window.dispatchEvent(new Event('scroll')); } catch (_) {}
          setTimeout(() => {
            if (Number(window.__qyxEpoch || 0) === reqEpoch) {
              const latestMax = Math.max(0, ((document.documentElement || document.body)?.scrollHeight || 0) - vh);
              window.scrollTo(0, latestMax);
              highestScrollY = Math.max(highestScrollY, latestMax);
              try { window.dispatchEvent(new Event('scroll')); } catch (_) {}
            }
          }, 120);
        } else {
          window.scrollTo(0, nextY);
          highestScrollY = Math.max(highestScrollY, nextY);
          try { window.dispatchEvent(new Event('scroll')); } catch (_) {}
        }
        const scrollable = document.querySelector('[data-testid="dm-conversation-scroller"], [role="log"], [data-testid="DMDrawer"], main [style*="overflow"]');
        if (scrollable && scrollable.scrollHeight > scrollable.clientHeight + 40) {
          scrollable.scrollTop = Math.min(scrollable.scrollHeight, scrollable.scrollTop + step);
        }
        if (ticks < 12) {
          window.__qyxScrollPump = setTimeout(stepScroll, 180);
        }
      };
      stepScroll();
      const docNow = document.documentElement || document.body;
      return 'pumping:' + Math.round(window.scrollY || 0) + '/' + Math.round(docNow ? docNow.scrollHeight : 0);
    },

    scrollChatOlder() {
      const findScroller = () => {
        const direct = document.querySelector('[data-testid="dm-message-scroller"]');
        if (direct && direct.scrollHeight > direct.clientHeight + 20) return direct;
        const list = document.querySelector('[data-testid="dm-message-list"], [role="log"]');
        if (list) {
          if (list.scrollHeight > list.clientHeight + 20) return list;
          for (let cur = list.parentElement; cur && cur !== document.body; cur = cur.parentElement) {
            const ov = getComputedStyle(cur).overflowY;
            if (/auto|scroll/.test(ov) && cur.scrollHeight > cur.clientHeight + 20) return cur;
          }
        }
        return direct || list || null;
      };
      const el = findScroller();
      if (!el || el.clientHeight <= 0) {
        return JSON.stringify({ ok: false, scrolled: false, atTop: true, scrollTop: 0, scrollHeight: 0, clientHeight: 0 });
      }
      const style = getComputedStyle(el);
      const colReverse = style.flexDirection === 'column-reverse';
      const maxSpan = Math.max(0, el.scrollHeight - el.clientHeight);
      const step = Math.max(Math.round(el.clientHeight * 0.72), 320);
      const before = el.scrollTop;
      if (colReverse) {
        // In column-reverse, scrollTop starts near 0 (bottom) and grows negative toward older messages.
        const target = Math.max(-maxSpan, before - step);
        el.scrollTop = target;
        try { el.dispatchEvent(new Event('scroll', { bubbles: false })); } catch (_) {}
        const after = el.scrollTop;
        const atTop = Math.abs(after) >= maxSpan - 16 || maxSpan <= 20;
        return JSON.stringify({ ok: true, scrolled: Math.abs(after - before) > 8, atTop, scrollTop: after, scrollHeight: el.scrollHeight, clientHeight: el.clientHeight });
      }
      const target = Math.max(0, before - step);
      el.scrollTop = target;
      try { el.dispatchEvent(new Event('scroll', { bubbles: false })); } catch (_) {}
      const after = el.scrollTop;
      const atTop = after <= 16 || maxSpan <= 20;
      return JSON.stringify({ ok: true, scrolled: Math.abs(after - before) > 8, atTop, scrollTop: after, scrollHeight: el.scrollHeight, clientHeight: el.clientHeight });
    },

    scrollChatBottom() {
      const direct = document.querySelector('[data-testid="dm-message-scroller"]');
      const list = document.querySelector('[data-testid="dm-message-list"], [role="log"]');
      let el = direct && direct.scrollHeight > direct.clientHeight + 20 ? direct : null;
      if (!el && list) {
        if (list.scrollHeight > list.clientHeight + 20) el = list;
        else {
          for (let cur = list.parentElement; cur && cur !== document.body; cur = cur.parentElement) {
            if (/auto|scroll/.test(getComputedStyle(cur).overflowY) && cur.scrollHeight > cur.clientHeight + 20) {
              el = cur;
              break;
            }
          }
        }
      }
      if (!el) return 'missing';
      const colReverse = getComputedStyle(el).flexDirection === 'column-reverse';
      el.scrollTop = colReverse ? 0 : el.scrollHeight;
      try { el.dispatchEvent(new Event('scroll', { bubbles: false })); } catch (_) {}
      return 'ok';
    },

    scrollTop() {
      if (window.__qyxScrollPump) {
        clearTimeout(window.__qyxScrollPump);
        window.__qyxScrollPump = 0;
      }
      window.scrollTo(0, 0);
      return 'ok';
    },

    advanceVideoFeed() {
      const immersive = /\/mediaViewer\/?$/i.test(location.pathname);
      let scroller = document.querySelector('[data-testid="vss-scroll-view"]:has([data-testid^="cellInnerDiv-tweet-"])') ||
        document.querySelector('[data-testid="vss-scroll-view"]');
      if (!scroller && immersive) {
        const card = document.querySelector('[data-testid="modalContainer"] [data-testid^="cellInnerDiv-tweet-"], ' +
          '[role="dialog"] [data-testid^="cellInnerDiv-tweet-"]');
        scroller = card ? card.parentElement : null;
        while (scroller && !(/auto|scroll/.test(getComputedStyle(scroller).overflowY) &&
            scroller.scrollHeight > scroller.clientHeight + 20)) {
          scroller = scroller.parentElement;
        }
      }
      if (scroller && scroller.clientHeight > 0) {
        const before = scroller.scrollTop;
        const cards = Array.from(scroller.querySelectorAll('[data-testid^="cellInnerDiv-tweet-"]'));
        if (cards.length > 0) {
          try { cards[cards.length - 1].scrollIntoView({ block: 'end', behavior: 'instant' }); } catch (_) {}
        }
        const step = Math.max(scroller.clientHeight, 700);
        const maxTop = Math.max(0, scroller.scrollHeight - scroller.clientHeight);
        if (scroller.scrollTop <= before + 10) {
          scroller.scrollTop = Math.min(maxTop, before + step);
        }
        if (scroller.scrollTop < maxTop) {
          scroller.scrollBy({ top: step, behavior: 'instant' });
        }
        return scroller.scrollTop > before ? 'scrolled-vss' : 'vss-at-end';
      }
      if (immersive) return 'vss-missing';
      const beforeY = window.scrollY || document.documentElement.scrollTop || 0;
      window.scrollBy(0, Math.max(window.innerHeight * 1.6, 1000));
      const afterY = window.scrollY || document.documentElement.scrollTop || 0;
      return afterY > beforeY ? 'scrolled-page' : 'page-at-end';
    },

    interact(postId, kind, desired) {
      if (!/^\d{1,24}$/.test(String(postId || ''))) return 'invalid';
      const articles = Array.from(document.querySelectorAll('article[data-testid="tweet"], article'));
      const target = articles.find((art) =>
        Array.from(art.querySelectorAll('a[href*="/status/"]')).some((a) => {
          if (a.closest('[data-testid="quoteTweet"], [data-testid="tweetText"]')) return false;
          const m = /\/status\/(\d{1,24})(?:$|\/)/.exec(a.getAttribute('href') || '');
          return m && m[1] === postId;
        })
      );
      if (!target) return 'missing';
      const findOwn = (sel) => {
        const els = target.querySelectorAll(sel);
        for (const el of els) {
          if (!el.closest('[data-testid="quoteTweet"]')) return el;
        }
        return null;
      };
      const selectorMap = {
        like: desired ? '[data-testid="like"]' : '[data-testid="unlike"]',
        repost: desired ? '[data-testid="retweet"]' : '[data-testid="unretweet"]',
        bookmark: desired ? '[data-testid="bookmark"]' : '[data-testid="removeBookmark"]'
      };
      const oppositeMap = {
        like: desired ? '[data-testid="unlike"]' : '[data-testid="like"]',
        repost: desired ? '[data-testid="unretweet"]' : '[data-testid="retweet"]',
        bookmark: desired ? '[data-testid="removeBookmark"]' : '[data-testid="bookmark"]'
      };
      if (findOwn(oppositeMap[kind])) return 'confirmed';
      const btn = findOwn(selectorMap[kind]);
      if (!btn) return 'missing';
      btn.click();
      if (kind === 'repost') {
        let tries = 0;
        const confirmPoll = () => {
          const confirm = document.querySelector('[data-testid="retweetConfirm"], [data-testid="unretweetConfirm"]');
          if (confirm) {
            confirm.click();
            return;
          }
          if (++tries < 12) setTimeout(confirmPoll, 65);
        };
        setTimeout(confirmPoll, 60);
      }
      return 'clicked';
    },

    interactAsync(reqId, postId, kind, desired) {
      const done = (status) => emit({ kind: 'interact-result', reqId, status, postId, action: kind, desired: !!desired });
      if (!/^\d{1,24}$/.test(String(postId || ''))) {
        done('invalid');
        return 'invalid';
      }
      const quoteSel = '[data-testid="quoteTweet"], [role="link"]:not(a):has([data-testid="User-Name"]), [data-testid="tweetText"]';
      const articles = Array.from(document.querySelectorAll('article[data-testid="tweet"], article'));
      const matchesPostId = (art, requireTime) => {
        const sel = requireTime ? 'a[href*="/status/"]:has(time)' : 'a[href*="/status/"]';
        return Array.from(art.querySelectorAll(sel)).some((a) => {
          if (a.closest(quoteSel)) return false;
          const m = /\/status\/(\d{1,24})(?:$|\/)/.exec(a.getAttribute('href') || '');
          return m && m[1] === postId;
        });
      };
      const target = articles.find((art) => matchesPostId(art, true)) || articles.find((art) => matchesPostId(art, false));
      const findOwn = (sel) => {
        if (!target) return null;
        const els = target.querySelectorAll(sel);
        for (const el of els) {
          if (!el.closest('[data-testid="quoteTweet"], [role="link"]:not(a):has([data-testid="User-Name"])')) return el;
        }
        return null;
      };
      const selectorMap = {
        like: desired ? '[data-testid="like"]' : '[data-testid="unlike"]',
        repost: desired ? '[data-testid="retweet"]' : '[data-testid="unretweet"]',
        bookmark: desired ? '[data-testid="bookmark"]' : '[data-testid="removeBookmark"]'
      };
      const oppositeMap = {
        like: desired ? '[data-testid="unlike"]' : '[data-testid="like"]',
        repost: desired ? '[data-testid="unretweet"]' : '[data-testid="retweet"]',
        bookmark: desired ? '[data-testid="removeBookmark"]' : '[data-testid="bookmark"]'
      };
      if (findOwn(oppositeMap[kind])) {
        done('confirmed');
        return 'confirmed';
      }
      const btn = findOwn(selectorMap[kind]);
      if (btn) {
        btn.click();
        if (kind === 'repost') {
          let tries = 0;
          const confirmPoll = () => {
            const confirm = document.querySelector(desired ? '[data-testid="retweetConfirm"]' : '[data-testid="unretweetConfirm"]');
            if (confirm) {
              confirm.click();
              done('clicked');
              return;
            }
            if (++tries < 14) {
              setTimeout(confirmPoll, 65);
            } else {
              fallbackApiInteract(postId, kind, desired).then(done).catch(() => done('missing'));
            }
          };
          setTimeout(confirmPoll, 60);
          return 'pending';
        }
        done('clicked');
        return 'clicked';
      }
      fallbackApiInteract(postId, kind, desired).then(done).catch(() => done('missing'));
      return 'pending';
    }
  };
})();
