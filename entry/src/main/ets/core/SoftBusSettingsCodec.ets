import { DEFAULT_FEED_DENSITY, FeedDensity, normalizeFeedDensity } from './FeedDensityPolicy';

export const SOFTBUS_SETTINGS_SCHEMA_VERSION: number = 1;
export const SOFTBUS_KV_STORE_ID: string = 'qwitter_qid_softbus_settings_v1';
export const SOFTBUS_KEY_PREFIX: string = 'settings:v1:';

export interface SyncedAppSettingsPayload {
  accent: string;
  feedDensity: FeedDensity;
  tabMaterial: number;
  tabHeight: number;
  tabLabels: boolean;
  composeGripAware: boolean;
  launcherIcon: string;
  appLanguage: string;
  translationLanguage: string;
  imageQuality: string;
  videoQuality: string;
  qpushAutoEnabled: boolean;
  // Optional VPS Bridge settings (synced when syncBridgeConfig is enabled)
  bridgeEnabled?: boolean;
  bridgeUrl?: string;
  bridgeToken?: string;
  bridgeProxyMedia?: boolean;
  bridgePushEnabled?: boolean;
  bridgePushProvider?: string;
  bridgeQpushKey?: string;
  bridgeMeowNick?: string;
  bridgeWebhookUrl?: string;
}

export interface SoftBusSettingsEnvelope {
  schemaVersion: number;
  qidSub: string;
  deviceId: string;
  deviceName: string;
  updatedAtMs: number;
  revision: number;
  includesBridge: boolean;
  settings: SyncedAppSettingsPayload;
}

export interface SoftBusAcceptCheckResult {
  accept: boolean;
  reason: string;
}

// ── Zero-circular-dependency hook so preference savers notify SoftBusSync cleanly ──
type LocalSettingsChangedHandler = (reason: string) => void;
let localSettingsChangedHandler: LocalSettingsChangedHandler | null = null;
let suppressingLocalNotifications: boolean = false;

export function registerLocalSettingsChangedHook(handler: LocalSettingsChangedHandler | null): void {
  localSettingsChangedHandler = handler;
}

export function setSuppressLocalSettingsHook(suppress: boolean): void {
  suppressingLocalNotifications = suppress;
}

export function notifyLocalAppSettingsChanged(reason: string): void {
  if (suppressingLocalNotifications) return;
  if (localSettingsChangedHandler) {
    try {
      localSettingsChangedHandler(reason);
    } catch (_) {}
  }
}

/**
 * Computes a deterministic, KVStore-safe key strictly scoped to a single QID user (`qidSub`).
 * Only devices signed into the EXACT SAME QID compute the same key.
 */
export function buildSoftBusSettingsKey(qidSub: string): string {
  const clean = (qidSub || '').trim();
  if (!clean) return '';
  // Sanitize to safe ASCII token (max 64 chars) + deterministic 32-bit FNV-1a suffix to prevent collisions
  const safe = clean.replace(/[^A-Za-z0-9_-]/g, '_').slice(0, 48);
  let hash = 2166136261;
  for (let i = 0; i < clean.length; i++) {
    hash ^= clean.charCodeAt(i);
    hash = Math.imul(hash, 16777619) >>> 0;
  }
  return SOFTBUS_KEY_PREFIX + safe + '_' + hash.toString(16).padStart(8, '0');
}

export function computeSettingsFingerprint(settings: SyncedAppSettingsPayload, includeBridge: boolean): string {
  const core: string[] = [
    settings.accent || '',
    normalizeFeedDensity(settings.feedDensity),
    String(settings.tabMaterial),
    String(settings.tabHeight),
    settings.tabLabels ? '1' : '0',
    settings.composeGripAware ? '1' : '0',
    settings.launcherIcon || '',
    settings.appLanguage || 'system',
    settings.translationLanguage || '',
    settings.imageQuality || 'orig',
    settings.videoQuality || '',
    settings.qpushAutoEnabled ? '1' : '0'
  ];
  if (includeBridge) {
    core.push(
      settings.bridgeEnabled ? '1' : '0',
      settings.bridgeUrl || '',
      settings.bridgeToken || '',
      settings.bridgeProxyMedia ? '1' : '0',
      settings.bridgePushEnabled ? '1' : '0',
      settings.bridgePushProvider || 'qpush',
      settings.bridgeQpushKey || '',
      settings.bridgeMeowNick || '',
      settings.bridgeWebhookUrl || ''
    );
  }
  return core.join('|');
}

