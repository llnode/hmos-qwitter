import { http, socket } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { url, util } from '@kit.ArkTS';
import { hlsLines, hlsAudioPath, highestHlsVariant, hlsParts } from '../web/HlsPlaylist';
import { selectBestHlsMaster } from '../web/VideoQuality';
import {
  BRIDGE_URL_KEY,
  extractBridgeProxyTarget,
  isTrustedBridgeMediaProxyUrl,
  normalizeBridgeUrl,
  rewrapBridgeMediaUrl,
  unwrapBridgeMediaUrl
} from '../data/BridgePreferences';

function normalizeQualityPref(pref: string): string {
  const clean = (pref || '').trim().toLowerCase();
  if (!clean || clean === 'auto') return '';
  if (/^p\d{3,4}$/.test(clean)) return clean;
  const m = /^(\d{3,4})p$/.exec(clean);
  return m ? 'p' + m[1] : '';
}

function applyHlsQualityPreference(lines: string[], preference: string): string[] {
  const pref = normalizeQualityPref(preference);
  const filtered = selectBestHlsMaster(lines, pref);
  const hasStream = filtered.some((l: string) => l.startsWith('#EXT-X-STREAM-INF:'));
  return hasStream ? filtered : lines;
}

const TAG = 'QyxVideoRelay';
const MAX_CACHE_BYTES = 28 * 1024 * 1024;
const CACHE_TTL_MS = 180 * 1000;
const MP4_INITIAL_CHUNK_BYTES = 256 * 1024; // Fast 256 KiB opening chunk for rapid moov + first-GOP startup
const MP4_PREFETCH_BYTES = 256 * 1024;
const MP4_CHUNK_BYTES = 1024 * 1024; // 1 MiB bounded chunks prevent NetworkKit maxLimit errors & RAM spikes
const HTTP_MAX_LIMIT = 10 * 1024 * 1024;
const MAX_CONNECTIONS = 32;
const CONN_IDLE_TIMEOUT_MS = 30 * 1000;

export interface CachedBlob {
  statusCode: number;
  bytes: Uint8Array;
  contentType: string;
  totalLength: number; // -1 when upstream Content-Range uses /*
  rangeStart: number;
  rangeEnd: number;
  savedAt: number;
}

interface HttpRequestLine {
  method: string;
  path: string;
  range: string;
  keepAlive: boolean;
}

interface ParsedRange {
  hasRange: boolean;
  start: number;
  end: number; // Number.MAX_SAFE_INTEGER for open-ended
  passthrough: boolean;
}

interface ActiveConnEntry {
  conn: socket.TCPSocketConnection;
  cleanup: () => void;
  inFlightRequests: number;
  joinedInflightKeys: Set<string>;
}

interface InflightFetch {
  promise: Promise<CachedBlob | null>;
  upstreamUrl: string;
  req?: http.HttpRequest;
  cancel?: () => void;
  isPrefetch: boolean;
  waiters: Set<ActiveConnEntry>;
}

const VIDEO_ALLOWED_PROXY_HOSTS: string[] = ['video.twimg.com', 'pbs.twimg.com'];

function isDirectXMediaUrl(rawUrl: string): boolean {
  return rawUrl.startsWith('https://video.twimg.com/') || rawUrl.startsWith('https://pbs.twimg.com/');
}

function isM3u8Url(rawUrl: string): boolean {
  return /\.m3u8(?:\?|$)/i.test(unwrapBridgeMediaUrl(rawUrl));
}

function redactTokenForLog(rawUrl: string): string {
  return rawUrl.replace(/([?&]token=)[^&]*/i, '$1***');
}

function resolveRelativeUrl(baseUrl: string, ref: string): string {
  if (!ref) return '';
  try {
    return url.URL.parseURL(ref, baseUrl).href;
  } catch (_) {
    if (ref.startsWith('https://') || ref.startsWith('http://')) return ref;
    return '';
  }
}

function parseByteRange(rawRange: string): ParsedRange {
  const trimmed = (rawRange || '').trim();
  if (!trimmed) {
    return { hasRange: false, start: 0, end: Number.MAX_SAFE_INTEGER, passthrough: false };
  }
  const openMatch = /^bytes=(\d+)-$/i.exec(trimmed);
  if (openMatch) {
    const start = Number(openMatch[1]);
    if (Number.isFinite(start) && start >= 0) {
      return { hasRange: true, start, end: Number.MAX_SAFE_INTEGER, passthrough: false };
    }
  }
  const closedMatch = /^bytes=(\d+)-(\d+)$/i.exec(trimmed);
  if (closedMatch) {
    const start = Number(closedMatch[1]);
    const end = Number(closedMatch[2]);
    if (Number.isFinite(start) && Number.isFinite(end) && start >= 0 && end >= start) {
      return { hasRange: true, start, end, passthrough: false };
    }
  }
  return { hasRange: true, start: 0, end: Number.MAX_SAFE_INTEGER, passthrough: true };
}

/**
 * Shared singleton loopback HTTP/1.1 Keep-Alive video relay + bounded-chunk LRU cache.
 * - Streams open-ended or large MP4 Range requests across bounded 1 MiB upstream chunks inside ONE
 *   RFC-9110-compliant HTTP response (zero FFmpeg premature-EOF hangs, zero >10 MiB 502s, ~1 MiB peak RAM)
 * - Serves prefetched 512 KB MP4 prefix immediately as the opening chunk of `bytes=0-` for 0-RTT startup
 * - Promotes shared in-flight prefetch requests when active playback joins (never killed by abortPrefetches)
 * - Enforces true LRU URL map eviction, active-request-aware idle timeouts, and clean background socket hygiene
 */
export class VideoRelayServer {
  private static instance?: VideoRelayServer;

  static shared(): VideoRelayServer {
    if (!VideoRelayServer.instance) {
      VideoRelayServer.instance = new VideoRelayServer();
    }
    return VideoRelayServer.instance;
  }

