type JsonMap = Record<string, Object | null | undefined>;

export const OFFICIAL_DM_QUICK_REACTIONS: string[] = ['❤️', '😂', '😮', '😢', '🔥', '👍', '👎'];

export class DmReaction {
  id: string = '';
  emoji: string = '';
  reactionKey: string = 'emoji';
  senderId: string = '';
  senderHandle: string = '';
  senderName: string = '';
  mine: boolean = false;
  timestampMs: number = 0;
}

export function reactionKeyToEmoji(reactionKey: string, emojiReaction: string = ''): string {
  const cleanEmoji = (emojiReaction || '').trim();
  if (cleanEmoji) return cleanEmoji;
  const key = (reactionKey || '').trim().toLowerCase();
  if (key === 'funny' || key === 'laugh') return '😂';
  if (key === 'surprised' || key === 'shocked') return '😮';
  if (key === 'sad' || key === 'cry') return '😢';
  if (key === 'like' || key === 'heart') return '❤️';
  if (key === 'excited' || key === 'fire') return '🔥';
  if (key === 'agree' || key === 'thumbs_up') return '👍';
  if (key === 'disagree' || key === 'thumbs_down') return '👎';
  return key && key !== 'emoji' ? key : '';
}

export function isJumboEmojiOnly(rawText: string): boolean {
  const t = (rawText || '').trim();
  if (!t || t.length > 24) return false;
  if (/[A-Za-z0-9\u4e00-\u9fff\u3040-\u30ff\uac00-\ud7af.,!?;:'"()\[\]{}<>/\\@#$%^&*_=+-]/.test(t)) {
    return false;
  }
  const stripped = t.replace(/\s+/g, '');
  if (!stripped) return false;
  // Count visual emoji clusters (ZWJ sequences & variation selectors count as 1)
  const units = stripped.replace(/\uFE0F|\u200D./gu, '');
  const count = Array.from(units).length;
  return count >= 1 && count <= 3;
}

export class DmConversation {
  id: string = '';
  domKey: string = '';
  title: string = '';
  handle: string = '';
  avatar: string = '';
  snippet: string = '';
  time: string = '';
  sortTimestampMs: number = 0;
  unread: boolean = false;
  path: string = '';
  isGroup: boolean = false;
}

export class DmMessage {
  id: string = '';
  conversationId: string = '';
  senderId: string = '';
  senderName: string = '';
  senderHandle: string = '';
  senderAvatar: string = '';
  text: string = '';
  mediaUrl: string = '';
  videoSources: string[] = [];
  isSticker: boolean = false;
  isGif: boolean = false;
  stickerName: string = '';
  cardTitle: string = '';
  cardDescription: string = '';
  cardDomain: string = '';
  cardUrl: string = '';
  replyToMessageId: string = '';
  replyToSenderName: string = '';
  replyToText: string = '';
  reactions: DmReaction[] = [];
  edited: boolean = false;
  sharedTweetPath: string = '';
  time: string = '';
  timestampMs: number = 0;
  outgoing: boolean = false;
  pending: boolean = false;
}

export class XChatUserInfo {
  id: string = '';
  name: string = '';
  handle: string = '';
  avatar: string = '';
}

export class DmParseResult {
  conversations: DmConversation[] = [];
  messagesByConversation: Map<string, DmMessage[]> = new Map();
  cursor: string = '';
}

function asMap(value: Object | null | undefined): JsonMap | null {
  if (!value || typeof value !== 'object' || Array.isArray(value)) return null;
  return value as JsonMap;
}

function asArr(value: Object | null | undefined): Object[] {
  return Array.isArray(value) ? value as Object[] : [];
}

function getField(map: JsonMap | null, key: string): Object | null | undefined {
  return map ? map[key] : undefined;
}

function getMap(map: JsonMap | null, key: string): JsonMap | null {
  return asMap(getField(map, key));
}

function getArr(map: JsonMap | null, key: string): Object[] {
  return asArr(getField(map, key));
}

function getStr(map: JsonMap | null, key: string): string {
  const v = getField(map, key);
  return typeof v === 'string' ? v : '';
}

function getNum(map: JsonMap | null, key: string): number {
  const v = getField(map, key);
  if (typeof v === 'number' && Number.isFinite(v)) return v;
  if (typeof v === 'string' && v.length > 0) {
    const n = Number(v);
    return Number.isFinite(n) ? n : 0;
  }
  return 0;
}

function compareSnowflake(a: string, b: string): number {
  if (a === b) return 0;
  if (a.length !== b.length) return a.length - b.length;
  return a > b ? 1 : -1;
}

function formatDmTime(ms: number): string {
  if (!Number.isFinite(ms) || ms <= 0) return '';
  const d = new Date(ms);
  const now = new Date();
  const sameDay = d.getFullYear() === now.getFullYear() &&
    d.getMonth() === now.getMonth() && d.getDate() === now.getDate();
  if (sameDay) {
    return d.getHours().toString().padStart(2, '0') + ':' + d.getMinutes().toString().padStart(2, '0');
  }
  if (d.getFullYear() === now.getFullYear()) {
    return (d.getMonth() + 1).toString() + '/' + d.getDate().toString();
  }
  return d.getFullYear().toString() + '/' + (d.getMonth() + 1).toString() + '/' + d.getDate().toString();
}

function normalizeAvatar(urlStr: string): string {
  if (!urlStr) return '';
  if (urlStr.startsWith('https://pbs.twimg.com/')) {
    return urlStr.replace('_normal.', '_bigger.');
  }
  if (urlStr.startsWith('https://abs.twimg.com/sticky/default_profile_images/')) {
    return urlStr;
  }
  return '';
}

/**
 * Extracts plaintext XChat user metadata (rest_id, name, screen_name, avatar) from
 * `GetUsersByIdsForXChat` or any XChat GraphQL response containing embedded user objects.
 */
export function parseXChatUsersGraphQL(rawJson: string): XChatUserInfo[] {
  let root: JsonMap | null = null;
  try {
    root = asMap(JSON.parse(rawJson) as Object);
  } catch (_) {
    return [];
  }
  if (!root) return [];

  const byId = new Map<string, XChatUserInfo>();
  const stack: Array<[Object, number]> = [[root as Object, 0]];
  let visited = 0;

  while (stack.length > 0 && visited < 4000) {
    const pair = stack.pop()!;
    const node = pair[0];
    const depth = pair[1];
    visited++;
    if (depth > 16) continue;

    if (Array.isArray(node)) {
      const arr = node as Object[];
      for (let i = arr.length - 1; i >= 0; i--) {
        const item = arr[i];
        if (item && typeof item === 'object') stack.push([item, depth + 1]);
      }
      continue;
    }

    const map = asMap(node);
    if (!map) continue;

    const core = getMap(map, 'core');
    const legacy = getMap(map, 'legacy');
    const avatarObj = getMap(map, 'avatar');
    const id = getStr(map, 'rest_id') || getStr(map, 'id_str') || getStr(map, 'user_id') ||
      getStr(legacy, 'id_str');
    const handle = getStr(core, 'screen_name') || getStr(legacy, 'screen_name') ||
      getStr(map, 'screen_name') || getStr(map, 'username');
    const name = getStr(core, 'name') || getStr(legacy, 'name') || getStr(map, 'name');
    const rawAvatar = getStr(avatarObj, 'image_url') ||
      getStr(legacy, 'profile_image_url_https') ||
      getStr(map, 'profile_image_url_https') ||
      getStr(map, 'profile_image_url') ||
      getStr(map, 'avatar_url');
    const avatar = normalizeAvatar(rawAvatar);

    if (/^\d{1,24}$/.test(id) && (avatar || handle || name)) {
      const prev = byId.get(id);
      if (prev) {
        if (!prev.handle && handle) prev.handle = handle;
        if (!prev.name && name) prev.name = name;
        if (!prev.avatar && avatar) prev.avatar = avatar;
      } else {
        const info = new XChatUserInfo();
        info.id = id;
        info.name = name;
        info.handle = handle;
        info.avatar = avatar;
        byId.set(id, info);
      }
    }

    const keys = Object.keys(map);
    for (let i = 0; i < keys.length; i++) {
      const child = map[keys[i]];
      if (child && typeof child === 'object') {
        stack.push([child, depth + 1]);
      }
    }
  }

  const out: XChatUserInfo[] = [];
  byId.forEach((info: XChatUserInfo) => out.push(info));
  return out;
}

/**
 * Extracts numeric participant user IDs from a 1:1 XChat / DM conversation ID
 * such as `141659609-1233394116`, `141659609:1233394116`, or `c:141659609-1233394116`.
 */
export function extractParticipantUserIds(convId: string): string[] {
  const clean = (convId || '').replace(/^c:/i, '').trim();
  const m = /^(\d{1,24})[-:](\d{1,24})$/.exec(clean);
  if (!m) return [];
  return m[1] === m[2] ? [m[1]] : [m[1], m[2]];
}

function decodeEntities(input: string): string {
  if (!input || !input.includes('&')) return input;
  return input.replace(/&(?:amp|lt|gt|quot|apos|#39|#(\d+)|#x([0-9a-fA-F]+));/g,
    (m: string, dec?: string, hex?: string): string => {
      if (dec) {
        const cp = Number(dec);
        return cp > 0 && cp <= 0x10ffff ? String.fromCodePoint(cp) : m;
      }
      if (hex) {
        const cp = parseInt(hex, 16);
        return cp > 0 && cp <= 0x10ffff ? String.fromCodePoint(cp) : m;
      }
      if (m === '&amp;') return '&';
      if (m === '&lt;') return '<';
      if (m === '&gt;') return '>';
      if (m === '&quot;') return '"';
      return "'";
    });
}

function cloneConversation(c: DmConversation): DmConversation {
  const out = new DmConversation();
  out.id = c.id;
  out.domKey = c.domKey;
  out.title = c.title;
  out.handle = c.handle;
  out.avatar = c.avatar;
  out.snippet = c.snippet;
  out.time = c.time;
  out.sortTimestampMs = c.sortTimestampMs;
  out.unread = c.unread;
  out.path = c.path;
  out.isGroup = c.isGroup;
  return out;
}

function cloneReaction(r: DmReaction): DmReaction {
  const out = new DmReaction();
  out.id = r.id;
  out.emoji = r.emoji;
  out.reactionKey = r.reactionKey;
  out.senderId = r.senderId;
  out.senderHandle = r.senderHandle;
  out.senderName = r.senderName;
  out.mine = r.mine;
  out.timestampMs = r.timestampMs;
  return out;
}

function cloneMessage(m: DmMessage): DmMessage {
  const out = new DmMessage();
  out.id = m.id;
  out.conversationId = m.conversationId;
  out.senderId = m.senderId;
  out.senderName = m.senderName;
  out.senderHandle = m.senderHandle;
  out.senderAvatar = m.senderAvatar;
  out.text = m.text;
  out.mediaUrl = m.mediaUrl;
  out.videoSources = m.videoSources.slice();
  out.isSticker = m.isSticker;
  out.isGif = m.isGif;
  out.stickerName = m.stickerName;
  out.cardTitle = m.cardTitle;
  out.cardDescription = m.cardDescription;
  out.cardDomain = m.cardDomain;
  out.cardUrl = m.cardUrl;
  out.replyToMessageId = m.replyToMessageId;
  out.replyToSenderName = m.replyToSenderName;
  out.replyToText = m.replyToText;
  out.reactions = m.reactions ? m.reactions.map((r: DmReaction) => cloneReaction(r)) : [];
  out.edited = m.edited;
  out.sharedTweetPath = m.sharedTweetPath;
  out.time = m.time;
  out.timestampMs = m.timestampMs;
  out.outgoing = m.outgoing;
  out.pending = m.pending;
  return out;
}

export interface DmReactionToggleResult {
  next: DmMessage;
  added: boolean;
}

interface DmReactionEvent {
  kind: 'add' | 'del';
  msgId: string;
  reaction: DmReaction;
  ts: number;
}

export function toggleReactionOnMessage(
  msg: DmMessage,
  emoji: string,
  ownUserId: string = '',
  ownHandle: string = '',
  ownName: string = ''
): DmReactionToggleResult {
  const cleanEmoji = (emoji || '').trim();
  const next = cloneMessage(msg);
  if (!cleanEmoji) return { next, added: false };
  const existingIdx = next.reactions.findIndex((r: DmReaction) =>
    r.emoji === cleanEmoji && (r.mine || (!!ownUserId && r.senderId === ownUserId)));
  if (existingIdx >= 0) {
    next.reactions.splice(existingIdx, 1);
    return { next, added: false };
  }
  // X allows 1 active reaction per user per message: replace prior self-reaction with the newly selected emoji.
  next.reactions = next.reactions.filter((r: DmReaction) => !(r.mine || (!!ownUserId && r.senderId === ownUserId)));
  const r = new DmReaction();
  r.id = 'local-' + Date.now().toString();
  r.emoji = cleanEmoji;
  r.reactionKey = 'emoji';
  r.senderId = ownUserId;
  r.senderHandle = ownHandle;
  r.senderName = ownName || ownHandle;
  r.mine = true;
  r.timestampMs = Date.now();
  next.reactions.push(r);
  return { next, added: true };
}

function cardBindingStr(bindings: JsonMap | null, key: string): string {
  const b = getMap(bindings, key);
  if (!b) return '';
  return getStr(b, 'string_value');
}

function cardBindingImageUrl(bindings: JsonMap | null, keys: string[]): string {
  for (let i = 0; i < keys.length; i++) {
    const b = getMap(bindings, keys[i]);
    const img = getMap(b, 'image_value');
    const urlStr = getStr(img, 'url');
    if (urlStr && urlStr.startsWith('https://')) return urlStr;
  }
  return '';
}

function parseReactionObject(
  raw: JsonMap | null,
  usersDict: JsonMap | null,
  resolvedOwnId: string
): DmReaction | null {
  if (!raw) return null;
  const rKey = getStr(raw, 'reaction_key') || 'emoji';
  const emoji = reactionKeyToEmoji(rKey, getStr(raw, 'emoji_reaction') || getStr(raw, 'emoji'));
  if (!emoji) return null;
  const senderId = getStr(raw, 'sender_id');
  const senderObj = senderId ? getMap(usersDict, senderId) : null;
  const r = new DmReaction();
  r.id = getStr(raw, 'id') || (senderId + ':' + emoji);
  r.emoji = emoji;
  r.reactionKey = rKey;
  r.senderId = senderId;
  r.senderHandle = getStr(senderObj, 'screen_name');
  r.senderName = getStr(senderObj, 'name') || (r.senderHandle ? '@' + r.senderHandle : '');
  r.mine = !!resolvedOwnId && senderId === resolvedOwnId;
  r.timestampMs = getNum(raw, 'time') || getNum(raw, 'created_at_millis');
  return r;
}

export function parseDmRestPayload(rawJson: string, ownUserId: string = '', ownHandle: string = ''): DmParseResult | null {
  let root: JsonMap | null = null;
  try {
    root = asMap(JSON.parse(rawJson) as Object);
  } catch (_) {
    return null;
  }
  if (!root) return null;

  const container = getMap(root, 'inbox_initial_state') ||
    getMap(root, 'inbox_timeline') ||
    getMap(root, 'user_events') ||
    getMap(root, 'conversation_timeline') ||
    root;

  const conversationsDict = getMap(container, 'conversations');
  const usersDict = getMap(container, 'users');
  const entries = getArr(container, 'entries');
  if (!conversationsDict && !entries.length) return null;

  const result = new DmParseResult();
  result.cursor = getStr(container, 'cursor') || getStr(getMap(container, 'inbox_timelines'), 'cursor');

  let resolvedOwnId = ownUserId;
  if (!resolvedOwnId && ownHandle && usersDict) {
    const ownLower = ownHandle.toLowerCase();
    const userKeys = Object.keys(usersDict);
    for (let i = 0; i < userKeys.length; i++) {
      const u = getMap(usersDict, userKeys[i]);
      if (getStr(u, 'screen_name').toLowerCase() === ownLower) {
        resolvedOwnId = userKeys[i];
        break;
      }
    }
  }

  const latestByConv = new Map<string, DmMessage>();
  const msgById = new Map<string, DmMessage>();
  const reactionEvents: DmReactionEvent[] = [];

  for (let i = 0; i < entries.length; i++) {
    const entry = asMap(entries[i]);
    if (!entry) continue;

    const reactCreate = getMap(entry, 'reaction_create');
    if (reactCreate) {
      const targetMid = getStr(reactCreate, 'message_id');
      const parsedR = parseReactionObject(reactCreate, usersDict, resolvedOwnId);
      if (targetMid && parsedR) {
        reactionEvents.push({ kind: 'add', msgId: targetMid, reaction: parsedR, ts: parsedR.timestampMs });
      }
      continue;
    }
    const reactDelete = getMap(entry, 'reaction_delete');
    if (reactDelete) {
      const targetMid = getStr(reactDelete, 'message_id');
      const parsedR = parseReactionObject(reactDelete, usersDict, resolvedOwnId);
      if (targetMid && parsedR) {
        reactionEvents.push({ kind: 'del', msgId: targetMid, reaction: parsedR, ts: parsedR.timestampMs });
      }
      continue;
    }

    const msgObj = getMap(entry, 'message');
    if (!msgObj) continue;
    const convId = getStr(msgObj, 'conversation_id');
    const msgId = getStr(msgObj, 'id');
    if (!convId || !msgId) continue;

    const data = getMap(msgObj, 'message_data');
    const senderId = getStr(data, 'sender_id') || getStr(msgObj, 'sender_id');
    const senderObj = senderId ? getMap(usersDict, senderId) : null;
    const ts = getNum(msgObj, 'time') || getNum(data, 'time');

    let text = decodeEntities(getStr(data, 'text')).trim();
    let mediaUrl = '';
    const videoSources: string[] = [];
    let isSticker = false;
    let isGif = false;
    let stickerName = '';
    let cardTitle = '';
    let cardDescription = '';
    let cardDomain = '';
    let cardUrl = '';
    let sharedTweetPath = '';
    const attachment = getMap(data, 'attachment');
    if (attachment) {
      const photo = getMap(attachment, 'photo');
      const video = getMap(attachment, 'video');
      const gif = getMap(attachment, 'animated_gif');
      const sticker = getMap(attachment, 'sticker') || getMap(attachment, 'animated_sticker');
      const tweet = getMap(attachment, 'tweet');
      const card = getMap(attachment, 'card');
      const stripAttachUrl = (obj: JsonMap | null): void => {
        const shortUrl = getStr(obj, 'url');
        if (shortUrl && text.includes(shortUrl)) {
          text = text.split(shortUrl).join('').trim();
        }
      };
      const collectVariants = (mediaObj: JsonMap | null): void => {
        const variants = getArr(getMap(mediaObj, 'video_info'), 'variants');
        const mp4s: Array<[string, number]> = [];
        for (let v = 0; v < variants.length; v++) {
          const item = asMap(variants[v]);
          const vUrl = getStr(item, 'url');
          if (!vUrl || !vUrl.startsWith('https://video.twimg.com/')) continue;
          const ct = getStr(item, 'content_type');
          if (ct === 'application/x-mpegURL' || /\.m3u8(?:\?|$)/i.test(vUrl)) {
            if (!videoSources.includes(vUrl)) videoSources.push(vUrl);
          } else if (ct === 'video/mp4' || /\.mp4(?:\?|$)/i.test(vUrl)) {
            mp4s.push([vUrl, getNum(item, 'bitrate')]);
          }
        }
        mp4s.sort((a, b) => b[1] - a[1]);
        for (let v = 0; v < mp4s.length; v++) {
          if (!videoSources.includes(mp4s[v][0])) videoSources.push(mp4s[v][0]);
        }
      };
      if (sticker) {
        stripAttachUrl(sticker);
        isSticker = true;
        stickerName = decodeEntities(getStr(sticker, 'display_name') || getStr(sticker, 'annotation') || getStr(sticker, 'name'));
        const imagesObj = getMap(sticker, 'images');
        const origImg = getMap(imagesObj, 'original') || getMap(imagesObj, 'size_2x') || getMap(imagesObj, 'size_1x');
        mediaUrl = getStr(sticker, 'media_url_https') || getStr(origImg, 'url') || getStr(sticker, 'image_url');
        collectVariants(sticker);
        if (!text && !mediaUrl) text = stickerName ? ('[' + stickerName + ']') : '[贴纸]';
      } else if (photo) {
        stripAttachUrl(photo);
        mediaUrl = getStr(photo, 'media_url_https');
        if (mediaUrl.includes('/stickers/') || getMap(photo, 'ext_sticker_data')) {
          isSticker = true;
        }
        if (!text && !mediaUrl) text = isSticker ? '[贴纸]' : '[图片]';
      } else if (video) {
        stripAttachUrl(video);
        mediaUrl = getStr(video, 'media_url_https');
        collectVariants(video);
        if (!text && !mediaUrl) text = '[视频]';
      } else if (gif) {
        stripAttachUrl(gif);
        isGif = true;
        mediaUrl = getStr(gif, 'media_url_https');
        collectVariants(gif);
        if (!text && !mediaUrl) text = '[GIF]';
      } else if (tweet) {
        stripAttachUrl(tweet);
        const tid = getStr(tweet, 'id');
        const expanded = getStr(tweet, 'expanded_url');
        const pathMatch = /^https?:\/\/(?:(?:www|mobile)\.)?(?:x|twitter)\.com(\/[^?#]+)/i.exec(expanded);
        if (pathMatch) sharedTweetPath = pathMatch[1];
        else if (tid) sharedTweetPath = '/i/web/status/' + tid;
        if (!text) text = '[分享了一条推文]';
      } else if (card) {
        stripAttachUrl(card);
        const bindings = getMap(card, 'binding_values');
        cardTitle = decodeEntities(cardBindingStr(bindings, 'title'));
        cardDescription = decodeEntities(cardBindingStr(bindings, 'description'));
        cardDomain = cardBindingStr(bindings, 'domain') || cardBindingStr(bindings, 'vanity_url');
        cardUrl = cardBindingStr(bindings, 'card_url') || getStr(card, 'url');
        const cardImg = cardBindingImageUrl(bindings, [
          'summary_photo_image_large',
          'summary_photo_image',
          'photo_image_full_size_large',
          'thumbnail_image_large',
          'thumbnail_image',
          'summary_photo_image_original'
        ]);
        if (cardImg && !mediaUrl) mediaUrl = cardImg;
        if (cardUrl && text === cardUrl) text = '';
      }
    }

    // Expand t.co URLs inside message_data.entities.urls so readable URLs show cleanly
    const entities = getMap(data, 'entities');
    const entityUrls = getArr(entities, 'urls');
    for (let u = 0; u < entityUrls.length; u++) {
      const uObj = asMap(entityUrls[u]);
      const shortU = getStr(uObj, 'url');
      const expandedU = getStr(uObj, 'expanded_url');
      const displayU = getStr(uObj, 'display_url');
      if (shortU && text.includes(shortU)) {
        if (cardUrl && (shortU === cardUrl || expandedU === cardUrl)) {
          text = text.split(shortU).join('').trim();
        } else if (displayU) {
          text = text.split(shortU).join(displayU);
        }
      }
    }

    const dm = new DmMessage();
    dm.id = msgId;
    dm.conversationId = convId;
    dm.senderId = senderId;
    dm.senderHandle = getStr(senderObj, 'screen_name');
    dm.senderName = getStr(senderObj, 'name') || (dm.senderHandle ? '@' + dm.senderHandle : '');
    dm.senderAvatar = normalizeAvatar(getStr(senderObj, 'profile_image_url_https'));
    dm.text = text;
    dm.mediaUrl = mediaUrl;
    dm.videoSources = videoSources;
    dm.isSticker = isSticker;
    dm.isGif = isGif;
    dm.stickerName = stickerName;
    dm.cardTitle = cardTitle;
    dm.cardDescription = cardDescription;
    dm.cardDomain = cardDomain;
    dm.cardUrl = cardUrl;
    dm.sharedTweetPath = sharedTweetPath;
    dm.edited = getNum(data, 'edit_count') > 0;

    // Parse quoted reply metadata (`message_data.reply_data`)
    const replyData = getMap(data, 'reply_data');
    if (replyData) {
      dm.replyToMessageId = getStr(replyData, 'id');
      dm.replyToText = decodeEntities(getStr(replyData, 'text')).trim();
      const rSenderId = getStr(replyData, 'sender_id');
      if (rSenderId && resolvedOwnId && rSenderId === resolvedOwnId) {
        dm.replyToSenderName = '你';
      } else if (rSenderId) {
        const rSender = getMap(usersDict, rSenderId);
        dm.replyToSenderName = getStr(rSender, 'name') || (getStr(rSender, 'screen_name') ? '@' + getStr(rSender, 'screen_name') : '');
      }
    }

    // Parse embedded official reactions (`message.message_reactions[]`)
    const rawReactions = getArr(msgObj, 'message_reactions');
    for (let rIdx = 0; rIdx < rawReactions.length; rIdx++) {
      const parsedR = parseReactionObject(asMap(rawReactions[rIdx]), usersDict, resolvedOwnId);
      if (parsedR) dm.reactions.push(parsedR);
    }

    dm.timestampMs = ts;
    dm.time = formatDmTime(ts);
    dm.outgoing = !!resolvedOwnId && senderId === resolvedOwnId;

    let bucket = result.messagesByConversation.get(convId);
    if (!bucket) {
      bucket = [];
      result.messagesByConversation.set(convId, bucket);
    }
    bucket.push(dm);
    msgById.set(msgId, dm);

    const prevLatest = latestByConv.get(convId);
    if (!prevLatest || dm.timestampMs >= prevLatest.timestampMs) {
      latestByConv.set(convId, dm);
    }
  }

  // Apply standalone reaction_create / reaction_delete events in chronological order
  reactionEvents.sort((a, b) => a.ts - b.ts);
  for (let i = 0; i < reactionEvents.length; i++) {
    const ev = reactionEvents[i];
    const target = msgById.get(ev.msgId);
    if (!target) continue;
    if (ev.kind === 'add') {
      target.reactions = target.reactions.filter((r: DmReaction) =>
        !(r.senderId && r.senderId === ev.reaction.senderId && r.emoji === ev.reaction.emoji));
      target.reactions.push(ev.reaction);
    } else {
      target.reactions = target.reactions.filter((r: DmReaction) =>
        !(r.senderId === ev.reaction.senderId && r.emoji === ev.reaction.emoji));
    }
  }

  result.messagesByConversation.forEach((msgs: DmMessage[]) => {
    msgs.sort((a: DmMessage, b: DmMessage) => a.timestampMs - b.timestampMs);
  });

  if (conversationsDict) {
    const convIds = Object.keys(conversationsDict);
    for (let i = 0; i < convIds.length; i++) {
      const cid = convIds[i];
      const convObj = getMap(conversationsDict, cid);
      if (!convObj) continue;

      const conv = new DmConversation();
      conv.id = getStr(convObj, 'conversation_id') || cid;
      conv.isGroup = getStr(convObj, 'type') === 'GROUP_DM' || getStr(convObj, 'type') === 'GROUP';
      conv.sortTimestampMs = getNum(convObj, 'sort_timestamp');
      conv.path = '/messages/' + conv.id;

      const participants = getArr(convObj, 'participants');
      const peerNames: string[] = [];
      for (let p = 0; p < participants.length; p++) {
        const part = asMap(participants[p]);
        const uid = getStr(part, 'user_id');
        if (!uid || (resolvedOwnId && uid === resolvedOwnId)) continue;
        const uObj = getMap(usersDict, uid);
        if (!uObj) continue;
        const name = getStr(uObj, 'name');
        const handle = getStr(uObj, 'screen_name');
        if (name) peerNames.push(name);
        else if (handle) peerNames.push('@' + handle);
        if (!conv.handle && handle) conv.handle = handle;
        if (!conv.avatar) conv.avatar = normalizeAvatar(getStr(uObj, 'profile_image_url_https'));
      }

      const groupName = getStr(convObj, 'name');
      conv.title = groupName || peerNames.join('、') || (conv.handle ? '@' + conv.handle : '私信对话');
      const groupAvatar = normalizeAvatar(getStr(convObj, 'avatar_image_https'));
      if (groupAvatar) conv.avatar = groupAvatar;

      const lastMsg = latestByConv.get(conv.id);
      if (lastMsg) {
        const preview = lastMsg.text || (lastMsg.isSticker ? (lastMsg.stickerName ? '[' + lastMsg.stickerName + ']' : '[贴纸]') :
          (lastMsg.isGif ? '[GIF]' : (lastMsg.videoSources.length ? '[视频]' :
            (lastMsg.mediaUrl ? '[图片]' : (lastMsg.cardTitle ? '[链接] ' + lastMsg.cardTitle :
              (lastMsg.sharedTweetPath ? '[分享了一条推文]' : ''))))));
        conv.snippet = (lastMsg.outgoing ? '你: ' : '') + preview;
        if (!conv.sortTimestampMs) conv.sortTimestampMs = lastMsg.timestampMs;
      }
      conv.time = formatDmTime(conv.sortTimestampMs);

      const sortEventId = getStr(convObj, 'sort_event_id');
      const lastReadId = getStr(convObj, 'last_read_event_id');
      conv.unread = !!sortEventId && (!lastReadId || compareSnowflake(sortEventId, lastReadId) > 0) &&
        !(lastMsg && lastMsg.outgoing);

      result.conversations.push(conv);
    }

    result.conversations.sort((a: DmConversation, b: DmConversation) => b.sortTimestampMs - a.sortTimestampMs);
  }

  return result;
}

/**
 * Merges incoming conversations into existing list so fresh incoming unread/snippet/time ALWAYS win,
 * returning new objects on update so IncrementalDataSource / LazyForEach redraws cleanly.
 */
export function mergeDmConversations(existing: DmConversation[], incoming: DmConversation[]): DmConversation[] {
  const byId = new Map<string, DmConversation>();
  const order: DmConversation[] = [];

  for (let i = 0; i < existing.length; i++) {
    const item = existing[i];
    if (!item.id || byId.has(item.id)) continue;
    const copy = cloneConversation(item);
    byId.set(copy.id, copy);
    order.push(copy);
  }

  for (let i = 0; i < incoming.length; i++) {
    const item = incoming[i];
    if (!item.id) continue;
    const prev = byId.get(item.id);
    if (prev) {
      const bothSynthetic = prev.sortTimestampMs < 100000 && item.sortTimestampMs < 100000;
      const incomingIsNewer = bothSynthetic || item.sortTimestampMs >= prev.sortTimestampMs;
      if (item.domKey) prev.domKey = item.domKey;
      if (item.title && item.title !== '私信对话') prev.title = item.title;
      if (item.handle && !prev.handle) prev.handle = item.handle;
      if (item.avatar) prev.avatar = item.avatar;
      if (item.snippet && incomingIsNewer) prev.snippet = item.snippet;
      if (item.time && incomingIsNewer) prev.time = item.time;
      if (bothSynthetic || item.sortTimestampMs > prev.sortTimestampMs) {
        prev.sortTimestampMs = item.sortTimestampMs;
      }
      if (item.path) prev.path = item.path;
      prev.unread = item.unread;
    } else {
      const copy = cloneConversation(item);
      byId.set(copy.id, copy);
      order.push(copy);
    }
  }

  order.sort((a: DmConversation, b: DmConversation) => {
    if (a.sortTimestampMs !== b.sortTimestampMs) return b.sortTimestampMs - a.sortTimestampMs;
    return 0;
  });
  return order.slice(0, 200);
}

export function mergeDmMessages(existing: DmMessage[], incoming: DmMessage[], prepend: boolean = false): DmMessage[] {
  const indexById = new Map<string, number>();
  const out: DmMessage[] = [];
  const push = (list: DmMessage[], isIncoming: boolean): void => {
    for (let i = 0; i < list.length; i++) {
      const m = list[i];
      if (!m.id) continue;
      const prevIdx = indexById.get(m.id);
      if (prevIdx !== undefined) {
        if (isIncoming) {
          const prev = out[prevIdx];
          const updated = cloneMessage(prev);
          if (m.senderId) updated.senderId = m.senderId;
          if (m.senderName) updated.senderName = m.senderName;
          if (m.senderHandle) updated.senderHandle = m.senderHandle;
          if (m.senderAvatar) updated.senderAvatar = m.senderAvatar;
          if (m.text) updated.text = m.text;
          if (m.mediaUrl) updated.mediaUrl = m.mediaUrl;
          if (m.videoSources.length) updated.videoSources = m.videoSources.slice();
          if (m.isSticker) updated.isSticker = true;
          if (m.isGif) updated.isGif = true;
          if (m.stickerName) updated.stickerName = m.stickerName;
          if (m.cardTitle) updated.cardTitle = m.cardTitle;
          if (m.cardDescription) updated.cardDescription = m.cardDescription;
          if (m.cardDomain) updated.cardDomain = m.cardDomain;
          if (m.cardUrl) updated.cardUrl = m.cardUrl;
          if (m.replyToMessageId) updated.replyToMessageId = m.replyToMessageId;
          if (m.replyToSenderName) updated.replyToSenderName = m.replyToSenderName;
          if (m.replyToText) updated.replyToText = m.replyToText;
          if (m.reactions && m.reactions.length > 0) {
            updated.reactions = m.reactions.map((r: DmReaction) => cloneReaction(r));
          }
          if (m.edited) updated.edited = true;
          if (m.sharedTweetPath) updated.sharedTweetPath = m.sharedTweetPath;
          if (m.time) updated.time = m.time;
          if (m.timestampMs > 0) updated.timestampMs = m.timestampMs;
          if (m.outgoing) updated.outgoing = true;
          updated.pending = m.pending;
          out[prevIdx] = updated;
        }
        continue;
      }
      indexById.set(m.id, out.length);
      out.push(cloneMessage(m));
    }
  };
  // Detect overlap-anchored older slices (e.g. XChat virtualized scroll-up returns [M1..M5] while existing=[M5,M6,M7]).
  let prependOrder = prepend;
  if (!prependOrder && existing.length > 0 && incoming.length > 0 &&
      !existing.some((m: DmMessage) => m.timestampMs > 0) &&
      !incoming.some((m: DmMessage) => m.timestampMs > 0)) {
    const firstExistingId = existing[0].id;
    const matchInIncoming = incoming.findIndex((m: DmMessage) => m.id === firstExistingId);
    if (matchInIncoming > 0) {
      prependOrder = true;
    }
  }
  if (prependOrder) {
    push(incoming, true);
    push(existing, false);
  } else {
    push(existing, false);
    push(incoming, true);
  }
  if (out.some((m: DmMessage) => m.timestampMs > 0)) {
    out.sort((a: DmMessage, b: DmMessage) => a.timestampMs - b.timestampMs);
  } else if (out.length > 1 && out.every((m: DmMessage) => /^\d{1,24}$/.test(m.id))) {
    out.sort((a: DmMessage, b: DmMessage) => compareSnowflake(a.id, b.id));
  }
  return out.slice(-300);
}
