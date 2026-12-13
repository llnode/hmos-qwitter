const QPUSH_KEY_RE = /^qp_[A-Za-z0-9_-]{12,128}$/;
const QID_ISSUER_DEFAULT = 'https://account.qabc.net';
const QID_CLIENT_ID_DEFAULT = 'qid_app_qwitter';

function isAllowedPushUrl(rawUrl) {
  const clean = String(rawUrl || '').trim();
  if (!clean || clean.length > 512) return false;
  return /^https?:\/\//i.test(clean) || /^qwitter:\/\//i.test(clean);
}

export function buildQwitterDeepLink({ kind = 'notification', targetPath = '', convId = '', handle = '' } = {}) {
  if (kind === 'dm' && convId) {
    return `qwitter://chat/${encodeURIComponent(String(convId))}`;
  }
  const cleanPath = String(targetPath || '').trim();
  const statusMatch = cleanPath.match(/\/status\/(\d{1,24})/);
  if (statusMatch) {
    return `qwitter://tweet/${statusMatch[1]}`;
  }
  if (kind === 'follow' && handle) {
    return `qwitter://profile/${encodeURIComponent(String(handle).replace(/^@/, ''))}`;
  }
  const profileMatch = cleanPath.match(/^\/([A-Za-z0-9_]{1,15})\/?$/);
  if (profileMatch && !['home', 'notifications', 'messages', 'explore', 'search', 'settings'].includes(profileMatch[1].toLowerCase())) {
    return `qwitter://profile/${profileMatch[1]}`;
  }
  return 'qwitter://notifications';
}

export function resolvePushCategory(kind = 'generic') {
  const k = String(kind || '').toLowerCase();
  if (k === 'dm' || k === 'reply' || k === 'mention' || k === 'quote') return 'IM';
  return 'DEVICE_REMINDER';
}

export async function exchangeQidAuthCode({
  code,
  codeVerifier,
  redirectUri = 'qwitter://auth/callback',
  clientId = QID_CLIENT_ID_DEFAULT,
  issuer = QID_ISSUER_DEFAULT,
  fetcher = fetch,
}) {
  const base = String(issuer || QID_ISSUER_DEFAULT).trim().replace(/\/+$/, '');
  const resp = await fetcher(`${base}/oauth2/token`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Accept: 'application/json' },
    body: JSON.stringify({
      grant_type: 'authorization_code',
      client_id: clientId,
      code: String(code || '').trim(),
      redirect_uri: String(redirectUri || 'qwitter://auth/callback').trim(),
      code_verifier: String(codeVerifier || '').trim(),
    }),
    signal: AbortSignal.timeout(12000),
  });
  const data = await resp.json().catch(() => ({}));
  if (!resp.ok || !data.access_token) {
    throw new Error(data.error_description || data.error || `qid_exchange_http_${resp.status}`);
  }
  let user = {};
  try {
    const uiResp = await fetcher(`${base}/oauth2/userinfo`, {
      headers: { Authorization: `Bearer ${data.access_token}`, Accept: 'application/json' },
      signal: AbortSignal.timeout(8000),
    });
    if (uiResp.ok) user = await uiResp.json().catch(() => ({}));
  } catch {}
  return {
    sub: String(user.sub || ''),
    email: String(user.email || ''),
    name: String(user.name || user.preferred_username || ''),
    accessToken: String(data.access_token || ''),
    idToken: String(data.id_token || ''),
    refreshToken: String(data.refresh_token || ''),
    expiresAtMs: Date.now() + Math.max(60, Number(data.expires_in || 3600)) * 1000,
  };
}

export async function refreshQidTokens({
  refreshToken,
  clientId = QID_CLIENT_ID_DEFAULT,
  issuer = QID_ISSUER_DEFAULT,
  fetcher = fetch,
}) {
  const base = String(issuer || QID_ISSUER_DEFAULT).trim().replace(/\/+$/, '');
  const resp = await fetcher(`${base}/oauth2/token`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Accept: 'application/json' },
    body: JSON.stringify({
      grant_type: 'refresh_token',
      client_id: clientId,
      refresh_token: String(refreshToken || '').trim(),
    }),
    signal: AbortSignal.timeout(12000),
  });
  const data = await resp.json().catch(() => ({}));
  if (!resp.ok || !data.access_token) {
    return null;
  }
  return {
    accessToken: String(data.access_token || ''),
    idToken: String(data.id_token || ''),
    refreshToken: String(data.refresh_token || refreshToken),
    expiresAtMs: Date.now() + Math.max(60, Number(data.expires_in || 3600)) * 1000,
  };
}