  private server?: socket.TCPSocketServer;
  private openPromise?: Promise<string>;
  private baseUrl: string = '';
  private allowedBridgeBase: string = '';
  private readonly token: string = util.generateRandomUUID();
  private readonly connections: Map<socket.TCPSocketConnection, ActiveConnEntry> = new Map();
  private readonly activeRequests: Map<http.HttpRequest, boolean> = new Map(); // true = prefetch, false = playback
  private readonly urlByKey: Map<string, string> = new Map();
  private readonly keyByUrl: Map<string, string> = new Map();
  private readonly mapKeyById: Map<string, string> = new Map();
  private readonly resolutionByKey: Map<string, string> = new Map();
  private nextKeyId: number = 1;

  // Bounded LRU cache + ref-counted in-flight deduplication map.
  private readonly cache: Map<string, CachedBlob> = new Map();
  private readonly inflight: Map<string, InflightFetch> = new Map();
  private cacheBytes: number = 0;

  private readonly encoder = new util.TextEncoder();
  private readonly decoder = util.TextDecoder.create('utf-8');

  async ensureOpen(): Promise<string> {
    if (this.baseUrl) return this.baseUrl;
    if (this.openPromise) return this.openPromise;
    this.openPromise = this.startServer();
    try {
      this.baseUrl = await this.openPromise;
      return this.baseUrl;
    } finally {
      this.openPromise = undefined;
    }
  }

  private async startServer(): Promise<string> {
    const server = socket.constructTCPSocketServerInstance();
    server.on('connect', (conn: socket.TCPSocketConnection) => this.accept(conn));
    try {
      server.on('error', () => {
        if (this.server === server) {
          this.baseUrl = '';
          this.server = undefined;
        }
        try { server.off('connect'); } catch (_) {}
        try { server.close().catch(() => {}); } catch (_) {}
      });
    } catch (_) {}
    try {
      await server.listen({ address: '127.0.0.1', family: 1, port: 0 });
      const addr = await server.getLocalAddress();
      const port = addr.port ?? 0;
      if (port <= 0) {
        throw new Error('Invalid relay listen port');
      }
      this.server = server;
      const base = 'http://127.0.0.1:' + port.toString() + '/' + this.token + '/';
      hilog.info(0, TAG, 'Keep-Alive relay listening on 127.0.0.1:%{public}d', port);
      return base;
    } catch (err) {
      try { server.off('connect'); } catch (_) {}
      try { server.close().catch(() => {}); } catch (_) {}
      throw err as Error;
    }
  }

  setBridgeBaseUrl(serverUrl: string): void {
    this.allowedBridgeBase = normalizeBridgeUrl(serverUrl);
  }

  private currentBridgeBase(): string {
    if (this.allowedBridgeBase) return this.allowedBridgeBase;
    try {
      return normalizeBridgeUrl(AppStorage.get<string>(BRIDGE_URL_KEY) || '');
    } catch (_) {
      return '';
    }
  }

  private isAllowedUpstream(rawUrl: string): boolean {
    if (!rawUrl) return false;
    if (isDirectXMediaUrl(rawUrl)) return true;
    const bridgeBase = this.currentBridgeBase();
    return !!bridgeBase && isTrustedBridgeMediaProxyUrl(rawUrl, bridgeBase, VIDEO_ALLOWED_PROXY_HOSTS);
  }

  private resolveUpstreamRef(playlistUrl: string, ref: string): string {
    if (!ref) return '';
    const innerBase = extractBridgeProxyTarget(playlistUrl);
    if (!innerBase) {
      return resolveRelativeUrl(playlistUrl, ref);
    }
    // Playlist itself came through VPS Bridge media proxy: keep every sub-playlist & segment routed via the same proxy!
    if (ref.startsWith('/api/v1/media/proxy?') || ref.startsWith('http://') || ref.startsWith('https://')) {
      const abs = resolveRelativeUrl(playlistUrl, ref);
      if (extractBridgeProxyTarget(abs)) {
        return abs;
      }
      if (isDirectXMediaUrl(abs)) {
        return rewrapBridgeMediaUrl(playlistUrl, abs);
      }
      return abs;
    }
    const innerAbs = resolveRelativeUrl(innerBase, ref);
    if (!innerAbs) return '';
    return rewrapBridgeMediaUrl(playlistUrl, innerAbs);
  }

  register(upstreamUrl: string, preferredResolution: string = ''): string {
    if (!this.baseUrl || !this.isAllowedUpstream(upstreamUrl)) return '';
    const mapKey = upstreamUrl + '|' + preferredResolution;
    let id = this.keyByUrl.get(mapKey);
    if (id && !this.urlByKey.has(id)) {
      this.keyByUrl.delete(mapKey);
      id = undefined;
    }
    if (id) {
      // True LRU bump on hit so actively looped/revisited videos are never evicted.
      const existingUrl = this.urlByKey.get(id)!;
      this.urlByKey.delete(id);
      this.urlByKey.set(id, existingUrl);
      return this.baseUrl + id;
    }
    while (this.urlByKey.size >= 4000) {
      const first = this.urlByKey.keys().next();
      if (first.done) break;
      const evictId = first.value;
      this.urlByKey.delete(evictId);
      this.resolutionByKey.delete(evictId);
      const evictMapKey = this.mapKeyById.get(evictId);
      if (evictMapKey) {
        this.keyByUrl.delete(evictMapKey);
        this.mapKeyById.delete(evictId);
      }
    }
    const targetUrl = unwrapBridgeMediaUrl(upstreamUrl);
    const ext = /\.m3u8(?:\?|$)/i.test(targetUrl) ? '.m3u8' :
      /\.m4s(?:\?|$)/i.test(targetUrl) ? '.m4s' :
      /\.ts(?:\?|$)/i.test(targetUrl) ? '.ts' : '.mp4';
    id = 'r' + (this.nextKeyId++).toString() + ext;
    this.urlByKey.set(id, upstreamUrl);
    this.keyByUrl.set(mapKey, id);
    this.mapKeyById.set(id, mapKey);
    if (preferredResolution) {
      this.resolutionByKey.set(id, preferredResolution);
    }
    return this.baseUrl + id;
  }

