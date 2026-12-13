import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  buildDeduplicatedThread,
  linkFeedThreads,
  PostData,
  ProfileData,
  QuotedData,
  ThreadData,
  TimelineBatch
} from './FeedModels';
import { BodyLinkRef, isValidWebLink } from './TextTokenizer';

const GQL_TAG = 'QyxGqlNorm';
const TWITTER_EPOCH_MS = 1288834974657n;

type JsonMap = Record<string, Object | null | undefined>;

function asMap(value: Object | null | undefined): JsonMap | null {
  if (!value || typeof value !== 'object' || Array.isArray(value)) return null;
  return value as JsonMap;
}

function asArr(value: Object | null | undefined): Object[] {
  return Array.isArray(value) ? value as Object[] : [];
}

function getField(map: JsonMap | null, key: string): Object | null | undefined {
  if (!map) return undefined;
  return map[key];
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
    const parsed = Number(v);
    return Number.isFinite(parsed) ? parsed : 0;
  }
  return 0;
}

function getBool(map: JsonMap | null, key: string): boolean {
  return getField(map, key) === true;
}

function formatCompactCount(count: number): string {
  if (!Number.isFinite(count) || count <= 0) return '';
  if (count >= 999500) return (count / 1000000).toFixed(count >= 10000000 ? 0 : 1).replace(/\.0$/, '') + 'M';
  if (count >= 10000) return (count / 1000).toFixed(count >= 100000 ? 0 : 1).replace(/\.0$/, '') + 'K';
  if (count >= 1000) return (count / 1000).toFixed(1).replace(/\.0$/, '') + 'K';
  return Math.floor(count).toString();
}

export function formatVideoDuration(millis: number): string {
  if (!Number.isFinite(millis) || millis <= 0) return '';
  const total = Math.ceil(millis / 1000);
  const hours = Math.floor(total / 3600);
  const minutes = Math.floor(total / 60) % 60;
  const seconds = (total % 60).toString().padStart(2, '0');
  return hours > 0 ?
    hours.toString() + ':' + minutes.toString().padStart(2, '0') + ':' + seconds :
    minutes.toString() + ':' + seconds;
}

interface FormattedTime {
  label: string;
  ms: number;
}

interface Mp4Variant {
  url: string;
  bitrate: number;
}

interface ExtractedBody {
  body: string;
  links: BodyLinkRef[];
}

interface IndexedUrlEntity {
  start: number;
  shortUrl: string;
  expanded: string;
  display: string;
}

export function formatRelativeMs(ms: number): string {
  if (!Number.isFinite(ms) || ms <= 0) return '';
  const diffSec = Math.max(0, Math.floor((Date.now() - ms) / 1000));
  if (diffSec < 60) return Math.max(1, diffSec).toString() + 's';
  if (diffSec < 3600) return Math.floor(diffSec / 60).toString() + 'm';
  if (diffSec < 86400) return Math.floor(diffSec / 3600).toString() + 'h';
  const d = new Date(ms);
  const now = new Date();
  const month = (d.getMonth() + 1).toString();
  const day = d.getDate().toString();
  if (d.getFullYear() === now.getFullYear()) {
    return month + '/' + day;
  }
  return d.getFullYear().toString() + '/' + month + '/' + day;
}

function snowflakeToMs(id: string): number {
  if (!/^\d{15,24}$/.test(id || '')) return 0;
  try {
    const ms = Number((BigInt(id) >> 22n) + TWITTER_EPOCH_MS);
    return Number.isFinite(ms) && ms > 1288834974657 && ms < 4102444800000 ? ms : 0;
  } catch (_) {
    return 0;
  }
}

function formatRelativeTime(createdAt: string, fallbackId: string = ''): FormattedTime {
  if (createdAt) {
    const num = Number(createdAt);
    if (/^\d{13}$/.test(createdAt.trim()) && Number.isFinite(num)) {
      return { label: formatRelativeMs(num), ms: num };
    }
    const ms = Date.parse(createdAt);
    if (Number.isFinite(ms)) {
      return { label: formatRelativeMs(ms), ms };
    }
  }
  const snowMs = snowflakeToMs(fallbackId);
  if (snowMs > 0) {
    return { label: formatRelativeMs(snowMs), ms: snowMs };
  }
  return { label: '', ms: 0 };
}

function extractCreatedAtRaw(tweetObj: JsonMap, legacy: JsonMap | null): string {
  const fromLegacy = getStr(legacy, 'created_at');
  if (fromLegacy) return fromLegacy;
  const details = getMap(tweetObj, 'details');
  const fromDetails = getStr(details, 'created_at') || getStr(details, 'created_at_ms');
  if (fromDetails) return fromDetails;
  const detailsMs = getNum(details, 'created_at_ms');
  if (detailsMs > 0) return Math.floor(detailsMs).toString();
  const fromTweet = getStr(tweetObj, 'created_at') || getStr(tweetObj, 'created_at_ms') || getStr(tweetObj, 'timestamp_ms');
  if (fromTweet) return fromTweet;
  const core = getMap(tweetObj, 'core');
  const fromCore = getStr(core, 'created_at') || getStr(core, 'created_at_ms');
  if (fromCore) return fromCore;
  const numMs = getNum(tweetObj, 'created_at_ms') || getNum(tweetObj, 'timestamp_ms');
  return numMs > 0 ? Math.floor(numMs).toString() : '';
}

export function decodeHtmlEntities(input: string): string {
  if (!input || !input.includes('&')) return input;
  return input.replace(/&(?:amp|lt|gt|quot|#39|#x27);/g, (entity: string): string => {
    if (entity === '&amp;') return '&';
    if (entity === '&lt;') return '<';
    if (entity === '&gt;') return '>';
    if (entity === '&quot;') return '"';
    return "'";
  });
}

function unwrapTweetResult(raw: JsonMap | null): JsonMap | null {
  let cur: JsonMap | null = raw;
  for (let depth = 0; depth < 4 && cur; depth++) {
    const typeName = getStr(cur, '__typename');
    if (typeName === 'TweetUnavailable' || typeName === 'TweetTombstone') return null;
    if (typeName === 'TweetWithVisibilityResults' || typeName === 'TweetPreviewDisplay') {
      cur = getMap(cur, 'tweet') || getMap(cur, 'result');
      continue;
    }
    const hasOwnId = /^\d{1,24}$/.test(getStr(cur, 'rest_id') || getStr(cur, 'id_str'));
    if (hasOwnId && (getMap(cur, 'legacy') || getMap(cur, 'core') || getMap(cur, 'note_tweet') || getMap(cur, 'views'))) {
      return cur;
    }
    const inner = getMap(cur, 'tweet') || getMap(cur, 'result') || getMap(cur, 'tweet_result');
    if (inner && inner !== cur) {
      cur = inner;
      continue;
    }
    return cur;
  }
  return cur;
}

interface ExtractedUser {
  handle: string;
  name: string;
  avatar: string;
  verified: boolean;
}

function extractUser(tweetObj: JsonMap): ExtractedUser {
  const core = getMap(tweetObj, 'core');
  const userResults = getMap(core, 'user_results');
  const result = getMap(userResults, 'result');
  const userCore = getMap(result, 'core');
  const userLegacy = getMap(result, 'legacy');
  const avatarObj = getMap(result, 'avatar');
  const verification = getMap(result, 'verification');

  const handle = getStr(userCore, 'screen_name') || getStr(userLegacy, 'screen_name');
  const name = getStr(userCore, 'name') || getStr(userLegacy, 'name') || (handle ? '@' + handle : '');
  const avatar = (getStr(avatarObj, 'image_url') || getStr(userLegacy, 'profile_image_url_https'))
    .replace('_normal.', '_bigger.');
  const verified = getBool(result, 'is_blue_verified') ||
    getBool(userLegacy, 'verified') ||
    getBool(verification, 'verified');

  return { handle, name, avatar, verified };
}

interface ExtractedMedia {
  photos: string[];
  photoRatios: number[];
  video: boolean;
  isGif: boolean;
  videoPoster: string;
  videoSources: string[];
  videoRatio: number;
  videoDuration: string;
  shortUrls: string[];
}

function normalizeHttpsMediaUrl(url: string): string {
  if (!url) return '';
  return url.startsWith('http://') ? 'https://' + url.slice(7) : url;
}

function isTweetMediaImageUrl(url: string): boolean {
  const norm = normalizeHttpsMediaUrl(url);
  if (!norm || !norm.startsWith('https://pbs.twimg.com/')) return false;
  if (norm.includes('/profile_images/') || norm.includes('/profile_banners/') || norm.includes('/sticky/')) return false;
  return true;
}

function isTweetVideoUrl(url: string): boolean {
  const norm = normalizeHttpsMediaUrl(url);
  return norm.startsWith('https://video.twimg.com/');
}

function collectFallbackMediaNodes(node: Object | null | undefined, out: JsonMap[], depth: number): void {
  if (!node || depth > 5 || typeof node !== 'object' || out.length >= 16) return;
  if (Array.isArray(node)) {
    const arr = node as Object[];
    for (let i = 0; i < arr.length && i < 16; i++) {
      collectFallbackMediaNodes(arr[i], out, depth + 1);
    }
    return;
  }
  const map = node as JsonMap;
  const mediaInfo = getMap(map, 'media_info');
  const directMediaUrl = getStr(map, 'media_url_https') ||
    getStr(map, 'media_url') ||
    getStr(map, 'original_img_url') ||
    getStr(mediaInfo, 'original_img_url') ||
    getStr(mediaInfo, 'media_url_https');
  const videoInfo = getMap(map, 'video_info') || getMap(mediaInfo, 'video_info');
  const directVariants = getArr(videoInfo, 'variants').length > 0 ?
    getArr(videoInfo, 'variants') :
    (getArr(map, 'variants').length > 0 ? getArr(map, 'variants') : getArr(mediaInfo, 'variants'));
  if (directVariants.length > 0 || isTweetMediaImageUrl(directMediaUrl)) {
    out.push(map);
    return;
  }
  const keys = Object.keys(map);
  for (let i = 0; i < keys.length; i++) {
    const k = keys[i];
    if (k === 'quoted_status_result' || k === 'retweeted_status_result' ||
        k === 'quoted_tweet_results' || k === 'retweeted_tweet_results' ||
        k === 'reposted_tweet_results' || k === 'repost_tweet_results' ||
        k === 'retweeted_status_results' || k === 'retweet_tweet_results' || k === 'user_results' ||
        k === 'core' || k === 'avatar' || k === 'banner' || k === 'author' ||
        k === 'views' || k === 'edit_control' || k === 'clientEventInfo' || k === 'feedbackInfo' ||
        k === 'article' || k === 'birdwatch_pivot') {
      continue;
    }
    collectFallbackMediaNodes(map[k], out, depth + 1);
  }
}

