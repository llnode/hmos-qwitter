import crypto from 'node:crypto';
import { readFileSync } from 'node:fs';
import { firefox } from 'playwright';
import { getNormalizers, hydratePostList, serializeReplyNode } from './normalizerLoader.mjs';
import {
  buildQwitterDeepLink,
  dispatchPush,
  exchangeQidAuthCode,
  shouldNotifyItem,
} from './pushDispatcher.mjs';
import {
  DM_MSGS_PER_CONV_MAX,
  FEED_MAX_POSTS_PER_TAB,
  OTHER_PROFILE_TAB_MAX,
  OWN_PROFILE_TAB_MAX,
} from './store.mjs';
import { CloudBrowserTranslator, normalizeTargetLanguage } from './translator.mjs';

const X_ORIGIN = 'https://x.com';
const X_PUBLIC_BEARER =
  'Bearer AAAAAAAAAAAAAAAAAAAAANRILgAAAAAAnNwIzUejRCOuH5E6I8xnZz4puTs%3D1Zv7ttfk8LF81IUq16cHjhLTvJu4FA33AGWWjCpTnA';
const HTTP_UA =
  'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/135.0.0.0 Safari/537.36';

const DM_COMMON_QUERY =
  'nsfw_filtering_enabled=false&filter_low_quality=false&include_quality=all&include_profile_interstitial_type=1' +
  '&dm_secret_conversations_enabled=false&krs_registration_enabled=true&cards_platform=Web-12&include_cards=1' +
  '&include_ext_alt_text=true&include_ext_limited_action_results=true&include_quote_count=true&include_reply_count=1' +
  '&tweet_mode=extended&include_ext_views=true&supports_reactions=true&include_ext_edit_control=true';

const GUIDE_COMMON_QUERY =
  'include_profile_interstitial_type=1&include_blocking=1&include_blocked_by=1&include_followed_by=1' +
  '&include_want_retweets=1&include_mute_edge=1&include_can_dm=1&include_can_media_tag=1' +
  '&include_ext_is_blue_verified=1&include_ext_verified_type=1&include_ext_profile_image_shape=1' +
  '&skip_status=1&cards_platform=Web-12&include_cards=1&include_ext_alt_text=true' +
  '&include_ext_limited_action_results=true&include_quote_count=true&include_reply_count=1' +
  '&tweet_mode=extended&include_ext_views=true&include_entities=true&include_user_entities=true' +
  '&include_ext_media_color=true&include_ext_media_availability=true&include_ext_sensitive_media_warning=true' +
  '&send_error_codes=true&simple_quoted_tweet=true&count=25&include_page_configuration=true&entity_tokens=false';

const EXPLORE_TABS_META = [
  { id: 'for_you', label: '为你推荐' },
  { id: 'trending', label: '趋势' },
  { id: 'news', label: '新闻' },
  { id: 'sports', label: '体育' },
  { id: 'entertainment', label: '娱乐' },
];

function extractDmConversationTimelineMeta(bodyText) {
  try {
    const parsed = JSON.parse(bodyText);
    const ct = parsed?.conversation_timeline;
    if (!ct || typeof ct !== 'object') return null;
    return {
      status: String(ct.status || ''),
      minEntryId: String(ct.min_entry_id || ''),
      maxEntryId: String(ct.max_entry_id || ''),
      entriesCount: Array.isArray(ct.entries) ? ct.entries.length : 0,
    };
  } catch {
    return null;
  }
}

function compareNumericId(a, b) {
  const sa = String(a || '').replace(/[^0-9]/g, '');
  const sb = String(b || '').replace(/[^0-9]/g, '');
  if (!sa && !sb) return 0;
  if (!sa) return 1;
  if (!sb) return -1;
  try {
    const ba = BigInt(sa);
    const bb = BigInt(sb);
    return ba < bb ? -1 : (ba > bb ? 1 : 0);
  } catch {
    return sa.localeCompare(sb);
  }
}

function decrementNumericId(idStr) {
  const clean = String(idStr || '').replace(/[^0-9]/g, '');
  if (!clean) return '';
  try {
    const n = BigInt(clean);
    if (n <= 1n) return '';
    return (n - 1n).toString();
  } catch {
    return '';
  }
}