  async localUrlFor(upstreamUrl: string, preferredResolution: string = ''): Promise<string> {
    await this.ensureOpen();
    return this.register(upstreamUrl, preferredResolution);
  }

  /**
   * Prefetches a video source (HLS master + variant + init/first segment, or MP4 512KB prefix)
   * with ref-counted in-flight deduplication. Returns true on successful warm.
   */
  async prefetchSource(upstreamUrl: string, preferredResolution: string = ''): Promise<boolean> {
    if (!this.isAllowedUpstream(upstreamUrl)) return false;
    await this.ensureOpen();
    if (isM3u8Url(upstreamUrl)) {
      const master = await this.fetchAndCache(upstreamUrl, '', true);
      if (!master || master.statusCode >= 300) return false;
      try {
        const lines = hlsLines(this.decoder.decodeToString(master.bytes));
        const selectedLines = applyHlsQualityPreference(lines, preferredResolution);
        const variant = highestHlsVariant(selectedLines);
        if (variant && variant.path) {
          const tasks: Promise<void>[] = [];
          const variantUrl = this.resolveUpstreamRef(upstreamUrl, variant.path);
          if (this.isAllowedUpstream(variantUrl)) {
            tasks.push(this.fetchAndCache(variantUrl, '', true).then((media: CachedBlob | null) => {
              if (media && media.statusCode < 300) {
                this.prefetchFirstHlsParts(variantUrl, media.bytes);
              }
            }).catch(() => {}));
          }
          if (variant.audioGroup) {
            const audioPath = hlsAudioPath(selectedLines, variant.audioGroup);
            const audioUrl = this.resolveUpstreamRef(upstreamUrl, audioPath);
            if (audioUrl && this.isAllowedUpstream(audioUrl)) {
              tasks.push(this.fetchAndCache(audioUrl, '', true).then((audioMedia: CachedBlob | null) => {
                if (audioMedia && audioMedia.statusCode < 300) {
                  this.prefetchFirstHlsParts(audioUrl, audioMedia.bytes);
                }
              }).catch(() => {}));
            }
          }
          if (tasks.length > 0) {
            await Promise.all(tasks);
          }
        } else {
          this.prefetchFirstHlsParts(upstreamUrl, master.bytes);
        }
      } catch (_) {}
      return true;
    }

    // Progressive MP4: prefetch first 256KB (served as opening chunk of `bytes=0-`).
    const prefix = await this.fetchAndCache(upstreamUrl, 'bytes=0-' + (MP4_PREFETCH_BYTES - 1).toString(), true);
    return !!prefix && prefix.statusCode >= 200 && prefix.statusCode < 300;
  }

  private prefetchFirstHlsParts(playlistUrl: string, rawBytes: Uint8Array): void {
    try {
      const lines = hlsLines(this.decoder.decodeToString(rawBytes));
      const parts = hlsParts(lines);
      const limit = Math.min(parts.length, 2); // init + first media segment
      for (let i = 0; i < limit; i++) {
        const segUrl = this.resolveUpstreamRef(playlistUrl, parts[i].path);
        if (this.isAllowedUpstream(segUrl)) {
          this.fetchAndCache(segUrl, parts[i].range || '', true).catch(() => {});
        }
      }
    } catch (_) {}
  }

  abortPrefetches(keepUrls?: Set<string>): void {
    const inflightKeys = Array.from(this.inflight.keys());
    for (let i = 0; i < inflightKeys.length; i++) {
      const k = inflightKeys[i];
      const holder = this.inflight.get(k);
      if (!holder || !holder.isPrefetch) continue;
      if (keepUrls && keepUrls.has(holder.upstreamUrl)) continue;
      this.inflight.delete(k);
      if (holder.req) {
        this.activeRequests.delete(holder.req);
      }
      holder.cancel?.();
    }
    if (!keepUrls || keepUrls.size === 0) {
      const toAbort: http.HttpRequest[] = [];
      this.activeRequests.forEach((isPrefetch: boolean, req: http.HttpRequest) => {
        if (isPrefetch) toAbort.push(req);
      });
      for (let i = 0; i < toAbort.length; i++) {
        this.activeRequests.delete(toAbort[i]);
        try { toAbort[i].destroy(); } catch (_) {}
      }
    }
  }

  // Background-safe cleanup: aborts speculative prefetches and closes idle Keep-Alive sockets without
  // breaking an active paused player's open HTTP stream so foreground resume stays seamless.
  closeIdleConnections(): void {
    this.abortPrefetches();
    const entries = Array.from(this.connections.values());
    for (let i = 0; i < entries.length; i++) {
      if (entries[i].inFlightRequests === 0) {
        entries[i].cleanup();
      }
    }
  }

  abortAllAndCloseIdle(): void {
    const holders = Array.from(this.inflight.values());
    this.inflight.clear();
    for (let i = 0; i < holders.length; i++) {
      if (holders[i].req) this.activeRequests.delete(holders[i].req!);
      holders[i].cancel?.();
    }
    const reqs = Array.from(this.activeRequests.keys());
    this.activeRequests.clear();
    for (let i = 0; i < reqs.length; i++) {
      try { reqs[i].destroy(); } catch (_) {}
    }
    const entries = Array.from(this.connections.values());
    for (let i = 0; i < entries.length; i++) {
      entries[i].cleanup();
    }
  }

  clearCache(): void {
    this.abortPrefetches();
    this.cache.clear();
    this.cacheBytes = 0;
  }

  shutdown(): void {
    this.abortAllAndCloseIdle();
    this.inflight.clear();
    this.cache.clear();
    this.cacheBytes = 0;
    this.urlByKey.clear();
    this.keyByUrl.clear();
    this.mapKeyById.clear();
    this.resolutionByKey.clear();
    this.baseUrl = '';
    const srv = this.server;
    this.server = undefined;
    if (srv) {
      try { srv.off('connect'); } catch (_) {}
      try { srv.close().catch(() => {}); } catch (_) {}
    }
  }

  private cacheKey(urlStr: string, range: string): string {
    return range ? urlStr + '#' + range : urlStr;
  }

