import { Readable } from 'node:stream';

const ALLOWED_MEDIA_HOSTS = new Set([
  'pbs.twimg.com',
  'video.twimg.com',
  'abs.twimg.com',
  'ton.twimg.com',
  'lh3.googleusercontent.com',
  'account.qabc.net',
]);

export function validateProxyMediaUrl(rawUrl) {
  if (!rawUrl || typeof rawUrl !== 'string' || rawUrl.length > 2048) {
    return null;
  }
  let parsed;
  try {
    parsed = new URL(rawUrl);
  } catch {
    return null;
  }
  if (parsed.protocol !== 'https:') return null;
  const host = parsed.hostname.toLowerCase();
  if (!ALLOWED_MEDIA_HOSTS.has(host)) return null;
  if (parsed.username || parsed.password) return null;
  return parsed.toString();
}

export function isHlsPlaylistTarget(urlStr, contentType = '') {
  if (/\.m3u8(?:\?|$)/i.test(String(urlStr || ''))) return true;
  return /mpegurl/i.test(String(contentType || ''));
}

function buildRelativeProxyPath(absTargetUrl, queryToken = '') {
  let out = `/api/v1/media/proxy?url=${encodeURIComponent(absTargetUrl)}`;
  if (queryToken) {
    out += `&token=${encodeURIComponent(queryToken)}`;
  }
  return out;
}

export function rewriteHlsPlaylistForProxy(rawText, baseUrl, queryToken = '') {
  const lines = String(rawText || '').replace(/\r\n/g, '\n').split('\n');
  const out = [];
  for (const line of lines) {
    const trimmed = line.trim();
    if (!trimmed) {
      out.push('');
      continue;
    }
    if (trimmed.startsWith('#')) {
      if (trimmed.includes('URI="')) {
        out.push(trimmed.replace(/URI="([^"]+)"/g, (full, uri) => {
          try {
            const abs = new URL(uri, baseUrl).toString();
            const safeAbs = validateProxyMediaUrl(abs);
            if (!safeAbs) return full;
            return `URI="${buildRelativeProxyPath(safeAbs, queryToken)}"`;
          } catch {
            return full;
          }
        }));
      } else {
        out.push(trimmed);
      }
      continue;
    }
    try {
      const abs = new URL(trimmed, baseUrl).toString();
      const safeAbs = validateProxyMediaUrl(abs);
      out.push(safeAbs ? buildRelativeProxyPath(safeAbs, queryToken) : trimmed);
    } catch {
      out.push(trimmed);
    }
  }
  return out.join('\n');
}

export async function handleMediaProxy(req, res, rawUrl, queryToken = '', redirectDepth = 0, extraCookieHeader = '') {
  const safeUrl = validateProxyMediaUrl(rawUrl);
  if (!safeUrl || redirectDepth > 3) {
    res.writeHead(400, { 'Content-Type': 'application/json' });
    res.end(JSON.stringify({ error: 'unsupported_media_host' }));
    return;
  }

  const upstreamHeaders = {
    'User-Agent': 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/135.0.0.0 Safari/537.36',
    'Referer': 'https://x.com/',
    // Prevent transparent gzip decompression from making upstream Content-Length mismatch the decoded body!
    'Accept-Encoding': 'identity',
  };
  if (extraCookieHeader && /^https:\/\/ton\.twimg\.com\//i.test(safeUrl)) {
    upstreamHeaders.Cookie = extraCookieHeader;
  }
  if (req.headers.range) {
    upstreamHeaders.Range = req.headers.range;
  }

  try {
    const upstream = await fetch(safeUrl, {
      method: req.method === 'HEAD' ? 'HEAD' : 'GET',
      headers: upstreamHeaders,
      redirect: 'manual',
      signal: AbortSignal.timeout(25000),
    });

    if (upstream.status >= 300 && upstream.status < 400) {
      const loc = upstream.headers.get('location') || '';
      const resolvedLoc = loc ? new URL(loc, safeUrl).toString() : '';
      const safeLoc = validateProxyMediaUrl(resolvedLoc);
      if (!safeLoc) {
        res.writeHead(502, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ error: 'disallowed_redirect' }));
        return;
      }
      return handleMediaProxy(req, res, safeLoc, queryToken, redirectDepth + 1, extraCookieHeader);
    }

    const upstreamContentType = upstream.headers.get('content-type') || '';
    const isHls = isHlsPlaylistTarget(safeUrl, upstreamContentType);
    const hasContentEncoding = !!upstream.headers.get('content-encoding');

    // Rewrite HLS (.m3u8) playlists so every sub-playlist, audio track, init map, and media segment
    // resolves cleanly through /api/v1/media/proxy with an accurate uncompressed Content-Length.
    if (isHls && upstream.status >= 200 && upstream.status < 300) {
      const outHeaders = {
        'content-type': 'application/vnd.apple.mpegurl; charset=utf-8',
        'cache-control': upstream.headers.get('cache-control') || 'max-age=600',
      };
      if (req.method === 'HEAD') {
        res.writeHead(upstream.status, outHeaders);
        res.end();
        return;
      }
      const rawText = await upstream.text();
      if (rawText.length > 2 * 1024 * 1024) {
        res.writeHead(502, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ error: 'playlist_too_large' }));
        return;
      }
      const rewritten = rewriteHlsPlaylistForProxy(rawText, safeUrl, queryToken);
      const buf = Buffer.from(rewritten, 'utf8');
      outHeaders['content-length'] = String(buf.byteLength);
      res.writeHead(upstream.status, outHeaders);
      res.end(buf);
      return;
    }

    const outHeaders = {};
    for (const h of ['content-type', 'content-length', 'content-range', 'accept-ranges', 'cache-control', 'etag', 'last-modified']) {
      if (h === 'content-length' && hasContentEncoding) continue;
      const val = upstream.headers.get(h);
      if (val) outHeaders[h] = val;
    }
    if (!outHeaders['accept-ranges']) {
      outHeaders['accept-ranges'] = 'bytes';
    }
    res.writeHead(upstream.status, outHeaders);
    if (req.method === 'HEAD' || !upstream.body) {
      res.end();
      return;
    }
    const stream = Readable.fromWeb(upstream.body);
    stream.on('error', () => {
      try { res.end(); } catch {}
    });
    req.on('close', () => {
      try { stream.destroy(); } catch {}
    });
    stream.pipe(res);
  } catch (err) {
    if (!res.headersSent) {
      res.writeHead(502, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({ error: 'media_proxy_failed', detail: err instanceof Error ? err.message : String(err) }));
    } else {
      try { res.end(); } catch {}
    }
  }
}