function collectCardMediaNodes(tweetObj: JsonMap | null, out: JsonMap[]): void {
  if (!tweetObj) return;
  const cardLegacy = getMap(getMap(tweetObj, 'card'), 'legacy') || getMap(tweetObj, 'card');
  const bindings = getArr(cardLegacy, 'binding_values');
  let bestCardImg: JsonMap | null = null;
  let bestCardRank = 99;
  const preferredCardImgKeys: string[] = [
    'photo_image_full_size_original',
    'summary_photo_image_original',
    'player_image_original',
    'thumbnail_image_original',
    'photo_image_full_size_large',
    'summary_photo_image_large',
    'player_image_large',
    'thumbnail_image_large',
    'summary_photo_image',
    'photo_image_full_size',
    'thumbnail_image'
  ];
  for (let i = 0; i < bindings.length; i++) {
    const entry = asMap(bindings[i]);
    if (!entry) continue;
    const key = getStr(entry, 'key');
    const valObj = getMap(entry, 'value');
    if (key === 'unified_card') {
      const rawStr = getStr(valObj, 'string_value');
      if (!rawStr || rawStr[0] !== '{') continue;
      try {
        const uc = asMap(JSON.parse(rawStr) as Object);
        const mediaEntities = getMap(uc, 'media_entities');
        if (mediaEntities) {
          const mKeys = Object.keys(mediaEntities);
          for (let k = 0; k < mKeys.length && out.length < 16; k++) {
            const m = getMap(mediaEntities, mKeys[k]);
            if (m) out.push(m);
          }
        }
      } catch (_) {}
      continue;
    }
    const imgVal = getMap(valObj, 'image_value');
    if (imgVal) {
      const imgUrl = getStr(imgVal, 'url');
      if (isTweetMediaImageUrl(imgUrl)) {
        const rankIdx = preferredCardImgKeys.indexOf(key);
        const rank = rankIdx >= 0 ? rankIdx : 50;
        if (rank < bestCardRank) {
          bestCardRank = rank;
          bestCardImg = imgVal;
        }
      }
    }
  }
  if (out.length === 0 && bestCardImg) {
    out.push(bestCardImg);
  }
}

interface DeepMediaScanResult {
  imageUrls: string[];
  hlsUrls: string[];
  mp4Variants: Mp4Variant[];
  shortUrls: string[];
  width: number;
  height: number;
  aspectRatio: number;
  durationMs: number;
  isVideo: boolean;
  isGif: boolean;
}

function scanSingleMediaEntryDeep(node: Object | null | undefined, out: DeepMediaScanResult, depth: number): void {
  if (!node || depth > 8) return;
  if (typeof node === 'string') {
    const norm = normalizeHttpsMediaUrl(node);
    if (isTweetMediaImageUrl(norm) && !out.imageUrls.includes(norm)) {
      out.imageUrls.push(norm);
    } else if (isTweetVideoUrl(norm)) {
      out.isVideo = true;
      if (/\.m3u8(?:\?|$)/i.test(norm) || norm.includes('m3u8')) {
        if (!out.hlsUrls.includes(norm)) out.hlsUrls.push(norm);
      } else if (/\.mp4(?:\?|$)/i.test(norm) || norm.includes('mp4')) {
        if (!out.mp4Variants.some((v: Mp4Variant) => v.url === norm)) {
          out.mp4Variants.push({ url: norm, bitrate: 0 });
        }
      }
    } else if (/^https?:\/\/t\.co\/[A-Za-z0-9]+$/.test(node) && !out.shortUrls.includes(node)) {
      out.shortUrls.push(node);
    }
    return;
  }
  if (typeof node !== 'object') return;
  if (Array.isArray(node)) {
    const arr = node as Object[];
    for (let i = 0; i < arr.length && i < 24; i++) {
      scanSingleMediaEntryDeep(arr[i], out, depth + 1);
    }
    return;
  }
  const map = node as JsonMap;
  const rawType = (getStr(map, 'type') || getStr(map, '__typename')).toLowerCase();
  if (rawType === 'animated_gif' || rawType.includes('gif')) {
    out.isVideo = true;
    out.isGif = true;
  } else if (rawType === 'video' || rawType.includes('video')) {
    out.isVideo = true;
  }
  // Prefer primary full-resolution image keys before recursing into nested thumbnails/metadata.
  const primaryImg = normalizeHttpsMediaUrl(
    getStr(map, 'original_img_url') || getStr(map, 'media_url_https') || getStr(map, 'media_url')
  );
  if (isTweetMediaImageUrl(primaryImg) && !out.imageUrls.includes(primaryImg)) {
    out.imageUrls.push(primaryImg);
  }
  const vUrl = normalizeHttpsMediaUrl(getStr(map, 'url') || getStr(map, 'src') || getStr(map, 'video_url'));
  const contentType = getStr(map, 'content_type');
  if (isTweetVideoUrl(vUrl)) {
    out.isVideo = true;
    if (contentType === 'application/x-mpegURL' || /\.m3u8(?:\?|$)/i.test(vUrl) || vUrl.includes('m3u8')) {
      if (!out.hlsUrls.includes(vUrl)) out.hlsUrls.push(vUrl);
    } else if (contentType === 'video/mp4' || /\.mp4(?:\?|$)/i.test(vUrl) || vUrl.includes('mp4')) {
      const br = getNum(map, 'bitrate') || getNum(map, 'bit_rate');
      const existingIdx = out.mp4Variants.findIndex((v: Mp4Variant) => v.url === vUrl);
      if (existingIdx >= 0) {
        if (br > out.mp4Variants[existingIdx].bitrate) out.mp4Variants[existingIdx].bitrate = br;
      } else {
        out.mp4Variants.push({ url: vUrl, bitrate: br });
      }
    }
  }
  if (out.durationMs <= 0) {
    const d = getNum(map, 'duration_millis') || getNum(map, 'duration_ms');
    if (d > 0) out.durationMs = d;
  }
  if (out.aspectRatio <= 0) {
    const ar = getArr(map, 'aspect_ratio');
    if (ar.length >= 2) {
      const aw = Number(ar[0]);
      const ah = Number(ar[1]);
      if (aw > 0 && ah > 0) out.aspectRatio = aw / ah;
    } else {
      const arObj = getMap(map, 'aspect_ratio');
      if (arObj) {
        const num = getNum(arObj, 'numerator');
        const den = getNum(arObj, 'denominator');
        if (num > 0 && den > 0) out.aspectRatio = num / den;
      }
    }
  }
  if (out.width <= 0 || out.height <= 0) {
    const w = getNum(map, 'original_img_width') || getNum(map, 'width') || getNum(map, 'w');
    const h = getNum(map, 'original_img_height') || getNum(map, 'height') || getNum(map, 'h');
    if (w > 0 && h > 0) {
      out.width = w;
      out.height = h;
    }
  }
  const keys = Object.keys(map);
  for (let i = 0; i < keys.length; i++) {
    const k = keys[i];
    if (k === 'user_results' || k === 'source_user' || k === 'ext_alt_text' || k === 'focus_rects' ||
        k === 'rgb' || k === 'palette' || k === 'monetizable_info' || k === 'advertiser_account_service_levels') {
      continue;
    }
    scanSingleMediaEntryDeep(map[k], out, depth + 1);
  }
}

function getMediaEntities2Array(tweetObj: JsonMap | null): Object[] {
  const direct = getArr(tweetObj, 'media_entities2');
  if (direct.length > 0) return direct;
  const map = getMap(tweetObj, 'media_entities2');
  if (!map) return [];
  const e = getArr(map, 'entities');
  if (e.length > 0) return e;
  const m = getArr(map, 'media');
  if (m.length > 0) return m;
  return getArr(map, 'items');
}

