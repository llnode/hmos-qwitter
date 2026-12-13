import crypto from 'node:crypto';
import { mkdirSync, readdirSync, readFileSync, rmSync } from 'node:fs';
import { join } from 'node:path';
let cachedPlaywrightFirefox = null;
async function getPlaywrightFirefox() {
  if (!cachedPlaywrightFirefox) {
    const pw = await import('playwright');
    cachedPlaywrightFirefox = pw.firefox;
  }
  return cachedPlaywrightFirefox;
}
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
import {
  DEFAULT_X_WEB_OPS,
  classifyApiUrl,
  extractCreatedTweetId,
  inspectGraphqlMutationResponse,
  mergeVariablesWithSample,
  profileTabOpName,
} from './xWebOps.mjs';
import { classifyCloudLoginDom } from './cloudLoginState.mjs';
import {
  cleanDmMessageText,
  extractPeerUserId,
  extractXChatMessageUuid,
  formatDmTimestampLabel,
  isBogusDmTitle,
  isDefaultAvatarUrl,
  isPlaceholderDmMessageText,
  isRealAvatarUrl,
  isRelativeTimeLabel,
  isValidDmConvId,
  mergeXChatChronologicalSlices,
  normalizeEmojiForCompare,
  normalizeXChatConvMeta,
  normalizeXChatMessageTime,
  parseRelativeDmTimeToMs,
  parseXChatInboxCatalogResponse,
  pickBestAvatar,
  splitGarbledXChatTitle,
} from './dmSanitizer.mjs';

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

export async function probeXCookiesIdentity(cookies = [], _upstreamProxy = '', { fetcher = fetch } = {}) {
  const list = normalizeIncomingCookies(cookies);
  const map = {};
  for (const c of list) {
    if (c && c.name && c.value && c.name !== '__cf_bm') {
      map[c.name] = c.value;
    }
  }
  const twidRaw = map.twid ? decodeURIComponent(String(map.twid)) : '';
  const twidMatch = twidRaw.match(/(\d{3,24})/);
  const result = {
    handle: '',
    name: '',
    avatar: '',
    userId: twidMatch ? twidMatch[1] : '',
  };
  if (!map.auth_token || !map.ct0) {
    return result;
  }
  const cookieHeader = Object.entries(map).map(([k, v]) => `${k}=${v}`).join('; ');
  const headers = {
    'user-agent': HTTP_UA,
    'accept': '*/*',
    'accept-language': 'zh-CN,zh;q=0.9,en;q=0.8',
    'authorization': X_PUBLIC_BEARER,
    'x-csrf-token': map.ct0,
    'x-twitter-auth-type': 'OAuth2Session',
    'x-twitter-active-user': 'yes',
    'x-twitter-client-language': 'zh-cn',
    'cookie': cookieHeader,
    'referer': `${X_ORIGIN}/home`,
    'origin': X_ORIGIN,
  };
  // 1. Primary (X 2026 live endpoint): /i/api/1.1/account/multi/list.json returns screen_name, name, user_id & avatar
  try {
    const rm = await fetcher(`${X_ORIGIN}/i/api/1.1/account/multi/list.json`, {
      method: 'GET',
      headers,
      signal: AbortSignal.timeout(7000),
    });
    if (rm && rm.ok) {
      const jm = await rm.json().catch(() => ({}));
      const users = Array.isArray(jm?.users) ? jm.users : [];
      const picked =
        (result.userId && users.find((u) => u && String(u.user_id || u.id_str || '') === result.userId)) ||
        users.find((u) => u && u.is_auth_valid !== false && u.screen_name) ||
        users[0] ||
        null;
      if (picked && typeof picked === 'object') {
        if (picked.screen_name) result.handle = String(picked.screen_name).replace(/^@/, '').trim();
        if (picked.name) result.name = String(picked.name).trim();
        const rawAv = picked.avatar_image_url || picked.profile_image_url_https || '';
        if (rawAv) {
          result.avatar = String(rawAv).replace('_normal.', '_400x400.');
        }
        const uid = String(picked.user_id || picked.id_str || '').trim();
        if (uid) result.userId = uid;
      }
    }
  } catch {}
  // 2. Fallback for older / alternate X API gateways
  if (!result.handle || !result.name) {
    try {
      const r = await fetcher(
        `${X_ORIGIN}/i/api/1.1/account/verify_credentials.json?include_entities=false&skip_status=true&include_email=false`,
        { method: 'GET', headers, signal: AbortSignal.timeout(7000) }
      );
      if (r && r.ok) {
        const j = await r.json().catch(() => ({}));
        if (j && typeof j === 'object') {
          if (!result.handle && j.screen_name) result.handle = String(j.screen_name).replace(/^@/, '').trim();
          if (!result.name && j.name) result.name = String(j.name).trim();
          if (!result.avatar && j.profile_image_url_https) {
            result.avatar = String(j.profile_image_url_https).replace('_normal.', '_400x400.');
          }
          if (!result.userId && j.id_str) result.userId = String(j.id_str).trim();
        }
      }
    } catch {}
  }
  if (!result.handle) {
    try {
      const r2 = await fetcher(`${X_ORIGIN}/i/api/1.1/account/settings.json`, {
        method: 'GET',
        headers,
        signal: AbortSignal.timeout(7000),
      });
      if (r2 && r2.ok) {
        const j2 = await r2.json().catch(() => ({}));
        if (j2 && j2.screen_name) {
          result.handle = String(j2.screen_name).replace(/^@/, '').trim();
        }
      }
    } catch {}
  }
  return result;
}

function readSingleProcessMemKb(pid, procDir) {
  // Prefer Proportional Set Size (Pss) from smaps_rollup so shared Firefox libraries
  // (e.g. libxul.so mapped across multiple helper processes) are not over-counted.
  try {
    const smaps = readFileSync(join(procDir, String(pid), 'smaps_rollup'), 'utf8');
    const pssMatch = smaps.match(/^Pss:\s+(\d+)\s+kB/m);
    if (pssMatch) return Number(pssMatch[1]) || 0;
    const rssMatch = smaps.match(/^Rss:\s+(\d+)\s+kB/m);
    if (rssMatch) return Number(rssMatch[1]) || 0;
  } catch {}
  try {
    const status = readFileSync(join(procDir, String(pid), 'status'), 'utf8');
    const vmRss = status.match(/^VmRSS:\s+(\d+)\s+kB/m);
    if (vmRss) return Number(vmRss[1]) || 0;
  } catch {}
  return 0;
}

export function readProcessTreeMemoryMb(rootPid = process.pid, procDir = '/proc') {
  const fallbackSelfMb = Math.round(process.memoryUsage().rss / (1024 * 1024));
  try {
    const entries = readdirSync(procDir);
    const childrenByPpid = new Map();
    const stateByPid = new Map();
    let rootFound = false;

    for (const name of entries) {
      if (!/^\d+$/.test(name)) continue;
      const pid = Number(name);
      let statText = '';
      try {
        statText = readFileSync(join(procDir, name, 'stat'), 'utf8');
      } catch {
        continue;
      }
      const rparen = statText.lastIndexOf(')');
      if (rparen === -1) continue;
      const rest = statText.slice(rparen + 2).trim().split(/\s+/);
      const state = rest[0] || '';
      const ppid = Number(rest[1]);
      if (!Number.isFinite(ppid)) continue;
      stateByPid.set(pid, state);
      if (pid === rootPid) rootFound = true;
      let list = childrenByPpid.get(ppid);
      if (!list) {
        list = [];
        childrenByPpid.set(ppid, list);
      }
      list.push(pid);
    }

    if (!rootFound) {
      return { totalMb: fallbackSelfMb, nodeMb: fallbackSelfMb, browserMb: 0, processCount: 1 };
    }

    const queue = [rootPid];
    const visited = new Set([rootPid]);
    let nodeKb = 0;
    let browserKb = 0;
    let processCount = 0;

    while (queue.length > 0) {
      const pid = queue.shift();
      const state = stateByPid.get(pid) || '';
      if (state !== 'Z') {
        const kb = readSingleProcessMemKb(pid, procDir);
        if (pid === rootPid) {
          nodeKb += kb;
        } else {
          browserKb += kb;
        }
        processCount++;
      }
      const kids = childrenByPpid.get(pid);
      if (kids) {
        for (const kid of kids) {
          if (!visited.has(kid)) {
            visited.add(kid);
            queue.push(kid);
          }
        }
      }
    }

    const nodeMb = nodeKb > 0 ? Math.round(nodeKb / 1024) : fallbackSelfMb;
    const browserMb = Math.round(browserKb / 1024);
    return {
      totalMb: nodeMb + browserMb,
      nodeMb,
      browserMb,
      processCount: Math.max(1, processCount),
    };
  } catch {
    return { totalMb: fallbackSelfMb, nodeMb: fallbackSelfMb, browserMb: 0, processCount: 1 };
  }
}

function readLinuxTreeRssMb() {
  return readProcessTreeMemoryMb().totalMb;
}

export class XBridgeEngine {
  constructor(store, opts = {}) {
    this.store = store;
    this.accountId = String(opts.accountId || 'primary');
    this.sharedStore = opts.sharedStore || store;
    this.browserCoordinator = opts.browserCoordinator || null;
    this.onSessionIdentityUpdated = typeof opts.onSessionIdentityUpdated === 'function' ? opts.onSessionIdentityUpdated : null;
    this.onCloudLoginFinalize = typeof opts.onCloudLoginFinalize === 'function' ? opts.onCloudLoginFinalize : null;
    this.norm = getNormalizers();
    this.upstreamProxy = String(opts.upstreamProxy || '').trim();
    this.feedPollIntervalSec = Math.max(45, Number(opts.feedPollIntervalSec) || 60);
    this.pushPollIntervalSec = Math.max(30, Number(opts.pushPollIntervalSec) || 60);
    this.maxBrowserRssMb = Math.max(300, Number(opts.maxBrowserRssMb) || 900);
    const rawIdleSec = opts.browserIdleSleepSec;
    this.browserIdleSleepMs =
      rawIdleSec === 0 || rawIdleSec === '0'
        ? 0
        : Math.max(30, Number(rawIdleSec) || 300) * 1000;

    this.browser = null;
    this.context = null;
    this.page = null;
    this.busy = false;
    this.lockChain = Promise.resolve();
    this.cloudLoginChain = Promise.resolve();
    this.waiters = [];
    this.startedAt = Date.now();
    this.lastActivityAt = Date.now();
    this.lastBrowserUseAt = 0;
    this.lastFeedPollAt = 0;
    this.lastPushPollAt = 0;
    this.lastOwnProfileWarmAt = 0;
    this.ownProfileWarmCursorTab = 0;
    this.feedPollTick = 0;
    this.lastError = '';
    this.browserRestarts = 0;
    this.browserIdleSleeps = 0;
    this.feedPollTimer = null;
    this.pushPollTimer = null;
    this.watchdogTimer = null;
    this.baselineNotifSynced = false;
    this.baselineDmSynced = false;
    this.bgRefreshInFlight = [false, false];
    this.userIdByHandle = new Map();
    this.cloudLogin = null;
    this.translator = new CloudBrowserTranslator(this.sharedStore);
    this.dmBackfillInFlight = new Set();
    this.exploreRefreshInFlight = new Set();
    this.bundleRefreshLastAt = 0;
    this.bundleRefreshPromise = null;
    this.firefoxProfileDir = join(store.dataDir, 'firefox-profile');
    this.xchatUsersById = new Map();
    this.xchatUsersByName = new Map();
    this.lastXChatInboxSyncAt = 0;
    this.xchatCatalogFetchedAt = 0;
    this.xchatInboxSyncInFlight = false;
    this.xchatPrewarmInFlight = false;
    this.priorityXChatConvId = '';
    this.xchatBackfillPromises = new Map();
    this.xchatLastMsgSyncAt = new Map();
  }

  wipeFirefoxProfile() {
    try {
      rmSync(this.firefoxProfileDir, { recursive: true, force: true });
    } catch {}
  }

  getXChatE2eeState() {
    const st = this.store.getKv('xchat_e2ee_state', { unlocked: false, unlockedAt: 0 });
    return {
      unlocked: Boolean(st && st.unlocked),
      unlockedAt: Number(st && st.unlockedAt) || 0,
    };
  }

  isXChatUnlocked() {
    return this.getXChatE2eeState().unlocked;
  }