export function serializeSoftBusEnvelope(env: SoftBusSettingsEnvelope): string {
  const settingsObj: Record<string, Object> = {
    'accent': env.settings.accent || '#1685C7',
    'feedDensity': normalizeFeedDensity(env.settings.feedDensity),
    'tabMaterial': env.settings.tabMaterial,
    'tabHeight': env.settings.tabHeight,
    'tabLabels': env.settings.tabLabels === true,
    'composeGripAware': env.settings.composeGripAware === true,
    'launcherIcon': env.settings.launcherIcon || '',
    'appLanguage': env.settings.appLanguage || 'system',
    'translationLanguage': env.settings.translationLanguage || '',
    'imageQuality': env.settings.imageQuality || 'orig',
    'videoQuality': env.settings.videoQuality || '',
    'qpushAutoEnabled': env.settings.qpushAutoEnabled !== false
  };
  if (env.includesBridge) {
    settingsObj['bridgeEnabled'] = env.settings.bridgeEnabled === true;
    settingsObj['bridgeUrl'] = env.settings.bridgeUrl || '';
    settingsObj['bridgeToken'] = env.settings.bridgeToken || '';
    settingsObj['bridgeProxyMedia'] = env.settings.bridgeProxyMedia === true;
    settingsObj['bridgePushEnabled'] = env.settings.bridgePushEnabled === true;
    settingsObj['bridgePushProvider'] = env.settings.bridgePushProvider || 'qpush';
    settingsObj['bridgeQpushKey'] = env.settings.bridgeQpushKey || '';
    settingsObj['bridgeMeowNick'] = env.settings.bridgeMeowNick || '';
    settingsObj['bridgeWebhookUrl'] = env.settings.bridgeWebhookUrl || '';
  }
  const root: Record<string, Object> = {
    'schemaVersion': SOFTBUS_SETTINGS_SCHEMA_VERSION,
    'qidSub': (env.qidSub || '').trim(),
    'deviceId': (env.deviceId || '').trim(),
    'deviceName': (env.deviceName || '').trim().slice(0, 64),
    'updatedAtMs': Math.max(0, Math.floor(env.updatedAtMs || 0)),
    'revision': Math.max(0, Math.floor(env.revision || 0)),
    'includesBridge': env.includesBridge === true,
    'settings': settingsObj
  };
  return JSON.stringify(root);
}

type JsonMap = Record<string, Object | null | undefined>;

function asMap(v: Object | null | undefined): JsonMap | null {
  if (!v || typeof v !== 'object' || Array.isArray(v)) return null;
  return v as JsonMap;
}

function getStr(m: JsonMap, k: string, fallback: string = ''): string {
  const v = m[k];
  return typeof v === 'string' ? v : fallback;
}

function getNum(m: JsonMap, k: string, fallback: number = 0): number {
  const v = m[k];
  return typeof v === 'number' && Number.isFinite(v) ? v : fallback;
}

function getBool(m: JsonMap, k: string, fallback: boolean = false): boolean {
  const v = m[k];
  return typeof v === 'boolean' ? v : fallback;
}

