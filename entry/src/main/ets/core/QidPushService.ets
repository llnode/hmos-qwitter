import { common, Want } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { http } from '@kit.NetworkKit';
import {
  generateRandomBase64Url,
  QMART_BROKER_ABILITY,
  QMART_BROKER_BUNDLE,
  QidNativePollHandle,
  QidSdk,
  QidSession,
  sha256Base64Url
} from '@qmart/qid-sdk';
import {
  BRIDGE_ACCOUNTS_SYNC_SEQ_KEY,
  BRIDGE_ENABLED_KEY,
  BRIDGE_TOKEN_KEY,
  BRIDGE_URL_KEY,
  isBridgeConfigured,
  normalizeBridgeUrl
} from '../data/BridgePreferences';
import {
  QID_CLIENT_ID,
  QID_ISSUER,
  QID_REDIRECT_URI,
  QPUSH_API_BASE
} from '../data/QmartFeedbackConfig';
import { BridgeAccountsResult, RemoteBridgeClient } from './RemoteBridgeClient';
import { notifyLocalAppSettingsChanged } from './SoftBusSettingsCodec';

export const QID_SIGNED_IN_KEY: string = 'qyxQidSignedIn';
export const QID_SUB_KEY: string = 'qyxQidSub';
export const QID_NAME_KEY: string = 'qyxQidName';
export const QID_EMAIL_KEY: string = 'qyxQidEmail';
export const QID_AVATAR_KEY: string = 'qyxQidAvatar';
export const QPUSH_AUTO_ENABLED_KEY: string = 'qyxQPushAutoEnabled';
export const PENDING_DEEP_LINK_KEY: string = 'qyxPendingDeepLink';
export const PENDING_DEEP_LINK_SEQ_KEY: string = 'qyxPendingDeepLinkSeq';

const QPUSH_PREFS: string = 'qyx-qpush-v1';

type JsonMap = Record<string, Object | null | undefined>;

export interface QPushDeviceStatus {
  ok: boolean;
  statusCode: number;
  deviceCount: number;
  appEnabled: boolean;
  message: string;
}

export interface QPushSendResult {
  ok: boolean;
  targetDevices: number;
  message: string;
}

export interface QidVpsAuthCodeResult {
  code: string;
  codeVerifier: string;
  redirectUri: string;
}

interface NativeStartBody {
  client_id: string;
  scope: string;
  code_challenge: string;
  code_challenge_method: string;
  claim_challenge: string;
}

interface NativePollBody {
  transaction_id: string;
  claim_secret: string;
}

function asMap(v: Object | null | undefined): JsonMap | null {
  if (!v || typeof v !== 'object' || Array.isArray(v)) return null;
  return v as JsonMap;
}

function asArr(v: Object | null | undefined): Object[] {
  return Array.isArray(v) ? (v as Object[]) : [];
}

function getStr(m: JsonMap | null, k: string): string {
  if (!m) return '';
  const v = m[k];
  return typeof v === 'string' ? v : '';
}

function getNum(m: JsonMap | null, k: string): number {
  if (!m) return 0;
  const v = m[k];
  if (typeof v === 'number' && Number.isFinite(v)) return v;
  return 0;
}

function normalizeQidAvatarUrl(raw: string): string {
  const clean = (raw || '').trim();
  if (!clean) return '';
  if (clean.startsWith('https://')) return clean;
  if (clean.startsWith('/')) {
    return QID_ISSUER.replace(/\/+$/, '') + clean;
  }
  return '';
}

function delay(ms: number): Promise<void> {
  return new Promise<void>((resolve) => {
    setTimeout(() => resolve(), ms);
  });
}

