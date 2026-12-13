/**
 * Pure DM / XChat E2EE conversation & message sanitization helpers.
 * Zero Playwright/DOM dependencies so both BridgeStore and XBridgeEngine
 * (plus unit tests) share identical rules.
 */

const REAL_AVATAR_RE = /^https:\/\/pbs\.twimg\.com\/(?:profile_images|dm_group_img|dm_group_avatar)\//i;
const DEFAULT_AVATAR_RE = /default_profile_images\//i;

const BOGUS_TITLE_RE =
  /^(?:成员|成員|members?|participants?|私信对话|加密私信|私信|chat|direct\s*messages?|messages?|请求|請求|requests?|搜索|搜尋|search|正在加载.*|加载中.*|loading.*)$/i;

const PLACEHOLDER_MSG_RE =
  /^(?:正在加载私信|正在加载消息|正在加载|加载中|正在解密|解密中|loading(?:\s+messages)?|decrypting(?:\s+messages)?)[.。…]*$/i;

const STATUS_ONLY_MSG_RE =
  /^(?:已发送|已發送|已送达|已送達|已读|已讀|已查看|已阅|已閱|未读|未讀|发送中|發送中|发送失败|發送失敗|sent|seen|delivered|read|sending|failed)(?:\s*·?\s*(?:(?:上午|下午|凌晨|中午)?\s*\d{1,2}[:：]\d{2}(?:\s*[ap]\.?m\.?)?))?$/i;

const SYSTEM_BANNER_RE =
  /^(?:此对话已(?:开启)?端到端加密|消息已端到端加密|端到端加密|end-to-end encrypted|messages?\s+(?:in this chat\s+)?are\s+end-to-end\s+encrypted|encrypted messages?\s+are\s+protected|you can now chat|开始聊天|开始加密对话|成员|成員)$/i;

const DATE_ONLY_RE =
  /^(?:今天|昨天|前天|today|yesterday|星期[一二三四五六日天]|周[一二三四五六日天]|(?:Mon|Tue|Wed|Thu|Fri|Sat|Sun)(?:day)?|\d{4}\s*年\s*\d{1,2}\s*月\s*\d{1,2}\s*[日号號]|\d{1,2}\s*月\s*\d{1,2}\s*[日号號]|\d{4}[./-]\d{1,2}[./-]\d{1,2}|\d{1,2}[./-]\d{1,2}|(?:Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)[a-z]*\s+\d{1,2}(?:,\s*\d{4})?)$/i;

const RELATIVE_TIME_TOKEN_RE =
  /^(?:刚刚|剛剛|刚才|just\s*now|now|昨天|前天|yesterday|\d+\s*(?:秒|分钟|分鐘|小时|小時|天|日|周|週|星期|个月|個月|月|年)(?:前)?|\d+\s*(?:s|sec|secs|m|min|mins|h|hr|hrs|hour|hours|d|day|days|w|wk|wks|week|weeks|mo|mos|month|months|y|yr|yrs|year|years))$/i;

const MONTH_MAP = {
  jan: 0, january: 0,
  feb: 1, february: 1,
  mar: 2, march: 2,
  apr: 3, april: 3,
  may: 4,
  jun: 5, june: 5,
  jul: 6, july: 6,
  aug: 7, august: 7,
  sep: 8, sept: 8, september: 8,
  oct: 9, october: 9,
  nov: 10, november: 10,
  dec: 11, december: 11,
};

export function isDefaultAvatarUrl(url) {
  const s = String(url || '').trim();
  return !s || DEFAULT_AVATAR_RE.test(s);
}

export function isRealAvatarUrl(url) {
  const s = String(url || '').trim();
  return Boolean(s && REAL_AVATAR_RE.test(s) && !DEFAULT_AVATAR_RE.test(s));
}

export function upgradeAvatarUrl(url) {
  const s = String(url || '').trim();
  if (!s) return '';
  if (s.startsWith('https://pbs.twimg.com/')) {
    return s.replace('_normal.', '_bigger.');
  }
  return s;
}

/**
 * Picks the highest-quality avatar from candidate URLs:
 * ALWAYS prefers a real `pbs.twimg.com/(profile_images|dm_group_img|dm_group_avatar)`
 * URL over `abs.twimg.com/sticky/default_profile_images/...` or empty string.
 */
