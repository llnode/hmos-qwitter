import { PostData } from './FeedModels';
import { decodeHtmlEntities, formatVideoDuration, parseTweetResult } from './GraphQLNormalizer';
import { BodyLinkRef, isValidWebLink } from './TextTokenizer';

type JsonMap = Record<string, Object | null | undefined>;

interface IndexedNotifUrl {
  start: number;
  shortUrl: string;
  expanded: string;
  display: string;
}

export type NotificationKind = 'like' | 'repost' | 'reply' | 'mention' | 'follow' | 'quote' | 'generic';

export class NotificationItem {
  id: string = '';
  kind: NotificationKind = 'generic';
  headline: string = '';
  body: string = '';
  actorName: string = '';
  actorHandle: string = '';
  actorAvatars: string[] = [];
  targetPath: string = '';
  targetPost: PostData | null = null;
  mediaPreview: string = '';
  time: string = '';
  timestampMs: number = 0;
  unread: boolean = false;
}

export class NotificationsBatch {
  category: string = '/notifications';
  items: NotificationItem[] = [];
  bottomCursor: string = '';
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

function formatNotifTime(ms: number): string {
  if (!Number.isFinite(ms) || ms <= 0) return '';
  const diffSec = Math.max(0, Math.floor((Date.now() - ms) / 1000));
  if (diffSec < 60) return Math.max(1, diffSec).toString() + 's';
  if (diffSec < 3600) return Math.floor(diffSec / 60).toString() + 'm';
  if (diffSec < 86400) return Math.floor(diffSec / 3600).toString() + 'h';
  const d = new Date(ms);
  const now = new Date();
  if (d.getFullYear() === now.getFullYear()) {
    return (d.getMonth() + 1).toString() + '/' + d.getDate().toString();
  }
  return d.getFullYear().toString() + '/' + (d.getMonth() + 1).toString() + '/' + d.getDate().toString();
}

function formatCompactCount(count: number): string {
  if (!Number.isFinite(count) || count <= 0) return '';
  if (count >= 999500) return (count / 1000000).toFixed(count >= 10000000 ? 0 : 1).replace(/\.0$/, '') + 'M';
  if (count >= 1000) return (count / 1000).toFixed(count >= 100000 ? 0 : 1).replace(/\.0$/, '') + 'K';
  return Math.floor(count).toString();
}

function inferKind(iconId: string, headline: string): NotificationKind {
  const icon = (iconId || '').toLowerCase();
  if (icon.includes('heart') || icon.includes('like') || icon.includes('fav')) return 'like';
  if (icon.includes('retweet') || icon.includes('repost')) return 'repost';
  if (icon.includes('person') || icon.includes('follow')) return 'follow';
  if (icon.includes('reply')) return 'reply';
  if (icon.includes('quote')) return 'quote';
  if (icon.includes('mention')) return 'mention';
  if (/liked|喜欢|喜歡|赞了|讚了/i.test(headline)) return 'like';
  if (/reposted|retweeted|转帖|轉帖|转发|轉發/i.test(headline)) return 'repost';
  if (/followed|关注了|關注了/i.test(headline)) return 'follow';
  if (/quoted|引用/i.test(headline)) return 'quote';
  if (/replied|回复|回覆/i.test(headline)) return 'reply';
  return 'generic';
}

function normalizeAvatar(urlStr: string): string {
  if (!urlStr || !urlStr.startsWith('https://pbs.twimg.com/')) return '';
  return urlStr.replace('_normal.', '_bigger.');
}

function parseV2RestTweet(tweetObj: JsonMap | null, usersDict: JsonMap | null): PostData | null {
  if (!tweetObj) return null;
  const id = getStr(tweetObj, 'id_str');
  if (!/^\d{1,24}$/.test(id)) return null;
  const userId = getStr(tweetObj, 'user_id_str');
  const userObj = userId ? getMap(usersDict, userId) : null;
  const post = new PostData();
  post.id = id;
  post.handle = getStr(userObj, 'screen_name');
  post.name = getStr(userObj, 'name') || (post.handle ? '@' + post.handle : '');
  post.avatar = normalizeAvatar(getStr(userObj, 'profile_image_url_https'));
  post.verified = getField(userObj, 'ext_is_blue_verified') === true || getField(userObj, 'verified') === true;

  let rawBody = getStr(tweetObj, 'full_text') || getStr(tweetObj, 'text');
  const range = getArr(tweetObj, 'display_text_range');
  if (range.length >= 2 && rawBody) {
    const start = Number(range[0]);
    if (Number.isFinite(start) && start > 0) {
      const chars = Array.from(rawBody);
      if (start < chars.length) rawBody = chars.slice(start).join('');
    }
  }
  const entitiesObj = getMap(tweetObj, 'entities');
  const entMedia = getArr(entitiesObj, 'media');
  for (let i = 0; i < entMedia.length; i++) {
    const shortUrl = getStr(asMap(entMedia[i]), 'url');
    if (shortUrl && rawBody.includes(shortUrl)) {
      rawBody = rawBody.split(shortUrl).join('');
    }
  }
  const urlList = getArr(entitiesObj, 'urls');
  const indexedUrls: IndexedNotifUrl[] = [];
  for (let i = 0; i < urlList.length; i++) {
    const u = asMap(urlList[i]);
    if (!u) continue;
    const shortUrl = getStr(u, 'url');
    const expanded = getStr(u, 'expanded_url');
    const display = decodeHtmlEntities(getStr(u, 'display_url') || expanded);
    if (shortUrl && display && isValidWebLink(expanded)) {
      const indices = getArr(u, 'indices');
      const start = indices.length > 0 ? Number(indices[0]) : i;
      indexedUrls.push({ start: Number.isFinite(start) ? start : i, shortUrl, expanded, display });
    }
  }
  indexedUrls.sort((a: IndexedNotifUrl, b: IndexedNotifUrl) => a.start - b.start);
  rawBody = decodeHtmlEntities(rawBody);
  const bodyLinks: BodyLinkRef[] = [];
  for (let i = 0; i < indexedUrls.length; i++) {
    const u = indexedUrls[i];
    rawBody = rawBody.split(u.shortUrl).join(u.display);
    bodyLinks.push(new BodyLinkRef(u.display, u.expanded));
  }
  post.body = rawBody.trim();
  post.bodyLinks = bodyLinks;

  const created = getStr(tweetObj, 'created_at');
  const ms = created ? Date.parse(created) : 0;
  post.createdAtMs = Number.isFinite(ms) ? ms : 0;
  post.time = formatNotifTime(post.createdAtMs);
  post.replyToId = getStr(tweetObj, 'in_reply_to_status_id_str');
  post.replyToHandle = getStr(tweetObj, 'in_reply_to_screen_name');
  post.conversationId = getStr(tweetObj, 'conversation_id_str');
  post.replies = formatCompactCount(getNum(tweetObj, 'reply_count'));
  post.reposts = formatCompactCount(getNum(tweetObj, 'retweet_count') + getNum(tweetObj, 'quote_count'));
  post.likes = formatCompactCount(getNum(tweetObj, 'favorite_count'));
  post.liked = getField(tweetObj, 'favorited') === true;
  post.reposted = getField(tweetObj, 'retweeted') === true;
  post.bookmarked = getField(tweetObj, 'bookmarked') === true;
  const hasInteractiveFields = getField(tweetObj, 'favorited') !== undefined || getField(tweetObj, 'favorite_count') !== undefined;
  post.partial = !hasInteractiveFields;

  const extMedia = getArr(getMap(tweetObj, 'extended_entities'), 'media');
  const media = extMedia.length ? extMedia : entMedia;
  for (let i = 0; i < media.length; i++) {
    const m = asMap(media[i]);
    const urlStr = getStr(m, 'media_url_https');
    const typ = getStr(m, 'type');
    const orig = getMap(m, 'original_info');
    const ow = getNum(orig, 'width');
    const oh = getNum(orig, 'height');
    const ratio = ow > 0 && oh > 0 ? ow / oh : 0;
    if (typ === 'video' || typ === 'animated_gif') {
      if (!post.video) {
        post.video = true;
        post.isGif = typ === 'animated_gif';
        if (urlStr) post.videoPoster = urlStr;
        if (ratio > 0) post.videoRatio = ratio;
        const vInfo = getMap(m, 'video_info');
        const durMs = getNum(vInfo, 'duration_millis');
        if (durMs > 0) {
          post.videoDuration = formatVideoDuration(durMs);
          post.videoDurationVerified = true;
        }
        const variants = getArr(vInfo, 'variants');
        const hls: string[] = [];
        const mp4s: Array<[string, number]> = [];
        for (let v = 0; v < variants.length; v++) {
          const item = asMap(variants[v]);
          const vUrl = getStr(item, 'url');
          if (!vUrl || !vUrl.startsWith('https://video.twimg.com/')) continue;
          const ct = getStr(item, 'content_type');
          if (ct === 'application/x-mpegURL' || /\.m3u8(?:\?|$)/i.test(vUrl)) {
            if (!hls.includes(vUrl)) hls.push(vUrl);
          } else if (ct === 'video/mp4' || /\.mp4(?:\?|$)/i.test(vUrl)) {
            mp4s.push([vUrl, getNum(item, 'bitrate')]);
          }
        }
        mp4s.sort((a, b) => b[1] - a[1]);
        const srcs: string[] = [];
        for (let k = 0; k < hls.length; k++) srcs.push(hls[k]);
        for (let k = 0; k < mp4s.length; k++) {
          if (!srcs.includes(mp4s[k][0])) srcs.push(mp4s[k][0]);
        }
        post.videoSources = srcs;
      }
    } else if (urlStr && urlStr.startsWith('https://pbs.twimg.com/')) {
      post.photos.push(urlStr);
      post.photoRatios.push(ratio);
    }
  }
  post.finalizeTokens();
  return post;
}

export function parseNotificationsV2Rest(category: string, rawJson: string): NotificationsBatch | null {
  let root: JsonMap | null = null;
  try {
    root = asMap(JSON.parse(rawJson) as Object);
  } catch (_) {
    return null;
  }
  if (!root) return null;

  const globalObjects = getMap(root, 'globalObjects');
  const timeline = getMap(root, 'timeline');
  const instructions = getArr(timeline, 'instructions');
  if (!globalObjects || !instructions.length) return null;

  const notifDict = getMap(globalObjects, 'notifications');
  const usersDict = getMap(globalObjects, 'users');
  const tweetsDict = getMap(globalObjects, 'tweets');

  const batch = new NotificationsBatch();
  batch.category = category;
  const seen = new Set<string>();

  let unreadThreshold = '';
  for (let i = 0; i < instructions.length; i++) {
    const inst = asMap(instructions[i]);
    const mark = getMap(inst, 'markEntriesUnreadGreaterThanSortIndex');
    if (mark) unreadThreshold = getStr(mark, 'sortIndex');
  }

  for (let i = 0; i < instructions.length; i++) {
    const inst = asMap(instructions[i]);
    const addEntries = getMap(inst, 'addEntries');
    const entries: Object[] = getArr(addEntries, 'entries').slice();
    const repEntry = getMap(getMap(inst, 'replaceEntry'), 'entry');
    if (repEntry) entries.push(repEntry);
    const modItems = getArr(getMap(inst, 'addToModule'), 'moduleItems');
    for (let m = 0; m < modItems.length; m++) {
      const mi = asMap(modItems[m]);
      if (mi) entries.push(mi);
    }
    for (let e = 0; e < entries.length; e++) {
      const entry = asMap(entries[e]);
      if (!entry) continue;
      const sortIndex = getStr(entry, 'sortIndex');
      const content = getMap(entry, 'content') || getMap(entry, 'item');
      const op = getMap(content, 'operation');
      const cursor = getMap(op, 'cursor');
      if (cursor && getStr(cursor, 'cursorType') === 'Bottom') {
        batch.bottomCursor = getStr(cursor, 'value');
        continue;
      }

      const itemContents: JsonMap[] = [];
      const item = getMap(content, 'item');
      const directContent = getMap(item, 'content') || getMap(content, 'content');
      if (directContent) itemContents.push(directContent);
      const tlModItems = getArr(getMap(content, 'timelineModule'), 'items');
      for (let m = 0; m < tlModItems.length; m++) {
        const subContent = getMap(getMap(asMap(tlModItems[m]), 'item'), 'content');
        if (subContent) itemContents.push(subContent);
      }
      if (!itemContents.length) continue;

      const isUnread = !!unreadThreshold && !!sortIndex && compareSnowflake(sortIndex, unreadThreshold) > 0;

      for (let ic = 0; ic < itemContents.length; ic++) {
        const itemContent = itemContents[ic];
        const tweetRef = getMap(itemContent, 'tweet');
        if (tweetRef) {
          const tid = getStr(tweetRef, 'id');
          if (!tid || seen.has('t:' + tid)) continue;
          const post = parseV2RestTweet(getMap(tweetsDict, tid), usersDict);
          if (!post) continue;
          seen.add('t:' + tid);
          const ni = new NotificationItem();
          ni.id = 't:' + tid;
          ni.kind = post.replyToId ? 'reply' : 'mention';
          ni.actorName = post.name;
          ni.actorHandle = post.handle;
          if (post.avatar) ni.actorAvatars = [post.avatar];
          ni.headline = post.name + (post.replyToHandle ? ' 回复了 @' + post.replyToHandle : ' 提到了你');
          ni.body = post.body;
          ni.targetPost = post;
          ni.targetPath = post.statusPath();
          ni.mediaPreview = post.videoPoster || (post.photos.length ? post.photos[0] : '');
          ni.time = post.time;
          ni.timestampMs = post.createdAtMs;
          ni.unread = isUnread;
          batch.items.push(ni);
          continue;
        }

        const notifRef = getMap(itemContent, 'notification');
        if (notifRef) {
          const nid = getStr(notifRef, 'id');
          if (!nid || seen.has('n:' + nid)) continue;
          const notifObj = getMap(notifDict, nid);
          if (!notifObj) continue;
          seen.add('n:' + nid);

          const ni = new NotificationItem();
          ni.id = 'n:' + nid;
          ni.headline = decodeHtmlEntities(getStr(getMap(notifObj, 'message'), 'text'));
          const iconId = getStr(getMap(notifObj, 'icon'), 'id');
          ni.kind = inferKind(iconId, ni.headline);
          ni.timestampMs = getNum(notifObj, 'timestampMs');
          ni.time = formatNotifTime(ni.timestampMs);
          ni.unread = isUnread;

          const template = getMap(getMap(notifObj, 'template'), 'aggregateUserActionsV1');
          const fromUsers = getArr(template, 'fromUsers');
          const avatars: string[] = [];
          for (let u = 0; u < fromUsers.length && avatars.length < 4; u++) {
            const uid = getStr(getMap(asMap(fromUsers[u]), 'user'), 'id');
            const uObj = uid ? getMap(usersDict, uid) : null;
            if (!uObj) continue;
            if (!ni.actorHandle) {
              ni.actorHandle = getStr(uObj, 'screen_name');
              ni.actorName = getStr(uObj, 'name');
            }
            const av = normalizeAvatar(getStr(uObj, 'profile_image_url_https'));
            if (av && !avatars.includes(av)) avatars.push(av);
          }
          ni.actorAvatars = avatars;

          const targetObjects = getArr(template, 'targetObjects');
          if (targetObjects.length > 0) {
            const targetTweetId = getStr(getMap(asMap(targetObjects[0]), 'tweet'), 'id');
            if (targetTweetId) {
              const post = parseV2RestTweet(getMap(tweetsDict, targetTweetId), usersDict);
              if (post) {
                ni.targetPost = post;
                ni.body = post.body;
                ni.targetPath = post.statusPath();
                ni.mediaPreview = post.videoPoster || (post.photos.length ? post.photos[0] : '');
              } else {
                ni.targetPath = '/i/web/status/' + targetTweetId;
              }
            }
          }
          if (!ni.targetPath && ni.actorHandle) {
            ni.targetPath = '/' + ni.actorHandle;
          }
          batch.items.push(ni);
        }
      }
    }
  }

  return batch;
}

function findInstructionsRecursive(node: Object | null | undefined, depth: number): Object[] {
  if (depth > 8 || !node || typeof node !== 'object' || Array.isArray(node)) return [];
  const map = node as JsonMap;
  const direct = getArr(map, 'instructions');
  if (direct.length > 0) return direct;
  const keys = Object.keys(map);
  for (let i = 0; i < keys.length; i++) {
    const child = map[keys[i]];
    if (child && typeof child === 'object' && !Array.isArray(child)) {
      const found = findInstructionsRecursive(child, depth + 1);
      if (found.length > 0) return found;
    }
  }
  return [];
}

function findNotificationInstructions(root: JsonMap): Object[] {
  const data = getMap(root, 'data');
  if (!data) return [];
  const v2User = getMap(getMap(getMap(data, 'viewer_v2'), 'user_results'), 'result');
  const v2 = getMap(getMap(v2User, 'notification_timeline'), 'timeline') ||
    getMap(getMap(v2User, 'notifications_timeline'), 'timeline') ||
    getMap(getMap(v2User, 'timeline'), 'timeline');
  if (v2) return getArr(v2, 'instructions');
  const v1User = getMap(getMap(getMap(data, 'viewer'), 'user_results'), 'result');
  const v1 = getMap(getMap(v1User, 'notification_timeline'), 'timeline') ||
    getMap(getMap(v1User, 'notifications_timeline'), 'timeline') ||
    getMap(getMap(v1User, 'timeline'), 'timeline');
  if (v1) return getArr(v1, 'instructions');
  const direct = getMap(getMap(data, 'notification_timeline'), 'timeline') ||
    getMap(getMap(data, 'notifications_timeline'), 'timeline');
  if (direct) return getArr(direct, 'instructions');
  const byId = getMap(getMap(data, 'timeline_by_id'), 'timeline');
  if (byId) return getArr(byId, 'instructions');
  const tl = getMap(getMap(data, 'timeline'), 'timeline');
  if (tl) return getArr(tl, 'instructions');
  return findInstructionsRecursive(data, 0);
}

export function parseNotificationsGraphQL(category: string, rawJson: string): NotificationsBatch | null {
  let root: JsonMap | null = null;
  try {
    root = asMap(JSON.parse(rawJson) as Object);
  } catch (_) {
    return null;
  }
  if (!root) return null;

  const instructions = findNotificationInstructions(root);
  if (!instructions.length) return null;

  const batch = new NotificationsBatch();
  batch.category = category;
  const seen = new Set<string>();

  let unreadThreshold = '';
  for (let i = 0; i < instructions.length; i++) {
    const inst = asMap(instructions[i]);
    const instType = getStr(inst, 'type');
    if (instType === 'TimelineMarkEntriesUnreadGreaterThanSortIndex') {
      const si = getStr(inst, 'sort_index') || getStr(inst, 'sortIndex');
      if (si) unreadThreshold = si;
    }
  }

  for (let i = 0; i < instructions.length; i++) {
    const inst = asMap(instructions[i]);
    const entries: Object[] = getArr(inst, 'entries').slice();
    const singleEntry = getMap(inst, 'entry');
    if (singleEntry) entries.push(singleEntry);
    const modItems = getArr(inst, 'moduleItems');
    for (let m = 0; m < modItems.length; m++) {
      const mi = asMap(modItems[m]);
      if (mi) entries.push(mi);
    }
    for (let e = 0; e < entries.length; e++) {
      const entry = asMap(entries[e]);
      if (!entry) continue;
      const sortIndex = getStr(entry, 'sortIndex') || getStr(entry, 'sort_index');
      const isUnread = !!unreadThreshold && !!sortIndex && compareSnowflake(sortIndex, unreadThreshold) > 0;
      const content = getMap(entry, 'content') || getMap(entry, 'item');
      const entryType = getStr(content, 'entryType') || getStr(content, '__typename');
      if (entryType === 'TimelineTimelineCursor' || entryType === 'TimelineCursor') {
        if (getStr(content, 'cursorType') === 'Bottom') {
          batch.bottomCursor = getStr(content, 'value');
        }
        continue;
      }

      const itemContents: JsonMap[] = [];
      const directIc = getMap(content, 'itemContent');
      if (directIc) itemContents.push(directIc);
      const moduleItems = getArr(content, 'items');
      for (let m = 0; m < moduleItems.length; m++) {
        const subIc = getMap(getMap(asMap(moduleItems[m]), 'item'), 'itemContent');
        if (subIc) itemContents.push(subIc);
      }
      if (!itemContents.length) continue;

      for (let ic = 0; ic < itemContents.length; ic++) {
        const itemContent = itemContents[ic];
        const itemType = getStr(itemContent, 'itemType') || getStr(itemContent, '__typename');

        if (itemType === 'TimelineTweet' || getMap(itemContent, 'tweet_results')) {
          const post = parseTweetResult(getMap(getMap(itemContent, 'tweet_results'), 'result'));
          if (!post || seen.has('t:' + post.id)) continue;
          seen.add('t:' + post.id);
          const ni = new NotificationItem();
          ni.id = 't:' + post.id;
          ni.kind = post.replyToId ? 'reply' : 'mention';
          ni.actorName = post.name;
          ni.actorHandle = post.handle;
          if (post.avatar) ni.actorAvatars = [post.avatar];
          ni.headline = post.name + (post.replyToHandle ? ' 回复了 @' + post.replyToHandle : ' 提到了你');
          ni.body = post.body;
          ni.targetPost = post;
          ni.targetPath = post.statusPath();
          ni.mediaPreview = post.videoPoster || (post.photos.length ? post.photos[0] : '');
          ni.time = post.time;
          ni.timestampMs = post.createdAtMs;
          ni.unread = isUnread;
          batch.items.push(ni);
          continue;
        }

        const notifObj = getMap(itemContent, 'notification') || itemContent;
        const nid = getStr(notifObj, 'id') || getStr(entry, 'entryId');
        if (!nid || seen.has('n:' + nid)) continue;

        const richText = decodeHtmlEntities(
          getStr(getMap(notifObj, 'rich_message'), 'text') ||
          getStr(getMap(notifObj, 'message'), 'text') ||
          getStr(notifObj, 'headline') ||
          getStr(notifObj, 'text')
        );
        if (!richText) continue;
        seen.add('n:' + nid);

        const ni = new NotificationItem();
        ni.id = 'n:' + nid;
        ni.headline = richText;
        const iconId = getStr(notifObj, 'notification_icon') || getStr(getMap(notifObj, 'icon'), 'id');
        ni.kind = inferKind(iconId, richText);
        ni.timestampMs = getNum(notifObj, 'timestamp_ms') || getNum(notifObj, 'timestampMs');
        ni.time = formatNotifTime(ni.timestampMs);
        ni.unread = isUnread;

        const templateObj = getMap(notifObj, 'template');
        const aggTemplate = getMap(templateObj, 'aggregate_user_actions_v1') ||
          getMap(templateObj, 'aggregateUserActionsV1');
        const avatars: string[] = [];
        let usersList = getArr(templateObj, 'from_users');
        if (!usersList.length) usersList = getArr(aggTemplate, 'from_users');
        if (!usersList.length) usersList = getArr(aggTemplate, 'fromUsers');
        if (!usersList.length) usersList = getArr(notifObj, 'users');
        for (let u = 0; u < usersList.length && avatars.length < 4; u++) {
          const uWrap = asMap(usersList[u]);
          const uRes = getMap(getMap(uWrap, 'user_results'), 'result') ||
            getMap(getMap(getMap(uWrap, 'user'), 'user_results'), 'result') || uWrap;
          const uCore = getMap(uRes, 'core');
          const uLegacy = getMap(uRes, 'legacy');
          const handle = getStr(uCore, 'screen_name') || getStr(uLegacy, 'screen_name') || getStr(uRes, 'screen_name');
          const name = getStr(uCore, 'name') || getStr(uLegacy, 'name') || getStr(uRes, 'name');
          if (handle && !ni.actorHandle) {
            ni.actorHandle = handle;
            ni.actorName = name;
          }
          const av = normalizeAvatar(
            getStr(getMap(uRes, 'avatar'), 'image_url') ||
            getStr(uLegacy, 'profile_image_url_https') ||
            getStr(uRes, 'profile_image_url_https')
          );
          if (av && !avatars.includes(av)) avatars.push(av);
        }
        ni.actorAvatars = avatars;

        const targetObjects = getArr(templateObj, 'target_objects').length ?
          getArr(templateObj, 'target_objects') :
          (getArr(aggTemplate, 'target_objects').length ? getArr(aggTemplate, 'target_objects') : getArr(aggTemplate, 'targetObjects'));
        const targetObj = getMap(notifObj, 'target') || asMap(targetObjects[0]);
        const targetTweet = parseTweetResult(
          getMap(getMap(targetObj, 'tweet_results'), 'result') ||
          getMap(getMap(getMap(targetObj, 'tweet'), 'tweet_results'), 'result') ||
          targetObj
        );
        if (targetTweet) {
          ni.targetPost = targetTweet;
          ni.body = targetTweet.body;
          ni.targetPath = targetTweet.statusPath();
          ni.mediaPreview = targetTweet.videoPoster || (targetTweet.photos.length ? targetTweet.photos[0] : '');
        } else {
          const navUrl = getStr(getMap(notifObj, 'notification_url'), 'url') ||
            getStr(getMap(notifObj, 'url'), 'url');
          if (navUrl) {
            const absMatch = /^https?:\/\/(?:(?:www|mobile)\.)?(?:x|twitter)\.com(\/[^\s?#]+)/i.exec(navUrl);
            if (absMatch) {
              ni.targetPath = absMatch[1];
            } else if (navUrl.startsWith('/')) {
              ni.targetPath = navUrl.split('?')[0].split('#')[0];
            }
          }
          if (!ni.targetPath && ni.actorHandle) {
            ni.targetPath = '/' + ni.actorHandle;
          }
        }
        batch.items.push(ni);
      }
    }
  }

  return batch;
}

export function mergeNotificationLists(existing: NotificationItem[], incoming: NotificationItem[], prepend: boolean): NotificationItem[] {
  const incomingById = new Map<string, NotificationItem>();
  for (let i = 0; i < incoming.length; i++) {
    const item = incoming[i];
    if (item.id && !incomingById.has(item.id)) {
      incomingById.set(item.id, item);
    }
  }
  const seen = new Set<string>();
  const out: NotificationItem[] = [];
  if (prepend) {
    for (let i = 0; i < incoming.length; i++) {
      const item = incoming[i];
      if (!item.id || seen.has(item.id)) continue;
      seen.add(item.id);
      out.push(item);
    }
    for (let i = 0; i < existing.length; i++) {
      const item = existing[i];
      if (!item.id || seen.has(item.id)) continue;
      seen.add(item.id);
      out.push(item);
    }
  } else {
    // Keep existing order while refreshing duplicate IDs with fresher incoming unread/headline/avatars,
    // then append genuinely new paginated items at the tail.
    for (let i = 0; i < existing.length; i++) {
      const item = existing[i];
      if (!item.id || seen.has(item.id)) continue;
      seen.add(item.id);
      out.push(incomingById.get(item.id) || item);
    }
    for (let i = 0; i < incoming.length; i++) {
      const item = incoming[i];
      if (!item.id || seen.has(item.id)) continue;
      seen.add(item.id);
      out.push(item);
    }
  }
  return out.slice(0, 200);
}
