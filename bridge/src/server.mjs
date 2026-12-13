import http from 'node:http';
import crypto from 'node:crypto';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { AccountManager } from './accountManager.mjs';
import { normalizeIncomingCookies } from './xEngine.mjs';
import { handleMediaProxy } from './mediaProxy.mjs';
import {
  MAX_OTA_BUNDLE_BYTES,
  OTA_RELOAD_EXIT_CODE,
  downloadGithubBridgeArchive,
  stageAndApplyOtaBundle,
} from './otaUpdater.mjs';

const __dirname = dirname(fileURLToPath(import.meta.url));
const PORT = Number(process.env.PORT || 8787);
const BIND_HOST = process.env.BIND_HOST || '0.0.0.0';
const DATA_DIR = process.env.DATA_DIR || './data';
const BAKED_DIR = resolve(process.env.QWITTER_BAKED_DIR || resolve(__dirname, '..'));
const OTA_CAPABLE = process.env.QWITTER_OTA_SUPERVISED === '1';
const OTA_ACTIVE = process.env.QWITTER_OTA_ACTIVE === '1';
const BRIDGE_TOKEN = String(process.env.BRIDGE_TOKEN || '').trim();
const BRIDGE_VERSION = '1.6.7';
let otaUpgradeInProgress = false;

if (!BRIDGE_TOKEN || BRIDGE_TOKEN.length < 16) {
  console.error('[qwitter-bridge] FATAL: BRIDGE_TOKEN must be set (at least 16 chars).');
  process.exit(1);
}

const accountManager = new AccountManager(DATA_DIR, {
  upstreamProxy: process.env.UPSTREAM_PROXY || '',
  feedPollIntervalSec: Number(process.env.FEED_POLL_INTERVAL_SEC || 60),
  pushPollIntervalSec: Number(process.env.PUSH_POLL_INTERVAL_SEC || 60),
  maxBrowserRssMb: Number(process.env.MAX_BROWSER_RSS_MB || 900),
  browserIdleSleepSec: process.env.BROWSER_IDLE_SLEEP_SEC ?? 300,
});
accountManager.startSchedulers();

function safeEqual(a, b) {
  const bufA = Buffer.from(String(a || ''));
  const bufB = Buffer.from(String(b || ''));
  if (bufA.length !== bufB.length) return false;
  return crypto.timingSafeEqual(bufA, bufB);
}

function extractBearerToken(req) {
  const auth = String(req.headers.authorization || '');
  if (auth.startsWith('Bearer ')) {
    return auth.slice(7).trim();
  }
  return '';
}

function isAuthorized(req, urlObj, allowQueryToken = false) {
  const bearer = extractBearerToken(req);
  if (bearer && safeEqual(bearer, BRIDGE_TOKEN)) return true;
  const headerToken = String(req.headers['x-bridge-token'] || '').trim();
  if (headerToken && safeEqual(headerToken, BRIDGE_TOKEN)) return true;
  if (allowQueryToken) {
    const qToken = urlObj.searchParams.get('token') || '';
    if (qToken && safeEqual(qToken, BRIDGE_TOKEN)) return true;
  }
  return false;
}