export function pickBestAvatar(...candidates) {
  let fallback = '';
  for (const raw of candidates) {
    const s = String(raw || '').trim();
    if (!s) continue;
    if (isRealAvatarUrl(s)) return upgradeAvatarUrl(s);
    if (!fallback) fallback = s;
  }
  return fallback;
}

export function isBogusDmTitle(title) {
  const s = String(title || '').trim();
  return !s || BOGUS_TITLE_RE.test(s);
}

/**
 * Validates that a canonical DM conversation ID is a genuine X 1:1 pair (`uidA-uidB`)
 * or numeric group ID (`10-24 digits`), rejecting synthetic FNV hash rows (e.g. `1n3fwuo`).
 */
export function isValidDmConvId(convId) {
  const s = String(convId || '').replace(/^c:/i, '').trim();
  return /^\d{1,24}-\d{1,24}$/.test(s) || /^\d{10,24}$/.test(s);
}

/**
 * Strips Unicode emoji variation selectors (U+FE0F / U+FE0E) so "❤️" and "❤" match reliably.
 */
export function normalizeEmojiForCompare(emoji) {
  return String(emoji || '').trim().replace(/[\uFE0E\uFE0F]/g, '');
}

/**
 * Extracts a genuine XChat DOM message ID (UUID or 6-24 digit ID) from `m:<id>` or raw `<id>`.
 * Returns empty string for synthetic FNV hashes like `m:9y5v3m`.
 */
export function extractXChatMessageUuid(rawId) {
  const s = String(rawId || '').replace(/^m:/i, '').trim();
  if (/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(s)) return s;
  if (/^\d{6,24}$/.test(s)) return s;
  return '';
}

/**
 * Canonicalizes XChat / REST DM conversation identifiers and paths.
 * Crucially maps XChat group IDs (`g1718466190383956134` / `g:1718...`) to the same
 * canonical numeric group ID (`1718466190383956134`) used by REST DM while preserving
 * the XChat route path `/i/chat/g1718466190383956134`.
 */