function decodeSearchQueryFromUrl(rawUrl, fallback = '') {
  const u = String(rawUrl || '').trim();
  if (u) {
    try {
      const m = u.match(/[?&]q(?:uery)?=([^&#]+)/i);
      if (m && m[1]) {
        return decodeURIComponent(m[1].replace(/\+/g, ' ')).trim();
      }
    } catch {}
  }
  return String(fallback || '').trim();
}

function parseGuideExploreJson(rawText) {
  const trends = [];
  let hero = null;
  let sectionTitle = '';
  let parsed;
  try {
    parsed = JSON.parse(rawText);
  } catch {
    return { sectionTitle, hero, trends };
  }
  const instructions = Array.isArray(parsed?.timeline?.instructions) ? parsed.timeline.instructions : [];
  const entries = [];
  for (const ins of instructions) {
    if (Array.isArray(ins?.addEntries?.entries)) entries.push(...ins.addEntries.entries);
    if (ins?.replaceEntry?.entry) entries.push(ins.replaceEntry.entry);
  }

  let autoRank = 1;
  const pushTrend = (rawTrend, entryId = '') => {
    if (!rawTrend || typeof rawTrend !== 'object') return;
    if (rawTrend.promotedMetadata) return; // skip ads
    const title = String(rawTrend.name || '').trim();
    if (!title) return;
    const rankNum = Number(rawTrend.rank) || autoRank++;
    const metaObj = rawTrend.trendMetadata || {};
    const category = String(metaObj.domainContext || '').trim();
    const metaDesc = String(metaObj.metaDescription || '').trim();
    const grouped = Array.isArray(rawTrend.groupedTrends)
      ? rawTrend.groupedTrends.map((g) => String(g?.name || '').trim()).filter(Boolean)
      : [];
    let meta = metaDesc;
    if (!meta && grouped.length > 0) {
      meta = '相关: ' + grouped.slice(0, 3).join(' · ');
    }
    const query = decodeSearchQueryFromUrl(rawTrend.url?.url || metaObj.url?.url || '', title);
    trends.push({
      id: String(entryId || `trend-${rankNum}-${title}`),
      rank: rankNum,
      category: category || '趋势',
      title,
      meta,
      query: query || title,
      thumbnail: '',
    });
  };

  const pushEvent = (ev, entryId = '') => {
    if (!ev || typeof ev !== 'object') return;
    const title = String(ev.title || '').trim();
    if (!title) return;
    const category = String(ev.supportingText || ev.timeString || '热点事件').trim();
    const thumb = String(ev.image?.url || '').trim();
    const query = decodeSearchQueryFromUrl(ev.url?.url || '', title);
    const item = {
      id: String(entryId || `event-${title.slice(0, 24)}`),
      rank: 0,
      category,
      title,
      meta: String(ev.timeString || '').trim(),
      query: query || title,
      thumbnail: thumb,
    };
    if (!hero && thumb) {
      hero = item;
    } else {
      trends.push(item);
    }
  };

  for (const e of entries) {
    const content = e?.content;
    if (!content) continue;
    const single = content.item?.content;
    if (single?.trend) pushTrend(single.trend, e.entryId);
    if (single?.eventSummary) pushEvent(single.eventSummary, e.entryId);
    if (single?.tile?.content?.standard) {
      const st = single.tile.content.standard;
      if (st.title) {
        pushEvent({
          title: st.title,
          supportingText: st.badge?.text || '焦点',
          image: single.tile.image,
          url: single.tile.url,
        }, e.entryId);
      }
    }
    if (content.timelineModule) {
      if (!sectionTitle && content.timelineModule.header?.text) {
        sectionTitle = String(content.timelineModule.header.text).trim();
      }
      const modItems = Array.isArray(content.timelineModule.items) ? content.timelineModule.items : [];
      for (const mi of modItems) {
        const mc = mi?.item?.content;
        if (!mc) continue;
        if (mc.trend) pushTrend(mc.trend, mi.entryId);
        if (mc.eventSummary) pushEvent(mc.eventSummary, mi.entryId);
      }
    }
  }
  return { sectionTitle, hero, trends };
}

function parseExploreSidebarGraphQL(rawText) {
  const trends = [];
  let hero = null;
  let parsed;
  try {
    parsed = JSON.parse(rawText);
  } catch {
    return { hero, trends };
  }
  const instructions = parsed?.data?.explore_sidebar?.timeline?.instructions || [];
  for (const ins of instructions) {
    const entries = Array.isArray(ins?.entries) ? ins.entries : [];
    for (const e of entries) {
      const items = Array.isArray(e?.content?.items) ? e.content.items : [];
      for (const it of items) {
        const c = it?.item?.content || it?.item?.itemContent;
        if (!c || typeof c !== 'object') continue;
        if (c.promotedMetadata || c.promoted_metadata) continue;
        if (c.__typename === 'TimelineTrend' && c.name) {
          const title = String(c.name).trim();
          const meta = String(c.trend_metadata?.meta_description || c.description || '').trim();
          const category = String(c.trend_metadata?.domain_context || '热门趋势').trim();
          const query = decodeSearchQueryFromUrl(c.trend_url?.url || '', title);
          trends.push({
            id: String(it.entry_id || `sidebar-${title}`),
            rank: 0,
            category,
            title,
            meta,
            query: query || title,
            thumbnail: '',
          });
        } else if (c.__typename === 'TimelineEventSummary' && c.title) {
          const title = String(c.title).trim();
          const thumb = String(c.image?.url || '').trim();
          const item = {
            id: String(it.entry_id || `sidebar-ev-${title.slice(0, 20)}`),
            rank: 0,
            category: String(c.supporting_text || '焦点新闻').trim(),
            title,
            meta: String(c.time_string || '').trim(),
            query: decodeSearchQueryFromUrl(c.url?.url || '', title),
            thumbnail: thumb,
          };
          if (!hero && thumb) hero = item;
          else trends.push(item);
        }
      }
    }
  }
  return { hero, trends };
}

function collectReplyTreePosts(nodes, out = []) {
  if (!Array.isArray(nodes)) return out;
  for (const n of nodes) {
    if (!n) continue;
    if (n.post) out.push(n.post);
    if (Array.isArray(n.children) && n.children.length > 0) {
      collectReplyTreePosts(n.children, out);
    }
  }
  return out;
}

function sleep(ms) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

function classifyApiUrl(rawUrl) {
  try {
    const u = new URL(rawUrl);
    const p = u.pathname;
    const gql = p.match(/\/(?:i\/api\/)?graphql\/[^/]+\/([^/?#]+)/);
    if (gql) {
      const op = gql[1];
      if (/^HomeTimeline/i.test(op)) return 'HomeTimeline';
      if (/^HomeLatestTimeline/i.test(op)) return 'HomeLatestTimeline';
      if (/^TweetDetail/i.test(op)) return 'TweetDetail';
      if (/^TweetResultByRestId/i.test(op)) return 'TweetResultByRestId';
      if (/^UserByScreenName/i.test(op)) return 'UserByScreenName';
      if (/^UserTweetsAndReplies|^UserReplies/i.test(op)) return 'UserTweetsAndReplies';
      if (/^UserMedia/i.test(op)) return 'UserMedia';
      if (/^UserHighlights/i.test(op)) return 'UserHighlights';
      if (/^UserTweets|^UserOriginalsTimeline/i.test(op)) return 'UserTweets';
      if (/^SearchTimeline|^SearchByRawQuery/i.test(op)) return 'SearchTimeline';
      if (/^NotificationsTimeline/i.test(op)) return 'NotificationsTimeline';
      if (/^NotificationsVerifiedTimeline/i.test(op)) return 'NotificationsVerifiedTimeline';
      if (/^NotificationsMentionsTimeline/i.test(op)) return 'NotificationsMentionsTimeline';
      if (/^Viewer/i.test(op) || /^earlyActiveUser/i.test(op)) return 'Viewer';
      if (/^ImmersiveMedia/i.test(op)) return 'ImmersiveMedia';
      return op;
    }
    const notif = p.match(/\/(?:i\/api\/)?2\/notifications\/(all|verified|mentions)\.json/i);
    if (notif) return 'NotificationsV2:' + notif[1].toLowerCase();
    if (/\/(?:i\/api\/)?1\.1\/dm\/inbox_initial_state\.json$/i.test(p)) return 'DmInboxInitial';
    if (/\/(?:i\/api\/)?1\.1\/dm\/inbox_timeline\/[^/]+\.json$/i.test(p)) return 'DmInboxTimeline';
    if (/\/(?:i\/api\/)?1\.1\/dm\/conversation\/[^/]+\.json$/i.test(p)) return 'DmConversation';
  } catch {}
  return '';
}

function parseRawCookieHeader(cookieHeader) {
  const cookies = [];
  const parts = String(cookieHeader || '').split(';');
  for (const part of parts) {
    const idx = part.indexOf('=');
    if (idx <= 0) continue;
    const name = part.slice(0, idx).trim();
    const value = part.slice(idx + 1).trim();
    if (!name || !value || name === '__cf_bm') continue;
    cookies.push({
      name,
      value,
      domain: '.x.com',
      path: '/',
      httpOnly: name === 'auth_token',
      secure: true,
      sameSite: 'None',
    });
  }
  return cookies;
}

export function normalizeIncomingCookies(input) {
  if (typeof input === 'string') {
    return parseRawCookieHeader(input);
  }
  if (!Array.isArray(input)) return [];
  const out = [];
  for (const item of input) {
    if (!item || typeof item !== 'object') continue;
    const name = String(item.name || '').trim();
    const value = String(item.value || '').trim();
    if (!name || !value || name === '__cf_bm') continue;
    out.push({
      name,
      value,
      domain: String(item.domain || '.x.com'),
      path: String(item.path || '/'),
      httpOnly: Boolean(item.httpOnly || name === 'auth_token'),
      secure: item.secure !== false,
      sameSite: item.sameSite === 'Lax' || item.sameSite === 'Strict' ? item.sameSite : 'None',
    });
  }
  return out;
}

function readLinuxTreeRssMb() {
  try {
    const selfMb = Math.round(process.memoryUsage().rss / (1024 * 1024));
    const status = readFileSync('/proc/self/status', 'utf8');
    const m = status.match(/VmRSS:\s+(\d+)\s+kB/);
    return m ? Math.round(Number(m[1]) / 1024) : selfMb;
  } catch {
    return Math.round(process.memoryUsage().rss / (1024 * 1024));
  }
}

function profileTabOpName(tab) {
  if (tab === 1) return 'UserTweetsAndReplies';
  if (tab === 2) return 'UserMedia';
  if (tab === 3) return 'UserHighlights';
  return 'UserTweets';
}

export class XBridgeEngine {
  constructor(store, opts = {}) {
    this.store = store;
    this.norm = getNormalizers();
    this.upstreamProxy = String(opts.upstreamProxy || '').trim();
    this.feedPollIntervalSec = Math.max(45, Number(opts.feedPollIntervalSec) || 60);
    this.pushPollIntervalSec = Math.max(30, Number(opts.pushPollIntervalSec) || 60);
    this.maxBrowserRssMb = Math.max(300, Number(opts.maxBrowserRssMb) || 650);

    this.browser = null;
    this.context = null;
    this.page = null;
    this.busy = false;
    this.lockChain = Promise.resolve();
    this.waiters = [];
    this.startedAt = Date.now();
    this.lastActivityAt = Date.now();
    this.lastFeedPollAt = 0;
    this.lastPushPollAt = 0;
    this.lastOwnProfileWarmAt = 0;
    this.ownProfileWarmCursorTab = 0;
    this.feedPollTick = 0;
    this.lastError = '';
    this.browserRestarts = 0;
    this.feedPollTimer = null;
    this.pushPollTimer = null;
    this.watchdogTimer = null;
    this.baselineNotifSynced = false;
    this.baselineDmSynced = false;
    this.bgRefreshInFlight = [false, false];
    this.userIdByHandle = new Map();
    this.cloudLogin = null;
    this.translator = new CloudBrowserTranslator(store);
    this.dmBackfillInFlight = new Set();
    this.exploreRefreshInFlight = new Set();
  }

  startSchedulers() {
    this.stopSchedulers();
    this.baselineNotifSynced = this.store.getNotifications(0, 1).length > 0;
    this.baselineDmSynced = this.store.getDmConversations(1).length > 0;

    // Warm up shortly after container start if session cookies already exist in SQLite
    const cookies = this.store.getCookies();
    if (cookies.some((c) => c.name === 'auth_token')) {
      setTimeout(() => {
        if (this.store.getFeedCount(0) === 0) {
          this.runBackgroundFeedPoll().catch(() => {});
        } else {
          this.warmOwnProfileStep().catch(() => {});
        }
      }, 4000);
    }

    // 1-minute preload loop (Home + Own Profile 4 tabs up to 400 posts/tab)
    this.feedPollTimer = setInterval(() => {
      this.runBackgroundFeedPoll().catch(() => {});
    }, this.feedPollIntervalSec * 1000);

    // Push poll loop (pure HTTP notifications + DM inbox -> Q Push)
    this.pushPollTimer = setInterval(() => {
      this.runBackgroundPushPoll().catch(() => {});
    }, 30 * 1000);

    // Memory & SQLite <1GB budget watchdog
    this.watchdogTimer = setInterval(() => {
      this.runMemoryWatchdog().catch(() => {});
    }, 60 * 1000);
  }

  stopSchedulers() {
    if (this.feedPollTimer) clearInterval(this.feedPollTimer);
    if (this.pushPollTimer) clearInterval(this.pushPollTimer);
    if (this.watchdogTimer) clearInterval(this.watchdogTimer);
    this.feedPollTimer = null;
    this.pushPollTimer = null;
    this.watchdogTimer = null;
  }

  async shutdown() {
    this.stopSchedulers();
    await this.closeBrowser();
  }

  withLock(taskName, fn, timeoutMs = 35000) {
    const run = async () => {
      this.busy = true;
      this.lastActivityAt = Date.now();
      let timer = null;
      try {
        const timeoutPromise = new Promise((_, reject) => {
          timer = setTimeout(() => reject(new Error(`${taskName}_timeout`)), timeoutMs);
        });
        return await Promise.race([fn(), timeoutPromise]);
      } catch (err) {
        this.lastError = `${taskName}: ${err instanceof Error ? err.message : String(err)}`;
        if (this.lastError.includes('_timeout')) {
          await this.closeBrowser().catch(() => {});
        }
        throw err;
      } finally {
        if (timer) clearTimeout(timer);
        this.busy = false;
      }
    };
    const next = this.lockChain.then(run, run);
    this.lockChain = next.catch(() => {});
    return next;
  }

  async closeBrowser() {
    try { if (this.page) await this.page.close(); } catch {}
    try { if (this.context) await this.context.close(); } catch {}
    try { if (this.browser) await this.browser.close(); } catch {}
    this.page = null;
    this.context = null;
    this.browser = null;
  }

  buildHttpHeaders(referer = `${X_ORIGIN}/home`) {
    const cookies = this.store.getCookies();
    const map = {};
    for (const c of cookies) {
      if (c && c.name && c.value && c.name !== '__cf_bm') {
        map[c.name] = c.value;
      }
    }
    if (!map.auth_token || !map.ct0) {
      return null;
    }
    const cookieHdr = Object.entries(map)
      .map(([k, v]) => `${k}=${v}`)
      .join('; ');
    return {
      Authorization: X_PUBLIC_BEARER,
      'x-csrf-token': map.ct0,
      'x-twitter-auth-type': 'OAuth2Session',
      'x-twitter-active-user': 'yes',
      'x-twitter-client-language': 'zh-cn',
      Cookie: cookieHdr,
      'User-Agent': HTTP_UA,
      Referer: referer,
      Origin: X_ORIGIN,
      Accept: '*/*',
    };
  }

  // ── Auto-Capture GraphQL queryId + features + sampleVariables from Firefox traffic ──
  captureGraphqlEndpointFromRequest(req) {
    try {
      const method = req.method().toUpperCase();
      if (method === 'OPTIONS') return;
      const rawUrl = req.url();
      const u = new URL(rawUrl);
      const m = u.pathname.match(/\/(?:i\/api\/)?graphql\/([^/]+)\/([^/?#]+)/);
      if (!m) return;
      const queryId = m[1];
      const rawOp = m[2];
      const normalizedOp = classifyApiUrl(rawUrl) || rawOp;
      let features = null;
      let fieldToggles = null;
      let sampleVariables = null;

      // Always inspect query params (X sometimes sends features/variables in query string even on POST)
      const vParam = u.searchParams.get('variables');
      const fParam = u.searchParams.get('features');
      const tParam = u.searchParams.get('fieldToggles');
      if (vParam) {
        try { sampleVariables = JSON.parse(vParam); } catch {}
      }
      if (fParam) {
        try { features = JSON.parse(fParam); } catch {}
      }
      if (tParam) {
        try { fieldToggles = JSON.parse(tParam); } catch {}
      }

      if (method === 'POST') {
        const postData = req.postData();
        if (postData) {
          try {
            const parsed = JSON.parse(postData);
            if (parsed.variables && typeof parsed.variables === 'object') sampleVariables = parsed.variables;
            if (parsed.features && typeof parsed.features === 'object') features = parsed.features;
            if (parsed.fieldToggles && typeof parsed.fieldToggles === 'object') fieldToggles = parsed.fieldToggles;
          } catch {}
        }
      }

      if (sampleVariables && typeof sampleVariables === 'object') {
        const cleaned = { ...sampleVariables };
        delete cleaned.cursor;
        delete cleaned.seenTweetIds;
        sampleVariables = cleaned;
      }

      const entry = { op: rawOp, queryId, method, features, fieldToggles, sampleVariables };
      this.store.saveGraphqlEndpoint(normalizedOp, entry);
      if (rawOp !== normalizedOp) {
        this.store.saveGraphqlEndpoint(rawOp, entry);
      }
    } catch {}
  }

  mergeVariablesWithSample(sample, overrides) {
    if (!sample || typeof sample !== 'object') {
      return { ...overrides };
    }
    const merged = { ...sample };
    // Map common snake_case / camelCase aliases dynamically based on what X actually expects in sampleVariables
    const aliasPairs = [
      ['screen_name', 'screenName'],
      ['userId', 'restId'],
      ['userId', 'user_id'],
      ['focalTweetId', 'focal_tweet_id'],
      ['rawQuery', 'raw_query'],
    ];
    const overrideCopy = { ...overrides };
    for (const [kA, kB] of aliasPairs) {
      if (kA in overrideCopy && !(kA in sample) && (kB in sample)) {
        overrideCopy[kB] = overrideCopy[kA];
        delete overrideCopy[kA];
      } else if (kB in overrideCopy && !(kB in sample) && (kA in sample)) {
        overrideCopy[kA] = overrideCopy[kB];
        delete overrideCopy[kB];
      }
    }
    for (const [k, v] of Object.entries(overrideCopy)) {
      if (v !== undefined) merged[k] = v;
    }
    return merged;
  }

  async callGraphqlDirect(opKey, variables = {}, { preferPost = false, referer = `${X_ORIGIN}/home`, timeoutMs = 10000 } = {}) {
    const headers = this.buildHttpHeaders(referer);
    if (!headers) return null;
    const endpoints = this.store.getGraphqlEndpoints();
    const spec = endpoints[opKey];
    if (!spec || !spec.queryId) return null;

    const rawOp = spec.op || opKey;
    const usePost = preferPost || spec.method === 'POST';
    const baseUrl = `${X_ORIGIN}/i/api/graphql/${encodeURIComponent(spec.queryId)}/${encodeURIComponent(rawOp)}`;
    const mergedVars = this.mergeVariablesWithSample(spec.sampleVariables, variables);

    try {
      let resp;
      if (usePost) {
        const bodyObj = {
          variables: mergedVars,
          queryId: spec.queryId,
        };
        if (spec.features) bodyObj.features = spec.features;
        if (spec.fieldToggles) bodyObj.fieldToggles = spec.fieldToggles;
        resp = await fetch(baseUrl, {
          method: 'POST',
          headers: { ...headers, 'Content-Type': 'application/json' },
          body: JSON.stringify(bodyObj),
          signal: AbortSignal.timeout(timeoutMs),
        });
      } else {
        const qs = new URLSearchParams();
        qs.set('variables', JSON.stringify(mergedVars));
        if (spec.features) qs.set('features', JSON.stringify(spec.features));
        if (spec.fieldToggles) qs.set('fieldToggles', JSON.stringify(spec.fieldToggles));
        resp = await fetch(`${baseUrl}?${qs.toString()}`, {
          method: 'GET',
          headers,
          signal: AbortSignal.timeout(timeoutMs),
        });
      }
      if (resp.status === 404) {
        // QueryId rotated — evict so Firefox recaptures cleanly
        this.store.deleteGraphqlEndpoint(opKey);
        if (rawOp !== opKey) this.store.deleteGraphqlEndpoint(rawOp);
        return null;
      }
      if (!resp.ok) {
        const errTxt = await resp.text().catch(() => '');
        console.warn(`[qwitter-bridge] direct GQL ${opKey} (${usePost ? 'POST' : 'GET'}) HTTP ${resp.status}: ${errTxt.slice(0, 180)}`);
        return null;
      }
      const bodyText = await resp.text();
      if (!bodyText || bodyText.length < 20) return null;
      return { op: opKey, rawOp, body: bodyText };
    } catch {
      return null;
    }
  }

  async ensurePage() {
    if (this.page && !this.page.isClosed()) {
      return this.page;
    }
    await this.closeBrowser();

    const launchOpts = {
      headless: true,
    };
    if (this.upstreamProxy) {
      launchOpts.proxy = { server: this.upstreamProxy };
    }
    this.browser = await firefox.launch(launchOpts);
    this.context = await this.browser.newContext({
      viewport: { width: 1280, height: 900 },
      locale: 'zh-CN',
      timezoneId: 'Asia/Singapore',
    });

    await this.context.addInitScript(this.norm.xNetHookScript);

    const savedCookies = this.store.getCookies().filter((c) => c && c.name !== '__cf_bm');
    if (savedCookies.length > 0) {
      await this.context.addCookies(savedCookies).catch(() => {});
    }

    await this.context.route('**/*', (route) => {
      const req = route.request();
      const rt = req.resourceType();
      const url = req.url();
      if (rt === 'image' || rt === 'media' || rt === 'font') {
        return route.abort();
      }
      if (/google-analytics|googletagmanager|doubleclick|sentry\.io|ads-api\.x\.com|analytics\.twitter\.com/i.test(url)) {
        return route.abort();
      }
      return route.continue();
    });

    this.page = await this.context.newPage();
    this.page.setDefaultTimeout(20000);
    this.page.on('request', (req) => {
      this.captureGraphqlEndpointFromRequest(req);
    });
    this.page.on('response', (resp) => {
      this.handleNetworkResponse(resp).catch(() => {});
    });
    return this.page;
  }

  async handleNetworkResponse(resp) {
    if (resp.request().method() === 'OPTIONS') return;
    const url = resp.url();
    if (!url.includes('/i/api/') && !url.includes('api.x.com/')) return;
    if (url.includes('/graphql/')) {
      this.captureGraphqlEndpointFromRequest(resp.request());
    }
    const status = resp.status();
    if (status < 200 || status >= 300) return;
    const op = classifyApiUrl(url);
    if (!op) return;
    let bodyText = '';
    try {
      bodyText = await resp.text();
    } catch {
      return;
    }
    if (!bodyText || bodyText.length < 20) return;

    if (op === 'Viewer') {
      try {
        const parsed = JSON.parse(bodyText);
        const userResult =
          parsed?.data?.viewer?.user_results?.result ||
          parsed?.data?.viewer_v2?.user_results?.result;
        const legacy = userResult?.legacy || {};
        const core = userResult?.core || {};
        const handle = String(core.screen_name || legacy.screen_name || '').trim();
        const name = String(core.name || legacy.name || '').trim();
        const avatar = String(userResult?.avatar?.image_url || legacy.profile_image_url_https || '').trim();
        const restId = String(userResult?.rest_id || '').trim();
        if (handle && restId) {
          this.userIdByHandle.set(handle.toLowerCase(), restId);
        }
        if (handle) {
          this.store.setSessionMeta({
            signedIn: true,
            handle,
            name: name || handle,
            avatar,
            lastVerifiedAt: Date.now(),
          });
        }
      } catch {}
    }

    const event = { op, url, body: bodyText, at: Date.now() };
    const remaining = [];
    for (const w of this.waiters) {
      if (w.matcher(event)) {
        w.events.push(event);
        if (w.events.length >= w.minCount) {
          clearTimeout(w.timer);
          w.resolve(w.events);
          continue;
        }
      }
      remaining.push(w);
    }
    this.waiters = remaining;
  }

  waitForApi(matcher, timeoutMs = 15000, minCount = 1) {
    return new Promise((resolve) => {
      const waiter = {
        matcher,
        minCount,
        events: [],
        resolve,
        timer: null,
      };
      waiter.timer = setTimeout(() => {
        this.waiters = this.waiters.filter((w) => w !== waiter);
        resolve(waiter.events);
      }, timeoutMs);
      this.waiters.push(waiter);
    });
  }

  async persistContextCookies() {
    if (!this.context) return;
    try {
      const all = await this.context.cookies(['https://x.com', 'https://twitter.com']);
      const relevant = all.filter(
        (c) => (c.domain.includes('x.com') || c.domain.includes('twitter.com')) && c.name !== '__cf_bm'
      );
      if (relevant.some((c) => c.name === 'auth_token')) {
        this.store.setCookies(relevant);
      }
    } catch {}
  }

  async ensureSignedInSession() {
    const cookies = this.store.getCookies();
    if (!cookies.some((c) => c.name === 'auth_token')) {
      throw new Error('no_session_cookies');
    }
    return await this.ensurePage();
  }

  async probeAuthFromPage(page) {
    try {
      const raw = await page.evaluate(() => {
        if (window.__qyxV2 && typeof window.__qyxV2.readAuth === 'function') {
          return window.__qyxV2.readAuth();
        }
        return '';
      });
      if (raw) {
        const info = JSON.parse(raw);
        if (info.signedOut) {
          this.store.setSessionMeta({ signedIn: false });
          return { signedIn: false, handle: '' };
        }
        if (info.signedIn || info.handle) {
          const patch = { signedIn: true, lastVerifiedAt: Date.now() };
          if (info.handle) patch.handle = info.handle;
          if (info.name) patch.name = info.name;
          if (info.avatar) patch.avatar = info.avatar;
          this.store.setSessionMeta(patch);
          return { signedIn: true, handle: info.handle || '' };
        }
      }
      return { signedIn: false, handle: '' };
    } catch {
      return { signedIn: false, handle: '' };
    }
  }

  async syncSession({ cookies, cookieHeader, handle = '', name = '', avatar = '' }) {
    const normalized = normalizeIncomingCookies(cookies && cookies.length ? cookies : cookieHeader);
    if (!normalized.some((c) => c.name === 'auth_token')) {
      throw new Error('missing_auth_token_cookie');
    }
    return this.withLock('syncSession', async () => {
      this.store.setCookies(normalized);
      this.store.setSessionMeta({
        signedIn: true,
        handle: String(handle || '').replace(/^@/, '').trim(),
        name: String(name || '').trim(),
        avatar: String(avatar || '').trim(),
        syncedAt: Date.now(),
      });
      await this.closeBrowser();
      const page = await this.ensurePage();
      const homeWait = this.waitForApi(
        (ev) => ev.op === 'HomeTimeline' || ev.op === 'HomeLatestTimeline',
        15000,
        1
      );
      await page.goto(`${X_ORIGIN}/home`, { waitUntil: 'domcontentloaded', timeout: 20000 });
      const events = await homeWait;
      await sleep(400);
      await this.probeAuthFromPage(page);
      await this.persistContextCookies();
      let seededCount = 0;
      for (const ev of events) {
        const tab = ev.op === 'HomeLatestTimeline' ? 1 : 0;
        const batch = this.norm.GraphQLNormalizer.parseTimelineGraphQL(ev.op, ev.body);
        if (batch && batch.posts && batch.posts.length > 0) {
          const base = hydratePostList(this.store.getFeedPosts(tab, FEED_MAX_POSTS_PER_TAB, 0), this.norm.FeedModels);
          const merged = this.norm.FeedModels.linkFeedThreads(
            this.norm.FeedModels.mergeFeedLists(base, batch.posts, true, FEED_MAX_POSTS_PER_TAB)
          );
          this.store.replaceFeedPosts(tab, merged, FEED_MAX_POSTS_PER_TAB);
          if (batch.bottomCursor) this.store.setFeedCursor(tab, batch.bottomCursor);
          seededCount = Math.max(seededCount, merged.length);
        }
      }
      this.lastError = '';
      // Trigger async own-profile pre-cache shortly after sync
      setTimeout(() => { this.warmOwnProfileStep().catch(() => {}); }, 3000);
      return {
        session: this.store.getSessionMeta(),
        seededPosts: seededCount,
      };
    });
  }

  async logoutSession() {
    return this.withLock('logoutSession', async () => {
      await this.cancelCloudLoginInternal();
      await this.closeBrowser();
      this.store.clearSession();
      this.baselineNotifSynced = false;
      this.baselineDmSynced = false;
      return { ok: true };
    });
  }

  // ── Cloud X Login on VPS (Zero phone WebView login — consistent desktop Firefox fingerprint & IP) ──
  async cancelCloudLoginInternal() {
    if (this.cloudLogin) {
      if (this.cloudLogin.timer) clearTimeout(this.cloudLogin.timer);
      if (this.cloudLogin.page && !this.cloudLogin.page.isClosed()) {
        await this.cloudLogin.page.close().catch(() => {});
      }
      this.cloudLogin = null;
    }
  }

  async cancelCloudLogin() {
    await this.cancelCloudLoginInternal();
    return { ok: true, status: 'idle' };
  }

  getCloudLoginStatus() {
    if (!this.cloudLogin) {
      const meta = this.store.getSessionMeta();
      return {
        ok: true,
        status: meta.signedIn ? 'signed_in' : 'idle',
        session: meta,
      };
    }
    return {
      ok: true,
      sessionId: this.cloudLogin.id,
      status: this.cloudLogin.status,
      challengeType: this.cloudLogin.challengeType || '',
      prompt: this.cloudLogin.prompt || '',
      message: this.cloudLogin.message || '',
    };
  }

  async inspectCloudLoginState(page) {
    const cookies = await this.context.cookies([X_ORIGIN, 'https://twitter.com']).catch(() => []);
    const hasAuth = cookies.some((c) => c.name === 'auth_token' && c.value);
    const hasCt0 = cookies.some((c) => c.name === 'ct0' && c.value);
    const curUrl = page.url();
    if (hasAuth && hasCt0 && !curUrl.includes('/i/flow/login')) {
      return { state: 'signed_in' };
    }

    const dom = await page.evaluate(() => {
      const visible = (el) => {
        if (!el) return false;
        const r = el.getBoundingClientRect();
        return r.width > 0 && r.height > 0;
      };
      const firstVisible = (sel) => {
        for (const el of document.querySelectorAll(sel)) {
          if (visible(el)) return el;
        }
        return null;
      };
      const captchaEl = firstVisible(
        'iframe[src*="arkose" i], iframe[src*="funcaptcha" i], iframe[src*="captcha" i], iframe[title*="verification" i], iframe[title*="challenge" i], [data-testid*="arkose" i]'
      );
      const pwdEl = firstVisible('input[name="password"], input[type="password"]');
      const userEl = firstVisible('input[autocomplete="username"], input[name="text"]');
      const ocfEl = firstVisible('input[data-testid="ocfEnterTextTextInput"], input[inputmode="numeric"], input[autocomplete="one-time-code"]');
      const heading = Array.from(document.querySelectorAll('h1, [data-testid="ocfEnterTextSubtitle"], [role="heading"]'))
        .filter(visible)
        .map((el) => (el.innerText || el.textContent || '').trim())
        .filter(Boolean)
        .slice(0, 3)
        .join(' — ');
      const alertText = Array.from(document.querySelectorAll('[role="alert"], [data-testid="toast"]'))
        .filter(visible)
        .map((el) => (el.innerText || el.textContent || '').trim())
        .filter(Boolean)
        .join(' ');
      return {
        hasCaptcha: Boolean(captchaEl),
        hasPassword: Boolean(pwdEl),
        hasUsername: Boolean(userEl),
        hasOcfInput: Boolean(ocfEl),
        heading: heading.slice(0, 260),
        alertText: alertText.slice(0, 260),
      };
    }).catch(() => ({
      hasCaptcha: false,
      hasPassword: false,
      hasUsername: false,
      hasOcfInput: false,
      heading: '',
      alertText: '',
    }));

    if (hasAuth && hasCt0 && !dom.hasPassword && !dom.hasOcfInput && !dom.hasCaptcha) {
      return { state: 'signed_in' };
    }
    // Strictly stop if X presents a CAPTCHA / Arkose human verification challenge (never attempt to bypass)
    if (dom.hasCaptcha || /arkose|funcaptcha|authenticate your account|prove you.?re human/i.test(dom.heading)) {
      return {
        state: 'captcha_required',
        prompt: dom.heading || 'X 要求完成人机验证（CAPTCHA）',
        message: 'X 触发了人机验证（CAPTCHA），服务端无法自动完成；请改用本机登录后同步 Cookie，或稍后重试。',
      };
    }
    if (dom.hasPassword) {
      return { state: 'password', prompt: dom.heading, alertText: dom.alertText };
    }
    if (dom.hasOcfInput) {
      const lower = (dom.heading || '').toLowerCase();
      const is2fa = /code|验证码|驗證碼|two-factor|2fa|authenticator|email|短信|sms|确认码|確認碼/.test(lower);
      return {
        state: 'challenge',
        challengeType: is2fa ? '2fa' : 'verify_identifier',
        prompt: dom.heading || (is2fa ? '请输入 X 发送的二次验证码' : '请输入你的 X 用户名、邮箱或手机号完成验证'),
        alertText: dom.alertText,
      };
    }
    if (dom.hasUsername) {
      return { state: 'username', prompt: dom.heading, alertText: dom.alertText };
    }
    if (dom.alertText) {
      return { state: 'error', message: dom.alertText };
    }
    return { state: 'loading', prompt: dom.heading };
  }

  async waitCloudLoginTransition(page, timeoutMs = 12000, prevState = '') {
    const deadline = Date.now() + timeoutMs;
    let last = { state: 'loading' };
    while (Date.now() < deadline) {
      last = await this.inspectCloudLoginState(page);
      if (last.state === 'signed_in' || last.state === 'captcha_required') {
        return last;
      }
      if (last.state !== 'loading' && (last.state !== prevState || last.alertText)) {
        return last;
      }
      await sleep(450);
    }
    return last;
  }

  async clickLoginNextButton(page) {
    const clicked = await page.evaluate(() => {
      const candidates = Array.from(document.querySelectorAll('button, [role="button"]'));
      const isMatch = (txt) => /^(next|log in|sign in|confirm|submit|continue|下一步|登录|登入|确认|提交|继续)$/i.test(txt);
      const priority = [
        document.querySelector('[data-testid="LoginForm_Login_Button"]'),
        document.querySelector('[data-testid="ocfEnterTextNextButton"]'),
      ].filter(Boolean);
      for (const el of priority) {
        if (!el.disabled) {
          el.click();
          return true;
        }
      }
      for (const btn of candidates) {
        const txt = (btn.innerText || btn.textContent || '').trim();
        if (isMatch(txt) && !btn.disabled) {
          btn.click();
          return true;
        }
      }
      return false;
    }).catch(() => false);
    if (!clicked) {
      await page.keyboard.press('Enter').catch(() => {});
    }
  }

  async finalizeCloudLoginSuccess(loginPage) {
    await this.persistContextCookies();
    const cookies = this.store.getCookies();
    const hasAuth = cookies.some((c) => c.name === 'auth_token' && c.value);
    if (!hasAuth) {
      throw new Error('cloud_login_no_auth_cookie');
    }
    if (!loginPage.url().startsWith(`${X_ORIGIN}/home`)) {
      await loginPage.goto(`${X_ORIGIN}/home`, { waitUntil: 'domcontentloaded', timeout: 15000 }).catch(() => {});
      await sleep(1500);
    }
    await this.probeAuthFromPage(loginPage);
    await this.persistContextCookies();

    if (this.page && this.page !== loginPage && !this.page.isClosed()) {
      await this.page.close().catch(() => {});
    }
    this.page = loginPage;
    if (this.cloudLogin?.timer) clearTimeout(this.cloudLogin.timer);
    this.cloudLogin = null;

    let seededCount = 0;
    try {
      const homeWait = this.waitForApi(
        (ev) => ev.op === 'HomeTimeline' || ev.op === 'HomeLatestTimeline',
        8000,
        1
      );
      await this.page.goto(`${X_ORIGIN}/home`, { waitUntil: 'domcontentloaded', timeout: 18000 });
      const events = await homeWait;
      for (const ev of events) {
        const tab = ev.op === 'HomeLatestTimeline' ? 1 : 0;
        const batch = this.norm.GraphQLNormalizer.parseTimelineGraphQL(ev.op, ev.body);
        if (batch && batch.posts && batch.posts.length > 0) {
          this.store.replaceFeedPosts(tab, batch.posts, FEED_MAX_POSTS_PER_TAB);
          if (batch.bottomCursor) this.store.setFeedCursor(tab, batch.bottomCursor);
          seededCount += batch.posts.length;
        }
      }
    } catch {}
    await this.probeAuthFromPage(this.page);
    await this.persistContextCookies();
    setTimeout(() => { this.warmOwnProfileStep().catch(() => {}); }, 3000);
    return {
      ok: true,
      status: 'signed_in',
      session: this.store.getSessionMeta(),
      seededPosts: seededCount,
    };
  }

  async startCloudLogin({ identifier = '', password = '' } = {}) {
    const cleanId = String(identifier || '').trim();
    const cleanPwd = String(password || '');
    if (!cleanId) throw new Error('missing_identifier');
    if (!cleanPwd) throw new Error('missing_password');

    return this.withLock('cloudLogin:start', async () => {
      await this.cancelCloudLoginInternal();
      await this.ensurePage();
      await this.context.clearCookies().catch(() => {});

      const loginPage = await this.context.newPage();
      loginPage.setDefaultTimeout(20000);
      loginPage.on('request', (req) => this.captureGraphqlEndpointFromRequest(req));
      loginPage.on('response', (resp) => { this.handleNetworkResponse(resp).catch(() => {}); });

      const sessionId = 'cl_' + Date.now().toString(36) + '_' + Math.random().toString(36).slice(2, 8);
      const timer = setTimeout(() => {
        if (this.cloudLogin && this.cloudLogin.id === sessionId) {
          this.cancelCloudLoginInternal().catch(() => {});
        }
      }, 5 * 60 * 1000);
      this.cloudLogin = {
        id: sessionId,
        page: loginPage,
        pendingPassword: cleanPwd,
        status: 'in_progress',
        challengeType: '',
        prompt: '',
        message: '',
        timer,
      };

      try {
        await loginPage.goto(`${X_ORIGIN}/i/flow/login`, { waitUntil: 'domcontentloaded', timeout: 22000 });
        let st = await this.waitCloudLoginTransition(loginPage, 14000, 'loading');
        if (st.state === 'captcha_required') {
          await this.cancelCloudLoginInternal();
          return { ok: false, status: 'captcha_required', message: st.message, prompt: st.prompt };
        }
        if (st.state === 'signed_in') {
          return await this.finalizeCloudLoginSuccess(loginPage);
        }
        if (st.state !== 'username') {
          await this.cancelCloudLoginInternal();
          return { ok: false, status: 'error', message: st.message || '未能加载 X 登录输入框，请稍后重试' };
        }

        const userInput = loginPage.locator('input[autocomplete="username"], input[name="text"]').first();
        await userInput.fill(cleanId);
        await sleep(200);
        await this.clickLoginNextButton(loginPage);

        st = await this.waitCloudLoginTransition(loginPage, 12000, 'username');
        if (st.alertText && st.state === 'username') {
          await this.cancelCloudLoginInternal();
          return { ok: false, status: 'error', message: st.alertText };
        }
        if (st.state === 'captcha_required') {
          await this.cancelCloudLoginInternal();
          return { ok: false, status: 'captcha_required', message: st.message, prompt: st.prompt };
        }
        if (st.state === 'challenge') {
          this.cloudLogin.status = 'challenge';
          this.cloudLogin.challengeType = st.challengeType;
          this.cloudLogin.prompt = st.prompt;
          return {
            ok: true,
            status: 'challenge',
            sessionId,
            challengeType: st.challengeType,
            prompt: st.prompt,
          };
        }
        if (st.state === 'password') {
          return await this.submitPasswordInCloudLogin(loginPage, sessionId, cleanPwd);
        }
        if (st.state === 'signed_in') {
          return await this.finalizeCloudLoginSuccess(loginPage);
        }
        await this.cancelCloudLoginInternal();
        return { ok: false, status: 'error', message: st.alertText || st.message || 'X 登录进入未知状态，请重试' };
      } catch (err) {
        await this.cancelCloudLoginInternal();
        throw err;
      }
    });
  }

  async submitPasswordInCloudLogin(loginPage, sessionId, password) {
    const pwdInput = loginPage.locator('input[name="password"], input[type="password"]').first();
    await pwdInput.fill(password);
    if (this.cloudLogin && this.cloudLogin.id === sessionId) {
      this.cloudLogin.pendingPassword = '';
    }
    await sleep(200);
    await this.clickLoginNextButton(loginPage);

    const st = await this.waitCloudLoginTransition(loginPage, 14000, 'password');
    if (st.state === 'signed_in') {
      return await this.finalizeCloudLoginSuccess(loginPage);
    }
    if (st.state === 'captcha_required') {
      await this.cancelCloudLoginInternal();
      return { ok: false, status: 'captcha_required', message: st.message, prompt: st.prompt };
    }
    if (st.state === 'challenge') {
      if (this.cloudLogin && this.cloudLogin.id === sessionId) {
        this.cloudLogin.status = 'challenge';
        this.cloudLogin.challengeType = st.challengeType;
        this.cloudLogin.prompt = st.prompt;
      }
      return {
        ok: true,
        status: 'challenge',
        sessionId,
        challengeType: st.challengeType,
        prompt: st.prompt,
      };
    }
    if (st.alertText || st.state === 'password' || st.state === 'error') {
      await this.cancelCloudLoginInternal();
      return { ok: false, status: 'error', message: st.alertText || st.message || '账号或密码错误，请检查后重试' };
    }
    await this.cancelCloudLoginInternal();
    return { ok: false, status: 'error', message: '登录未能完成，请稍后重试' };
  }

  async submitCloudLoginChallenge({ sessionId = '', answer = '' } = {}) {
    const cleanAnswer = String(answer || '').trim();
    if (!cleanAnswer) throw new Error('missing_challenge_answer');
    return this.withLock('cloudLogin:submit', async () => {
      if (!this.cloudLogin || !this.cloudLogin.page || this.cloudLogin.page.isClosed()) {
        throw new Error('cloud_login_session_expired');
      }
      if (sessionId && this.cloudLogin.id !== sessionId) {
        throw new Error('cloud_login_session_mismatch');
      }
      const loginPage = this.cloudLogin.page;
      const sid = this.cloudLogin.id;
      const ocfInput = loginPage.locator('input[data-testid="ocfEnterTextTextInput"], input[inputmode="numeric"], input[autocomplete="one-time-code"]').first();
      await ocfInput.fill(cleanAnswer);
      await sleep(200);
      await this.clickLoginNextButton(loginPage);

      const st = await this.waitCloudLoginTransition(loginPage, 14000, 'challenge');
      if (st.state === 'signed_in') {
        return await this.finalizeCloudLoginSuccess(loginPage);
      }
      if (st.state === 'captcha_required') {
        await this.cancelCloudLoginInternal();
        return { ok: false, status: 'captcha_required', message: st.message, prompt: st.prompt };
      }
      if (st.state === 'password' && this.cloudLogin?.pendingPassword) {
        return await this.submitPasswordInCloudLogin(loginPage, sid, this.cloudLogin.pendingPassword);
      }
      if (st.state === 'challenge') {
        this.cloudLogin.status = 'challenge';
        this.cloudLogin.challengeType = st.challengeType;
        this.cloudLogin.prompt = st.prompt;
        return {
          ok: true,
          status: 'challenge',
          sessionId: sid,
          challengeType: st.challengeType,
          prompt: st.alertText ? `${st.alertText} — ${st.prompt}` : st.prompt,
        };
      }
      await this.cancelCloudLoginInternal();
      return { ok: false, status: 'error', message: st.alertText || st.message || '验证未通过，请重新发起登录' };
    });
  }

  // ── QID Push Sync & Dedicated VPS Token Exchange ────────────────────
  syncQidPushState({ qidSub = '', qidEmail = '', qidName = '', qidIdToken = '', qidAccessToken = '', expiresAtMs = 0, autoEnablePush = false } = {}) {
    const cleanSub = String(qidSub || '').trim();
    if (!cleanSub) throw new Error('missing_qid_sub');
    const cur = this.store.getQidPushTokens();
    const patch = {
      sub: cleanSub,
      email: String(qidEmail || cur.email || '').trim(),
      name: String(qidName || cur.name || '').trim(),
    };
    if (qidIdToken) patch.idToken = String(qidIdToken).trim();
    if (qidAccessToken) patch.accessToken = String(qidAccessToken).trim();
    if (expiresAtMs > 0) patch.expiresAtMs = Number(expiresAtMs);
    this.store.setQidPushTokens(patch);
    const cfgPatch = {
      qidSub: cleanSub,
      qidEmail: patch.email,
      qidName: patch.name,
      provider: 'qpush',
    };
    if (autoEnablePush) {
      cfgPatch.enabled = true;
    }
    const nextCfg = this.store.setPushConfig(cfgPatch);
    return {
      ok: true,
      qidSub: cleanSub,
      pushEnabled: nextCfg.enabled,
      hasRefreshToken: Boolean(this.store.getQidPushTokens().refreshToken),
      appSecretConfigured: Boolean(String(process.env.QPUSH_APP_SECRET || '').trim()),
    };
  }

  async exchangeVpsQidAuthCode({ code, codeVerifier, redirectUri = 'qwitter://auth/callback', autoEnablePush = true } = {}) {
    if (!code || !codeVerifier) throw new Error('missing_qid_auth_code');
    const exchanged = await exchangeQidAuthCode({
      code,
      codeVerifier,
      redirectUri,
      issuer: process.env.QID_ISSUER || 'https://account.qabc.net',
    });
    this.store.setQidPushTokens(exchanged);
    const cfg = this.store.setPushConfig({
      enabled: autoEnablePush !== false,
      provider: 'qpush',
      qpushMode: 'auto',
      qidSub: exchanged.sub,
      qidEmail: exchanged.email,
      qidName: exchanged.name,
    });
    return {
      ok: true,
      qidSub: exchanged.sub,
      qidEmail: exchanged.email,
      qidName: exchanged.name,
      hasRefreshToken: Boolean(exchanged.refreshToken),
      pushEnabled: cfg.enabled,
    };
  }

  async dispatchConfiguredPush(messageObj, overrideCfg = null) {
    const cfg = overrideCfg || this.store.getPushConfig();
    const qidTokens = this.store.getQidPushTokens();
    return dispatchPush(cfg, messageObj, {
      qidTokens,
      onQidTokensUpdated: (refreshed) => {
        this.store.setQidPushTokens({
          accessToken: refreshed.accessToken,
          idToken: refreshed.idToken,
          refreshToken: refreshed.refreshToken,
          expiresAtMs: refreshed.expiresAtMs,
        });
      },
      env: process.env,
    });
  }

  // ── Cloud Browser Translation (zero CAPTCHA, SQLite cached) ────────
  rememberPreferredTranslateLang(rawLang) {
    const clean = normalizeTargetLanguage(rawLang);
    if (clean) {
      const prev = this.store.getKv('preferred_translate_lang', '');
      if (prev !== clean) {
        this.store.setKv('preferred_translate_lang', clean);
      }
    }
    return clean;
  }

  enrichPostsWithTranslation(posts, rawLang, warmMissing = true) {
    const cleanLang = this.rememberPreferredTranslateLang(rawLang);
    if (!cleanLang || !Array.isArray(posts) || posts.length === 0) return;
    const missing = this.translator.applyCachedTranslationsToPosts(posts, cleanLang);
    if (warmMissing && missing.length > 0) {
      this.translator.warmTranslationsAsync(missing, cleanLang);
    }
  }

  enrichThreadWithTranslation(threadPayload, rawLang, warmMissing = true) {
    const cleanLang = this.rememberPreferredTranslateLang(rawLang);
    if (!cleanLang || !threadPayload) return;
    const allPosts = [];
    if (threadPayload.focal) allPosts.push(threadPayload.focal);
    if (Array.isArray(threadPayload.ancestors)) allPosts.push(...threadPayload.ancestors);
    if (Array.isArray(threadPayload.roots)) collectReplyTreePosts(threadPayload.roots, allPosts);
    if (allPosts.length > 0) {
      this.enrichPostsWithTranslation(allPosts, cleanLang, warmMissing);
    }
  }

  async translatePosts({ items = [], targetLang = '' } = {}) {
    const cleanLang = this.rememberPreferredTranslateLang(targetLang);
    if (!cleanLang) throw new Error('invalid_target_lang');
    return await this.translator.translateItems(items, cleanLang);
  }

  async translateTweetById(tweetId, targetLang, fallbackText = '') {
    const cleanId = String(tweetId || '').replace(/[^0-9]/g, '');
    const cleanLang = this.rememberPreferredTranslateLang(targetLang);
    if (!cleanId) throw new Error('invalid_tweet_id');
    if (!cleanLang) throw new Error('invalid_target_lang');

    let text = String(fallbackText || '').trim();
    if (!text) {
      const byTweet = this.store.getTranslationByTweetId(cleanId, cleanLang);
      if (byTweet) {
        return {
          ok: true,
          id: cleanId,
          translation: byTweet.sameLanguage ? '' : byTweet.translatedText,
          translationLanguage: cleanLang,
          sourceLanguage: byTweet.sourceLang,
          sameLanguage: byTweet.sameLanguage,
          fromCache: true,
        };
      }
      text = this.store.findCachedPostBody(cleanId);
    }
    if (!text) {
      const detail = await this.fetchTweetDetail(cleanId, { refresh: false }).catch(() => null);
      if (detail && detail.focal && detail.focal.body) {
        text = String(detail.focal.body).trim();
      }
    }
    if (!text) {
      throw new Error('tweet_text_not_found');
    }
    const batch = await this.translator.translateItems([{ id: cleanId, text }], cleanLang);
    const first = batch.translations[0] || {
      id: cleanId,
      translation: '',
      translationLanguage: cleanLang,
      sourceLanguage: '',
      sameLanguage: true,
      fromCache: false,
    };
    return { ok: true, engine: batch.engine, ...first };
  }

  // ── Home Feed (up to 4,000 posts/tab, pure HTTP GraphQL fast path + Firefox fallback) ──
  async fetchHome(tab = 0, { refresh = false, loadMore = false, limit = 60, offset = 0, translateLang = '' } = {}) {
    const cleanTab = tab === 1 ? 1 : 0;
    const cached = this.store.getFeedPosts(cleanTab, limit, offset);
    const updatedAt = this.store.getFeedUpdatedAt(cleanTab);
    const cacheStale = Date.now() - updatedAt >= 55 * 1000;

    // Instant SWR response (<10ms) whenever cache has posts and caller didn't explicitly pull-to-refresh or paginate past end
    if (!refresh && !loadMore && cached.length > 0) {
      if (cacheStale && !this.bgRefreshInFlight[cleanTab]) {
        this.bgRefreshInFlight[cleanTab] = true;
        this.fetchHomeLive(cleanTab, false, limit, 0)
          .catch(() => {})
          .finally(() => { this.bgRefreshInFlight[cleanTab] = false; });
      }
      this.enrichPostsWithTranslation(cached, translateLang, true);
      return {
        tab: cleanTab,
        posts: cached,
        totalCached: this.store.getFeedCount(cleanTab),
        updatedAt,
        fromCache: true,
        hasMore: true,
      };
    }

    // If paginating within already-cached SQLite items, serve instantly without network round-trip
    if (loadMore && offset > 0 && cached.length >= Math.min(20, limit)) {
      this.enrichPostsWithTranslation(cached, translateLang, true);
      return {
        tab: cleanTab,
        posts: cached,
        totalCached: this.store.getFeedCount(cleanTab),
        updatedAt,
        fromCache: true,
        hasMore: true,
      };
    }

    const liveRes = await this.fetchHomeLive(cleanTab, loadMore, limit, offset);
    this.enrichPostsWithTranslation(liveRes.posts, translateLang, true);
    return liveRes;
  }

  mergeAndSaveHomeEvents(cleanTab, events, loadMore, limit, offset) {
    let added = 0;
    let existing = hydratePostList(
      this.store.getFeedPosts(cleanTab, FEED_MAX_POSTS_PER_TAB, 0),
      this.norm.FeedModels
    );
    for (const ev of events) {
      const evTab = ev.op === 'HomeLatestTimeline' ? 1 : 0;
      const batch = this.norm.GraphQLNormalizer.parseTimelineGraphQL(ev.op, ev.body);
      if (batch && batch.posts && batch.posts.length > 0) {
        const base = evTab === cleanTab
          ? existing
          : hydratePostList(this.store.getFeedPosts(evTab, FEED_MAX_POSTS_PER_TAB, 0), this.norm.FeedModels);
        const merged = this.norm.FeedModels.linkFeedThreads(
          this.norm.FeedModels.mergeFeedLists(base, batch.posts, !loadMore, FEED_MAX_POSTS_PER_TAB)
        );
        this.store.replaceFeedPosts(evTab, merged, FEED_MAX_POSTS_PER_TAB);
        if (batch.bottomCursor) {
          this.store.setFeedCursor(evTab, batch.bottomCursor);
        }
        if (evTab === cleanTab) {
          existing = merged;
          added += batch.posts.length;
        }
      }
    }
    this.lastError = '';
    const freshSlice = this.store.getFeedPosts(cleanTab, limit, offset);
    return {
      tab: cleanTab,
      posts: freshSlice,
      fetchedCount: added,
      totalCached: this.store.getFeedCount(cleanTab),
      updatedAt: this.store.getFeedUpdatedAt(cleanTab),
      fromCache: false,
      hasMore: true,
    };
  }

  async fetchHomeLive(cleanTab, loadMore, limit, offset) {
    const targetOp = cleanTab === 1 ? 'HomeLatestTimeline' : 'HomeTimeline';

    // Fast path (~400ms, zero browser lock): pure HTTP GraphQL using captured queryId + features!
    const cursor = loadMore ? this.store.getFeedCursor(cleanTab) : '';
    const seenIds = this.store.getFeedPosts(cleanTab, 40, 0).map((p) => p.id).filter(Boolean);
    const variables = {
      count: 40,
      includePromotedContent: false,
      latestControlAvailable: true,
      requestContext: loadMore ? 'ptr' : 'launch',
      withCommunity: true,
      seenTweetIds: seenIds.slice(0, 20),
    };
    if (cursor) variables.cursor = cursor;
    const direct = await this.callGraphqlDirect(targetOp, variables, { referer: `${X_ORIGIN}/home` });
    if (direct) {
      const res = this.mergeAndSaveHomeEvents(cleanTab, [direct], loadMore, limit, offset);
      if (res.fetchedCount > 0) {
        return res;
      }
    }

    // Fallback: Firefox SPA capture (also refreshes rotated queryId!)
    return this.withLock(`fetchHome:${cleanTab}`, async () => {
      const page = await this.ensureSignedInSession();
      const curUrl = page.url();
      const waiter = this.waitForApi(
        (ev) => ev.op === targetOp || (!loadMore && (ev.op === 'HomeTimeline' || ev.op === 'HomeLatestTimeline')),
        15000,
        1
      );

      if (!curUrl.startsWith(`${X_ORIGIN}/home`)) {
        await page.goto(`${X_ORIGIN}/home`, { waitUntil: 'domcontentloaded', timeout: 20000 });
        if (cleanTab === 1) {
          await sleep(1200);
          await page.evaluate(() => {
            if (window.__qyxV2 && typeof window.__qyxV2.selectHomeTab === 'function') {
              window.__qyxV2.selectHomeTab(1, Date.now());
            }
          }).catch(() => {});
        }
      } else if (loadMore) {
        await page.evaluate(() => {
          if (window.__qyxV2 && typeof window.__qyxV2.scrollNext === 'function') {
            window.__qyxV2.scrollNext(false, Date.now());
          } else {
            window.scrollBy(0, Math.max(window.innerHeight * 3, 2400));
          }
        }).catch(() => {});
      } else {
        const tabRes = await page.evaluate((tIdx) => {
          if (window.__qyxV2 && typeof window.__qyxV2.selectHomeTab === 'function') {
            return window.__qyxV2.selectHomeTab(tIdx, Date.now());
          }
          return 'missing';
        }, cleanTab).catch(() => 'missing');

        if (tabRes !== 'clicked') {
          const existingIds = this.store.getFeedPosts(cleanTab, 80, 0).map((p) => p.id).filter(Boolean);
          const invoked = await page.evaluate(({ tabIndex, seenIds: sids }) => {
            if (window.__qyxV2 && typeof window.__qyxV2.refreshHomeFeed === 'function') {
              const st = window.__qyxV2.refreshHomeFeed('bridge-' + Date.now(), tabIndex, sids, Date.now());
              return st !== 'need-reload';
            }
            return false;
          }, { tabIndex: cleanTab, seenIds: existingIds }).catch(() => false);
          if (!invoked) {
            await page.reload({ waitUntil: 'domcontentloaded', timeout: 20000 }).catch(() => {});
          }
        }
      }

      let events = await waiter;
      if (cleanTab === 1 && !events.some((ev) => ev.op === 'HomeLatestTimeline')) {
        const latestWait = this.waitForApi((ev) => ev.op === 'HomeLatestTimeline', 7000, 1);
        await page.evaluate(() => {
          if (window.__qyxV2 && typeof window.__qyxV2.selectHomeTab === 'function') {
            window.__qyxV2.selectHomeTab(1, Date.now());
          }
        }).catch(() => {});
        const latestEvents = await latestWait;
        events = [...events, ...latestEvents];
      }

      await this.probeAuthFromPage(page);
      await this.persistContextCookies();
      return this.mergeAndSaveHomeEvents(cleanTab, events, loadMore, limit, offset);
    });
  }

  async ensureSpaReady(page) {
    if (!page.url().startsWith(X_ORIGIN)) {
      await page.goto(`${X_ORIGIN}/home`, { waitUntil: 'domcontentloaded', timeout: 20000 });
      await page.locator('main, article, [data-testid="primaryColumn"]').first().waitFor({ timeout: 10000 }).catch(() => {});
      await sleep(300);
    }
  }

  async spaNavigate(page, targetPath) {
    await this.ensureSpaReady(page);
    let curPath = '';
    try {
      const u = new URL(page.url());
      curPath = u.pathname + u.search;
    } catch {}
    if (curPath === targetPath) {
      // Bounce through a neutral route so React Router actually re-mounts & triggers fresh GraphQL fetches
      const bounce = targetPath === '/home' ? '/explore' : '/home';
      await page.evaluate((b) => {
        window.history.replaceState({}, '', b);
        window.dispatchEvent(new PopStateEvent('popstate'));
      }, bounce).catch(() => {});
      await sleep(120);
    }
    await page.evaluate((p) => {
      window.history.pushState({}, '', p);
      window.dispatchEvent(new PopStateEvent('popstate'));
    }, targetPath);
  }

  // ── Tweet Detail / Comments (~300-600ms HTTP GraphQL fast path, zero 8s wait!) ──
  async fetchTweetDetail(tweetId, { refresh = false, translateLang = '' } = {}) {
    const cleanId = String(tweetId || '').replace(/[^0-9]/g, '');
    if (!cleanId) throw new Error('invalid_tweet_id');
    const cached = this.store.getThread(cleanId);
    if (!refresh && cached && Date.now() - cached.updatedAt < 60 * 1000) {
      const payload = { ...cached.data, fromCache: true };
      this.enrichThreadWithTranslation(payload, translateLang, true);
      return payload;
    }

    // 1. Fast path (~350ms, concurrent, zero browser lock): pure HTTP TweetDetail GraphQL!
    const direct = await this.callGraphqlDirect(
      'TweetDetail',
      {
        focalTweetId: cleanId,
        with_rux_injections: false,
        rankingMode: 'Relevance',
        includePromotedContent: false,
        withCommunity: true,
        withQuickPromoteEligibilityTweetFields: true,
        withBirdwatchNotes: true,
        withVoice: true,
      },
      { referer: `${X_ORIGIN}/i/web/status/${cleanId}` }
    );
    if (direct) {
      const thread = this.norm.GraphQLNormalizer.parseTweetDetailGraphQL(cleanId, direct.body, null);
      if (thread && (thread.focal || (thread.roots && thread.roots.length > 0))) {
        const payload = {
          focalId: thread.focalId,
          focal: thread.focal,
          ancestors: thread.ancestors || [],
          roots: (thread.roots || []).map(serializeReplyNode),
          bottomCursor: thread.bottomCursor || '',
        };
        this.store.saveThread(cleanId, payload);
        this.enrichThreadWithTranslation(payload, translateLang, true);
        return { ...payload, fromCache: false, fastPath: true };
      }
    }

    // 2. Fallback: Firefox SPA navigation — return IMMEDIATELY when TweetDetail arrives (no 8s wait!)
    return this.withLock(`tweetDetail:${cleanId}`, async () => {
      const page = await this.ensureSignedInSession();
      await this.ensureSpaReady(page);
      const detailWait = this.waitForApi((ev) => ev.op === 'TweetDetail', 10000, 1);
      const focalEventsBuf = [];
      const focalWait = this.waitForApi((ev) => {
        if (ev.op === 'TweetResultByRestId') {
          focalEventsBuf.push(ev);
          return true;
        }
        return false;
      }, 2500, 1);
      await this.spaNavigate(page, `/i/web/status/${cleanId}`);
      // Wait ONLY for TweetDetail (not Promise.all with an 8s TweetResultByRestId timeout!)
      const events = await detailWait;
      let thread = null;
      for (const ev of events) {
        thread = this.norm.GraphQLNormalizer.parseTweetDetailGraphQL(cleanId, ev.body, thread);
      }
      if (!thread) {
        thread = new this.norm.FeedModels.ThreadData(cleanId);
      }
      if (!thread.focal) {
        const extraFocal = focalEventsBuf.length > 0 ? focalEventsBuf : await focalWait;
        if (extraFocal.length > 0) {
          const focalPost = this.norm.GraphQLNormalizer.parseTweetByRestIdGraphQL(extraFocal[0].body);
          if (focalPost) thread.focal = focalPost;
        }
      }
      await this.persistContextCookies();
      if (!thread.focal && (!thread.roots || thread.roots.length === 0)) {
        if (cached) {
          const fallbackPayload = { ...cached.data, fromCache: true };
          this.enrichThreadWithTranslation(fallbackPayload, translateLang, true);
          return fallbackPayload;
        }
        throw new Error('tweet_detail_unavailable');
      }
      const payload = {
        focalId: thread.focalId,
        focal: thread.focal,
        ancestors: thread.ancestors || [],
        roots: (thread.roots || []).map(serializeReplyNode),
        bottomCursor: thread.bottomCursor || '',
      };
      this.store.saveThread(cleanId, payload);
      this.enrichThreadWithTranslation(payload, translateLang, true);
      return { ...payload, fromCache: false };
    });
  }

  // ── Profile + 4 Tabs Auto-Cache (400 posts/tab for own handle) + Pagination ──
  async resolveUserIdForHandle(cleanHandle) {
    const lower = cleanHandle.toLowerCase();
    const meta = this.store.getSessionMeta();
    if (meta.handle && meta.handle.toLowerCase() === lower) {
      const ownUid = this.getOwnUserIdFromCookies();
      if (ownUid) {
        this.userIdByHandle.set(lower, ownUid);
        return ownUid;
      }
    }
    if (this.userIdByHandle.has(lower)) {
      return this.userIdByHandle.get(lower);
    }
    const userDirect = await this.callGraphqlDirect(
      'UserByScreenName',
      { screen_name: cleanHandle, withSafetyModeUserFields: true },
      { referer: `${X_ORIGIN}/${encodeURIComponent(cleanHandle)}` }
    );
    if (userDirect) {
      try {
        const parsed = JSON.parse(userDirect.body);
        const userResult = parsed?.data?.user?.result || parsed?.data?.user_result_by_screen_name?.result;
        const restId = String(userResult?.rest_id || '').trim();
        const prof = this.norm.GraphQLNormalizer.parseProfileFromUserResult(parsed?.data || parsed);
        if (prof && prof.handle) {
          this.store.saveProfile(cleanHandle, prof);
        }
        if (restId) {
          this.userIdByHandle.set(lower, restId);
          return restId;
        }
      } catch {}
    }
    return '';
  }

  isOwnHandle(cleanHandle) {
    const own = (this.store.getSessionMeta().handle || '').toLowerCase();
    return Boolean(own && cleanHandle && own === cleanHandle.toLowerCase());
  }

  async fetchProfile(handle, { tab = 0, refresh = false, loadMore = false, offset = 0, limit = 60, translateLang = '' } = {}) {
    const cleanHandle = String(handle || '').replace(/^@/, '').trim();
    if (!cleanHandle) throw new Error('invalid_handle');
    const cleanTab = [0, 1, 2, 3].includes(Number(tab)) ? Number(tab) : 0;
    const cleanLimit = Math.max(1, Math.min(200, Number(limit) || 60));
    const cleanOffset = Math.max(0, Number(offset) || 0);
    const maxKeep = this.isOwnHandle(cleanHandle) ? OWN_PROFILE_TAB_MAX : OTHER_PROFILE_TAB_MAX;

    const cachedProfile = this.store.getProfile(cleanHandle);
    const cachedPosts = this.store.getProfileTabPosts(cleanHandle, cleanTab, cleanLimit, cleanOffset);
    const cachedMeta = this.store.getProfileTabMeta(cleanHandle, cleanTab);
    const totalCached = this.store.getProfileTabCount(cleanHandle, cleanTab);

    // 1. Instant SQLite cache hit (<15ms) when not forcing refresh & requested slice is already cached!
    if (!refresh && !loadMore && cachedPosts.length > 0 && cachedProfile) {
      const staleMs = this.isOwnHandle(cleanHandle) ? 3 * 60 * 1000 : 2 * 60 * 1000;
      if (Date.now() - cachedMeta.updatedAt > staleMs && !this.busy) {
        this.fetchProfileLive(cleanHandle, cleanTab, { loadMore: false, maxKeep }).catch(() => {});
      }
      this.enrichPostsWithTranslation(cachedPosts, translateLang, true);
      return {
        profile: cachedProfile.data,
        posts: cachedPosts,
        totalCached,
        bottomCursor: cachedMeta.bottomCursor,
        hasMore: cleanOffset + cachedPosts.length < totalCached || Boolean(cachedMeta.bottomCursor),
        fromCache: true,
      };
    }

    // If loadMore slice is already satisfied by pre-cached SQLite rows (e.g. own profile 400 posts!), serve instantly!
    if (loadMore && cleanOffset > 0 && cachedPosts.length >= Math.min(20, cleanLimit)) {
      this.enrichPostsWithTranslation(cachedPosts, translateLang, true);
      return {
        profile: cachedProfile ? cachedProfile.data : null,
        posts: cachedPosts,
        totalCached,
        bottomCursor: cachedMeta.bottomCursor,
        hasMore: cleanOffset + cachedPosts.length < totalCached || Boolean(cachedMeta.bottomCursor),
        fromCache: true,
      };
    }

    // 2. Live fetch (Pure HTTP GraphQL fast path -> Firefox SPA fallback)
    const live = await this.fetchProfileLive(cleanHandle, cleanTab, { loadMore, maxKeep });
    const slice = this.store.getProfileTabPosts(cleanHandle, cleanTab, cleanLimit, cleanOffset);
    const afterTotal = this.store.getProfileTabCount(cleanHandle, cleanTab);
    const afterMeta = this.store.getProfileTabMeta(cleanHandle, cleanTab);
    const outPosts = slice.length > 0 ? slice : live.posts;
    this.enrichPostsWithTranslation(outPosts, translateLang, true);
    return {
      profile: live.profile || (cachedProfile ? cachedProfile.data : null),
      posts: outPosts,
      totalCached: afterTotal,
      bottomCursor: afterMeta.bottomCursor || live.bottomCursor || '',
      hasMore: cleanOffset + slice.length < afterTotal || Boolean(afterMeta.bottomCursor || live.bottomCursor),
      fromCache: false,
      fastPath: Boolean(live.fastPath),
    };
  }

  async fetchProfileLive(cleanHandle, cleanTab, { loadMore = false, maxKeep = OTHER_PROFILE_TAB_MAX } = {}) {
    const cachedProfile = this.store.getProfile(cleanHandle);
    const cachedMeta = this.store.getProfileTabMeta(cleanHandle, cleanTab);
    const opName = profileTabOpName(cleanTab);

    // A. Pure HTTP GraphQL Fast Path (~350-650ms, zero browser lock!)
    const userId = await this.resolveUserIdForHandle(cleanHandle);
    if (userId) {
      const vars = {
        userId,
        count: 40,
        includePromotedContent: false,
        withQuickPromoteEligibilityTweetFields: true,
        withVoice: true,
        withV2Timeline: true,
      };
      if (cleanTab === 1) vars.withCommunity = true;
      if (loadMore && cachedMeta.bottomCursor) {
        vars.cursor = cachedMeta.bottomCursor;
      }
      const direct = await this.callGraphqlDirect(opName, vars, {
        referer: `${X_ORIGIN}/${encodeURIComponent(cleanHandle)}`,
      });
      if (direct) {
        const batch = this.norm.GraphQLNormalizer.parseTimelineGraphQL(opName, direct.body);
        if (batch && ((batch.posts && batch.posts.length > 0) || batch.profile)) {
          let profile = batch.profile || (this.store.getProfile(cleanHandle)?.data || null);
          if (profile && profile.handle) {
            this.store.saveProfile(cleanHandle, profile);
          }
          const existing = hydratePostList(
            this.store.getProfileTabPosts(cleanHandle, cleanTab, maxKeep, 0),
            this.norm.FeedModels
          );
          const merged = this.norm.FeedModels.linkFeedThreads(
            this.norm.FeedModels.mergeFeedLists(existing, batch.posts || [], !loadMore, maxKeep)
          );
          this.store.replaceProfileTabPosts(cleanHandle, cleanTab, merged, batch.bottomCursor || '', maxKeep);
          return {
            profile,
            posts: batch.posts || [],
            bottomCursor: batch.bottomCursor || '',
            fastPath: true,
          };
        }
      }
    }

    // B. Fallback: Firefox SPA navigation (NO 9-second Promise.all wait!)
    const tabPaths = ['', '/with_replies', '/media', '/highlights'];
    const suffix = tabPaths[cleanTab] || '';
    return this.withLock(`profile:${cleanHandle}:${cleanTab}`, async () => {
      const page = await this.ensureSignedInSession();
      await this.ensureSpaReady(page);
      const targetPath = `/${encodeURIComponent(cleanHandle)}${suffix}`;
      const userEventsBuf = [];
      const waitUser = this.waitForApi((ev) => {
        if (ev.op === 'UserByScreenName') {
          userEventsBuf.push(ev);
          return true;
        }
        return false;
      }, 2500, 1);
      const waitTweets = this.waitForApi(
        (ev) => ev.op === 'UserTweets' || ev.op === 'UserTweetsAndReplies' || ev.op === 'UserMedia' || ev.op === 'UserHighlights',
        11000,
        1
      );

      if (loadMore && page.url().toLowerCase().includes(`/${cleanHandle.toLowerCase()}`)) {
        await page.evaluate(() => {
          if (window.__qyxV2 && typeof window.__qyxV2.scrollNext === 'function') {
            window.__qyxV2.scrollNext(false, Date.now());
          } else {
            window.scrollBy(0, 2600);
          }
        }).catch(() => {});
      } else {
        await this.spaNavigate(page, targetPath);
      }

      // Wait for tweets first — don't block 9s on UserByScreenName if tweets already arrived!
      const tweetEvents = await waitTweets;
      let userEvents = userEventsBuf.slice();
      if (!cachedProfile && userEvents.length === 0) {
        userEvents = await Promise.race([waitUser, sleep(1200).then(() => userEventsBuf.slice())]);
      }
      await this.persistContextCookies();

      let profile = cachedProfile ? cachedProfile.data : null;
      for (const ev of userEvents) {
        try {
          const parsed = JSON.parse(ev.body);
          const uRes = parsed?.data?.user?.result || parsed?.data?.user_result_by_screen_name?.result;
          if (uRes?.rest_id) this.userIdByHandle.set(cleanHandle.toLowerCase(), String(uRes.rest_id));
          const p = this.norm.GraphQLNormalizer.parseProfileFromUserResult(parsed?.data || parsed);
          if (p && p.handle) {
            profile = p;
            this.store.saveProfile(cleanHandle, p);
          }
        } catch {}
      }

      let incomingPosts = [];
      let bottomCursor = '';
      for (const ev of tweetEvents) {
        const batch = this.norm.GraphQLNormalizer.parseTimelineGraphQL(ev.op, ev.body);
        if (batch) {
          if (batch.profile && (!profile || !profile.bio)) {
            profile = batch.profile;
            this.store.saveProfile(cleanHandle, batch.profile);
          }
          if (batch.posts && batch.posts.length > 0) {
            incomingPosts = this.norm.FeedModels.mergeFeedLists(incomingPosts, batch.posts, false, maxKeep);
          }
          if (batch.bottomCursor) bottomCursor = batch.bottomCursor;
        }
      }

      if (incomingPosts.length > 0) {
        const existing = hydratePostList(
          this.store.getProfileTabPosts(cleanHandle, cleanTab, maxKeep, 0),
          this.norm.FeedModels
        );
        const merged = this.norm.FeedModels.linkFeedThreads(
          this.norm.FeedModels.mergeFeedLists(existing, incomingPosts, !loadMore, maxKeep)
        );
        this.store.replaceProfileTabPosts(cleanHandle, cleanTab, merged, bottomCursor, maxKeep);
      }

      return { profile, posts: incomingPosts, bottomCursor, fastPath: false };
    });
  }

  // Incrementally pre-caches own profile + all 4 tabs (Posts, Replies, Media, Highlights) up to 400 posts each!
  async warmOwnProfileStep() {
    if (this.busy) return;
    const meta = this.store.getSessionMeta();
    const ownHandle = (meta.handle || '').trim();
    if (!meta.signedIn || !ownHandle) return;

    const tab = this.ownProfileWarmCursorTab % 4;
    this.ownProfileWarmCursorTab = (this.ownProfileWarmCursorTab + 1) % 4;
    const count = this.store.getProfileTabCount(ownHandle, tab);
    const tabMeta = this.store.getProfileTabMeta(ownHandle, tab);

    // If tab already has 400 posts and was updated within 15 minutes, skip
    if (count >= OWN_PROFILE_TAB_MAX && Date.now() - tabMeta.updatedAt < 15 * 60 * 1000) {
      return;
    }
    const shouldPaginateMore = count > 0 && count < OWN_PROFILE_TAB_MAX && Boolean(tabMeta.bottomCursor);
    this.lastOwnProfileWarmAt = Date.now();
    await this.fetchProfileLive(ownHandle, tab, {
      loadMore: shouldPaginateMore,
      maxKeep: OWN_PROFILE_TAB_MAX,
    }).catch(() => {});
  }

  // ── Search (~350-650ms HTTP GraphQL fast path + Firefox fallback) ───
  async fetchSearch(query, { mode = 'top', loadMore = false, cursor = '', translateLang = '' } = {}) {
    const q = String(query || '').trim();
    if (!q) throw new Error('empty_query');
    const productMap = { top: 'Top', latest: 'Latest', people: 'People', videos: 'Media', photos: 'Media' };
    const fMap = { top: 'top', latest: 'live', people: 'user', videos: 'video', photos: 'image' };
    const product = productMap[mode] || 'Top';
    const fParam = fMap[mode] || 'top';
    const effectiveQuery = mode === 'photos' && !/filter:images/i.test(q) ? `${q} filter:images`
      : (mode === 'videos' && !/filter:videos/i.test(q) ? `${q} filter:videos` : q);

    // 1. Fast path: pure HTTP SearchTimeline GraphQL!
    const vars = {
      rawQuery: effectiveQuery,
      count: 30,
      querySource: 'typed_query',
      product,
    };
    if (cursor) vars.cursor = cursor;
    const direct = await this.callGraphqlDirect('SearchTimeline', vars, {
      referer: `${X_ORIGIN}/search?q=${encodeURIComponent(effectiveQuery)}&src=typed_query&f=${fParam}`,
    });
    if (direct) {
      const batch = this.norm.GraphQLNormalizer.parseTimelineGraphQL('SearchTimeline', direct.body);
      if (batch && ((batch.posts && batch.posts.length > 0) || (batch.users && batch.users.length > 0))) {
        const posts = batch.posts || [];
        this.enrichPostsWithTranslation(posts, translateLang, true);
        return {
          posts,
          users: batch.users || [],
          bottomCursor: batch.bottomCursor || '',
          fastPath: true,
        };
      }
    }

    // 2. Fallback: Firefox SPA search
    return this.withLock(`search:${q}:${mode}`, async () => {
      const page = await this.ensureSignedInSession();
      await this.ensureSpaReady(page);
      const waiter = this.waitForApi((ev) => ev.op === 'SearchTimeline', 11000, 1);
      if (loadMore && page.url().includes('/search')) {
        await page.evaluate(() => {
          if (window.__qyxV2 && typeof window.__qyxV2.scrollNext === 'function') {
            window.__qyxV2.scrollNext(false, Date.now());
          } else {
            window.scrollBy(0, 2400);
          }
        }).catch(() => {});
      } else {
        const path = `/search?q=${encodeURIComponent(effectiveQuery)}&src=typed_query&f=${fParam}`;
        await this.spaNavigate(page, path);
      }
      const events = await waiter;
      await this.persistContextCookies();
      let posts = [];
      let users = [];
      let bottomCursor = '';
      for (const ev of events) {
        const batch = this.norm.GraphQLNormalizer.parseTimelineGraphQL('SearchTimeline', ev.body);
        if (batch) {
          if (batch.posts && batch.posts.length > 0) {
            posts = this.norm.FeedModels.mergeFeedLists(posts, batch.posts, false, 120);
          }
          if (batch.users && batch.users.length > 0) {
            users = batch.users;
          }
          if (batch.bottomCursor) bottomCursor = batch.bottomCursor;
        }
      }
      this.enrichPostsWithTranslation(posts, translateLang, true);
      return { posts, users, bottomCursor, fastPath: false };
    });
  }

  // ── Official X Explore / Default Search Discovery API (5 tabs, SQLite SWR cached) ──
  async fetchExplore({ tab = 'for_you', refresh = false, translateLang = '' } = {}) {
    const validTabs = new Set(['for_you', 'trending', 'news', 'sports', 'entertainment']);
    const cleanTab = validTabs.has(String(tab || '').toLowerCase()) ? String(tab).toLowerCase() : 'for_you';
    const cached = this.store.getExploreCache(cleanTab);
    const cacheTtlMs = 5 * 60 * 1000;

    if (!refresh && cached && cached.data && ((cached.data.trends && cached.data.trends.length > 0) || (cached.data.posts && cached.data.posts.length > 0))) {
      const stale = Date.now() - cached.updatedAt > cacheTtlMs;
      if (stale && !this.exploreRefreshInFlight.has(cleanTab)) {
        this.exploreRefreshInFlight.add(cleanTab);
        this.fetchExploreLive(cleanTab)
          .catch(() => {})
          .finally(() => { this.exploreRefreshInFlight.delete(cleanTab); });
      }
      const out = {
        ...cached.data,
        posts: Array.isArray(cached.data.posts) ? cached.data.posts.map((p) => ({ ...p })) : [],
        updatedAt: cached.updatedAt,
        fromCache: true,
      };
      this.enrichPostsWithTranslation(out.posts, translateLang, true);
      return out;
    }

    const live = await this.fetchExploreLive(cleanTab);
    this.enrichPostsWithTranslation(live.posts, translateLang, true);
    return live;
  }

  async fetchGuideTabRaw(extraParams) {
    const headers = this.buildHttpHeaders(`${X_ORIGIN}/explore`);
    if (!headers) return null;
    try {
      const url = `${X_ORIGIN}/i/api/2/guide.json?${GUIDE_COMMON_QUERY}&${extraParams}`;
      const resp = await fetch(url, { headers, signal: AbortSignal.timeout(10000) });
      if (!resp.ok) return null;
      return await resp.text();
    } catch {
      return null;
    }
  }

  async fetchExploreLive(cleanTab) {
    const headers = this.buildHttpHeaders(`${X_ORIGIN}/explore`);
    if (!headers) {
      throw new Error('no_session_cookies');
    }

    let hero = null;
    let sectionTitle = EXPLORE_TABS_META.find((t) => t.id === cleanTab)?.label || '探索';
    let trends = [];
    let posts = [];

    const dedupeTrends = (list) => {
      const seen = new Set();
      const out = [];
      let rankCounter = 1;
      for (const item of list) {
        if (!item || !item.title) continue;
        const key = item.title.toLowerCase().trim();
        if (seen.has(key)) continue;
        seen.add(key);
        out.push({
          ...item,
          rank: item.rank > 0 ? item.rank : rankCounter++,
        });
      }
      return out;
    };

    if (cleanTab === 'for_you') {
      const [guideRaw, sidebarRes] = await Promise.all([
        this.fetchGuideTabRaw('tab_category=events_tab'),
        this.callGraphqlDirect('exploreSidebarQuery', {}, { referer: `${X_ORIGIN}/explore`, timeoutMs: 8000 }).catch(() => null),
      ]);
      if (sidebarRes && sidebarRes.body) {
        const sb = parseExploreSidebarGraphQL(sidebarRes.body);
        if (sb.hero && !hero) hero = sb.hero;
        if (sb.trends.length > 0) trends.push(...sb.trends);
      }
      if (guideRaw) {
        const gd = parseGuideExploreJson(guideRaw);
        if (gd.sectionTitle) sectionTitle = gd.sectionTitle;
        if (gd.hero && !hero) hero = gd.hero;
        if (gd.trends.length > 0) trends.push(...gd.trends);
      }
      trends = dedupeTrends(trends).slice(0, 25);
      // Fetch a live preview of top trending posts from the #1 trend so Explore has both Trends + Live Posts
      if (trends.length > 0) {
        const topQ = trends[0].query || trends[0].title;
        const preview = await this.fetchSearch(topQ, { mode: 'top' }).catch(() => null);
        if (preview && Array.isArray(preview.posts) && preview.posts.length > 0) {
          posts = preview.posts.slice(0, 12);
        }
      }
    } else if (cleanTab === 'trending') {
      const guideRaw = await this.fetchGuideTabRaw('tab_category=objective_trends');
      if (guideRaw) {
        const gd = parseGuideExploreJson(guideRaw);
        if (gd.sectionTitle) sectionTitle = gd.sectionTitle;
        if (gd.hero) hero = gd.hero;
        trends = dedupeTrends(gd.trends).slice(0, 30);
      }
    } else {
      // news / sports / entertainment: try official X unified_events_tab first, then enrich with category trends + live SearchTimeline posts
      const catMap = {
        news: {
          scId: '1',
          kw: /news|新闻|政治|财经|科技|经济|国际|世界|business|tech|politic|world|ai/i,
          searchQuery: '(breaking news OR 新闻 OR 科技) min_faves:300',
        },
        sports: {
          scId: '2',
          kw: /sport|体育|nba|nfl|ufc|mlb|nhl|soccer|football|tennis|golf|f1|篮球|足球|网球|拳击/i,
          searchQuery: '(NBA OR UFC OR NFL OR football OR 体育) min_faves:300',
        },
        entertainment: {
          scId: '3',
          kw: /entertain|music|movie|film|tv|game|gaming|anime|kpop|celebrity|娱乐|音乐|电影|游戏|动漫|综艺/i,
          searchQuery: '(movie OR music OR gaming OR anime OR 电影 OR 游戏) min_faves:300',
        },
      };
      const spec = catMap[cleanTab] || catMap.news;
      const [catRaw, eventsRaw, searchRes] = await Promise.all([
        this.fetchGuideTabRaw(`tab_category=unified_events_tab&sc_category_id=${spec.scId}`),
        this.fetchGuideTabRaw('tab_category=events_tab'),
        this.fetchSearch(spec.searchQuery, { mode: 'top' }).catch(() => null),
      ]);
      if (catRaw) {
        const gd = parseGuideExploreJson(catRaw);
        if (gd.hero) hero = gd.hero;
        if (gd.trends.length > 0) trends.push(...gd.trends);
      }
      if (trends.length < 5 && eventsRaw) {
        const ev = parseGuideExploreJson(eventsRaw);
        const matched = ev.trends.filter((t) => spec.kw.test(`${t.category} ${t.title} ${t.meta}`));
        trends.push(...matched);
      }
      trends = dedupeTrends(trends).slice(0, 20);
      if (searchRes && Array.isArray(searchRes.posts) && searchRes.posts.length > 0) {
        posts = searchRes.posts.slice(0, 20);
      }
    }

    const payload = {
      tab: cleanTab,
      sectionTitle,
      tabs: EXPLORE_TABS_META,
      hero,
      trends,
      posts,
      updatedAt: Date.now(),
    };
    if (trends.length > 0 || posts.length > 0) {
      this.store.saveExploreCache(cleanTab, payload);
    }
    return { ...payload, fromCache: false };
  }

  // ── Notifications (pure HTTP v2 fast path + automatic Q Push with qwitter:// deep links) ──
  async fetchNotifications(tab = 0, { refresh = false, dispatchPushes = false } = {}) {
    const cleanTab = tab === 1 ? 1 : (tab === 2 ? 2 : 0);
    const cached = this.store.getNotifications(cleanTab, 120);
    if (!refresh && cached.length > 0) {
      return { tab: cleanTab, items: cached, fromCache: true };
    }

    const routes = ['/notifications', '/notifications/verified', '/notifications/mentions'];
    const apiNames = ['all', 'verified', 'mentions'];

    const headers = this.buildHttpHeaders(`${X_ORIGIN}${routes[cleanTab]}`);
    let parsedItems = [];
    if (headers) {
      try {
        const url = `${X_ORIGIN}/i/api/2/notifications/${apiNames[cleanTab]}.json?count=40&include_profile_interstitial_type=1&include_blocking=1&include_blocked_by=1&include_followed_by=1&include_want_retweets=1&include_mute_edge=1&include_can_dm=1&tweet_mode=extended`;
        const resp = await fetch(url, { headers, signal: AbortSignal.timeout(12000) });
        if (resp.ok) {
          const bodyText = await resp.text();
          const batch = this.norm.NotificationsNormalizer.parseNotificationsV2Rest(routes[cleanTab], bodyText);
          if (batch && batch.items && batch.items.length > 0) {
            parsedItems = batch.items;
          }
        }
      } catch {}
    }

    if (parsedItems.length === 0) {
      parsedItems = await this.withLock(`notifications:${cleanTab}`, async () => {
        const page = await this.ensureSignedInSession();
        const waiter = this.waitForApi((ev) => ev.op.startsWith('Notifications'), 12000, 1);
        await page.goto(`${X_ORIGIN}${routes[cleanTab]}`, { waitUntil: 'domcontentloaded', timeout: 20000 });
        const events = await waiter;
        await this.persistContextCookies();
        let items = [];
        for (const ev of events) {
          const batch = ev.op.startsWith('NotificationsV2:')
            ? this.norm.NotificationsNormalizer.parseNotificationsV2Rest(routes[cleanTab], ev.body)
            : this.norm.NotificationsNormalizer.parseNotificationsGraphQL(routes[cleanTab], ev.body);
          if (batch && batch.items && batch.items.length > 0) {
            items = this.norm.NotificationsNormalizer.mergeNotificationLists(items, batch.items, false);
          }
        }
        return items;
      });
    }

    if (parsedItems.length > 0) {
      const isBaseline = cleanTab === 0 && !this.baselineNotifSynced;
      const newlyInserted = this.store.upsertNotifications(cleanTab, parsedItems, isBaseline);
      if (cleanTab === 0) this.baselineNotifSynced = true;

      if (dispatchPushes && cleanTab === 0 && !isBaseline && newlyInserted.length > 0) {
        const pushCfg = this.store.getPushConfig();
        for (const item of newlyInserted.slice(0, 5)) {
          if (!shouldNotifyItem(pushCfg, item)) continue;
          const title = item.headline || (item.actorName ? `${item.actorName} 互动了你` : 'Qwitter 新通知');
          const body = item.body || (item.targetPost && item.targetPost.body) || title;
          const deepLink = buildQwitterDeepLink({
            kind: item.kind || 'notification',
            targetPath: item.targetPath || '',
            handle: item.actorHandle || '',
          });
          const res = await this.dispatchConfiguredPush({
            title,
            body,
            url: deepLink,
            group: 'qwitter',
            kind: item.kind || 'notification',
          }, pushCfg);
          this.store.logPush(item.kind || 'notification', title, res.ok, res.detail);
          if (res.ok) {
            this.store.markNotificationPushed(0, item.id);
          }
        }
      }
    }

    return {
      tab: cleanTab,
      items: this.store.getNotifications(cleanTab, 120),
      fromCache: false,
    };
  }

  getOwnUserIdFromCookies() {
    const cookies = this.store.getCookies();
    for (const c of cookies) {
      if (c && c.name === 'twid' && c.value) {
        const decoded = decodeURIComponent(String(c.value)).replace(/^"|"$/g, '');
        const m = decoded.match(/u=(\d+)/);
        if (m) return m[1];
      }
    }
    return '';
  }

  // ── Direct Messages (with reactions, stickers, cards, replies + send & react APIs) ──
  async fetchDmInbox({ refresh = false, dispatchPushes = false } = {}) {
    const cached = this.store.getDmConversations(60);
    if (!refresh && cached.length > 0) {
      return { conversations: cached, fromCache: true };
    }

    const ownHandle = this.store.getSessionMeta().handle || '';
    const ownUserId = this.getOwnUserIdFromCookies();
    let convs = [];

    const headers = this.buildHttpHeaders(`${X_ORIGIN}/messages`);
    if (headers) {
      try {
        const url = `${X_ORIGIN}/i/api/1.1/dm/inbox_initial_state.json?${DM_COMMON_QUERY}`;
        const resp = await fetch(url, { headers, signal: AbortSignal.timeout(12000) });
        if (resp.ok) {
          const bodyText = await resp.text();
          const res = this.norm.DirectMessageNormalizer.parseDmRestPayload(bodyText, ownUserId, ownHandle);
          if (res && res.conversations && res.conversations.length > 0) {
            convs = this.norm.DirectMessageNormalizer.mergeDmConversations(convs, res.conversations);
          }
          if (res && res.messagesByConversation) {
            for (const [cid, msgs] of res.messagesByConversation.entries()) {
              this.store.upsertDmMessages(cid, msgs);
            }
          }
        }
      } catch {}
    }

    if (convs.length === 0) {
      convs = await this.withLock('dmInbox', async () => {
        const page = await this.ensureSignedInSession();
        const waiter = this.waitForApi(
          (ev) => ev.op === 'DmInboxInitial' || ev.op === 'DmInboxTimeline',
          12000,
          1
        );
        await page.goto(`${X_ORIGIN}/messages`, { waitUntil: 'domcontentloaded', timeout: 20000 });
        const events = await waiter;
        await this.persistContextCookies();
        let out = [];
        for (const ev of events) {
          const res = this.norm.DirectMessageNormalizer.parseDmRestPayload(ev.body, ownUserId, ownHandle);
          if (res && res.conversations && res.conversations.length > 0) {
            out = this.norm.DirectMessageNormalizer.mergeDmConversations(out, res.conversations);
          }
          if (res && res.messagesByConversation) {
            for (const [cid, msgs] of res.messagesByConversation.entries()) {
              this.store.upsertDmMessages(cid, msgs);
            }
          }
        }
        return out;
      });
    }

    if (convs.length > 0) {
      const isBaseline = !this.baselineDmSynced;
      const newlyUpdated = this.store.upsertDmConversations(convs, isBaseline);
      this.baselineDmSynced = true;
      if (dispatchPushes && !isBaseline && newlyUpdated.length > 0) {
        const pushCfg = this.store.getPushConfig();
        if (pushCfg.enabled && pushCfg.notifyDms) {
          for (const c of newlyUpdated.slice(0, 3)) {
            const title = `私信 · ${c.title || (c.handle ? '@' + c.handle : '新消息')}`;
            const body = c.snippet || '你收到一条新私信';
            const deepLink = buildQwitterDeepLink({ kind: 'dm', convId: c.id });
            const res = await this.dispatchConfiguredPush({
              title,
              body,
              url: deepLink,
              group: 'qwitter-dm',
              kind: 'dm',
              category: 'IM',
            }, pushCfg);
            this.store.logPush('dm', title, res.ok, res.detail);
            if (res.ok) this.store.markDmPushed(c.id, c.sortTimestampMs);
          }
        }
      }
    }

    return {
      conversations: this.store.getDmConversations(60),
      fromCache: false,
    };
  }

  async fetchDmConversationPage(cleanId, maxId = '') {
    const ownHandle = this.store.getSessionMeta().handle || '';
    const ownUserId = this.getOwnUserIdFromCookies();
    const headers = this.buildHttpHeaders(`${X_ORIGIN}/messages/${encodeURIComponent(cleanId)}`);
    if (!headers) return null;

    const maxParam = maxId ? `&max_id=${encodeURIComponent(maxId)}` : '';
    const url = `${X_ORIGIN}/i/api/1.1/dm/conversation/${encodeURIComponent(cleanId)}.json?context=FETCH_DM_CONVERSATION&${DM_COMMON_QUERY}${maxParam}`;
    const resp = await fetch(url, { headers, signal: AbortSignal.timeout(12000) });
    if (!resp.ok) {
      return { ok: false, status: resp.status, added: 0, meta: null };
    }
    const bodyText = await resp.text();
    const beforeCount = this.store.getDmMessageCount(cleanId);
    const res = this.norm.DirectMessageNormalizer.parseDmRestPayload(bodyText, ownUserId, ownHandle);
    let parsedForConv = 0;
    if (res && res.messagesByConversation) {
      for (const [cid, msgs] of res.messagesByConversation.entries()) {
        this.store.upsertDmMessages(cid, msgs);
        if (cid === cleanId) parsedForConv = msgs.length;
      }
    }
    const afterCount = this.store.getDmMessageCount(cleanId);
    const meta = extractDmConversationTimelineMeta(bodyText);
    const prevSync = this.store.getDmSyncState(cleanId);

    // Track the strictly smallest min_entry_id ever observed across all pages
    let nextMin = prevSync.minEntryId;
    if (meta && meta.minEntryId) {
      if (!nextMin || compareNumericId(meta.minEntryId, nextMin) < 0) {
        nextMin = meta.minEntryId;
      }
    }
    let nextMax = prevSync.maxEntryId;
    if (meta && meta.maxEntryId) {
      if (!nextMax || compareNumericId(meta.maxEntryId, nextMax) > 0) {
        nextMax = meta.maxEntryId;
      }
    }
    const reachedEnd = Boolean(
      (meta && meta.status === 'AT_END') ||
      (maxId && (!meta || meta.entriesCount === 0)) ||
      afterCount >= DM_MSGS_PER_CONV_MAX
    );
    const nextSync = this.store.setDmSyncState(cleanId, {
      minEntryId: nextMin,
      maxEntryId: nextMax,
      fullySynced: prevSync.fullySynced || reachedEnd,
      pagesFetched: prevSync.pagesFetched + 1,
    });
    return {
      ok: true,
      status: resp.status,
      added: Math.max(0, afterCount - beforeCount),
      parsedCount: parsedForConv,
      meta,
      sync: nextSync,
    };
  }

  startDmBackfill(convId) {
    const cleanId = String(convId || '').replace(/^c:/i, '').trim();
    if (!cleanId || this.dmBackfillInFlight.has(cleanId)) return;
    const initialSync = this.store.getDmSyncState(cleanId);
    if (initialSync.fullySynced || !initialSync.minEntryId) return;
    if (this.store.getDmMessageCount(cleanId) >= DM_MSGS_PER_CONV_MAX) return;

    this.dmBackfillInFlight.add(cleanId);
    (async () => {
      let stagnantPages = 0;
      const maxPages = 80;
      for (let pageIdx = 0; pageIdx < maxPages; pageIdx++) {
        if (!this.store.getSessionMeta().signedIn) break;
        const sync = this.store.getDmSyncState(cleanId);
        if (sync.fullySynced || !sync.minEntryId) break;
        if (this.store.getDmMessageCount(cleanId) >= DM_MSGS_PER_CONV_MAX) {
          this.store.setDmSyncState(cleanId, { fullySynced: true });
          break;
        }
        const prevMin = sync.minEntryId;
        const cursor = decrementNumericId(prevMin);
        if (!cursor) {
          this.store.setDmSyncState(cleanId, { fullySynced: true });
          break;
        }
        await sleep(pageIdx === 0 ? 150 : 450);
        const pageRes = await this.fetchDmConversationPage(cleanId, cursor).catch(() => null);
        if (!pageRes || !pageRes.ok) {
          if (pageRes && (pageRes.status === 429 || pageRes.status >= 500)) {
            await sleep(2000);
          }
          break;
        }
        if (pageRes.sync?.fullySynced) break;
        const movedLower = pageRes.sync?.minEntryId && compareNumericId(pageRes.sync.minEntryId, prevMin) < 0;
        if (pageRes.added === 0 && !movedLower) {
          stagnantPages++;
          if (stagnantPages >= 2) {
            this.store.setDmSyncState(cleanId, { fullySynced: true });
            break;
          }
        } else {
          stagnantPages = 0;
        }
      }
    })()
      .catch(() => {})
      .finally(() => {
        this.dmBackfillInFlight.delete(cleanId);
      });
  }

  buildDmMessagesPayload(cleanId, messages, fromCache) {
    const totalCached = this.store.getDmMessageCount(cleanId);
    const sync = this.store.getDmSyncState(cleanId);
    const oldestTs = messages.length > 0 ? (Number(messages[0].timestampMs) || 0) : 0;
    const hasOlderInDb = oldestTs > 0 ? this.store.hasDmMessagesBefore(cleanId, oldestTs) : false;
    const backfillInProgress = this.dmBackfillInFlight.has(cleanId);
    const hasOlder = hasOlderInDb || (!sync.fullySynced && totalCached < DM_MSGS_PER_CONV_MAX);
    return {
      conversationId: cleanId,
      messages,
      totalCached,
      hasOlder,
      backfillInProgress,
      fullySynced: sync.fullySynced,
      pagesFetched: sync.pagesFetched,
      fromCache,
    };
  }

  async fetchDmMessages(convId, { refresh = false, limit = 120, beforeTs = 0, autoBackfill = true } = {}) {
    const cleanId = String(convId || '').replace(/^c:/i, '').trim();
    if (!cleanId) throw new Error('invalid_conv_id');
    const cleanLimit = Math.max(1, Math.min(400, Number(limit) || 120));
    const cleanBefore = Math.max(0, Number(beforeTs) || 0);

    // 1. Paginating older messages before a timestamp
    if (cleanBefore > 0) {
      let older = this.store.getDmMessages(cleanId, cleanLimit, cleanBefore);
      const sync = this.store.getDmSyncState(cleanId);
      if (older.length < Math.min(15, cleanLimit) && !sync.fullySynced && sync.minEntryId) {
        const cursor = decrementNumericId(sync.minEntryId);
        if (cursor) {
          await this.fetchDmConversationPage(cleanId, cursor).catch(() => {});
          older = this.store.getDmMessages(cleanId, cleanLimit, cleanBefore);
        }
      }
      if (autoBackfill && !this.store.getDmSyncState(cleanId).fullySynced) {
        this.startDmBackfill(cleanId);
      }
      return this.buildDmMessagesPayload(cleanId, older, true);
    }

    // 2. Opening or polling latest messages
    const cached = this.store.getDmMessages(cleanId, cleanLimit, 0);
    const sync = this.store.getDmSyncState(cleanId);
    if (!refresh && cached.length > 0) {
      if (autoBackfill && !sync.fullySynced) {
        if (sync.minEntryId) {
          this.startDmBackfill(cleanId);
        } else {
          // Kick off one live page fetch in background to capture min_entry_id & launch full backfill!
          this.fetchDmConversationPage(cleanId, '')
            .then((r) => {
              if (r && r.ok && !this.store.getDmSyncState(cleanId).fullySynced) {
                this.startDmBackfill(cleanId);
              }
            })
            .catch(() => {});
        }
      }
      return this.buildDmMessagesPayload(cleanId, cached, true);
    }

    // 3. Live pure HTTP fetch for newest messages (~300ms), then immediately start background full-history backfill!
    const pageRes = await this.fetchDmConversationPage(cleanId, '').catch(() => null);
    if (pageRes && pageRes.ok) {
      if (autoBackfill && !this.store.getDmSyncState(cleanId).fullySynced) {
        this.startDmBackfill(cleanId);
      }
      const updated = this.store.getDmMessages(cleanId, cleanLimit, 0);
      if (updated.length > 0 || pageRes.sync?.fullySynced) {
        return this.buildDmMessagesPayload(cleanId, updated, false);
      }
    }

    // 4. Fallback: Firefox SPA capture
    const ownHandle = this.store.getSessionMeta().handle || '';
    const ownUserId = this.getOwnUserIdFromCookies();
    return this.withLock(`dmMessages:${cleanId}`, async () => {
      const page = await this.ensureSignedInSession();
      const waiter = this.waitForApi(
        (ev) => ev.op === 'DmConversation' || ev.op === 'DmInboxInitial' || ev.op === 'DmInboxTimeline',
        12000,
        1
      );
      await page.goto(`${X_ORIGIN}/messages/${encodeURIComponent(cleanId)}`, { waitUntil: 'domcontentloaded', timeout: 20000 });
      const events = await waiter;
      await this.persistContextCookies();
      for (const ev of events) {
        const res = this.norm.DirectMessageNormalizer.parseDmRestPayload(ev.body, ownUserId, ownHandle);
        if (res && res.messagesByConversation) {
          for (const [cid, msgs] of res.messagesByConversation.entries()) {
            this.store.upsertDmMessages(cid, msgs);
          }
        }
        const meta = extractDmConversationTimelineMeta(ev.body);
        if (meta && meta.minEntryId) {
          this.store.setDmSyncState(cleanId, {
            minEntryId: meta.minEntryId,
            maxEntryId: meta.maxEntryId,
            fullySynced: meta.status === 'AT_END',
          });
        }
      }
      if (autoBackfill && !this.store.getDmSyncState(cleanId).fullySynced) {
        this.startDmBackfill(cleanId);
      }
      return this.buildDmMessagesPayload(cleanId, this.store.getDmMessages(cleanId, cleanLimit, 0), false);
    });
  }

  async sendDmMessage({ conversationId, convId, text, replyToMessageId = '' } = {}) {
    const cleanConv = String(conversationId || convId || '').replace(/^c:/i, '').trim();
    const cleanText = String(text || '').trim();
    if (!cleanConv || !cleanText) throw new Error('missing_dm_params');
    const headers = this.buildHttpHeaders(`${X_ORIGIN}/messages/${encodeURIComponent(cleanConv)}`);
    if (!headers) throw new Error('no_session_cookies');

    const payload = {
      conversation_id: cleanConv,
      text: cleanText,
      request_id: crypto.randomUUID(),
      cards_platform: 'Web-12',
      include_cards: 1,
      include_quote_count: true,
      dm_users: false,
    };
    const cleanReply = String(replyToMessageId || '').replace(/[^0-9]/g, '');
    if (cleanReply) {
      payload.reply_to_dm_id = cleanReply;
    }

    const resp = await fetch(`${X_ORIGIN}/i/api/1.1/dm/new2.json?ext=mediaColor%2CaltText%2CeditControl&include_ext_alt_text=true&supports_reactions=true`, {
      method: 'POST',
      headers: { ...headers, 'Content-Type': 'application/json' },
      body: JSON.stringify(payload),
      signal: AbortSignal.timeout(12000),
    });
    const bodyText = await resp.text().catch(() => '');
    if (!resp.ok) {
      throw new Error(`dm_send_http_${resp.status}:${bodyText.slice(0, 120)}`);
    }
    const ownHandle = this.store.getSessionMeta().handle || '';
    const ownUserId = this.getOwnUserIdFromCookies();
    const parsed = this.norm.DirectMessageNormalizer.parseDmRestPayload(bodyText, ownUserId, ownHandle);
    let sentMessage = null;
    if (parsed && parsed.messagesByConversation) {
      for (const [cid, msgs] of parsed.messagesByConversation.entries()) {
        this.store.upsertDmMessages(cid, msgs);
        if (cid === cleanConv && msgs.length > 0) {
          sentMessage = msgs[msgs.length - 1];
        }
      }
    }
    return {
      ok: true,
      message: sentMessage,
      messageId: sentMessage ? String(sentMessage.id || '') : '',
      conversationId: cleanConv,
    };
  }

  async sendDmReaction({ conversationId, convId, messageId, emoji, remove = false } = {}) {
    const cleanConv = String(conversationId || convId || '').replace(/^c:/i, '').trim();
    const cleanMsgId = String(messageId || '').replace(/[^0-9]/g, '');
    const cleanEmoji = String(emoji || '').trim();
    if (!cleanConv || !cleanMsgId || !cleanEmoji) throw new Error('missing_reaction_params');
    const headers = this.buildHttpHeaders(`${X_ORIGIN}/messages/${encodeURIComponent(cleanConv)}`);
    if (!headers) throw new Error('no_session_cookies');

    const endpoint = remove
      ? `${X_ORIGIN}/i/api/1.1/dm/reaction/delete.json`
      : `${X_ORIGIN}/i/api/1.1/dm/reaction/new.json`;
    const body = {
      conversation_id: cleanConv,
      dm_id: cleanMsgId,
      reaction_key: 'emoji',
      emoji_reaction: cleanEmoji,
    };
    const resp = await fetch(endpoint, {
      method: 'POST',
      headers: { ...headers, 'Content-Type': 'application/json' },
      body: JSON.stringify(body),
      signal: AbortSignal.timeout(10000),
    });
    const text = await resp.text().catch(() => '');
    if (!resp.ok) {
      throw new Error(`dm_reaction_http_${resp.status}:${text.slice(0, 120)}`);
    }
    // Update cached message reactions optimistically
    const cachedMsgs = this.store.getDmMessages(cleanConv, 200);
    const ownUserId = this.getOwnUserIdFromCookies();
    const ownHandle = this.store.getSessionMeta().handle || '';
    const target = cachedMsgs.find((m) => m.id === cleanMsgId);
    if (target) {
      const existing = Array.isArray(target.reactions) ? target.reactions : [];
      if (remove) {
        target.reactions = existing.filter((r) => !(r.emoji === cleanEmoji && (r.mine || r.senderId === ownUserId)));
      } else {
        target.reactions = existing.filter((r) => !(r.mine || r.senderId === ownUserId));
        target.reactions.push({
          id: 'vps-' + Date.now(),
          emoji: cleanEmoji,
          reactionKey: 'emoji',
          senderId: ownUserId,
          senderHandle: ownHandle,
          senderName: ownHandle,
          mine: true,
          timestampMs: Date.now(),
        });
      }
      this.store.upsertDmMessages(cleanConv, [target]);
    }
    return { ok: true, removed: Boolean(remove), emoji: cleanEmoji };
  }

  // ── Interactions (Like / Retweet / Bookmark / Tweet / Reply) ────────
  async performAction(action, payload = {}) {
    return this.withLock(`action:${action}`, async () => {
      const page = await this.ensureSignedInSession();
      if (!page.url().startsWith(X_ORIGIN)) {
        await page.goto(`${X_ORIGIN}/home`, { waitUntil: 'domcontentloaded', timeout: 20000 });
        await sleep(1000);
      }
      const tweetId = String(payload.tweetId || '').replace(/[^0-9]/g, '');
      const interactMap = {
        like: { kind: 'like', desired: true, op: 'FavoriteTweet' },
        unlike: { kind: 'like', desired: false, op: 'UnfavoriteTweet' },
        retweet: { kind: 'repost', desired: true, op: 'CreateRetweet' },
        unretweet: { kind: 'repost', desired: false, op: 'DeleteRetweet' },
        bookmark: { kind: 'bookmark', desired: true, op: 'CreateBookmark' },
        unbookmark: { kind: 'bookmark', desired: false, op: 'DeleteBookmark' },
      };
      if (interactMap[action]) {
        if (!tweetId) throw new Error('missing_tweet_id');
        const spec = interactMap[action];
        const opWait = this.waitForApi((ev) => ev.op === spec.op, 8000, 1);
        const status = await page.evaluate(({ id, kind, desired }) => {
          if (window.__qyxV2 && typeof window.__qyxV2.interactAsync === 'function') {
            return window.__qyxV2.interactAsync('bridge-' + Date.now(), id, kind, desired);
          }
          return 'hook_missing';
        }, { id: tweetId, kind: spec.kind, desired: spec.desired });
        const events = status === 'confirmed' ? [] : await opWait;
        await this.persistContextCookies();
        return {
          ok: status === 'confirmed' || status === 'clicked' || events.length > 0,
          detail: status,
          confirmedByApi: events.length > 0,
        };
      }

      if (action === 'tweet' || action === 'reply') {
        const text = String(payload.text || '').trim();
        if (!text) throw new Error('empty_tweet_text');
        const targetUrl = action === 'reply' && tweetId
          ? `${X_ORIGIN}/i/web/status/${tweetId}`
          : `${X_ORIGIN}/compose/post`;
        await page.goto(targetUrl, { waitUntil: 'domcontentloaded', timeout: 20000 });
        const box = page.locator('[data-testid="tweetTextarea_0"]').first();
        await box.waitFor({ state: 'visible', timeout: 12000 });
        await box.click();
        await page.keyboard.insertText(text);
        const createWait = this.waitForApi((ev) => ev.op === 'CreateTweet', 12000, 1);
        const submitBtn = page.locator('[data-testid="tweetButton"], [data-testid="tweetButtonInline"]').first();
        await submitBtn.waitFor({ state: 'visible', timeout: 8000 });
        await submitBtn.click();
        const events = await createWait;
        await this.persistContextCookies();
        let createdId = '';
        for (const ev of events) {
          try {
            const parsed = JSON.parse(ev.body);
            createdId = String(parsed?.data?.create_tweet?.tweet_results?.result?.rest_id || '');
          } catch {}
        }
        return { ok: events.length > 0, tweetId: createdId };
      }

      throw new Error(`unsupported_action:${action}`);
    });
  }

  // ── 1-Minute Preload & Background Schedulers ────────────────────────
  async runBackgroundFeedPoll() {
    if (this.busy) return;
    const meta = this.store.getSessionMeta();
    if (!meta.signedIn) return;
    this.lastFeedPollAt = Date.now();
    this.feedPollTick++;
    const tab = this.feedPollTick % 3 === 0 ? 1 : 0;
    const homeRes = await this.fetchHomeLive(tab, false, 60, 0).catch(() => null);
    // If client enabled translation, pre-warm newest feed posts into SQLite translation cache!
    const prefLang = String(this.store.getKv('preferred_translate_lang', '') || '').trim();
    if (prefLang && homeRes && Array.isArray(homeRes.posts) && homeRes.posts.length > 0) {
      this.enrichPostsWithTranslation(homeRes.posts.slice(0, 20), prefLang, true);
    }
    // Also incrementally pre-cache own profile tabs (4 tabs × 400 posts) without blocking!
    await this.warmOwnProfileStep().catch(() => {});
  }

  async runBackgroundPushPoll() {
    const meta = this.store.getSessionMeta();
    const pushCfg = this.store.getPushConfig();
    if (!meta.signedIn || !pushCfg.enabled) return;
    const intervalMs = Math.max(30, Number(pushCfg.pollIntervalSec) || this.pushPollIntervalSec) * 1000;
    if (Date.now() - this.lastPushPollAt < intervalMs) return;
    this.lastPushPollAt = Date.now();
    await this.fetchNotifications(0, { refresh: true, dispatchPushes: true }).catch(() => {});
    if (pushCfg.notifyDms) {
      await this.fetchDmInbox({ refresh: true, dispatchPushes: true }).catch(() => {});
    }
  }

  async runMemoryWatchdog() {
    this.store.enforceStorageBudget();
    if (this.busy || !this.browser) return;
    const rssMb = readLinuxTreeRssMb();
    if (rssMb > this.maxBrowserRssMb) {
      await this.withLock('watchdogRestart', async () => {
        await this.closeBrowser();
        this.browserRestarts++;
      }).catch(() => {});
    }
  }

  getStatus() {
    const meta = this.store.getSessionMeta();
    const pushCfg = this.store.getPushConfig();
    const qidTokens = this.store.getQidPushTokens();
    const ownHandle = meta.handle || '';
    const appSecretConfigured = Boolean(String(process.env.QPUSH_APP_SECRET || '').trim());
    const qidReady = Boolean(
      (appSecretConfigured && (pushCfg.qidSub || qidTokens.sub)) ||
      qidTokens.refreshToken ||
      (qidTokens.idToken && (qidTokens.expiresAtMs === 0 || qidTokens.expiresAtMs > Date.now()))
    );
    const gqlCount = Object.keys(this.store.getGraphqlEndpoints()).length;
    return {
      ok: true,
      service: 'qwitter-bridge',
      version: '1.3.0',
      domain: String(process.env.BRIDGE_DOMAIN || '').trim(),
      httpsConfigured: Boolean(String(process.env.BRIDGE_DOMAIN || '').trim()),
      uptimeSec: Math.floor((Date.now() - this.startedAt) / 1000),
      nodeRssMb: readLinuxTreeRssMb(),
      dbSizeMb: Number((this.store.getDbSizeBytes() / (1024 * 1024)).toFixed(2)),
      gqlEndpointsCached: gqlCount,
      browserRunning: Boolean(this.browser && this.page && !this.page.isClosed()),
      browserRestarts: this.browserRestarts,
      busy: this.busy,
      session: {
        signedIn: Boolean(meta.signedIn),
        handle: ownHandle,
        name: meta.name || '',
        avatar: meta.avatar || '',
        syncedAt: meta.syncedAt || 0,
        lastVerifiedAt: meta.lastVerifiedAt || 0,
      },
      cache: {
        homeForYouCount: this.store.getFeedCount(0),
        homeFollowingCount: this.store.getFeedCount(1),
        homeForYouUpdatedAt: this.store.getFeedUpdatedAt(0),
        homeFollowingUpdatedAt: this.store.getFeedUpdatedAt(1),
        notificationsCount: this.store.getNotificationsCount(0),
        dmConversationsCount: this.store.getDmConversations(200).length,
        threadsCount: this.store.getThreadsCount(),
        profilesCount: this.store.getProfilesCount(),
        translationsCount: this.store.getTranslationsCount(),
        dmBackfillsActive: this.dmBackfillInFlight.size,
        ownProfileTabCounts: ownHandle ? [
          this.store.getProfileTabCount(ownHandle, 0),
          this.store.getProfileTabCount(ownHandle, 1),
          this.store.getProfileTabCount(ownHandle, 2),
          this.store.getProfileTabCount(ownHandle, 3),
        ] : [0, 0, 0, 0],
      },
      push: {
        enabled: pushCfg.enabled,
        provider: pushCfg.provider,
        qpushMode: pushCfg.qpushMode || 'auto',
        pollIntervalSec: pushCfg.pollIntervalSec,
        qpushConfigured: Boolean(qidReady || pushCfg.qpushKey),
        qidConnected: qidReady,
        qidSub: pushCfg.qidSub || qidTokens.sub || '',
        qidEmail: pushCfg.qidEmail || qidTokens.email || '',
        qidHasRefreshToken: Boolean(qidTokens.refreshToken),
        qpushAppSecretConfigured: appSecretConfigured,
        lastPollAt: this.lastPushPollAt,
        recentLogs: this.store.getRecentPushLogs(10),
      },
      lastError: this.lastError,
    };
  }
}
