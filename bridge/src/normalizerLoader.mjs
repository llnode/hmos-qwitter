import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { stripTypeScriptTypes } from 'node:module';
import vm from 'node:vm';

const __dirname = dirname(fileURLToPath(import.meta.url));
const SHARED_DIR = join(__dirname, '..', 'shared');

function loadEtsModule(filename, deps = {}) {
  const src = readFileSync(join(SHARED_DIR, filename), 'utf8');
  let js = stripTypeScriptTypes(src, { mode: 'transform' });
  js = js
    .replace(/import\s+\{([^}]+)\}\s+from\s+['"]([^'"]+)['"];?/g, (_m, names, spec) => {
      return `const {${names}} = __require(${JSON.stringify(spec)});`;
    })
    .replace(/export\s+type\s+[^;]+;/g, '')
    .replace(/export\s+interface\s+\w+\s*\{[\s\S]*?\}/g, '')
    .replace(/export\s+const\s+(\w+)/g, 'const $1')
    .replace(/export\s+function\s+(\w+)/g, 'function $1')
    .replace(/export\s+class\s+(\w+)/g, 'class $1');

  const exportNames = Array.from(
    src.matchAll(/export\s+(?:class|function|const)\s+(\w+)/g),
    (m) => m[1]
  );
  const uniqueExports = Array.from(new Set(exportNames));
  js += '\n' + uniqueExports.map((n) => `exports.${n} = ${n};`).join('\n');

  const exports = {};
  const ctx = {
    exports,
    __require: (spec) => {
      if (deps[spec]) return deps[spec];
      throw new Error(`Unmocked import "${spec}" in ${filename}`);
    },
    Date,
    Math,
    Number,
    String,
    Array,
    Object,
    Set,
    Map,
    JSON,
    RegExp,
    Error,
    URL,
    URLSearchParams,
    encodeURIComponent,
    decodeURIComponent,
    isFinite,
    isNaN,
    parseInt,
    parseFloat,
    console,
  };
  vm.runInNewContext(js, ctx, { filename });
  return exports;
}

const hilogStub = {
  hilog: {
    info: () => {},
    warn: () => {},
    error: () => {},
    debug: () => {},
  },
};

let cached = null;

export function getNormalizers() {
  if (cached) return cached;
  const TextTokenizer = loadEtsModule('TextTokenizer.ets');
  const FeedModels = loadEtsModule('FeedModels.ets', {
    './TextTokenizer': TextTokenizer,
  });
  const VideoQuality = loadEtsModule('VideoQuality.ets');
  const GraphQLNormalizer = loadEtsModule('GraphQLNormalizer.ets', {
    '@kit.PerformanceAnalysisKit': hilogStub,
    './FeedModels': FeedModels,
    './TextTokenizer': TextTokenizer,
    '../web/VideoQuality': VideoQuality,
  });
  const NotificationsNormalizer = loadEtsModule('NotificationsNormalizer.ets', {
    './FeedModels': FeedModels,
    './GraphQLNormalizer': GraphQLNormalizer,
    './TextTokenizer': TextTokenizer,
  });
  const DirectMessageNormalizer = loadEtsModule('DirectMessageNormalizer.ets');
  const xNetHookScript = readFileSync(join(SHARED_DIR, 'x-net-hook.js'), 'utf8');
  const readInboxScript = readFileSync(join(SHARED_DIR, 'read-inbox.js'), 'utf8');
  const writeComposerScript = readFileSync(join(SHARED_DIR, 'write-composer.js'), 'utf8');

  cached = {
    TextTokenizer,
    FeedModels,
    VideoQuality,
    GraphQLNormalizer,
    NotificationsNormalizer,
    DirectMessageNormalizer,
    xNetHookScript,
    readInboxScript,
    writeComposerScript,
  };
  return cached;
}