  private sweepExpired(): void {
    const cutoff = Date.now() - CACHE_TTL_MS;
    const stale: string[] = [];
    this.cache.forEach((entry: CachedBlob, key: string) => {
      if (entry.savedAt < cutoff) stale.push(key);
    });
    for (let i = 0; i < stale.length; i++) {
      const removed = this.cache.get(stale[i]);
      if (removed) this.cacheBytes -= removed.bytes.byteLength;
      this.cache.delete(stale[i]);
    }
  }

  private putCache(key: string, blob: CachedBlob): void {
    if (blob.statusCode < 200 || blob.statusCode >= 300) return;
    if (blob.bytes.byteLength > 4 * 1024 * 1024) return;
    this.sweepExpired();
    const old = this.cache.get(key);
    if (old) {
      this.cacheBytes -= old.bytes.byteLength;
      this.cache.delete(key);
    }
    while (this.cacheBytes + blob.bytes.byteLength > MAX_CACHE_BYTES && this.cache.size > 0) {
      const oldest = this.cache.keys().next();
      if (oldest.done) break;
      const entry = this.cache.get(oldest.value);
      if (entry) this.cacheBytes -= entry.bytes.byteLength;
      this.cache.delete(oldest.value);
    }
    this.cache.set(key, blob);
    this.cacheBytes += blob.bytes.byteLength;
  }

  private getCache(key: string): CachedBlob | null {
    const entry = this.cache.get(key);
    if (!entry) return null;
    if (Date.now() - entry.savedAt > CACHE_TTL_MS) {
      this.cacheBytes -= entry.bytes.byteLength;
      this.cache.delete(key);
      return null;
    }
    this.cache.delete(key);
    this.cache.set(key, entry);
    return entry;
  }

  private joinInflight(key: string, existing: InflightFetch, isPrefetch: boolean, owner?: ActiveConnEntry): Promise<CachedBlob | null> {
    if (!isPrefetch && existing.isPrefetch) {
      existing.isPrefetch = false;
      if (existing.req && this.activeRequests.has(existing.req)) {
        this.activeRequests.set(existing.req, false);
      }
    }
    if (owner) {
      existing.waiters.add(owner);
      owner.joinedInflightKeys.add(key);
    }
    return existing.promise.finally(() => {
      if (owner) {
        existing.waiters.delete(owner);
        owner.joinedInflightKeys.delete(key);
      }
    });
  }

  private fetchAndCache(
    upstreamUrl: string,
    range: string,
    isPrefetch: boolean = false,
    owner?: ActiveConnEntry
  ): Promise<CachedBlob | null> {
    const key = this.cacheKey(upstreamUrl, range);
    const cached = this.getCache(key);
    if (cached) return Promise.resolve(cached);

    const existing = this.inflight.get(key);
    if (existing) {
      return this.joinInflight(key, existing, isPrefetch, owner);
    }

    const holder: InflightFetch = {
      promise: Promise.resolve(null),
      upstreamUrl,
      req: undefined,
      cancel: undefined,
      isPrefetch,
      waiters: new Set<ActiveConnEntry>()
    };
    if (owner) {
      holder.waiters.add(owner);
      owner.joinedInflightKeys.add(key);
    }
    const promise = this.httpFetch(upstreamUrl, range, false, isPrefetch, holder).then((blob: CachedBlob | null) => {
      if (blob && blob.statusCode >= 200 && blob.statusCode < 300) {
        this.putCache(key, blob);
      }
      return blob;
    }).finally(() => {
      if (owner) {
        holder.waiters.delete(owner);
        owner.joinedInflightKeys.delete(key);
      }
      if (this.inflight.get(key) === holder) {
        this.inflight.delete(key);
      }
    });
    holder.promise = promise;
    this.inflight.set(key, holder);
    return promise;
  }

  private async httpFetch(
    upstreamUrl: string,
    range: string,
    headOnly: boolean,
    isPrefetch: boolean,
    holder?: InflightFetch
  ): Promise<CachedBlob | null> {
    const req = http.createHttp();
    this.activeRequests.set(req, holder ? holder.isPrefetch : isPrefetch);
    if (holder) holder.req = req;
    try {
      const headers: Record<string, string> = {
        'Referer': 'https://x.com/',
        'Origin': 'https://x.com',
        'Accept': '*/*',
        'User-Agent': 'Mozilla/5.0 (Linux; HarmonyOS) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Mobile Safari/537.36'
      };
      if (range) headers['Range'] = range;
      const resp = await new Promise<http.HttpResponse>((resolve, reject) => {
        let settled = false;
        const finishResolve = (r: http.HttpResponse): void => {
          if (settled) return;
          settled = true;
          resolve(r);
        };
        const finishReject = (err: Error): void => {
          if (settled) return;
          settled = true;
          reject(err);
        };
        if (holder) {
          holder.cancel = () => {
            try { req.destroy(); } catch (_) {}
            finishReject(new Error('aborted'));
          };
        }
        req.request(upstreamUrl, {
          method: headOnly ? http.RequestMethod.HEAD : http.RequestMethod.GET,
          header: headers,
          expectDataType: http.HttpDataType.ARRAY_BUFFER,
          maxLimit: HTTP_MAX_LIMIT,
          connectTimeout: 10000,
          readTimeout: 20000
        }).then((r: http.HttpResponse) => finishResolve(r))
          .catch((e: Object) => finishReject(e instanceof Error ? e : new Error(String(e || 'http error'))));
      });
      const respHeaders = (resp.header || {}) as Record<string, string>;
      if (resp.responseCode === 416) {
        const cr = this.headerValue(respHeaders, 'content-range');
        const totalMatch = /\/(\d+)/.exec(cr);
        const totalLength = totalMatch ? Number(totalMatch[1]) : 0;
        return {
          statusCode: 416,
          bytes: new Uint8Array(0),
          contentType: 'application/octet-stream',
          totalLength,
          rangeStart: 0,
          rangeEnd: 0,
          savedAt: Date.now()
        };
      }
      if (resp.responseCode < 200 || resp.responseCode >= 300) {
        hilog.warn(0, TAG, 'Upstream HTTP %{public}d url=%{public}s',
          resp.responseCode, redactTokenForLog(upstreamUrl).slice(0, 96));
        return null;
      }
      const rawBuf = resp.result as ArrayBuffer;
      const bytes = !headOnly && rawBuf instanceof ArrayBuffer ? new Uint8Array(rawBuf) : new Uint8Array(0);
      const contentType = this.headerValue(respHeaders, 'content-type') ||
        (isM3u8Url(upstreamUrl) ? 'application/vnd.apple.mpegurl' : 'video/mp4');
      const contentRange = this.headerValue(respHeaders, 'content-range');
      let rangeStart = 0;
      let rangeEnd = Math.max(0, bytes.byteLength - 1);
      let totalLength = bytes.byteLength;
      const crMatch = /bytes\s+(\d+)-(\d+)\/(\d+|\*)/i.exec(contentRange);
      if (crMatch) {
        rangeStart = Number(crMatch[1]);
        rangeEnd = Number(crMatch[2]);
        totalLength = crMatch[3] === '*' ? -1 : Number(crMatch[3]);
      } else {
        const cl = Number(this.headerValue(respHeaders, 'content-length'));
        if (Number.isFinite(cl) && cl > 0) totalLength = cl;
      }
      return {
        statusCode: resp.responseCode,
        bytes,
        contentType,
        totalLength,
        rangeStart,
        rangeEnd,
        savedAt: Date.now()
      };
    } catch (err) {
      if (this.activeRequests.has(req)) {
        hilog.warn(0, TAG, 'Upstream fetch failed: %{public}s', String(err));
      }
      return null;
    } finally {
      this.activeRequests.delete(req);
      if (holder && holder.req === req) holder.req = undefined;
      try { req.destroy(); } catch (_) {}
    }
  }