export function parseSoftBusEnvelope(raw: string): SoftBusSettingsEnvelope | null {
  const trimmed = (raw || '').trim();
  if (!trimmed || trimmed[0] !== '{') return null;
  let parsed: Object;
  try {
    parsed = JSON.parse(trimmed) as Object;
  } catch (_) {
    return null;
  }
  const root = asMap(parsed);
  if (!root) return null;
  const schemaVersion = getNum(root, 'schemaVersion', 0);
  if (schemaVersion < 1) return null;
  const qidSub = getStr(root, 'qidSub', '').trim();
  const deviceId = getStr(root, 'deviceId', '').trim();
  const sMap = asMap(root['settings']);
  if (!qidSub || !deviceId || !sMap) return null;

  const includesBridge = getBool(root, 'includesBridge', false);
  const settings: SyncedAppSettingsPayload = {
    accent: getStr(sMap, 'accent', '#1685C7'),
    feedDensity: normalizeFeedDensity(getStr(sMap, 'feedDensity', DEFAULT_FEED_DENSITY)),
    tabMaterial: getNum(sMap, 'tabMaterial', 1),
    tabHeight: getNum(sMap, 'tabHeight', 56),
    tabLabels: getBool(sMap, 'tabLabels', false),
    composeGripAware: getBool(sMap, 'composeGripAware', false),
    launcherIcon: getStr(sMap, 'launcherIcon', ''),
    appLanguage: getStr(sMap, 'appLanguage', 'system'),
    translationLanguage: getStr(sMap, 'translationLanguage', ''),
    imageQuality: getStr(sMap, 'imageQuality', 'orig'),
    videoQuality: getStr(sMap, 'videoQuality', ''),
    qpushAutoEnabled: getBool(sMap, 'qpushAutoEnabled', true)
  };
  if (includesBridge) {
    settings.bridgeEnabled = getBool(sMap, 'bridgeEnabled', false);
    settings.bridgeUrl = getStr(sMap, 'bridgeUrl', '');
    settings.bridgeToken = getStr(sMap, 'bridgeToken', '');
    settings.bridgeProxyMedia = getBool(sMap, 'bridgeProxyMedia', false);
    settings.bridgePushEnabled = getBool(sMap, 'bridgePushEnabled', false);
    settings.bridgePushProvider = getStr(sMap, 'bridgePushProvider', 'qpush');
    settings.bridgeQpushKey = getStr(sMap, 'bridgeQpushKey', '');
    settings.bridgeMeowNick = getStr(sMap, 'bridgeMeowNick', '');
    settings.bridgeWebhookUrl = getStr(sMap, 'bridgeWebhookUrl', '');
  }

  return {
    schemaVersion,
    qidSub,
    deviceId,
    deviceName: getStr(root, 'deviceName', 'HarmonyOS 设备'),
    updatedAtMs: getNum(root, 'updatedAtMs', 0),
    revision: getNum(root, 'revision', 0),
    includesBridge,
    settings
  };
}

/**
 * Evaluates whether a remote SoftBus envelope should be applied locally.
 * Enforces strict QID account matching, self-echo prevention, LWW timestamp/revision ordering,
 * and content diff detection.
 */
export function shouldAcceptRemoteEnvelope(
  incoming: SoftBusSettingsEnvelope,
  localQidSub: string,
  localDeviceId: string,
  lastSyncedAtMs: number,
  lastRevision: number,
  localSettings: SyncedAppSettingsPayload,
  localSyncBridge: boolean
): SoftBusAcceptCheckResult {
  const cleanQid = (localQidSub || '').trim();
  if (!cleanQid) {
    return { accept: false, reason: 'not_signed_in_qid' };
  }
  if (incoming.qidSub !== cleanQid) {
    return { accept: false, reason: 'qid_mismatch' };
  }
  if (incoming.deviceId === localDeviceId) {
    return { accept: false, reason: 'self_echo' };
  }
  if (incoming.updatedAtMs <= 0) {
    return { accept: false, reason: 'invalid_timestamp' };
  }
  if (incoming.updatedAtMs < lastSyncedAtMs) {
    return { accept: false, reason: 'stale_timestamp' };
  }
  if (incoming.updatedAtMs === lastSyncedAtMs && incoming.revision <= lastRevision) {
    return { accept: false, reason: 'stale_revision' };
  }

  const compareBridge = localSyncBridge && incoming.includesBridge;
  const localFp = computeSettingsFingerprint(localSettings, compareBridge);
  const remoteFp = computeSettingsFingerprint(incoming.settings, compareBridge);
  if (localFp === remoteFp) {
    return { accept: false, reason: 'identical_content' };
  }
  return { accept: true, reason: 'ok' };
}