function extractMedia(tweetObj: JsonMap | null, legacy: JsonMap | null): ExtractedMedia {
  const photos: string[] = [];
  const photoRatios: number[] = [];
  const shortUrls: string[] = [];
  let video = false;
  let isGif = false;
  let videoPoster = '';
  const mp4Candidates: Mp4Variant[] = [];
  const hlsCandidates: string[] = [];
  let videoRatio = 0;
  let videoDuration = '';

  const tweetCore = getMap(tweetObj, 'core');
  const tweetDetails = getMap(tweetObj, 'details');
  const mediaEntities2Arr = getMediaEntities2Array(tweetObj);
  // Keep media_entities2 ahead of legacy.entities.media (which in classic/hybrid payloads only carries a 1-item stub without video_info).
  const mediaContainers: Array<Object[]> = [
    getArr(getMap(legacy, 'extended_entities'), 'media'),
    mediaEntities2Arr,
    getArr(tweetDetails, 'media_entities2'),
    getArr(tweetDetails, 'media_entities'),
    getArr(getMap(legacy, 'entities'), 'media'),
    getArr(getMap(tweetObj, 'extended_entities'), 'media'),
    getArr(getMap(tweetObj, 'entities'), 'media'),
    getArr(getMap(tweetCore, 'extended_entities'), 'media'),
    getArr(getMap(tweetCore, 'entities'), 'media'),
    getArr(getMap(tweetObj, 'media'), 'media'),
    getArr(tweetObj, 'media'),
    getArr(getMap(tweetObj, 'attachments'), 'media')
  ];
  let mediaList: Object[] = [];
  for (let i = 0; i < mediaContainers.length; i++) {
    if (mediaContainers[i].length > 0) {
      mediaList = mediaContainers[i];
      break;
    }
  }
  if (mediaList.length === 0 && tweetObj) {
    const recovered: JsonMap[] = [];
    collectFallbackMediaNodes(tweetObj, recovered, 0);
    if (recovered.length === 0) {
      collectCardMediaNodes(tweetObj, recovered);
    }
    mediaList = recovered;
  }

  for (let i = 0; i < mediaList.length; i++) {
    const item = asMap(mediaList[i]);
    if (!item) continue;
    const scanned: DeepMediaScanResult = {
      imageUrls: [],
      hlsUrls: [],
      mp4Variants: [],
      shortUrls: [],
      width: 0,
      height: 0,
      aspectRatio: 0,
      durationMs: 0,
      isVideo: false,
      isGif: false
    };
    scanSingleMediaEntryDeep(item, scanned, 0);
    for (let s = 0; s < scanned.shortUrls.length; s++) {
      if (!shortUrls.includes(scanned.shortUrls[s])) shortUrls.push(scanned.shortUrls[s]);
    }
    const ratio = scanned.aspectRatio > 0 ? scanned.aspectRatio :
      (scanned.width > 0 && scanned.height > 0 ? scanned.width / scanned.height : 0);
    const hasVideo = scanned.isVideo || scanned.hlsUrls.length > 0 || scanned.mp4Variants.length > 0;
    if (hasVideo) {
      // Do NOT mix variants/aspect ratios from a 2nd video in a multi-video tweet into the 1st video!
      if (video) continue;
      video = true;
      isGif = scanned.isGif;
      if (scanned.imageUrls.length > 0) videoPoster = scanned.imageUrls[0];
      if (ratio > 0) videoRatio = ratio;
      if (scanned.durationMs > 0) videoDuration = formatVideoDuration(scanned.durationMs);
      for (let h = 0; h < scanned.hlsUrls.length; h++) {
        if (!hlsCandidates.includes(scanned.hlsUrls[h])) hlsCandidates.push(scanned.hlsUrls[h]);
      }
      for (let m = 0; m < scanned.mp4Variants.length; m++) {
        mp4Candidates.push(scanned.mp4Variants[m]);
      }
    } else if (scanned.imageUrls.length > 0) {
      const img = scanned.imageUrls[0];
      if (!photos.includes(img)) {
        photos.push(img);
        photoRatios.push(ratio);
      }
    }
  }

  mp4Candidates.sort((a, b) => b.bitrate - a.bitrate);
  const videoSources: string[] = [];
  for (let i = 0; i < hlsCandidates.length; i++) videoSources.push(hlsCandidates[i]);
  for (let i = 0; i < mp4Candidates.length; i++) {
    if (!videoSources.includes(mp4Candidates[i].url)) videoSources.push(mp4Candidates[i].url);
  }

  return { photos, photoRatios, video, isGif, videoPoster, videoSources, videoRatio, videoDuration, shortUrls };
}

function extractCardSupplement(tweetObj: JsonMap, existingBody: string, links: BodyLinkRef[]): string {
  const cardLegacy = getMap(getMap(tweetObj, 'card'), 'legacy') || getMap(tweetObj, 'card');
  const bindings = getArr(cardLegacy, 'binding_values');
  if (!bindings.length) return '';

  const kv = new Map<string, string>();
  for (let i = 0; i < bindings.length; i++) {
    const entry = asMap(bindings[i]);
    if (!entry) continue;
    const key = getStr(entry, 'key');
    const valObj = getMap(entry, 'value');
    if (!key || !valObj) continue;
    const strVal = getStr(valObj, 'string_value');
    if (strVal) {
      kv.set(key, decodeHtmlEntities(strVal));
      continue;
    }
    const boolVal = getField(valObj, 'boolean_value');
    if (typeof boolVal === 'boolean') {
      kv.set(key, boolVal ? 'true' : 'false');
    }
  }

  // Poll card: choice1_label..choice4_label (+ optional vote counts).
  const choices: string[] = [];
  let totalVotes = 0;
  const counts: number[] = [];
  for (let c = 1; c <= 4; c++) {
    const label = (kv.get('choice' + c.toString() + '_label') || '').trim();
    if (!label) continue;
    const voteCount = Number(kv.get('choice' + c.toString() + '_count') || '0');
    const validVotes = Number.isFinite(voteCount) && voteCount > 0 ? voteCount : 0;
    choices.push(label);
    counts.push(validVotes);
    totalVotes += validVotes;
  }
  if (choices.length >= 2) {
    const lines: string[] = [];
    for (let i = 0; i < choices.length; i++) {
      const pct = totalVotes > 0 ? ' (' + Math.round((counts[i] * 100) / totalVotes).toString() + '%)' : '';
      lines.push('· ' + choices[i] + pct);
    }
    return lines.join('\n');
  }

  // Link summary card: attach title/domain if not already reflected in body/links.
  const cardTitle = (kv.get('title') || '').trim();
  const cardUrl = (kv.get('card_url') || '').trim();
  const domain = (kv.get('domain') || kv.get('vanity_url') || '').trim();
  if (cardTitle && !existingBody.includes(cardTitle)) {
    const targetUrl = isValidWebLink(cardUrl) ? cardUrl : '';
    const displayLabel = domain ? cardTitle + ' (' + domain + ')' : cardTitle;
    if (targetUrl && !links.some((l: BodyLinkRef) => l.target === targetUrl || l.label === displayLabel)) {
      links.push(new BodyLinkRef(displayLabel, targetUrl));
    }
    return displayLabel;
  }
  return '';
}

function findFallbackTweetText(tweetObj: JsonMap, legacy: JsonMap | null): string {
  const tweetDetails = getMap(tweetObj, 'details');
  const tweetCore = getMap(tweetObj, 'core');
  const contentObj = getMap(tweetObj, 'content');
  const richTextObj = getMap(tweetObj, 'richtext');
  const tweetTextObj = getMap(tweetObj, 'tweet_text');
  const direct = getStr(legacy, 'full_text') ||
    getStr(legacy, 'text') ||
    getStr(tweetDetails, 'full_text') ||
    getStr(tweetDetails, 'text') ||
    getStr(tweetObj, 'full_text') ||
    getStr(tweetObj, 'text') ||
    getStr(tweetCore, 'full_text') ||
    getStr(tweetCore, 'text') ||
    getStr(contentObj, 'full_text') ||
    getStr(contentObj, 'text') ||
    getStr(tweetTextObj, 'text') ||
    getStr(richTextObj, 'text');
  if (direct) return direct;
  // Shallow scan of unknown sub-objects on tweet (excluding author/quote/retweet wrappers) for migrated full_text.
  const keys = Object.keys(tweetObj);
  for (let i = 0; i < keys.length; i++) {
    const k = keys[i];
    if (k === 'core' || k === 'legacy' || k === 'quoted_status_result' || k === 'retweeted_status_result' ||
        k === 'quoted_tweet_results' || k === 'retweeted_tweet_results' ||
        k === 'reposted_tweet_results' || k === 'repost_tweet_results' ||
        k === 'retweeted_status_results' || k === 'retweet_tweet_results' ||
        k === 'views' || k === 'card' || k === 'edit_control' || k === 'unified_card') {
      continue;
    }
    const sub = getMap(tweetObj, k);
    if (!sub) continue;
    const subText = getStr(sub, 'full_text') || getStr(sub, 'text') ||
      getStr(getMap(sub, 'result'), 'full_text') || getStr(getMap(sub, 'result'), 'text');
    if (subText) return subText;
  }
  return '';
}

function findFallbackEntities(tweetObj: JsonMap, legacy: JsonMap | null): JsonMap | null {
  const tweetCore = getMap(tweetObj, 'core');
  const direct = getMap(legacy, 'entities') || getMap(tweetObj, 'entities') || getMap(tweetCore, 'entities');
  if (direct && (getArr(direct, 'urls').length > 0 || getArr(direct, 'media').length > 0)) {
    return direct;
  }
  const keys = Object.keys(tweetObj);
  for (let i = 0; i < keys.length; i++) {
    const k = keys[i];
    if (k === 'core' || k === 'legacy' || k === 'quoted_status_result' || k === 'retweeted_status_result' ||
        k === 'quoted_tweet_results' || k === 'retweeted_tweet_results' ||
        k === 'reposted_tweet_results' || k === 'repost_tweet_results' ||
        k === 'retweeted_status_results' || k === 'retweet_tweet_results' ||
        k === 'views' || k === 'card' || k === 'edit_control' || k === 'unified_card') {
      continue;
    }
    const sub = getMap(tweetObj, k);
    if (!sub) continue;
    const nested = getMap(sub, 'entities') || getMap(sub, 'entity_set') ||
      getMap(getMap(sub, 'result'), 'entities') || getMap(getMap(sub, 'result'), 'entity_set') || sub;
    if (getArr(nested, 'urls').length > 0 || getArr(nested, 'media').length > 0) {
      return nested;
    }
  }
  return direct;
}