  private headerValue(headers: Record<string, string>, name: string): string {
    const target = name.toLowerCase();
    const keys = Object.keys(headers);
    for (let i = 0; i < keys.length; i++) {
      if (keys[i].toLowerCase() === target) {
        return String(headers[keys[i]] || '');
      }
    }
    return '';
  }

  private accept(conn: socket.TCPSocketConnection): void {
    if (this.connections.size >= MAX_CONNECTIONS) {
      conn.close().catch(() => {});
      return;
    }
    let requestBuf = '';
    let processing = Promise.resolve();
    let idleTimer: number = -1;

    const entry: ActiveConnEntry = {
      conn: conn,
      cleanup: () => {},
      inFlightRequests: 0,
      joinedInflightKeys: new Set<string>()
    };

    const clearIdle = (): void => {
      if (idleTimer >= 0) {
        clearTimeout(idleTimer);
        idleTimer = -1;
      }
    };

    const armIdleIfFree = (): void => {
      clearIdle();
      if (entry.inFlightRequests === 0 && this.connections.has(conn)) {
        idleTimer = setTimeout(() => {
          idleTimer = -1;
          entry.cleanup();
        }, CONN_IDLE_TIMEOUT_MS);
      }
    };

    const cleanup = (): void => {
      clearIdle();
      if (this.connections.delete(conn)) {
        // Only abort shared upstream requests when NO other connection or playback waiter needs them!
        entry.joinedInflightKeys.forEach((key: string) => {
          const holder = this.inflight.get(key);
          if (!holder) return;
          holder.waiters.delete(entry);
          if (!holder.isPrefetch && holder.waiters.size === 0) {
            this.inflight.delete(key);
            if (holder.req) {
              this.activeRequests.delete(holder.req);
              holder.req = undefined;
            }
            holder.cancel?.();
          }
        });
        entry.joinedInflightKeys.clear();
        try { conn.off('message'); } catch (_) {}
        try { conn.off('close'); } catch (_) {}
        try { conn.off('error'); } catch (_) {}
        conn.close().catch(() => {});
      }
    };
    entry.cleanup = cleanup;
    this.connections.set(conn, entry);
    armIdleIfFree();

    conn.on('close', cleanup);
    conn.on('error', cleanup);
    conn.on('message', (info: socket.SocketMessageInfo) => {
      clearIdle();
      const chunk = this.decoder.decodeToString(new Uint8Array(info.message));
      requestBuf += chunk;
      while (true) {
        const headerEnd = requestBuf.indexOf('\r\n\r\n');
        if (headerEnd < 0) {
          if (requestBuf.length > 16384) cleanup();
          else armIdleIfFree();
          break;
        }
        const rawHeader = requestBuf.slice(0, headerEnd);
        requestBuf = requestBuf.slice(headerEnd + 4);
        const parsed = this.parseHttpRequest(rawHeader);
        if (!parsed) {
          cleanup();
          break;
        }
        entry.inFlightRequests++;
        processing = processing.then(async () => {
          try {
            if (!this.connections.has(conn)) return;
            const stayOpen = await this.handleRequest(entry, parsed);
            if (!stayOpen) {
              cleanup();
            }
          } catch (_) {
            cleanup();
          } finally {
            entry.inFlightRequests = Math.max(0, entry.inFlightRequests - 1);
            armIdleIfFree();
          }
        });
      }
    });
  }

  private parseHttpRequest(raw: string): HttpRequestLine | null {
    const lines = raw.split('\r\n');
    if (!lines.length) return null;
    const parts = lines[0].split(' ');
    if (parts.length < 2) return null;
    const method = parts[0].toUpperCase();
    const path = parts[1];
    let range = '';
    let keepAlive = !lines[0].includes('HTTP/1.0');
    for (let i = 1; i < lines.length; i++) {
      const colon = lines[i].indexOf(':');
      if (colon < 0) continue;
      const k = lines[i].slice(0, colon).trim().toLowerCase();
      const v = lines[i].slice(colon + 1).trim();
      if (k === 'range') range = v;
      else if (k === 'connection' && v.toLowerCase().includes('close')) keepAlive = false;
    }
    return { method, path, range, keepAlive };
  }

