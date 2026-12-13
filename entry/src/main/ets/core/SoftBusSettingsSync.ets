import { abilityAccessCtrl, bundleManager, common, Permissions } from '@kit.AbilityKit';
import { distributedKVStore, preferences } from '@kit.ArkData';
import { deviceInfo } from '@kit.BasicServicesKit';
import { distributedDeviceManager } from '@kit.DistributedServiceKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { QidSdk } from '@qmart/qid-sdk';
import {
  DEFAULT_ACCENT,
  DEFAULT_TAB_HEIGHT,
  DEFAULT_TAB_MATERIAL,
  saveAccent,
  saveComposeGrip,
  saveFeedDensity,
  saveTabLayout,
  saveTabMaterial
} from '../data/AppearancePreferences';
import {
  BRIDGE_ENABLED_KEY,
  BRIDGE_MEOW_NICK_KEY,
  BRIDGE_PROXY_MEDIA_KEY,
  BRIDGE_PUSH_ENABLED_KEY,
  BRIDGE_PUSH_PROVIDER_KEY,
  BRIDGE_QPUSH_KEY,
  BRIDGE_TOKEN_KEY,
  BRIDGE_URL_KEY,
  BRIDGE_WEBHOOK_URL_KEY,
  BridgeSettingsPatch,
  saveBridgeSettings
} from '../data/BridgePreferences';
import {
  LAUNCHER_ICON_STORAGE_KEY,
  normalizeLauncherIcon,
  saveLauncherIconPreference
} from '../data/LauncherIconChoices';
import { IMAGE_QUALITIES, saveMediaQuality, VIDEO_QUALITIES } from '../data/MediaPreferences';
import { saveLanguage } from '../i18n/LanguageSettings';
import { DEFAULT_FEED_DENSITY, normalizeFeedDensity } from './FeedDensityPolicy';
import { QID_SIGNED_IN_KEY, QID_SUB_KEY, QPUSH_AUTO_ENABLED_KEY, QidPushService } from './QidPushService';
import {
  buildSoftBusSettingsKey,
  computeSettingsFingerprint,
  parseSoftBusEnvelope,
  registerLocalSettingsChangedHook,
  serializeSoftBusEnvelope,
  setSuppressLocalSettingsHook,
  shouldAcceptRemoteEnvelope,
  SOFTBUS_KV_STORE_ID,
  SOFTBUS_SETTINGS_SCHEMA_VERSION,
  SoftBusSettingsEnvelope,
  SyncedAppSettingsPayload
} from './SoftBusSettingsCodec';

const TAG: string = 'QwitterSoftBusSync';
const BUNDLE_NAME: string = 'com.cex.qwitter';
const PERM_DISTRIBUTED_DATASYNC: Permissions = 'ohos.permission.DISTRIBUTED_DATASYNC';
const PREF_STORE: string = 'qyx-softbus-sync-v1';

export const SOFTBUS_SYNC_ENABLED_KEY: string = 'qyxSoftBusSyncEnabled';
export const SOFTBUS_SYNC_BRIDGE_KEY: string = 'qyxSoftBusSyncBridge';
export const SOFTBUS_SYNC_PERMISSION_KEY: string = 'qyxSoftBusSyncPermission';
export const SOFTBUS_SYNC_ACTIVE_KEY: string = 'qyxSoftBusSyncActive';
export const SOFTBUS_SYNC_PEERS_KEY: string = 'qyxSoftBusSyncPeers';
export const SOFTBUS_SYNC_PEER_COUNT_KEY: string = 'qyxSoftBusSyncPeerCount';
export const SOFTBUS_SYNC_STATUS_KEY: string = 'qyxSoftBusSyncStatus';
export const SOFTBUS_SYNC_LAST_AT_KEY: string = 'qyxSoftBusSyncLastAt';

export interface SoftBusPeerInfo {
  deviceId: string;
  networkId: string;
  deviceName: string;
  deviceType: string;
}

interface DeviceStateChangePayload {
  action: distributedDeviceManager.DeviceStateChange;
  device: distributedDeviceManager.DeviceBasicInfo;
}

function generateLocalDeviceId(): string {
  const randA = Math.floor(Math.random() * 0xffffffff).toString(16).padStart(8, '0');
  const randB = Math.floor(Math.random() * 0xffffffff).toString(16).padStart(8, '0');
  return 'qyx-' + Date.now().toString(36) + '-' + randA + randB;
}

function localDeviceLabel(): string {
  try {
    const market = (deviceInfo.marketName || '').trim();
    if (market) return market;
    const model = (deviceInfo.productModel || '').trim();
    if (model) return model;
    const dt = (deviceInfo.deviceType || '').trim();
    if (dt) return 'HarmonyOS ' + dt;
  } catch (_) {}
  return 'HarmonyOS 终端';
}

function formatShortClock(ms: number): string {
  if (ms <= 0) return '';
  const d = new Date(ms);
  const hh = d.getHours().toString().padStart(2, '0');
  const mm = d.getMinutes().toString().padStart(2, '0');
  const ss = d.getSeconds().toString().padStart(2, '0');
  return `${hh}:${mm}:${ss}`;
}