export function buildQwitterDeepLink(kind: string, targetPath: string = '', convId: string = '', handle: string = ''): string {
  if (kind === 'dm' && convId) {
    return 'qwitter://chat/' + encodeURIComponent(convId);
  }
  const cleanPath = (targetPath || '').trim();
  const statusMatch = /\/status\/(\d{1,24})/.exec(cleanPath);
  if (statusMatch) {
    return 'qwitter://tweet/' + statusMatch[1];
  }
  if (kind === 'follow' && handle) {
    return 'qwitter://profile/' + encodeURIComponent(handle.replace(/^@/, ''));
  }
  const profMatch = /^\/([A-Za-z0-9_]{1,15})\/?$/.exec(cleanPath);
  if (profMatch) {
    const seg = profMatch[1].toLowerCase();
    if (seg !== 'home' && seg !== 'notifications' && seg !== 'messages' && seg !== 'explore' && seg !== 'search' && seg !== 'settings') {
      return 'qwitter://profile/' + profMatch[1];
    }
  }
  return 'qwitter://notifications';
}

export class QidPushService {
  private static initialized: boolean = false;
  private static pushedIds: Set<string> = new Set();
  private static activePollCancel: boolean = false;

  static initializePreferences(context: common.Context): void {
    let autoEnabled = true;
    try {
      const store = preferences.getPreferencesSync(context, { name: QPUSH_PREFS });
      autoEnabled = store.getSync('autoEnabled', true) !== false;
    } catch (_) {}
    AppStorage.setOrCreate(QPUSH_AUTO_ENABLED_KEY, autoEnabled);
    AppStorage.setOrCreate(QID_SIGNED_IN_KEY, false);
    AppStorage.setOrCreate(QID_SUB_KEY, '');
    AppStorage.setOrCreate(QID_NAME_KEY, '');
    AppStorage.setOrCreate(QID_EMAIL_KEY, '');
    AppStorage.setOrCreate(QID_AVATAR_KEY, '');
    AppStorage.setOrCreate(PENDING_DEEP_LINK_KEY, '');
    AppStorage.setOrCreate(PENDING_DEEP_LINK_SEQ_KEY, 0);
  }

  static async initSdk(context: common.Context): Promise<void> {
    if (!QidPushService.initialized) {
      QidPushService.initializePreferences(context);
      QidPushService.initialized = true;
    }
    try {
      await QidSdk.init(context, {
        issuer: QID_ISSUER,
        clientId: QID_CLIENT_ID,
        redirectUri: QID_REDIRECT_URI,
        preferQmartBroker: true
      });
    } catch (_) {}
    QidPushService.syncStorageFromSdk();
    if (QidSdk.isSignedIn()) {
      QidPushService.refreshUserProfile().catch(() => {});
    }
  }

  static syncStorageFromSdk(): void {
    const sess = QidSdk.getSession();
    if (sess && sess.accessToken && sess.user && sess.user.sub) {
      AppStorage.setOrCreate(QID_SIGNED_IN_KEY, true);
      AppStorage.setOrCreate(QID_SUB_KEY, sess.user.sub);
      AppStorage.setOrCreate(QID_NAME_KEY, sess.user.name || sess.user.email || 'QID 用户');
      AppStorage.setOrCreate(QID_EMAIL_KEY, sess.user.email || '');
      AppStorage.setOrCreate(QID_AVATAR_KEY, normalizeQidAvatarUrl(sess.user.picture || ''));
    } else {
      AppStorage.setOrCreate(QID_SIGNED_IN_KEY, false);
      AppStorage.setOrCreate(QID_SUB_KEY, '');
      AppStorage.setOrCreate(QID_NAME_KEY, '');
      AppStorage.setOrCreate(QID_EMAIL_KEY, '');
      AppStorage.setOrCreate(QID_AVATAR_KEY, '');
    }
  }

