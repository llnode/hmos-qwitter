import { http } from '@kit.NetworkKit';
import { BRIDGE_URL_KEY, isTrustedBridgeMediaProxyUrl, normalizeBridgeUrl } from '../data/BridgePreferences';
import { VIDEO_BYTE_LIMIT, VIDEO_CDN, VideoResponse, VideoStreamSink, VideoWebSource } from './VideoWebSource';

const VIDEO_DOWNLOAD_PROXY_HOSTS: string[] = ['video.twimg.com', 'pbs.twimg.com'];

function isAllowedVideoDownloadUrl(remote: string): boolean {
  if (remote.startsWith(VIDEO_CDN + '/')) return true;
  try {
    const bridgeBase = normalizeBridgeUrl(AppStorage.get<string>(BRIDGE_URL_KEY) || '');
    return !!bridgeBase && isTrustedBridgeMediaProxyUrl(remote, bridgeBase, VIDEO_DOWNLOAD_PROXY_HOSTS);
  } catch (_) {
    return false;
  }
}

interface ActiveDownloadRequest {
  client: http.HttpRequest;
  cancel: () => void;
}

/**
 * Direct NetworkKit HTTP adapter implementing VideoWebSource for native HLS/MP4
 * gallery downloads (HlsDownload + libqwitter_media.so remux) without needing a WebView.
 */
export class HttpVideoSource extends VideoWebSource {
  private readonly activeByGroup: Map<string, Set<ActiveDownloadRequest>> = new Map();

  override get available(): boolean {
    return true;
  }

  override cancelGroup(group: string): void {
    const set = this.activeByGroup.get(group);
    if (!set) return;
    this.activeByGroup.delete(group);
    set.forEach((entry: ActiveDownloadRequest) => {
      entry.cancel();
    });
  }

  override close(): void {
    const groups = Array.from(this.activeByGroup.values());
    this.activeByGroup.clear();
    for (let i = 0; i < groups.length; i++) {
      groups[i].forEach((entry: ActiveDownloadRequest) => {
        entry.cancel();
      });
    }
  }

  override async request(
    remote: string,
    head: boolean,
    range: string,
    sink?: VideoStreamSink,
    group: string = '',
    byteLimit: number = VIDEO_BYTE_LIMIT
  ): Promise<VideoResponse> {
    if (!isAllowedVideoDownloadUrl(remote)) {
      throw new Error('Invalid video CDN URL');
    }
    const client = http.createHttp();
    const reqHeaders: Record<string, string> = {
      'Referer': 'https://x.com/',
      'Origin': 'https://x.com',
      'Accept': '*/*',
      'User-Agent': 'Mozilla/5.0 (Linux; HarmonyOS) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36'
    };
    if (range) {
      reqHeaders['Range'] = range;
    }

    const groupKey = group || '__default__';
    let entry: ActiveDownloadRequest | null = null;
    const removeEntry = (): void => {
      if (!entry) return;
      const set = this.activeByGroup.get(groupKey);
      if (set) {
        set.delete(entry);
        if (set.size === 0) this.activeByGroup.delete(groupKey);
      }
    };

    try {
      const resp = await new Promise<http.HttpResponse>((resolve, reject) => {
        let settled = false;
        const finishResolve = (val: http.HttpResponse): void => {
          if (settled) return;
          settled = true;
          removeEntry();
          resolve(val);
        };
        const finishReject = (err: Error): void => {
          if (settled) return;
          settled = true;
          removeEntry();
          reject(err);
        };
        entry = {
          client,
          cancel: () => {
            try { client.destroy(); } catch (_) {}
            finishReject(new Error('Video download cancelled'));
          }
        };
        let set = this.activeByGroup.get(groupKey);
        if (!set) {
          set = new Set<ActiveDownloadRequest>();
          this.activeByGroup.set(groupKey, set);
        }
        set.add(entry);

        client.request(remote, {
          method: head ? http.RequestMethod.HEAD : http.RequestMethod.GET,
          header: reqHeaders,
          expectDataType: http.HttpDataType.ARRAY_BUFFER,
          maxLimit: Math.min(Math.max(byteLimit, 2 * 1024 * 1024), 64 * 1024 * 1024),
          connectTimeout: 10000,
          readTimeout: 25000
        }).then((r: http.HttpResponse) => {
          finishResolve(r);
        }).catch((err: Object) => {
          finishReject(err instanceof Error ? err : new Error(String(err || 'HTTP error')));
        });
      });

      const status = resp.responseCode;
      const headers: Record<string, string> = {};
      if (resp.header && typeof resp.header === 'object') {
        const rawMap = resp.header as Record<string, Object>;
        const keys = Object.keys(rawMap);
        for (let i = 0; i < keys.length; i++) {
          const k = keys[i];
          const val = rawMap[k];
          if (typeof val === 'string') {
            headers[k.toLowerCase()] = val;
          } else if (Array.isArray(val) && val.length > 0) {
            headers[k.toLowerCase()] = String(val[0]);
          }
        }
      }

      const buf = resp.result instanceof ArrayBuffer ? resp.result : new ArrayBuffer(0);
      if (sink) {
        sink.onHeaders(status, headers);
        if (!head && buf.byteLength > 0) {
          await sink.onChunk(buf);
        }
        return { status, headers, chunks: [], length: buf.byteLength };
      }

      const chunks: ArrayBuffer[] = !head && buf.byteLength > 0 ? [buf] : [];
      return { status, headers, chunks, length: buf.byteLength };
    } finally {
      removeEntry();
      try {
        client.destroy();
      } catch (_) {}
    }
  }
}