export class SoftBusSettingsSync {
  private static context: common.UIAbilityContext | null = null;
  private static kvManager: distributedKVStore.KVManager | null = null;
  private static kvStore: distributedKVStore.SingleKVStore | null = null;
  private static devManager: distributedDeviceManager.DeviceManager | null = null;
  private static activeQidSub: string = '';
  private static localDeviceId: string = '';
  private static lastAppliedAtMs: number = 0;
  private static lastRevision: number = 0;
  private static lastPushedFingerprint: string = '';
  private static pushTimer: number = -1;
  private static prefsInitialized: boolean = false;
  private static starting: boolean = false;

  private static readonly onRemoteDataChange = (notif: distributedKVStore.ChangeNotification): void => {
    const entries: distributedKVStore.Entry[] = [];
    if (notif && Array.isArray(notif.insertEntries)) {
      for (let i = 0; i < notif.insertEntries.length; i++) entries.push(notif.insertEntries[i]);
    }
    if (notif && Array.isArray(notif.updateEntries)) {
      for (let i = 0; i < notif.updateEntries.length; i++) entries.push(notif.updateEntries[i]);
    }
    SoftBusSettingsSync.handleIncomingEntries(entries).catch(() => {});
  };

  private static readonly onSyncComplete = (results: Array<[string, number]>): void => {
    if (!results || results.length === 0) return;
    let okCount = 0;
    for (let i = 0; i < results.length; i++) {
      if (results[i][1] === 0) okCount++;
    }
    if (okCount > 0) {
      const now = Date.now();
      AppStorage.setOrCreate(SOFTBUS_SYNC_LAST_AT_KEY, now);
      AppStorage.setOrCreate(
        SOFTBUS_SYNC_STATUS_KEY,
        `已通过软总线与 ${okCount} 台设备完成同步 · ${formatShortClock(now)}`
      );
      SoftBusSettingsSync.pullCurrentKeyFromStore().catch(() => {});
    }
  };

  private static readonly onDeviceStateChange = (data: DeviceStateChangePayload): void => {
    SoftBusSettingsSync.refreshTrustedPeers();
    if (data && data.action === distributedDeviceManager.DeviceStateChange.AVAILABLE) {
      const mode = SoftBusSettingsSync.lastAppliedAtMs > 0
        ? distributedKVStore.SyncMode.PUSH_PULL
        : distributedKVStore.SyncMode.PULL_ONLY;
      SoftBusSettingsSync.triggerSoftBusSync(mode).catch(() => {});
    }
  };

  static initializePreferences(context: common.UIAbilityContext): void {
    SoftBusSettingsSync.context = context;
    if (SoftBusSettingsSync.prefsInitialized) return;
    SoftBusSettingsSync.prefsInitialized = true;

    let enabled = true;
    let syncBridge = true;
    let devId = '';
    try {
      const store = preferences.getPreferencesSync(context, { name: PREF_STORE });
      enabled = store.getSync('enabled', true) !== false;
      syncBridge = store.getSync('syncBridge', true) !== false;
      const savedDevId = store.getSync('localDeviceId', '');
      if (typeof savedDevId === 'string' && savedDevId.length >= 8) {
        devId = savedDevId;
      }
      if (!devId) {
        devId = generateLocalDeviceId();
        store.putSync('localDeviceId', devId);
        store.flushSync();
      }
    } catch (_) {
      devId = generateLocalDeviceId();
    }

    SoftBusSettingsSync.localDeviceId = devId;
    SoftBusSettingsSync.lastAppliedAtMs = 0;
    SoftBusSettingsSync.lastRevision = 0;

    AppStorage.setOrCreate(SOFTBUS_SYNC_ENABLED_KEY, enabled);
    AppStorage.setOrCreate(SOFTBUS_SYNC_BRIDGE_KEY, syncBridge);
    AppStorage.setOrCreate(SOFTBUS_SYNC_PERMISSION_KEY, SoftBusSettingsSync.hasDistributedPermission());
    AppStorage.setOrCreate(SOFTBUS_SYNC_ACTIVE_KEY, false);
    AppStorage.setOrCreate(SOFTBUS_SYNC_PEERS_KEY, '');
    AppStorage.setOrCreate(SOFTBUS_SYNC_PEER_COUNT_KEY, 0);
    AppStorage.setOrCreate(SOFTBUS_SYNC_STATUS_KEY, '');
    AppStorage.setOrCreate(SOFTBUS_SYNC_LAST_AT_KEY, 0);

    registerLocalSettingsChangedHook((reason: string) => {
      SoftBusSettingsSync.scheduleLocalPush(reason);
    });
  }

  static isEnabled(): boolean {
    return AppStorage.get<boolean>(SOFTBUS_SYNC_ENABLED_KEY) !== false;
  }

  static isBridgeSyncEnabled(): boolean {
    return AppStorage.get<boolean>(SOFTBUS_SYNC_BRIDGE_KEY) !== false;
  }

