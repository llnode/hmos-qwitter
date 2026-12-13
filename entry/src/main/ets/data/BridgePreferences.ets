import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { notifyLocalAppSettingsChanged } from '../core/SoftBusSettingsCodec';

const STORE: string = 'qyx-bridge';

export const VPS_BRIDGE_ROUTE: string = '/qwitter/vps-bridge';

export const BRIDGE_ENABLED_KEY: string = 'qyxBridgeEnabled';
export const BRIDGE_URL_KEY: string = 'qyxBridgeUrl';
export const BRIDGE_TOKEN_KEY: string = 'qyxBridgeToken';
export const BRIDGE_PROXY_MEDIA_KEY: string = 'qyxBridgeProxyMedia';
export const BRIDGE_PUSH_ENABLED_KEY: string = 'qyxBridgePushEnabled';
export const BRIDGE_PUSH_PROVIDER_KEY: string = 'qyxBridgePushProvider';
export const BRIDGE_QPUSH_KEY: string = 'qyxBridgeQpushKey';
export const BRIDGE_MEOW_NICK_KEY: string = 'qyxBridgeMeowNick';
export const BRIDGE_WEBHOOK_URL_KEY: string = 'qyxBridgeWebhookUrl';
export const BRIDGE_ACTIVE_ACCOUNT_KEY: string = 'qyxBridgeActiveAccount';
export const BRIDGE_ACCOUNTS_SYNC_SEQ_KEY: string = 'qyxBridgeAccountsSyncSeq';
// Local-only VPS SSH info for automatic API upgrades (NEVER synced over SoftBus)
export const BRIDGE_SSH_HOST_KEY: string = 'qyxBridgeSshHost';
export const BRIDGE_SSH_USER_KEY: string = 'qyxBridgeSshUser';
export const BRIDGE_SSH_PASSWORD_KEY: string = 'qyxBridgeSshPassword';
export const BRIDGE_SSH_SAVE_CREDS_KEY: string = 'qyxBridgeSshSaveCreds';
// Runtime Bridge API version tracking
export const BRIDGE_REMOTE_API_VERSION_KEY: string = 'qyxBridgeRemoteApiVersion';
export const BRIDGE_API_UPDATE_AVAILABLE_KEY: string = 'qyxBridgeApiUpdateAvailable';
export const BRIDGE_OTA_CAPABLE_KEY: string = 'qyxBridgeOtaCapable';

const ALLOWED_PROXY_MEDIA_HOSTS: string[] = [
  'pbs.twimg.com',
  'video.twimg.com',
  'abs.twimg.com',
  'ton.twimg.com',
  'lh3.googleusercontent.com',
  'account.qabc.net'
];

export interface BridgeSettingsPatch {
  enabled?: boolean;
  serverUrl?: string;
  token?: string;
  proxyMedia?: boolean;
  pushEnabled?: boolean;
  pushProvider?: string;
  qpushKey?: string;
  meowNick?: string;
  webhookUrl?: string;
  activeAccount?: string;
  sshHost?: string;
  sshUser?: string;
  sshPassword?: string;
  sshSaveCreds?: boolean;
}

export function normalizeBridgeUrl(raw: string): string {
  const trimmed = (raw || '').trim();
  if (!trimmed || /[\s\r\n\t]/.test(trimmed)) return '';
  if (!/^https?:\/\/[^/\s]+/i.test(trimmed)) return '';
  return trimmed.replace(/\/+$/, '');
}

export function isBridgeConfigured(enabled: boolean, serverUrl: string, token: string): boolean {
  return enabled && normalizeBridgeUrl(serverUrl).length > 0 && (token || '').trim().length >= 16;
}

export function isAllowedXMediaUrl(rawUrl: string): boolean {
  const u = (rawUrl || '').trim();
  if (!u.startsWith('https://')) return false;
  const withoutScheme = u.slice('https://'.length);
  const slashIdx = withoutScheme.indexOf('/');
  const hostPort = (slashIdx >= 0 ? withoutScheme.slice(0, slashIdx) : withoutScheme).toLowerCase();
  const host = hostPort.split(':')[0];
  return ALLOWED_PROXY_MEDIA_HOSTS.includes(host);
}