function extractBodyAndLinks(
  tweetObj: JsonMap,
  legacy: JsonMap | null,
  quotedId: string = '',
  articleId: string = '',
  articlePreview: string = '',
  mediaShortUrls: string[] = []
): ExtractedBody {
  const noteContainer = getMap(getMap(getMap(tweetObj, 'note_tweet'), 'note_tweet_results'), 'result');
  const noteText = getStr(noteContainer, 'text');
  let rawText = noteText || findFallbackTweetText(tweetObj, legacy);
  const tweetCore = getMap(tweetObj, 'core');
  const tweetDetails = getMap(tweetObj, 'details');
  if (!noteText && rawText) {
    const range = getArr(legacy, 'display_text_range').length >= 2 ?
      getArr(legacy, 'display_text_range') :
      (getArr(tweetDetails, 'display_text_range').length >= 2 ? getArr(tweetDetails, 'display_text_range') :
        (getArr(tweetObj, 'display_text_range').length >= 2 ? getArr(tweetObj, 'display_text_range') : getArr(tweetCore, 'display_text_range')));
    if (range.length >= 2) {
      const start = Number(range[0]);
      if (Number.isFinite(start) && start > 0) {
        const chars = Array.from(rawText);
        if (start < chars.length) {
          rawText = chars.slice(start).join('');
        }
      }
    }
  }
  const fallbackEntities = findFallbackEntities(tweetObj, legacy);
  const entitySet = noteText ? (getMap(noteContainer, 'entity_set') || fallbackEntities) : fallbackEntities;

  const mediaList = getArr(fallbackEntities, 'media');
  for (let i = 0; i < mediaList.length; i++) {
    const m = asMap(mediaList[i]);
    const shortUrl = getStr(m, 'url');
    if (shortUrl && rawText.includes(shortUrl)) {
      rawText = rawText.split(shortUrl).join('');
    }
  }
  for (let i = 0; i < mediaShortUrls.length; i++) {
    const shortUrl = mediaShortUrls[i];
    if (shortUrl && rawText.includes(shortUrl)) {
      rawText = rawText.split(shortUrl).join('');
    }
  }

  const isQuote = !!quotedId || getBool(legacy, 'is_quote_status') ||
    getBool(tweetDetails, 'is_quote_status') ||
    !!getMap(getMap(tweetObj, 'quoted_tweet_results'), 'result');
  const quotePermUrl = getStr(getMap(legacy, 'quoted_status_permalink'), 'url');
  if (isQuote && quotePermUrl && rawText.trimEnd().endsWith(quotePermUrl)) {
    rawText = rawText.trimEnd().slice(0, rawText.trimEnd().length - quotePermUrl.length).trimEnd();
  }
  const rawUrlList = getArr(entitySet, 'urls').length > 0 ?
    getArr(entitySet, 'urls') :
    (getArr(tweetDetails, 'url_entities').length > 0 ? getArr(tweetDetails, 'url_entities') :
      (getArr(tweetDetails, 'urls').length > 0 ? getArr(tweetDetails, 'urls') :
        (getArr(tweetObj, 'url_entities').length > 0 ? getArr(tweetObj, 'url_entities') : getArr(tweetObj, 'urls'))));
  const urlList = rawUrlList;
  const indexed: IndexedUrlEntity[] = [];
  for (let i = 0; i < urlList.length; i++) {
    const u = asMap(urlList[i]);
    if (!u) continue;
    const shortUrl = getStr(u, 'url') || getStr(u, 'short_url') || getStr(u, 'tco_url');
    if (!shortUrl) continue;
    const expanded = getStr(u, 'expanded_url') || getStr(u, 'expanded');
    const display = decodeHtmlEntities(getStr(u, 'display_url') || getStr(u, 'display') || expanded);
    const indices = getArr(u, 'indices');
    const start = indices.length > 0 ? Number(indices[0]) : i;
    indexed.push({ start: Number.isFinite(start) ? start : i, shortUrl, expanded, display });
  }
  indexed.sort((a: IndexedUrlEntity, b: IndexedUrlEntity) => a.start - b.start);

  // Decode HTML entities in rawText BEFORE substituting already-decoded u.display so BodyLinkRef.label matches body 1:1.
  rawText = decodeHtmlEntities(rawText);

  const links: BodyLinkRef[] = [];
  for (let i = 0; i < indexed.length; i++) {
    const u = indexed[i];
    // Strip trailing quote permalink t.co ONLY if it points to an x.com/twitter.com status matching the quote.
    const statusMatch = /^https?:\/\/(?:(?:www|mobile)\.)?(?:x|twitter)\.com\/[^/]+\/status\/(\d{1,24})(?:[/?#]|$)/i.exec(u.expanded);
    const trimmed = rawText.trimEnd();
    if (statusMatch && isQuote && (!quotedId || statusMatch[1] === quotedId) && trimmed.endsWith(u.shortUrl)) {
      rawText = trimmed.slice(0, trimmed.length - u.shortUrl.length).trimEnd();
      continue;
    }
    if (articleId && /\/i\/article\/|\/article\//i.test(u.expanded) && trimmed.endsWith(u.shortUrl)) {
      rawText = trimmed.slice(0, trimmed.length - u.shortUrl.length).trimEnd();
      continue;
    }
    if (u.display && isValidWebLink(u.expanded)) {
      rawText = rawText.split(u.shortUrl).join(u.display);
      links.push(new BodyLinkRef(u.display, u.expanded));
    }
  }

  let body = rawText.trim();
  if (!body && articlePreview) {
    body = decodeHtmlEntities(articlePreview).trim();
  }
  const supplement = extractCardSupplement(tweetObj, body, links);
  if (supplement) {
    // Strip redundant trailing card_url t.co once card title/link is attached.
    const cardLegacy = getMap(getMap(tweetObj, 'card'), 'legacy') || getMap(tweetObj, 'card');
    const cardBindings = getArr(cardLegacy, 'binding_values');
    for (let i = 0; i < cardBindings.length; i++) {
      const b = asMap(cardBindings[i]);
      if (getStr(b, 'key') === 'card_url') {
        const cUrl = getStr(getMap(b, 'value'), 'string_value').trim();
        if (/^https?:\/\/t\.co\/[A-Za-z0-9]+$/.test(cUrl) && body.endsWith(cUrl)) {
          body = body.slice(0, body.length - cUrl.length).trimEnd();
        }
        break;
      }
    }
    body = body ? body + '\n' + supplement : supplement;
  }

  return { body, links };
}

function extractTweetWrapperResult(container: JsonMap | null): JsonMap | null {
  if (!container) return null;
  const res = getMap(container, 'result');
  if (res) return res;
  if (getStr(container, 'rest_id') || getStr(container, '__typename')) return container;
  return null;
}

function extractQuoted(tweetObj: JsonMap): QuotedData | null {
  const quotedWrap = extractTweetWrapperResult(getMap(tweetObj, 'quoted_status_result')) ||
    extractTweetWrapperResult(getMap(tweetObj, 'quoted_tweet_results'));
  const quoted = unwrapTweetResult(quotedWrap);
  if (!quoted) return null;

  const qLegacy = getMap(quoted, 'legacy');
  const id = getStr(quoted, 'rest_id') || getStr(qLegacy, 'id_str');
  if (!/^\d{1,24}$/.test(id)) return null;

  const user = extractUser(quoted);
  const media = extractMedia(quoted, qLegacy);
  const qArticle = getMap(getMap(getMap(quoted, 'article'), 'article_results'), 'result');
  const qArticleId = getStr(qArticle, 'rest_id');
  const qArticleTitle = decodeHtmlEntities(getStr(qArticle, 'title'));
  const qArticlePreview = getStr(qArticle, 'preview_text');
  const textInfo = extractBodyAndLinks(quoted, qLegacy, '', qArticleId, qArticlePreview, media.shortUrls);
  const timeInfo = formatRelativeTime(extractCreatedAtRaw(quoted, qLegacy), id);

  const q = new QuotedData();
  q.id = id;
  q.handle = user.handle;
  q.path = '/' + (user.handle || 'i/web') + '/status/' + id;
  q.name = user.name;
  q.avatar = user.avatar;
  q.verified = user.verified;
  q.time = timeInfo.label;
  q.createdAtMs = timeInfo.ms;
  q.body = textInfo.body;
  q.bodyLinks = textInfo.links;
  if (qArticleId) {
    q.articleTitle = qArticleTitle;
    q.articlePath = '/' + (user.handle || 'i') + '/article/' + qArticleId;
  }
  q.photos = media.photos;
  q.photo = media.photos.length > 0 ? media.photos[0] : '';
  q.photoRatios = media.photoRatios;
  q.video = media.video;
  q.isGif = media.isGif;
  q.videoPoster = media.videoPoster;
  q.videoSources = media.videoSources;
  q.videoRatio = media.videoRatio;
  q.videoDuration = media.videoDuration;
  q.finalizeTokens();
  return q;
}

function findRetweetWrapper(tweet: JsonMap | null, legacy: JsonMap | null): JsonMap | null {
  if (!tweet) return null;
  const details = getMap(tweet, 'details');
  const candidates: Array<JsonMap | null> = [
    getMap(legacy, 'retweeted_status_result'),
    getMap(tweet, 'retweeted_status_result'),
    getMap(tweet, 'retweeted_tweet_results'),
    getMap(tweet, 'reposted_tweet_results'),
    getMap(tweet, 'repost_tweet_results'),
    getMap(tweet, 'retweeted_status_results'),
    getMap(tweet, 'retweet_tweet_results'),
    getMap(details, 'retweeted_status_result'),
    getMap(details, 'retweeted_tweet_results'),
    getMap(details, 'reposted_tweet_results')
  ];
  for (let i = 0; i < candidates.length; i++) {
    const res = extractTweetWrapperResult(candidates[i]);
    if (res) return res;
  }
  const keys = Object.keys(tweet);
  for (let i = 0; i < keys.length; i++) {
    const k = keys[i];
    const low = k.toLowerCase();
    if (!low.includes('retweet') && !low.includes('repost')) continue;
    const res = extractTweetWrapperResult(getMap(tweet, k));
    if (res) return res;
  }
  return null;
}

export function parseTweetResult(rawResult: JsonMap | null, threadGroupId: string = '', fallbackId: string = ''): PostData | null {
  let tweet = unwrapTweetResult(rawResult);
  if (!tweet) return null;

  let legacy = getMap(tweet, 'legacy');
  let context = '';

  // Unwrap Retweet cleanly while rejecting deleted/unavailable retweet tombstones (and ignoring empty `{}` containers!).
  const retweetWrap = findRetweetWrapper(tweet, legacy);
  if (retweetWrap) {
    const retweeted = unwrapTweetResult(retweetWrap);
    if (!retweeted) return null;
    const reposter = extractUser(tweet);
    if (reposter.name) {
      context = reposter.name + ' 转帖';
    }
    tweet = retweeted;
    legacy = getMap(tweet, 'legacy');
  }

  const rawId = getStr(tweet, 'rest_id') ||
    getStr(legacy, 'id_str') ||
    getStr(tweet, 'id_str') ||
    getStr(tweet, 'id') ||
    getStr(getMap(tweet, 'core'), 'rest_id') ||
    fallbackId;
  const id = /^\d{1,24}$/.test(rawId) ? rawId : '';
  if (!id) return null;

  const user = extractUser(tweet);
  const media = extractMedia(tweet, legacy);
  const quoted = extractQuoted(tweet);
  const quotedId = quoted ? quoted.id : (getStr(legacy, 'quoted_status_id_str') || getStr(tweet, 'quoted_status_id_str'));
  const articleResult = getMap(getMap(getMap(tweet, 'article'), 'article_results'), 'result');
  const articleId = getStr(articleResult, 'rest_id');
  const articlePreview = getStr(articleResult, 'preview_text');
  const textInfo = extractBodyAndLinks(tweet, legacy, quotedId, articleId, articlePreview, media.shortUrls);
  const timeInfo = formatRelativeTime(extractCreatedAtRaw(tweet, legacy), id);

  const post = new PostData();
  const tweetDetails = getMap(tweet, 'details');
  const replyToRes = getMap(tweet, 'reply_to_results') || getMap(tweetDetails, 'reply_to_results');
  const replyToUnwrapped = extractTweetWrapperResult(replyToRes) || replyToRes;
  post.id = id;
  post.replyToId = getStr(legacy, 'in_reply_to_status_id_str') ||
    getStr(tweetDetails, 'in_reply_to_status_id_str') ||
    getStr(replyToUnwrapped, 'rest_id') ||
    getStr(replyToRes, 'rest_id');
  post.replyToHandle = getStr(legacy, 'in_reply_to_screen_name') || getStr(tweetDetails, 'in_reply_to_screen_name');
  post.conversationId = getStr(legacy, 'conversation_id_str') || getStr(tweetDetails, 'conversation_id_str');
  post.threadGroupId = threadGroupId;

  post.handle = user.handle;
  post.name = user.name;
  post.avatar = user.avatar;
  post.verified = user.verified;
  post.time = timeInfo.label;
  post.createdAtMs = timeInfo.ms;

  post.body = textInfo.body;
  post.bodyLinks = textInfo.links;
  post.sourceLanguage = getStr(legacy, 'lang');

  if (articleResult) {
    post.articleTitle = decodeHtmlEntities(getStr(articleResult, 'title'));
    post.articlePath = articleId ? '/' + (user.handle || 'i') + '/article/' + articleId : '';
    const coverMedia = getMap(getMap(articleResult, 'cover_media'), 'media_info');
    post.articleCover = getStr(coverMedia, 'original_img_url');
  }

  post.photos = media.photos;
  post.photoRatios = media.photoRatios;
  post.video = media.video;
  post.isGif = media.isGif;
  post.videoPoster = media.videoPoster;
  post.videoSources = media.videoSources;
  post.videoRatio = media.videoRatio;
  post.videoDuration = media.videoDuration;
  post.videoDurationVerified = !!media.videoDuration;

  post.quote = !!quoted || getBool(legacy, 'is_quote_status') || getBool(tweetDetails, 'is_quote_status');
  post.quotedPost = quoted;
  post.context = context;

  const counts = getMap(tweet, 'counts');
  const perspective = getMap(tweet, 'perspective');
  post.replies = formatCompactCount(getNum(legacy, 'reply_count') || getNum(counts, 'reply_count'));
  post.reposts = formatCompactCount(
    (getNum(legacy, 'retweet_count') || getNum(counts, 'retweet_count')) +
    (getNum(legacy, 'quote_count') || getNum(counts, 'quote_count'))
  );
  post.reposted = getBool(legacy, 'retweeted') || getBool(perspective, 'retweeted');
  post.likes = formatCompactCount(getNum(legacy, 'favorite_count') || getNum(counts, 'favorite_count'));
  post.liked = getBool(legacy, 'favorited') || getBool(perspective, 'favorited');
  post.bookmarked = getBool(legacy, 'bookmarked') || getBool(perspective, 'bookmarked');
  post.bookmarks = formatCompactCount(getNum(legacy, 'bookmark_count') || getNum(counts, 'bookmark_count'));
  const viewsObj = getMap(tweet, 'views');
  post.views = formatCompactCount(getNum(viewsObj, 'count'));

  post.finalizeTokens();
  if (!context && /^RT @[A-Za-z0-9_]{1,15}:/.test(post.body)) {
    try {
      const rtKeys = Object.keys(tweet).join(',');
      hilog.warn(0, GQL_TAG, 'UnwrappedRT id=%{public}s tKeys=[%{public}s]', id, rtKeys.slice(0, 260));
    } catch (_) {}
  }
  if ((!post.body && !post.photos.length && !post.video && !post.quotedPost && !post.articlePath) ||
      (!post.photos.length && !post.video && !post.quotedPost && !post.articlePath && post.body.includes('t.co/'))) {
    try {
      const tKeys = Object.keys(tweet).slice(0, 22).join(',');
      const lKeys = legacy ? Object.keys(legacy).slice(0, 18).join(',') : 'none';
      const dKeys = tweetDetails ? Object.keys(tweetDetails).slice(0, 14).join(',') : 'none';
      const cardLeg = getMap(getMap(tweet, 'card'), 'legacy') || getMap(tweet, 'card');
      const cBindings = getArr(cardLeg, 'binding_values');
      const cardKeyNames: string[] = [];
      for (let ci = 0; ci < cBindings.length && cardKeyNames.length < 8; ci++) {
        const ck = getStr(asMap(cBindings[ci]), 'key');
        if (ck) cardKeyNames.push(ck);
      }
      const me2 = getMediaEntities2Array(tweet);
      let me2Diag = '';
      if (me2.length > 0) {
        const firstMe2 = asMap(me2[0]);
        me2Diag = ' me2=' + me2.length.toString() + '{' + (firstMe2 ? Object.keys(firstMe2).slice(0, 8).join(',') : '?') + '}';
      }
      hilog.warn(0, GQL_TAG, 'MediaOrBlank id=%{public}s tKeys=[%{public}s] lKeys=[%{public}s] dKeys=[%{public}s] card=[%{public}s]%{public}s',
        id, tKeys, lKeys, dKeys, cardKeyNames.join(','), me2Diag);
    } catch (_) {}
  }
  return post;
}

function isPromotedItem(itemContent: JsonMap | null, entryId: string): boolean {
  if (entryId.startsWith('promoted-tweet-') || entryId.includes('-promoted-')) return true;
  if (!itemContent) return false;
  const pm = getMap(itemContent, 'promotedMetadata');
  if (pm && Object.keys(pm).length > 0) return true;
  return false;
}

function entryIdFallbackTweetId(entryId: string): string {
  const m = /(?:^|[-_])tweet[-_](\d{1,24})(?:$|[-_])/.exec(entryId || '');
  return m ? m[1] : '';
}

function extractTweetResultFromItemContent(itemContent: JsonMap | null): JsonMap | null {
  if (!itemContent) return null;
  const tr = getMap(itemContent, 'tweet_results') ||
    getMap(itemContent, 'tweetResults') ||
    getMap(itemContent, 'tweet_result') ||
    getMap(itemContent, 'tweetResult');
  if (tr) {
    return getMap(tr, 'result') || getMap(tr, 'tweet') || tr;
  }
  const directTweet = getMap(itemContent, 'tweet');
  if (directTweet) return directTweet;
  const nested = getMap(itemContent, 'content') || getMap(itemContent, 'itemContent');
  if (nested && nested !== itemContent) {
    const ntr = getMap(nested, 'tweet_results') || getMap(nested, 'tweetResults') || getMap(nested, 'tweet_result');
    if (ntr) return getMap(ntr, 'result') || getMap(ntr, 'tweet') || ntr;
  }
  return null;
}

function collectNestedTweetResults(node: Object | null | undefined, out: JsonMap[], depth: number): void {
  if (!node || depth > 4 || typeof node !== 'object' || out.length >= 8) return;
  if (Array.isArray(node)) {
    const arr = node as Object[];
    for (let i = 0; i < arr.length && i < 12; i++) {
      collectNestedTweetResults(arr[i], out, depth + 1);
    }
    return;
  }
  const map = node as JsonMap;
  const tr = getMap(map, 'tweet_results') || getMap(map, 'tweetResults') || getMap(map, 'tweet_result') || getMap(map, 'tweetResult');
  if (tr) {
    const res = getMap(tr, 'result') || getMap(tr, 'tweet') || tr;
    if (res) out.push(res);
    return;
  }
  if (/^\d{15,24}$/.test(getStr(map, 'rest_id')) && (getMap(map, 'legacy') || getMap(map, 'core'))) {
    out.push(map);
    return;
  }
  const keys = Object.keys(map);
  for (let i = 0; i < keys.length; i++) {
    const k = keys[i];
    if (k === 'quoted_status_result' || k === 'retweeted_status_result' ||
        k === 'quoted_tweet_results' || k === 'retweeted_tweet_results' ||
        k === 'reposted_tweet_results' || k === 'repost_tweet_results' ||
        k === 'retweeted_status_results' || k === 'retweet_tweet_results' || k === 'user_results' ||
        k === 'legacy' || k === 'entities' || k === 'extended_entities' || k === 'card' ||
        k === 'promotedMetadata' || k === 'clientEventInfo' || k === 'feedbackInfo') {
      continue;
    }
    collectNestedTweetResults(map[k], out, depth + 1);
  }
}

function findInstructionsRecursive(node: Object | null | undefined, depth: number): Object[] {
  if (!node || depth > 7 || typeof node !== 'object') return [];
  if (Array.isArray(node)) {
    const arr = node as Object[];
    for (let i = 0; i < arr.length && i < 8; i++) {
      const found = findInstructionsRecursive(arr[i], depth + 1);
      if (found.length > 0) return found;
    }
    return [];
  }
  const map = node as JsonMap;
  const direct = getArr(map, 'instructions');
  if (direct.length > 0) {
    for (let i = 0; i < direct.length; i++) {
      const inst = asMap(direct[i]);
      const t = getStr(inst, 'type');
      if (t.startsWith('Timeline') || getArr(inst, 'entries').length > 0) {
        return direct;
      }
    }
  }
  const keys = Object.keys(map);
  for (let i = 0; i < keys.length; i++) {
    const k = keys[i];
    if (k === 'tweet_results' || k === 'user_results' || k === 'legacy' || k === 'entities') continue;
    const found = findInstructionsRecursive(map[k], depth + 1);
    if (found.length > 0) return found;
  }
  return [];
}

function findTimelineInstructions(root: JsonMap): Object[] {
  const data = getMap(root, 'data');
  if (!data) {
    const restTimeline = getMap(root, 'timeline');
    if (restTimeline) {
      const restInst = getArr(restTimeline, 'instructions');
      if (restInst.length > 0) return restInst;
    }
    return [];
  }

  const home = getMap(getMap(data, 'home'), 'home_timeline_urt');
  if (home) return getArr(home, 'instructions');

  const immersive = getMap(getMap(data, 'immersiveMedia'), 'timeline') ||
    getMap(getMap(data, 'immersive_media'), 'timeline') ||
    getMap(getMap(data, 'immersive_timeline'), 'timeline') ||
    getMap(getMap(data, 'video_timeline'), 'timeline');
  if (immersive) {
    const inst = getArr(immersive, 'instructions');
    if (inst.length > 0) return inst;
  }

  const exploreTimeline = getMap(getMap(getMap(getMap(getMap(data, 'explore_page'), 'body'), 'initialTimeline'), 'timeline'), 'timeline');
  if (exploreTimeline) {
    const inst = getArr(exploreTimeline, 'instructions');
    if (inst.length > 0) return inst;
  }

  const detail = getMap(data, 'threaded_conversation_with_injections_v2');
  if (detail) return getArr(detail, 'instructions');

  const search = getMap(getMap(getMap(data, 'search_by_raw_query'), 'search_timeline'), 'timeline');
  if (search) return getArr(search, 'instructions');

  const bookmark = getMap(getMap(data, 'bookmark_timeline_v2'), 'timeline');
  if (bookmark) return getArr(bookmark, 'instructions');

  const userResult = getMap(getMap(data, 'user'), 'result');
  const userTimelineV2 = getMap(getMap(userResult, 'timeline_v2'), 'timeline');
  if (userTimelineV2) return getArr(userTimelineV2, 'instructions');
  const userTimeline = getMap(getMap(userResult, 'timeline'), 'timeline');
  if (userTimeline) return getArr(userTimeline, 'instructions');

  const generic = getMap(getMap(data, 'timeline_by_id'), 'timeline');
  if (generic) return getArr(generic, 'instructions');

  return findInstructionsRecursive(data, 0);
}

export function parseProfileFromUserResult(userResult: JsonMap | null): ProfileData | null {
  if (!userResult) return null;
  const unwrapped = getMap(getMap(userResult, 'user'), 'result') ||
    getMap(getMap(userResult, 'user_result_by_screen_name'), 'result') ||
    getMap(getMap(userResult, 'user_results'), 'result') ||
    userResult;
  const legacy = getMap(unwrapped, 'legacy');
  const core = getMap(unwrapped, 'core');
  const handle = getStr(core, 'screen_name') || getStr(legacy, 'screen_name');
  if (!handle) return null;

  const p = new ProfileData();
  p.userId = getStr(unwrapped, 'rest_id');
  p.handle = handle;
  p.name = getStr(core, 'name') || getStr(legacy, 'name') || '@' + handle;
  const profileBio = getMap(unwrapped, 'profile_bio');
  let rawBio = getStr(legacy, 'description') || getStr(profileBio, 'description');
  const descUrls = getArr(getMap(getMap(legacy, 'entities'), 'description'), 'urls').length > 0
    ? getArr(getMap(getMap(legacy, 'entities'), 'description'), 'urls')
    : getArr(getMap(getMap(profileBio, 'entities'), 'description'), 'urls');
  for (let i = 0; i < descUrls.length; i++) {
    const u = asMap(descUrls[i]);
    if (!u) continue;
    const shortUrl = getStr(u, 'url');
    const display = getStr(u, 'display_url') || getStr(u, 'expanded_url');
    if (shortUrl && display && rawBio.includes(shortUrl)) {
      rawBio = rawBio.split(shortUrl).join(display);
    }
  }
  p.bio = decodeHtmlEntities(rawBio);
  const avatarObj = getMap(unwrapped, 'avatar');
  p.avatar = (getStr(avatarObj, 'image_url') || getStr(legacy, 'profile_image_url_https'))
    .replace('_normal.', '_400x400.');
  const bannerObj = getMap(unwrapped, 'banner');
  p.banner = getStr(legacy, 'profile_banner_url') || getStr(bannerObj, 'image_url');
  p.verified = getBool(unwrapped, 'is_blue_verified') || getBool(legacy, 'verified');
  const relPersp = getMap(unwrapped, 'relationship_perspectives');
  p.isFollowing = getBool(relPersp, 'following') || getBool(legacy, 'following');
  p.followedBy = getBool(relPersp, 'followed_by') || getBool(legacy, 'followed_by');
  p.isMuting = getBool(relPersp, 'muting') || getBool(legacy, 'muting');
  p.isBlocking = getBool(relPersp, 'blocking') || getBool(legacy, 'blocking');
  p.location = getStr(getMap(unwrapped, 'location'), 'location') || getStr(legacy, 'location');
  const relCounts = getMap(unwrapped, 'relationship_counts');
  const hasFollowingCount = getField(legacy, 'friends_count') !== undefined || getField(relCounts, 'following') !== undefined;
  const hasFollowersCount = getField(legacy, 'followers_count') !== undefined || getField(relCounts, 'followers') !== undefined;
  p.following = hasFollowingCount ? (formatCompactCount(getNum(legacy, 'friends_count') || getNum(relCounts, 'following')) || '0') : '';
  p.followers = hasFollowersCount ? (formatCompactCount(getNum(legacy, 'followers_count') || getNum(relCounts, 'followers')) || '0') : '';
  p.followersPath = '/' + handle + '/followers';
  p.aboutPath = '/' + handle + '/about';
  p.editPath = '/settings/profile';
  const legacyUrls = getArr(getMap(getMap(legacy, 'entities'), 'url'), 'urls');
  const bioUrls = getArr(getMap(getMap(profileBio, 'entities'), 'url'), 'urls');
  const urls = legacyUrls.length > 0 ? legacyUrls : bioUrls;
  if (urls.length > 0) {
    const firstUrl = asMap(urls[0]);
    p.website = getStr(firstUrl, 'display_url');
    p.websiteUrl = getStr(firstUrl, 'expanded_url');
  }
  const createdMs = getNum(core, 'created_at_ms');
  const created = getStr(core, 'created_at') || getStr(legacy, 'created_at');
  if (createdMs > 0) {
    const d = new Date(createdMs);
    if (Number.isFinite(d.getTime())) {
      p.joined = d.getFullYear().toString() + '-' + (d.getMonth() + 1).toString();
    }
  } else if (created) {
    const d = new Date(Date.parse(created));
    if (Number.isFinite(d.getTime())) {
      p.joined = d.getFullYear().toString() + '-' + (d.getMonth() + 1).toString();
    }
  }
  p.tabs = ['with_replies', 'media', 'likes'];
  return p;
}

export function parseTimelineGraphQL(op: string, rawJson: string): TimelineBatch | null {
  let parsed: JsonMap | null = null;
  try {
    parsed = asMap(JSON.parse(rawJson) as Object);
  } catch (_) {
    return null;
  }
  if (!parsed) return null;

  const batch = new TimelineBatch(op);

  if (op === 'UserByScreenName' || op === 'UserByRestId' || op === 'ProfileSpotlightsQuery') {
    const data = getMap(parsed, 'data');
    const userRes = getMap(getMap(data, 'user'), 'result') ||
      getMap(getMap(data, 'user_result_by_screen_name'), 'result');
    batch.profile = parseProfileFromUserResult(userRes);
    return batch.profile ? batch : null;
  }

  const isUserTimeline = op.startsWith('User') || op === 'Likes';
  const isAuthoredUserTimeline = op.startsWith('User') && op !== 'UserLikes';
  if (isUserTimeline) {
    const data = getMap(parsed, 'data');
    const directUser = getMap(getMap(data, 'user'), 'result') ||
      getMap(getMap(data, 'user_result_by_screen_name'), 'result');
    const directProfile = parseProfileFromUserResult(directUser);
    if (directProfile) batch.profile = directProfile;
  }

  const instructions = findTimelineInstructions(parsed);
  if (!instructions.length) return batch.profile ? batch : null;

  const seen = new Set<string>();
  const seenUsers = new Set<string>();
  const seenAuthors = new Set<string>();
  const pushAuthor = (userRes: JsonMap | null): ProfileData | null => {
    const profile = parseProfileFromUserResult(userRes);
    if (!profile || !profile.handle) return null;
    const key = profile.handle.toLowerCase();
    if (!seenAuthors.has(key)) {
      seenAuthors.add(key);
      batch.authors.push(profile);
    }
    return profile;
  };
  const harvestTweetAuthors = (rawTweetRes: JsonMap | null): void => {
    const unwrapped = unwrapTweetResult(rawTweetRes);
    if (!unwrapped) return;
    pushAuthor(getMap(getMap(getMap(unwrapped, 'core'), 'user_results'), 'result'));
    const rt = unwrapTweetResult(findRetweetWrapper(unwrapped, getMap(unwrapped, 'legacy')));
    if (rt) {
      pushAuthor(getMap(getMap(getMap(rt, 'core'), 'user_results'), 'result'));
      const rtQuoted = unwrapTweetResult(
        extractTweetWrapperResult(getMap(rt, 'quoted_status_result')) ||
        extractTweetWrapperResult(getMap(rt, 'quoted_tweet_results'))
      );
      if (rtQuoted) {
        pushAuthor(getMap(getMap(getMap(rtQuoted, 'core'), 'user_results'), 'result'));
      }
    }
    const quoted = unwrapTweetResult(
      extractTweetWrapperResult(getMap(unwrapped, 'quoted_status_result')) ||
      extractTweetWrapperResult(getMap(unwrapped, 'quoted_tweet_results'))
    );
    if (quoted) {
      pushAuthor(getMap(getMap(getMap(quoted, 'core'), 'user_results'), 'result'));
    }
  };
  const pushPost = (post: PostData | null): void => {
    if (!post || !post.id || seen.has(post.id)) return;
    seen.add(post.id);
    batch.posts.push(post);
  };
  const pushUser = (userRes: JsonMap | null): void => {
    const profile = parseProfileFromUserResult(userRes);
    if (!profile || !profile.handle) return;
    const key = profile.handle.toLowerCase();
    if (seenUsers.has(key)) return;
    seenUsers.add(key);
    batch.users.push(profile);
    if (!seenAuthors.has(key)) {
      seenAuthors.add(key);
      batch.authors.push(profile);
    }
  };
  let diagTotalEntries = 0;
  let diagCursors = 0;
  let diagPromoted = 0;
  let diagDropped = 0;
  const diagDropSamples: string[] = [];
  const recordDropSample = (entryId: string, entryType: string, content: JsonMap | null, itemContent: JsonMap | null, why: string): void => {
    diagDropped++;
    if (diagDropSamples.length >= 4) return;
    const eidPrefix = (entryId || '').replace(/\d+/g, '#').slice(0, 24);
    const cKeys = content ? Object.keys(content).slice(0, 6).join(',') : 'none';
    const icKeys = itemContent ? Object.keys(itemContent).slice(0, 6).join(',') : 'none';
    const trObj = itemContent ? (getMap(itemContent, 'tweet_results') || getMap(itemContent, 'tweetResults')) : null;
    const trRes = trObj ? getMap(trObj, 'result') : null;
    const trType = trRes ? (getStr(trRes, '__typename') || Object.keys(trRes).slice(0, 4).join(',')) : (trObj ? Object.keys(trObj).slice(0, 4).join(',') : 'none');
    diagDropSamples.push(eidPrefix + '|' + (entryType || '?') + '|c:' + cKeys + '|ic:' + icKeys + '|tr:' + trType + '|' + why);
  };

  const ingestItemContent = (itemContent: JsonMap | null, entryId: string, groupId: string = ''): boolean => {
    if (!itemContent) return false;
    if (isPromotedItem(itemContent, entryId)) {
      diagPromoted++;
      return true;
    }
    const tweetRes = extractTweetResultFromItemContent(itemContent);
    if (tweetRes) {
      harvestTweetAuthors(tweetRes);
      // On UserTweets/UserMedia/etc. (NOT Likes!), if X's Redux cache skipped UserByScreenName,
      // extract full ProfileData directly from the authored tweet's core.user_results.result!
      if (isAuthoredUserTimeline && !batch.profile) {
        const unwrappedTweet = unwrapTweetResult(tweetRes);
        const tLegacy = getMap(unwrappedTweet, 'legacy');
        const isRetweet = !!findRetweetWrapper(unwrappedTweet, tLegacy);
        if (!isRetweet && unwrappedTweet) {
          const authorUser = getMap(getMap(getMap(unwrappedTweet, 'core'), 'user_results'), 'result');
          const extracted = parseProfileFromUserResult(authorUser);
          if (extracted) batch.profile = extracted;
        }
      }
      const post = parseTweetResult(tweetRes, groupId, entryIdFallbackTweetId(entryId));
      const socialCtx = getStr(getMap(itemContent, 'socialContext'), 'text');
      if (post && socialCtx && !post.context) post.context = socialCtx;
      if (post) {
        pushPost(post);
        return true;
      }
      return false;
    }
    const userRes = getMap(getMap(itemContent, 'user_results'), 'result');
    if (userRes) {
      pushUser(userRes);
      return true;
    }
    return false;
  };

  for (let i = 0; i < instructions.length; i++) {
    const inst = asMap(instructions[i]);
    if (!inst) continue;
    const instType = getStr(inst, 'type') || getStr(inst, '__typename');

    if (instType === 'TimelinePinEntry' || instType === 'TimelineReplaceEntry') {
      const entry = getMap(inst, 'entry');
      const entryId = getStr(entry, 'entryId');
      const content = getMap(entry, 'content');
      const repType = getStr(content, 'entryType') || getStr(content, '__typename');
      if (repType === 'TimelineTimelineCursor' || repType === 'TimelineCursor' || entryId.startsWith('cursor-')) {
        const cursorType = getStr(content, 'cursorType') || getStr(content, 'cursor_type');
        const value = getStr(content, 'value');
        if (cursorType === 'Bottom' && value) batch.bottomCursor = value;
        else if (cursorType === 'Top' && value) batch.topCursor = value;
        continue;
      }
      const itemContent = getMap(content, 'itemContent') || getMap(content, 'content');
      if (itemContent && !isPromotedItem(itemContent, entryId)) {
        const tweetRes = extractTweetResultFromItemContent(itemContent);
        harvestTweetAuthors(tweetRes);
        const post = parseTweetResult(tweetRes, '', entryIdFallbackTweetId(entryId));
        if (post) {
          if (instType === 'TimelinePinEntry') post.context = post.context || '已置顶';
          pushPost(post);
        }
      }
      continue;
    }

    // Properly handle TimelineAddToModule pagination (e.g. Profile Media grid / conversations)!
    if (instType === 'TimelineAddToModule') {
      const moduleItems = getArr(inst, 'moduleItems');
      const moduleKey = getStr(inst, 'moduleEntryId') || ('addmod-' + i.toString());
      const isConversation = moduleKey.includes('conversation');
      for (let m = 0; m < moduleItems.length; m++) {
        const row = asMap(moduleItems[m]);
        if (!row) continue;
        const rowEntryId = getStr(row, 'entryId');
        const rowItem = getMap(row, 'item');
        const itemContent = getMap(rowItem, 'itemContent') || getMap(rowItem, 'content') || getMap(row, 'itemContent');
        ingestItemContent(itemContent, rowEntryId, isConversation ? moduleKey : '');
      }
      continue;
    }

    const entries = getArr(inst, 'entries');
    diagTotalEntries += entries.length;
    for (let e = 0; e < entries.length; e++) {
      const entry = asMap(entries[e]);
      if (!entry) continue;
      const entryId = getStr(entry, 'entryId');
      const content = getMap(entry, 'content');
      if (!content) continue;
      const entryType = getStr(content, 'entryType') || getStr(content, '__typename');

      if (entryType === 'TimelineTimelineCursor' || entryType === 'TimelineCursor' ||
          entryId.startsWith('cursor-')) {
        diagCursors++;
        const cursorType = getStr(content, 'cursorType') || getStr(content, 'cursor_type');
        const value = getStr(content, 'value');
        if (cursorType === 'Bottom') batch.bottomCursor = value;
        else if (cursorType === 'Top') batch.topCursor = value;
        continue;
      }

      if (entryId.startsWith('promoted-tweet-') || entryId.includes('-promoted-')) {
        diagPromoted++;
        continue;
      }

      const directItemContent = getMap(content, 'itemContent') ||
        getMap(getMap(content, 'item'), 'itemContent') ||
        getMap(getMap(content, 'item'), 'content') ||
        getMap(content, 'content') ||
        (getMap(content, 'tweet_results') || getMap(content, 'tweetResults') ? content : null);
      if (directItemContent) {
        const handled = ingestItemContent(directItemContent, entryId);
        if (!handled) {
          recordDropSample(entryId, entryType, content, directItemContent, 'itemUnparsed');
        }
        continue;
      }

      const moduleItems = getArr(content, 'items').length > 0 ?
        getArr(content, 'items') : getArr(content, 'moduleItems');
      if (moduleItems.length > 0) {
        const moduleGroupId = entryId || ('mod-' + i.toString() + '-' + e.toString());
        const isConversation = entryId.includes('conversation') ||
          getStr(content, 'displayType') === 'VerticalConversation';
        let anyHandled = false;
        for (let k = 0; k < moduleItems.length; k++) {
          const row = asMap(moduleItems[k]);
          if (!row) continue;
          const rowEntryId = getStr(row, 'entryId');
          const rowItem = getMap(row, 'item');
          const itemContent = getMap(rowItem, 'itemContent') ||
            getMap(rowItem, 'content') ||
            getMap(row, 'itemContent') ||
            getMap(row, 'content');
          if (ingestItemContent(itemContent, rowEntryId || entryId, isConversation ? moduleGroupId : '')) {
            anyHandled = true;
          }
        }
        if (!anyHandled && !entryId.startsWith('who-to-follow-') && !entryId.startsWith('who-to-subscribe-')) {
          recordDropSample(entryId, entryType, content, null, 'modEmpty');
        }
        continue;
      }

      // Structural fallback: recover organic tweets even if X wrapped them in a newly-named URT container.
      if (!entryId.startsWith('who-to-follow-') && !entryId.startsWith('who-to-subscribe-') &&
          !entryId.startsWith('messageprompt-') && !entryId.startsWith('inline-prompt-')) {
        const recovered: JsonMap[] = [];
        collectNestedTweetResults(content, recovered, 0);
        let recoveredCount = 0;
        for (let r = 0; r < recovered.length; r++) {
          harvestTweetAuthors(recovered[r]);
          const post = parseTweetResult(recovered[r], '', entryIdFallbackTweetId(entryId));
          if (post) {
            pushPost(post);
            recoveredCount++;
          }
        }
        if (recoveredCount === 0) {
          recordDropSample(entryId, entryType, content, null, 'unmatched');
        }
      }
    }
  }

  if ((op === 'HomeTimeline' || op === 'HomeLatestTimeline') && rawJson.length > 30000 && batch.posts.length < 10) {
    try {
      const instTypes = instructions.map((x: Object) => getStr(asMap(x), 'type') || '?').join(',');
      hilog.warn(0, GQL_TAG,
        'LowYield op=%{public}s len=%{public}d inst=[%{public}s] ent=%{public}d cur=%{public}d pro=%{public}d ok=%{public}d drop=%{public}d smp=%{public}s',
        op, rawJson.length, instTypes, diagTotalEntries, diagCursors, diagPromoted, batch.posts.length,
        diagDropped, diagDropSamples.join(' ;; '));
    } catch (_) {}
  }

  const linked = linkFeedThreads(batch.posts);
  batch.posts.splice(0, batch.posts.length, ...linked);
  return batch;
}

function entryContainsTweetId(entry: JsonMap | null, targetId: string): boolean {
  if (!entry || !targetId) return false;
  const eid = getStr(entry, 'entryId');
  if (eid === 'tweet-' + targetId) return true;
  const content = getMap(entry, 'content');
  if (!content) return false;
  const itemContent = getMap(content, 'itemContent') ||
    getMap(getMap(content, 'item'), 'itemContent') ||
    getMap(getMap(content, 'item'), 'content') ||
    getMap(content, 'content');
  if (itemContent) {
    const t = unwrapTweetResult(extractTweetResultFromItemContent(itemContent));
    const tid = getStr(t, 'rest_id') || getStr(getMap(t, 'legacy'), 'id_str');
    if (tid === targetId) return true;
  }
  const items = getArr(content, 'items').length > 0 ? getArr(content, 'items') : getArr(content, 'moduleItems');
  for (let k = 0; k < items.length; k++) {
    const row = asMap(items[k]);
    const rowItem = getMap(row, 'item');
    const ic = getMap(rowItem, 'itemContent') || getMap(rowItem, 'content') ||
      getMap(row, 'itemContent') || getMap(row, 'content');
    const t = unwrapTweetResult(extractTweetResultFromItemContent(ic));
    const tid = getStr(t, 'rest_id') || getStr(getMap(t, 'legacy'), 'id_str');
    if (tid === targetId) return true;
  }
  return false;
}

export function parseTweetByRestIdGraphQL(rawJson: string): PostData | null {
  let parsed: JsonMap | null = null;
  try {
    parsed = asMap(JSON.parse(rawJson) as Object);
  } catch (_) {
    return null;
  }
  const data = getMap(parsed, 'data');
  if (!data) return null;
  const tr = getMap(data, 'tweetResult') || getMap(data, 'tweet_result') ||
    getMap(data, 'tweet_results') || getMap(data, 'tweetResults');
  const rawTweet = extractTweetWrapperResult(tr);
  return parseTweetResult(rawTweet);
}

/**
 * Parses X's TweetDetail (`threaded_conversation_with_injections_v2`) into a strictly
 * deduplicated ThreadData (ancestors + focal + parent-child nested replies).
 * Pre-scans THIS payload for focalId regardless of whether `existing.focal` was pre-seeded!
 */
export function parseTweetDetailGraphQL(focalId: string, rawJson: string, existing?: ThreadData | null): ThreadData | null {
  let parsed: JsonMap | null = null;
  try {
    parsed = asMap(JSON.parse(rawJson) as Object);
  } catch (_) {
    return null;
  }
  if (!parsed) return null;

  const instructions = findTimelineInstructions(parsed);
  if (!instructions.length) return null;

  const focalBox: PostData[] = [];
  // Determine whether THIS incoming payload contains the focal tweet (independent of existing.focal!).
  let focalPresent = false;
  if (focalId) {
    for (let i = 0; i < instructions.length && !focalPresent; i++) {
      const inst = asMap(instructions[i]);
      const entries = getArr(inst, 'entries');
      for (let e = 0; e < entries.length; e++) {
        if (entryContainsTweetId(asMap(entries[e]), focalId)) {
          focalPresent = true;
          break;
        }
      }
    }
  }
  let seenFocal = focalId ? !focalPresent : !!(existing && existing.focal);

  const ancestors: PostData[] = [];
  const rawReplies: PostData[] = [];
  const moduleGroups = new Map<string, string[]>();
  let bottomCursor = '';

  const ingestDetailPost = (post: PostData, entryId: string, moduleIds: string[] | null = null): void => {
    if (post.id === focalId || (!focalId && !seenFocal && entryId === 'tweet-' + post.id)) {
      focalBox[0] = post;
      seenFocal = true;
    } else if (!seenFocal && !entryId.startsWith('conversationthread-')) {
      ancestors.push(post);
    } else {
      if (moduleIds) moduleIds.push(post.id);
      rawReplies.push(post);
    }
  };

  for (let i = 0; i < instructions.length; i++) {
    const inst = asMap(instructions[i]);
    if (!inst) continue;
    const instType = getStr(inst, 'type');

    if (instType === 'TimelineReplaceEntry') {
      const entry = getMap(inst, 'entry');
      const entryId = getStr(entry, 'entryId');
      const content = getMap(entry, 'content');
      const itemContent = getMap(content, 'itemContent') || getMap(content, 'content');
      if (!isPromotedItem(itemContent, entryId)) {
        const post = parseTweetResult(extractTweetResultFromItemContent(itemContent), '', entryIdFallbackTweetId(entryId));
        if (post) ingestDetailPost(post, entryId);
      }
      continue;
    }

    if (instType === 'TimelineAddToModule') {
      const moduleKey = getStr(inst, 'moduleEntryId') || ('addmod-' + i.toString());
      const moduleItems = getArr(inst, 'moduleItems');
      const ids: string[] = moduleGroups.get(moduleKey) || [];
      for (let m = 0; m < moduleItems.length; m++) {
        const row = asMap(moduleItems[m]);
        const rowEntryId = getStr(row, 'entryId');
        const rowItem = getMap(row, 'item');
        const itemContent = getMap(rowItem, 'itemContent') || getMap(rowItem, 'content') ||
          getMap(row, 'itemContent') || getMap(row, 'content');
        if (isPromotedItem(itemContent, rowEntryId)) continue;
        const post = parseTweetResult(
          extractTweetResultFromItemContent(itemContent), moduleKey, entryIdFallbackTweetId(rowEntryId)
        );
        if (post) {
          ids.push(post.id);
          rawReplies.push(post);
        }
      }
      if (ids.length > 0) moduleGroups.set(moduleKey, ids);
      continue;
    }

    const entries = getArr(inst, 'entries');
    for (let e = 0; e < entries.length; e++) {
      const entry = asMap(entries[e]);
      if (!entry) continue;
      const entryId = getStr(entry, 'entryId');
      const content = getMap(entry, 'content');
      if (!content) continue;
      const entryType = getStr(content, 'entryType') || getStr(content, '__typename');

      if (entryType === 'TimelineTimelineCursor' || entryType === 'TimelineCursor' || entryId.startsWith('cursor-')) {
        const cursorType = getStr(content, 'cursorType') || getStr(content, 'cursor_type');
        if (cursorType === 'Bottom' || cursorType === 'ShowMore' || cursorType === 'ShowMoreThreads') {
          bottomCursor = getStr(content, 'value');
        }
        continue;
      }

      if (entryId.startsWith('promoted-tweet-') || entryId.includes('-promoted-')) continue;

      const directItemContent = getMap(content, 'itemContent') ||
        getMap(getMap(content, 'item'), 'itemContent') ||
        getMap(getMap(content, 'item'), 'content') ||
        getMap(content, 'content') ||
        (getMap(content, 'tweet_results') || getMap(content, 'tweetResults') ? content : null);
      if (directItemContent) {
        if (isPromotedItem(directItemContent, entryId)) continue;
        const post = parseTweetResult(
          extractTweetResultFromItemContent(directItemContent), '', entryIdFallbackTweetId(entryId)
        );
        if (post) ingestDetailPost(post, entryId);
        continue;
      }

      const items = getArr(content, 'items').length > 0 ? getArr(content, 'items') : getArr(content, 'moduleItems');
      if (items.length > 0) {
        const moduleKey = entryId || ('thread-' + i.toString() + '-' + e.toString());
        const ids: string[] = moduleGroups.get(moduleKey) || [];
        for (let k = 0; k < items.length; k++) {
          const row = asMap(items[k]);
          const rowEntryId = getStr(row, 'entryId');
          const rowItem = getMap(row, 'item');
          const itemContent = getMap(rowItem, 'itemContent') || getMap(rowItem, 'content') ||
            getMap(row, 'itemContent') || getMap(row, 'content');
          if (isPromotedItem(itemContent, rowEntryId || entryId)) continue;
          const post = parseTweetResult(
            extractTweetResultFromItemContent(itemContent), moduleKey, entryIdFallbackTweetId(rowEntryId || entryId)
          );
          if (post) ingestDetailPost(post, entryId, ids);
        }
        if (ids.length > 0) moduleGroups.set(moduleKey, ids);
        continue;
      }

      // Structural fallback for newly-named URT detail containers.
      if (!entryId.startsWith('who-to-follow-') && !entryId.startsWith('messageprompt-')) {
        const recovered: JsonMap[] = [];
        collectNestedTweetResults(content, recovered, 0);
        for (let r = 0; r < recovered.length; r++) {
          const post = parseTweetResult(recovered[r], '', entryIdFallbackTweetId(entryId));
          if (post) ingestDetailPost(post, entryId);
        }
      }
    }
  }

  const focal: PostData | null = focalBox.length > 0 ? focalBox[0] : null;
  const effectiveFocalId = focal ? focal.id : focalId;
  if (!effectiveFocalId && !rawReplies.length) return null;

  const thread = buildDeduplicatedThread(effectiveFocalId, focal, ancestors, rawReplies, moduleGroups, existing);
  thread.bottomCursor = bottomCursor;
  return thread;
}