  private async handleRequest(entry: ActiveConnEntry, req: HttpRequestLine): Promise<boolean> {
    const conn = entry.conn;
    if (!this.connections.has(conn)) return false;
    const prefix = '/' + this.token + '/';
    if (!req.path.startsWith(prefix) || (req.method !== 'GET' && req.method !== 'HEAD')) {
      await this.sendError(conn, 404, 'Not Found', false);
      return false;
    }
    const key = req.path.slice(prefix.length).split('?')[0];
    const upstream = this.urlByKey.get(key);
    if (!upstream) {
      await this.sendError(conn, 404, 'Not Found', false);
      return false;
    }
    // Bump LRU on access as well.
    this.urlByKey.delete(key);
    this.urlByKey.set(key, upstream);

    // 1. HLS playlist (rewrite URIs through Keep-Alive relay)
    if (isM3u8Url(upstream)) {
      const blob = await this.fetchAndCache(upstream, '', false, entry);
      if (!this.connections.has(conn)) return false;
      if (!blob || blob.statusCode >= 300) {
        await this.sendError(conn, 502, 'Bad Gateway', req.keepAlive);
        return req.keepAlive;
      }
      const prefRes = this.resolutionByKey.get(key) || '';
      const rewritten = this.rewriteHlsManifest(upstream, this.decoder.decodeToString(blob.bytes), prefRes);
      const body = this.encoder.encodeInto(rewritten);
      hilog.info(0, TAG, 'Relay HLS 200 key=%{public}s pref=%{public}s bytes=%{public}d', key, prefRes || 'auto', body.byteLength);
      await this.sendOk(conn, 200, 'OK', 'application/vnd.apple.mpegurl', body, '', req.keepAlive, req.method === 'HEAD');
      return req.keepAlive;
    }

    // 2. HEAD requests
    if (req.method === 'HEAD') {
      const headBlob = await this.httpFetch(upstream, req.range, true, false);
      if (!this.connections.has(conn)) return false;
      if (!headBlob) {
        await this.sendError(conn, 502, 'Bad Gateway', req.keepAlive);
        return req.keepAlive;
      }
      if (headBlob.statusCode === 416) {
        await this.send416(conn, headBlob.totalLength, req.keepAlive);
        return req.keepAlive;
      }
      await this.sendHeadOk(conn, headBlob.contentType, Math.max(0, headBlob.totalLength), req.keepAlive);
      return req.keepAlive;
    }

    // 3. HLS segments / MP4 media with RFC-9110 streaming across bounded 1 MiB chunks
    const parsedRange = parseByteRange(req.range);
    if (parsedRange.passthrough) {
      const blob = await this.fetchAndCache(upstream, req.range, false, entry);
      if (!this.connections.has(conn)) return false;
      if (!blob) {
        await this.sendError(conn, 502, 'Bad Gateway', req.keepAlive);
        return req.keepAlive;
      }
      if (blob.statusCode === 416) {
        await this.send416(conn, blob.totalLength, req.keepAlive);
        return req.keepAlive;
      }
      const cr = blob.statusCode === 206 ?
        'bytes ' + blob.rangeStart.toString() + '-' + blob.rangeEnd.toString() + '/' +
          (blob.totalLength > 0 ? blob.totalLength.toString() : '*') : '';
      await this.sendOk(conn, blob.statusCode === 206 ? 206 : 200,
        blob.statusCode === 206 ? 'Partial Content' : 'OK', blob.contentType, blob.bytes, cr, req.keepAlive, false);
      return req.keepAlive;
    }

    const t0 = Date.now();
    const isHlsSegment = /\.(?:m4s|ts|aac|mp4s)(?:\?|$)/i.test(unwrapBridgeMediaUrl(upstream));

    // Fast path for HLS segments (including fMP4 init .mp4 cached without Range): hit un-ranged cache/inflight first!
    if (!parsedRange.hasRange) {
      const fullKey = this.cacheKey(upstream, '');
      const cachedFull = this.getCache(fullKey);
      if (cachedFull && cachedFull.statusCode === 200) {
        await this.sendOk(conn, 200, 'OK', cachedFull.contentType, cachedFull.bytes, '', req.keepAlive, false);
        return req.keepAlive;
      }
      const inflightFull = this.inflight.get(fullKey);
      if (inflightFull) {
        const fullBlob = await this.joinInflight(fullKey, inflightFull, false, entry);
        if (!this.connections.has(conn)) return false;
        if (fullBlob && fullBlob.statusCode === 200) {
          await this.sendOk(conn, 200, 'OK', fullBlob.contentType, fullBlob.bytes, '', req.keepAlive, false);
          return req.keepAlive;
        }
      }
    }
    if (isHlsSegment && !parsedRange.hasRange) {
      const segBlob = await this.fetchAndCache(upstream, '', false, entry);
      if (!this.connections.has(conn)) return false;
      if (!segBlob) {
        await this.sendError(conn, 502, 'Bad Gateway', req.keepAlive);
        return req.keepAlive;
      }
      await this.sendOk(conn, 200, 'OK', segBlob.contentType, segBlob.bytes, '', req.keepAlive, false);
      return req.keepAlive;
    }

    // Try 0-RTT prefetched 512 KiB prefix first when starting at byte 0.
    let firstBlob: CachedBlob | null = null;
    if (parsedRange.start === 0) {
      const prefixRange = 'bytes=0-' + (MP4_PREFETCH_BYTES - 1).toString();
      const prefixKey = this.cacheKey(upstream, prefixRange);
      const cachedPrefix = this.getCache(prefixKey);
      if (cachedPrefix) {
        firstBlob = cachedPrefix;
      } else {
        const inflightPrefix = this.inflight.get(prefixKey);
        if (inflightPrefix) {
          firstBlob = await this.joinInflight(prefixKey, inflightPrefix, false, entry);
        }
      }
      if (!this.connections.has(conn)) return false;
    }

    if (!firstBlob) {
      const openingSize = parsedRange.start === 0 ? MP4_INITIAL_CHUNK_BYTES : MP4_CHUNK_BYTES;
      const firstChunkEnd = parsedRange.end === Number.MAX_SAFE_INTEGER ?
        parsedRange.start + openingSize - 1 :
        Math.min(parsedRange.end, parsedRange.start + openingSize - 1);
      const initialFetchRange = 'bytes=' + parsedRange.start.toString() + '-' + firstChunkEnd.toString();
      firstBlob = await this.fetchAndCache(upstream, initialFetchRange, false, entry);
      if (!this.connections.has(conn)) return false;
    }

    if (!firstBlob) {
      hilog.warn(0, TAG, 'Relay 502 for key=%{public}s range=%{public}s', key, req.range || 'full');
      await this.sendError(conn, 502, 'Bad Gateway', req.keepAlive);
      return req.keepAlive;
    }
    if (firstBlob.statusCode === 416) {
      await this.send416(conn, firstBlob.totalLength, req.keepAlive);
      return req.keepAlive;
    }

    // If upstream ignored Range and returned 200 OK with the full payload:
    if (firstBlob.statusCode === 200) {
      const fullLen = firstBlob.bytes.byteLength;
      if (!parsedRange.hasRange) {
        await this.sendOk(conn, 200, 'OK', firstBlob.contentType, firstBlob.bytes, '', req.keepAlive, false);
        return req.keepAlive;
      }
      if (parsedRange.start >= fullLen) {
        await this.send416(conn, fullLen, req.keepAlive);
        return req.keepAlive;
      }
      const end = Math.min(parsedRange.end, fullLen - 1);
      const sliced = firstBlob.bytes.subarray(parsedRange.start, end + 1);
      const cr = 'bytes ' + parsedRange.start.toString() + '-' + end.toString() + '/' + fullLen.toString();
      await this.sendOk(conn, 206, 'Partial Content', firstBlob.contentType, sliced, cr, req.keepAlive, false);
      return req.keepAlive;
    }

    // Upstream returned 206 Partial Content.
    const totalLen = firstBlob.totalLength;
    if (totalLen <= 0) {
      // Unknown upstream length (bytes A-B/*): forward chunk cleanly.
      const cr = 'bytes ' + firstBlob.rangeStart.toString() + '-' + firstBlob.rangeEnd.toString() + '/*';
      await this.sendOk(conn, 206, 'Partial Content', firstBlob.contentType, firstBlob.bytes, cr, req.keepAlive, false);
      return req.keepAlive;
    }

    if (parsedRange.start >= totalLen) {
      await this.send416(conn, totalLen, req.keepAlive);
      return req.keepAlive;
    }

    const finalEnd = Math.min(parsedRange.end, totalLen - 1);
    const totalToSend = finalEnd - parsedRange.start + 1;
    const respondAs200 = !parsedRange.hasRange && parsedRange.start === 0 && finalEnd === totalLen - 1;
    const status = respondAs200 ? 200 : 206;
    const reason = respondAs200 ? 'OK' : 'Partial Content';
    const contentRange = respondAs200 ? '' :
      'bytes ' + parsedRange.start.toString() + '-' + finalEnd.toString() + '/' + totalLen.toString();

    const firstSliceLen = Math.min(firstBlob.bytes.byteLength, totalToSend);
    const firstSlice = firstSliceLen === firstBlob.bytes.byteLength ?
      firstBlob.bytes : firstBlob.bytes.subarray(0, firstSliceLen);

    // Single-chunk fast path (all bytes fit in the opening chunk).
    if (firstSliceLen >= totalToSend) {
      hilog.info(0, TAG, 'Relay %{public}d key=%{public}s bytes=%{public}d ms=%{public}d',
        status, key, firstSliceLen, Date.now() - t0);
      await this.sendOk(conn, status, reason, firstBlob.contentType, firstSlice, contentRange, req.keepAlive, false);
      return req.keepAlive;
    }

    // Multi-chunk streaming path: write full RFC-9110 response header ONCE, pipeline chunk 1 lookahead,
    // and stream <=64 KiB socket slices immediately so libmpv decodes frame 0 with zero extra wait!
    let cursor = parsedRange.start + firstSliceLen;
    if (cursor <= finalEnd && this.connections.has(conn)) {
      const lookaheadEnd = Math.min(finalEnd, cursor + MP4_CHUNK_BYTES - 1);
      const lookaheadRange = 'bytes=' + cursor.toString() + '-' + lookaheadEnd.toString();
      this.fetchAndCache(upstream, lookaheadRange, false, entry).catch(() => {});
    }
    const headerStr = this.buildResponseHeader(status, reason, firstBlob.contentType, totalToSend, contentRange, req.keepAlive);
    const headerBytes = this.encoder.encodeInto(headerStr);
    await conn.send({ data: this.toExactArrayBuffer(headerBytes) });
    if (firstSliceLen > 0) {
      await this.sendBytesChunked(conn, firstSlice);
    }

    while (cursor <= finalEnd && this.connections.has(conn)) {
      const chunkEnd = Math.min(finalEnd, cursor + MP4_CHUNK_BYTES - 1);
      const nextRange = 'bytes=' + cursor.toString() + '-' + chunkEnd.toString();
      const nextBlob = await this.fetchAndCache(upstream, nextRange, false, entry);
      if (!this.connections.has(conn)) return false;
      if (!nextBlob || nextBlob.bytes.byteLength === 0) {
        hilog.warn(0, TAG, 'Relay stream interrupted key=%{public}s at=%{public}d/%{public}d', key, cursor, totalLen);
        return false;
      }
      let sourceSlice: Uint8Array;
      if (nextBlob.statusCode === 206 && nextBlob.rangeStart === cursor) {
        sourceSlice = nextBlob.bytes;
      } else if (nextBlob.statusCode === 200 && cursor < nextBlob.bytes.byteLength) {
        sourceSlice = nextBlob.bytes.subarray(cursor);
      } else {
        hilog.warn(0, TAG, 'Relay unexpected upstream status=%{public}d rangeStart=%{public}d cursor=%{public}d',
          nextBlob.statusCode, nextBlob.rangeStart, cursor);
        return false;
      }
      const need = finalEnd - cursor + 1;
      const sendLen = Math.min(sourceSlice.byteLength, need);
      if (sendLen <= 0) return false;
      const chunkBytes = sendLen === sourceSlice.byteLength ? sourceSlice : sourceSlice.subarray(0, sendLen);
      await this.sendBytesChunked(conn, chunkBytes);
      cursor += sendLen;
    }

    hilog.info(0, TAG, 'Relay stream %{public}d key=%{public}s total=%{public}d ms=%{public}d',
      status, key, totalToSend, Date.now() - t0);
    return req.keepAlive && this.connections.has(conn);
  }