  static async refreshUserProfile(): Promise<void> {
    const token = await QidSdk.getBearerToken();
    const sess = QidSdk.getSession();
    if (!token || !sess || !sess.user || !sess.user.sub) return;
    const req = http.createHttp();
    try {
      const resp = await req.request(`${QID_ISSUER}/oauth2/userinfo`, {
        method: http.RequestMethod.GET,
        header: {
          'Authorization': 'Bearer ' + token,
          'Accept': 'application/json'
        },
        expectDataType: http.HttpDataType.STRING,
        usingCache: false,
        connectTimeout: 10000,
        readTimeout: 12000
      });
      if (resp.responseCode !== 200) return;
      const text = typeof resp.result === 'string' ? resp.result : '';
      const parsed = asMap(JSON.parse(text || '{}') as Object);
      if (!parsed) return;
      const rawPic = getStr(parsed, 'picture') || getStr(parsed, 'avatar_url') || getStr(parsed, 'avatar');
      const nextPic = normalizeQidAvatarUrl(rawPic);
      const nextName = getStr(parsed, 'name') || sess.user.name || '';
      const nextEmail = getStr(parsed, 'email') || sess.user.email || '';
      const changed =
        nextPic !== normalizeQidAvatarUrl(sess.user.picture || '') ||
        nextName !== (sess.user.name || '') ||
        nextEmail !== (sess.user.email || '');
      if (nextPic) AppStorage.setOrCreate(QID_AVATAR_KEY, nextPic);
      if (nextName) AppStorage.setOrCreate(QID_NAME_KEY, nextName);
      if (nextEmail) AppStorage.setOrCreate(QID_EMAIL_KEY, nextEmail);
      if (changed) {
        const updatedSession: QidSession = {
          accessToken: sess.accessToken,
          refreshToken: sess.refreshToken,
          idToken: sess.idToken,
          expiresAtMs: sess.expiresAtMs,
          user: {
            sub: sess.user.sub,
            name: nextName || sess.user.name,
            email: nextEmail || sess.user.email,
            email_verified: sess.user.email_verified,
            picture: nextPic || sess.user.picture
          }
        };
        await QidSdk.importSession(updatedSession);
      }
    } catch (_) {
    } finally {
      req.destroy();
    }
  }

  static async setAutoPushEnabled(context: common.Context, enabled: boolean): Promise<void> {
    AppStorage.setOrCreate(QPUSH_AUTO_ENABLED_KEY, enabled);
    try {
      const store = await preferences.getPreferences(context, { name: QPUSH_PREFS });
      await store.put('autoEnabled', enabled);
      await store.flush();
    } catch (_) {}
    notifyLocalAppSettingsChanged('qpushAutoEnabled');
  }

  static isAutoPushEnabled(): boolean {
    return AppStorage.get<boolean>(QPUSH_AUTO_ENABLED_KEY) !== false;
  }

  static cancelPendingLogin(): void {
    QidPushService.activePollCancel = true;
  }

  static async getValidQPushBearer(): Promise<string> {
    const access = await QidSdk.getBearerToken();
    const sess = QidSdk.getSession();
    if (sess && sess.idToken && sess.idToken.length > 0 && Date.now() < sess.expiresAtMs - 30_000) {
      return sess.idToken;
    }
    return access || '';
  }

  static async signIn(uiContext: common.UIAbilityContext): Promise<QidSession | null> {
    QidPushService.activePollCancel = false;
    const res = await QidSdk.signIn(uiContext);
    if (res.via === 'qmart_broker' && res.session) {
      QidPushService.syncStorageFromSdk();
      QidPushService.syncToConfiguredBridgeSilently(true).catch(() => {});
      return res.session;
    }
    if (res.pollHandle) {
      const sess = await QidPushService.pollUntilSignedIn(res.pollHandle);
      if (sess) {
        QidPushService.syncStorageFromSdk();
        QidPushService.syncToConfiguredBridgeSilently(true).catch(() => {});
      }
      return sess;
    }
    return null;
  }

  private static async pollUntilSignedIn(handle: QidNativePollHandle): Promise<QidSession | null> {
    const deadline = Date.now() + 120_000;
    while (Date.now() < deadline && !QidPushService.activePollCancel) {
      await delay(2000);
      if (QidPushService.activePollCancel) return null;
      try {
        const sess = await QidSdk.pollNativeLoginOnce(handle);
        if (sess) return sess;
      } catch (err) {
        throw err as Error;
      }
    }
    return null;
  }

  static async signOut(bridgeUrl?: string, bridgeToken?: string): Promise<void> {
    QidPushService.activePollCancel = true;
    await QidSdk.signOut();
    QidPushService.syncStorageFromSdk();
    const targetUrl = normalizeBridgeUrl(bridgeUrl || AppStorage.get<string>(BRIDGE_URL_KEY) || '');
    const targetTok = (bridgeToken || AppStorage.get<string>(BRIDGE_TOKEN_KEY) || '').trim();
    if (targetUrl && targetTok.length >= 16) {
      try {
        const client = new RemoteBridgeClient();
        await client.logoutQidPush(targetUrl, targetTok);
      } catch (_) {}
    }
  }