/**
 * Dispatches notifications to Q Push (3-tier: Server-to-Server QID app_secret -> User QID JWT w/ auto-refresh -> Webhook qp_ key),
 * MeoW, or custom Webhook.
 */
export async function dispatchPush(
  cfg,
  { title, body, url = '', group = 'qwitter', kind = 'generic', category = '' },
  { qidTokens = null, onQidTokensUpdated = null, env = process.env, fetcher = fetch } = {}
) {
  if (!cfg || !cfg.enabled) {
    return { ok: false, detail: 'push_disabled' };
  }
  const cleanTitle = String(title || 'Qwitter').trim().slice(0, 120);
  const cleanBody = String(body || '').trim().slice(0, 500);
  const cleanUrl = String(url || '').trim();
  const resolvedCategory = category || resolvePushCategory(kind);

  try {
    if (cfg.provider === 'qpush') {
      const base = String(cfg.qpushBase || env.QPUSH_API_BASE || 'https://push.qabc.net').trim().replace(/\/+$/, '');
      const appId = String(env.QPUSH_APP_ID || QID_CLIENT_ID_DEFAULT).trim();
      const appSecret = String(env.QPUSH_APP_SECRET || '').trim();
      const qidSub = String(cfg.qidSub || qidTokens?.sub || '').trim();
      const mode = String(cfg.qpushMode || 'auto').toLowerCase();

      const basePayload = {
        title: cleanTitle,
        body: cleanBody,
        group: String(group || 'qwitter').slice(0, 48),
        level: 'active',
        category: resolvedCategory,
        ttl: 86400,
      };
      if (isAllowedPushUrl(cleanUrl)) {
        basePayload.url = cleanUrl;
      }

      // Tier 1: First-party Server-to-Server QID Push (`POST /api/v1/apps/push`)
      if (mode !== 'key' && appSecret && qidSub) {
        const resp = await fetcher(`${base}/api/v1/apps/push`, {
          method: 'POST',
          headers: {
            'Content-Type': 'application/json',
            'User-Agent': 'Qwitter-Bridge/1.2',
            'X-QPush-App-Id': appId,
            'X-QPush-App-Secret': appSecret,
          },
          body: JSON.stringify({ ...basePayload, qid_sub: qidSub }),
          signal: AbortSignal.timeout(10000),
        });
        const text = await resp.text().catch(() => '');
        if (resp.ok) {
          return { ok: true, detail: `qpush_app_ok:${resp.status}` };
        }
        return { ok: false, detail: `qpush_app_http_${resp.status}:${text.slice(0, 120)}` };
      }

      // Tier 2: User-authenticated QID Push (`POST /api/v1/qid/push`) — zero server secret required!
      if (mode !== 'key' && qidTokens && (qidTokens.idToken || qidTokens.accessToken || qidTokens.refreshToken)) {
        let bearer = qidTokens.idToken || qidTokens.accessToken || '';
        const expiring = !bearer || (qidTokens.expiresAtMs > 0 && Date.now() >= qidTokens.expiresAtMs - 120_000);
        if (expiring && qidTokens.refreshToken) {
          const refreshed = await refreshQidTokens({
            refreshToken: qidTokens.refreshToken,
            clientId: appId,
            issuer: env.QID_ISSUER || QID_ISSUER_DEFAULT,
            fetcher,
          });
          if (refreshed) {
            bearer = refreshed.idToken || refreshed.accessToken;
            if (typeof onQidTokensUpdated === 'function') {
              onQidTokensUpdated(refreshed);
            }
          }
        }
        if (bearer) {
          const resp = await fetcher(`${base}/api/v1/qid/push`, {
            method: 'POST',
            headers: {
              'Content-Type': 'application/json',
              'User-Agent': 'Qwitter-Bridge/1.2',
              Authorization: `Bearer ${bearer}`,
            },
            body: JSON.stringify(basePayload),
            signal: AbortSignal.timeout(10000),
          });
          const text = await resp.text().catch(() => '');
          if (resp.ok) {
            return { ok: true, detail: `qpush_qid_ok:${resp.status}` };
          }
          // If token just expired and we haven't refreshed yet, retry once with refresh_token
          if (resp.status === 401 && qidTokens.refreshToken && !expiring) {
            const refreshed = await refreshQidTokens({
              refreshToken: qidTokens.refreshToken,
              clientId: appId,
              issuer: env.QID_ISSUER || QID_ISSUER_DEFAULT,
              fetcher,
            });
            if (refreshed) {
              if (typeof onQidTokensUpdated === 'function') onQidTokensUpdated(refreshed);
              const retryResp = await fetcher(`${base}/api/v1/qid/push`, {
                method: 'POST',
                headers: {
                  'Content-Type': 'application/json',
                  'User-Agent': 'Qwitter-Bridge/1.2',
                  Authorization: `Bearer ${refreshed.idToken || refreshed.accessToken}`,
                },
                body: JSON.stringify(basePayload),
                signal: AbortSignal.timeout(10000),
              });
              const retryText = await retryResp.text().catch(() => '');
              if (retryResp.ok) {
                return { ok: true, detail: `qpush_qid_ok:${retryResp.status}` };
              }
              return { ok: false, detail: `qpush_qid_http_${retryResp.status}:${retryText.slice(0, 120)}` };
            }
          }
          // If QID failed and user also configured a qp_ fallback key in auto mode, fall through to Tier 3
          if (!(mode === 'auto' && QPUSH_KEY_RE.test(String(cfg.qpushKey || '').trim()))) {
            return { ok: false, detail: `qpush_qid_http_${resp.status}:${text.slice(0, 120)}` };
          }
        }
      }

      // Tier 3: Direct Webhook Key (`POST /push/{qp_key}`)
      const key = String(cfg.qpushKey || '').trim();
      if (!QPUSH_KEY_RE.test(key)) {
        return { ok: false, detail: qidSub ? 'qid_token_expired_or_missing' : 'qpush_not_bound' };
      }
      const endpoint = `${base}/push/${encodeURIComponent(key)}`;
      const resp = await fetcher(endpoint, {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json',
          'User-Agent': 'Qwitter-Bridge/1.2',
        },
        body: JSON.stringify(basePayload),
        signal: AbortSignal.timeout(10000),
      });
      const text = await resp.text().catch(() => '');
      if (!resp.ok) {
        return { ok: false, detail: `qpush_http_${resp.status}:${text.slice(0, 120)}` };
      }
      return { ok: true, detail: `qpush_key_ok:${resp.status}` };
    }

    if (cfg.provider === 'meow') {
      const nick = String(cfg.meowNick || '').trim();
      if (!nick || /[/\\?#\s]/.test(nick)) {
        return { ok: false, detail: 'invalid_meow_nick' };
      }
      const endpoint = `https://api.chuckfang.com/${encodeURIComponent(nick)}?category=Qwitter`;
      const payload = { title: cleanTitle, msg: cleanBody };
      if (/^https?:\/\//i.test(cleanUrl)) payload.url = cleanUrl;
      const resp = await fetcher(endpoint, {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json',
          'User-Agent': 'Qwitter-Bridge/1.2',
        },
        body: JSON.stringify(payload),
        signal: AbortSignal.timeout(10000),
      });
      const text = await resp.text().catch(() => '');
      if (!resp.ok) {
        return { ok: false, detail: `meow_http_${resp.status}:${text.slice(0, 120)}` };
      }
      return { ok: true, detail: `meow_ok:${resp.status}` };
    }

    if (cfg.provider === 'webhook') {
      const webhookUrl = String(cfg.webhookUrl || '').trim();
      if (!/^https?:\/\//i.test(webhookUrl)) {
        return { ok: false, detail: 'invalid_webhook_url' };
      }
      const resp = await fetcher(webhookUrl, {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json',
          'User-Agent': 'Qwitter-Bridge/1.2',
        },
        body: JSON.stringify({
          source: 'qwitter-bridge',
          kind,
          title: cleanTitle,
          body: cleanBody,
          url: cleanUrl,
          timestamp: Date.now(),
        }),
        signal: AbortSignal.timeout(10000),
      });
      if (!resp.ok) {
        return { ok: false, detail: `webhook_http_${resp.status}` };
      }
      return { ok: true, detail: `webhook_ok:${resp.status}` };
    }

    return { ok: false, detail: 'unsupported_provider' };
  } catch (err) {
    return { ok: false, detail: `network_error:${err instanceof Error ? err.message : String(err)}` };
  }
}

export function shouldNotifyItem(cfg, item) {
  if (!cfg || !cfg.enabled || !item) return false;
  const kind = item.kind || 'generic';
  if (kind === 'reply' || kind === 'mention' || kind === 'quote') {
    return cfg.notifyMentionsReplies !== false;
  }
  if (kind === 'like' || kind === 'repost') {
    return !!cfg.notifyLikesReposts;
  }
  if (kind === 'follow') {
    return cfg.notifyFollows !== false;
  }
  return true;
}