export function buildBridgeMediaProxyUrl(rawUrl: string, serverUrl: string, token: string, proxyMedia: boolean): string {
  if (!proxyMedia || !rawUrl) return rawUrl;
  const base = normalizeBridgeUrl(serverUrl);
  const tok = (token || '').trim();
  if (!base || !tok || !isAllowedXMediaUrl(rawUrl)) return rawUrl;
  return base + '/api/v1/media/proxy?url=' + encodeURIComponent(rawUrl) + '&token=' + encodeURIComponent(tok);
}

export function extractBridgeProxyTarget(rawUrl: string): string {
  const u = (rawUrl || '').trim();
  const marker = '/api/v1/media/proxy?';
  const idx = u.indexOf(marker);
  if (idx <= 0 || (!u.startsWith('http://') && !u.startsWith('https://'))) return '';
  const query = u.slice(idx + marker.length);
  const parts = query.split('&');
  for (let i = 0; i < parts.length; i++) {
    const eq = parts[i].indexOf('=');
    if (eq <= 0) continue;
    if (parts[i].slice(0, eq) === 'url') {
      try {
        const decoded = decodeURIComponent(parts[i].slice(eq + 1));
        return isAllowedXMediaUrl(decoded) ? decoded : '';
      } catch (_) {
        return '';
      }
    }
  }
  return '';
}

export function unwrapBridgeMediaUrl(rawUrl: string): string {
  return extractBridgeProxyTarget(rawUrl) || rawUrl;
}

export function rewrapBridgeMediaUrl(proxyUrl: string, newTargetUrl: string): string {
  const u = (proxyUrl || '').trim();
  const marker = '/api/v1/media/proxy?';
  const idx = u.indexOf(marker);
  if (idx <= 0 || (!u.startsWith('http://') && !u.startsWith('https://'))) return newTargetUrl;
  if (!isAllowedXMediaUrl(newTargetUrl)) return newTargetUrl;
  const base = normalizeBridgeUrl(u.slice(0, idx));
  if (!base) return newTargetUrl;
  const query = u.slice(idx + marker.length);
  const parts = query.split('&');
  let tok = '';
  for (let i = 0; i < parts.length; i++) {
    const eq = parts[i].indexOf('=');
    if (eq <= 0) continue;
    if (parts[i].slice(0, eq) === 'token') {
      try {
        tok = decodeURIComponent(parts[i].slice(eq + 1));
      } catch (_) {
        tok = parts[i].slice(eq + 1);
      }
      break;
    }
  }
  if (!tok) return newTargetUrl;
  return buildBridgeMediaProxyUrl(newTargetUrl, base, tok, true);
}

export function isTrustedBridgeMediaProxyUrl(
  rawUrl: string,
  configuredBaseUrl: string,
  allowedHosts?: string[]
): boolean {
  const base = normalizeBridgeUrl(configuredBaseUrl);
  const u = (rawUrl || '').trim();
  if (!base || !u.startsWith(base + '/api/v1/media/proxy?')) return false;
  const target = extractBridgeProxyTarget(u);
  if (!target) return false;
  if (!allowedHosts || allowedHosts.length === 0) return true;
  const withoutScheme = target.slice('https://'.length);
  const slashIdx = withoutScheme.indexOf('/');
  const hostPort = (slashIdx >= 0 ? withoutScheme.slice(0, slashIdx) : withoutScheme).toLowerCase();
  const host = hostPort.split(':')[0];
  return allowedHosts.includes(host);
}

