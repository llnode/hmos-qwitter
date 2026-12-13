import http from 'node:http';
import crypto from 'node:crypto';
import { BridgeStore } from './store.mjs';
import { XBridgeEngine } from './xEngine.mjs';
import { handleMediaProxy } from './mediaProxy.mjs';

const PORT = Number(process.env.PORT || 8787);
const BIND_HOST = process.env.BIND_HOST || '0.0.0.0';
const DATA_DIR = process.env.DATA_DIR || './data';
const BRIDGE_TOKEN = String(process.env.BRIDGE_TOKEN || '').trim();

if (!BRIDGE_TOKEN || BRIDGE_TOKEN.length < 16) {
  console.error('[qwitter-bridge] FATAL: BRIDGE_TOKEN must be set (at least 16 chars).');
  process.exit(1);
}

const store = new BridgeStore(DATA_DIR);
const engine = new XBridgeEngine(store, {
  upstreamProxy: process.env.UPSTREAM_PROXY || '',
  feedPollIntervalSec: Number(process.env.FEED_POLL_INTERVAL_SEC || 60),
  pushPollIntervalSec: Number(process.env.PUSH_POLL_INTERVAL_SEC || 60),
  maxBrowserRssMb: Number(process.env.MAX_BROWSER_RSS_MB || 650),
});
engine.startSchedulers();

function safeEqual(a, b) {
  const bufA = Buffer.from(String(a || ''));
  const bufB = Buffer.from(String(b || ''));
  if (bufA.length !== bufB.length) return false;
  return crypto.timingSafeEqual(bufA, bufB);
}

function isAuthorized(req, urlObj, allowQueryToken = false) {
  const auth = String(req.headers.authorization || '');
  if (auth.startsWith('Bearer ')) {
    if (safeEqual(auth.slice(7).trim(), BRIDGE_TOKEN)) return true;
  }
  const headerToken = String(req.headers['x-bridge-token'] || '').trim();
  if (headerToken && safeEqual(headerToken, BRIDGE_TOKEN)) return true;
  if (allowQueryToken) {
    const qToken = urlObj.searchParams.get('token') || '';
    if (qToken && safeEqual(qToken, BRIDGE_TOKEN)) return true;
  }
  return false;
}

function sendJson(res, status, data) {
  const body = JSON.stringify(data);
  res.writeHead(status, {
    'Content-Type': 'application/json; charset=utf-8',
    'Content-Length': Buffer.byteLength(body),
    'Cache-Control': 'no-store',
  });
  res.end(body);
}

function readJsonBody(req, maxBytes = 1024 * 1024) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    let total = 0;
    req.on('data', (chunk) => {
      total += chunk.length;
      if (total > maxBytes) {
        reject(new Error('payload_too_large'));
        req.destroy();
        return;
      }
      chunks.push(chunk);
    });
    req.on('end', () => {
      const raw = Buffer.concat(chunks).toString('utf8').trim();
      if (!raw) return resolve({});
      try {
        resolve(JSON.parse(raw));
      } catch {
        reject(new Error('invalid_json'));
      }
    });
    req.on('error', reject);
  });
}