export function normalizeXChatConvMeta(rawId, rawPath = '') {
  const pathStr = String(rawPath || '').trim();
  const pathMatch = /\/(?:messages|i\/chat)\/(?:(?:c|group|dm)\/)?([^/?#]+)/i.exec(pathStr);
  const rawToken = (pathMatch && pathMatch[1])
    ? pathMatch[1].trim()
    : String(rawId || '').replace(/^c:/i, '').trim();

  if (!rawToken) {
    return { id: '', isGroup: false, xchatPath: '', rawIdWasPrefixedGroup: false };
  }

  const grpPrefixed = /^g:?(\d{10,24})$/i.exec(rawToken);
  if (grpPrefixed) {
    const digits = grpPrefixed[1];
    return {
      id: digits,
      isGroup: true,
      xchatPath: `/i/chat/g${digits}`,
      rawIdWasPrefixedGroup: true,
    };
  }

  const oneToOne = /^(\d{1,24})[-:](\d{1,24})$/.exec(rawToken);
  if (oneToOne) {
    const id = `${oneToOne[1]}-${oneToOne[2]}`;
    return {
      id,
      isGroup: false,
      xchatPath: `/i/chat/${id}`,
      rawIdWasPrefixedGroup: false,
    };
  }

  if (/^\d{10,24}$/.test(rawToken)) {
    const hasGPrefixInPath = /\/i\/chat\/g\d{10,24}(?:\/|$)/i.test(pathStr);
    return {
      id: rawToken,
      isGroup: true,
      xchatPath: hasGPrefixInPath ? `/i/chat/g${rawToken}` : `/i/chat/g${rawToken}`,
      rawIdWasPrefixedGroup: false,
    };
  }

  return {
    id: rawToken,
    isGroup: /^g:/i.test(rawToken),
    xchatPath: `/i/chat/${rawToken}`,
    rawIdWasPrefixedGroup: false,
  };
}

/**
 * Extracts the counterparty's numeric userId from a 1:1 conversation ID (`uidA-uidB`).
 * Returns empty string for group chats.
 */
export function extractPeerUserId(convId, ownUserId = '') {
  const clean = String(convId || '').replace(/^c:/i, '').trim();
  const m = /^(\d{1,24})[-:](\d{1,24})$/.exec(clean);
  if (!m) return '';
  const own = String(ownUserId || '').trim();
  if (own && m[1] === own) return m[2];
  if (own && m[2] === own) return m[1];
  return m[1];
}

/**
 * Splits concatenated XChat DOM titles such as:
 * - "AndyT2 天Thank you.  Appreciate the l"
 * - " One10 周你: 没那么多设备，好恶毒的苹果"
 * - "Nolan Reed33 周发送了一张照片"
 * - "小川56 周你: 对哈哈😂"
 * - "Parallels Support2025/11/14Hello..."
 * while avoiding false positives on clean handles/names like "User2025", "AndyT3ch", "Web3Dev".
 */
export function splitGarbledXChatTitle(rawTitle) {
  const raw = String(rawTitle || '').trim();
  if (!raw) return { name: '', time: '', snippet: '', wasGarbled: false };

  // Pattern 1: Chinese relative duration / keywords glued between name and snippet (or end).
  // XChat Chinese UI formats relative durations with a space ("2 天", "10 周", "5 分钟") or trailing "前".
  const zhRelRe =
    /^(.+?)(?:\s*[·•]\s*|\s*)((?:\d+\s+(?:秒|分钟|分鐘|小时|小時|天|周|週|星期|个月|個月|年)(?:前)?)|(?:\d+(?:秒|分钟|分鐘|小时|小時|天|周|週|星期|个月|個月|年)前)|(?:(?:\s|[·•])(?:刚刚|剛剛|刚才|昨天|前天)))(?:\s*[·•]\s*|\s*)(.*)$/u;
  const m1 = zhRelRe.exec(raw);
  if (m1) {
    const name = m1[1].trim();
    const time = m1[2].replace(/^[\s·•]+/, '').trim();
    const snippet = m1[3].trim();
    if (name && (snippet || /\s/.test(m1[2]))) {
      return { name, time, snippet, wasGarbled: true };
    }
  }

  // Pattern 2: Explicit calendar date (YYYY/M/D or M/D or M月D日) glued between name and snippet
  const dateRe =
    /^(.+?)(?:\s*[·•]\s*|\s*)(\d{4}\/\d{1,2}\/\d{1,2}|\d{1,2}\s*月\s*\d{1,2}\s*[日号號]|(?:[1-9]|1[0-2])\/(?:[1-9]|[12]\d|3[01]))(?:\s*[·•]\s*|\s*)(.+)$/u;
  const m2 = dateRe.exec(raw);
  if (m2) {
    const name = m2[1].trim();
    const time = m2[2].trim();
    const snippet = m2[3].trim();
    if (name && snippet) {
      return { name, time, snippet, wasGarbled: true };
    }
  }

  // Pattern 3: English relative duration ("2d", "10w", "3h", "5m") glued before snippet or after dot/space
  const enRelRe =
    /^(.+?)(?:\s*[·•]\s*|\s+)(\d+\s*(?:sec|secs|min|mins|hr|hrs|hour|hours|day|days|wk|wks|week|weeks|mo|mos|yr|yrs|[smhdwy]))(?:\s*[·•]\s*|\s+)(.+)$/i;
  const m3 = enRelRe.exec(raw);
  if (m3) {
    const name = m3[1].trim();
    const time = m3[2].trim();
    const snippet = m3[3].trim();
    if (name && snippet && (snippet.length >= 6 || /:|Sent|You|Photo|Video|GIF/i.test(snippet))) {
      return { name, time, snippet, wasGarbled: true };
    }
  }

  // Pattern 4: Clock time ("06:56", "下午3:20") glued between name and snippet
  const clockRe =
    /^(.+?)(?:\s*[·•]\s*|\s*)((?:上午|下午|凌晨|中午)?\s*\d{1,2}:\d{2}(?:\s*[ap]\.?m\.?)?)(?:\s*[·•]\s*|\s*)(.+)$/i;
  const m4 = clockRe.exec(raw);
  if (m4) {
    const name = m4[1].trim();
    const time = m4[2].trim();
    const snippet = m4[3].trim();
    if (name && snippet) {
      return { name, time, snippet, wasGarbled: true };
    }
  }

  return { name: raw, time: '', snippet: '', wasGarbled: false };
}

/**
 * Converts XChat relative or calendar time labels into realistic millisecond timestamps
 * so decrypted E2EE conversations sort chronologically alongside REST DM conversations.
 */
export function parseRelativeDmTimeToMs(timeStr, nowMs = Date.now()) {
  const s = String(timeStr || '').trim();
  if (!s) return 0;

  if (/^(?:刚刚|剛剛|刚才|just\s*now|now)$/i.test(s)) {
    return nowMs - 30 * 1000;
  }
  if (/^(?:昨天|yesterday)$/i.test(s)) {
    return nowMs - 24 * 3600 * 1000;
  }
  if (/^前天$/.test(s)) {
    return nowMs - 2 * 24 * 3600 * 1000;
  }

  const dur = /^(\d+)\s*(秒|分钟|分鐘|小时|小時|天|日|周|週|星期|个月|個月|月|年|s|sec|secs|m|min|mins|h|hr|hrs|hour|hours|d|day|days|w|wk|wks|week|weeks|mo|mos|month|months|y|yr|yrs|year|years)(?:前)?$/i.exec(s);
  if (dur) {
    const n = Number(dur[1]);
    const u = dur[2].toLowerCase();
    if (!Number.isFinite(n) || n < 0) return 0;
    if (u === '秒' || u === 's' || u === 'sec' || u === 'secs') return nowMs - n * 1000;
    if (u === '分钟' || u === '分鐘' || u === 'm' || u === 'min' || u === 'mins') return nowMs - n * 60 * 1000;
    if (u === '小时' || u === '小時' || u === 'h' || u === 'hr' || u === 'hrs' || u === 'hour' || u === 'hours') {
      return nowMs - n * 3600 * 1000;
    }
    if (u === '天' || u === '日' || u === 'd' || u === 'day' || u === 'days') return nowMs - n * 24 * 3600 * 1000;
    if (u === '周' || u === '週' || u === '星期' || u === 'w' || u === 'wk' || u === 'wks' || u === 'week' || u === 'weeks') {
      return nowMs - n * 7 * 24 * 3600 * 1000;
    }
    if (u === '个月' || u === '個月' || u === '月' || u === 'mo' || u === 'mos' || u === 'month' || u === 'months') {
      return nowMs - n * 30 * 24 * 3600 * 1000;
    }
    if (u === '年' || u === 'y' || u === 'yr' || u === 'yrs' || u === 'year' || u === 'years') {
      return nowMs - n * 365 * 24 * 3600 * 1000;
    }
  }

  // YYYY/M/D or YYYY-M-D or YYYY年M月D日
  const ymd = /^(\d{4})\s*[./\-年]\s*(\d{1,2})\s*[./\-月]\s*(\d{1,2})[日号號]?$/.exec(s);
  if (ymd) {
    const dt = new Date(Number(ymd[1]), Number(ymd[2]) - 1, Number(ymd[3]), 12, 0, 0);
    if (!Number.isNaN(dt.getTime())) return dt.getTime();
  }

  // M/D or M月D日 (same year, or previous year if in the future)
  const md = /^(\d{1,2})\s*(?:\/|月)\s*(\d{1,2})[日号號]?$/.exec(s);
  if (md) {
    const nowDate = new Date(nowMs);
    let dt = new Date(nowDate.getFullYear(), Number(md[1]) - 1, Number(md[2]), 12, 0, 0);
    if (dt.getTime() > nowMs + 24 * 3600 * 1000) {
      dt = new Date(nowDate.getFullYear() - 1, Number(md[1]) - 1, Number(md[2]), 12, 0, 0);
    }
    if (!Number.isNaN(dt.getTime())) return dt.getTime();
  }

  // English "Mar 28" / "Mar 28, 2025"
  const engDate = /^([A-Za-z]{3,9})\s+(\d{1,2})(?:,\s*(\d{4}))?$/.exec(s);
  if (engDate) {
    const mon = MONTH_MAP[engDate[1].toLowerCase()];
    if (mon !== undefined) {
      const nowDate = new Date(nowMs);
      const yr = engDate[3] ? Number(engDate[3]) : nowDate.getFullYear();
      let dt = new Date(yr, mon, Number(engDate[2]), 12, 0, 0);
      if (!engDate[3] && dt.getTime() > nowMs + 24 * 3600 * 1000) {
        dt = new Date(yr - 1, mon, Number(engDate[2]), 12, 0, 0);
      }
      if (!Number.isNaN(dt.getTime())) return dt.getTime();
    }
  }

  // Clock time today ("06:56", "下午 3:20", "3:20 PM")
  const clk = /^(?:(上午|下午|凌晨|中午)\s*)?(\d{1,2})[:：](\d{2})(?:\s*([ap])\.?m\.?)?$/i.exec(s);
  if (clk) {
    let hh = Number(clk[2]);
    const mm = Number(clk[3]);
    const zhMer = clk[1] || '';
    const enMer = (clk[4] || '').toLowerCase();
    if ((zhMer === '下午' || enMer === 'p') && hh < 12) hh += 12;
    if ((zhMer === '凌晨' || enMer === 'a') && hh === 12) hh = 0;
    const nowDate = new Date(nowMs);
    let dt = new Date(nowDate.getFullYear(), nowDate.getMonth(), nowDate.getDate(), hh, mm, 0);
    if (dt.getTime() > nowMs + 5 * 60 * 1000) {
      dt = new Date(dt.getTime() - 24 * 3600 * 1000);
    }
    if (!Number.isNaN(dt.getTime())) return dt.getTime();
  }

  return 0;
}

export function isRelativeTimeLabel(timeStr) {
  return RELATIVE_TIME_TOKEN_RE.test(String(timeStr || '').trim());
}

/**
 * Formats millisecond timestamp to match DirectMessageNormalizer.formatDmTime:
 * same day -> "HH:MM", same year -> "M/D", earlier year -> "YYYY/M/D".
 */
export function formatDmTimestampLabel(ms, nowMs = Date.now()) {
  if (!Number.isFinite(ms) || ms <= 0) return '';
  const d = new Date(ms);
  const now = new Date(nowMs);
  const sameDay = d.getFullYear() === now.getFullYear() &&
    d.getMonth() === now.getMonth() && d.getDate() === now.getDate();
  if (sameDay) {
    return String(d.getHours()).padStart(2, '0') + ':' + String(d.getMinutes()).padStart(2, '0');
  }
  if (d.getFullYear() === now.getFullYear()) {
    return `${d.getMonth() + 1}/${d.getDate()}`;
  }
  return `${d.getFullYear()}/${d.getMonth() + 1}/${d.getDate()}`;
}

export function isPlaceholderDmMessageText(text) {
  const s = String(text || '').trim();
  if (!s) return true;
  return PLACEHOLDER_MSG_RE.test(s) || STATUS_ONLY_MSG_RE.test(s) || SYSTEM_BANNER_RE.test(s) || DATE_ONLY_RE.test(s);
}

export function cleanDmMessageText(text) {
  const raw = String(text || '').trim();
  if (!raw) return '';
  const lines = raw.split(/\n+/).map((l) => l.trim()).filter(Boolean);
  while (lines.length > 0 && STATUS_ONLY_MSG_RE.test(lines[lines.length - 1])) {
    lines.pop();
  }
  return lines.join('\n').trim();
}

/**
 * Cleans verbose XChat accessibility timestamps like
 * "4月25日周六，时间 16:15" or "2026年4月25日 星期六，时间 16:15"
 * into concise DM timestamps matching REST DM style ("4/25 16:15", "2026/4/25 16:15", "06:56").
 */
export function normalizeXChatMessageTime(rawTime) {
  let s = String(rawTime || '').trim();
  if (!s) return '';
  // Collapse XChat Chinese accessibility noise: "周六，时间 " / "星期六，时间 " / "，时间 "
  s = s.replace(/\s*(?:星期|周|週)[一二三四五六日天]\s*/g, ' ');
  s = s.replace(/[，,]\s*(?:时间|時間)\s*/g, ' ');
  s = s.replace(/^\s*(?:今天|today)\s+/i, '');
  // Convert "2026年4月25日 16:15" -> "2026/4/25 16:15"
  s = s.replace(/^(\d{4})\s*年\s*(\d{1,2})\s*月\s*(\d{1,2})\s*[日号號]/, '$1/$2/$3');
  // Convert "4月25日 16:15" -> "4/25 16:15"
  s = s.replace(/^(\d{1,2})\s*月\s*(\d{1,2})\s*[日号號]/, '$1/$2');
  return s.replace(/\s{2,}/g, ' ').trim();
}

const TWITTER_SNOWFLAKE_EPOCH = 1288834974657n;

/**
 * Extracts exact millisecond creation timestamp from a base64-encoded XChat Thrift
 * event envelope (contains an unencrypted 18-20 digit Twitter/X Snowflake event ID).
 */
export function extractXChatEventTimestampMs(b64Str) {
  if (!b64Str || typeof b64Str !== 'string') return 0;
  try {
    const ascii = Buffer.from(b64Str, 'base64').toString('latin1');
    const m = ascii.match(/(\d{18,20})/);
    if (!m) return 0;
    const ms = Number((BigInt(m[1]) >> 22n) + TWITTER_SNOWFLAKE_EPOCH);
    if (ms > 1500000000000 && ms < 2200000000000) return ms;
  } catch {}
  return 0;
}

/**
 * Parses `GetInitialXChatPageQuery` / `GetInboxPageRequestQuery` JSON response into
 * authoritative conversation metadata (IDs, E2EE key flag, viewer-deleted flag,
 * exact Snowflake latest message timestamp, and pagination cursor).
 */
export function parseXChatInboxCatalogResponse(rawJsonOrObj) {
  let root = rawJsonOrObj;
  if (typeof rawJsonOrObj === 'string') {
    try {
      root = JSON.parse(rawJsonOrObj);
    } catch {
      return { items: [], nextCursor: null };
    }
  }
  const pageObj = root?.data?.get_initial_chat_page || root?.data?.get_inbox_page || null;
  if (!pageObj || !Array.isArray(pageObj.items)) {
    return { items: [], nextCursor: null };
  }
  const items = [];
  for (const it of pageObj.items) {
    if (!it || typeof it !== 'object') continue;
    const cd = it.conversation_detail || {};
    const rawCid = String(cd.conversation_id || '').trim();
    if (!rawCid) continue;
    const meta = normalizeXChatConvMeta(rawCid, `/i/chat/${rawCid.replace(/:/g, '-')}`);
    if (!meta.id) continue;
    const isGroup = meta.isGroup || cd.__typename === 'XChatGroupConversationDetail';
    const hasE2eeKeys = Array.isArray(it.latest_conversation_key_change_events) &&
      it.latest_conversation_key_change_events.length > 0;
    const isDeleted = Boolean(it.is_deleted_by_viewer);
    const notifMs = extractXChatEventTimestampMs(it.latest_notifiable_message_create_event);
    const evList = Array.isArray(it.latest_message_events) ? it.latest_message_events : [];
    let maxEvMs = 0;
    for (const ev of evList) {
      const ts = extractXChatEventTimestampMs(ev);
      if (ts > maxEvMs) maxEvMs = ts;
    }
    // Prefer latest_notifiable_message_create_event (actual user message) over key-change/read events
    const latestMessageMs = notifMs || maxEvMs;
    items.push({
      id: meta.id,
      rawConvId: rawCid,
      isGroup,
      xchatPath: isGroup ? `/i/chat/g${meta.id}` : `/i/chat/${meta.id}`,
      hasE2eeKeys,
      isDeleted,
      latestMessageMs,
      maxEventMs: maxEvMs,
      hasMore: Boolean(it.has_more),
      eventCount: evList.length,
    });
  }
  const cur = pageObj.inboxCursor || pageObj.cursor || null;
  const nextCursor = cur && cur.cursor_id && cur.graph_snapshot_id
    ? { cursor_id: String(cur.cursor_id), graph_snapshot_id: String(cur.graph_snapshot_id) }
    : null;
  return { items, nextCursor };
}

function extractClockSuffix(timeStr) {
  const s = normalizeXChatMessageTime(timeStr || '');
  const m = /(\d{1,2}:\d{2})$/.exec(s);
  return m ? m[1] : s;
}

function messageSliceDedupKey(m) {
  const idStr = String(m?.id || '');
  if (/^\d{10,24}$/.test(idStr)) return `num:${idStr}`;
  const out = m?.outgoing ? '1' : '0';
  const clk = extractClockSuffix(m?.time || '');
  const txt = cleanDmMessageText(m?.text || '').slice(0, 140);
  const media = String(m?.mediaUrl || '');
  const shared = String(m?.sharedTweetPath || '');
  return `dom:${out}|${clk}|${txt}|${media}|${shared}`;
}

function mergeTwoSliceMessages(prev, incoming) {
  const prevTime = normalizeXChatMessageTime(prev?.time || '');
  const incTime = normalizeXChatMessageTime(incoming?.time || '');
  const bestTime = incTime.length > prevTime.length ? incTime : (prevTime || incTime);
  const prevSender = String(prev?.title || prev?.senderName || '');
  const incSender = String(incoming?.title || incoming?.senderName || '');
  const bestSender = !isBogusDmTitle(incSender) && incSender.length > prevSender.length
    ? incSender : (prevSender || incSender);
  return {
    ...prev,
    ...incoming,
    id: prev.id || incoming.id,
    xchatId: prev.xchatId || incoming.xchatId || '',
    title: bestSender,
    time: bestTime,
    avatar: pickBestAvatar(prev.avatar, incoming.avatar),
    mediaUrl: prev.mediaUrl || incoming.mediaUrl || '',
    sharedTweetPath: prev.sharedTweetPath || incoming.sharedTweetPath || '',
    reactions: Array.isArray(incoming.reactions) && incoming.reactions.length > 0
      ? incoming.reactions
      : (Array.isArray(prev.reactions) ? prev.reactions : []),
  };
}

/**
 * Merges multiple virtualized scroll-up snapshots `[newestBottomSlice, olderSlice1, olderSlice2, ...]`
 * into a single deduplicated, strictly oldest-to-newest chronological message array.
 * Handles overlapping scroll windows AND upgrades timestamps when scrolling up reveals a date banner.
 */
export function mergeXChatChronologicalSlices(slices) {
  if (!Array.isArray(slices) || slices.length === 0) return [];
  const dedupSingle = (arr) => {
    const out = [];
    const seen = new Map();
    for (const raw of (arr || [])) {
      if (!raw || !raw.id) continue;
      const cleanedText = cleanDmMessageText(raw.text || '');
      const hasAtt = Boolean(raw.mediaUrl || raw.sharedTweetPath);
      if (!hasAtt && isPlaceholderDmMessageText(cleanedText)) continue;
      const item = { ...raw, text: cleanedText, time: normalizeXChatMessageTime(raw.time || '') };
      const k = messageSliceDedupKey(item);
      if (seen.has(k)) {
        const idx = seen.get(k);
        out[idx] = mergeTwoSliceMessages(out[idx], item);
      } else {
        seen.set(k, out.length);
        out.push(item);
      }
    }
    return out;
  };

  let acc = dedupSingle(slices[0]);
  for (let s = 1; s < slices.length; s++) {
    const olderSlice = dedupSingle(slices[s]);
    if (olderSlice.length === 0) continue;
    const accIndexByKey = new Map();
    for (let i = 0; i < acc.length; i++) {
      accIndexByKey.set(messageSliceDedupKey(acc[i]), i);
    }

    const prefix = [];
    const tailInsertions = [];
    let firstOverlapAccIdx = -1;
    for (const item of olderSlice) {
      const k = messageSliceDedupKey(item);
      if (accIndexByKey.has(k)) {
        const idx = accIndexByKey.get(k);
        acc[idx] = mergeTwoSliceMessages(acc[idx], item);
        if (firstOverlapAccIdx === -1) firstOverlapAccIdx = idx;
      } else if (firstOverlapAccIdx === -1) {
        prefix.push(item);
      } else {
        tailInsertions.push({ beforeAccIdx: firstOverlapAccIdx, item });
      }
    }

    if (prefix.length > 0) {
      acc = [...prefix, ...acc];
      if (tailInsertions.length > 0) {
        const shift = prefix.length;
        for (const t of tailInsertions) {
          acc.splice(t.beforeAccIdx + shift, 0, t.item);
        }
      }
    } else if (tailInsertions.length > 0) {
      for (const t of tailInsertions) {
        acc.splice(t.beforeAccIdx, 0, t.item);
      }
    }
  }
  return acc;
}