  /**
   * Syncs current QID identity & fresh short-lived token to the user's VPS Bridge so
   * background X notification/DM polling can immediately deliver via Q Push without a manual qp_ key.
   */
  static async syncToConfiguredBridgeSilently(autoEnablePush: boolean = false, overrideUrl?: string, overrideToken?: string): Promise<boolean> {
    const enabled = AppStorage.get<boolean>(BRIDGE_ENABLED_KEY) === true;
    const url = normalizeBridgeUrl(overrideUrl || AppStorage.get<string>(BRIDGE_URL_KEY) || '');
    const tok = (overrideToken || AppStorage.get<string>(BRIDGE_TOKEN_KEY) || '').trim();
    if (!url || tok.length < 16) return false;
    if (!overrideUrl && !isBridgeConfigured(enabled, url, tok)) return false;

    const access = await QidSdk.getBearerToken();
    const sess = QidSdk.getSession();
    if (!sess || !sess.user || !sess.user.sub || (!sess.idToken && !access)) return false;

    try {
      const client = new RemoteBridgeClient();
      return await client.syncQidPushState({
        qidSub: sess.user.sub,
        qidEmail: sess.user.email || '',
        qidName: sess.user.name || '',
        qidIdToken: sess.idToken || '',
        qidAccessToken: access || sess.accessToken || '',
        expiresAtMs: sess.expiresAtMs,
        autoEnablePush: autoEnablePush && QidPushService.isAutoPushEnabled()
      }, url, tok);
    } catch (_) {
      return false;
    }
  }

  /**
   * Obtains a dedicated PKCE authorization_code so the user's VPS Bridge can exchange its own
   * independent 30-day rotating QID refresh_token family (never sharing the phone's refresh_token).
   */
  static async authorizeVpsLongLivedPush(
    uiContext: common.UIAbilityContext,
    overrideUrl?: string,
    overrideToken?: string
  ): Promise<boolean> {
    const url = normalizeBridgeUrl(overrideUrl || AppStorage.get<string>(BRIDGE_URL_KEY) || '');
    const tok = (overrideToken || AppStorage.get<string>(BRIDGE_TOKEN_KEY) || '').trim();
    if (!url || tok.length < 16) {
      throw new Error('请先配置有效的 VPS 地址和访问令牌');
    }

    let authResult: QidVpsAuthCodeResult | null = null;

    // 1. Prefer Qmart one-tap Broker SSO if installed
    if (QidSdk.isQmartBrokerAvailable()) {
      authResult = await QidPushService.tryBrokerAuthCode(uiContext);
    }

    // 2. Fallback: standard browser OIDC native poll
    if (!authResult) {
      authResult = await QidPushService.runBrowserAuthCode(uiContext);
    }
    if (!authResult || !authResult.code) {
      return false;
    }

    const client = new RemoteBridgeClient();
    const res = await client.exchangeVpsQidAuthCode(
      authResult.code,
      authResult.codeVerifier,
      authResult.redirectUri,
      true,
      url,
      tok
    );
    return res.ok;
  }

  private static async tryBrokerAuthCode(uiContext: common.UIAbilityContext): Promise<QidVpsAuthCodeResult | null> {
    try {
      const codeVerifier = await generateRandomBase64Url(32);
      const codeChallenge = await sha256Base64Url(codeVerifier);
      const state = await generateRandomBase64Url(16);
      const want: Want = {
        bundleName: QMART_BROKER_BUNDLE,
        abilityName: QMART_BROKER_ABILITY,
        parameters: {
          qid_sso_version: '1',
          client_id: QID_CLIENT_ID,
          redirect_uri: QID_REDIRECT_URI,
          scope: 'openid profile email offline_access entitlements',
          state: state,
          code_challenge: codeChallenge,
          code_challenge_method: 'S256'
        }
      };
      const result = await uiContext.startAbilityForResult(want);
      if (result.resultCode !== 0 || !result.want || !result.want.parameters) return null;
      const params = result.want.parameters;
      if (params['fallback_browser'] === true) return null;
      const code = String(params['code'] || '').trim();
      const returnedState = String(params['state'] || '').trim();
      if (!code || returnedState !== state) return null;
      return { code, codeVerifier, redirectUri: QID_REDIRECT_URI };
    } catch (_) {
      return null;
    }
  }