export function hydratePostInstance(raw, FeedModels) {
  if (!raw || typeof raw !== 'object') return null;
  if (typeof raw.clone === 'function') return raw;
  const fm = FeedModels || getNormalizers().FeedModels;
  const tm = getNormalizers().TextTokenizer;
  const p = new fm.PostData();
  const hydrateLinks = (arr) => {
    if (!Array.isArray(arr)) return [];
    const out = [];
    for (const item of arr) {
      if (!item || typeof item !== 'object') continue;
      const label = typeof item.label === 'string' ? item.label : (typeof item.display === 'string' ? item.display : '');
      const target = typeof item.target === 'string' ? item.target : (typeof item.url === 'string' ? item.url : '');
      if (label && target) out.push(new tm.BodyLinkRef(label, target));
    }
    return out;
  };
  p.id = String(raw.id || '');
  p.rev = Number(raw.rev) || 0;
  p.partial = Boolean(raw.partial);
  p.replyToId = String(raw.replyToId || '');
  p.replyToHandle = String(raw.replyToHandle || '');
  p.conversationId = String(raw.conversationId || '');
  p.threadGroupId = String(raw.threadGroupId || '');
  p.connectedAbove = Boolean(raw.connectedAbove);
  p.connectedBelow = Boolean(raw.connectedBelow);
  p.handle = String(raw.handle || '');
  p.name = String(raw.name || '');
  p.avatar = String(raw.avatar || '');
  p.verified = Boolean(raw.verified);
  p.time = String(raw.time || '');
  p.createdAtMs = Number(raw.createdAtMs) || 0;
  p.body = String(raw.body || '');
  p.truncated = Boolean(raw.truncated);
  p.bodyLinks = hydrateLinks(raw.bodyLinks);
  p.translation = String(raw.translation || '');
  p.translationLanguage = String(raw.translationLanguage || '');
  p.sourceLanguage = String(raw.sourceLanguage || '');
  p.articlePath = String(raw.articlePath || '');
  p.articleTitle = String(raw.articleTitle || '');
  p.articleCover = String(raw.articleCover || '');
  p.photos = Array.isArray(raw.photos) ? raw.photos.slice() : [];
  p.photoRatios = Array.isArray(raw.photoRatios) ? raw.photoRatios.slice() : [];
  p.video = Boolean(raw.video);
  p.isGif = Boolean(raw.isGif);
  p.videoPoster = String(raw.videoPoster || '');
  p.videoSources = Array.isArray(raw.videoSources) ? raw.videoSources.slice() : [];
  p.videoRatio = Number(raw.videoRatio) || 0;
  p.videoDuration = String(raw.videoDuration || '');
  p.videoDurationVerified = Boolean(raw.videoDurationVerified);
  p.quote = Boolean(raw.quote);
  if (raw.quotedPost && typeof raw.quotedPost === 'object') {
    const rq = raw.quotedPost;
    const q = new fm.QuotedData();
    q.id = String(rq.id || '');
    q.path = String(rq.path || '');
    q.handle = String(rq.handle || '');
    q.name = String(rq.name || '');
    q.avatar = String(rq.avatar || '');
    q.verified = Boolean(rq.verified);
    q.time = String(rq.time || '');
    q.createdAtMs = Number(rq.createdAtMs) || 0;
    q.body = String(rq.body || '');
    q.truncated = Boolean(rq.truncated);
    q.bodyLinks = hydrateLinks(rq.bodyLinks);
    q.photo = String(rq.photo || '');
    q.photos = Array.isArray(rq.photos) ? rq.photos.slice() : [];
    q.photoRatios = Array.isArray(rq.photoRatios) ? rq.photoRatios.slice() : [];
    q.video = Boolean(rq.video);
    q.isGif = Boolean(rq.isGif);
    q.videoPoster = String(rq.videoPoster || '');
    q.videoSources = Array.isArray(rq.videoSources) ? rq.videoSources.slice() : [];
    q.videoRatio = Number(rq.videoRatio) || 0;
    q.videoDuration = String(rq.videoDuration || '');
    q.articlePath = String(rq.articlePath || '');
    q.articleTitle = String(rq.articleTitle || '');
    q.finalizeTokens();
    p.quotedPost = q;
  }
  p.context = String(raw.context || '');
  p.replies = String(raw.replies || '');
  p.reposts = String(raw.reposts || '');
  p.reposted = Boolean(raw.reposted);
  p.likes = String(raw.likes || '');
  p.liked = Boolean(raw.liked);
  p.bookmarked = Boolean(raw.bookmarked);
  p.bookmarks = String(raw.bookmarks || '');
  p.views = String(raw.views || '');
  p.finalizeTokens();
  return p;
}

export function hydratePostList(list, FeedModels) {
  if (!Array.isArray(list) || list.length === 0) return [];
  const fm = FeedModels || getNormalizers().FeedModels;
  const out = [];
  for (const item of list) {
    const h = hydratePostInstance(item, fm);
    if (h && h.id) out.push(h);
  }
  return out;
}

export function serializeReplyNode(node) {
  return {
    post: node.post,
    hasMore: !!node.hasMore,
    moreCursor: node.moreCursor || '',
    children: Array.isArray(node.children) ? node.children.map(serializeReplyNode) : [],
  };
}