function extractRequestedAccount(req, urlObj) {
  const fromHeader = String(req.headers['x-qwitter-account'] || '').trim();
  if (fromHeader) return fromHeader;
  const fromQuery = String(urlObj.searchParams.get('account') || '').trim();
  return fromQuery;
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

function readRawBody(req, maxBytes = MAX_OTA_BUNDLE_BYTES) {
  return new Promise((resolveBuf, reject) => {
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
    req.on('end', () => resolveBuf(Buffer.concat(chunks)));
    req.on('error', reject);
  });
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
  const rootStore = accountManager.getRootStore();

  try {
    // Public liveness probe (no sensitive data)
    if (method === 'GET' && (path === '/api/v1/health' || path === '/health')) {
      return sendJson(res, 200, {
        ok: true,
        service: 'qwitter-bridge',
        version: BRIDGE_VERSION,
        otaCapable: OTA_CAPABLE,
        otaActive: OTA_ACTIVE,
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
      let tonCookies = '';
      if (/^https:\/\/ton\.twimg\.com\//i.test(targetUrl)) {
        try {
          const mediaAcct = String(req.headers['x-qwitter-account'] || urlObj.searchParams.get('account') || '').trim();
          const mediaEngine = accountManager.getEngine(mediaAcct, { strict: false });
          const hdrs = mediaEngine.buildHttpHeaders('https://x.com/messages');
          if (hdrs && hdrs.Cookie) tonCookies = hdrs.Cookie;
        } catch {}
      }
      return await handleMediaProxy(req, res, targetUrl, queryToken, 0, tonCookies);
    }

    // QID-authenticated Cloud X Account Read API:
    // Allows QID-signed-in Qwitter clients to fetch X account metadata from their private VPS
    // using EITHER standard Bridge Token OR a verified QID OAuth2 Bearer token matching the bound QID sub!
    if (method === 'GET' && path === '/api/v1/qid/accounts') {
      if (isAuthorized(req, urlObj, false)) {
        if (accountManager.hasAccountsNeedingIdentityHeal()) {
          await accountManager.healMissingAccountIdentities().catch(() => {});
        }
        const list = accountManager.listAccounts();
        const pushCfg = rootStore.getPushConfig();
        const qidToks = rootStore.getQidPushTokens();
        return sendJson(res, 200, {
          ok: true,
          authMethod: 'bridge_token',
          qidSub: pushCfg.qidSub || qidToks.sub || '',
          ...list,
        });
      }
      const qidBearer = extractBearerToken(req);
      const verified = await accountManager.verifyQidOwnerToken(qidBearer);
      if (!verified.ok) {
        return sendJson(res, verified.status || 401, { ok: false, error: verified.error || 'unauthorized' });
      }
      if (accountManager.hasAccountsNeedingIdentityHeal()) {
        await accountManager.healMissingAccountIdentities().catch(() => {});
      }
      const list = accountManager.listAccounts();
      return sendJson(res, 200, {
        ok: true,
        authMethod: 'qid',
        qidSub: verified.sub,
        qidEmail: verified.email,
        qidName: verified.name,
        ...list,
      });
    }

    // All other endpoints require strict Bearer or X-Bridge-Token header
    if (!isAuthorized(req, urlObj, false)) {
      return sendJson(res, 401, { error: 'unauthorized' });
    }

    // ── Cloud API Self-Upgrade (OTA Hot-Reload, Zero SSH needed) ────────
    if (method === 'POST' && path === '/api/v1/system/upgrade') {
      if (!OTA_CAPABLE) {
        return sendJson(res, 409, {
          ok: false,
          requiresDockerRebuild: true,
          error: 'ota_supervisor_not_active',
        });
      }
      if (otaUpgradeInProgress) {
        return sendJson(res, 409, { ok: false, error: 'upgrade_already_in_progress' });
      }
      otaUpgradeInProgress = true;
      try {
        const contentType = String(req.headers['content-type'] || '').toLowerCase();
        let bundleBuffer = null;
        if (contentType.includes('application/gzip') || contentType.includes('application/octet-stream')) {
          bundleBuffer = await readRawBody(req, MAX_OTA_BUNDLE_BYTES);
        } else {
          const body = await readJsonBody(req, MAX_OTA_BUNDLE_BYTES);
          if (typeof body.bundleBase64 === 'string' && body.bundleBase64.trim().length > 0) {
            bundleBuffer = Buffer.from(body.bundleBase64.trim(), 'base64');
          } else if (body.source === 'github' || Object.keys(body).length === 0) {
            bundleBuffer = await downloadGithubBridgeArchive();
          } else {
            return sendJson(res, 400, { ok: false, error: 'missing_upgrade_bundle' });
          }
        }

        const applied = stageAndApplyOtaBundle({
          bundleBuffer,
          dataDir: resolve(DATA_DIR),
          bakedDir: BAKED_DIR,
        });
        if (!applied.ok) {
          otaUpgradeInProgress = false;
          const status = applied.requiresDockerRebuild ? 409 : 400;
          return sendJson(res, status, {
            ok: false,
            requiresDockerRebuild: Boolean(applied.requiresDockerRebuild),
            error: applied.error || 'ota_apply_failed',
          });
        }

        console.log(`[qwitter-bridge] OTA staged v${BRIDGE_VERSION} -> v${applied.toVersion}; hot-reloading…`);
        sendJson(res, 200, {
          ok: true,
          mode: 'ota',
          fromVersion: BRIDGE_VERSION,
          toVersion: applied.toVersion,
          restarting: true,
        });

        setTimeout(() => {
          server.close(() => {});
          accountManager.shutdown().finally(() => {
            process.exit(OTA_RELOAD_EXIT_CODE);
          });
        }, 250);
        return;
      } catch (err) {
        otaUpgradeInProgress = false;
        const msg = err instanceof Error ? err.message : String(err);
        return sendJson(res, 500, { ok: false, error: msg || 'ota_upgrade_failed' });
      }
    }

    // ── Multi-Account Management Endpoints ──────────────────────────────
    if (method === 'GET' && path === '/api/v1/accounts') {
      if (accountManager.hasAccountsNeedingIdentityHeal()) {
        await accountManager.healMissingAccountIdentities().catch(() => {});
      }
      const list = accountManager.listAccounts();
      return sendJson(res, 200, { ok: true, ...list });
    }

    if (method === 'POST' && path === '/api/v1/accounts/switch') {
      const body = await readJsonBody(req);
      const target = String(body.accountId || body.handle || '').trim();
      if (!target) {
        return sendJson(res, 400, { ok: false, error: 'missing_account_id' });
      }
      const result = accountManager.switchDefaultAccount(target);
      return sendJson(res, 200, result);
    }

    const delAccMatch = path.match(/^\/api\/v1\/accounts\/([^/]+)$/);
    if (method === 'DELETE' && delAccMatch) {
      const target = decodeURIComponent(delAccMatch[1]);
      const result = await accountManager.removeAccount(target);
      return sendJson(res, 200, result);
    }

    if (method === 'POST' && path === '/api/v1/accounts/remove') {
      const body = await readJsonBody(req);
      const target = String(body.accountId || body.handle || '').trim();
      if (!target) {
        return sendJson(res, 400, { ok: false, error: 'missing_account_id' });
      }
      const result = await accountManager.removeAccount(target);
      return sendJson(res, 200, result);
    }

    // ── Session Sync & Multi-Account Add ────────────────────────────────
    if (method === 'POST' && path === '/api/v1/session/sync') {
      const body = await readJsonBody(req);
      const normalized = normalizeIncomingCookies(
        Array.isArray(body.cookies) && body.cookies.length ? body.cookies : body.cookieHeader
      );
      const result = await accountManager.upsertAccountFromCookies({
        cookies: normalized,
        handleHint: String(body.handle || '').trim(),
        nameHint: String(body.name || '').trim(),
        avatarHint: String(body.avatar || '').trim(),
        userIdHint: String(body.userId || '').trim(),
        setDefault: body.keepDefault !== true,
        mode: String(body.mode || 'add'),
      });
      return sendJson(res, 200, result);
    }

    // Cloud X Login (direct login on VPS Firefox — supports adding Account 1..N without overwriting!)
    if (method === 'POST' && path === '/api/v1/auth/login/start') {
      const body = await readJsonBody(req);
      const result = await accountManager.getCloudLoginEngine().startCloudLogin(body);
      return sendJson(res, 200, result);
    }

    if (method === 'POST' && path === '/api/v1/auth/login/submit') {
      const body = await readJsonBody(req);
      const result = await accountManager.getCloudLoginEngine().submitCloudLoginChallenge(body);
      return sendJson(res, 200, result);
    }

    if (method === 'GET' && path === '/api/v1/auth/login/status') {
      return sendJson(res, 200, accountManager.getCloudLoginEngine().getCloudLoginStatus());
    }

    if (method === 'POST' && path === '/api/v1/auth/login/cancel') {
      const result = await accountManager.getCloudLoginEngine().cancelCloudLogin();
      return sendJson(res, 200, result);
    }

    // QID Push binding & dedicated VPS token exchange (VPS-wide owner config)
    if (method === 'POST' && path === '/api/v1/qid/sync') {
      const body = await readJsonBody(req);
      const result = accountManager.getCloudLoginEngine().syncQidPushState(body);
      return sendJson(res, 200, result);
    }

    if (method === 'POST' && path === '/api/v1/qid/exchange-vps-token') {
      const body = await readJsonBody(req);
      const result = await accountManager.getCloudLoginEngine().exchangeVpsQidAuthCode(body);
      return sendJson(res, 200, result);
    }

    if (method === 'POST' && path === '/api/v1/qid/logout') {
      rootStore.clearQidPushTokens();
      return sendJson(res, 200, { ok: true });
    }

    // ── Per-Account Isolated Endpoints (resolved strictly via X-Qwitter-Account / ?account=) ──
    const requestedAccount = extractRequestedAccount(req, urlObj);
    if (method === 'GET' && path === '/api/v1/status' && accountManager.hasAccountsNeedingIdentityHeal()) {
      await accountManager.healMissingAccountIdentities().catch(() => {});
    }
    const engine = accountManager.resolveEngine(requestedAccount);

    if (method === 'GET' && path === '/api/v1/status') {
      const list = accountManager.listAccounts();
      return sendJson(res, 200, {
        ...engine.getStatus(),
        otaCapable: OTA_CAPABLE,
        otaActive: OTA_ACTIVE,
        defaultAccountId: list.defaultAccountId,
        accountCount: list.accounts.length,
        accounts: list.accounts,
      });
    }

    if (method === 'POST' && path === '/api/v1/session/logout') {
      const activeId = accountManager.getActiveAccountId(requestedAccount);
      if (activeId) {
        const result = await accountManager.removeAccount(activeId);
        return sendJson(res, 200, result);
      }
      await engine.logoutSession();
      return sendJson(res, 200, { ok: true, defaultAccountId: '', accounts: [] });
    }

    if (method === 'GET' && path === '/api/v1/feed/home') {
      const tab = Number(urlObj.searchParams.get('tab') || 0);
      const limit = Number(urlObj.searchParams.get('limit') || 60);
      const offset = Number(urlObj.searchParams.get('offset') || 0);
      const refresh = urlObj.searchParams.get('refresh') === '1';
      const loadMore = urlObj.searchParams.get('loadMore') === '1';
      const translateLang = urlObj.searchParams.get('translateLang') || '';
      const data = await engine.fetchHome(tab, { refresh, loadMore, limit, offset, translateLang });
      return sendJson(res, 200, { ok: true, accountId: engine.accountId, ...data });
    }

    const tweetMatch = path.match(/^\/api\/v1\/tweet\/([0-9]+)$/);
    if (method === 'GET' && tweetMatch) {
      const refresh = urlObj.searchParams.get('refresh') === '1';
      const cursor = urlObj.searchParams.get('cursor') || '';
      const translateLang = urlObj.searchParams.get('translateLang') || '';
      const data = await engine.fetchTweetDetail(tweetMatch[1], { refresh, cursor, translateLang });
      return sendJson(res, 200, { ok: true, accountId: engine.accountId, ...data });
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
      return sendJson(res, 200, { ok: true, accountId: engine.accountId, ...data });
    }

    if (method === 'GET' && path === '/api/v1/search') {
      const q = urlObj.searchParams.get('q') || '';
      const mode = urlObj.searchParams.get('mode') || 'top';
      const loadMore = urlObj.searchParams.get('loadMore') === '1';
      const cursor = urlObj.searchParams.get('cursor') || '';
      const translateLang = urlObj.searchParams.get('translateLang') || '';
      const data = await engine.fetchSearch(q, { mode, loadMore, cursor, translateLang });
      return sendJson(res, 200, { ok: true, accountId: engine.accountId, ...data });
    }

    if (method === 'GET' && path === '/api/v1/explore') {
      const tab = urlObj.searchParams.get('tab') || 'for_you';
      const refresh = urlObj.searchParams.get('refresh') === '1';
      const translateLang = urlObj.searchParams.get('translateLang') || '';
      const data = await engine.fetchExplore({ tab, refresh, translateLang });
      return sendJson(res, 200, { ok: true, accountId: engine.accountId, ...data });
    }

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
      const limit = Number(urlObj.searchParams.get('limit') || 120);
      const offset = Number(urlObj.searchParams.get('offset') || 0);
      const data = await engine.fetchNotifications(tab, { refresh, dispatchPushes: false, limit, offset });
      return sendJson(res, 200, { ok: true, accountId: engine.accountId, ...data });
    }

    if (method === 'GET' && path === '/api/v1/dm/conversations') {
      const refresh = urlObj.searchParams.get('refresh') === '1';
      const data = await engine.fetchDmInbox({ refresh, dispatchPushes: false });
      return sendJson(res, 200, { ok: true, accountId: engine.accountId, ...data });
    }

    const dmMsgMatch = path.match(/^\/api\/v1\/dm\/conversations\/([^/]+)\/messages$/);
    if (method === 'GET' && dmMsgMatch) {
      const convId = decodeURIComponent(dmMsgMatch[1]);
      const refresh = urlObj.searchParams.get('refresh') === '1';
      const limit = Number(urlObj.searchParams.get('limit') || 120);
      const beforeTs = Number(urlObj.searchParams.get('beforeTs') || 0);
      const autoBackfill = urlObj.searchParams.get('backfill') !== '0';
      const data = await engine.fetchDmMessages(convId, { refresh, limit, beforeTs, autoBackfill });
      return sendJson(res, 200, { ok: true, accountId: engine.accountId, ...data });
    }

    if (method === 'POST' && path === '/api/v1/dm/send') {
      const body = await readJsonBody(req);
      const data = await engine.sendDmMessage(body);
      return sendJson(res, 200, data);
    }

    if (method === 'POST' && path === '/api/v1/dm/delete') {
      const body = await readJsonBody(req);
      const data = await engine.deleteDmMessage(body);
      return sendJson(res, 200, data);
    }

    if (method === 'POST' && path === '/api/v1/dm/read') {
      const body = await readJsonBody(req);
      const data = await engine.markDmRead(body);
      return sendJson(res, 200, data);
    }

    if (method === 'GET' && path === '/api/v1/dm/e2ee/status') {
      const st = engine.getXChatE2eeState();
      return sendJson(res, 200, { ok: true, accountId: engine.accountId, unlocked: st.unlocked, locked: !st.unlocked, unlockedAt: st.unlockedAt });
    }

    if (method === 'POST' && path === '/api/v1/dm/unlock') {
      const body = await readJsonBody(req);
      const data = await engine.unlockXChatE2ee(body);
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

    if (method === 'GET' && path === '/api/v1/bookmarks') {
      const cursor = urlObj.searchParams.get('cursor') || '';
      const limit = Number(urlObj.searchParams.get('limit') || 40);
      const translateLang = urlObj.searchParams.get('translateLang') || '';
      const data = await engine.fetchBookmarks({ cursor, limit, translateLang });
      return sendJson(res, 200, { ok: true, accountId: engine.accountId, ...data });
    }

    if (method === 'POST' && path === '/api/v1/media/upload') {
      const body = await readJsonBody(req, 36 * 1024 * 1024);
      const data = await engine.uploadMedia(body);
      return sendJson(res, 200, data);
    }

    const actMatch = path.match(/^\/api\/v1\/actions\/(like|unlike|retweet|unretweet|bookmark|unbookmark|tweet|reply|quote|delete|follow|unfollow|mute|unmute|block|unblock)$/);
    if (method === 'POST' && actMatch) {
      const body = await readJsonBody(req);
      const data = await engine.performAction(actMatch[1], body);
      return sendJson(res, 200, data);
    }

    if (method === 'GET' && path === '/api/v1/push/config') {
      const cfg = rootStore.getPushConfig();
      const qidToks = rootStore.getQidPushTokens();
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
      const next = rootStore.setPushConfig(body);
      return sendJson(res, 200, { ok: true, config: next });
    }

    if (method === 'POST' && path === '/api/v1/push/test') {
      const body = await readJsonBody(req).catch(() => ({}));
      const cfg = { ...rootStore.getPushConfig(), ...(body && typeof body === 'object' ? body : {}), enabled: true };
      const result = await engine.dispatchConfiguredPush({
        title: 'Qwitter · Q Push 推送测试',
        body: `来自 ${engine.getStatus().session.handle ? '@' + engine.getStatus().session.handle : 'Qwitter Bridge'} 的推送链路已连通，点击直达 Qwitter 通知页！`,
        url: 'qwitter://notifications',
        group: 'qwitter',
        kind: 'mention',
        category: 'IM',
      }, cfg);
      rootStore.logPush('test', '测试推送', result.ok, result.detail);
      return sendJson(res, result.ok ? 200 : 502, { ok: result.ok, detail: result.detail });
    }

    return sendJson(res, 404, { error: 'not_found' });
  } catch (err) {
    const msg = err instanceof Error ? err.message : String(err);
    const code =
      msg === 'account_not_found' ? 404 :
      msg === 'no_session_cookies' ? 409 :
      msg === 'max_accounts_reached' ? 409 :
      (msg === 'payload_too_large' || msg === 'media_too_large' ? 413 :
      (msg.startsWith('missing_') || msg.startsWith('invalid_') || msg === 'empty_tweet_text' || msg === 'empty_query' || msg === 'empty_media_data' ? 400 : 500));
    return sendJson(res, code, { ok: false, error: msg });
  }
});

server.listen(PORT, BIND_HOST, () => {
  console.log(`[qwitter-bridge] v${BRIDGE_VERSION} listening on http://${BIND_HOST}:${PORT}`);
});

async function gracefulShutdown() {
  console.log('[qwitter-bridge] shutting down...');
  server.close();
  await accountManager.shutdown();
  process.exit(0);
}

process.on('SIGINT', gracefulShutdown);
process.on('SIGTERM', gracefulShutdown);