  private rewriteHlsManifest(playlistUrl: string, rawText: string, preferredResolution: string): string {
    let lines = rawText.replace(/\r\n/g, '\n').split('\n');
    if (rawText.includes('#EXT-X-STREAM-INF')) {
      try {
        lines = applyHlsQualityPreference(hlsLines(rawText), preferredResolution);
      } catch (_) {}
    }
    const out: string[] = [];
    for (let i = 0; i < lines.length; i++) {
      const line = lines[i];
      const trimmed = line.trim();
      if (!trimmed) continue;
      if (trimmed.startsWith('#')) {
        if (trimmed.includes('URI="')) {
          out.push(trimmed.replace(/URI="([^"]+)"/g, (_m: string, uri: string) => {
            const abs = this.resolveUpstreamRef(playlistUrl, uri);
            const local = this.isAllowedUpstream(abs) ? this.register(abs) : (abs || uri);
            return 'URI="' + (local || abs || uri) + '"';
          }));
        } else {
          out.push(trimmed);
        }
      } else {
        const abs = this.resolveUpstreamRef(playlistUrl, trimmed);
        const local = this.isAllowedUpstream(abs) ? this.register(abs) : (abs || trimmed);
        out.push(local || abs || trimmed);
      }
    }
    return out.join('\n') + '\n';
  }

  private toExactArrayBuffer(bytes: Uint8Array): ArrayBuffer {
    if (bytes.byteOffset === 0 && bytes.byteLength === bytes.buffer.byteLength) {
      return bytes.buffer as ArrayBuffer;
    }
    return bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength) as ArrayBuffer;
  }

  private buildResponseHeader(
    status: number,
    reason: string,
    contentType: string,
    contentLength: number,
    contentRange: string,
    keepAlive: boolean
  ): string {
    let header = 'HTTP/1.1 ' + status.toString() + ' ' + reason + '\r\n' +
      'Content-Type: ' + contentType + '\r\n' +
      'Content-Length: ' + Math.max(0, contentLength).toString() + '\r\n' +
      'Accept-Ranges: bytes\r\n' +
      'Connection: ' + (keepAlive ? 'keep-alive' : 'close') + '\r\n';
    if (contentRange) header += 'Content-Range: ' + contentRange + '\r\n';
    header += '\r\n';
    return header;
  }

  private async sendOk(
    conn: socket.TCPSocketConnection,
    status: number,
    reason: string,
    contentType: string,
    body: Uint8Array,
    contentRange: string,
    keepAlive: boolean,
    headOnly: boolean
  ): Promise<void> {
    const header = this.buildResponseHeader(status, reason, contentType, body.byteLength, contentRange, keepAlive);
    const headerBytes = this.encoder.encodeInto(header);
    if (headOnly || body.byteLength === 0) {
      await conn.send({ data: this.toExactArrayBuffer(headerBytes) });
      return;
    }
    if (body.byteLength <= 65536) {
      const combined = new Uint8Array(headerBytes.byteLength + body.byteLength);
      combined.set(headerBytes, 0);
      combined.set(body, headerBytes.byteLength);
      await conn.send({ data: combined.buffer });
      return;
    }
    await conn.send({ data: this.toExactArrayBuffer(headerBytes) });
    await this.sendBytesChunked(conn, body);
  }

  private async sendBytesChunked(conn: socket.TCPSocketConnection, body: Uint8Array): Promise<void> {
    const SLICE = 65536;
    if (body.byteLength <= SLICE) {
      await conn.send({ data: this.toExactArrayBuffer(body) });
      return;
    }
    let off = 0;
    while (off < body.byteLength && this.connections.has(conn)) {
      const end = Math.min(body.byteLength, off + SLICE);
      await conn.send({ data: this.toExactArrayBuffer(body.subarray(off, end)) });
      off = end;
    }
  }

  private async sendHeadOk(
    conn: socket.TCPSocketConnection,
    contentType: string,
    totalLength: number,
    keepAlive: boolean
  ): Promise<void> {
    const header = this.buildResponseHeader(200, 'OK', contentType, totalLength, '', keepAlive);
    const headerBytes = this.encoder.encodeInto(header);
    await conn.send({ data: this.toExactArrayBuffer(headerBytes) });
  }

  private async send416(conn: socket.TCPSocketConnection, totalLength: number, keepAlive: boolean): Promise<void> {
    const cr = totalLength > 0 ? 'bytes */' + totalLength.toString() : 'bytes */*';
    const header = 'HTTP/1.1 416 Range Not Satisfiable\r\n' +
      'Content-Range: ' + cr + '\r\n' +
      'Content-Length: 0\r\n' +
      'Connection: ' + (keepAlive ? 'keep-alive' : 'close') + '\r\n\r\n';
    const bytes = this.encoder.encodeInto(header);
    await conn.send({ data: this.toExactArrayBuffer(bytes) });
  }

  private async sendError(conn: socket.TCPSocketConnection, status: number, reason: string, keepAlive: boolean): Promise<void> {
    const header = 'HTTP/1.1 ' + status.toString() + ' ' + reason + '\r\n' +
      'Content-Length: 0\r\n' +
      'Connection: ' + (keepAlive ? 'keep-alive' : 'close') + '\r\n\r\n';
    const bytes = this.encoder.encodeInto(header);
    await conn.send({ data: this.toExactArrayBuffer(bytes) });
  }
}