export function initializeBridgePreferences(context: common.UIAbilityContext): void {
  let enabled = false;
  let serverUrl = '';
  let token = '';
  let proxyMedia = false;
  let pushEnabled = false;
  let pushProvider = 'qpush';
  let qpushKey = '';
  let meowNick = '';
  let webhookUrl = '';
  let activeAccount = '';
  let sshHost = '';
  let sshUser = 'root';
  let sshPassword = '';
  let sshSaveCreds = true;
  try {
    const store = preferences.getPreferencesSync(context, { name: STORE });
    enabled = store.getSync('enabled', false) === true;
    const savedUrl = store.getSync('serverUrl', '');
    if (typeof savedUrl === 'string') serverUrl = normalizeBridgeUrl(savedUrl);
    const savedToken = store.getSync('token', '');
    if (typeof savedToken === 'string') token = savedToken.trim();
    proxyMedia = store.getSync('proxyMedia', false) === true;
    pushEnabled = store.getSync('pushEnabled', false) === true;
    const savedProv = store.getSync('pushProvider', 'qpush');
    if (typeof savedProv === 'string' && (savedProv === 'qpush' || savedProv === 'meow' || savedProv === 'webhook')) {
      pushProvider = savedProv;
    }
    const savedQp = store.getSync('qpushKey', '');
    if (typeof savedQp === 'string') qpushKey = savedQp.trim();
    const savedMeow = store.getSync('meowNick', '');
    if (typeof savedMeow === 'string') meowNick = savedMeow.trim();
    const savedWh = store.getSync('webhookUrl', '');
    if (typeof savedWh === 'string') webhookUrl = savedWh.trim();
    const savedAcc = store.getSync('activeAccount', '');
    if (typeof savedAcc === 'string') activeAccount = savedAcc.trim().replace(/^@+/, '').toLowerCase();
    const savedSshHost = store.getSync('sshHost', '');
    if (typeof savedSshHost === 'string') sshHost = savedSshHost.trim();
    const savedSshUser = store.getSync('sshUser', 'root');
    if (typeof savedSshUser === 'string' && savedSshUser.trim()) sshUser = savedSshUser.trim();
    const savedSshPwd = store.getSync('sshPassword', '');
    if (typeof savedSshPwd === 'string') sshPassword = savedSshPwd;
    sshSaveCreds = store.getSync('sshSaveCreds', true) !== false;
  } catch (_) {}

  AppStorage.setOrCreate(BRIDGE_ENABLED_KEY, enabled);
  AppStorage.setOrCreate(BRIDGE_URL_KEY, serverUrl);
  AppStorage.setOrCreate(BRIDGE_TOKEN_KEY, token);
  AppStorage.setOrCreate(BRIDGE_PROXY_MEDIA_KEY, proxyMedia);
  AppStorage.setOrCreate(BRIDGE_PUSH_ENABLED_KEY, pushEnabled);
  AppStorage.setOrCreate(BRIDGE_PUSH_PROVIDER_KEY, pushProvider);
  AppStorage.setOrCreate(BRIDGE_QPUSH_KEY, qpushKey);
  AppStorage.setOrCreate(BRIDGE_MEOW_NICK_KEY, meowNick);
  AppStorage.setOrCreate(BRIDGE_WEBHOOK_URL_KEY, webhookUrl);
  AppStorage.setOrCreate(BRIDGE_ACTIVE_ACCOUNT_KEY, activeAccount);
  AppStorage.setOrCreate(BRIDGE_ACCOUNTS_SYNC_SEQ_KEY, 0);
  AppStorage.setOrCreate(BRIDGE_SSH_HOST_KEY, sshHost);
  AppStorage.setOrCreate(BRIDGE_SSH_USER_KEY, sshUser);
  AppStorage.setOrCreate(BRIDGE_SSH_PASSWORD_KEY, sshPassword);
  AppStorage.setOrCreate(BRIDGE_SSH_SAVE_CREDS_KEY, sshSaveCreds);
  AppStorage.setOrCreate(BRIDGE_REMOTE_API_VERSION_KEY, '');
  AppStorage.setOrCreate(BRIDGE_API_UPDATE_AVAILABLE_KEY, false);
  AppStorage.setOrCreate(BRIDGE_OTA_CAPABLE_KEY, false);
}