  private static currentQidSub(): string {
    const sess = QidSdk.getSession();
    if (sess && sess.accessToken && sess.user && sess.user.sub) {
      return sess.user.sub.trim();
    }
    if (AppStorage.get<boolean>(QID_SIGNED_IN_KEY) === true) {
      return (AppStorage.get<string>(QID_SUB_KEY) || '').trim();
    }
    return '';
  }

  static hasDistributedPermission(): boolean {
    try {
      const atManager = abilityAccessCtrl.createAtManager();
      const info = bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION);
      const tokenId = info.appInfo.accessTokenId;
      const grant = atManager.checkAccessTokenSync(tokenId, PERM_DISTRIBUTED_DATASYNC);
      return grant === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
    } catch (_) {
      return false;
    }
  }

  static async requestDistributedPermission(context: common.UIAbilityContext): Promise<boolean> {
    if (SoftBusSettingsSync.hasDistributedPermission()) {
      AppStorage.setOrCreate(SOFTBUS_SYNC_PERMISSION_KEY, true);
      return true;
    }
    try {
      const atManager = abilityAccessCtrl.createAtManager();
      const res = await atManager.requestPermissionsFromUser(context, [PERM_DISTRIBUTED_DATASYNC]);
      const granted = Array.isArray(res.authResults) && res.authResults.length > 0 && res.authResults[0] === 0;
      AppStorage.setOrCreate(SOFTBUS_SYNC_PERMISSION_KEY, granted);
      if (!granted) {
        AppStorage.setOrCreate(SOFTBUS_SYNC_STATUS_KEY, '未授予多设备协同权限，请在系统设置中允许 Qwitter 访问附近设备');
      }
      return granted;
    } catch (_) {
      AppStorage.setOrCreate(SOFTBUS_SYNC_PERMISSION_KEY, false);
      return false;
    }
  }

  static async setSyncEnabled(context: common.UIAbilityContext, enabled: boolean): Promise<boolean> {
    SoftBusSettingsSync.initializePreferences(context);
    AppStorage.setOrCreate(SOFTBUS_SYNC_ENABLED_KEY, enabled);
    try {
      const store = await preferences.getPreferences(context, { name: PREF_STORE });
      await store.put('enabled', enabled);
      await store.flush();
    } catch (_) {}

    if (!enabled) {
      SoftBusSettingsSync.stop();
      AppStorage.setOrCreate(SOFTBUS_SYNC_STATUS_KEY, '软总线多端设置同步已关闭');
      return false;
    }
    return await SoftBusSettingsSync.startIfEligible(context, true);
  }

  static async setBridgeSyncEnabled(context: common.UIAbilityContext, enabled: boolean): Promise<void> {
    SoftBusSettingsSync.initializePreferences(context);
    AppStorage.setOrCreate(SOFTBUS_SYNC_BRIDGE_KEY, enabled);
    try {
      const store = await preferences.getPreferences(context, { name: PREF_STORE });
      await store.put('syncBridge', enabled);
      await store.flush();
    } catch (_) {}
    if (SoftBusSettingsSync.kvStore && SoftBusSettingsSync.activeQidSub) {
      SoftBusSettingsSync.scheduleLocalPush('bridgeSyncToggle');
    }
  }

  static async startIfEligible(context: common.UIAbilityContext, requestPermIfNeeded: boolean = false): Promise<boolean> {
    SoftBusSettingsSync.initializePreferences(context);
    const qidSub = SoftBusSettingsSync.currentQidSub();
    if (!qidSub) {
      SoftBusSettingsSync.stop();
      AppStorage.setOrCreate(SOFTBUS_SYNC_STATUS_KEY, '请先登录 QID 后启用软总线多端同步');
      return false;
    }
    if (!SoftBusSettingsSync.isEnabled()) {
      SoftBusSettingsSync.stop();
      return false;
    }

    let granted = SoftBusSettingsSync.hasDistributedPermission();
    if (!granted && requestPermIfNeeded) {
      granted = await SoftBusSettingsSync.requestDistributedPermission(context);
    }
    AppStorage.setOrCreate(SOFTBUS_SYNC_PERMISSION_KEY, granted);
    if (!granted) {
      AppStorage.setOrCreate(SOFTBUS_SYNC_ACTIVE_KEY, false);
      AppStorage.setOrCreate(SOFTBUS_SYNC_STATUS_KEY, '等待授予「多设备协同」权限以启用软总线同步');
      return false;
    }

    if (SoftBusSettingsSync.kvStore && SoftBusSettingsSync.activeQidSub === qidSub) {
      SoftBusSettingsSync.refreshTrustedPeers();
      await SoftBusSettingsSync.pullCurrentKeyFromStore();
      const mode = SoftBusSettingsSync.lastAppliedAtMs > 0
        ? distributedKVStore.SyncMode.PUSH_PULL
        : distributedKVStore.SyncMode.PULL_ONLY;
      await SoftBusSettingsSync.triggerSoftBusSync(mode);
      return true;
    }
    if (SoftBusSettingsSync.starting) return false;
    SoftBusSettingsSync.starting = true;

    try {
      SoftBusSettingsSync.stop();
      SoftBusSettingsSync.loadWatermarkForQid(context, qidSub);
      const kvCfg: distributedKVStore.KVManagerConfig = {
        context: context,
        bundleName: BUNDLE_NAME
      };
      SoftBusSettingsSync.kvManager = distributedKVStore.createKVManager(kvCfg);
      const opts: distributedKVStore.Options = {
        createIfMissing: true,
        encrypt: true,
        backup: false,
        autoSync: true,
        kvStoreType: distributedKVStore.KVStoreType.SINGLE_VERSION,
        securityLevel: distributedKVStore.SecurityLevel.S2
      };
      const store = await SoftBusSettingsSync.kvManager.getKVStore<distributedKVStore.SingleKVStore>(
        SOFTBUS_KV_STORE_ID,
        opts
      );
      SoftBusSettingsSync.kvStore = store;
      SoftBusSettingsSync.activeQidSub = qidSub;

      store.on('dataChange', distributedKVStore.SubscribeType.SUBSCRIBE_TYPE_REMOTE, SoftBusSettingsSync.onRemoteDataChange);
      store.on('syncComplete', SoftBusSettingsSync.onSyncComplete);

      SoftBusSettingsSync.initDeviceManager();
      const peers = SoftBusSettingsSync.refreshTrustedPeers();
      AppStorage.setOrCreate(SOFTBUS_SYNC_ACTIVE_KEY, true);

      // 1. Apply any newer snapshot already cached in the distributed KVStore for this QID.
      //    Never blindly seed local defaults on cold start — doing so would clobber an already-configured peer!
      await SoftBusSettingsSync.pullCurrentKeyFromStore();

      // 2. If this device has already published/received a SoftBus snapshot for this QID, do PUSH_PULL;
      //    otherwise PULL_ONLY first so fresh terminals adopt existing QID settings safely.
      const syncMode = SoftBusSettingsSync.lastAppliedAtMs > 0
        ? distributedKVStore.SyncMode.PUSH_PULL
        : distributedKVStore.SyncMode.PULL_ONLY;
      await SoftBusSettingsSync.triggerSoftBusSync(syncMode);

      if (peers.length > 0) {
        AppStorage.setOrCreate(SOFTBUS_SYNC_STATUS_KEY, `软总线同步已就绪 · 已连接 ${peers.length} 台同账号可信终端`);
      } else {
        AppStorage.setOrCreate(SOFTBUS_SYNC_STATUS_KEY, '软总线同步已就绪 · 修改设置或点击「推送本机设置」将同步至附近同 QID 终端');
      }
      hilog.info(0, TAG, 'SoftBus settings sync started peers=%{public}d', peers.length);
      return true;
    } catch (err) {
      const msg = (err as Error)?.message || '初始化软总线分布式存储失败';
      hilog.warn(0, TAG, 'SoftBus start failed: %{public}s', msg);
      AppStorage.setOrCreate(SOFTBUS_SYNC_ACTIVE_KEY, false);
      AppStorage.setOrCreate(SOFTBUS_SYNC_STATUS_KEY, '软总线初始化失败：' + msg);
      return false;
    } finally {
      SoftBusSettingsSync.starting = false;
    }
  }

  static stop(): void {
    if (SoftBusSettingsSync.pushTimer >= 0) {
      clearTimeout(SoftBusSettingsSync.pushTimer);
      SoftBusSettingsSync.pushTimer = -1;
    }
    if (SoftBusSettingsSync.kvStore) {
      try {
        SoftBusSettingsSync.kvStore.off('dataChange', SoftBusSettingsSync.onRemoteDataChange);
      } catch (_) {}
      try {
        SoftBusSettingsSync.kvStore.off('syncComplete', SoftBusSettingsSync.onSyncComplete);
      } catch (_) {}
      SoftBusSettingsSync.kvStore = null;
    }
    if (SoftBusSettingsSync.devManager) {
      try {
        SoftBusSettingsSync.devManager.off('deviceStateChange', SoftBusSettingsSync.onDeviceStateChange);
      } catch (_) {}
      try {
        distributedDeviceManager.releaseDeviceManager(SoftBusSettingsSync.devManager);
      } catch (_) {}
      SoftBusSettingsSync.devManager = null;
    }
    SoftBusSettingsSync.kvManager = null;
    SoftBusSettingsSync.activeQidSub = '';
    SoftBusSettingsSync.lastAppliedAtMs = 0;
    SoftBusSettingsSync.lastRevision = 0;
    SoftBusSettingsSync.lastPushedFingerprint = '';
    AppStorage.setOrCreate(SOFTBUS_SYNC_ACTIVE_KEY, false);
    AppStorage.setOrCreate(SOFTBUS_SYNC_PEER_COUNT_KEY, 0);
    AppStorage.setOrCreate(SOFTBUS_SYNC_PEERS_KEY, '');
    AppStorage.setOrCreate(SOFTBUS_SYNC_LAST_AT_KEY, 0);
  }

  private static initDeviceManager(): void {
    if (SoftBusSettingsSync.devManager) return;
    try {
      const dm = distributedDeviceManager.createDeviceManager(BUNDLE_NAME);
      SoftBusSettingsSync.devManager = dm;
      dm.on('deviceStateChange', SoftBusSettingsSync.onDeviceStateChange);
    } catch (err) {
      hilog.warn(0, TAG, 'DeviceManager init warning: %{public}s', (err as Error)?.message || '');
    }
  }

  static refreshTrustedPeers(): SoftBusPeerInfo[] {
    const out: SoftBusPeerInfo[] = [];
    if (!SoftBusSettingsSync.devManager && SoftBusSettingsSync.hasDistributedPermission()) {
      SoftBusSettingsSync.initDeviceManager();
    }
    if (SoftBusSettingsSync.devManager) {
      try {
        const list = SoftBusSettingsSync.devManager.getAvailableDeviceListSync();
        for (let i = 0; i < list.length; i++) {
          const item = list[i];
          if (!item) continue;
          const netId = (item.networkId || item.deviceId || '').trim();
          if (!netId) continue;
          out.push({
            deviceId: (item.deviceId || '').trim(),
            networkId: netId,
            deviceName: (item.deviceName || item.deviceType || '鸿蒙设备').trim(),
            deviceType: (item.deviceType || '').trim()
          });
        }
      } catch (_) {}
    }
    AppStorage.setOrCreate(SOFTBUS_SYNC_PEER_COUNT_KEY, out.length);
    AppStorage.setOrCreate(
      SOFTBUS_SYNC_PEERS_KEY,
      out.map((p: SoftBusPeerInfo) => p.deviceName).join('、')
    );
    return out;
  }

  static collectLocalSettingsSnapshot(): SyncedAppSettingsPayload {
    const includeBridge = SoftBusSettingsSync.isBridgeSyncEnabled();
    const snapshot: SyncedAppSettingsPayload = {
      accent: AppStorage.get<string>('qyxAccent') || DEFAULT_ACCENT,
      feedDensity: normalizeFeedDensity(AppStorage.get<string>('qyxFeedDensity') || DEFAULT_FEED_DENSITY),
      tabMaterial: AppStorage.get<number>('qyxTabMaterial') ?? DEFAULT_TAB_MATERIAL,
      tabHeight: AppStorage.get<number>('qyxTabHeight') ?? DEFAULT_TAB_HEIGHT,
      tabLabels: AppStorage.get<boolean>('qyxTabLabels') === true,
      composeGripAware: AppStorage.get<boolean>('qyxComposeGripAware') === true,
      launcherIcon: normalizeLauncherIcon(AppStorage.get<string>(LAUNCHER_ICON_STORAGE_KEY) || ''),
      appLanguage: AppStorage.get<string>('qyxAppLanguage') || 'system',
      translationLanguage: AppStorage.get<string>('qyxTranslationLanguage') || '',
      imageQuality: AppStorage.get<string>('qyxImageQuality') || IMAGE_QUALITIES[0],
      videoQuality: AppStorage.get<string>('qyxVideoQuality') || VIDEO_QUALITIES[0],
      qpushAutoEnabled: AppStorage.get<boolean>(QPUSH_AUTO_ENABLED_KEY) !== false
    };
    if (includeBridge) {
      snapshot.bridgeEnabled = AppStorage.get<boolean>(BRIDGE_ENABLED_KEY) === true;
      snapshot.bridgeUrl = AppStorage.get<string>(BRIDGE_URL_KEY) || '';
      snapshot.bridgeToken = AppStorage.get<string>(BRIDGE_TOKEN_KEY) || '';
      snapshot.bridgeProxyMedia = AppStorage.get<boolean>(BRIDGE_PROXY_MEDIA_KEY) === true;
      snapshot.bridgePushEnabled = AppStorage.get<boolean>(BRIDGE_PUSH_ENABLED_KEY) === true;
      snapshot.bridgePushProvider = AppStorage.get<string>(BRIDGE_PUSH_PROVIDER_KEY) || 'qpush';
      snapshot.bridgeQpushKey = AppStorage.get<string>(BRIDGE_QPUSH_KEY) || '';
      snapshot.bridgeMeowNick = AppStorage.get<string>(BRIDGE_MEOW_NICK_KEY) || '';
      snapshot.bridgeWebhookUrl = AppStorage.get<string>(BRIDGE_WEBHOOK_URL_KEY) || '';
    }
    return snapshot;
  }

  static scheduleLocalPush(reason: string): void {
    if (!SoftBusSettingsSync.kvStore || !SoftBusSettingsSync.activeQidSub || !SoftBusSettingsSync.isEnabled()) {
      return;
    }
    if (SoftBusSettingsSync.pushTimer >= 0) {
      clearTimeout(SoftBusSettingsSync.pushTimer);
    }
    SoftBusSettingsSync.pushTimer = setTimeout(() => {
      SoftBusSettingsSync.pushTimer = -1;
      SoftBusSettingsSync.pushLocalSettingsNow(reason).catch(() => {});
    }, 320);
  }

  static async pushLocalSettingsNow(reason: string = 'manual'): Promise<boolean> {
    const store = SoftBusSettingsSync.kvStore;
    const qidSub = SoftBusSettingsSync.currentQidSub();
    if (!store || !qidSub || qidSub !== SoftBusSettingsSync.activeQidSub || !SoftBusSettingsSync.isEnabled()) {
      return false;
    }
    const includeBridge = SoftBusSettingsSync.isBridgeSyncEnabled();
    const settings = SoftBusSettingsSync.collectLocalSettingsSnapshot();
    const fp = computeSettingsFingerprint(settings, includeBridge);
    if (reason !== 'manual' && reason !== 'initialSeed' && fp === SoftBusSettingsSync.lastPushedFingerprint) {
      return false;
    }

    const now = Math.max(Date.now(), SoftBusSettingsSync.lastAppliedAtMs + 1);
    const nextRev = SoftBusSettingsSync.lastRevision + 1;
    const env: SoftBusSettingsEnvelope = {
      schemaVersion: SOFTBUS_SETTINGS_SCHEMA_VERSION,
      qidSub,
      deviceId: SoftBusSettingsSync.localDeviceId,
      deviceName: localDeviceLabel(),
      updatedAtMs: now,
      revision: nextRev,
      includesBridge: includeBridge,
      settings
    };
    const key = buildSoftBusSettingsKey(qidSub);
    const raw = serializeSoftBusEnvelope(env);
    try {
      await store.put(key, raw);
      SoftBusSettingsSync.lastAppliedAtMs = now;
      SoftBusSettingsSync.lastRevision = nextRev;
      SoftBusSettingsSync.lastPushedFingerprint = fp;
      await SoftBusSettingsSync.persistSyncWatermark(qidSub, now, nextRev);
      AppStorage.setOrCreate(SOFTBUS_SYNC_LAST_AT_KEY, now);
      await SoftBusSettingsSync.triggerSoftBusSync(distributedKVStore.SyncMode.PUSH_PULL);
      const peerCount = AppStorage.get<number>(SOFTBUS_SYNC_PEER_COUNT_KEY) ?? 0;
      AppStorage.setOrCreate(
        SOFTBUS_SYNC_STATUS_KEY,
        peerCount > 0
          ? `已通过软总线推送设置至 ${peerCount} 台终端 · ${formatShortClock(now)}`
          : `已写入本地软总线快照（${formatShortClock(now)}），其他终端上线后自动同步`
      );
      return true;
    } catch (err) {
      hilog.warn(0, TAG, 'SoftBus push failed: %{public}s', (err as Error)?.message || '');
      return false;
    }
  }

  static async syncNow(context: common.UIAbilityContext, pushLocalFirst: boolean = false): Promise<string> {
    const ready = await SoftBusSettingsSync.startIfEligible(context, true);
    if (!ready) {
      return AppStorage.get<string>(SOFTBUS_SYNC_STATUS_KEY) || '软总线同步未就绪';
    }
    const peers = SoftBusSettingsSync.refreshTrustedPeers();
    if (pushLocalFirst) {
      const ok = await SoftBusSettingsSync.pushLocalSettingsNow('manual');
      if (ok) {
        return AppStorage.get<string>(SOFTBUS_SYNC_STATUS_KEY) || '已推送本机设置至软总线';
      }
      return '推送本机设置失败，请稍后重试';
    }
    const appliedRemote = await SoftBusSettingsSync.pullCurrentKeyFromStore();
    const syncMode = SoftBusSettingsSync.lastAppliedAtMs > 0
      ? distributedKVStore.SyncMode.PUSH_PULL
      : distributedKVStore.SyncMode.PULL_ONLY;
    await SoftBusSettingsSync.triggerSoftBusSync(syncMode);
    if (appliedRemote) {
      return AppStorage.get<string>(SOFTBUS_SYNC_STATUS_KEY) || '已同步远端设置';
    }
    if (peers.length === 0) {
      const msg = '暂未发现附近在线的鸿蒙可信设备，可点击「推送本机设置」先保存本机快照';
      AppStorage.setOrCreate(SOFTBUS_SYNC_STATUS_KEY, msg);
      return msg;
    }
    const msg = `已向 ${peers.length} 台在线鸿蒙终端发起软总线同步 · ${formatShortClock(Date.now())}`;
    AppStorage.setOrCreate(SOFTBUS_SYNC_STATUS_KEY, msg);
    return msg;
  }

  private static async triggerSoftBusSync(
    mode: distributedKVStore.SyncMode = distributedKVStore.SyncMode.PUSH_PULL
  ): Promise<void> {
    const store = SoftBusSettingsSync.kvStore;
    if (!store) return;
    const peers = SoftBusSettingsSync.refreshTrustedPeers();
    if (peers.length === 0) return;
    const targetIds: string[] = [];
    for (let i = 0; i < peers.length; i++) {
      if (peers[i].networkId) targetIds.push(peers[i].networkId);
    }
    if (targetIds.length === 0) return;
    try {
      store.sync(targetIds, mode, 0);
    } catch (err) {
      hilog.warn(0, TAG, 'SoftBus kvStore.sync warning: %{public}s', (err as Error)?.message || '');
    }
  }

  private static async pullCurrentKeyFromStore(): Promise<boolean> {
    const store = SoftBusSettingsSync.kvStore;
    const qidSub = SoftBusSettingsSync.currentQidSub();
    if (!store || !qidSub || qidSub !== SoftBusSettingsSync.activeQidSub) return false;
    const key = buildSoftBusSettingsKey(qidSub);
    try {
      const val = await store.get(key);
      if (typeof val === 'string' && val.length > 0) {
        return await SoftBusSettingsSync.applyRemoteRawPayload(val);
      }
    } catch (_) {
      // Key does not exist yet on first run — normal
    }
    return false;
  }

  private static async handleIncomingEntries(entries: distributedKVStore.Entry[]): Promise<void> {
    const qidSub = SoftBusSettingsSync.currentQidSub();
    if (!qidSub || qidSub !== SoftBusSettingsSync.activeQidSub || !SoftBusSettingsSync.isEnabled()) {
      return;
    }
    const expectedKey = buildSoftBusSettingsKey(qidSub);
    for (let i = 0; i < entries.length; i++) {
      const entry = entries[i];
      if (!entry || entry.key !== expectedKey) continue;
      if (entry.value && typeof entry.value.value === 'string') {
        await SoftBusSettingsSync.applyRemoteRawPayload(entry.value.value);
      }
    }
  }

  private static async applyRemoteRawPayload(raw: string): Promise<boolean> {
    const context = SoftBusSettingsSync.context;
    const qidSub = SoftBusSettingsSync.currentQidSub();
    if (!context || !qidSub) return false;

    const incoming = parseSoftBusEnvelope(raw);
    if (!incoming) return false;

    const localSnapshot = SoftBusSettingsSync.collectLocalSettingsSnapshot();
    const syncBridge = SoftBusSettingsSync.isBridgeSyncEnabled();
    const verdict = shouldAcceptRemoteEnvelope(
      incoming,
      qidSub,
      SoftBusSettingsSync.localDeviceId,
      SoftBusSettingsSync.lastAppliedAtMs,
      SoftBusSettingsSync.lastRevision,
      localSnapshot,
      syncBridge
    );
    if (!verdict.accept) {
      return false;
    }

    setSuppressLocalSettingsHook(true);
    try {
      const s = incoming.settings;
      // 1. Appearance settings
      if (s.accent && s.accent !== localSnapshot.accent) {
        await saveAccent(context, s.accent);
      }
      if (s.feedDensity !== localSnapshot.feedDensity) {
        await saveFeedDensity(context, s.feedDensity);
      }
      if (s.tabMaterial !== localSnapshot.tabMaterial) {
        await saveTabMaterial(context, s.tabMaterial);
      }
      if (s.tabHeight !== localSnapshot.tabHeight || s.tabLabels !== localSnapshot.tabLabels) {
        await saveTabLayout(context, s.tabHeight, s.tabLabels);
      }
      if (s.composeGripAware !== localSnapshot.composeGripAware) {
        await saveComposeGrip(context, s.composeGripAware);
      }
      const nextIcon = normalizeLauncherIcon(s.launcherIcon);
      if (nextIcon !== localSnapshot.launcherIcon) {
        await saveLauncherIconPreference(context, nextIcon, false);
        try {
          await bundleManager.setAlternateIcon(nextIcon);
        } catch (_) {}
      }

      // 2. Language & Post Translation settings
      if (s.appLanguage && s.appLanguage !== localSnapshot.appLanguage) {
        await saveLanguage(context, false, s.appLanguage);
      }
      if (s.translationLanguage !== localSnapshot.translationLanguage) {
        await saveLanguage(context, true, s.translationLanguage);
      }

      // 3. Media quality settings
      const imgIdx = IMAGE_QUALITIES.indexOf(s.imageQuality);
      if (imgIdx >= 0 && s.imageQuality !== localSnapshot.imageQuality) {
        await saveMediaQuality(context, false, imgIdx);
      }
      const vidIdx = VIDEO_QUALITIES.indexOf(s.videoQuality);
      if (vidIdx >= 0 && s.videoQuality !== localSnapshot.videoQuality) {
        await saveMediaQuality(context, true, vidIdx);
      }

      // 4. Q Push auto toggle
      if (s.qpushAutoEnabled !== localSnapshot.qpushAutoEnabled) {
        await QidPushService.setAutoPushEnabled(context, s.qpushAutoEnabled);
      }

      // 5. Optional VPS Bridge config (only when both sides enabled syncBridge)
      if (syncBridge && incoming.includesBridge) {
        const patch: BridgeSettingsPatch = {};
        let hasPatch = false;
        if (s.bridgeEnabled !== undefined && s.bridgeEnabled !== localSnapshot.bridgeEnabled) {
          patch.enabled = s.bridgeEnabled;
          hasPatch = true;
        }
        if (s.bridgeUrl !== undefined && s.bridgeUrl !== localSnapshot.bridgeUrl) {
          patch.serverUrl = s.bridgeUrl;
          hasPatch = true;
        }
        if (s.bridgeToken !== undefined && s.bridgeToken !== localSnapshot.bridgeToken) {
          patch.token = s.bridgeToken;
          hasPatch = true;
        }
        if (s.bridgeProxyMedia !== undefined && s.bridgeProxyMedia !== localSnapshot.bridgeProxyMedia) {
          patch.proxyMedia = s.bridgeProxyMedia;
          hasPatch = true;
        }
        if (s.bridgePushEnabled !== undefined && s.bridgePushEnabled !== localSnapshot.bridgePushEnabled) {
          patch.pushEnabled = s.bridgePushEnabled;
          hasPatch = true;
        }
        if (s.bridgePushProvider !== undefined && s.bridgePushProvider !== localSnapshot.bridgePushProvider) {
          patch.pushProvider = s.bridgePushProvider;
          hasPatch = true;
        }
        if (s.bridgeQpushKey !== undefined && s.bridgeQpushKey !== localSnapshot.bridgeQpushKey) {
          patch.qpushKey = s.bridgeQpushKey;
          hasPatch = true;
        }
        if (s.bridgeMeowNick !== undefined && s.bridgeMeowNick !== localSnapshot.bridgeMeowNick) {
          patch.meowNick = s.bridgeMeowNick;
          hasPatch = true;
        }
        if (s.bridgeWebhookUrl !== undefined && s.bridgeWebhookUrl !== localSnapshot.bridgeWebhookUrl) {
          patch.webhookUrl = s.bridgeWebhookUrl;
          hasPatch = true;
        }
        if (hasPatch) {
          await saveBridgeSettings(context, patch);
        }
      }

      SoftBusSettingsSync.lastAppliedAtMs = incoming.updatedAtMs;
      SoftBusSettingsSync.lastRevision = Math.max(SoftBusSettingsSync.lastRevision, incoming.revision);
      SoftBusSettingsSync.lastPushedFingerprint = computeSettingsFingerprint(
        SoftBusSettingsSync.collectLocalSettingsSnapshot(),
        syncBridge
      );
      await SoftBusSettingsSync.persistSyncWatermark(
        qidSub,
        SoftBusSettingsSync.lastAppliedAtMs,
        SoftBusSettingsSync.lastRevision
      );
      AppStorage.setOrCreate(SOFTBUS_SYNC_LAST_AT_KEY, incoming.updatedAtMs);
      AppStorage.setOrCreate(
        SOFTBUS_SYNC_STATUS_KEY,
        `已从「${incoming.deviceName || '另一台鸿蒙终端'}」同步应用设置 · ${formatShortClock(Date.now())}`
      );
      hilog.info(0, TAG, 'Applied remote SoftBus settings from %{public}s rev=%{public}d',
        incoming.deviceName, incoming.revision);
      return true;
    } catch (err) {
      hilog.warn(0, TAG, 'Failed to apply remote SoftBus settings: %{public}s', (err as Error)?.message || '');
      return false;
    } finally {
      setSuppressLocalSettingsHook(false);
    }
  }

  private static loadWatermarkForQid(context: common.UIAbilityContext, qidSub: string): void {
    const keySuffix = buildSoftBusSettingsKey(qidSub);
    let lastAt = 0;
    let rev = 0;
    if (keySuffix) {
      try {
        const store = preferences.getPreferencesSync(context, { name: PREF_STORE });
        const savedLast = store.getSync('wm_ts_' + keySuffix, 0);
        if (typeof savedLast === 'number' && Number.isFinite(savedLast)) lastAt = savedLast;
        const savedRev = store.getSync('wm_rev_' + keySuffix, 0);
        if (typeof savedRev === 'number' && Number.isFinite(savedRev)) rev = savedRev;
      } catch (_) {}
    }
    SoftBusSettingsSync.lastAppliedAtMs = lastAt;
    SoftBusSettingsSync.lastRevision = rev;
    AppStorage.setOrCreate(SOFTBUS_SYNC_LAST_AT_KEY, lastAt);
  }

  private static async persistSyncWatermark(qidSub: string, updatedAtMs: number, revision: number): Promise<void> {
    const context = SoftBusSettingsSync.context;
    const keySuffix = buildSoftBusSettingsKey(qidSub);
    if (!context || !keySuffix) return;
    try {
      const store = await preferences.getPreferences(context, { name: PREF_STORE });
      await store.put('wm_ts_' + keySuffix, updatedAtMs);
      await store.put('wm_rev_' + keySuffix, revision);
      await store.flush();
    } catch (_) {}
  }
}