  private static async runBrowserAuthCode(uiContext: common.UIAbilityContext): Promise<QidVpsAuthCodeResult | null> {
    QidPushService.activePollCancel = false;
    const codeVerifier = await generateRandomBase64Url(32);
    const codeChallenge = await sha256Base64Url(codeVerifier);
    const claimSecret = await generateRandomBase64Url(32);
    const claimChallenge = await sha256Base64Url(claimSecret);

    const startBody: NativeStartBody = {
      client_id: QID_CLIENT_ID,
      scope: 'openid profile email offline_access entitlements',
      code_challenge: codeChallenge,
      code_challenge_method: 'S256',
      claim_challenge: claimChallenge
    };
    const startMap = await QidPushService.postJson(`${QID_ISSUER}/qid/v1/native/login/start`, startBody);
    const txId = getStr(startMap, 'transaction_id');
    const authUrl = getStr(startMap, 'authorization_url');
    const redirectUri = getStr(startMap, 'redirect_uri') || QID_REDIRECT_URI;
    if (!txId || !authUrl) {
      throw new Error(getStr(startMap, 'error_description') || getStr(startMap, 'error') || '发起 QID 授权失败');
    }

    await uiContext.startAbility({
      action: 'ohos.want.action.viewData',
      uri: authUrl
    });

    const deadline = Date.now() + 120_000;
    while (Date.now() < deadline && !QidPushService.activePollCancel) {
      await delay(2000);
      if (QidPushService.activePollCancel) return null;
      const pollBody: NativePollBody = {
        transaction_id: txId,
        claim_secret: claimSecret
      };
      const pollMap = await QidPushService.postJson(`${QID_ISSUER}/qid/v1/native/login/poll`, pollBody);
      const status = getStr(pollMap, 'status');
      const code = getStr(pollMap, 'code');
      if (status === 'complete' && code) {
        return { code, codeVerifier, redirectUri };
      }
      if (status === 'expired' || status === 'error') {
        throw new Error(getStr(pollMap, 'error') || 'QID 授权已超时，请重试');
      }
    }
    return null;
  }

  static async fetchQPushStatus(): Promise<QPushDeviceStatus> {
    const bearer = await QidPushService.getValidQPushBearer();
    if (!bearer) {
      return { ok: false, statusCode: 401, deviceCount: 0, appEnabled: false, message: '请先登录 QID 账户' };
    }
    const req = http.createHttp();
    try {
      const resp = await req.request(`${QPUSH_API_BASE}/api/v1/qid/me`, {
        method: http.RequestMethod.GET,
        header: {
          'Authorization': 'Bearer ' + bearer,
          'Accept': 'application/json',
          'User-Agent': 'Qwitter/1.0 (HarmonyOS)'
        },
        expectDataType: http.HttpDataType.STRING,
        usingCache: false,
        connectTimeout: 10000,
        readTimeout: 12000
      });
      const text = typeof resp.result === 'string' ? resp.result : '';
      let parsed: JsonMap | null = null;
      try {
        parsed = asMap(JSON.parse(text) as Object);
      } catch (_) {}
      if (resp.responseCode === 200 && parsed) {
        const devices = asArr(parsed['devices']);
        const apps = asArr(parsed['apps']);
        let appEnabled = true;
        for (let i = 0; i < apps.length; i++) {
          const a = asMap(apps[i]);
          if (a && getStr(a, 'client_id') === QID_CLIENT_ID) {
            appEnabled = a['enabled'] !== false;
            break;
          }
        }
        const msg = devices.length > 0
          ? (appEnabled
            ? `已连接 Q Push · 已绑定 ${devices.length} 台设备`
            : '已在 Q Push 中关闭 Qwitter 推送权限，请在 Q Push 内开启')
          : '当前 QID 尚未在 Q Push 客户端绑定设备，请先在 Q Push 登录同一 QID';
        return {
          ok: devices.length > 0 && appEnabled,
          statusCode: 200,
          deviceCount: devices.length,
          appEnabled,
          message: msg
        };
      }
      if (resp.responseCode === 404) {
        return { ok: false, statusCode: 404, deviceCount: 0, appEnabled: false, message: '当前 QID 尚未在 Q Push 客户端绑定设备' };
      }
      if (resp.responseCode === 401) {
        return { ok: false, statusCode: 401, deviceCount: 0, appEnabled: false, message: 'QID 登录态已过期，请重新登录' };
      }
      return { ok: false, statusCode: resp.responseCode, deviceCount: 0, appEnabled: false, message: `Q Push 状态检查失败（HTTP ${resp.responseCode}）` };
    } catch (_) {
      return { ok: false, statusCode: 0, deviceCount: 0, appEnabled: false, message: '无法连接 Q Push 服务，请检查网络' };
    } finally {
      req.destroy();
    }
  }