const server = http.createServer(async (req, res) => {
  const urlObj = new URL(req.url || '/', `http://${req.headers.host || 'localhost'}`);
  const path = urlObj.pathname;
  const method = (req.method || 'GET').toUpperCase();

  try {
    // Public liveness probe (no sensitive data)
    if (method === 'GET' && (path === '/api/v1/health' || path === '/health')) {
      return sendJson(res, 200, {
        ok: true,
        service: 'qwitter-bridge',
        version: '1.3.0',
        domain: String(process.env.BRIDGE_DOMAIN || '').trim(),
        httpsConfigured: Boolean(String(process.env.BRIDGE_DOMAIN || '').trim()),
      });
    }

    // Media proxy accepts ?token=... so ArkUI Image() & mpv can stream directly
    if ((method === 'GET' || method === 'HEAD') && path === '/api/v1/media/proxy') {
      if (!isAuthorized(req, urlObj, true)) {
        return sendJson(res, 401, { error: 'unauthorized' });
      }
      const targetUrl = urlObj.searchParams.get('url') || '';
      const queryToken = urlObj.searchParams.get('token') || '';
      return await handleMediaProxy(req, res, targetUrl, queryToken);
    }

    // All other endpoints require strict Bearer or X-Bridge-Token header
    if (!isAuthorized(req, urlObj, false)) {
      return sendJson(res, 401, { error: 'unauthorized' });
    }

    if (method === 'GET' && path === '/api/v1/status') {
      return sendJson(res, 200, engine.getStatus());
    }

    if (method === 'POST' && path === '/api/v1/session/sync') {
      const body = await readJsonBody(req);
      const result = await engine.syncSession(body);
      return sendJson(res, 200, { ok: true, ...result });
    }

    if (method === 'POST' && path === '/api/v1/session/logout') {
      await engine.logoutSession();
      return sendJson(res, 200, { ok: true });
    }

    // Cloud X Login (direct login on VPS Firefox — zero phone WebView login!)
    if (method === 'POST' && path === '/api/v1/auth/login/start') {
      const body = await readJsonBody(req);
      const result = await engine.startCloudLogin(body);
      return sendJson(res, 200, result);
    }

    if (method === 'POST' && path === '/api/v1/auth/login/submit') {
      const body = await readJsonBody(req);
      const result = await engine.submitCloudLoginChallenge(body);
      return sendJson(res, 200, result);
    }

    if (method === 'GET' && path === '/api/v1/auth/login/status') {
      return sendJson(res, 200, engine.getCloudLoginStatus());
    }

    if (method === 'POST' && path === '/api/v1/auth/login/cancel') {
      const result = await engine.cancelCloudLogin();
      return sendJson(res, 200, result);
    }

    // QID Push binding & dedicated VPS token exchange
    if (method === 'POST' && path === '/api/v1/qid/sync') {
      const body = await readJsonBody(req);
      const result = engine.syncQidPushState(body);
      return sendJson(res, 200, result);
    }

    if (method === 'POST' && path === '/api/v1/qid/exchange-vps-token') {
      const body = await readJsonBody(req);
      const result = await engine.exchangeVpsQidAuthCode(body);
      return sendJson(res, 200, result);
    }

    if (method === 'POST' && path === '/api/v1/qid/logout') {
      store.clearQidPushTokens();
      return sendJson(res, 200, { ok: true });
    }

    if (method === 'GET' && path === '/api/v1/feed/home') {
      const tab = Number(urlObj.searchParams.get('tab') || 0);
      const limit = Number(urlObj.searchParams.get('limit') || 60);
      const offset = Number(urlObj.searchParams.get('offset') || 0);
      const refresh = urlObj.searchParams.get('refresh') === '1';
      const loadMore = urlObj.searchParams.get('loadMore') === '1';
      const translateLang = urlObj.searchParams.get('translateLang') || '';
      const data = await engine.fetchHome(tab, { refresh, loadMore, limit, offset, translateLang });
      return sendJson(res, 200, { ok: true, ...data });
    }

    const tweetMatch = path.match(/^\/api\/v1\/tweet\/([0-9]+)$/);
    if (method === 'GET' && tweetMatch) {
      const refresh = urlObj.searchParams.get('refresh') === '1';
      const translateLang = urlObj.searchParams.get('translateLang') || '';
      const data = await engine.fetchTweetDetail(tweetMatch[1], { refresh, translateLang });
      return sendJson(res, 200, { ok: true, ...data });
    }

    const profileMatch = path.match(/^\/api\/v1\/profile\/([^/]+)$/);
    if (method === 'GET' && profileMatch) {
      const handle = decodeURIComponent(profileMatch[1]);
      const tab = Number(urlObj.searchParams.get('tab') || 0);
      const offset = Number(urlObj.searchParams.get('offset') || 0);
      const limit = Number(urlObj.searchParams.get('limit') || 60);
      const refresh = urlObj.searchParams.get('refresh') === '1';
      const loadMore = urlObj.searchParams.get('loadMore') === '1';
      const translateLang = urlObj.searchParams.get('translateLang') || '';
      const data = await engine.fetchProfile(handle, { tab, offset, limit, refresh, loadMore, translateLang });
      return sendJson(res, 200, { ok: true, ...data });
    }

    if (method === 'GET' && path === '/api/v1/search') {
      const q = urlObj.searchParams.get('q') || '';
      const mode = urlObj.searchParams.get('mode') || 'top';
      const loadMore = urlObj.searchParams.get('loadMore') === '1';
      const cursor = urlObj.searchParams.get('cursor') || '';
      const translateLang = urlObj.searchParams.get('translateLang') || '';
      const data = await engine.fetchSearch(q, { mode, loadMore, cursor, translateLang });
      return sendJson(res, 200, { ok: true, ...data });
    }

    // Official X Explore / Default Search Discovery API
    if (method === 'GET' && path === '/api/v1/explore') {
      const tab = urlObj.searchParams.get('tab') || 'for_you';
      const refresh = urlObj.searchParams.get('refresh') === '1';
      const translateLang = urlObj.searchParams.get('translateLang') || '';
      const data = await engine.fetchExplore({ tab, refresh, translateLang });
      return sendJson(res, 200, { ok: true, ...data });
    }

    // Cloud Browser Translation API (batch + single tweet)
    if (method === 'POST' && path === '/api/v1/translate') {
      const body = await readJsonBody(req);
      const data = await engine.translatePosts({
        items: Array.isArray(body.items) ? body.items : [],
        targetLang: body.targetLang || body.lang || '',
      });
      return sendJson(res, 200, data);
    }

    const transMatch = path.match(/^\/api\/v1\/translate\/([0-9]+)$/);
    if (method === 'GET' && transMatch) {
      const lang = urlObj.searchParams.get('lang') || urlObj.searchParams.get('targetLang') || '';
      const fallbackText = urlObj.searchParams.get('text') || '';
      const data = await engine.translateTweetById(transMatch[1], lang, fallbackText);
      return sendJson(res, 200, data);
    }

    if (method === 'GET' && path === '/api/v1/notifications') {
      const tab = Number(urlObj.searchParams.get('tab') || 0);
      const refresh = urlObj.searchParams.get('refresh') === '1';
      const data = await engine.fetchNotifications(tab, { refresh, dispatchPushes: false });
      return sendJson(res, 200, { ok: true, ...data });
    }

    if (method === 'GET' && path === '/api/v1/dm/conversations') {
      const refresh = urlObj.searchParams.get('refresh') === '1';
      const data = await engine.fetchDmInbox({ refresh, dispatchPushes: false });
      return sendJson(res, 200, { ok: true, ...data });
    }

    const dmMsgMatch = path.match(/^\/api\/v1\/dm\/conversations\/([^/]+)\/messages$/);
    if (method === 'GET' && dmMsgMatch) {
      const convId = decodeURIComponent(dmMsgMatch[1]);
      const refresh = urlObj.searchParams.get('refresh') === '1';
      const limit = Number(urlObj.searchParams.get('limit') || 120);
      const beforeTs = Number(urlObj.searchParams.get('beforeTs') || 0);
      const autoBackfill = urlObj.searchParams.get('backfill') !== '0';
      const data = await engine.fetchDmMessages(convId, { refresh, limit, beforeTs, autoBackfill });
      return sendJson(res, 200, { ok: true, ...data });
    }

    if (method === 'POST' && path === '/api/v1/dm/send') {
      const body = await readJsonBody(req);
      const data = await engine.sendDmMessage(body);
      return sendJson(res, 200, data);
    }

    if ((method === 'POST' || method === 'DELETE') && path === '/api/v1/dm/reaction') {
      const body = await readJsonBody(req);
      const data = await engine.sendDmReaction({
        ...body,
        remove: method === 'DELETE' || body.remove === true,
      });
      return sendJson(res, 200, data);
    }

    const actMatch = path.match(/^\/api\/v1\/actions\/(like|unlike|retweet|unretweet|bookmark|unbookmark|tweet|reply)$/);
    if (method === 'POST' && actMatch) {
      const body = await readJsonBody(req);
      const data = await engine.performAction(actMatch[1], body);
      return sendJson(res, 200, data);
    }

    if (method === 'GET' && path === '/api/v1/push/config') {
      const cfg = store.getPushConfig();
      const qidToks = store.getQidPushTokens();
      return sendJson(res, 200, {
        ok: true,
        config: cfg,
        qid: {
          sub: cfg.qidSub || qidToks.sub || '',
          email: cfg.qidEmail || qidToks.email || '',
          hasRefreshToken: Boolean(qidToks.refreshToken),
          hasToken: Boolean(qidToks.idToken || qidToks.accessToken),
          appSecretConfigured: Boolean(String(process.env.QPUSH_APP_SECRET || '').trim()),
        },
      });
    }

    if (method === 'PUT' && path === '/api/v1/push/config') {
      const body = await readJsonBody(req);
      const next = store.setPushConfig(body);
      return sendJson(res, 200, { ok: true, config: next });
    }

    if (method === 'POST' && path === '/api/v1/push/test') {
      const body = await readJsonBody(req).catch(() => ({}));
      const cfg = { ...store.getPushConfig(), ...(body && typeof body === 'object' ? body : {}), enabled: true };
      const result = await engine.dispatchConfiguredPush({
        title: 'Qwitter · Q Push 推送测试',
        body: `来自 ${engine.getStatus().session.handle ? '@' + engine.getStatus().session.handle : 'Qwitter Bridge'} 的推送链路已连通，点击直达 Qwitter 通知页！`,
        url: 'qwitter://notifications',
        group: 'qwitter',
        kind: 'mention',
        category: 'IM',
      }, cfg);
      store.logPush('test', '测试推送', result.ok, result.detail);
      return sendJson(res, result.ok ? 200 : 502, { ok: result.ok, detail: result.detail });
    }

    return sendJson(res, 404, { error: 'not_found' });
  } catch (err) {
    const msg = err instanceof Error ? err.message : String(err);
    const code = msg === 'no_session_cookies' ? 409 :
      (msg.startsWith('missing_') || msg.startsWith('invalid_') || msg === 'empty_tweet_text' || msg === 'empty_query' ? 400 : 500);
    return sendJson(res, code, { ok: false, error: msg });
  }
});

server.listen(PORT, BIND_HOST, () => {
  console.log(`[qwitter-bridge] v1.3.0 listening on http://${BIND_HOST}:${PORT}`);
});

async function gracefulShutdown() {
  console.log('[qwitter-bridge] shutting down...');
  server.close();
  await engine.shutdown();
  store.close();
  process.exit(0);
}

process.on('SIGINT', gracefulShutdown);
process.on('SIGTERM', gracefulShutdown);