export async function saveBridgeSettings(context: common.UIAbilityContext, patch: BridgeSettingsPatch): Promise<void> {
  const store = await preferences.getPreferences(context, { name: STORE });
  let touchedSyncableField = false;
  if (patch.enabled !== undefined) {
    await store.put('enabled', patch.enabled);
    AppStorage.setOrCreate(BRIDGE_ENABLED_KEY, patch.enabled);
    touchedSyncableField = true;
  }
  if (patch.serverUrl !== undefined) {
    const clean = normalizeBridgeUrl(patch.serverUrl);
    await store.put('serverUrl', clean);
    AppStorage.setOrCreate(BRIDGE_URL_KEY, clean);
    touchedSyncableField = true;
  }
  if (patch.token !== undefined) {
    const clean = patch.token.trim();
    await store.put('token', clean);
    AppStorage.setOrCreate(BRIDGE_TOKEN_KEY, clean);
    touchedSyncableField = true;
  }
  if (patch.proxyMedia !== undefined) {
    await store.put('proxyMedia', patch.proxyMedia);
    AppStorage.setOrCreate(BRIDGE_PROXY_MEDIA_KEY, patch.proxyMedia);
    touchedSyncableField = true;
  }
  if (patch.pushEnabled !== undefined) {
    await store.put('pushEnabled', patch.pushEnabled);
    AppStorage.setOrCreate(BRIDGE_PUSH_ENABLED_KEY, patch.pushEnabled);
    touchedSyncableField = true;
  }
  if (patch.pushProvider !== undefined) {
    const p = patch.pushProvider === 'meow' || patch.pushProvider === 'webhook' ? patch.pushProvider : 'qpush';
    await store.put('pushProvider', p);
    AppStorage.setOrCreate(BRIDGE_PUSH_PROVIDER_KEY, p);
    touchedSyncableField = true;
  }
  if (patch.qpushKey !== undefined) {
    const clean = patch.qpushKey.trim();
    await store.put('qpushKey', clean);
    AppStorage.setOrCreate(BRIDGE_QPUSH_KEY, clean);
    touchedSyncableField = true;
  }
  if (patch.meowNick !== undefined) {
    const clean = patch.meowNick.trim();
    await store.put('meowNick', clean);
    AppStorage.setOrCreate(BRIDGE_MEOW_NICK_KEY, clean);
    touchedSyncableField = true;
  }
  if (patch.webhookUrl !== undefined) {
    const clean = patch.webhookUrl.trim();
    await store.put('webhookUrl', clean);
    AppStorage.setOrCreate(BRIDGE_WEBHOOK_URL_KEY, clean);
    touchedSyncableField = true;
  }
  if (patch.activeAccount !== undefined) {
    const clean = patch.activeAccount.trim().replace(/^@+/, '').toLowerCase();
    await store.put('activeAccount', clean);
    AppStorage.setOrCreate(BRIDGE_ACTIVE_ACCOUNT_KEY, clean);
    touchedSyncableField = true;
  }
  if (patch.sshHost !== undefined) {
    const clean = patch.sshHost.trim();
    await store.put('sshHost', clean);
    AppStorage.setOrCreate(BRIDGE_SSH_HOST_KEY, clean);
  }
  if (patch.sshUser !== undefined) {
    const clean = patch.sshUser.trim() || 'root';
    await store.put('sshUser', clean);
    AppStorage.setOrCreate(BRIDGE_SSH_USER_KEY, clean);
  }
  if (patch.sshPassword !== undefined) {
    await store.put('sshPassword', patch.sshPassword);
    AppStorage.setOrCreate(BRIDGE_SSH_PASSWORD_KEY, patch.sshPassword);
  }
  if (patch.sshSaveCreds !== undefined) {
    await store.put('sshSaveCreds', patch.sshSaveCreds);
    AppStorage.setOrCreate(BRIDGE_SSH_SAVE_CREDS_KEY, patch.sshSaveCreds);
  }
  await store.flush();
  if (touchedSyncableField) {
    notifyLocalAppSettingsChanged('bridgeSettings');
  }
}

export async function clearSavedBridgeSshCredentials(context: common.UIAbilityContext): Promise<void> {
  await saveBridgeSettings(context, {
    sshHost: '',
    sshUser: 'root',
    sshPassword: ''
  });
}