  static async sendDirectPush(
    title: string,
    body: string,
    deepLinkUrl: string = 'qwitter://notifications',
    group: string = 'qwitter',
    category: string = 'IM'
  ): Promise<QPushSendResult> {
    const bearer = await QidPushService.getValidQPushBearer();
    if (!bearer) {
      return { ok: false, targetDevices: 0, message: '请先登录 QID 账户' };
    }
    const payload: Record<string, Object> = {
      'title': title.trim().slice(0, 120) || 'Qwitter',
      'body': body.trim().slice(0, 500) || title,
      'group': group.slice(0, 48),
      'level': 'active',
      'category': category,
      'ttl': 86400,
      'url': deepLinkUrl
    };
    const req = http.createHttp();
    try {
      const resp = await req.request(`${QPUSH_API_BASE}/api/v1/qid/push`, {
        method: http.RequestMethod.POST,
        header: {
          'Authorization': 'Bearer ' + bearer,
          'Content-Type': 'application/json',
          'Accept': 'application/json',
          'User-Agent': 'Qwitter/1.0 (HarmonyOS)'
        },
        extraData: JSON.stringify(payload),
        expectDataType: http.HttpDataType.STRING,
        usingCache: false,
        connectTimeout: 10000,
        readTimeout: 12000
      });
      const text = typeof resp.result === 'string' ? resp.result : '';
      let parsed: JsonMap | null = null;
      try {
        parsed = asMap(JSON.parse(text) as Object);
      } catch (_) {}
      if (resp.responseCode === 200 && parsed && parsed['ok'] === true) {
        const targets = getNum(parsed, 'target_devices') || 1;
        return { ok: true, targetDevices: targets, message: `已通过 Q Push 推送至 ${targets} 台设备` };
      }
      if (resp.responseCode === 401) {
        return { ok: false, targetDevices: 0, message: 'QID 认证已过期，请重新登录 QID' };
      }
      if (resp.responseCode === 403) {
        return { ok: false, targetDevices: 0, message: '已在 Q Push 中关闭 Qwitter 推送权限' };
      }
      if (resp.responseCode === 404) {
        return { ok: false, targetDevices: 0, message: '当前 QID 尚未在 Q Push 客户端绑定设备' };
      }
      if (resp.responseCode === 429) {
        return { ok: false, targetDevices: 0, message: '推送过于频繁，请稍后再试' };
      }
      return { ok: false, targetDevices: 0, message: `Q Push 发送失败（HTTP ${resp.responseCode}）` };
    } catch (_) {
      return { ok: false, targetDevices: 0, message: 'Q Push 服务暂时不可达' };
    } finally {
      req.destroy();
    }
  }