  startSchedulers() {
    this.stopSchedulers();
    this.baselineNotifSynced = this.store.getNotifications(0, 1).length > 0;
    this.baselineDmSynced = this.store.getDmConversations(1).length > 0;

    // Warm up shortly after container start if session cookies already exist in SQLite
    const cookies = this.store.getCookies();
    if (cookies.some((c) => c.name === 'auth_token')) {
      this.warmupTimer = setTimeout(() => {
        this.warmupTimer = null;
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
    if (this.warmupTimer) clearTimeout(this.warmupTimer);
    if (this.feedPollTimer) clearInterval(this.feedPollTimer);
    if (this.pushPollTimer) clearInterval(this.pushPollTimer);
    if (this.watchdogTimer) clearInterval(this.watchdogTimer);
    this.warmupTimer = null;
    this.feedPollTimer = null;
    this.pushPollTimer = null;
    this.watchdogTimer = null;
  }

  async shutdown() {
    this.stopSchedulers();
    await this.cancelCloudLoginInternal();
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
        if (
          taskName !== 'watchdogIdleSleep' &&
          taskName !== 'watchdogRestart' &&
          (this.context || this.browser)
        ) {
          this.lastBrowserUseAt = Date.now();
        }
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
    this.lastBrowserUseAt = 0;
    if (this.browserCoordinator) {
      this.browserCoordinator.releaseIfOwner(this.accountId);
    }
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
      if (this.sharedStore && this.sharedStore !== this.store) {
        this.sharedStore.saveGraphqlEndpoint(normalizedOp, entry);
        if (rawOp !== normalizedOp) {
          this.sharedStore.saveGraphqlEndpoint(rawOp, entry);
        }
      }
    } catch {}
  }

  mergeVariablesWithSample(sample, overrides) {
    return mergeVariablesWithSample(sample, overrides);
  }

  async refreshXWebOpIdsFromBundle(force = false) {
    if (!force && Date.now() - this.bundleRefreshLastAt < 6 * 60 * 60 * 1000) {
      return 0;
    }
    if (this.bundleRefreshPromise) {
      return this.bundleRefreshPromise;
    }
    this.bundleRefreshPromise = (async () => {
      const headers = this.buildHttpHeaders(`${X_ORIGIN}/home`);
      if (!headers) return 0;
      const wantedByRawOp = new Map();
      for (const [normKey, spec] of Object.entries(DEFAULT_X_WEB_OPS)) {
        wantedByRawOp.set(spec.op, { normKey, spec });
      }
      try {
        const htmlResp = await fetch(`${X_ORIGIN}/home`, {
          headers: { 'User-Agent': HTTP_UA, Cookie: headers.Cookie },
          signal: AbortSignal.timeout(12000),
        });
        if (!htmlResp.ok) return 0;
        const html = await htmlResp.text();
        const entryMatch = html.match(/https:\/\/abs\.twimg\.com\/x-web\/x-web\/entry-client-[^"'\s)]+\.js/);
        if (!entryMatch) return 0;
        const base = 'https://abs.twimg.com/x-web/x-web/';
        const entryJs = await (await fetch(entryMatch[0], { signal: AbortSignal.timeout(12000) })).text();
        const hop1 = [...new Set([...entryJs.matchAll(/assets\/[A-Za-z0-9._-]+\.js/g)].map((m) => base + m[0]))];
        const allChunks = new Set(hop1);
        let updated = 0;
        const matched = new Set();

        const scanText = (txt) => {
          if (!txt || !txt.includes('operationKind:')) return;
          for (const m of txt.matchAll(/params:\{id:[`"']([A-Za-z0-9_-]{16,40})[`"'],metadata:\{\},name:[`"']([A-Za-z0-9_]+)[`"'],operationKind:[`"'](query|mutation)[`"']/g)) {
            const qid = m[1];
            const rawOp = m[2];
            const kind = m[3];
            const target = wantedByRawOp.get(rawOp);
            if (!target || matched.has(rawOp)) continue;
            matched.add(rawOp);
            const entry = {
              op: rawOp,
              queryId: qid,
              method: kind === 'mutation' ? 'POST' : 'GET',
              sampleVariables: target.spec.sampleVariables || null,
            };
            this.store.saveGraphqlEndpoint(target.normKey, entry);
            if (rawOp !== target.normKey) {
              this.store.saveGraphqlEndpoint(rawOp, entry);
            }
            if (this.sharedStore && this.sharedStore !== this.store) {
              this.sharedStore.saveGraphqlEndpoint(target.normKey, entry);
              if (rawOp !== target.normKey) {
                this.sharedStore.saveGraphqlEndpoint(rawOp, entry);
              }
            }
            updated++;
          }
        };

        for (let i = 0; i < hop1.length; i += 35) {
          await Promise.all(hop1.slice(i, i + 35).map(async (u) => {
            try {
              const r = await fetch(u, { signal: AbortSignal.timeout(8000) });
              if (!r.ok) return;
              const txt = await r.text();
              scanText(txt);
              for (const m of txt.matchAll(/assets\/[A-Za-z0-9._-]+\.js/g)) allChunks.add(base + m[0]);
              for (const m of txt.matchAll(/["']\.\/([A-Za-z0-9._-]+\.js)["']/g)) allChunks.add(base + 'assets/' + m[1]);
            } catch {}
          }));
        }

        const hop2 = [...allChunks].filter((u) => !hop1.includes(u));
        for (let i = 0; i < hop2.length && matched.size < wantedByRawOp.size; i += 60) {
          await Promise.all(hop2.slice(i, i + 60).map(async (u) => {
            try {
              const r = await fetch(u, { signal: AbortSignal.timeout(8000) });
              if (!r.ok) return;
              scanText(await r.text());
            } catch {}
          }));
        }

        this.bundleRefreshLastAt = Date.now();
        console.log(`[qwitter-bridge] refreshed ${updated} x-web Relay opIds from live CDN bundle`);
        return updated;
      } catch (err) {
        console.warn(`[qwitter-bridge] bundle opId refresh failed: ${err instanceof Error ? err.message : String(err)}`);
        return 0;
      } finally {
        this.bundleRefreshPromise = null;
      }
    })();
    return this.bundleRefreshPromise;
  }

  async callGraphqlDirect(
    opKey,
    variables = {},
    { preferPost = false, referer = `${X_ORIGIN}/home`, timeoutMs = 10000, allowBootstrap = true, retryOn404 = true } = {}
  ) {
    const headers = this.buildHttpHeaders(referer);
    if (!headers) return null;
    const endpoints = this.store.getGraphqlEndpoints();
    const sharedEndpoints = this.sharedStore && this.sharedStore !== this.store
      ? this.sharedStore.getGraphqlEndpoints()
      : {};
    const spec = endpoints[opKey] || sharedEndpoints[opKey] || (allowBootstrap ? DEFAULT_X_WEB_OPS[opKey] : null);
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
        // QueryId rotated — evict and try refreshing from live x-web bundle once
        this.store.deleteGraphqlEndpoint(opKey);
        if (rawOp !== opKey) this.store.deleteGraphqlEndpoint(rawOp);
        if (retryOn404) {
          const refreshed = await this.refreshXWebOpIdsFromBundle(true);
          if (refreshed > 0) {
            return this.callGraphqlDirect(opKey, variables, {
              preferPost,
              referer,
              timeoutMs,
              allowBootstrap: false,
              retryOn404: false,
            });
          }
        }
        return null;
      }
      if (!resp.ok) {
        const errTxt = await resp.text().catch(() => '');
        console.warn(`[qwitter-bridge] direct GQL ${opKey} (${usePost ? 'POST' : 'GET'}) HTTP ${resp.status}: ${errTxt.slice(0, 180)}`);
        return null;
      }
      const bodyText = await resp.text();
      if (!bodyText || bodyText.length < 2) return null;
      return { op: opKey, rawOp, body: bodyText, status: resp.status };
    } catch {
      return null;
    }
  }

  async ensurePage() {
    if (this.page && !this.page.isClosed()) {
      this.lastBrowserUseAt = Date.now();
      return this.page;
    }
    await this.closeBrowser();
    if (this.browserCoordinator) {
      await this.browserCoordinator.acquireFor(this.accountId, () => this.closeBrowser());
    }

    mkdirSync(this.firefoxProfileDir, { recursive: true });
    for (const lockName of ['lock', '.parentlock']) {
      try { rmSync(join(this.firefoxProfileDir, lockName), { force: true }); } catch {}
    }
    const launchOpts = {
      headless: true,
      viewport: { width: 1280, height: 900 },
      locale: 'zh-CN',
      timezoneId: 'Asia/Singapore',
      firefoxUserPrefs: {
        'browser.cache.disk.enable': false,
        'browser.cache.disk.capacity': 0,
        'browser.sessionstore.resume_from_crash': false,
      },
    };
    if (this.upstreamProxy) {
      launchOpts.proxy = { server: this.upstreamProxy };
    }
    const firefox = await getPlaywrightFirefox();
    this.context = await firefox.launchPersistentContext(this.firefoxProfileDir, launchOpts);
    this.browser = this.context.browser();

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

    const existingPages = this.context.pages();
    this.page = existingPages.length > 0 ? existingPages[0] : await this.context.newPage();
    this.page.setDefaultTimeout(20000);
    this.page.on('request', (req) => {
      this.captureGraphqlEndpointFromRequest(req);
    });
    this.page.on('response', (resp) => {
      this.handleNetworkResponse(resp).catch(() => {});
    });
    this.lastBrowserUseAt = Date.now();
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

    if (/UsersByIds|XChat|InitialXChat|InboxPage|ChatConversation/i.test(op)) {
      try {
        const users = this.norm.DirectMessageNormalizer.parseXChatUsersGraphQL(bodyText);
        if (Array.isArray(users) && users.length > 0) {
          for (const u of users) {
            if (!u) continue;
            if (u.id) this.xchatUsersById.set(String(u.id), u);
            if (u.name) this.xchatUsersByName.set(String(u.name).trim().toLowerCase(), u);
            if (u.handle) {
              this.xchatUsersByName.set(String(u.handle).trim().toLowerCase(), u);
              this.xchatUsersByName.set('@' + String(u.handle).trim().toLowerCase(), u);
            }
          }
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
          if (this.onSessionIdentityUpdated) {
            this.onSessionIdentityUpdated(this.store.getSessionMeta());
          }
          return { signedIn: true, handle: info.handle || '' };
        }
      }
      return { signedIn: false, handle: '' };
    } catch {
      return { signedIn: false, handle: '' };
    }
  }

  async syncSession({ cookies, cookieHeader, handle = '', name = '', avatar = '', userId = '' }) {
    const normalized = normalizeIncomingCookies(cookies && cookies.length ? cookies : cookieHeader);
    if (!normalized.some((c) => c.name === 'auth_token')) {
      throw new Error('missing_auth_token_cookie');
    }
    return this.withLock('syncSession', async () => {
      this.store.setCookies(normalized);
      const initMeta = {
        signedIn: true,
        handle: String(handle || '').replace(/^@/, '').trim(),
        name: String(name || '').trim(),
        avatar: String(avatar || '').trim(),
        syncedAt: Date.now(),
      };
      if (userId) initMeta.userId = String(userId).trim();
      this.store.setSessionMeta(initMeta);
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
      const postMeta = this.store.getSessionMeta();
      if (!postMeta.handle || !postMeta.name) {
        await this.probeViewerIdentityDirect().catch(() => {});
      }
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
      if (this.onSessionIdentityUpdated) {
        this.onSessionIdentityUpdated(this.store.getSessionMeta());
      }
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
      this.wipeFirefoxProfile();
      this.store.clearSession();
      this.baselineNotifSynced = false;
      this.baselineDmSynced = false;
      this.lastXChatInboxSyncAt = 0;
      this.xchatUsersById.clear();
      this.xchatUsersByName.clear();
      return { ok: true };
    });
  }

  // ── Cloud X Login on VPS (Zero phone WebView login — consistent desktop Firefox fingerprint & IP) ──
  withCloudLoginLock(taskName, fn, timeoutMs = 55000) {
    const run = async () => {
      let timer = null;
      try {
        const timeoutPromise = new Promise((_, reject) => {
          timer = setTimeout(() => reject(new Error(`${taskName}_timeout`)), timeoutMs);
        });
        return await Promise.race([fn(), timeoutPromise]);
      } finally {
        if (timer) clearTimeout(timer);
      }
    };
    const next = this.cloudLoginChain.then(run, run);
    this.cloudLoginChain = next.catch(() => {});
    return next;
  }

  async cancelCloudLoginInternal() {
    if (this.cloudLogin) {
      if (this.cloudLogin.timer) clearTimeout(this.cloudLogin.timer);
      if (this.cloudLogin.page && !this.cloudLogin.page.isClosed()) {
        await this.cloudLogin.page.close().catch(() => {});
      }
      if (this.cloudLogin.context) {
        await this.cloudLogin.context.close().catch(() => {});
      }
      if (this.cloudLogin.browser) {
        await this.cloudLogin.browser.close().catch(() => {});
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
      choices: Array.isArray(this.cloudLogin.choices) ? this.cloudLogin.choices : [],
      canSwitchMethod: Boolean(this.cloudLogin.canSwitchMethod),
      switchMethodLabel: this.cloudLogin.switchMethodLabel || '',
    };
  }

  async inspectCloudLoginState(page, loginContext, ctx = {}) {
    const cookies = await loginContext.cookies([X_ORIGIN, 'https://twitter.com']).catch(() => []);
    const hasAuth = cookies.some((c) => c.name === 'auth_token' && c.value);
    const hasCt0 = cookies.some((c) => c.name === 'ct0' && c.value);
    const curUrl = page.url();

    const dom = await page.evaluate(() => {
      const isTrulyVisible = (el) => {
        if (!el) return false;
        if (el.disabled || el.inert || el.hasAttribute('inert')) return false;
        if (el.getAttribute('aria-hidden') === 'true' || el.getAttribute('aria-disabled') === 'true') return false;
        const r = el.getBoundingClientRect();
        if (r.width <= 0 || r.height <= 0) return false;
        let cur = el;
        while (cur && cur !== document.body) {
          if (cur.inert || cur.hasAttribute('inert') || cur.getAttribute('aria-hidden') === 'true') return false;
          const cs = getComputedStyle(cur);
          if (cs.display === 'none' || cs.visibility === 'hidden' || parseFloat(cs.opacity) <= 0.01) return false;
          cur = cur.parentElement;
        }
        return true;
      };
      const firstVisible = (sel) => {
        for (const el of document.querySelectorAll(sel)) {
          if (isTrulyVisible(el)) return el;
        }
        return null;
      };
      const allVisible = (sel) => Array.from(document.querySelectorAll(sel)).filter(isTrulyVisible);

      const captchaEl = firstVisible(
        'iframe[src*="arkose" i], iframe[src*="funcaptcha" i], iframe[src*="captcha" i], iframe[title*="verification" i], iframe[title*="challenge" i], [data-testid*="arkose" i]'
      );

      // Truly visible password input (ignores X JF Onboarding inert + opacity:0 autofill decoy!)
      const pwdEl = firstVisible(
        'input[name="password"], input[type="password"], input[autocomplete="current-password"], #jf-input-password'
      );

      // 2FA / OTP / OCF verification code input (supports both 2026 JF .jf-code-input-field & legacy OCF)
      const otpCodeEl = firstVisible(
        'input.jf-code-input-field, input[autocomplete="one-time-code"], input[inputmode="numeric"]'
      );
      const ocfCodeEl = otpCodeEl || firstVisible(
        'input[data-testid="ocfEnterTextTextInput"], input[name*="code" i], input[name*="otp" i], input[name*="totp" i], input[name*="challenge" i], input[name*="verification" i], input[name*="backup" i], input[id*="code" i], input[id*="otp" i], input[id*="totp" i], input[id*="challenge" i]'
      );

      // Username / email / phone identifier input (supports 2026 JF #jf-input-username_or_email & legacy OCF)
      const userEl = firstVisible(
        '#jf-input-username_or_email, input[name="username_or_email"], input[autocomplete="username"], input[name="text"], input[name="username"], input[name="email"], input[type="email"], input[type="tel"], input[name="phone"]'
      );

      // Fallback: any truly visible interactive text-like input inside the page
      const genericInputEl = allVisible('input').find((el) => {
        const t = (el.type || 'text').toLowerCase();
        return t === 'text' || t === 'email' || t === 'tel' || t === 'number' || t === 'search';
      }) || null;

      // Extract step prompt / heading from both OCF headings and JF Onboarding form text
      const headingRaw = [];
      const seenHeading = new Set();
      const boilerplateRe = /^(继续|下一步|登录|登入|返回|取消|或|使用手机继续|使用\s*Google\s*继续|使用\s*Apple\s*继续|通过\s*Google\s*继续操作|Continue|Next|Log in|Sign in|Or|Sign in with Google|Sign in with Apple|Continue with Google|Continue with Apple)$/i;
      const legalRe = /(服务条款|隐私政策|Cookie 使用政策|Terms of Service|Privacy Policy|Cookie Use)/i;
      for (const el of document.querySelectorAll('h1, h2, h3, [role="heading"], [data-testid="ocfEnterTextSubtitle"], form p, [role="dialog"] p')) {
        if (!isTrulyVisible(el)) continue;
        if (el.closest('button, a, [role="button"]')) continue;
        const txt = (el.innerText || el.textContent || '').trim().replace(/\s+/g, ' ');
        if (!txt || txt.length > 220) continue;
        if (boilerplateRe.test(txt) || legalRe.test(txt)) continue;
        if (!seenHeading.has(txt)) {
          seenHeading.add(txt);
          headingRaw.push(txt);
        }
      }
      const heading = headingRaw.slice(0, 3).join(' — ');

      // Collect alerts & JF inline errors (note: jf-sr-only errors use role="alert" / id$="-error")
      const alertSet = new Set();
      for (const el of document.querySelectorAll('[role="alert"], [data-testid="toast"], [id$="-error"], [aria-live="assertive"]')) {
        const cs = getComputedStyle(el);
        if (cs.display === 'none' || cs.visibility === 'hidden') continue;
        const txt = (el.innerText || el.textContent || '').trim().replace(/\s+/g, ' ');
        if (txt && txt.length <= 240) alertSet.add(txt);
      }
      const alertText = Array.from(alertSet).join(' ');

      // Detect "Choose a different verification method" / "Use backup code" / "Try another way" links/buttons
      const switchMethodRe = /(choose a different|another (verification )?method|try another way|use a? ?backup code|use another|different method|其他验证方式|选择其他|更换验证|换一种|使用备用码|备用码|其他方式|使用密码|验证器应用)/i;
      let switchMethodLabel = '';
      for (const el of allVisible('button, a, [role="button"], [role="link"]')) {
        const txt = (el.innerText || el.textContent || '').trim().replace(/\s+/g, ' ');
        if (txt && txt.length <= 80 && switchMethodRe.test(txt)) {
          switchMethodLabel = txt;
          break;
        }
      }

      // Detect multi-method choice lists across BOTH 2026 JetFuel Onboarding (<div role="button" tabindex="0"> / <button>)
      // and legacy OCF (<input type="radio"> / <select>):
      const methodChoices = [];
      const seenChoice = new Set();
      const chromeIgnoreRe = /^(next|continue|confirm|submit|cancel|back|close|log in|sign in|sign up|create account|下一步|继续|確認|确认|提交|取消|返回|关闭|登录|登入|注册|註冊|忘记密码|忘記密碼|forgot password|隐私|条款|帮助|联系我们|cookie|google|apple|x)$/i;
      const chromeSubRe = /(continue with google|sign in with google|continue with apple|sign in with apple|使用\s*google|通过\s*google|使用\s*apple|privacy policy|terms of service|help center|条款|隐私政策|cookie 使用)/i;
      const pushChoice = (raw) => {
        const txt = String(raw || '').trim().replace(/\s+/g, ' ');
        if (!txt || txt.length < 2 || txt.length > 130 || seenChoice.has(txt)) return;
        if (chromeIgnoreRe.test(txt) || chromeSubRe.test(txt)) return;
        seenChoice.add(txt);
        methodChoices.push(txt);
      };

      for (const rEl of document.querySelectorAll('input[type="radio"]')) {
        const labelEl = rEl.closest('label') ||
          (rEl.id ? document.querySelector(`label[for="${CSS.escape(rEl.id)}"]`) : null) ||
          rEl.closest('[role="radio"], li, div');
        if (!labelEl || (!isTrulyVisible(rEl) && !isTrulyVisible(labelEl))) continue;
        pushChoice(labelEl.innerText || labelEl.textContent || rEl.getAttribute('aria-label') || '');
      }
      for (const rEl of allVisible('[role="radio"], [role="option"], [role="menuitemradio"]')) {
        pushChoice(rEl.innerText || rEl.textContent || rEl.getAttribute('aria-label') || '');
      }
      for (const selEl of allVisible('select')) {
        for (const opt of selEl.querySelectorAll('option')) {
          if (opt.disabled || !opt.value) continue;
          pushChoice(opt.textContent || opt.label || '');
        }
      }
      if (methodChoices.length === 0) {
        const methodBtnRe = /(password|authenticator|authentication app|text message|sms|email|mail|phone|call|username|backup code|security key|passkey|send.*code|密码|密碼|验证器|驗證器|身份验证|身份驗證|短信|簡訊|电邮|電郵|邮件|郵件|邮箱|郵箱|手机|手機|电话|電話|用户名|用戶名|尾号|尾號|备用码|備用碼|安全密钥|通行密钥|发送.*代码|发送.*验证码|使用.*登录|\*\*\*|@)/i;
        for (const btn of allVisible('label, button, [role="button"], a, [tabindex="0"]')) {
          if (btn.matches('input, textarea, select')) continue;
          const r = btn.getBoundingClientRect();
          if (r.width < 60 || r.height < 22) continue;
          const txt = (btn.innerText || btn.textContent || btn.getAttribute('aria-label') || '').trim().replace(/\s+/g, ' ');
          if (txt && txt.length <= 120 && methodBtnRe.test(txt)) {
            pushChoice(txt);
          }
        }
      }
      // Broad fallback when heading asks to choose OR when no input box is visible on screen (X JF Onboarding choice screens)
      const headingAsksPick = /(请从下方选择|从下方选择|选择一项|選擇一項|选择验证|選擇驗證|选择电邮|選擇電郵|电邮或手机|電郵或手機|邮箱或手机|郵箱或手機|choose|select|pick|where should we send|verify your identity)/i.test(heading);
      const noVisibleInputs = !pwdEl && !ocfCodeEl && !userEl && !genericInputEl;
      if (methodChoices.length === 0 && (headingAsksPick || noVisibleInputs)) {
        const formRoot = document.querySelector('[role="dialog"], form, main') || document.body;
        const clickables = Array.from(formRoot.querySelectorAll('button, [role="button"], label, [role="listitem"], [tabindex="0"]'))
          .filter((el) => !el.matches('input, textarea, select') && isTrulyVisible(el));
        for (const el of clickables) {
          // Skip outer wrapper if a direct clickable child inside it carries the exact same text
          const r = el.getBoundingClientRect();
          if (r.width < 70 || r.height < 24 || r.height > 180) continue;
          const txt = (el.innerText || el.textContent || el.getAttribute('aria-label') || '').trim().replace(/\s+/g, ' ');
          if (!txt || txt.length > 120) continue;
          if (heading && txt === heading) continue;
          pushChoice(txt);
        }
      }

      const activeInput = ocfCodeEl || pwdEl || userEl || genericInputEl;
      const inputSig = activeInput
        ? `${activeInput.id || ''}|${activeInput.name || ''}|${activeInput.type || ''}|${activeInput.autocomplete || ''}|${activeInput.getAttribute('data-testid') || ''}`
        : '';

      return {
        hasCaptcha: Boolean(captchaEl),
        hasPassword: Boolean(pwdEl),
        hasUsername: Boolean(userEl),
        hasCodeInput: Boolean(ocfCodeEl),
        codeInputKind: otpCodeEl ? 'otp' : (ocfCodeEl ? 'ocf' : ''),
        hasGenericTextInput: Boolean(genericInputEl),
        inputSig,
        heading: heading.slice(0, 260),
        alertText: alertText.slice(0, 260),
        switchMethodLabel,
        methodChoices: methodChoices.slice(0, 8),
        hasPasskeyPrompt: /passkey|security key|webauthn|安全密钥|通行密钥|物理密钥/i.test(heading),
      };
    }).catch(() => ({
      hasCaptcha: false,
      hasPassword: false,
      hasUsername: false,
      hasCodeInput: false,
      codeInputKind: '',
      hasGenericTextInput: false,
      inputSig: '',
      heading: '',
      alertText: '',
      switchMethodLabel: '',
      methodChoices: [],
      hasPasskeyPrompt: false,
    }));

    return classifyCloudLoginDom(dom, {
      hasAuth,
      hasCt0,
      curUrl,
      identifierSubmitted: Boolean(ctx.identifierSubmitted),
      passwordSubmitted: Boolean(ctx.passwordSubmitted),
      hasPendingPassword: Boolean(this.cloudLogin?.pendingPassword),
    });
  }

  async waitCloudLoginTransition(page, loginContext, timeoutMs = 14000, prev = {}) {
    const deadline = Date.now() + timeoutMs;
    const prevState = typeof prev === 'string' ? prev : (prev.state || '');
    const prevSig = typeof prev === 'string' ? '' : (prev.inputSig || '');
    const prevPrompt = typeof prev === 'string' ? '' : (prev.prompt || '');
    const ctx = typeof prev === 'string' ? {} : (prev.ctx || {});
    let last = { state: 'loading', inputSig: '', prompt: '' };
    while (Date.now() < deadline) {
      last = await this.inspectCloudLoginState(page, loginContext, ctx);
      if (last.state === 'signed_in' || last.state === 'captcha_required' || last.state === 'switch_method_auto' || last.state === 'auto_choose_method') {
        return last;
      }
      const changed =
        last.state !== prevState ||
        Boolean(last.alertText) ||
        (last.state === 'challenge' && ((last.inputSig && last.inputSig !== prevSig) || (last.prompt && last.prompt !== prevPrompt)));
      if (last.state !== 'loading' && changed) {
        return last;
      }
      await sleep(420);
    }
    return last;
  }

  async fillVisibleLoginInput(page, selector, value) {
    const found = await page.evaluate((sel) => {
      const isTrulyVisible = (el) => {
        if (!el || el.disabled || el.inert || el.hasAttribute('inert')) return false;
        if (el.getAttribute('aria-hidden') === 'true' || el.getAttribute('aria-disabled') === 'true') return false;
        const r = el.getBoundingClientRect();
        if (r.width <= 0 || r.height <= 0) return false;
        let cur = el;
        while (cur && cur !== document.body) {
          if (cur.inert || cur.hasAttribute('inert') || cur.getAttribute('aria-hidden') === 'true') return false;
          const cs = getComputedStyle(cur);
          if (cs.display === 'none' || cs.visibility === 'hidden' || parseFloat(cs.opacity) <= 0.01) return false;
          cur = cur.parentElement;
        }
        return true;
      };
      for (const el of document.querySelectorAll('[data-qyx-login-target]')) {
        el.removeAttribute('data-qyx-login-target');
      }
      for (const el of document.querySelectorAll(sel)) {
        if (isTrulyVisible(el)) {
          el.setAttribute('data-qyx-login-target', '1');
          return true;
        }
      }
      return false;
    }, selector).catch(() => false);

    if (!found) {
      throw new Error('visible_login_input_not_found');
    }
    const loc = page.locator('[data-qyx-login-target="1"]').first();
    await loc.click({ timeout: 5000 }).catch(() => {});
    await loc.fill('', { timeout: 5000 }).catch(() => {});
    await loc.fill(value, { timeout: 8000 });
    const actualVal = await loc.inputValue().catch(() => '');
    if (actualVal !== value) {
      await loc.click({ timeout: 3000 }).catch(() => {});
      await page.keyboard.press('ControlOrMeta+a').catch(() => {});
      await page.keyboard.type(value, { delay: 25 }).catch(() => {});
    }
  }

  async clickVisibleTextElement(page, labelText) {
    const clean = String(labelText || '').trim();
    if (!clean) return false;
    const marked = await page.evaluate((target) => {
      const isTrulyVisible = (el) => {
        if (!el || el.disabled || el.inert || el.hasAttribute('inert')) return false;
        if (el.getAttribute('aria-hidden') === 'true' || el.getAttribute('aria-disabled') === 'true') return false;
        const r = el.getBoundingClientRect();
        if (r.width <= 0 || r.height <= 0) return false;
        let cur = el;
        while (cur && cur !== document.body) {
          if (cur.inert || cur.hasAttribute('inert') || cur.getAttribute('aria-hidden') === 'true') return false;
          const cs = getComputedStyle(cur);
          if (cs.display === 'none' || cs.visibility === 'hidden' || parseFloat(cs.opacity) <= 0.01) return false;
          cur = cur.parentElement;
        }
        return true;
      };
      for (const el of document.querySelectorAll('[data-qyx-click-target]')) {
        el.removeAttribute('data-qyx-click-target');
      }
      const norm = target.toLowerCase();
      // 1. Check <select> dropdown options first
      for (const selEl of document.querySelectorAll('select')) {
        if (!isTrulyVisible(selEl)) continue;
        for (const opt of selEl.querySelectorAll('option')) {
          const ot = (opt.textContent || opt.label || '').trim().replace(/\s+/g, ' ').toLowerCase();
          if (ot && (ot === norm || ot.includes(norm))) {
            selEl.value = opt.value;
            selEl.dispatchEvent(new Event('input', { bubbles: true }));
            selEl.dispatchEvent(new Event('change', { bubbles: true }));
            return 'select';
          }
        }
      }
      // 2. Check visible labels, radio containers, options, buttons, links, and JetFuel tabindex=0 choice cards
      const candidates = Array.from(document.querySelectorAll('label, button, a, [role="button"], [role="link"], [role="radio"], [role="option"], [role="menuitemradio"], [tabindex="0"]'))
        .filter((el) => !el.matches('input, textarea, select') && isTrulyVisible(el));
      const textOf = (el) => (el.innerText || el.textContent || el.getAttribute('aria-label') || '').trim().replace(/\s+/g, ' ').toLowerCase();
      let picked = candidates.find((el) => textOf(el) === norm);
      if (!picked) {
        picked = candidates.find((el) => textOf(el).includes(norm));
      }
      if (!picked) return false;
      const isRadio = Boolean(picked.matches('label, [role="radio"], [role="option"], [role="menuitemradio"]') || picked.querySelector('input[type="radio"]'));
      picked.setAttribute('data-qyx-click-target', isRadio ? 'radio' : 'btn');
      return isRadio ? 'radio' : 'btn';
    }, clean).catch(() => false);

    if (!marked) return false;
    if (marked === 'select') {
      await sleep(250);
      await this.clickLoginNextButton(page);
      return true;
    }
    const beforeUrl = page.url();
    const beforeHead = await page.evaluate(() => (document.querySelector('h1, h2, [role="heading"]')?.innerText || '').trim()).catch(() => '');
    await page.locator('[data-qyx-click-target]').first().click({ timeout: 6000 }).catch(() => {});
    if (marked === 'radio') {
      await sleep(280);
      await this.clickLoginNextButton(page);
      return true;
    }
    // For JetFuel <div role="button"> / <button> selection cards: if clicking only highlights/selects the option
    // and keeps us on the same screen with an active "Next / Continue / 下一步 / 继续 / 发送" button, click Next automatically!
    await sleep(520);
    const afterUrl = page.url();
    const afterHead = await page.evaluate(() => (document.querySelector('h1, h2, [role="heading"]')?.innerText || '').trim()).catch(() => '');
    if (afterUrl === beforeUrl && afterHead === beforeHead) {
      await this.clickLoginNextButton(page);
    }
    return true;
  }

  async clickLoginNextButton(page) {
    // Wait up to ~900ms for React (e.g. X JF Onboarding) to enable <button type="submit"> after input fill
    for (let attempt = 0; attempt < 4; attempt++) {
      const marked = await page.evaluate(() => {
        const isTrulyVisible = (el) => {
          if (!el || el.disabled || el.inert || el.hasAttribute('inert')) return false;
          if (el.getAttribute('aria-hidden') === 'true' || el.getAttribute('aria-disabled') === 'true') return false;
          const r = el.getBoundingClientRect();
          if (r.width <= 0 || r.height <= 0) return false;
          let cur = el;
          while (cur && cur !== document.body) {
            if (cur.inert || cur.hasAttribute('inert') || cur.getAttribute('aria-hidden') === 'true') return false;
            const cs = getComputedStyle(cur);
            if (cs.display === 'none' || cs.visibility === 'hidden' || parseFloat(cs.opacity) <= 0.01) return false;
            cur = cur.parentElement;
          }
          return true;
        };
        for (const el of document.querySelectorAll('[data-qyx-next-btn]')) {
          el.removeAttribute('data-qyx-next-btn');
        }
        const prioritySelectors = [
          '[data-testid="LoginForm_Login_Button"]',
          '[data-testid="ocfEnterTextNextButton"]',
          'button[type="submit"]',
        ];
        for (const sel of prioritySelectors) {
          for (const el of document.querySelectorAll(sel)) {
            if (isTrulyVisible(el)) {
              el.setAttribute('data-qyx-next-btn', '1');
              return true;
            }
          }
        }
        const isMatch = (txt) => /^(next|log in|sign in|confirm|submit|continue|verify|下一步|登录|登入|确认|提交|继续|验证|驗證)$/i.test(txt);
        for (const btn of document.querySelectorAll('button, [role="button"]')) {
          if (!isTrulyVisible(btn)) continue;
          const txt = (btn.innerText || btn.textContent || '').trim().replace(/\s+/g, ' ');
          if (isMatch(txt)) {
            btn.setAttribute('data-qyx-next-btn', '1');
            return true;
          }
        }
        return false;
      }).catch(() => false);

      if (marked) {
        await page.locator('[data-qyx-next-btn="1"]').first().click({ timeout: 6000 }).catch(() => {});
        return;
      }
      await sleep(220);
    }
    await page.keyboard.press('Enter').catch(() => {});
  }

  async finalizeCloudLoginSuccess(loginPage, loginContext) {
    if (!loginPage.url().startsWith(`${X_ORIGIN}/home`)) {
      await loginPage.goto(`${X_ORIGIN}/home`, { waitUntil: 'domcontentloaded', timeout: 15000 }).catch(() => {});
      await sleep(1200);
    }
    const allCookies = await loginContext.cookies([X_ORIGIN, 'https://twitter.com']).catch(() => []);
    const relevant = allCookies.filter(
      (c) => (c.domain.includes('x.com') || c.domain.includes('twitter.com')) && c.name !== '__cf_bm'
    );
    const newAuthCookie = relevant.find((c) => c.name === 'auth_token' && c.value);
    if (!newAuthCookie) {
      throw new Error('cloud_login_no_auth_cookie');
    }
    const addAccount = this.cloudLogin ? this.cloudLogin.addAccount !== false : true;
    const identity = await probeXCookiesIdentity(relevant).catch(() => ({ handle: '', name: '', avatar: '', userId: '' }));

    await this.cancelCloudLoginInternal();

    if (this.onCloudLoginFinalize) {
      const res = await this.onCloudLoginFinalize({ cookies: relevant, identity, addAccount });
      console.log(`[qwitter-bridge] cloudLogin signed_in accountId=${res.accountId || ''} handle=@${res.session?.handle || 'unknown'} seeded=${res.seededPosts || 0}`);
      return res;
    }

    return this.withLock('cloudLogin:finalize', async () => {
      const prevAuthCookie = this.store.getCookies().find((c) => c.name === 'auth_token' && c.value);
      const switchingAccount = Boolean(prevAuthCookie && prevAuthCookie.value !== newAuthCookie.value);

      await this.closeBrowser();
      if (switchingAccount) {
        this.wipeFirefoxProfile();
        this.store.clearSession();
        this.baselineNotifSynced = false;
        this.baselineDmSynced = false;
        this.lastXChatInboxSyncAt = 0;
        this.xchatUsersById.clear();
        this.xchatUsersByName.clear();
      }
      this.store.setCookies(relevant);
      this.store.setSessionMeta({
        signedIn: true,
        syncedAt: Date.now(),
        lastVerifiedAt: Date.now(),
      });

      let seededCount = 0;
      try {
        const page = await this.ensurePage();
        const homeWait = this.waitForApi(
          (ev) => ev.op === 'HomeTimeline' || ev.op === 'HomeLatestTimeline',
          12000,
          1
        );
        await page.goto(`${X_ORIGIN}/home`, { waitUntil: 'domcontentloaded', timeout: 20000 });
        const events = await homeWait;
        await sleep(300);
        await this.probeAuthFromPage(page);
        await this.persistContextCookies();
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
      this.lastError = '';
      setTimeout(() => { this.warmOwnProfileStep().catch(() => {}); }, 3000);
      const meta = this.store.getSessionMeta();
      console.log(`[qwitter-bridge] cloudLogin signed_in handle=@${meta.handle || 'unknown'} seeded=${seededCount}`);
      return {
        ok: true,
        status: 'signed_in',
        session: meta,
        seededPosts: seededCount,
      };
    }, 35000);
  }

  buildChallengeResponse(sessionId, st, extraMessage = '') {
    if (this.cloudLogin && this.cloudLogin.id === sessionId) {
      this.cloudLogin.status = 'challenge';
      this.cloudLogin.challengeType = st.challengeType || '2fa';
      this.cloudLogin.prompt = st.prompt || '';
      this.cloudLogin.message = extraMessage || st.alertText || '';
      this.cloudLogin.choices = Array.isArray(st.choices) ? st.choices : [];
      this.cloudLogin.canSwitchMethod = Boolean(st.canSwitchMethod);
      this.cloudLogin.switchMethodLabel = st.switchMethodLabel || '';
      this.cloudLogin.lastInputSig = st.inputSig || '';
    }
    return {
      ok: true,
      status: 'challenge',
      sessionId,
      challengeType: st.challengeType || '2fa',
      prompt: st.prompt || '',
      message: extraMessage || st.alertText || '',
      choices: Array.isArray(st.choices) ? st.choices : [],
      canSwitchMethod: Boolean(st.canSwitchMethod),
      switchMethodLabel: st.switchMethodLabel || '',
    };
  }

  async resolvePostActionLoginState(loginPage, loginContext, sessionId, st) {
    // Auto-select "Use password" if X asks user to choose between Password vs Email Code and password was already entered!
    if (st.state === 'auto_choose_method' && st.choiceLabel) {
      console.log(`[qwitter-bridge] cloudLogin auto-choosing "${st.choiceLabel}"`);
      const clicked = await this.clickVisibleTextElement(loginPage, st.choiceLabel);
      if (clicked) {
        st = await this.waitCloudLoginTransition(loginPage, loginContext, 12000, {
          state: 'auto_choose_method',
          prompt: st.prompt,
          inputSig: st.inputSig,
          ctx: {
            identifierSubmitted: Boolean(this.cloudLogin?.identifierSubmitted),
            passwordSubmitted: Boolean(this.cloudLogin?.passwordSubmitted),
          },
        });
      }
    }
    // If X defaulted to Passkey / Security Key and offers a "Choose another verification method" link,
    // click it automatically once so headless VPS users can pick TOTP / SMS / Email / Backup Code!
    if (st.state === 'switch_method_auto' && st.switchMethodLabel) {
      console.log(`[qwitter-bridge] cloudLogin passkey detected -> auto switching via "${st.switchMethodLabel}"`);
      const clicked = await this.clickVisibleTextElement(loginPage, st.switchMethodLabel);
      if (clicked) {
        st = await this.waitCloudLoginTransition(loginPage, loginContext, 12000, {
          state: 'switch_method_auto',
          prompt: st.prompt,
          inputSig: st.inputSig,
          ctx: {
            identifierSubmitted: Boolean(this.cloudLogin?.identifierSubmitted),
            passwordSubmitted: Boolean(this.cloudLogin?.passwordSubmitted),
          },
        });
      }
    }
    if (st.state === 'signed_in') {
      return await this.finalizeCloudLoginSuccess(loginPage, loginContext);
    }
    if (st.state === 'captcha_required') {
      await this.cancelCloudLoginInternal();
      return { ok: false, status: 'captcha_required', message: st.message, prompt: st.prompt };
    }
    if (st.state === 'challenge') {
      return this.buildChallengeResponse(sessionId, st);
    }
    if (st.state === 'password' && this.cloudLogin?.pendingPassword) {
      return await this.submitPasswordInCloudLogin(loginPage, loginContext, sessionId, this.cloudLogin.pendingPassword);
    }
    return null;
  }

  async startCloudLogin({ identifier = '', password = '', addAccount = true } = {}) {
    const cleanId = String(identifier || '').trim();
    const cleanPwd = String(password || '');
    if (!cleanId) throw new Error('missing_identifier');
    if (!cleanPwd) throw new Error('missing_password');

    return this.withCloudLoginLock('cloudLogin:start', async () => {
      await this.cancelCloudLoginInternal();

      // Launch a fully isolated vanilla Firefox browser+context for login so:
      // 1) Existing logged-in session cookies/polling are NEVER disturbed if login fails or is canceled
      // 2) No image/font blocking or init scripts interfere with X's 2026 JF Onboarding login flow
      const launchOpts = { headless: true };
      if (this.upstreamProxy) {
        launchOpts.proxy = { server: this.upstreamProxy };
      }
      const firefox = await getPlaywrightFirefox();
      const loginBrowser = await firefox.launch(launchOpts);
      const loginContext = await loginBrowser.newContext({
        viewport: { width: 1280, height: 900 },
        locale: 'zh-CN',
        timezoneId: 'Asia/Singapore',
      });
      const loginPage = await loginContext.newPage();
      loginPage.setDefaultTimeout(22000);

      const sessionId = 'cl_' + Date.now().toString(36) + '_' + Math.random().toString(36).slice(2, 8);
      const timer = setTimeout(() => {
        if (this.cloudLogin && this.cloudLogin.id === sessionId) {
          this.cancelCloudLoginInternal().catch(() => {});
        }
      }, 5 * 60 * 1000);
      this.cloudLogin = {
        id: sessionId,
        browser: loginBrowser,
        context: loginContext,
        page: loginPage,
        pendingPassword: cleanPwd,
        addAccount: addAccount !== false,
        identifierSubmitted: false,
        passwordSubmitted: false,
        status: 'in_progress',
        challengeType: '',
        prompt: '',
        message: '',
        choices: [],
        canSwitchMethod: false,
        switchMethodLabel: '',
        lastInputSig: '',
        timer,
      };

      try {
        await loginPage.goto(`${X_ORIGIN}/i/flow/login`, { waitUntil: 'domcontentloaded', timeout: 25000 });
        let st = await this.waitCloudLoginTransition(loginPage, loginContext, 16000, {
          state: 'loading',
          ctx: { identifierSubmitted: false, passwordSubmitted: false },
        });
        console.log(`[qwitter-bridge] cloudLogin:start loaded url=${loginPage.url()} state=${st.state} sig=${st.inputSig || ''}`);

        if (st.state === 'captcha_required') {
          await this.cancelCloudLoginInternal();
          return { ok: false, status: 'captcha_required', message: st.message, prompt: st.prompt };
        }
        if (st.state === 'signed_in') {
          return await this.finalizeCloudLoginSuccess(loginPage, loginContext);
        }

        // Single-screen username + password form (if X renders both visibly at once)
        if (st.state === 'username_and_password') {
          await this.fillVisibleLoginInput(
            loginPage,
            '#jf-input-username_or_email, input[name="username_or_email"], input[autocomplete="username"], input[name="text"], input[name="username"], input[name="email"], input[type="email"]',
            cleanId
          );
          this.cloudLogin.identifierSubmitted = true;
          return await this.submitPasswordInCloudLogin(loginPage, loginContext, sessionId, cleanPwd);
        }

        if (st.state !== 'username') {
          await this.cancelCloudLoginInternal();
          return {
            ok: false,
            status: 'error',
            message: st.message || st.alertText || `未能加载 X 登录输入框（当前状态：${st.state}），请稍后重试`,
          };
        }

        const prevSig = st.inputSig || '';
        const prevPrompt = st.prompt || '';
        await this.fillVisibleLoginInput(
          loginPage,
          '#jf-input-username_or_email, input[name="username_or_email"], input[autocomplete="username"], input[name="text"], input[name="username"], input[name="email"], input[type="email"]',
          cleanId
        );
        await sleep(260);
        await this.clickLoginNextButton(loginPage);
        this.cloudLogin.identifierSubmitted = true;

        st = await this.waitCloudLoginTransition(loginPage, loginContext, 15000, {
          state: 'username',
          inputSig: prevSig,
          prompt: prevPrompt,
          ctx: { identifierSubmitted: true, passwordSubmitted: false },
        });
        console.log(`[qwitter-bridge] cloudLogin:afterId url=${loginPage.url()} state=${st.state} type=${st.challengeType || ''} choices=${(st.choices || []).length} sig=${st.inputSig || ''} alert=${(st.alertText || '').slice(0, 80)}`);

        if (st.alertText && (st.state === 'username' || st.state === 'error' || (st.state === 'challenge' && st.inputSig === prevSig))) {
          await this.cancelCloudLoginInternal();
          return { ok: false, status: 'error', message: st.alertText };
        }
        const resolved = await this.resolvePostActionLoginState(loginPage, loginContext, sessionId, st);
        if (resolved) return resolved;

        await this.cancelCloudLoginInternal();
        return { ok: false, status: 'error', message: st.alertText || st.message || `X 登录进入未知状态（${st.state}），请重试` };
      } catch (err) {
        console.warn(`[qwitter-bridge] cloudLogin:start error: ${err instanceof Error ? err.message : String(err)}`);
        await this.cancelCloudLoginInternal();
        throw err;
      }
    }, 55000);
  }

  async submitPasswordInCloudLogin(loginPage, loginContext, sessionId, password) {
    await this.fillVisibleLoginInput(
      loginPage,
      'input[name="password"], input[type="password"], input[autocomplete="current-password"], #jf-input-password',
      password
    );
    if (this.cloudLogin && this.cloudLogin.id === sessionId) {
      this.cloudLogin.pendingPassword = '';
      this.cloudLogin.passwordSubmitted = true;
    }
    await sleep(260);
    await this.clickLoginNextButton(loginPage);

    const st = await this.waitCloudLoginTransition(loginPage, loginContext, 16000, {
      state: 'password',
      ctx: { identifierSubmitted: true, passwordSubmitted: true },
    });
    console.log(`[qwitter-bridge] cloudLogin:afterPwd url=${loginPage.url()} state=${st.state} type=${st.challengeType || ''} alert=${(st.alertText || '').slice(0, 80)}`);

    const resolved = await this.resolvePostActionLoginState(loginPage, loginContext, sessionId, st);
    if (resolved) return resolved;

    if (st.alertText || st.state === 'password' || st.state === 'error') {
      await this.cancelCloudLoginInternal();
      return { ok: false, status: 'error', message: st.alertText || st.message || '账号或密码错误，请检查后重试' };
    }
    await this.cancelCloudLoginInternal();
    return { ok: false, status: 'error', message: `登录未能完成（状态：${st.state}），请稍后重试` };
  }

  async submitCloudLoginChallenge({ sessionId = '', answer = '', action = '' } = {}) {
    const cleanAction = String(action || '').trim().toLowerCase();
    const cleanAnswer = String(answer || '').trim();
    if (cleanAction !== 'switch_method' && !cleanAnswer) {
      throw new Error('missing_challenge_answer');
    }
    return this.withCloudLoginLock('cloudLogin:submit', async () => {
      if (!this.cloudLogin || !this.cloudLogin.page || this.cloudLogin.page.isClosed()) {
        throw new Error('cloud_login_session_expired');
      }
      if (sessionId && this.cloudLogin.id !== sessionId) {
        throw new Error('cloud_login_session_mismatch');
      }
      const loginPage = this.cloudLogin.page;
      const loginContext = this.cloudLogin.context;
      const sid = this.cloudLogin.id;
      const prevPrompt = this.cloudLogin.prompt || '';
      const prevSig = this.cloudLogin.lastInputSig || '';
      const curChallengeType = this.cloudLogin.challengeType || '2fa';

      if (cleanAction === 'switch_method') {
        const targetLabel = cleanAnswer || this.cloudLogin.switchMethodLabel;
        const ok = await this.clickVisibleTextElement(loginPage, targetLabel);
        if (!ok) {
          return this.buildChallengeResponse(sid, {
            challengeType: curChallengeType,
            prompt: prevPrompt,
            choices: this.cloudLogin.choices,
            canSwitchMethod: this.cloudLogin.canSwitchMethod,
            switchMethodLabel: this.cloudLogin.switchMethodLabel,
            inputSig: prevSig,
          }, '当前页面未找到可切换的其他验证方式');
        }
      } else if (curChallengeType === 'choose_method') {
        const ok = await this.clickVisibleTextElement(loginPage, cleanAnswer);
        if (!ok) {
          return this.buildChallengeResponse(sid, {
            challengeType: 'choose_method',
            prompt: prevPrompt,
            choices: this.cloudLogin.choices,
            canSwitchMethod: this.cloudLogin.canSwitchMethod,
            switchMethodLabel: this.cloudLogin.switchMethodLabel,
            inputSig: prevSig,
          }, `未能选择「${cleanAnswer}」，请重试`);
        }
      } else {
        await this.fillVisibleLoginInput(
          loginPage,
          'input.jf-code-input-field, input[autocomplete="one-time-code"], input[inputmode="numeric"], input[data-testid="ocfEnterTextTextInput"], input[name*="code" i], input[name*="otp" i], input[name*="totp" i], input[name*="challenge" i], input[name*="verification" i], input[name*="backup" i], input[name="text"], input[type="text"], input[type="email"], input[type="tel"]',
          cleanAnswer
        );
        await sleep(250);
        await this.clickLoginNextButton(loginPage);
      }

      const st = await this.waitCloudLoginTransition(loginPage, loginContext, 15000, {
        state: 'challenge',
        inputSig: prevSig,
        prompt: prevPrompt,
        ctx: {
          identifierSubmitted: Boolean(this.cloudLogin?.identifierSubmitted),
          passwordSubmitted: Boolean(this.cloudLogin?.passwordSubmitted),
        },
      });
      console.log(`[qwitter-bridge] cloudLogin:afterChallenge url=${loginPage.url()} state=${st.state} type=${st.challengeType || ''} choices=${(st.choices || []).length} alert=${(st.alertText || '').slice(0, 80)}`);

      const resolved = await this.resolvePostActionLoginState(loginPage, loginContext, sid, st);
      if (resolved) return resolved;

      // If X stayed on the challenge screen (e.g. wrong 2FA code), KEEP the session alive for retry!
      if (st.state === 'challenge' || (st.alertText && this.cloudLogin)) {
        return this.buildChallengeResponse(sid, st, st.alertText || '验证码不正确，请重新输入');
      }
      await this.cancelCloudLoginInternal();
      return { ok: false, status: 'error', message: st.alertText || st.message || '验证未通过，请重新发起登录' };
    }, 55000);
  }

  // ── QID Push Sync & Dedicated VPS Token Exchange ────────────────────
  syncQidPushState({ qidSub = '', qidEmail = '', qidName = '', qidIdToken = '', qidAccessToken = '', expiresAtMs = 0, autoEnablePush = false } = {}) {
    const cleanSub = String(qidSub || '').trim();
    if (!cleanSub) throw new Error('missing_qid_sub');
    const cur = this.sharedStore.getQidPushTokens();
    const patch = {
      sub: cleanSub,
      email: String(qidEmail || cur.email || '').trim(),
      name: String(qidName || cur.name || '').trim(),
    };
    if (qidIdToken) patch.idToken = String(qidIdToken).trim();
    if (qidAccessToken) patch.accessToken = String(qidAccessToken).trim();
    if (expiresAtMs > 0) patch.expiresAtMs = Number(expiresAtMs);
    this.sharedStore.setQidPushTokens(patch);
    const cfgPatch = {
      qidSub: cleanSub,
      qidEmail: patch.email,
      qidName: patch.name,
      provider: 'qpush',
    };
    if (autoEnablePush) {
      cfgPatch.enabled = true;
    }
    const nextCfg = this.sharedStore.setPushConfig(cfgPatch);
    return {
      ok: true,
      qidSub: cleanSub,
      pushEnabled: nextCfg.enabled,
      hasRefreshToken: Boolean(this.sharedStore.getQidPushTokens().refreshToken),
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
    this.sharedStore.setQidPushTokens(exchanged);
    const cfg = this.sharedStore.setPushConfig({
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
    const cfg = overrideCfg || this.sharedStore.getPushConfig();
    const qidTokens = this.sharedStore.getQidPushTokens();
    return dispatchPush(cfg, messageObj, {
      qidTokens,
      onQidTokensUpdated: (refreshed) => {
        this.sharedStore.setQidPushTokens({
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
      const postMeta = this.store.getSessionMeta();
      if (!postMeta.handle || !postMeta.name) {
        await this.probeViewerIdentityDirect().catch(() => {});
      }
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

  // ── Tweet Detail / Comments (~300-600ms HTTP GraphQL fast path + cursor pagination) ──
  hydrateThreadInstance(raw, focalId) {
    if (!raw || typeof raw !== 'object') return null;
    const th = new this.norm.FeedModels.ThreadData(raw.focalId || focalId);
    if (raw.focal) {
      th.focal = hydratePostList([raw.focal], this.norm.FeedModels)[0] || null;
    }
    if (Array.isArray(raw.ancestors)) {
      th.ancestors = hydratePostList(raw.ancestors, this.norm.FeedModels);
    }
    const hydrateNode = (rn) => {
      if (!rn || !rn.post) return null;
      const post = hydratePostList([rn.post], this.norm.FeedModels)[0];
      if (!post) return null;
      const node = new this.norm.FeedModels.ReplyTreeNode(post);
      node.hasMore = Boolean(rn.hasMore);
      node.moreCursor = String(rn.moreCursor || '');
      if (Array.isArray(rn.children)) {
        for (const ch of rn.children) {
          const hc = hydrateNode(ch);
          if (hc) node.children.push(hc);
        }
      }
      return node;
    };
    if (Array.isArray(raw.roots)) {
      for (const rn of raw.roots) {
        const hn = hydrateNode(rn);
        if (hn) th.roots.push(hn);
      }
    }
    th.bottomCursor = String(raw.bottomCursor || '');
    return th;
  }

  async fetchTweetDetail(tweetId, { refresh = false, cursor = '', translateLang = '' } = {}) {
    const cleanId = String(tweetId || '').replace(/[^0-9]/g, '');
    if (!cleanId) throw new Error('invalid_tweet_id');
    const cleanCursor = String(cursor || '').trim();
    const cached = this.store.getThread(cleanId);
    if (!refresh && !cleanCursor && cached && Date.now() - cached.updatedAt < 60 * 1000) {
      const payload = { ...cached.data, fromCache: true };
      this.enrichThreadWithTranslation(payload, translateLang, true);
      return payload;
    }

    // 1. Fast path (~350ms, concurrent, zero browser lock): pure HTTP TweetDetail GraphQL (supports cursor pagination!)
    const vars = {
      focalTweetId: cleanId,
      with_rux_injections: false,
      rankingMode: 'Relevance',
      includePromotedContent: false,
      withCommunity: true,
      withQuickPromoteEligibilityTweetFields: true,
      withBirdwatchNotes: true,
      withVoice: true,
    };
    if (cleanCursor) {
      vars.cursor = cleanCursor;
      vars.referrer = 'tweet';
    }
    const direct = await this.callGraphqlDirect(
      'TweetDetail',
      vars,
      { referer: `${X_ORIGIN}/i/web/status/${cleanId}` }
    );
    if (direct) {
      const existingThread = cleanCursor && cached?.data ? this.hydrateThreadInstance(cached.data, cleanId) : null;
      const thread = this.norm.GraphQLNormalizer.parseTweetDetailGraphQL(cleanId, direct.body, existingThread);
      if (thread && (thread.focal || (thread.roots && thread.roots.length > 0))) {
        const nextCursor = thread.bottomCursor && thread.bottomCursor !== cleanCursor ? thread.bottomCursor : '';
        const payload = {
          focalId: thread.focalId,
          focal: thread.focal,
          ancestors: thread.ancestors || [],
          roots: (thread.roots || []).map(serializeReplyNode),
          bottomCursor: nextCursor,
        };
        this.store.saveThread(cleanId, payload);
        this.enrichThreadWithTranslation(payload, translateLang, true);
        return { ...payload, fromCache: false, fastPath: true };
      }
    }
    if (cleanCursor && cached?.data) {
      const payload = { ...cached.data, bottomCursor: '', fromCache: true };
      this.enrichThreadWithTranslation(payload, translateLang, true);
      return payload;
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
  async fetchUserProfileDirect(cleanHandle) {
    const lower = cleanHandle.toLowerCase();
    const userDirect = await this.callGraphqlDirect(
      'UserByScreenName',
      { screenName: cleanHandle, withIdentity: true },
      { referer: `${X_ORIGIN}/${encodeURIComponent(cleanHandle)}` }
    );
    if (!userDirect) return null;
    try {
      const parsed = JSON.parse(userDirect.body);
      const userResult = parsed?.data?.user?.result || parsed?.data?.user_result_by_screen_name?.result;
      const restId = String(userResult?.rest_id || '').trim();
      const prof = this.norm.GraphQLNormalizer.parseProfileFromUserResult(parsed?.data || parsed);
      if (prof && prof.handle && prof.handle.toLowerCase() === lower) {
        if (restId && !prof.userId) prof.userId = restId;
        if (prof.userId) this.userIdByHandle.set(lower, prof.userId);
        this.store.saveProfile(cleanHandle, prof);
        return prof;
      }
    } catch {}
    return null;
  }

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
    const cached = this.store.getProfile(cleanHandle);
    if (cached && cached.data && cached.data.userId) {
      this.userIdByHandle.set(lower, String(cached.data.userId));
      return String(cached.data.userId);
    }
    const prof = await this.fetchUserProfileDirect(cleanHandle);
    if (prof && prof.userId) {
      this.userIdByHandle.set(lower, String(prof.userId));
      return String(prof.userId);
    }
    return '';
  }

  isOwnHandle(cleanHandle) {
    const own = (this.store.getSessionMeta().handle || '').toLowerCase();
    return Boolean(own && cleanHandle && own === cleanHandle.toLowerCase());
  }

  async probeViewerIdentityDirect() {
    const cookies = this.store.getCookies();
    if (!cookies.length) return null;
    const probed = await probeXCookiesIdentity(cookies, this.upstreamProxy).catch(() => null);
    if (!probed || (!probed.handle && !probed.name && !probed.avatar && !probed.userId)) {
      return null;
    }
    const cur = this.store.getSessionMeta();
    const patch = { signedIn: true, lastVerifiedAt: Date.now() };
    if (probed.handle) patch.handle = probed.handle;
    if (probed.name) patch.name = probed.name;
    if (probed.avatar && (!cur.avatar || cur.avatar.includes('_normal.'))) patch.avatar = probed.avatar;
    if (probed.userId) patch.userId = probed.userId;
    this.store.setSessionMeta(patch);
    const updated = this.store.getSessionMeta();
    if (this.onSessionIdentityUpdated) {
      this.onSessionIdentityUpdated(updated);
    }
    return updated;
  }

  async fetchProfile(handle, { tab = 0, refresh = false, loadMore = false, offset = 0, limit = 60, translateLang = '' } = {}) {
    let cleanHandle = String(handle || '').replace(/^@/, '').trim();
    if (!cleanHandle) throw new Error('invalid_handle');
    // Self-heal placeholder uid_<numeric> handle for own profile (e.g. from older client cache before handle resolved)
    if (/^uid_\d{3,24}$/i.test(cleanHandle)) {
      const ownMeta = this.store.getSessionMeta();
      const ownUid = String(ownMeta.userId || this.getOwnUserIdFromCookies() || '').trim();
      if (ownUid && cleanHandle.toLowerCase() === `uid_${ownUid}`) {
        let resolvedOwn = String(ownMeta.handle || '').replace(/^@/, '').trim();
        if (!resolvedOwn) {
          const healed = await this.probeViewerIdentityDirect().catch(() => null);
          resolvedOwn = String(healed?.handle || '').replace(/^@/, '').trim();
        }
        if (resolvedOwn) {
          cleanHandle = resolvedOwn;
        }
      }
    }
    const cleanTab = [0, 1, 2, 3, 4, 5].includes(Number(tab)) ? Number(tab) : 0;
    const cleanLimit = Math.max(1, Math.min(200, Number(limit) || 60));
    const cleanOffset = Math.max(0, Number(offset) || 0);
    const maxKeep = this.isOwnHandle(cleanHandle) ? OWN_PROFILE_TAB_MAX : OTHER_PROFILE_TAB_MAX;

    const cachedProfile = this.store.getProfile(cleanHandle);
    const cachedPosts = this.store.getProfileTabPosts(cleanHandle, cleanTab, cleanLimit, cleanOffset);
    const cachedMeta = this.store.getProfileTabMeta(cleanHandle, cleanTab);
    const totalCached = this.store.getProfileTabCount(cleanHandle, cleanTab);

    // 1. Instant SQLite cache hit (<15ms) when not forcing refresh & requested slice is already cached!
    if (!refresh && !loadMore && cachedPosts.length > 0 && cachedProfile && cachedProfile.data && cachedProfile.data.userId) {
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
    const live = await this.fetchProfileLive(cleanHandle, cleanTab, { loadMore, maxKeep, refreshProfile: refresh });
    const slice = this.store.getProfileTabPosts(cleanHandle, cleanTab, cleanLimit, cleanOffset);
    const afterTotal = this.store.getProfileTabCount(cleanHandle, cleanTab);
    const afterMeta = this.store.getProfileTabMeta(cleanHandle, cleanTab);
    const outPosts = slice.length > 0 ? slice : live.posts;
    this.enrichPostsWithTranslation(outPosts, translateLang, true);
    const finalProfile = live.profile || this.store.getProfile(cleanHandle)?.data || null;
    return {
      profile: finalProfile,
      posts: outPosts,
      totalCached: afterTotal,
      bottomCursor: afterMeta.bottomCursor || live.bottomCursor || '',
      hasMore: cleanOffset + slice.length < afterTotal || Boolean(afterMeta.bottomCursor || live.bottomCursor),
      fromCache: false,
      fastPath: Boolean(live.fastPath),
    };
  }

  async fetchProfileLive(cleanHandle, cleanTab, { loadMore = false, maxKeep = OTHER_PROFILE_TAB_MAX, refreshProfile = false } = {}) {
    const lower = cleanHandle.toLowerCase();
    const cachedProfile = this.store.getProfile(cleanHandle);
    const cachedMeta = this.store.getProfileTabMeta(cleanHandle, cleanTab);
    const opName = profileTabOpName(cleanTab);
    const referer = `${X_ORIGIN}/${encodeURIComponent(cleanHandle)}`;
    const ownLower = (this.store.getSessionMeta().handle || '').toLowerCase();

    // A. Pure HTTP GraphQL Fast Path (~350-650ms, zero browser lock!)
    // Fetch UserByScreenName (if missing, incomplete, stale, or refreshed) in parallel with the tab timeline query!
    const needUserFetch = refreshProfile || !cachedProfile || !cachedProfile.data || !cachedProfile.data.userId ||
      !cachedProfile.data.avatar || !cachedProfile.data.name || cachedProfile.data.name.startsWith('@') ||
      (Date.now() - cachedProfile.updatedAt > 2 * 60 * 1000);

    let knownUid = this.userIdByHandle.get(lower) || (cachedProfile?.data?.userId || '') ||
      (ownLower && ownLower === lower ? this.getOwnUserIdFromCookies() : '');
    if (cleanTab === 5 && !knownUid) {
      knownUid = await this.resolveUserIdForHandle(cleanHandle);
    }

    const baseVars = {
      screenName: cleanHandle,
      count: 40,
    };
    if (knownUid) baseVars.userId = knownUid;
    if (loadMore && cachedMeta.bottomCursor) {
      baseVars.cursor = cachedMeta.bottomCursor;
    }

    const [directProfile, directMain, directVideos] = await Promise.all([
      needUserFetch ? this.fetchUserProfileDirect(cleanHandle).catch(() => null) : Promise.resolve(cachedProfile?.data || null),
      cleanTab === 5 && !knownUid
        ? Promise.resolve(null)
        : this.callGraphqlDirect(opName, baseVars, { referer: cleanTab === 5 ? `${referer}/likes` : referer }),
      cleanTab === 2 && !loadMore
        ? this.callGraphqlDirect('UserVideos', { screenName: cleanHandle, count: 20 }, { referer }).catch(() => null)
        : Promise.resolve(null),
    ]);

    let profile = directProfile || cachedProfile?.data || null;
    if (directMain || directVideos) {
      const batch = directMain ? this.norm.GraphQLNormalizer.parseTimelineGraphQL(opName, directMain.body) : null;
      const vidBatch = directVideos ? this.norm.GraphQLNormalizer.parseTimelineGraphQL('UserVideos', directVideos.body) : null;
      let incomingPosts = Array.isArray(batch?.posts) ? batch.posts : [];
      if (vidBatch && Array.isArray(vidBatch.posts) && vidBatch.posts.length > 0) {
        incomingPosts = this.norm.FeedModels.mergeFeedLists(incomingPosts, vidBatch.posts, false, maxKeep);
        incomingPosts.sort((a, b) => (Number(b.createdAtMs) || 0) - (Number(a.createdAtMs) || 0));
      }
      if (!profile && batch?.profile && batch.profile.handle && batch.profile.handle.toLowerCase() === lower) {
        profile = batch.profile;
        this.store.saveProfile(cleanHandle, profile);
      }

      // Defense-in-depth: never let ownHandle posts poison another user's Posts tab
      const looksPoisoned = cleanTab === 0 && ownLower && ownLower !== lower && incomingPosts.length > 0 &&
        incomingPosts.every((p) => p && !p.context && String(p.handle || '').toLowerCase() === ownLower);

      if (!looksPoisoned && (incomingPosts.length > 0 || profile)) {
        if (incomingPosts.length > 0) {
          const existing = hydratePostList(
            this.store.getProfileTabPosts(cleanHandle, cleanTab, maxKeep, 0),
            this.norm.FeedModels
          );
          const merged = this.norm.FeedModels.linkFeedThreads(
            this.norm.FeedModels.mergeFeedLists(existing, incomingPosts, !loadMore, maxKeep)
          );
          this.store.replaceProfileTabPosts(cleanHandle, cleanTab, merged, batch?.bottomCursor || '', maxKeep);
        }
        return {
          profile,
          posts: incomingPosts,
          bottomCursor: batch?.bottomCursor || '',
          fastPath: true,
        };
      }
    }

    // B. Fallback: Firefox SPA navigation (NO 9-second Promise.all wait!)
    const tabPaths = ['', '/with_replies', '/media', '/highlights', '/media', '/likes'];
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
        (ev) => ev.op === 'UserTweets' || ev.op === 'UserTweetsAndReplies' || ev.op === 'UserMedia' || ev.op === 'UserVideos' || ev.op === 'UserHighlights' || ev.op === 'Likes',
        11000,
        1
      );

      if (loadMore && page.url().toLowerCase().includes(`/${lower}`)) {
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

      const tweetEvents = await waitTweets;
      let userEvents = userEventsBuf.slice();
      if (!profile && userEvents.length === 0) {
        userEvents = await Promise.race([waitUser, sleep(1200).then(() => userEventsBuf.slice())]);
      }
      await this.persistContextCookies();

      for (const ev of userEvents) {
        try {
          const parsed = JSON.parse(ev.body);
          const uRes = parsed?.data?.user?.result || parsed?.data?.user_result_by_screen_name?.result;
          const p = this.norm.GraphQLNormalizer.parseProfileFromUserResult(parsed?.data || parsed);
          if (p && p.handle && p.handle.toLowerCase() === lower) {
            if (uRes?.rest_id) {
              p.userId = String(uRes.rest_id);
              this.userIdByHandle.set(lower, p.userId);
            }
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
          if (batch.profile && batch.profile.handle && batch.profile.handle.toLowerCase() === lower && (!profile || !profile.bio)) {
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

  // ── Notifications (pure HTTP v2 fast path + pagination + automatic Q Push) ──
  async fetchNotifications(tab = 0, { refresh = false, dispatchPushes = false, limit = 120, offset = 0 } = {}) {
    const cleanTab = tab === 1 ? 1 : (tab === 2 ? 2 : 0);
    const cleanLimit = Math.max(1, Math.min(200, Number(limit) || 120));
    const cleanOffset = Math.max(0, Number(offset) || 0);
    const cached = this.store.getNotifications(cleanTab, cleanLimit, cleanOffset);
    const totalBefore = this.store.getNotificationsCount(cleanTab);
    if (!refresh && (cached.length > 0 || cleanOffset > 0)) {
      return {
        tab: cleanTab,
        items: cached,
        totalCached: totalBefore,
        hasMore: cleanOffset + cached.length < totalBefore,
        fromCache: true,
      };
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
        const pushCfg = this.sharedStore.getPushConfig();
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
          this.sharedStore.logPush(item.kind || 'notification', title, res.ok, res.detail);
          if (res.ok) {
            this.store.markNotificationPushed(0, item.id);
          }
        }
      }
    }

    const outItems = this.store.getNotifications(cleanTab, cleanLimit, cleanOffset);
    const totalAfter = this.store.getNotificationsCount(cleanTab);
    return {
      tab: cleanTab,
      items: outItems,
      totalCached: totalAfter,
      hasMore: cleanOffset + outItems.length < totalAfter,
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

  // ── Direct Messages + XChat E2EE Cloud Unlock (PIN -> Persistent Firefox IndexedDB -> API) ──
  normalizeXChatConvId(rawId, rawPath = '') {
    return normalizeXChatConvMeta(rawId, rawPath).id;
  }

  enrichXChatUser(nameOrHandle) {
    const key = String(nameOrHandle || '').trim().toLowerCase();
    if (!key) return null;
    return this.xchatUsersByName.get(key) || this.xchatUsersByName.get(key.replace(/^@/, '')) || null;
  }

  cacheXChatUsers(users) {
    if (!Array.isArray(users) || users.length === 0) return;
    for (const u of users) {
      if (!u) continue;
      if (u.id) this.xchatUsersById.set(String(u.id), u);
      if (u.name) this.xchatUsersByName.set(String(u.name).trim().toLowerCase(), u);
      if (u.handle) {
        const h = String(u.handle).trim().toLowerCase();
        this.xchatUsersByName.set(h, u);
        this.xchatUsersByName.set('@' + h, u);
      }
    }
  }

  async fetchXChatUsersByIds(userIds = []) {
    const cleanIds = Array.from(new Set(
      (userIds || []).map((id) => String(id || '').trim()).filter((id) => /^\d{1,24}$/.test(id))
    ));
    const missing = cleanIds.filter((id) => {
      const cached = this.xchatUsersById.get(id);
      return !cached || !cached.handle || !isRealAvatarUrl(cached.avatar);
    });
    if (missing.length === 0) return this.xchatUsersById;

    for (let offset = 0; offset < missing.length; offset += 50) {
      const batch = missing.slice(offset, offset + 50);
      try {
        const direct = await this.callGraphqlDirect(
          'GetUsersByIdsForXChat',
          { ids: batch, with_social_proof: false },
          { referer: `${X_ORIGIN}/i/chat`, timeoutMs: 10000 }
        );
        if (direct && direct.body) {
          const users = this.norm.DirectMessageNormalizer.parseXChatUsersGraphQL(direct.body);
          this.cacheXChatUsers(users);
        }
      } catch {}
    }
    return this.xchatUsersById;
  }

  async evalReadInbox(page, openKey = '') {
    const script = this.norm.readInboxScript;
    const expr = `(() => { var qyxInboxOpenKey = ${JSON.stringify(String(openKey || ''))}; var qyxNotificationCategory = null; return ${script}; })()`;
    return await page.evaluate(expr).catch((err) => {
      console.warn(`[qwitter-bridge] evalReadInbox error: ${err instanceof Error ? err.message : String(err)}`);
      return null;
    });
  }

  convertXChatRowsToConversations(rows, restConvMap = null) {
    const out = [];
    const now = Date.now();
    const ownUserId = this.getOwnUserIdFromCookies();
    const HYBRID_NEWER_MARGIN_MS = 12 * 3600 * 1000;

    for (let i = 0; i < (rows || []).length; i++) {
      const r = rows[i];
      if (!r) continue;
      const meta = normalizeXChatConvMeta(r.id, r.path);
      const cid = meta.id;
      if (!cid || !isValidDmConvId(cid)) continue;

      const existing = this.store.getDmConversation(cid);
      const restConv = restConvMap ? (restConvMap.get(cid) || null) : null;
      const split = splitGarbledXChatTitle(r.title);
      const rawName = split.wasGarbled ? split.name : String(r.title || '').trim();
      const rowTimeStr = String(r.time || split.time || '').trim();
      const rowSnippet = String(r.text || split.snippet || '').trim();
      const parsedRowTs = parseRelativeDmTimeToMs(rowTimeStr, now);

      // Protect normal REST conversations that merely appear in /i/chat's unified inbox list!
      // However, if a conversation is ALREADY marked encrypted (e.g. confirmed E2EE by GetInitialXChatPageQuery)
      // OR XChat clearly has newer messages than REST, update its decrypted snippet/time cleanly!
      const alreadyConfirmedE2ee = Boolean(existing && existing.encrypted);
      const baseRest = restConv || (existing && !existing.encrypted && String(existing.path || '').startsWith('/messages/') ? existing : null);
      if (baseRest && !alreadyConfirmedE2ee) {
        const baseTs = Number(baseRest.sortTimestampMs) || 0;
        const xchatClearlyNewer = parsedRowTs > 0 && baseTs > 0 && parsedRowTs > baseTs + HYBRID_NEWER_MARGIN_MS;
        if (!xchatClearlyNewer) {
          continue;
        }
        const mergedTitle = !isBogusDmTitle(baseRest.title) ? baseRest.title : (!isBogusDmTitle(rawName) ? rawName : '私信对话');
        const mergedTime = parsedRowTs > 0 ? formatDmTimestampLabel(parsedRowTs, now) : (rowTimeStr || baseRest.time || '');
        out.push({
          id: cid,
          domKey: String(r.id || `c:${cid}`),
          title: mergedTitle,
          handle: String(baseRest.handle || r.handle || ''),
          avatar: pickBestAvatar(baseRest.avatar, r.avatar),
          snippet: rowSnippet || String(baseRest.snippet || ''),
          time: mergedTime,
          sortTimestampMs: parsedRowTs,
          unread: Boolean(r.unread || baseRest.unread),
          path: meta.xchatPath,
          isGroup: Boolean(meta.isGroup || baseRest.isGroup),
          encrypted: true,
        });
        continue;
      }

      const peerId = !meta.isGroup ? extractPeerUserId(cid, ownUserId) : '';
      const userById = peerId ? this.xchatUsersById.get(peerId) : null;
      const userByName = userById || this.enrichXChatUser(r.handle || rawName);
      const cleanName = !isBogusDmTitle(rawName) ? rawName : '';
      const existingSplit = existing ? splitGarbledXChatTitle(existing.title) : null;
      const existingCleanTitle = existing && !existingSplit?.wasGarbled && !isBogusDmTitle(existing.title)
        ? existing.title : '';
      const title = String(userByName?.name || existingCleanTitle || cleanName || '私信对话');
      const handle = String(userByName?.handle || existing?.handle || r.handle || '');
      const avatar = pickBestAvatar(userByName?.avatar, existing?.avatar, r.avatar);
      // Prefer exact Snowflake timestamp (from GetInitialXChatPageQuery) when close to relative duration
      const existingTs = Number(existing?.sortTimestampMs) || 0;
      const keepExistingExactTs = existingTs > 100000 && existing?.exactTimestamp &&
        (parsedRowTs === 0 || Math.abs(existingTs - parsedRowTs) < 14 * 24 * 3600 * 1000);
      const sortTimestampMs = keepExistingExactTs
        ? existingTs
        : (parsedRowTs > 0 ? parsedRowTs : (existingTs > 100000 ? existingTs : (now - i * 1000)));
      const formattedTime = sortTimestampMs > 100000
        ? formatDmTimestampLabel(sortTimestampMs, now)
        : (rowTimeStr || String(existing?.time || ''));

      out.push({
        id: cid,
        domKey: String(r.id || `c:${cid}`),
        title,
        handle,
        avatar,
        snippet: rowSnippet || String(existing?.snippet || ''),
        time: formattedTime,
        sortTimestampMs,
        exactTimestamp: Boolean(keepExistingExactTs || existing?.exactTimestamp),
        unread: Boolean(r.unread),
        path: meta.xchatPath,
        isGroup: Boolean(meta.isGroup || existing?.isGroup),
        encrypted: true,
      });
    }
    return out;
  }

  async enrichAndHealDmConversations() {
    this.store.cleanupBogusDmMessages();
    const all = this.store.getDmConversations(200);
    if (all.length === 0) return;

    const now = Date.now();
    const ownUserId = this.getOwnUserIdFromCookies();
    const byId = new Map(all.map((c) => [c.id, c]));

    // 1. Deduplicate any legacy `g<numeric>` group rows into their canonical numeric group ID
    for (const c of all) {
      const m = /^g:?(\d{10,24})$/i.exec(String(c.id || ''));
      if (!m) continue;
      const canonicalId = m[1];
      const existingTarget = byId.get(canonicalId) || this.store.getDmConversation(canonicalId);
      const split = splitGarbledXChatTitle(c.title);
      const rawTime = String(c.time || split.time || '').trim();
      const rawSnippet = String(c.snippet || split.snippet || '').trim();
      const parsedTs = parseRelativeDmTimeToMs(rawTime, now);
      const mergedTs = parsedTs > 0 ? parsedTs : Number(c.sortTimestampMs) || 0;
      const targetTs = Number(existingTarget?.sortTimestampMs) || 0;
      const xchatIsNewer = parsedTs > 0 && (targetTs === 0 || parsedTs > targetTs + 12 * 3600 * 1000);

      const merged = existingTarget
        ? {
            ...existingTarget,
            id: canonicalId,
            isGroup: true,
            avatar: pickBestAvatar(existingTarget.avatar, c.avatar),
            title: !isBogusDmTitle(existingTarget.title)
              ? existingTarget.title
              : (!isBogusDmTitle(split.name) ? split.name : '群聊'),
            snippet: xchatIsNewer && rawSnippet ? rawSnippet : (existingTarget.snippet || rawSnippet),
            time: xchatIsNewer && parsedTs > 0 ? formatDmTimestampLabel(parsedTs, now) : (existingTarget.time || rawTime),
            sortTimestampMs: xchatIsNewer ? mergedTs : Math.max(targetTs, parsedTs || 0),
            path: xchatIsNewer ? `/i/chat/g${canonicalId}` : (existingTarget.path || `/i/chat/g${canonicalId}`),
            encrypted: xchatIsNewer ? true : Boolean(existingTarget.encrypted),
          }
        : {
            ...c,
            id: canonicalId,
            domKey: `c:g${canonicalId}`,
            isGroup: true,
            title: !isBogusDmTitle(split.name) ? split.name : '群聊',
            snippet: rawSnippet,
            time: parsedTs > 0 ? formatDmTimestampLabel(parsedTs, now) : rawTime,
            sortTimestampMs: parsedTs > 0 ? parsedTs : mergedTs,
            path: `/i/chat/g${canonicalId}`,
            encrypted: true,
          };

      this.store.migrateDmConversationId(c.id, canonicalId);
      this.store.upsertDmConversations([merged], true);
      byId.delete(c.id);
      byId.set(canonicalId, merged);
    }

    // 1.5 Purge any bogus synthetic hash-only conversation rows (e.g. `1n3fwuo` from Grok Bot / chrome links)
    for (const c of this.store.getDmConversations(200)) {
      if (!isValidDmConvId(c.id)) {
        this.store.deleteDmConversation(c.id);
      }
    }

    // 2. Collect all 1:1 peer IDs that need real name / @handle / pbs.twimg.com avatar resolution
    const current = this.store.getDmConversations(200);
    const peerIdsToFetch = [];
    for (const c of current) {
      if (c.isGroup) continue;
      const peerId = extractPeerUserId(c.id, ownUserId);
      if (!peerId) continue;
      const split = splitGarbledXChatTitle(c.title);
      if (!c.handle || !isRealAvatarUrl(c.avatar) || isBogusDmTitle(c.title) || split.wasGarbled) {
        peerIdsToFetch.push(peerId);
      }
    }
    if (peerIdsToFetch.length > 0) {
      await this.fetchXChatUsersByIds(peerIdsToFetch);
    }

    // 3. Apply healed metadata (name, handle, avatar, de-garbled snippet/time/sortTimestampMs)
    const healed = [];
    for (const c of current) {
      const split = splitGarbledXChatTitle(c.title);
      const peerId = !c.isGroup ? extractPeerUserId(c.id, ownUserId) : '';
      const peer = peerId ? this.xchatUsersById.get(peerId) : null;
      let changed = false;
      const next = { ...c };

      if (split.wasGarbled) {
        if (!isBogusDmTitle(split.name)) next.title = split.name;
        if (split.snippet && !next.snippet) next.snippet = split.snippet;
        if (split.time) {
          const parsedTs = parseRelativeDmTimeToMs(split.time, now);
          if (parsedTs > 0) {
            if (!next.time || isRelativeTimeLabel(next.time)) {
              next.time = formatDmTimestampLabel(parsedTs, now);
            }
            // Replace synthetic "just scraped" timestamps with real parsed relative timestamp
            if (next.encrypted && (!next.sortTimestampMs || Math.abs(now - next.sortTimestampMs) < 36 * 3600 * 1000)) {
              next.sortTimestampMs = parsedTs;
            }
          } else if (!next.time) {
            next.time = split.time;
          }
        }
        changed = true;
      }

      if (peer) {
        if (peer.name && (isBogusDmTitle(next.title) || split.wasGarbled || next.title !== peer.name)) {
          next.title = peer.name;
          changed = true;
        }
        if (peer.handle && next.handle !== peer.handle) {
          next.handle = peer.handle;
          changed = true;
        }
        const bestAv = pickBestAvatar(peer.avatar, next.avatar);
        if (bestAv && bestAv !== next.avatar) {
          next.avatar = bestAv;
          changed = true;
        }
      }

      if (next.time && isRelativeTimeLabel(next.time)) {
        const parsedTs = parseRelativeDmTimeToMs(next.time, now);
        if (parsedTs > 0) {
          next.time = formatDmTimestampLabel(parsedTs, now);
          if (next.encrypted && (!next.sortTimestampMs || Math.abs(now - next.sortTimestampMs) < 36 * 3600 * 1000)) {
            next.sortTimestampMs = parsedTs;
          }
          changed = true;
        }
      }

      if (changed) healed.push(next);
    }

    if (healed.length > 0) {
      this.store.upsertDmConversations(healed, true);
    }
  }

  convertXChatRowsToMessages(rows, convId, fallbackAvatar = '', convMeta = null, peerUser = null) {
    const out = [];
    const ownMeta = this.store.getSessionMeta();
    const isGroup = Boolean(convMeta?.isGroup);
    const filtered = [];
    for (const r of (rows || [])) {
      if (!r || !r.id) continue;
      const cleanedText = cleanDmMessageText(r.text || '');
      const hasAttachment = Boolean(r.mediaUrl || r.sharedTweetPath);
      if (!hasAttachment && isPlaceholderDmMessageText(cleanedText)) continue;
      filtered.push({ ...r, text: cleanedText });
    }
    const baseTs = Date.now() - Math.max(1, filtered.length) * 1000;
    for (let i = 0; i < filtered.length; i++) {
      const r = filtered[i];
      const outgoing = Boolean(r.outgoing);
      const userInfo = outgoing
        ? null
        : (!isGroup && peerUser ? peerUser : this.enrichXChatUser(r.title));
      const cleanRawSender = !isBogusDmTitle(r.title) && !/^(?:我|你|you)$/i.test(String(r.title || '').trim())
        ? String(r.title || '').trim() : '';
      const senderName = outgoing
        ? String(ownMeta.name || ownMeta.handle || '')
        : String(userInfo?.name || cleanRawSender || (!isGroup ? (convMeta?.title || '') : ''));
      const senderHandle = outgoing
        ? String(ownMeta.handle || '')
        : String(userInfo?.handle || (!isGroup ? (convMeta?.handle || '') : ''));
      const senderAvatar = outgoing
        ? pickBestAvatar(ownMeta.avatar)
        : pickBestAvatar(userInfo?.avatar, r.avatar, !isGroup ? fallbackAvatar : '');

      const parsedReactions = [];
      if (Array.isArray(r.reactions)) {
        const ownUid = this.getOwnUserIdFromCookies();
        for (const rr of r.reactions) {
          const em = String(rr?.emoji || '').trim();
          if (!em) continue;
          const cnt = Math.max(1, Math.min(20, Number(rr?.count) || 1));
          const mine = Boolean(rr?.mine);
          for (let k = 0; k < cnt; k++) {
            const isMineEntry = mine && k === 0;
            parsedReactions.push({
              id: `xchat-r-${i}-${em}-${k}`,
              emoji: em,
              reactionKey: 'emoji',
              senderId: isMineEntry ? ownUid : '',
              senderHandle: isMineEntry ? String(ownMeta.handle || '') : '',
              senderName: isMineEntry ? String(ownMeta.name || ownMeta.handle || '') : '',
              mine: isMineEntry,
              timestampMs: baseTs + i * 1000,
            });
          }
        }
      }
      out.push({
        id: String(r.id),
        conversationId: convId,
        senderId: outgoing ? this.getOwnUserIdFromCookies() : String(userInfo?.id || ''),
        senderName,
        senderHandle,
        senderAvatar: isDefaultAvatarUrl(senderAvatar) && !isGroup && isRealAvatarUrl(fallbackAvatar)
          ? pickBestAvatar(fallbackAvatar)
          : senderAvatar,
        text: String(r.text || ''),
        mediaUrl: String(r.mediaUrl || ''),
        videoSources: [],
        isSticker: false,
        isGif: false,
        stickerName: '',
        cardTitle: '',
        cardDescription: '',
        cardDomain: '',
        cardUrl: '',
        replyToMessageId: '',
        replyToSenderName: '',
        replyToText: '',
        reactions: parsedReactions,
        edited: false,
        sharedTweetPath: String(r.sharedTweetPath || ''),
        time: normalizeXChatMessageTime(r.time || ''),
        timestampMs: baseTs + i * 1000,
        outgoing,
        pending: false,
      });
    }
    return out;
  }

  async inspectXChatPinScreen(page) {
    return await page.evaluate(() => {
      const scopes = [document.body];
      for (let i = 0; i < scopes.length && i < 32; i++) {
        for (const el of scopes[i].querySelectorAll('*')) {
          if (el.shadowRoot) scopes.push(el.shadowRoot);
        }
      }
      const isVis = (el) => {
        if (!el || el.disabled || el.inert || el.hasAttribute('inert')) return false;
        const r = el.getBoundingClientRect();
        if (r.width <= 0 || r.height <= 0) return false;
        const cs = getComputedStyle(el);
        return cs.display !== 'none' && cs.visibility !== 'hidden' && parseFloat(cs.opacity) > 0.01;
      };
      let pinInputRect = null;
      let submitBtnRect = null;
      let errorText = '';
      let shadowAllText = '';
      for (const sc of scopes) {
        if (sc !== document.body) {
          shadowAllText += ' ' + (sc.textContent || '').trim().replace(/\s+/g, ' ');
        }
        for (const inp of sc.querySelectorAll('input')) {
          if (!isVis(inp)) continue;
          const al = String(inp.getAttribute('aria-label') || '');
          const im = String(inp.inputMode || '');
          const tp = String(inp.type || '');
          const tid = String(inp.getAttribute('data-testid') || '');
          if (im === 'numeric' || tp === 'password' || tp === 'tel' ||
              /数字|digit|pin|passcode|密码|通行码|口令/i.test(al + ' ' + tid + ' ' + inp.placeholder)) {
            if (!pinInputRect) {
              const r = inp.getBoundingClientRect();
              pinInputRect = { x: r.x, y: r.y, width: r.width, height: r.height };
              try { inp.focus(); } catch {}
            }
          }
        }
        for (const btn of sc.querySelectorAll('button, [role="button"]')) {
          if (!isVis(btn)) continue;
          const t = (btn.innerText || btn.textContent || '').trim();
          if (/^(确认|确定|继续|提交|验证|解锁|next|continue|confirm|submit|unlock|verify)$/i.test(t)) {
            const r = btn.getBoundingClientRect();
            submitBtnRect = { x: r.x, y: r.y, width: r.width, height: r.height };
          }
        }
        for (const el of sc.querySelectorAll('[role="alert"], [aria-live], span, div, p')) {
          if (el.childElementCount > 2) continue;
          const t = (el.textContent || '').trim().replace(/\s+/g, ' ');
          if (t.length >= 3 && t.length <= 140 &&
              /(?:密码不正确|密码错误|输入错误|incorrect|wrong|invalid|try again|too many|重试|attempts?\s+remaining|次尝试)/i.test(t)) {
            errorText = t;
          }
        }
      }
      const shadowTrimmed = shadowAllText.trim();
      const pinPromptVisible = /(?:enter|create|verify|recover|set up).{0,24}(?:pin|passcode)|(?:输入|輸入|验证|驗證|恢复|恢復|设置|設定|创建|創建).{0,16}(?:PIN|密码|密碼|通行码|通行碼|口令)/i.test(shadowTrimmed);
      return {
        url: location.href,
        onPinRoute: /\/(?:pin|passcode|recovery)(?:\/|$)/i.test(location.pathname),
        pinInputRect,
        submitBtnRect,
        errorText,
        pinPromptVisible,
        xchatMounted: Boolean(scopes.length > 1 && shadowTrimmed.length > 0),
        shadowSnippet: shadowTrimmed.slice(0, 260),
      };
    }).catch(() => ({ url: '', onPinRoute: false, pinInputRect: null, submitBtnRect: null, errorText: '', pinPromptVisible: false, xchatMounted: false, shadowSnippet: '' }));
  }

  countValidXChatSnapRows(snap) {
    if (!snap || !Array.isArray(snap.rows) || snap.rows.length === 0) return 0;
    let count = 0;
    for (const row of snap.rows) {
      if (!row) continue;
      const meta = normalizeXChatConvMeta(row.id, row.path);
      if (meta.id && isValidDmConvId(meta.id)) {
        count++;
      }
    }
    return count;
  }

  async unlockXChatE2ee({ passcode = '', pin = '', code = '' } = {}, opts = {}) {
    const cleanCode = String(passcode || pin || code || '').trim();
    if (!cleanCode) throw new Error('missing_passcode');
    const waitMs = typeof opts.tickMs === 'number' ? opts.tickMs : 900;
    const postSubmitTickMs = typeof opts.postSubmitTickMs === 'number' ? opts.postSubmitTickMs : 1000;
    const flushWaitMs = typeof opts.flushWaitMs === 'number' ? opts.flushWaitMs : 1500;

    return this.withLock('xchat:unlock', async () => {
      const page = await this.ensureSignedInSession();
      await page.goto(`${X_ORIGIN}/i/chat`, { waitUntil: 'domcontentloaded', timeout: 25000 });

      let pinInfo = null;
      let inboxSnap = null;
      let stableUnlockedTicks = 0;
      for (let tick = 0; tick < 20; tick++) {
        await sleep(waitMs);
        pinInfo = await this.inspectXChatPinScreen(page);
        if (pinInfo.pinInputRect) break;
        if (pinInfo.onPinRoute || pinInfo.pinPromptVisible) {
          stableUnlockedTicks = 0;
          continue;
        }
        if (pinInfo.xchatMounted) {
          inboxSnap = await this.evalReadInbox(page, '');
          const validRows = this.countValidXChatSnapRows(inboxSnap);
          if (inboxSnap && !inboxSnap.locked && (validRows > 0 || (inboxSnap.empty && tick >= 7))) {
            stableUnlockedTicks++;
            // Require >=2 consecutive ticks after XChat mount so we never beat a late /i/chat/pin/recovery redirect!
            if ((validRows > 0 && stableUnlockedTicks >= 2 && tick >= 4) || (inboxSnap.empty && stableUnlockedTicks >= 2 && tick >= 8)) {
              break;
            }
          } else {
            stableUnlockedTicks = 0;
          }
        }
      }

      let pinSubmitted = false;
      if (pinInfo && pinInfo.pinInputRect) {
        const r = pinInfo.pinInputRect;
        await page.mouse.click(r.x + r.width / 2, r.y + r.height / 2);
        await sleep(Math.min(200, waitMs));
        await page.keyboard.type(cleanCode, { delay: 95 });
        pinSubmitted = true;
        await sleep(Math.min(1200, Math.max(postSubmitTickMs, 200)));

        // If passcode didn't auto-submit (e.g. >4 chars recovery code), click confirm or press Enter
        const afterType = await this.inspectXChatPinScreen(page);
        if ((afterType.onPinRoute || afterType.pinPromptVisible) && !afterType.errorText) {
          if (afterType.submitBtnRect) {
            const b = afterType.submitBtnRect;
            await page.mouse.click(b.x + b.width / 2, b.y + b.height / 2).catch(() => {});
          } else {
            await page.keyboard.press('Enter').catch(() => {});
          }
        }

        // Wait up to 18s for XChat to derive keys, persist to OPFS/IndexedDB, & redirect to /i/chat conversations
        for (let waitTick = 0; waitTick < 18; waitTick++) {
          await sleep(postSubmitTickMs);
          const st = await this.inspectXChatPinScreen(page);
          if (st.errorText) {
            return { ok: false, unlocked: false, error: st.errorText };
          }
          if (!st.onPinRoute && !st.pinInputRect && !st.pinPromptVisible) {
            inboxSnap = await this.evalReadInbox(page, '');
            const validRows = this.countValidXChatSnapRows(inboxSnap);
            if (inboxSnap && !inboxSnap.locked && (validRows > 0 || (inboxSnap.empty && waitTick >= 5) || waitTick >= 8)) {
              break;
            }
          }
        }
      }

      const finalPin = await this.inspectXChatPinScreen(page);
      if (finalPin.onPinRoute || finalPin.pinInputRect || finalPin.pinPromptVisible) {
        return {
          ok: false,
          unlocked: false,
          error: finalPin.errorText || '加密密码验证未通过，请确认 4 位 XChat 密码是否正确',
        };
      }

      // Allow XChat to finish committing derived keys into Firefox OPFS/IndexedDB, then re-verify not locked
      await sleep(flushWaitMs);
      const postFlushPin = await this.inspectXChatPinScreen(page);
      if (postFlushPin.onPinRoute || postFlushPin.pinInputRect || postFlushPin.pinPromptVisible) {
        return {
          ok: false,
          unlocked: false,
          error: postFlushPin.errorText || '加密密码验证未通过，请确认 4 位 XChat 密码是否正确',
        };
      }

      inboxSnap = await this.evalReadInbox(page, '');
      const validRows = this.countValidXChatSnapRows(inboxSnap);
      if (inboxSnap && inboxSnap.locked) {
        return { ok: false, unlocked: false, error: '加密私信仍处于锁定状态，请重试' };
      }
      if (!pinSubmitted && !postFlushPin.xchatMounted && validRows === 0) {
        return { ok: false, unlocked: false, error: 'XChat 加密页面仍在加载，请稍后重试解锁' };
      }

      this.store.setKv('xchat_e2ee_state', { unlocked: true, unlockedAt: Date.now() });
      this.lastXChatInboxSyncAt = Date.now();
      await this.persistContextCookies();

      const xchatConvs = inboxSnap && Array.isArray(inboxSnap.rows)
        ? this.convertXChatRowsToConversations(inboxSnap.rows)
        : [];
      if (xchatConvs.length > 0) {
        this.store.upsertDmConversations(xchatConvs, false);
      }
      await this.fetchXChatInboxCatalog().catch(() => {});
      await this.enrichAndHealDmConversations().catch(() => {});
      // Kick off non-blocking background full inbox scroll + E2EE thread pre-warming!
      this.startXChatInboxAndThreadsSync({ includeInboxScroll: true, includePrewarm: true });
      const allNow = this.store.getDmConversations(80);
      const encCount = allNow.filter((c) => c.encrypted).length;
      console.log(
        `[qwitter-bridge] xchat:unlock ok account=${this.accountId} pinSubmitted=${pinSubmitted} validRows=${validRows} encCount=${encCount}`
      );
      return {
        ok: true,
        unlocked: true,
        pinSubmitted,
        encryptedCount: encCount || xchatConvs.length,
        conversations: allNow,
      };
    }, 60000);
  }

  /**
   * Pure HTTP (~200ms) discovery of ALL XChat E2EE conversations and their exact
   * Snowflake latest-message timestamps via `GetInitialXChatPageQuery`.
   */
  async fetchXChatInboxCatalog() {
    const direct = await this.callGraphqlDirect(
      'GetInitialXChatPageQuery',
      {
        max_local_sequence_id: '0',
        query_settings: {
          conversation_event_limit: 200,
          inbox_conversation_event_limit: 5,
          inbox_conversation_limit: 100,
          user_event_limit: 500,
        },
        message_pull_version: 0,
      },
      { referer: `${X_ORIGIN}/i/chat`, timeoutMs: 12000 }
    );
    if (!direct || !direct.body) return { e2eeIds: new Set(), count: 0 };
    const parsed = parseXChatInboxCatalogResponse(direct.body);
    if (!parsed.items.length) return { e2eeIds: new Set(), count: 0 };

    const now = Date.now();
    const e2eeIds = new Set();
    const toUpsert = [];
    for (const item of parsed.items) {
      if (item.isDeleted) {
        const existingDel = this.store.getDmConversation(item.id);
        if (existingDel && !existingDel.unread && existingDel.encrypted) {
          this.store.deleteDmConversation(item.id);
        }
        continue;
      }
      if (!item.hasE2eeKeys) continue;
      e2eeIds.add(item.id);
      const existing = this.store.getDmConversation(item.id);
      const prevTs = Number(existing?.sortTimestampMs) || 0;
      const exactTs = item.latestMessageMs > 0 ? item.latestMessageMs : prevTs;
      const sortTimestampMs = Math.max(prevTs, exactTs);
      // If XChat has newer encrypted activity than our stored REST timestamp, mark sync dirty so backfill runs
      if (exactTs > prevTs + 60 * 1000) {
        const prevSync = this.store.getDmSyncState(item.id);
        if (prevSync.fullySynced) {
          this.store.setDmSyncState(item.id, { fullySynced: false });
        }
      }
      toUpsert.push({
        id: item.id,
        domKey: existing?.domKey || `c:${item.isGroup ? 'g' + item.id : item.id}`,
        title: existing && !isBogusDmTitle(existing.title) ? existing.title : (item.isGroup ? '群聊' : '私信对话'),
        handle: String(existing?.handle || ''),
        avatar: pickBestAvatar(existing?.avatar),
        snippet: String(existing?.snippet || ''),
        time: exactTs > 0 ? formatDmTimestampLabel(exactTs, now) : String(existing?.time || ''),
        sortTimestampMs: exactTs > 0 ? exactTs : sortTimestampMs,
        exactTimestamp: exactTs > 0,
        unread: Boolean(existing?.unread),
        path: item.xchatPath,
        isGroup: Boolean(item.isGroup || existing?.isGroup),
        encrypted: true,
      });
    }
    if (toUpsert.length > 0) {
      this.store.upsertDmConversations(toUpsert, true);
    }
    this.xchatCatalogFetchedAt = Date.now();
    return { e2eeIds, count: e2eeIds.size };
  }

  async syncXChatInboxFromBrowser(restConvMap = null) {
    return this.withLock('xchat:inbox', async () => {
      const page = await this.ensureSignedInSession();
      const curUrl = String(page.url() || '');
      const alreadyOnChatInbox = /^https:\/\/x\.com\/i\/chat\/?(?:\?.*)?$/i.test(curUrl);
      if (!alreadyOnChatInbox) {
        await page.goto(`${X_ORIGIN}/i/chat`, { waitUntil: 'domcontentloaded', timeout: 25000 });
      }
      let snap = null;
      for (let i = 0; i < 16; i++) {
        await sleep(850);
        const pinSt = await this.inspectXChatPinScreen(page);
        if (pinSt.onPinRoute || pinSt.pinInputRect || pinSt.pinPromptVisible) {
          this.store.setKv('xchat_e2ee_state', { unlocked: false, unlockedAt: 0 });
          return { locked: true, conversations: [] };
        }
        snap = await this.evalReadInbox(page, '');
        if (snap && (snap.locked || this.countValidXChatSnapRows(snap) > 0 || (snap.empty && i >= 6))) break;
      }
      if (!snap || snap.locked) {
        if (snap && snap.locked) {
          this.store.setKv('xchat_e2ee_state', { unlocked: false, unlockedAt: 0 });
        }
        return { locked: Boolean(snap && snap.locked), conversations: [] };
      }

      // Scroll the virtualized /i/chat conversation sidebar downward to capture ALL encrypted snippets!
      const rowsById = new Map();
      const collectRows = (list) => {
        let added = 0;
        for (const row of (list || [])) {
          const cid = normalizeXChatConvMeta(row.id, row.path).id;
          if (!cid) continue;
          const prev = rowsById.get(cid);
          if (!prev) {
            rowsById.set(cid, row);
            added++;
          } else if (!prev.text && row.text) {
            rowsById.set(cid, { ...prev, ...row, avatar: pickBestAvatar(row.avatar, prev.avatar) });
          }
        }
        return added;
      };
      collectRows(snap.rows);

      let stagnant = 0;
      for (let step = 0; step < 6; step++) {
        // Yield immediately if user tapped into a specific encrypted chat!
        if (this.priorityXChatConvId) break;
        const scrolled = await page.evaluate(() => {
          const scopes = [document.body];
          for (let i = 0; i < scopes.length && i < 24; i++) {
            for (const el of scopes[i].querySelectorAll('*')) {
              if (el.shadowRoot) scopes.push(el.shadowRoot);
            }
          }
          let best = null;
          for (const sc of scopes) {
            const firstItem = sc.querySelector('[data-testid^="dm-conversation-item-"], [role="option"]');
            if (firstItem) {
              for (let p = firstItem.parentElement; p; p = p.parentElement) {
                if (p.scrollHeight > p.clientHeight + 40 && p.clientHeight > 120) {
                  best = p;
                  break;
                }
              }
            }
            if (best) break;
          }
          if (!best) return { moved: false, atBottom: true };
          const before = best.scrollTop;
          const maxTop = Math.max(0, best.scrollHeight - best.clientHeight);
          const nextTop = Math.min(maxTop, before + Math.max(320, Math.round(best.clientHeight * 0.8)));
          best.scrollTop = nextTop;
          best.dispatchEvent(new Event('scroll', { bubbles: true }));
          return { moved: Math.abs(best.scrollTop - before) > 8, atBottom: best.scrollTop >= maxTop - 16 };
        }).catch(() => ({ moved: false, atBottom: true }));
        if (!scrolled.moved) break;
        await sleep(750);
        const nextSnap = await this.evalReadInbox(page, '');
        if (!nextSnap || nextSnap.locked) break;
        const added = collectRows(nextSnap.rows);
        if (added === 0) {
          stagnant++;
          if (stagnant >= 2 || scrolled.atBottom) break;
        } else {
          stagnant = 0;
        }
      }

      this.lastXChatInboxSyncAt = Date.now();
      await this.persistContextCookies();
      const allRows = Array.from(rowsById.values());
      const convs = this.convertXChatRowsToConversations(allRows, restConvMap);
      if (convs.length > 0) {
        this.store.upsertDmConversations(convs, false);
      }
      await this.enrichAndHealDmConversations().catch(() => {});
      return { locked: false, conversations: convs };
    }, 55000);
  }

  startXChatInboxAndThreadsSync({ includeInboxScroll = true, includePrewarm = true } = {}) {
    if (!this.isXChatUnlocked() || this.xchatInboxSyncInFlight) return;
    this.xchatInboxSyncInFlight = true;
    (async () => {
      if (includeInboxScroll && !this.priorityXChatConvId) {
        await this.syncXChatInboxFromBrowser().catch(() => {});
      }
      if (includePrewarm) {
        await this.runXChatPrewarmLoop().catch(() => {});
      }
    })()
      .catch(() => {})
      .finally(() => {
        this.xchatInboxSyncInFlight = false;
      });
  }

  async runXChatPrewarmLoop() {
    if (this.xchatPrewarmInFlight || !this.isXChatUnlocked()) return;
    this.xchatPrewarmInFlight = true;
    try {
      const convs = this.store.getDmConversations(80).filter((c) => c.encrypted);
      for (const c of convs.slice(0, 14)) {
        if (!this.store.getSessionMeta().signedIn || !this.isXChatUnlocked()) break;
        // Immediately yield if the user opened a specific encrypted chat!
        if (this.priorityXChatConvId && this.priorityXChatConvId !== c.id) {
          await sleep(1500);
          if (this.priorityXChatConvId && this.priorityXChatConvId !== c.id) break;
        }
        const sync = this.store.getDmSyncState(c.id);
        if (sync.fullySynced && this.store.getDmMessageCount(c.id) > 0) continue;
        if (this.dmBackfillInFlight.has(c.id)) continue;
        await this.syncXChatMessagesFromBrowser(c.id, { fullHistory: true, maxScrollSteps: 14, isPrewarm: true }).catch(() => {});
        await sleep(400);
      }
    } finally {
      this.xchatPrewarmInFlight = false;
    }
  }

  startXChatMessageBackfill(rawConvId, { fullHistory = true, priority = false } = {}) {
    const cleanId = normalizeXChatConvMeta(rawConvId).id || String(rawConvId || '').replace(/^c:/i, '').trim();
    if (!cleanId || !this.isXChatUnlocked()) return null;
    if (priority) {
      this.priorityXChatConvId = cleanId;
    }
    const existingPromise = this.xchatBackfillPromises.get(cleanId);
    if (existingPromise) return existingPromise;

    this.dmBackfillInFlight.add(cleanId);
    const p = this.syncXChatMessagesFromBrowser(cleanId, {
      fullHistory,
      maxScrollSteps: fullHistory ? 22 : 2,
      isPrewarm: false,
    })
      .catch((err) => {
        console.warn(`[qwitter-bridge] XChat backfill error conv=${cleanId}: ${err instanceof Error ? err.message : String(err)}`);
        return { locked: false, messages: [], hasOlder: true };
      })
      .finally(() => {
        this.dmBackfillInFlight.delete(cleanId);
        this.xchatBackfillPromises.delete(cleanId);
        if (this.priorityXChatConvId === cleanId) {
          this.priorityXChatConvId = '';
        }
      });
    this.xchatBackfillPromises.set(cleanId, p);
    return p;
  }

  resolveXChatRoutePath(cleanId, existingConv = null) {
    if (existingConv && typeof existingConv.path === 'string' && existingConv.path.startsWith('/i/chat/')) {
      return existingConv.path;
    }
    const meta = normalizeXChatConvMeta(cleanId, existingConv?.path || '');
    return meta.xchatPath || `/i/chat/${encodeURIComponent(cleanId)}`;
  }

  persistMergedXChatMessages(cleanId, mergedRows, { existingConv, peerUser, headerAvatar, isGroup, reachedTop, pagesFetched }) {
    const bestPeerAvatar = pickBestAvatar(peerUser?.avatar, existingConv?.avatar, headerAvatar);
    let msgs = this.convertXChatRowsToMessages(
      mergedRows,
      cleanId,
      bestPeerAvatar,
      existingConv || { id: cleanId, isGroup },
      peerUser
    );
    if (msgs.length === 0) return [];

    // For hybrid conversations that also hold historical numeric REST messages,
    // deduplicate echoed REST messages and place newer E2EE messages strictly after maxRestTs.
    const restStats = this.store.getDmRestMessageStats(cleanId);
    if (restStats.restCount > 0) {
      const deduped = msgs.filter((m) => {
        const t = String(m.text || '').trim();
        return !t || !restStats.recentTexts.has(t);
      });
      if (deduped.length > 0) msgs = deduped;
      const baseTs = Math.max(restStats.maxRestTs + 60 * 1000, Date.now() - msgs.length * 1000);
      msgs = msgs.map((m, idx) => ({ ...m, timestampMs: baseTs + idx * 1000 }));
    }

    this.store.replaceXChatDomMessages(cleanId, msgs);
    this.xchatLastMsgSyncAt.set(cleanId, Date.now());
    this.store.setDmSyncState(cleanId, {
      fullySynced: Boolean(reachedTop),
      pagesFetched: Math.max(1, Number(pagesFetched) || 1),
    });

    if (existingConv) {
      const lastMsg = msgs[msgs.length - 1];
      const snippetText = lastMsg?.text
        ? (lastMsg.outgoing ? `你: ${lastMsg.text}` : lastMsg.text)
        : (lastMsg?.mediaUrl ? '[图片]' : '');
      const updatedConv = {
        ...existingConv,
        title: peerUser?.name || existingConv.title,
        handle: peerUser?.handle || existingConv.handle,
        avatar: pickBestAvatar(peerUser?.avatar, existingConv.avatar, headerAvatar),
        snippet: snippetText || existingConv.snippet || '',
      };
      this.store.upsertDmConversations([updatedConv], true);
    }
    return msgs;
  }

  async syncXChatMessagesFromBrowser(rawConvId, { loadOlder = false, fullHistory = false, maxScrollSteps = 20, isPrewarm = false } = {}) {
    const meta = normalizeXChatConvMeta(rawConvId);
    const cleanId = meta.id || String(rawConvId || '').replace(/^c:/i, '').trim();
    const doFullScroll = Boolean(fullHistory || loadOlder);
    const lockTimeoutMs = doFullScroll ? 95000 : 35000;

    return this.withLock(`xchat:msgs:${cleanId}`, async () => {
      const page = await this.ensureSignedInSession();
      const existingConv = this.store.getDmConversation(cleanId);
      const isGroup = Boolean(existingConv?.isGroup || meta.isGroup);
      const routePath = this.resolveXChatRoutePath(cleanId, existingConv);
      const targetUrl = `${X_ORIGIN}${routePath}`;
      if (!page.url().includes(routePath)) {
        await page.goto(targetUrl, { waitUntil: 'domcontentloaded', timeout: 25000 });
      }
      const realMsgsOf = (s) => (s && Array.isArray(s.messages))
        ? s.messages.filter((m) => Boolean(m && (m.mediaUrl || m.sharedTweetPath || !isPlaceholderDmMessageText(cleanDmMessageText(m.text || '')))))
        : [];

      let snap = null;
      let clickedRowFallback = false;
      let stableTicks = 0;
      let bestRealCount = 0;
      for (let i = 0; i < 14; i++) {
        if (page.isClosed()) break;
        await sleep(850);
        if (page.isClosed()) break;
        const pinSt = await this.inspectXChatPinScreen(page);
        if (pinSt.onPinRoute || pinSt.pinInputRect || pinSt.pinPromptVisible) {
          this.store.setKv('xchat_e2ee_state', { unlocked: false, unlockedAt: 0 });
          return { locked: true, messages: [], hasOlder: false };
        }
        snap = await this.evalReadInbox(page, '');
        if (snap && snap.locked) break;
        const realCount = realMsgsOf(snap).length;
        if (realCount > 0) {
          if (realCount > bestRealCount) {
            bestRealCount = realCount;
            stableTicks = 0;
          } else {
            stableTicks++;
          }
          // Let XChat finish decrypting the initial page instead of breaking at the first 1-2 mounted bubbles
          if (stableTicks >= 1 || i >= 8) break;
        } else if (snap && snap.empty && i >= 3) {
          break;
        }
        // If XChat redirected a group/encrypted deep-link back to /i/chat inbox, click the matching row in sidebar!
        if (!clickedRowFallback && i >= 3 && snap && Array.isArray(snap.rows) && snap.rows.length > 0) {
          const matchedRow = snap.rows.find((row) => {
            const rm = normalizeXChatConvMeta(row.id, row.path);
            return rm.id === cleanId;
          });
          if (matchedRow && matchedRow.id) {
            clickedRowFallback = true;
            await this.evalReadInbox(page, matchedRow.id);
          }
        }
      }
      if (!snap || snap.locked) {
        return { locked: Boolean(snap && snap.locked), messages: [], hasOlder: false };
      }

      const ownUserId = this.getOwnUserIdFromCookies();
      const peerId = !isGroup ? extractPeerUserId(cleanId, ownUserId) : '';
      if (peerId) {
        await this.fetchXChatUsersByIds([peerId]).catch(() => {});
      }
      const peerUser = peerId ? this.xchatUsersById.get(peerId) : null;

      // Collect bottom (newest) slice and IMMEDIATELY persist to SQLite so waiting phone gets instant results!
      const slices = [];
      const firstReal = realMsgsOf(snap);
      if (firstReal.length > 0) slices.push(firstReal);
      let mergedRows = mergeXChatChronologicalSlices(slices);
      let reachedTop = Boolean(snap.scrollerInfo ? snap.scrollerInfo.atTop : !snap.hasOlderMessages);
      let pagesFetched = 1;

      if (mergedRows.length > 0) {
        this.persistMergedXChatMessages(cleanId, mergedRows, {
          existingConv,
          peerUser,
          headerAvatar: snap.headerAvatar,
          isGroup,
          reachedTop: !doFullScroll ? false : (reachedTop && !snap.hasOlderMessages),
          pagesFetched,
        });
      }

      // Scroll UP step-by-step through XChat's virtualized message scroller to trigger GetConversationPageQuery
      // and collect ALL older decrypted messages!
      if (doFullScroll && mergedRows.length > 0) {
        const stepsLimit = Math.max(2, Math.min(28, Number(maxScrollSteps) || 20));
        let stagnantSteps = 0;
        let lastScrollHeight = Number(snap.scrollerInfo?.scrollHeight) || 0;

        for (let step = 0; step < stepsLimit; step++) {
          // If pre-warming in background and user opened another chat, yield immediately!
          if (isPrewarm && this.priorityXChatConvId && this.priorityXChatConvId !== cleanId) break;

          const scrollRes = await page.evaluate(() => {
            const scopes = [document.body];
            for (let i = 0; i < scopes.length && i < 24; i++) {
              for (const el of scopes[i].querySelectorAll('*')) {
                if (el.shadowRoot) scopes.push(el.shadowRoot);
              }
            }
            let scroller = null;
            for (const sc of scopes) {
              const direct = sc.querySelector('[data-testid="dm-message-scroller"]');
              if (direct && direct.scrollHeight > direct.clientHeight + 10) {
                scroller = direct;
                break;
              }
              const list = sc.querySelector('[data-testid="dm-message-list"], [role="log"]');
              if (list) {
                for (let p = list; p; p = p.parentElement) {
                  if (p.scrollHeight > p.clientHeight + 10 && p.clientHeight > 80) {
                    scroller = p;
                    break;
                  }
                }
              }
              if (scroller) break;
            }
            if (!scroller) return { found: false, moved: false, atTop: true, sh: 0 };
            const colRev = getComputedStyle(scroller).flexDirection === 'column-reverse';
            const maxSpan = Math.max(0, scroller.scrollHeight - scroller.clientHeight);
            const before = scroller.scrollTop;
            const delta = Math.max(360, Math.round(scroller.clientHeight * 0.78));
            if (colRev) {
              const target = Math.max(-maxSpan, before - delta);
              scroller.scrollTop = target;
            } else {
              const target = Math.max(0, before - delta);
              scroller.scrollTop = target;
            }
            scroller.dispatchEvent(new Event('scroll', { bubbles: true }));
            try {
              scroller.dispatchEvent(new WheelEvent('wheel', { deltaY: -delta, bubbles: true, cancelable: true }));
            } catch {}
            const after = scroller.scrollTop;
            const atTop = maxSpan <= 20 || (colRev ? Math.abs(after) >= maxSpan - 24 : after <= 24);
            return {
              found: true,
              moved: Math.abs(after - before) > 8,
              atTop,
              sh: scroller.scrollHeight,
              ch: scroller.clientHeight,
            };
          }).catch(() => ({ found: false, moved: false, atTop: true, sh: 0 }));

          if (!scrollRes.found) {
            reachedTop = true;
            break;
          }

          // Wait for XChat to fetch older page via GetConversationPageQuery + WebCrypto decrypt
          await sleep(scrollRes.atTop ? 1350 : 950);
          const nextSnap = await this.evalReadInbox(page, '');
          if (!nextSnap || nextSnap.locked) break;
          snap = nextSnap;
          pagesFetched++;

          const sliceMsgs = realMsgsOf(nextSnap);
          const prevCount = mergedRows.length;
          if (sliceMsgs.length > 0) {
            slices.push(sliceMsgs);
            mergedRows = mergeXChatChronologicalSlices(slices);
          }

          const newSh = Number(nextSnap.scrollerInfo?.scrollHeight) || scrollRes.sh || 0;
          const heightGrew = newSh > lastScrollHeight + 24;
          if (newSh > lastScrollHeight) lastScrollHeight = newSh;

          const addedCount = mergedRows.length - prevCount;
          if (addedCount > 0 || heightGrew) {
            stagnantSteps = 0;
            // Stream newly decrypted messages to SQLite every 2 steps so phone updates live!
            if (addedCount > 0 && (step % 2 === 1 || step === 0)) {
              this.persistMergedXChatMessages(cleanId, mergedRows, {
                existingConv,
                peerUser,
                headerAvatar: snap.headerAvatar,
                isGroup,
                reachedTop: false,
                pagesFetched,
              });
            }
          } else {
            stagnantSteps++;
            const nowAtTop = Boolean(nextSnap.scrollerInfo ? nextSnap.scrollerInfo.atTop : scrollRes.atTop);
            if (nowAtTop && stagnantSteps >= 2) {
              reachedTop = true;
              break;
            }
            if (!scrollRes.moved && stagnantSteps >= 2) {
              reachedTop = true;
              break;
            }
          }
        }
      }

      await this.persistContextCookies();
      const finalMsgs = mergedRows.length > 0
        ? this.persistMergedXChatMessages(cleanId, mergedRows, {
            existingConv,
            peerUser,
            headerAvatar: snap.headerAvatar,
            isGroup,
            reachedTop,
            pagesFetched,
          })
        : [];
      if (finalMsgs.length === 0) {
        console.warn(`[qwitter-bridge] XChat sync 0 msgs conv=${cleanId} url=${page.url()} diag=${snap.diag || ''}`);
        this.store.cleanupBogusDmMessages();
      } else {
        console.log(`[qwitter-bridge] XChat synced conv=${cleanId} msgs=${finalMsgs.length} pages=${pagesFetched} reachedTop=${reachedTop} diag=${snap.diag || ''}`);
      }
      return { locked: false, messages: finalMsgs, hasOlder: !reachedTop };
    }, lockTimeoutMs);
  }

  async fetchDmInbox({ refresh = false, dispatchPushes = false } = {}) {
    const cached = this.store.getDmConversations(80);
    const e2eeUnlocked = this.isXChatUnlocked();
    const needsHeal = cached.some((c) =>
      /^g:?\d{10,24}$/i.test(String(c.id || '')) ||
      isBogusDmTitle(c.title) ||
      splitGarbledXChatTitle(c.title).wasGarbled ||
      (!c.isGroup && (!c.handle || !isRealAvatarUrl(c.avatar)))
    );
    const catalogStale = Date.now() - this.xchatCatalogFetchedAt > 120 * 1000;
    if (!refresh && cached.length > 0) {
      if (catalogStale) {
        await this.fetchXChatInboxCatalog().catch(() => {});
      }
      if (needsHeal || catalogStale) {
        await this.enrichAndHealDmConversations().catch(() => {});
      }
      if (e2eeUnlocked && Date.now() - this.lastXChatInboxSyncAt > 90 * 1000) {
        this.startXChatInboxAndThreadsSync({ includeInboxScroll: true, includePrewarm: true });
      }
      return { conversations: this.store.getDmConversations(80), e2eeUnlocked, fromCache: !needsHeal && !catalogStale };
    }

    const ownHandle = this.store.getSessionMeta().handle || '';
    const ownUserId = this.getOwnUserIdFromCookies();
    let convs = [];

    // Run REST inbox + pure HTTP XChat catalog IN PARALLEL (~300ms total, NEVER blocks on Playwright!)
    const restPromise = (async () => {
      const headers = this.buildHttpHeaders(`${X_ORIGIN}/messages`);
      if (!headers) return;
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
    })();

    const catalogPromise = this.fetchXChatInboxCatalog().catch(() => ({ e2eeIds: new Set(), count: 0 }));
    const [, catalogRes] = await Promise.all([restPromise, catalogPromise]);
    const confirmedE2eeIds = catalogRes?.e2eeIds || new Set();

    if (convs.length > 0) {
      const normalizedRest = convs.map((c) => {
        const prev = this.store.getDmConversation(c.id);
        const isConfirmedE2ee = confirmedE2eeIds.has(c.id);
        const prevIsNewerHybrid = Boolean(
          prev && prev.encrypted &&
          (isConfirmedE2ee || Number(prev.sortTimestampMs) > Number(c.sortTimestampMs) + 12 * 3600 * 1000) &&
          !splitGarbledXChatTitle(prev.title).wasGarbled
        );
        if (prevIsNewerHybrid) {
          const bestTs = Math.max(Number(c.sortTimestampMs) || 0, Number(prev.sortTimestampMs) || 0);
          return {
            ...c,
            avatar: pickBestAvatar(c.avatar, prev.avatar),
            snippet: prev.snippet || c.snippet,
            time: bestTs > 0 ? formatDmTimestampLabel(bestTs) : (prev.time || c.time),
            sortTimestampMs: bestTs,
            exactTimestamp: Boolean(prev.exactTimestamp),
            path: prev.path && prev.path.startsWith('/i/chat/') ? prev.path : `/i/chat/${c.isGroup ? 'g' : ''}${c.id}`,
            encrypted: true,
          };
        }
        return {
          ...c,
          avatar: pickBestAvatar(c.avatar),
          path: `/messages/${c.id}`,
          encrypted: false,
        };
      });
      const isBaseline = !this.baselineDmSynced;
      const newlyUpdated = this.store.upsertDmConversations(normalizedRest, isBaseline);
      this.baselineDmSynced = true;
      if (dispatchPushes && !isBaseline && newlyUpdated.length > 0) {
        const pushCfg = this.sharedStore.getPushConfig();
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
            this.sharedStore.logPush('dm', title, res.ok, res.detail);
            if (res.ok) this.store.markDmPushed(c.id, c.sortTimestampMs);
          }
        }
      }
    }

    // Re-apply exact E2EE catalog timestamps & resolve any missing 1:1 peer names/handles/avatars (~200ms)
    await this.enrichAndHealDmConversations().catch(() => {});

    // NEVER block HTTP refresh waiting on Playwright sidebar scroll!
    // Kick off non-blocking background XChat sidebar scroll + E2EE thread pre-warming instead.
    if (this.isXChatUnlocked()) {
      this.startXChatInboxAndThreadsSync({ includeInboxScroll: true, includePrewarm: true });
    }

    return {
      conversations: this.store.getDmConversations(80),
      e2eeUnlocked: this.isXChatUnlocked(),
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
    const convMeta = this.store.getDmConversation(cleanId);
    const peerAvatar = convMeta && !convMeta.isGroup && isRealAvatarUrl(convMeta.avatar) ? convMeta.avatar : '';
    const sanitized = [];
    for (const m of (messages || [])) {
      if (!m) continue;
      const isDomMsg = String(m.id || '').startsWith('m:');
      if (isDomMsg && !m.mediaUrl && !m.sharedTweetPath && isPlaceholderDmMessageText(m.text)) {
        continue;
      }
      const normTime = isDomMsg ? normalizeXChatMessageTime(m.time) : m.time;
      if (!m.outgoing && convMeta && !convMeta.isGroup) {
        const needsAv = peerAvatar && isDefaultAvatarUrl(m.senderAvatar);
        const needsName = !m.senderName && convMeta.title && !isBogusDmTitle(convMeta.title);
        const needsHandle = !m.senderHandle && convMeta.handle;
        if (needsAv || needsName || needsHandle || normTime !== m.time) {
          sanitized.push({
            ...m,
            time: normTime,
            senderAvatar: needsAv ? peerAvatar : m.senderAvatar,
            senderName: needsName ? convMeta.title : m.senderName,
            senderHandle: needsHandle ? convMeta.handle : m.senderHandle,
          });
          continue;
        }
      } else if (normTime !== m.time) {
        sanitized.push({ ...m, time: normTime });
        continue;
      }
      sanitized.push(m);
    }
    const totalCached = this.store.getDmMessageCount(cleanId);
    const sync = this.store.getDmSyncState(cleanId);
    const oldestTs = sanitized.length > 0 ? (Number(sanitized[0].timestampMs) || 0) : 0;
    const hasOlderInDb = oldestTs > 0 ? this.store.hasDmMessagesBefore(cleanId, oldestTs) : false;
    const backfillInProgress = this.dmBackfillInFlight.has(cleanId);
    const hasOlder = hasOlderInDb || (!sync.fullySynced && totalCached < DM_MSGS_PER_CONV_MAX);
    return {
      conversationId: cleanId,
      messages: sanitized,
      totalCached,
      hasOlder,
      backfillInProgress,
      fullySynced: sync.fullySynced,
      pagesFetched: sync.pagesFetched,
      fromCache,
    };
  }

  async fetchDmMessages(convId, { refresh = false, limit = 120, beforeTs = 0, autoBackfill = true } = {}) {
    const cleanId = normalizeXChatConvMeta(convId).id || String(convId || '').replace(/^c:/i, '').trim();
    if (!cleanId) throw new Error('invalid_conv_id');
    const cleanLimit = Math.max(1, Math.min(400, Number(limit) || 120));
    const cleanBefore = Math.max(0, Number(beforeTs) || 0);

    const convMeta = this.store.getDmConversation(cleanId);
    const isEncryptedConv = Boolean(convMeta && (convMeta.encrypted || (convMeta.path && convMeta.path.includes('/i/chat/'))));

    // 1. Paginating older messages before a timestamp
    if (cleanBefore > 0) {
      let older = this.store.getDmMessages(cleanId, cleanLimit, cleanBefore);
      if (isEncryptedConv && older.length < Math.min(10, cleanLimit) && this.isXChatUnlocked()) {
        this.startXChatMessageBackfill(cleanId, { fullHistory: true, priority: true });
        // Wait briefly (up to 4s) for background scroll-up to land older messages without risking HTTP timeout
        const deadline = Date.now() + 4000;
        while (Date.now() < deadline && this.dmBackfillInFlight.has(cleanId)) {
          await sleep(350);
          const probe = this.store.getDmMessages(cleanId, cleanLimit, cleanBefore);
          if (probe.length > older.length) {
            older = probe;
            break;
          }
        }
      } else {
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
      }
      return { ...this.buildDmMessagesPayload(cleanId, older, true), e2eeUnlocked: this.isXChatUnlocked() };
    }

    // 2. Opening or polling latest messages
    let cached = this.store.getDmMessages(cleanId, cleanLimit, 0);
    if (cached.some((m) => String(m.id || '').startsWith('m:') && !m.mediaUrl && !m.sharedTweetPath && isPlaceholderDmMessageText(m.text))) {
      this.store.cleanupBogusDmMessages();
      cached = this.store.getDmMessages(cleanId, cleanLimit, 0);
    }
    const sync = this.store.getDmSyncState(cleanId);
    if (!refresh && cached.length > 0) {
      if (isEncryptedConv && this.isXChatUnlocked()) {
        const lastSyncAt = this.xchatLastMsgSyncAt.get(cleanId) || 0;
        const needMore = !sync.fullySynced || (Date.now() - lastSyncAt > 45 * 1000);
        if (autoBackfill && needMore) {
          this.startXChatMessageBackfill(cleanId, { fullHistory: !sync.fullySynced, priority: true });
        }
      } else if (!isEncryptedConv && autoBackfill && !sync.fullySynced) {
        if (sync.minEntryId) {
          this.startDmBackfill(cleanId);
        } else {
          this.fetchDmConversationPage(cleanId, '')
            .then((r) => {
              if (r && r.ok && !this.store.getDmSyncState(cleanId).fullySynced) {
                this.startDmBackfill(cleanId);
              }
            })
            .catch(() => {});
        }
      }
      return { ...this.buildDmMessagesPayload(cleanId, cached, true), e2eeUnlocked: this.isXChatUnlocked() };
    }

    // 3. For encrypted XChat conversations when unlocked: NEVER block HTTP for 45s!
    // Kick off priority background full-history scroll backfill and wait briefly for the first fresh batch.
    if (isEncryptedConv && this.isXChatUnlocked()) {
      const beforeCount = this.store.getDmMessageCount(cleanId);
      const beforeSyncAt = this.xchatLastMsgSyncAt.get(cleanId) || 0;
      const backfillPromise = this.startXChatMessageBackfill(cleanId, { fullHistory: true, priority: true });
      const waitBudgetMs = beforeCount > 0 ? 4500 : 12000;
      const deadline = Date.now() + waitBudgetMs;
      let lockedFlag = false;
      if (backfillPromise) {
        backfillPromise.then((r) => {
          if (r && r.locked) lockedFlag = true;
        }).catch(() => {});
      }
      while (Date.now() < deadline && this.dmBackfillInFlight.has(cleanId)) {
        await sleep(350);
        const nowCount = this.store.getDmMessageCount(cleanId);
        const nowSyncAt = this.xchatLastMsgSyncAt.get(cleanId) || 0;
        if (beforeCount === 0 && nowCount > 0) break;
        if (beforeCount > 0 && (nowCount > beforeCount || nowSyncAt > beforeSyncAt)) break;
      }
      const updated = this.store.getDmMessages(cleanId, cleanLimit, 0);
      return {
        ...this.buildDmMessagesPayload(cleanId, updated, beforeCount > 0 && updated.length === beforeCount),
        locked: lockedFlag || !this.isXChatUnlocked(),
        e2eeUnlocked: this.isXChatUnlocked(),
      };
    }

    // 4. Live pure HTTP fetch for unencrypted newest messages (~300ms), then immediately start background full-history backfill!
    const pageRes = await this.fetchDmConversationPage(cleanId, '').catch(() => null);
    if (pageRes && pageRes.ok) {
      if (autoBackfill && !this.store.getDmSyncState(cleanId).fullySynced) {
        this.startDmBackfill(cleanId);
      }
      const updated = this.store.getDmMessages(cleanId, cleanLimit, 0);
      if (updated.length > 0 || pageRes.sync?.fullySynced) {
        return { ...this.buildDmMessagesPayload(cleanId, updated, false), e2eeUnlocked: this.isXChatUnlocked() };
      }
    }

    // 5. Fallback: if XChat is unlocked, try reading from XChat DOM (handles encrypted convs not yet tagged)
    if (this.isXChatUnlocked()) {
      const xres = await this.syncXChatMessagesFromBrowser(cleanId, { loadOlder: false }).catch(() => null);
      const updated = this.store.getDmMessages(cleanId, cleanLimit, 0);
      if (updated.length > 0 || (xres && !xres.locked)) {
        return {
          ...this.buildDmMessagesPayload(cleanId, updated, false),
          locked: Boolean(xres && xres.locked),
          e2eeUnlocked: this.isXChatUnlocked(),
        };
      }
    }

    // 6. Legacy fallback: Firefox SPA REST capture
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
      return { ...this.buildDmMessagesPayload(cleanId, this.store.getDmMessages(cleanId, cleanLimit, 0), false), e2eeUnlocked: this.isXChatUnlocked() };
    });
  }

  async sendEncryptedXChatMessage(rawConv, cleanText) {
    const meta = normalizeXChatConvMeta(rawConv);
    const cleanConv = meta.id || String(rawConv || '').replace(/^c:/i, '').trim();
    return this.withLock(`xchat:send:${cleanConv}`, async () => {
      const page = await this.ensureSignedInSession();
      const existingConv = this.store.getDmConversation(cleanConv);
      const routePath = this.resolveXChatRoutePath(cleanConv, existingConv);
      const targetUrl = `${X_ORIGIN}${routePath}`;
      if (!page.url().includes(routePath)) {
        await page.goto(targetUrl, { waitUntil: 'domcontentloaded', timeout: 25000 });
        await sleep(2200);
      }
      const pinSt = await this.inspectXChatPinScreen(page);
      if (pinSt.onPinRoute || pinSt.pinInputRect) {
        this.store.setKv('xchat_e2ee_state', { unlocked: false, unlockedAt: 0 });
        throw new Error('xchat_locked');
      }
      // Focus the XChat message editor inside document or open Shadow DOM and send via keyboard
      const boxRect = await page.evaluate(() => {
        const scopes = [document.body];
        for (let i = 0; i < scopes.length && i < 24; i++) {
          for (const el of scopes[i].querySelectorAll('*')) {
            if (el.shadowRoot) scopes.push(el.shadowRoot);
          }
        }
        const sel = '[data-testid="dm-composer-textarea"], [data-testid="dmComposerTextInput"], textarea, [contenteditable="true"][role="textbox"], [role="textbox"]';
        for (const sc of scopes) {
          for (const el of sc.querySelectorAll(sel)) {
            const r = el.getBoundingClientRect();
            if (r.width > 40 && r.height > 16) {
              try { el.focus(); } catch {}
              return { x: r.x, y: r.y, width: r.width, height: r.height };
            }
          }
        }
        return null;
      });
      if (!boxRect) {
        throw new Error('xchat_composer_not_found');
      }
      await page.mouse.click(boxRect.x + Math.min(40, boxRect.width / 2), boxRect.y + boxRect.height / 2);
      await sleep(150);
      await page.keyboard.insertText(cleanText);
      await sleep(200);
      await page.keyboard.press('Enter');
      await sleep(1400);
      await this.persistContextCookies();
      const snap = await this.evalReadInbox(page, '');
      const ownUserId = this.getOwnUserIdFromCookies();
      const peerId = !existingConv?.isGroup && !meta.isGroup ? extractPeerUserId(cleanConv, ownUserId) : '';
      const peerUser = peerId ? this.xchatUsersById.get(peerId) : null;
      const bestPeerAvatar = pickBestAvatar(peerUser?.avatar, existingConv?.avatar, snap?.headerAvatar);
      const msgs = snap && Array.isArray(snap.messages)
        ? this.convertXChatRowsToMessages(snap.messages, cleanConv, bestPeerAvatar, existingConv || { id: cleanConv, isGroup: meta.isGroup }, peerUser)
        : [];
      if (msgs.length > 0) {
        this.store.replaceXChatDomMessages(cleanConv, msgs);
      }
      const sentMessage = msgs.length > 0 ? msgs[msgs.length - 1] : null;
      return {
        ok: true,
        encrypted: true,
        message: sentMessage,
        messageId: sentMessage ? String(sentMessage.id || '') : ('xchat-' + Date.now()),
        conversationId: cleanConv,
      };
    }, 45000);
  }

  async sendDmMessage({ conversationId, convId, text = '', replyToMessageId = '', mediaId = '' } = {}) {
    const cleanConv = String(conversationId || convId || '').replace(/^c:/i, '').trim();
    const cleanText = String(text || '').trim();
    const cleanMediaId = String(mediaId || '').replace(/[^0-9]/g, '');
    if (!cleanConv || (!cleanText && !cleanMediaId)) throw new Error('missing_dm_params');

    const convMeta = this.store.getDmConversation(cleanConv);
    const isEncryptedConv = Boolean(convMeta && (convMeta.encrypted || (convMeta.path && convMeta.path.includes('/i/chat/'))));
    if (isEncryptedConv && this.isXChatUnlocked() && cleanText && !cleanMediaId) {
      return await this.sendEncryptedXChatMessage(cleanConv, cleanText);
    }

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
    if (cleanMediaId) {
      payload.media_id = cleanMediaId;
    }

    const resp = await fetch(`${X_ORIGIN}/i/api/1.1/dm/new2.json?ext=mediaColor%2CaltText%2CeditControl&include_ext_alt_text=true&supports_reactions=true`, {
      method: 'POST',
      headers: { ...headers, 'Content-Type': 'application/json' },
      body: JSON.stringify(payload),
      signal: AbortSignal.timeout(15000),
    });
    const bodyText = await resp.text().catch(() => '');
    if (!resp.ok) {
      if (this.isXChatUnlocked() && cleanText && !cleanMediaId && (resp.status === 400 || resp.status === 403 || resp.status === 404)) {
        return await this.sendEncryptedXChatMessage(cleanConv, cleanText);
      }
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

  async deleteDmMessage({ conversationId, convId, messageId } = {}) {
    const cleanConv = String(conversationId || convId || '').replace(/^c:/i, '').trim();
    const cleanMsgId = String(messageId || '').replace(/[^0-9]/g, '');
    if (!cleanConv || !cleanMsgId) throw new Error('missing_dm_params');
    const headers = this.buildHttpHeaders(`${X_ORIGIN}/messages/${encodeURIComponent(cleanConv)}`);
    if (!headers) throw new Error('no_session_cookies');

    const form = new URLSearchParams();
    form.set('id', cleanMsgId);
    const resp = await fetch(`${X_ORIGIN}/i/api/1.1/dm/destroy.json`, {
      method: 'POST',
      headers: { ...headers, 'Content-Type': 'application/x-www-form-urlencoded' },
      body: form.toString(),
      signal: AbortSignal.timeout(12000),
    });
    if (!resp.ok && resp.status !== 404) {
      const txt = await resp.text().catch(() => '');
      throw new Error(`dm_delete_http_${resp.status}:${txt.slice(0, 120)}`);
    }
    this.store.deleteDmMessage(cleanConv, cleanMsgId);
    return { ok: true, conversationId: cleanConv, messageId: cleanMsgId };
  }

  async markDmRead({ conversationId, convId, lastReadEventId = '' } = {}) {
    const cleanConv = String(conversationId || convId || '').replace(/^c:/i, '').trim();
    if (!cleanConv) throw new Error('missing_dm_params');
    let eventId = String(lastReadEventId || '').replace(/[^0-9]/g, '');
    if (!eventId) {
      const msgs = this.store.getDmMessages(cleanConv, 1, 0);
      if (msgs.length > 0) eventId = String(msgs[msgs.length - 1].id || '').replace(/[^0-9]/g, '');
    }
    this.store.markDmConversationRead(cleanConv);
    const headers = this.buildHttpHeaders(`${X_ORIGIN}/messages/${encodeURIComponent(cleanConv)}`);
    if (!headers || !eventId) return { ok: true, conversationId: cleanConv };

    const form = new URLSearchParams();
    form.set('last_read_event_id', eventId);
    form.set('conversation_id', cleanConv);
    const resp = await fetch(`${X_ORIGIN}/i/api/1.1/dm/conversation/${encodeURIComponent(cleanConv)}/mark_read.json`, {
      method: 'POST',
      headers: { ...headers, 'Content-Type': 'application/x-www-form-urlencoded' },
      body: form.toString(),
      signal: AbortSignal.timeout(10000),
    }).catch(() => null);
    return { ok: Boolean(!resp || resp.ok), conversationId: cleanConv };
  }

  applyOptimisticDmReactionCache(cleanConv, targetMsgId, cleanEmoji, remove) {
    const cachedMsgs = this.store.getDmMessages(cleanConv, 200);
    const ownUserId = this.getOwnUserIdFromCookies();
    const ownHandle = this.store.getSessionMeta().handle || '';
    const ownName = this.store.getSessionMeta().name || ownHandle;
    const normEmoji = normalizeEmojiForCompare(cleanEmoji);
    const target = cachedMsgs.find((m) => m.id === targetMsgId);
    if (!target) return;
    const existing = Array.isArray(target.reactions) ? target.reactions : [];
    if (remove) {
      target.reactions = existing.filter((r) => !(normalizeEmojiForCompare(r.emoji) === normEmoji && (r.mine || r.senderId === ownUserId)));
    } else {
      target.reactions = existing.filter((r) => !(r.mine || r.senderId === ownUserId));
      target.reactions.push({
        id: 'vps-' + Date.now(),
        emoji: cleanEmoji,
        reactionKey: 'emoji',
        senderId: ownUserId,
        senderHandle: ownHandle,
        senderName: ownName,
        mine: true,
        timestampMs: Date.now(),
      });
    }
    this.store.upsertDmMessages(cleanConv, [target]);
  }

  async sendEncryptedXChatReaction(cleanConv, rawMessageId, cleanEmoji, remove = false) {
    const cachedMsgs = this.store.getDmMessages(cleanConv, 200);
    const cachedTarget = cachedMsgs.find((m) => m.id === rawMessageId) || null;
    const targetUuid = extractXChatMessageUuid(rawMessageId);
    const targetText = cleanDmMessageText(cachedTarget?.text || '');
    const normWanted = normalizeEmojiForCompare(cleanEmoji);

    return this.withLock(`xchat:react:${cleanConv}`, async () => {
      const page = await this.ensureSignedInSession();
      const existingConv = this.store.getDmConversation(cleanConv);
      const routePath = this.resolveXChatRoutePath(cleanConv, existingConv);
      const targetUrl = `${X_ORIGIN}${routePath}`;
      if (!page.url().includes(routePath)) {
        await page.goto(targetUrl, { waitUntil: 'domcontentloaded', timeout: 22000 });
      }

      let clickedRow = false;
      for (let tick = 0; tick < 10; tick++) {
        if (page.isClosed()) throw new Error('xchat_page_closed');
        await sleep(650);
        const pinSt = await this.inspectXChatPinScreen(page);
        if (pinSt.onPinRoute || pinSt.pinInputRect) {
          this.store.setKv('xchat_e2ee_state', { unlocked: false, unlockedAt: 0 });
          throw new Error('xchat_locked');
        }
        const ready = await page.evaluate(() => {
          const scopes = [document.body];
          for (let i = 0; i < scopes.length && i < 24; i++) {
            for (const el of scopes[i].querySelectorAll('*')) if (el.shadowRoot) scopes.push(el.shadowRoot);
          }
          for (const sc of scopes) {
            if (sc.querySelector('[data-testid^="message-text-"], [data-testid="dm-message-list"]')) return true;
          }
          return false;
        }).catch(() => false);
        if (ready) break;
        if (!clickedRow && tick >= 2) {
          const snap = await this.evalReadInbox(page, '');
          const matchedRow = snap?.rows?.find((row) => normalizeXChatConvMeta(row.id, row.path).id === cleanConv);
          if (matchedRow && matchedRow.id) {
            clickedRow = true;
            await this.evalReadInbox(page, matchedRow.id);
          }
        }
      }

      const locateTarget = async () => {
        return await page.evaluate(({ uuid, wantedText, wantedEmoji, wantRemove }) => {
          const normEm = (s) => String(s || '').trim().replace(/[\uFE0E\uFE0F]/g, '');
          const scopes = [document.body];
          for (let i = 0; i < scopes.length && i < 24; i++) {
            for (const el of scopes[i].querySelectorAll('*')) if (el.shadowRoot) scopes.push(el.shadowRoot);
          }
          const msgRe = /^message-([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}|\d{6,24})$/i;
          let foundEl = null;
          let foundId = '';

          // 1. Exact UUID / message ID match
          if (uuid) {
            for (const sc of scopes) {
              const el = sc.querySelector(`[data-testid="message-${uuid}"]`);
              if (el) { foundEl = el; foundId = uuid; break; }
            }
          }
          // 2. Fallback: match by message text (handles legacy cached `m:<hash>` IDs!)
          if (!foundEl && wantedText) {
            const normTarget = wantedText.replace(/\s+/g, ' ').trim();
            for (const sc of scopes) {
              for (const el of sc.querySelectorAll('[data-testid^="message-"]')) {
                const tid = el.getAttribute('data-testid') || '';
                const m = msgRe.exec(tid);
                if (!m) continue;
                const txtEl = el.querySelector(`[data-testid="message-text-${m[1]}"]`) || el;
                const txt = (txtEl.innerText || txtEl.textContent || '').replace(/\s+/g, ' ').trim();
                if (txt && (txt === normTarget || txt.includes(normTarget) || normTarget.includes(txt))) {
                  foundEl = el;
                  foundId = m[1];
                  break;
                }
              }
              if (foundEl) break;
            }
          }
          if (!foundEl) return null;
          foundEl.scrollIntoView({ block: 'center', behavior: 'instant' });
          const rect = foundEl.getBoundingClientRect();

          // If removing and an existing selected pill for this emoji is right on the message, return its rect!
          if (wantRemove) {
            for (const btn of foundEl.querySelectorAll('button')) {
              const tid = btn.getAttribute('data-testid') || '';
              if (/^message-(?:reaction|reply|overflow|download)-button/i.test(tid)) continue;
              const img = btn.querySelector('img[alt]');
              const em = img ? (img.getAttribute('alt') || '') : (btn.innerText || '').replace(/\d+/g, '');
              const cls = String(btn.className || '');
              const isMine = btn.getAttribute('aria-pressed') === 'true' || cls.includes('bg-chat-accent');
              if (isMine && normEm(em) === wantedEmoji) {
                const pr = btn.getBoundingClientRect();
                if (pr.width > 4 && pr.height > 4) {
                  return { foundId, rect: { x: rect.x, y: rect.y, w: rect.width, h: rect.height }, directPill: { x: pr.x, y: pr.y, w: pr.width, h: pr.height } };
                }
              }
            }
          }

          return { foundId, rect: { x: rect.x, y: rect.y, w: rect.width, h: rect.height }, directPill: null };
        }, { uuid: targetUuid, wantedText: targetText, wantedEmoji: normWanted, wantRemove: Boolean(remove) }).catch(() => null);
      };

      let found = await locateTarget();
      // If the message is older than the bottom viewport, scroll up up to 4 screens to find it!
      for (let scStep = 0; !found && scStep < 4; scStep++) {
        await page.evaluate(() => {
          const scopes = [document.body];
          for (let i = 0; i < scopes.length && i < 24; i++) {
            for (const el of scopes[i].querySelectorAll('*')) if (el.shadowRoot) scopes.push(el.shadowRoot);
          }
          for (const sc of scopes) {
            const s = sc.querySelector('[data-testid="dm-message-scroller"]');
            if (s && s.scrollHeight > s.clientHeight + 10) {
              const colRev = getComputedStyle(s).flexDirection === 'column-reverse';
              const delta = Math.max(360, Math.round(s.clientHeight * 0.78));
              s.scrollTop = colRev ? s.scrollTop - delta : Math.max(0, s.scrollTop - delta);
              s.dispatchEvent(new Event('scroll', { bubbles: true }));
              break;
            }
          }
        }).catch(() => {});
        await sleep(800);
        found = await locateTarget();
      }
      if (!found || !found.foundId) {
        throw new Error('xchat_reaction_target_not_found');
      }

      // Fast path: clicking existing selected pill directly toggles/removes the reaction
      if (remove && found.directPill) {
        await page.mouse.click(found.directPill.x + found.directPill.w / 2, found.directPill.y + found.directPill.h / 2);
        await sleep(700);
        this.applyOptimisticDmReactionCache(cleanConv, rawMessageId, cleanEmoji, true);
        return { ok: true, encrypted: true, removed: true, emoji: cleanEmoji };
      }

      // Hover message so hover action rail (`message-reaction-button-${foundId}`) appears
      await page.mouse.move(found.rect.x + found.rect.w / 2, found.rect.y + found.rect.h / 2);
      await sleep(300);

      let reactBtnRect = null;
      for (let retry = 0; retry < 4; retry++) {
        reactBtnRect = await page.evaluate((fid) => {
          const scopes = [document.body];
          for (let i = 0; i < scopes.length && i < 24; i++) {
            for (const el of scopes[i].querySelectorAll('*')) if (el.shadowRoot) scopes.push(el.shadowRoot);
          }
          for (const sc of scopes) {
            const btn = sc.querySelector(`[data-testid="message-reaction-button-${fid}"]`);
            if (btn) {
              const r = btn.getBoundingClientRect();
              if (r.width > 4 && r.height > 4) return { x: r.x, y: r.y, w: r.width, h: r.height };
            }
          }
          return null;
        }, found.foundId).catch(() => null);
        if (reactBtnRect) break;
        await page.mouse.move(found.rect.x + Math.min(40, found.rect.w / 3), found.rect.y + found.rect.h / 2);
        await sleep(250);
      }
      if (!reactBtnRect) {
        throw new Error('xchat_reaction_button_not_found');
      }

      await page.mouse.click(reactBtnRect.x + reactBtnRect.w / 2, reactBtnRect.y + reactBtnRect.h / 2);
      await sleep(400);

      const pickEmojiInPopover = async () => {
        return await page.evaluate(({ wantedNorm, wantRemove }) => {
          const normEm = (s) => String(s || '').trim().replace(/[\uFE0E\uFE0F]/g, '');
          const scopes = [document.body];
          for (let i = 0; i < scopes.length && i < 24; i++) {
            for (const el of scopes[i].querySelectorAll('*')) if (el.shadowRoot) scopes.push(el.shadowRoot);
          }
          let moreBtn = null;
          for (const sc of scopes) {
            for (const btn of sc.querySelectorAll('button')) {
              if (btn.closest && btn.closest('[data-testid="dm-message-list"]')) continue;
              const r = btn.getBoundingClientRect();
              if (r.width <= 4 || r.height <= 4) continue;
              const al = btn.getAttribute('aria-label') || '';
              if (/more\s+reactions|更多回应|更多表情|更多/i.test(al)) {
                moreBtn = { x: r.x, y: r.y, w: r.width, h: r.height };
              }
              const img = btn.querySelector('img[alt]');
              const imgAlt = img ? (img.getAttribute('alt') || '') : '';
              const txt = (btn.innerText || btn.textContent || '').trim();
              if (normEm(al) === wantedNorm || normEm(imgAlt) === wantedNorm || (txt && txt.length <= 8 && normEm(txt) === wantedNorm)) {
                const hasPressedAttr = btn.hasAttribute('aria-pressed');
                const pressed = btn.getAttribute('aria-pressed') === 'true';
                const alreadyDesired = hasPressedAttr && (wantRemove ? !pressed : pressed);
                return { status: alreadyDesired ? 'already' : 'found', rect: { x: r.x, y: r.y, w: r.width, h: r.height } };
              }
            }
          }
          return { status: 'missing', moreBtn };
        }, { wantedNorm: normWanted, wantRemove: Boolean(remove) }).catch(() => ({ status: 'missing', moreBtn: null }));
      };

      let picked = await pickEmojiInPopover();
      if (picked.status === 'missing' && picked.moreBtn) {
        // Open full emoji picker panel (`sVe`) and find the requested emoji
        await page.mouse.click(picked.moreBtn.x + picked.moreBtn.w / 2, picked.moreBtn.y + picked.moreBtn.h / 2);
        await sleep(550);
        picked = await pickEmojiInPopover();
      }

      if (picked.status === 'found' && picked.rect) {
        await page.mouse.click(picked.rect.x + picked.rect.w / 2, picked.rect.y + picked.rect.h / 2);
        await sleep(700);
      } else if (picked.status !== 'already') {
        await page.keyboard.press('Escape').catch(() => {});
        throw new Error('xchat_reaction_emoji_not_found');
      } else {
        await page.keyboard.press('Escape').catch(() => {});
      }

      this.applyOptimisticDmReactionCache(cleanConv, rawMessageId, cleanEmoji, Boolean(remove));
      await this.persistContextCookies();
      return { ok: true, encrypted: true, removed: Boolean(remove), emoji: cleanEmoji };
    }, 30000);
  }

  async sendDmReaction({ conversationId, convId, messageId, emoji, remove = false } = {}) {
    const cleanConv = normalizeXChatConvMeta(conversationId || convId || '').id ||
      String(conversationId || convId || '').replace(/^c:/i, '').trim();
    const rawMsgId = String(messageId || '').trim();
    const cleanEmoji = String(emoji || '').trim();
    if (!cleanConv || !rawMsgId || !cleanEmoji) throw new Error('missing_reaction_params');

    const convMeta = this.store.getDmConversation(cleanConv);
    const isEncryptedConv = Boolean(convMeta && (convMeta.encrypted || String(convMeta.path || '').includes('/i/chat/')));
    const isPureNumericRestId = /^\d{10,24}$/.test(rawMsgId);

    // Route XChat E2EE messages (`m:<uuid>`, UUID, or encrypted conversation) through unlocked XChat session!
    if (!isPureNumericRestId) {
      if (!this.isXChatUnlocked()) throw new Error('xchat_locked');
      return await this.sendEncryptedXChatReaction(cleanConv, rawMsgId, cleanEmoji, Boolean(remove));
    }

    const headers = this.buildHttpHeaders(`${X_ORIGIN}/messages/${encodeURIComponent(cleanConv)}`);
    if (!headers) throw new Error('no_session_cookies');

    const endpoint = remove
      ? `${X_ORIGIN}/i/api/1.1/dm/reaction/delete.json`
      : `${X_ORIGIN}/i/api/1.1/dm/reaction/new.json`;
    // X v1.1 DM reaction API REQUIRES query/form-urlencoded params (JSON body returns HTTP 400 code 38!)
    const qs = new URLSearchParams({
      conversation_id: cleanConv,
      dm_id: rawMsgId,
      reaction_key: 'emoji',
      emoji_reaction: cleanEmoji,
    });
    const resp = await fetch(`${endpoint}?${qs.toString()}`, {
      method: 'POST',
      headers: { ...headers, 'Content-Type': 'application/x-www-form-urlencoded' },
      body: qs.toString(),
      signal: AbortSignal.timeout(10000),
    });
    const text = await resp.text().catch(() => '');
    if (!resp.ok) {
      if ((isEncryptedConv || resp.status === 400 || resp.status === 404) && this.isXChatUnlocked()) {
        return await this.sendEncryptedXChatReaction(cleanConv, rawMsgId, cleanEmoji, Boolean(remove));
      }
      throw new Error(`dm_reaction_http_${resp.status}:${text.slice(0, 120)}`);
    }
    this.applyOptimisticDmReactionCache(cleanConv, rawMsgId, cleanEmoji, Boolean(remove));
    return { ok: true, removed: Boolean(remove), emoji: cleanEmoji };
  }

  // ── Bookmarks (Pure HTTP GraphQL) ────────────────────────────────────
  async fetchBookmarks({ cursor = '', limit = 40, translateLang = '' } = {}) {
    const cleanLimit = Math.max(1, Math.min(100, Number(limit) || 40));
    const vars = { count: cleanLimit };
    if (cursor) vars.cursor = String(cursor);
    const direct = await this.callGraphqlDirect('Bookmarks', vars, {
      referer: `${X_ORIGIN}/i/bookmarks`,
    });
    if (direct) {
      const batch = this.norm.GraphQLNormalizer.parseTimelineGraphQL('Bookmarks', direct.body);
      if (batch) {
        const posts = batch.posts || [];
        this.enrichPostsWithTranslation(posts, translateLang, true);
        return {
          posts,
          bottomCursor: batch.bottomCursor || '',
          fastPath: true,
        };
      }
    }
    return { posts: [], bottomCursor: '', fastPath: false };
  }

  // ── Media Upload (Pure HTTP chunked INIT/APPEND/FINALIZE/STATUS -> media_id) ──
  async uploadMedia({ dataBase64 = '', mimeType = 'image/jpeg', mediaCategory = '' } = {}) {
    const headers = this.buildHttpHeaders(`${X_ORIGIN}/compose/post`);
    if (!headers) throw new Error('no_session_cookies');
    const rawB64 = String(dataBase64 || '').replace(/^data:[^;]+;base64,/i, '').trim();
    if (!rawB64) throw new Error('missing_media_data');
    const buf = Buffer.from(rawB64, 'base64');
    if (buf.length === 0) throw new Error('empty_media_data');
    if (buf.length > 25 * 1024 * 1024) throw new Error('media_too_large');

    const cleanMime = String(mimeType || 'image/jpeg').trim().toLowerCase();
    const category = String(mediaCategory || '').trim() ||
      (cleanMime === 'image/gif' ? 'tweet_gif' : (cleanMime.startsWith('video/') ? 'tweet_video' : 'tweet_image'));
    const uploadEndpoint = 'https://upload.x.com/i/media/upload.json';

    // 1. INIT
    const initParams = new URLSearchParams();
    initParams.set('command', 'INIT');
    initParams.set('total_bytes', String(buf.length));
    initParams.set('media_type', cleanMime);
    initParams.set('media_category', category);
    const initResp = await fetch(uploadEndpoint, {
      method: 'POST',
      headers: { ...headers, 'Content-Type': 'application/x-www-form-urlencoded' },
      body: initParams.toString(),
      signal: AbortSignal.timeout(20000),
    });
    const initTxt = await initResp.text().catch(() => '');
    if (!initResp.ok) {
      throw new Error(`media_init_http_${initResp.status}:${initTxt.slice(0, 120)}`);
    }
    let initJson = null;
    try { initJson = JSON.parse(initTxt); } catch {}
    const mediaId = String(initJson?.media_id_string || initJson?.media_id || '').trim();
    if (!mediaId) throw new Error('media_init_no_id');

    // 2. APPEND (2 MB chunks)
    const chunkSize = 2 * 1024 * 1024;
    let segIdx = 0;
    for (let offset = 0; offset < buf.length; offset += chunkSize) {
      const slice = buf.subarray(offset, Math.min(buf.length, offset + chunkSize));
      const form = new FormData();
      form.append('media', new Blob([slice], { type: cleanMime }), 'upload.bin');
      const appendUrl = `${uploadEndpoint}?command=APPEND&media_id=${encodeURIComponent(mediaId)}&segment_index=${segIdx}`;
      const appendResp = await fetch(appendUrl, {
        method: 'POST',
        headers,
        body: form,
        signal: AbortSignal.timeout(30000),
      });
      if (!appendResp.ok) {
        const errTxt = await appendResp.text().catch(() => '');
        throw new Error(`media_append_http_${appendResp.status}:${errTxt.slice(0, 120)}`);
      }
      segIdx++;
    }

    // 3. FINALIZE
    const finParams = new URLSearchParams();
    finParams.set('command', 'FINALIZE');
    finParams.set('media_id', mediaId);
    const finResp = await fetch(uploadEndpoint, {
      method: 'POST',
      headers: { ...headers, 'Content-Type': 'application/x-www-form-urlencoded' },
      body: finParams.toString(),
      signal: AbortSignal.timeout(25000),
    });
    const finTxt = await finResp.text().catch(() => '');
    if (!finResp.ok) {
      throw new Error(`media_finalize_http_${finResp.status}:${finTxt.slice(0, 120)}`);
    }
    let finJson = null;
    try { finJson = JSON.parse(finTxt); } catch {}

    // 4. STATUS poll for async video/GIF transcoding
    let proc = finJson?.processing_info;
    for (let attempt = 0; proc && (proc.state === 'pending' || proc.state === 'in_progress') && attempt < 25; attempt++) {
      const waitSec = Math.max(1, Math.min(5, Number(proc.check_after_secs) || 2));
      await sleep(waitSec * 1000);
      const stResp = await fetch(`${uploadEndpoint}?command=STATUS&media_id=${encodeURIComponent(mediaId)}`, {
        method: 'GET',
        headers,
        signal: AbortSignal.timeout(15000),
      });
      if (!stResp.ok) break;
      const stJson = await stResp.json().catch(() => null);
      proc = stJson?.processing_info;
      if (proc && proc.state === 'failed') {
        throw new Error(`media_processing_failed:${proc.error?.message || 'unknown'}`);
      }
    }

    return { ok: true, mediaId, mimeType: cleanMime, mediaCategory: category, bytes: buf.length };
  }

  // ── Full Cloud Interactions (Pure HTTP First -> SQLite Sync -> Firefox Fallback) ──
  async performAction(action, payload = {}) {
    const cleanAction = String(action || '').trim().toLowerCase();
    const tweetId = String(payload.tweetId || '').replace(/[^0-9]/g, '');
    const cleanHandle = String(payload.handle || '').replace(/^@/, '').trim();

    // 1. Relationship mutations via X REST v1.1 (zero queryId needed!)
    const relationSpecs = {
      follow: { path: '/i/api/1.1/friendships/create.json', patch: { isFollowing: true }, prune: false },
      unfollow: { path: '/i/api/1.1/friendships/destroy.json', patch: { isFollowing: false }, prune: false },
      mute: { path: '/i/api/1.1/mutes/users/create.json', patch: { isMuting: true }, prune: true },
      unmute: { path: '/i/api/1.1/mutes/users/destroy.json', patch: { isMuting: false }, prune: false },
      block: { path: '/i/api/1.1/blocks/create.json', patch: { isBlocking: true, isFollowing: false }, prune: true },
      unblock: { path: '/i/api/1.1/blocks/destroy.json', patch: { isBlocking: false }, prune: false },
    };
    if (relationSpecs[cleanAction]) {
      const spec = relationSpecs[cleanAction];
      const headers = this.buildHttpHeaders(cleanHandle ? `${X_ORIGIN}/${encodeURIComponent(cleanHandle)}` : `${X_ORIGIN}/home`);
      if (!headers) throw new Error('no_session_cookies');
      let uid = String(payload.userId || '').replace(/[^0-9]/g, '');
      if (!uid && cleanHandle) {
        uid = await this.resolveUserIdForHandle(cleanHandle);
      }
      if (!uid) throw new Error('missing_user_id');

      const form = new URLSearchParams();
      form.set('user_id', uid);
      form.set('skip_status', '1');
      form.set('include_profile_interstitial_type', '1');
      const resp = await fetch(`${X_ORIGIN}${spec.path}`, {
        method: 'POST',
        headers: { ...headers, 'Content-Type': 'application/x-www-form-urlencoded' },
        body: form.toString(),
        signal: AbortSignal.timeout(12000),
      });
      const bodyTxt = await resp.text().catch(() => '');
      if (!resp.ok) {
        console.warn(`[qwitter-bridge] relation ${cleanAction} uid=${uid} HTTP ${resp.status}: ${bodyTxt.slice(0, 160)}`);
        return { ok: false, userId: uid, handle: cleanHandle, detail: `http_${resp.status}` };
      }
      if (cleanHandle) {
        this.store.patchProfileRelationship(cleanHandle, spec.patch);
        if (spec.prune) {
          this.store.pruneCachedPostsByHandle(cleanHandle);
        }
      }
      return {
        ok: true,
        userId: uid,
        handle: cleanHandle,
        detail: 'done',
        confirmedByApi: true,
        fastPath: true,
      };
    }

    // 2. Delete Tweet (Pure HTTP GraphQL -> REST v1.1 destroy fallback)
    if (cleanAction === 'delete') {
      if (!tweetId) throw new Error('missing_tweet_id');
      const referer = `${X_ORIGIN}/i/web/status/${tweetId}`;
      const direct = await this.callGraphqlDirect('DeleteTweet', { tweetId }, { preferPost: true, referer, timeoutMs: 12000 });
      if (direct) {
        const res = inspectGraphqlMutationResponse(direct.body, 'delete');
        if (res.ok) {
          this.store.deleteCachedPostById(tweetId);
          return { ok: true, tweetId, detail: res.already ? 'already' : 'done', confirmedByApi: true, fastPath: true };
        }
      }
      const headers = this.buildHttpHeaders(referer);
      if (headers) {
        const restResp = await fetch(`${X_ORIGIN}/i/api/1.1/statuses/destroy/${encodeURIComponent(tweetId)}.json`, {
          method: 'POST',
          headers: { ...headers, 'Content-Type': 'application/x-www-form-urlencoded' },
          body: `id=${encodeURIComponent(tweetId)}`,
          signal: AbortSignal.timeout(12000),
        }).catch(() => null);
        if (restResp && (restResp.ok || restResp.status === 404)) {
          this.store.deleteCachedPostById(tweetId);
          return { ok: true, tweetId, detail: 'done', confirmedByApi: true, fastPath: true };
        }
      }
      return { ok: false, tweetId, detail: 'delete_failed', confirmedByApi: false };
    }

    // 3. Tweet Engagement (Like / Retweet / Bookmark): Pure HTTP GraphQL first (~250ms!), Firefox status-page fallback!
    const interactMap = {
      like: { kind: 'like', desired: true, op: 'FavoriteTweet', cachePatch: { liked: true } },
      unlike: { kind: 'like', desired: false, op: 'UnfavoriteTweet', cachePatch: { liked: false } },
      retweet: { kind: 'repost', desired: true, op: 'CreateRetweet', cachePatch: { reposted: true } },
      unretweet: { kind: 'repost', desired: false, op: 'DeleteRetweet', cachePatch: { reposted: false } },
      bookmark: { kind: 'bookmark', desired: true, op: 'CreateBookmark', cachePatch: { bookmarked: true } },
      unbookmark: { kind: 'bookmark', desired: false, op: 'DeleteBookmark', cachePatch: { bookmarked: false } },
    };
    if (interactMap[cleanAction]) {
      if (!tweetId) throw new Error('missing_tweet_id');
      const spec = interactMap[cleanAction];
      const referer = `${X_ORIGIN}/i/web/status/${tweetId}`;
      const direct = await this.callGraphqlDirect(spec.op, { tweetId }, { preferPost: true, referer, timeoutMs: 12000 });
      if (direct) {
        const res = inspectGraphqlMutationResponse(direct.body, cleanAction);
        if (res.ok) {
          this.store.updateCachedPostMutation(tweetId, spec.cachePatch);
          if (cleanAction === 'like' || cleanAction === 'unlike') {
            const ownHandle = this.store.getSessionMeta().handle || '';
            if (ownHandle) this.store.clearProfileTabCache(ownHandle, 5);
          }
          return {
            ok: true,
            tweetId,
            detail: res.already ? 'already' : 'confirmed',
            confirmedByApi: true,
            fastPath: true,
          };
        }
        console.warn(`[qwitter-bridge] direct action ${cleanAction} id=${tweetId} gql error: ${res.error}`);
      }

      // Fallback: Firefox navigates directly to the tweet's status page so the tweet is guaranteed in DOM!
      return this.withLock(`action:${cleanAction}:${tweetId}`, async () => {
        const page = await this.ensureSignedInSession();
        await this.ensureSpaReady(page);
        if (!page.url().includes(`/status/${tweetId}`)) {
          await this.spaNavigate(page, `/i/web/status/${tweetId}`);
          await page.locator('article').first().waitFor({ timeout: 8000 }).catch(() => {});
          await sleep(400);
        }
        const opWait = this.waitForApi((ev) => ev.op === spec.op, 8000, 1);
        const status = await page.evaluate(({ id, kind, desired }) => {
          if (window.__qyxV2 && typeof window.__qyxV2.interactAsync === 'function') {
            return window.__qyxV2.interactAsync('bridge-' + Date.now(), id, kind, desired);
          }
          return 'hook_missing';
        }, { id: tweetId, kind: spec.kind, desired: spec.desired });
        const events = status === 'confirmed' ? [] : await opWait;
        await this.persistContextCookies();
        const ok = status === 'confirmed' || status === 'clicked' || events.length > 0;
        if (ok) {
          this.store.updateCachedPostMutation(tweetId, spec.cachePatch);
          if (cleanAction === 'like' || cleanAction === 'unlike') {
            const ownHandle = this.store.getSessionMeta().handle || '';
            if (ownHandle) this.store.clearProfileTabCache(ownHandle, 5);
          }
        }
        return {
          ok,
          tweetId,
          detail: status,
          confirmedByApi: events.length > 0,
          fastPath: false,
        };
      });
    }

    // 4. Tweet / Reply / Quote (Pure HTTP CreateTweet with mediaIds + quoteUrl -> Firefox fallback for text-only)
    if (cleanAction === 'tweet' || cleanAction === 'reply' || cleanAction === 'quote') {
      const text = String(payload.text || '').trim();
      const mediaIds = Array.isArray(payload.mediaIds)
        ? payload.mediaIds.map((id) => String(id || '').replace(/[^0-9]/g, '')).filter(Boolean).slice(0, 4)
        : [];
      const quoteUrl = String(payload.quoteUrl || '').trim();
      if (!text && mediaIds.length === 0) throw new Error('empty_tweet_text');
      if (cleanAction === 'reply' && !tweetId) throw new Error('missing_tweet_id');

      const vars = {
        tweet_text: text,
        isEdit: false,
      };
      if (cleanAction === 'reply' && tweetId) {
        vars.reply = {
          in_reply_to_tweet_id: tweetId,
          exclude_reply_user_ids: [],
        };
      }
      if (mediaIds.length > 0) {
        vars.media = {
          media_entities: mediaIds.map((id) => ({ media_id: id, tagged_users: [] })),
          possibly_sensitive: false,
        };
      }
      if (quoteUrl) {
        vars.attachment_url = quoteUrl;
      }

      const referer = cleanAction === 'reply' && tweetId
        ? `${X_ORIGIN}/i/web/status/${tweetId}`
        : `${X_ORIGIN}/compose/post`;
      const direct = await this.callGraphqlDirect('CreateTweet', vars, {
        preferPost: true,
        referer,
        timeoutMs: 18000,
      });
      if (direct) {
        const res = inspectGraphqlMutationResponse(direct.body, cleanAction);
        if (res.ok) {
          if (cleanAction === 'reply' && tweetId) {
            this.store.invalidateThread(tweetId);
          }
          return {
            ok: true,
            tweetId: res.tweetId || '',
            detail: 'confirmed',
            confirmedByApi: true,
            fastPath: true,
          };
        }
        console.warn(`[qwitter-bridge] direct CreateTweet failed: ${res.error}`);
        if (mediaIds.length > 0) {
          return { ok: false, tweetId: '', detail: res.error || 'create_tweet_failed', confirmedByApi: false };
        }
      } else if (mediaIds.length > 0) {
        return { ok: false, tweetId: '', detail: 'create_tweet_http_failed', confirmedByApi: false };
      }

      // Firefox DOM fallback for text-only posts/replies (also captures fresh CreateTweet queryId!)
      return this.withLock(`action:${cleanAction}`, async () => {
        const page = await this.ensureSignedInSession();
        const targetUrl = cleanAction === 'reply' && tweetId
          ? `${X_ORIGIN}/i/web/status/${tweetId}`
          : `${X_ORIGIN}/compose/post`;
        await page.goto(targetUrl, { waitUntil: 'domcontentloaded', timeout: 20000 });
        const box = page.locator('[data-testid="tweetTextarea_0"]').first();
        await box.waitFor({ state: 'visible', timeout: 12000 });
        await box.click();
        await page.keyboard.insertText(quoteUrl ? `${text}\n${quoteUrl}` : text);
        const createWait = this.waitForApi((ev) => ev.op === 'CreateTweet', 12000, 1);
        const submitBtn = page.locator('[data-testid="tweetButton"], [data-testid="tweetButtonInline"]').first();
        await submitBtn.waitFor({ state: 'visible', timeout: 8000 });
        await submitBtn.click();
        const events = await createWait;
        await this.persistContextCookies();
        let createdId = '';
        for (const ev of events) {
          const cid = extractCreatedTweetId(ev.body);
          if (cid) createdId = cid;
        }
        if (events.length > 0 && cleanAction === 'reply' && tweetId) {
          this.store.invalidateThread(tweetId);
        }
        return {
          ok: events.length > 0,
          tweetId: createdId,
          detail: events.length > 0 ? 'confirmed' : 'firefox_timeout',
          confirmedByApi: events.length > 0,
          fastPath: false,
        };
      });
    }

    throw new Error(`unsupported_action:${action}`);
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
    const pushCfg = this.sharedStore.getPushConfig();
    if (!meta.signedIn || !pushCfg.enabled) return;
    const intervalMs = Math.max(30, Number(pushCfg.pollIntervalSec) || this.pushPollIntervalSec) * 1000;
    if (Date.now() - this.lastPushPollAt < intervalMs) return;
    this.lastPushPollAt = Date.now();
    await this.fetchNotifications(0, { refresh: true, dispatchPushes: true }).catch(() => {});
    if (pushCfg.notifyDms) {
      await this.fetchDmInbox({ refresh: true, dispatchPushes: true }).catch(() => {});
    }
  }

  async runMemoryWatchdog(opts = {}) {
    this.store.enforceStorageBudget();
    const hasBrowser = Boolean(this.browser || this.context);
    if (this.busy || this.cloudLogin || !hasBrowser) return { action: 'none' };

    const nowMs = typeof opts.nowMs === 'number' ? opts.nowMs : Date.now();
    const readMem = typeof opts.memReader === 'function' ? opts.memReader : () => readProcessTreeMemoryMb();

    // 1. Auto-sleep idle Firefox after browserIdleSleepMs (default 5 min) so pure-HTTP idle RAM stays low.
    if (
      this.browserIdleSleepMs > 0 &&
      this.lastBrowserUseAt > 0 &&
      nowMs - this.lastBrowserUseAt >= this.browserIdleSleepMs
    ) {
      let slept = false;
      await this.withLock('watchdogIdleSleep', async () => {
        if (!this.browser && !this.context) return;
        const checkNow = typeof opts.nowMs === 'number' ? opts.nowMs : Date.now();
        if (this.lastBrowserUseAt > 0 && checkNow - this.lastBrowserUseAt < this.browserIdleSleepMs) return;
        const idleSec = Math.round((checkNow - this.lastBrowserUseAt) / 1000);
        await this.closeBrowser();
        this.browserIdleSleeps++;
        slept = true;
        console.log(
          `[qwitter-bridge] idle sleep closed Firefox (account=${this.accountId}, idle=${idleSec}s, sleeps=${this.browserIdleSleeps})`
        );
      }).catch(() => {});
      if (slept) return { action: 'idle_sleep' };
    }

    // 2. Hard process-tree PSS/RSS guard across Node + Playwright + all Firefox child processes.
    const mem = readMem();
    const browserMb = Number(mem?.browserMb ?? 0);
    const totalMb = Number(mem?.totalMb ?? 0);
    const exceedsBrowserCap = browserMb > this.maxBrowserRssMb;
    const exceedsTotalCap = browserMb === 0 && totalMb > this.maxBrowserRssMb + 300;
    if (exceedsBrowserCap || exceedsTotalCap || totalMb > this.maxBrowserRssMb + 450) {
      let restarted = false;
      await this.withLock('watchdogRestart', async () => {
        if (!this.browser && !this.context) return;
        await this.closeBrowser();
        this.browserRestarts++;
        restarted = true;
        console.log(
          `[qwitter-bridge] memory watchdog recycled Firefox (account=${this.accountId}, browserMb=${browserMb}, totalMb=${totalMb}, cap=${this.maxBrowserRssMb}, restarts=${this.browserRestarts})`
        );
      }).catch(() => {});
      if (restarted) return { action: 'rss_restart', mem };
    }

    return { action: 'none', mem };
  }

  getStatus() {
    const meta = this.store.getSessionMeta();
    const pushCfg = this.sharedStore.getPushConfig();
    const qidTokens = this.sharedStore.getQidPushTokens();
    const ownHandle = meta.handle || '';
    const appSecretConfigured = Boolean(String(process.env.QPUSH_APP_SECRET || '').trim());
    const qidReady = Boolean(
      (appSecretConfigured && (pushCfg.qidSub || qidTokens.sub)) ||
      qidTokens.refreshToken ||
      (qidTokens.idToken && (qidTokens.expiresAtMs === 0 || qidTokens.expiresAtMs > Date.now()))
    );
    const gqlCount = Object.keys(this.store.getGraphqlEndpoints()).length;
    const mem = readProcessTreeMemoryMb();
    const browserRunning = Boolean((this.browser || this.context) && this.page && !this.page.isClosed());
    const browserIdleSec =
      browserRunning && this.lastBrowserUseAt > 0
        ? Math.max(0, Math.floor((Date.now() - this.lastBrowserUseAt) / 1000))
        : 0;
    return {
      ok: true,
      service: 'qwitter-bridge',
      version: '1.6.7',
      accountId: this.accountId,
      domain: String(process.env.BRIDGE_DOMAIN || '').trim(),
      httpsConfigured: Boolean(String(process.env.BRIDGE_DOMAIN || '').trim()),
      uptimeSec: Math.floor((Date.now() - this.startedAt) / 1000),
      nodeRssMb: mem.totalMb,
      selfRssMb: mem.nodeMb,
      browserRssMb: mem.browserMb,
      processCount: mem.processCount,
      dbSizeMb: Number((this.store.getDbSizeBytes() / (1024 * 1024)).toFixed(2)),
      gqlEndpointsCached: gqlCount,
      browserRunning,
      browserRestarts: this.browserRestarts,
      browserIdleSleeps: this.browserIdleSleeps,
      browserIdleSleepSec: Math.round(this.browserIdleSleepMs / 1000),
      browserIdleSec,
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
        recentLogs: this.sharedStore.getRecentPushLogs(10),
      },
      lastError: this.lastError,
    };
  }
}