  /**
   * Local-mode X API -> Q Push auto-forwarder (deduped by eventId) so even without VPS mode,
   * newly received unread X notifications & DMs from X's API automatically route into Q Push.
   */
  static forwardLocalXEventIfEnabled(
    eventId: string,
    title: string,
    body: string,
    kind: string,
    targetPath: string = '',
    convId: string = '',
    handle: string = ''
  ): void {
    if (!eventId || !QidPushService.isAutoPushEnabled() || !QidSdk.isSignedIn()) return;
    if (QidPushService.pushedIds.has(eventId)) return;
    QidPushService.pushedIds.add(eventId);
    if (QidPushService.pushedIds.size > 400) {
      const first = QidPushService.pushedIds.values().next().value as string | undefined;
      if (first) QidPushService.pushedIds.delete(first);
    }
    const url = buildQwitterDeepLink(kind, targetPath, convId, handle);
    const category = (kind === 'dm' || kind === 'reply' || kind === 'mention' || kind === 'quote') ? 'IM' : 'DEVICE_REMINDER';
    const group = kind === 'dm' ? 'qwitter-dm' : 'qwitter';
    QidPushService.sendDirectPush(title, body, url, group, category).catch(() => {});
  }

  /**
   * After QID login, allows reading the owner's synced X accounts directly from their private VPS
   * via `GET /api/v1/qid/accounts` (authenticated with QID OAuth2 Bearer token or Bridge Token).
   */
  static async fetchCloudXAccounts(overrideUrl?: string, overrideBridgeToken?: string): Promise<BridgeAccountsResult> {
    const url = normalizeBridgeUrl(overrideUrl || (AppStorage.get<string>(BRIDGE_URL_KEY) || ''));
    if (!url) {
      return { ok: false, authMethod: 'qid', qidSub: '', defaultAccountId: '', accounts: [], error: '尚未配置私人中继服务器地址' };
    }
    const client = new RemoteBridgeClient();
    const qidBearer = await QidSdk.getBearerToken();
    if (qidBearer) {
      const viaQid = await client.fetchAccountsViaQid(url, qidBearer);
      if (viaQid.ok) {
        const curSeq = AppStorage.get<number>(BRIDGE_ACCOUNTS_SYNC_SEQ_KEY) || 0;
        AppStorage.setOrCreate(BRIDGE_ACCOUNTS_SYNC_SEQ_KEY, curSeq + 1);
        return viaQid;
      }
      const fallbackTok = (overrideBridgeToken || (AppStorage.get<string>(BRIDGE_TOKEN_KEY) || '')).trim();
      if (fallbackTok.length >= 16) {
        try {
          const viaTok = await client.fetchAccounts(url, fallbackTok);
          if (viaTok.ok) {
            const curSeq = AppStorage.get<number>(BRIDGE_ACCOUNTS_SYNC_SEQ_KEY) || 0;
            AppStorage.setOrCreate(BRIDGE_ACCOUNTS_SYNC_SEQ_KEY, curSeq + 1);
            return viaTok;
          }
        } catch (_) {}
      }
      return viaQid;
    }
    const tok = (overrideBridgeToken || (AppStorage.get<string>(BRIDGE_TOKEN_KEY) || '')).trim();
    if (tok.length >= 16) {
      try {
        const viaTok = await client.fetchAccounts(url, tok);
        if (viaTok.ok) {
          const curSeq = AppStorage.get<number>(BRIDGE_ACCOUNTS_SYNC_SEQ_KEY) || 0;
          AppStorage.setOrCreate(BRIDGE_ACCOUNTS_SYNC_SEQ_KEY, curSeq + 1);
        }
        return viaTok;
      } catch (err) {
        return {
          ok: false,
          authMethod: 'bridge_token',
          qidSub: '',
          defaultAccountId: '',
          accounts: [],
          error: (err as Error)?.message || '读取云端 X 账号失败'
        };
      }
    }
    return { ok: false, authMethod: 'qid', qidSub: '', defaultAccountId: '', accounts: [], error: '请先登录 QID 或填写 Bridge Token' };
  }

  private static async postJson(url: string, body: Object): Promise<JsonMap | null> {
    const req = http.createHttp();
    try {
      const resp = await req.request(url, {
        method: http.RequestMethod.POST,
        header: {
          'Content-Type': 'application/json',
          'Accept': 'application/json'
        },
        extraData: JSON.stringify(body),
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 12000,
        readTimeout: 12000
      });
      const text = typeof resp.result === 'string' ? resp.result : '';
      return asMap(JSON.parse(text || '{}') as Object);
    } catch (_) {
      return null;
    } finally {
      req.destroy();
    }
  }
}
