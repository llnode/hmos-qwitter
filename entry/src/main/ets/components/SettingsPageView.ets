import {
  ACCENT_CHOICES,
  accentForeground,
  AccentChoice,
  APPEARANCE_ROUTE,
  DEFAULT_ACCENT,
  DEFAULT_TAB_HEIGHT,
  DEFAULT_TAB_MATERIAL,
  LANGUAGE_ROUTE,
  MEDIA_ROUTE,
  PRIVACY_ROUTE,
  saveAccent,
  saveComposeGrip,
  saveFeedDensity,
  saveTabLayout,
  saveTabMaterial,
  TAB_HEIGHTS,
  TERMS_ROUTE
} from '../data/AppearancePreferences';
import {
  BRIDGE_ACCOUNTS_SYNC_SEQ_KEY,
  BRIDGE_ACTIVE_ACCOUNT_KEY,
  BRIDGE_API_UPDATE_AVAILABLE_KEY,
  BRIDGE_ENABLED_KEY,
  BRIDGE_MEOW_NICK_KEY,
  BRIDGE_OTA_CAPABLE_KEY,
  BRIDGE_PROXY_MEDIA_KEY,
  BRIDGE_PUSH_ENABLED_KEY,
  BRIDGE_PUSH_PROVIDER_KEY,
  BRIDGE_QPUSH_KEY,
  BRIDGE_REMOTE_API_VERSION_KEY,
  BRIDGE_SSH_HOST_KEY,
  BRIDGE_SSH_PASSWORD_KEY,
  BRIDGE_SSH_USER_KEY,
  BRIDGE_TOKEN_KEY,
  BRIDGE_URL_KEY,
  BRIDGE_WEBHOOK_URL_KEY,
  buildBridgeMediaProxyUrl,
  clearSavedBridgeSshCredentials,
  isBridgeConfigured,
  normalizeBridgeUrl,
  saveBridgeSettings,
  VPS_BRIDGE_ROUTE
} from '../data/BridgePreferences';
import { PC_DECOR_HEIGHT_VP, PC_DECOR_RIGHT_AVOID_VP } from '../core/DisplayLayoutPolicy';
import { DEFAULT_FEED_DENSITY, FEED_DENSITIES, FeedDensity, feedDensityMetrics, FeedDensityMetrics } from '../core/FeedDensityPolicy';
import {
  QID_AVATAR_KEY,
  QID_EMAIL_KEY,
  QID_NAME_KEY,
  QID_SIGNED_IN_KEY,
  QID_SUB_KEY,
  QidPushService,
  QPUSH_AUTO_ENABLED_KEY,
  QPushDeviceStatus
} from '../core/QidPushService';
import {
  BridgeAccountInfo,
  BridgeClientTokenItem,
  BridgePushConfigPayload,
  BridgeStatusInfo,
  RemoteBridgeClient
} from '../core/RemoteBridgeClient';
import {
  SOFTBUS_SYNC_ACTIVE_KEY,
  SOFTBUS_SYNC_BRIDGE_KEY,
  SOFTBUS_SYNC_ENABLED_KEY,
  SOFTBUS_SYNC_PEER_COUNT_KEY,
  SOFTBUS_SYNC_PEERS_KEY,
  SOFTBUS_SYNC_PERMISSION_KEY,
  SOFTBUS_SYNC_STATUS_KEY,
  SoftBusSettingsSync
} from '../core/SoftBusSettingsSync';
import {
  BUNDLED_BRIDGE_API_VERSION,
  hasSavedVpsSshCredentials,
  isBridgeApiUpgradeAvailable,
  isIpOnlyBridgeUrl,
  upgradeBridgeServiceViaSsh,
  VPS_INSTALLER_ROUTE,
  VPS_UPGRADE_DOMAIN_ROUTE
} from '../core/VpsDeployService';
import { QID_PUSH_ROUTE } from '../data/QmartFeedbackConfig';
import { CloudLoginCard } from './CloudLoginCard';
import { VpsInstallerWizard } from './VpsInstallerWizard';
import { Avatar, INK, MUTED, PAPER, RULE, SOFT } from './PostCard';
import { bundleManager, common } from '@kit.AbilityKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { LegalSection, legalSections } from '../data/LegalDocuments';
import { APP_LANGUAGES, AppLanguage } from '../i18n/LocalePolicy';
import { saveLanguage, ui } from '../i18n/LanguageSettings';
import { IMAGE_QUALITIES, saveMediaQuality, VIDEO_QUALITIES } from '../data/MediaPreferences';
import { LauncherIconPicker } from './LauncherIconPicker';
import { LAUNCHER_ICON_STORAGE_KEY, launcherIconImage } from '../data/LauncherIconChoices';

@Component
export struct SettingsPageView {
  @StorageProp('qyxAccent') private accent: string = DEFAULT_ACCENT;
  @StorageProp(LAUNCHER_ICON_STORAGE_KEY) private launcherIcon: string = '';
  @StorageProp(BRIDGE_ENABLED_KEY) private bridgeEnabled: boolean = false;
  @StorageProp(BRIDGE_URL_KEY) @Watch('syncBridgeDraftsFromStorage') private bridgeUrl: string = '';
  @StorageProp(BRIDGE_TOKEN_KEY) @Watch('syncBridgeDraftsFromStorage') private bridgeToken: string = '';
  @StorageProp(BRIDGE_PROXY_MEDIA_KEY) private bridgeProxyMedia: boolean = false;
  @StorageProp(BRIDGE_PUSH_ENABLED_KEY) private bridgePushEnabled: boolean = false;
  @StorageProp(BRIDGE_PUSH_PROVIDER_KEY) private bridgePushProvider: string = 'qpush';
  @StorageProp(BRIDGE_QPUSH_KEY) private bridgeQpushKey: string = '';
  @StorageProp(BRIDGE_MEOW_NICK_KEY) private bridgeMeowNick: string = '';
  @StorageProp(BRIDGE_WEBHOOK_URL_KEY) private bridgeWebhookUrl: string = '';
  @StorageProp(BRIDGE_ACTIVE_ACCOUNT_KEY) private bridgeActiveAccount: string = '';
  @StorageProp(BRIDGE_ACCOUNTS_SYNC_SEQ_KEY) @Watch('onAccountsSeqChanged') private bridgeAccountsSyncSeq: number = 0;
  @StorageProp(BRIDGE_SSH_HOST_KEY) private savedSshHost: string = '';
  @StorageProp(BRIDGE_SSH_USER_KEY) private savedSshUser: string = 'root';
  @StorageProp(BRIDGE_SSH_PASSWORD_KEY) private savedSshPassword: string = '';
  @StorageProp(BRIDGE_REMOTE_API_VERSION_KEY) private remoteApiVersion: string = '';
  @StorageProp(BRIDGE_API_UPDATE_AVAILABLE_KEY) private apiUpdateAvailable: boolean = false;
  @StorageProp(BRIDGE_OTA_CAPABLE_KEY) private bridgeOtaCapable: boolean = false;
  @StorageProp(QID_SIGNED_IN_KEY) private qidSignedIn: boolean = false;
  @StorageProp(QID_SUB_KEY) private qidSub: string = '';
  @StorageProp(QID_NAME_KEY) private qidName: string = '';
  @StorageProp(QID_EMAIL_KEY) private qidEmail: string = '';
  @StorageProp(QID_AVATAR_KEY) @Watch('resetQidAvatarFallback') private qidAvatar: string = '';
  @StorageProp(QPUSH_AUTO_ENABLED_KEY) private qpushAutoEnabled: boolean = true;
  @StorageProp(SOFTBUS_SYNC_ENABLED_KEY) private softBusSyncEnabled: boolean = true;
  @StorageProp(SOFTBUS_SYNC_BRIDGE_KEY) private softBusSyncBridge: boolean = true;
  @StorageProp(SOFTBUS_SYNC_PERMISSION_KEY) private softBusPermissionGranted: boolean = false;
  @StorageProp(SOFTBUS_SYNC_ACTIVE_KEY) private softBusSyncActive: boolean = false;
  @StorageProp(SOFTBUS_SYNC_PEERS_KEY) private softBusPeersText: string = '';
  @StorageProp(SOFTBUS_SYNC_PEER_COUNT_KEY) private softBusPeerCount: number = 0;
  @StorageProp(SOFTBUS_SYNC_STATUS_KEY) private softBusStatusText: string = '';
  @Prop title: string = '';
  @Prop root: boolean = false;
  @Prop localRoute: string = '';
  @Prop handle: string = '';
  @Prop topInset: number = 0;
  @Prop bottomInset: number = 0;
  @Prop leftInset: number = 0;
  @Prop rightInset: number = 0;
  @Prop pcBorderless: boolean = false;
  @Prop embeddedInTab: boolean = false;
  @Prop tabBottomReserve: number = 0;
  @State private filter: string = '';
  @State private appVersion: string = '';
  @State private savingLanguage: boolean = false;
  @State private savingQuality: boolean = false;
  @State private savingAppearance: boolean = false;
  @State private draftBridgeUrl: string = '';
  @State private draftBridgeToken: string = '';
  @State private draftQpushKey: string = '';
  @State private draftMeowNick: string = '';
  @State private draftWebhookUrl: string = '';
  @State private draftPushProvider: string = 'qpush';
  @State private draftPushEnabled: boolean = false;
  @State private draftPushReplies: boolean = true;
  @State private draftPushFollows: boolean = true;
  @State private draftPushDms: boolean = true;
  @State private draftPushLikes: boolean = false;
  @State private bridgeBusy: boolean = false;
  @State private bridgeSyncing: boolean = false;
  @State private bridgePushBusy: boolean = false;
  @State private bridgeStatusNote: string = '';
  @State private bridgeStatusOk: boolean = false;
  @State private bridgeNeedLocalLogin: boolean = false;
  @State private bridgeInfo: BridgeStatusInfo | null = null;
  @State private qidBusy: boolean = false;
  @State private qidVpsBusy: boolean = false;
  @State private qpushTestBusy: boolean = false;
  @State private softBusBusy: boolean = false;
  @State private qidAvatarUseProxy: boolean = false;
  @State private qidAvatarBroken: boolean = false;
  @State private qpushStatus: QPushDeviceStatus | null = null;
  @State private qidStatusNote: string = '';
  @State private showCloudLoginInSettings: boolean = false;
  @State private showServerConfigEditor: boolean = false;
  @State private showClientTokensPanel: boolean = false;
  @State private clientTokens: BridgeClientTokenItem[] = [];
  @State private currentClientTokenId: string = '';
  @State private clientTokensBusy: boolean = false;
  @State private clientTokensNote: string = '';
  @State private clientTokensError: boolean = false;
  @State private draftTokenLabel: string = '';
  @State private newlyGeneratedToken: string = '';
  @State private newlyGeneratedTokenLabel: string = '';
  @State private showPushConfigPanel: boolean = false;
  @State private showApiUpgradePanel: boolean = false;
  @State private showSshEditor: boolean = false;
  @State private draftSshHost: string = '';
  @State private draftSshUser: string = 'root';
  @State private draftSshPassword: string = '';
  @State private apiUpgrading: boolean = false;
  @State private apiUpgradeStage: string = '';
  @State private apiUpgradeNote: string = '';
  @State private apiUpgradeOk: boolean = false;
  @State private bridgeAccounts: BridgeAccountInfo[] = [];
  @State private accountsLoading: boolean = false;
  @State private qidCloudAccountsNote: string = '';
  @StorageProp('qyxLocale') private locale: string = 'zh-Hans';
  @StorageProp('qyxAppLanguage') private appLanguage: string = 'system';
  @StorageProp('qyxTranslationLanguage') private translationLanguage: string = '';
  @StorageProp('qyxImageQuality') private imageQuality: string = 'orig';
  @StorageProp('qyxVideoQuality') private videoQuality: string = '';
  @StorageProp('qyxTabMaterial') private tabMaterial: number = DEFAULT_TAB_MATERIAL;
  @StorageProp('qyxTabHeight') private tabHeight: number = DEFAULT_TAB_HEIGHT;
  @StorageProp('qyxTabLabels') private tabLabels: boolean = false;
  @StorageProp('qyxComposeGripAware') private gripAware: boolean = false;
  @StorageProp('qyxFeedDensity') private feedDensity: FeedDensity = DEFAULT_FEED_DENSITY;
  @StorageProp('qyxKeyboardInset') private keyboardInset: number = 0;
  onBack: () => void = () => {};
  onOpen: (title: string, route: string) => void = () => {};
  onOpenXSettings: () => void = () => {};
  onOpenBugReport: () => void = () => {};
  onOpenLogin: () => void = () => {};
  onOpenAddLocalAccount: () => void = () => {};
  onSwitchBridgeAccount: (handle: string) => void = () => {};
  onRemoveBridgeAccount: (handle: string) => void = () => {};
  onBridgeSessionSynced: (handle: string, name: string, avatar: string) => void = () => {};
  onLogout: () => void = () => {};
  private readonly bridgeClient: RemoteBridgeClient = new RemoteBridgeClient();

  aboutToAppear(): void {
    if (this.root) {
      try {
        this.appVersion = bundleManager.getBundleInfoForSelfSync(
          bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT).versionName;
      } catch (_) {}
      if (this.qidSignedIn && !this.qidAvatar) {
        QidPushService.refreshUserProfile().catch(() => {});
      }
    }
    if (this.localRoute === VPS_BRIDGE_ROUTE) {
      this.draftBridgeUrl = this.bridgeUrl;
      this.draftBridgeToken = this.bridgeToken;
      this.draftQpushKey = this.bridgeQpushKey;
      this.draftMeowNick = this.bridgeMeowNick;
      this.draftWebhookUrl = this.bridgeWebhookUrl;
      this.draftPushProvider = this.bridgePushProvider || 'qpush';
      this.draftPushEnabled = this.bridgePushEnabled;
      this.draftSshHost = this.savedSshHost;
      this.draftSshUser = this.savedSshUser || 'root';
      this.draftSshPassword = this.savedSshPassword;
      this.showApiUpgradePanel = this.apiUpdateAvailable;
      this.showSshEditor = !this.bridgeOtaCapable && !this.hasAnySavedSshInfo();
      this.showServerConfigEditor = !(normalizeBridgeUrl(this.bridgeUrl).length > 0 && this.bridgeToken.trim().length >= 16);
      if (this.bridgeUrl && this.bridgeToken) {
        this.testBridgeConnection(false);
      } else if (this.bridgeUrl && this.qidSignedIn) {
        this.fetchCloudAccountsViaQid(true);
      }
    }
    if (this.localRoute === QID_PUSH_ROUTE) {
      QidPushService.syncStorageFromSdk();
      if (this.qidSignedIn) {
        if (!this.qidAvatar) {
          QidPushService.refreshUserProfile().catch(() => {});
        }
        this.refreshQPushDeviceStatus();
        try {
          const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
          SoftBusSettingsSync.startIfEligible(context, false).catch(() => {});
        } catch (_) {}
        if (this.bridgeUrl) {
          this.fetchCloudAccountsViaQid(true);
        }
      }
      if (this.bridgeUrl && this.bridgeToken) {
        this.draftBridgeUrl = this.bridgeUrl;
        this.draftBridgeToken = this.bridgeToken;
        this.testBridgeConnection(false);
      }
    }
  }

  aboutToDisappear(): void {
    if (this.qidBusy || this.qidVpsBusy) {
      QidPushService.cancelPendingLogin();
    }
  }

  private resetQidAvatarFallback(): void {
    this.qidAvatarUseProxy = false;
    this.qidAvatarBroken = false;
  }

  private onAccountsSeqChanged(): void {
    if (this.localRoute === VPS_BRIDGE_ROUTE && !this.bridgeBusy &&
      normalizeBridgeUrl(this.draftBridgeUrl || this.bridgeUrl).length > 0 &&
      (this.draftBridgeToken || this.bridgeToken).trim().length >= 16) {
      this.testBridgeConnection(false);
    }
  }

  private resolvedQidAvatarUrl(): string {
    const raw = (this.qidAvatar || '').trim();
    if (!raw || this.qidAvatarBroken) return '';
    const hasBridge = normalizeBridgeUrl(this.bridgeUrl).length > 0 && (this.bridgeToken || '').trim().length >= 16;
    if (hasBridge && (this.bridgeProxyMedia || this.qidAvatarUseProxy)) {
      return buildBridgeMediaProxyUrl(raw, this.bridgeUrl, this.bridgeToken, true);
    }
    return raw;
  }

  private onQidAvatarError(): void {
    const hasBridge = normalizeBridgeUrl(this.bridgeUrl).length > 0 && (this.bridgeToken || '').trim().length >= 16;
    if (!this.qidAvatarUseProxy && !this.bridgeProxyMedia && hasBridge) {
      this.qidAvatarUseProxy = true;
      return;
    }
    this.qidAvatarBroken = true;
  }

  private syncBridgeDraftsFromStorage(): void {
    if (this.localRoute !== VPS_BRIDGE_ROUTE) return;
    if (this.bridgeUrl && this.bridgeUrl !== this.draftBridgeUrl) {
      this.draftBridgeUrl = this.bridgeUrl;
    }
    if (this.bridgeToken && this.bridgeToken !== this.draftBridgeToken) {
      this.draftBridgeToken = this.bridgeToken;
    }
  }

  private async refreshQPushDeviceStatus(): Promise<void> {
    if (!this.qidSignedIn) {
      this.qpushStatus = null;
      return;
    }
    this.qpushStatus = await QidPushService.fetchQPushStatus();
  }

  private async signInQid(): Promise<void> {
    if (this.qidBusy) return;
    this.qidBusy = true;
    this.qidStatusNote = ui('正在打开 QID 认证…', this.locale);
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const sess = await QidPushService.signIn(context);
      if (sess) {
        this.qidStatusNote = ui('QID 登录成功，已自动检查 Q Push 与软总线多端同步', this.locale);
        this.getUIContext().getPromptAction().showToast({ message: ui('QID 登录成功', this.locale) });
        await this.refreshQPushDeviceStatus();
        await SoftBusSettingsSync.startIfEligible(context, true);
        if (this.bridgeUrl) {
          await this.fetchCloudAccountsViaQid(true);
        }
        if (this.bridgeUrl && this.bridgeToken) {
          await this.testBridgeConnection(false);
        }
      } else {
        this.qidStatusNote = ui('已取消或登录超时，请重试', this.locale);
      }
    } catch (err) {
      this.qidStatusNote = (err as Error)?.message || ui('QID 登录失败', this.locale);
    } finally {
      this.qidBusy = false;
    }
  }

  private async signOutQid(): Promise<void> {
    if (this.qidBusy) return;
    this.qidBusy = true;
    try {
      SoftBusSettingsSync.stop();
      await QidPushService.signOut(this.bridgeUrl, this.bridgeToken);
      this.qpushStatus = null;
      this.qidStatusNote = ui('已退出 QID 登录', this.locale);
      this.getUIContext().getPromptAction().showToast({ message: ui('已退出 QID 登录', this.locale) });
      if (this.bridgeUrl && this.bridgeToken) {
        await this.testBridgeConnection(false);
      }
    } catch (_) {
      this.getUIContext().getPromptAction().showToast({ message: ui('退出 QID 失败', this.locale) });
    } finally {
      this.qidBusy = false;
    }
  }

  private async toggleSoftBusSync(enabled: boolean): Promise<void> {
    if (this.softBusBusy) return;
    this.softBusBusy = true;
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const active = await SoftBusSettingsSync.setSyncEnabled(context, enabled);
      this.getUIContext().getPromptAction().showToast({
        message: enabled
          ? (active ? ui('已开启软总线多端设置同步', this.locale) : ui('请授予多设备协同权限以开启软总线同步', this.locale))
          : ui('已关闭软总线多端设置同步', this.locale)
      });
    } catch (_) {
      this.getUIContext().getPromptAction().showToast({ message: ui('切换软总线同步失败', this.locale) });
    } finally {
      this.softBusBusy = false;
    }
  }

  private async toggleSoftBusBridgeSync(enabled: boolean): Promise<void> {
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      await SoftBusSettingsSync.setBridgeSyncEnabled(context, enabled);
    } catch (_) {}
  }

  private async triggerSoftBusManualSync(pushLocalFirst: boolean): Promise<void> {
    if (this.softBusBusy) return;
    this.softBusBusy = true;
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const msg = await SoftBusSettingsSync.syncNow(context, pushLocalFirst);
      this.getUIContext().getPromptAction().showToast({ message: msg });
    } catch (_) {
      this.getUIContext().getPromptAction().showToast({ message: ui('软总线同步失败，请稍后重试', this.locale) });
    } finally {
      this.softBusBusy = false;
    }
  }

  private refreshSoftBusPeers(): void {
    const peers = SoftBusSettingsSync.refreshTrustedPeers();
    this.getUIContext().getPromptAction().showToast({
      message: peers.length > 0
        ? `发现 ${peers.length} 台在线鸿蒙可信终端`
        : ui('暂未发现附近在线的鸿蒙可信设备', this.locale)
    });
  }

  private async toggleQPushAuto(enabled: boolean): Promise<void> {
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      await QidPushService.setAutoPushEnabled(context, enabled);
      const cleanUrl = normalizeBridgeUrl(this.bridgeUrl);
      const cleanTok = this.bridgeToken.trim();
      if (cleanUrl && cleanTok.length >= 16) {
        await saveBridgeSettings(context, { pushEnabled: enabled, pushProvider: 'qpush' });
        if (enabled && this.qidSignedIn) {
          await QidPushService.syncToConfiguredBridgeSilently(true, cleanUrl, cleanTok);
        } else {
          await this.bridgeClient.savePushConfig({
            enabled,
            provider: 'qpush',
            qpushMode: 'auto',
            qpushBase: 'https://push.qabc.net',
            qpushKey: this.bridgeQpushKey,
            pollIntervalSec: 60,
            notifyMentionsReplies: true,
            notifyLikesReposts: false,
            notifyFollows: true,
            notifyDms: true
          }, cleanUrl, cleanTok);
        }
        await this.testBridgeConnection(false);
      }
      this.getUIContext().getPromptAction().showToast({
        message: enabled ? ui('已开启 X 自动推送至 Q Push', this.locale) : ui('已暂停 X 自动推送', this.locale)
      });
    } catch (_) {
      this.getUIContext().getPromptAction().showToast({ message: ui('保存推送开关失败', this.locale) });
    }
  }

  private async authorizeVpsLongLivedQPush(): Promise<void> {
    if (this.qidVpsBusy) return;
    const cleanUrl = normalizeBridgeUrl(this.draftBridgeUrl || this.bridgeUrl);
    const cleanTok = (this.draftBridgeToken || this.bridgeToken).trim();
    if (!cleanUrl || cleanTok.length < 16) {
      this.getUIContext().getPromptAction().showToast({ message: ui('请先配置私人中继服务器（VPS）', this.locale) });
      return;
    }
    this.qidVpsBusy = true;
    this.qidStatusNote = ui('正在为 VPS 获取独立 30 天自动续期 Q Push 授权…', this.locale);
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const ok = await QidPushService.authorizeVpsLongLivedPush(context, cleanUrl, cleanTok);
      if (ok) {
        await saveBridgeSettings(context, { pushEnabled: true, pushProvider: 'qpush' });
        this.draftPushEnabled = true;
        this.draftPushProvider = 'qpush';
        this.qidStatusNote = ui('VPS 已获得 30 天自动续期 Q Push 授权，后台将自动推送新 X 通知与私信', this.locale);
        this.getUIContext().getPromptAction().showToast({ message: ui('VPS 长期 Q Push 授权成功', this.locale) });
        await this.testBridgeConnection(false);
      } else {
        this.qidStatusNote = ui('未完成 VPS 授权，请重试', this.locale);
      }
    } catch (err) {
      this.qidStatusNote = (err as Error)?.message || ui('VPS 授权失败', this.locale);
    } finally {
      this.qidVpsBusy = false;
    }
  }

  private async triggerDirectQPushTest(): Promise<void> {
    if (this.qpushTestBusy) return;
    this.qpushTestBusy = true;
    try {
      const res = await QidPushService.sendDirectPush(
        'Qwitter · Q Push 测试',
        ui('QID 与 Q Push 已成功连通！点击通知可直达 Qwitter 通知页。', this.locale),
        'qwitter://notifications',
        'qwitter',
        'IM'
      );
      this.qidStatusNote = res.message;
      this.getUIContext().getPromptAction().showToast({ message: res.message });
    } finally {
      this.qpushTestBusy = false;
    }
  }

  private pushProviderOptions(): SelectOption[] {
    return [
      { value: 'Q Push' },
      { value: 'MeoW' },
      { value: 'Webhook' }
    ];
  }

  private pushProviderIndex(): number {
    if (this.draftPushProvider === 'meow') return 1;
    if (this.draftPushProvider === 'webhook') return 2;
    return 0;
  }

  private pushProviderByIndex(idx: number): string {
    if (idx === 1) return 'meow';
    if (idx === 2) return 'webhook';
    return 'qpush';
  }

  private effectiveRemoteApiVersion(): string {
    return (this.bridgeInfo?.version || this.remoteApiVersion || '').trim();
  }

  private hasBridgeApiUpdate(): boolean {
    const ver = this.effectiveRemoteApiVersion();
    return ver ? isBridgeApiUpgradeAvailable(ver, BUNDLED_BRIDGE_API_VERSION) : this.apiUpdateAvailable;
  }

  private isServerOtaCapable(): boolean {
    return Boolean(this.bridgeInfo?.otaCapable || this.bridgeOtaCapable);
  }

  private hasAnySavedSshInfo(): boolean {
    return hasSavedVpsSshCredentials(this.savedSshHost, this.savedSshUser, this.savedSshPassword);
  }

  private async saveSshServerInfo(): Promise<void> {
    const host = this.draftSshHost.trim();
    const user = this.draftSshUser.trim() || 'root';
    const pwd = this.draftSshPassword;
    if (!hasSavedVpsSshCredentials(host, user, pwd)) {
      this.apiUpgradeOk = false;
      this.apiUpgradeNote = ui('请完整填写 VPS SSH IP（可选 :端口）、用户名与密码', this.locale);
      return;
    }
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      await saveBridgeSettings(context, {
        sshHost: host,
        sshUser: user,
        sshPassword: pwd,
        sshSaveCreds: true
      });
      this.showSshEditor = false;
      this.apiUpgradeOk = true;
      this.apiUpgradeNote = ui('✓ 已在本机保存备用 SSH 信息（后续无需重复填写）', this.locale);
      this.getUIContext().getPromptAction().showToast({ message: ui('已保存服务器 SSH 信息', this.locale) });
    } catch (_) {
      this.apiUpgradeOk = false;
      this.apiUpgradeNote = ui('保存 SSH 信息失败', this.locale);
    }
  }

  private async clearSshServerInfo(): Promise<void> {
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      await clearSavedBridgeSshCredentials(context);
      this.draftSshHost = '';
      this.draftSshUser = 'root';
      this.draftSshPassword = '';
      this.showSshEditor = false;
      this.apiUpgradeOk = true;
      this.apiUpgradeNote = ui('已清除本机保存的 SSH 信息', this.locale);
      this.getUIContext().getPromptAction().showToast({ message: ui('已清除 SSH 服务器信息', this.locale) });
    } catch (_) {}
  }

  private async triggerBridgeApiUpgrade(forceSsh: boolean = false): Promise<void> {
    if (this.apiUpgrading) return;
    const cleanUrl = normalizeBridgeUrl(this.draftBridgeUrl || this.bridgeUrl);
    const cleanTok = (this.draftBridgeToken || this.bridgeToken).trim();
    const host = (this.draftSshHost || this.savedSshHost).trim();
    const user = (this.draftSshUser || this.savedSshUser || 'root').trim() || 'root';
    const pwd = this.draftSshPassword || this.savedSshPassword;
    const hasSsh = hasSavedVpsSshCredentials(host, user, pwd);
    const canCloudOta = !forceSsh && this.isServerOtaCapable() && cleanUrl.length > 0 && cleanTok.length >= 16;

    if (!canCloudOta && !hasSsh) {
      this.showApiUpgradePanel = true;
      this.showSshEditor = true;
      this.apiUpgradeOk = false;
      this.apiUpgradeNote = ui('当前服务端尚未开启云端热更新，请在下方填写一次本机 SSH 信息以完成升级，升级后永久支持免 SSH 云端自动热更', this.locale);
      return;
    }

    this.apiUpgrading = true;
    this.apiUpgradeOk = false;
    this.apiUpgradeNote = '';
    this.apiUpgradeStage = canCloudOta
      ? ui('正在通过云端 API 免 SSH 上传最新版代码…', this.locale)
      : ui('正在连接服务器并上传内置最新版服务端代码…', this.locale);
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      let needSshFallback = !canCloudOta;
      let outVersion = '';

      // Priority 1: Cloud API OTA (POST /api/v1/system/upgrade, zero SSH!)
      if (canCloudOta) {
        const bundleBytes = await context.resourceManager.getRawFileContent('qwitter-bridge.tar.gz');
        const otaRes = await this.bridgeClient.upgradeViaCloudApi(
          bundleBytes,
          cleanUrl,
          cleanTok,
          (msg: string) => { this.apiUpgradeStage = msg; }
        );
        if (otaRes.ok) {
          outVersion = otaRes.toVersion || BUNDLED_BRIDGE_API_VERSION;
          needSshFallback = false;
        } else if (otaRes.requiresDockerRebuild && hasSsh) {
          this.apiUpgradeStage = ui('检测到依赖变更，自动切换本机 SSH 重建容器…', this.locale);
          needSshFallback = true;
        } else {
          if (otaRes.requiresDockerRebuild) {
            this.showSshEditor = true;
          }
          this.apiUpgradeOk = false;
          this.apiUpgradeNote = otaRes.error || ui('云端热更新失败', this.locale);
          return;
        }
      }

      // Priority 2: SSH fallback
      if (needSshFallback) {
        const out = await upgradeBridgeServiceViaSsh(context, host, user, pwd, (line: string) => {
          const clean = (line || '').trim();
          if (clean.includes('[STEP]')) {
            this.apiUpgradeStage = clean.replace(/^.*\[STEP\]\s*/, '');
          }
        });
        if (!out.ok) {
          this.apiUpgradeOk = false;
          this.apiUpgradeNote = out.error || ui('升级失败，请检查本机 SSH 凭据后重试', this.locale);
          return;
        }
        await saveBridgeSettings(context, {
          sshHost: host,
          sshUser: user,
          sshPassword: pwd,
          sshSaveCreds: true
        });
        this.showSshEditor = false;
        outVersion = out.version || BUNDLED_BRIDGE_API_VERSION;
      }

      this.apiUpgradeStage = ui('正在验证服务端新版本状态…', this.locale);
      await this.testBridgeConnection(false);
      const newVer = this.effectiveRemoteApiVersion() || outVersion || BUNDLED_BRIDGE_API_VERSION;
      this.apiUpgradeOk = true;
      this.apiUpgradeNote = canCloudOta && !needSshFallback
        ? `✓ 已通过云端 API 免 SSH 热更新至 v${newVer}`
        : `✓ 服务端 API 已无损升级至 v${newVer}`;
      this.getUIContext().getPromptAction().showToast({ message: `✓ 服务端 API 已升级至 v${newVer}` });
    } catch (err) {
      this.apiUpgradeOk = false;
      this.apiUpgradeNote = (err as Error)?.message || ui('升级服务端 API 发生异常', this.locale);
    } finally {
      this.apiUpgrading = false;
      this.apiUpgradeStage = '';
    }
  }

  private async toggleBridgeEnabled(enabled: boolean): Promise<void> {
    const cleanUrl = normalizeBridgeUrl(this.draftBridgeUrl || this.bridgeUrl);
    const cleanTok = (this.draftBridgeToken || this.bridgeToken).trim();
    if (enabled && (!cleanUrl || cleanTok.length < 16)) {
      this.getUIContext().getPromptAction().showToast({
        message: ui('请先填写有效的服务器地址和访问令牌', this.locale)
      });
      return;
    }
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      await saveBridgeSettings(context, {
        enabled,
        serverUrl: cleanUrl,
        token: cleanTok
      });
      this.getUIContext().getPromptAction().showToast({
        message: enabled ? ui('已切换至私人中继服务器模式', this.locale) : ui('已切回本地直连模式', this.locale)
      });
    } catch (_) {
      this.getUIContext().getPromptAction().showToast({ message: ui('保存中继设置失败', this.locale) });
    }
  }

  private async toggleBridgeProxyMedia(proxyMedia: boolean): Promise<void> {
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      await saveBridgeSettings(context, { proxyMedia });
    } catch (_) {
      this.getUIContext().getPromptAction().showToast({ message: ui('保存中继设置失败', this.locale) });
    }
  }

  private async testBridgeConnection(saveFirst: boolean): Promise<void> {
    if (this.bridgeBusy) return;
    const cleanUrl = normalizeBridgeUrl(this.draftBridgeUrl);
    const cleanTok = this.draftBridgeToken.trim();
    if (!cleanUrl || cleanTok.length < 16) {
      this.bridgeStatusOk = false;
      this.bridgeStatusNote = ui('请填写完整的服务器地址（http/https）和至少 16 位访问令牌', this.locale);
      return;
    }
    this.bridgeBusy = true;
    this.bridgeNeedLocalLogin = false;
    try {
      if (saveFirst) {
        const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
        await saveBridgeSettings(context, { serverUrl: cleanUrl, token: cleanTok });
      }
      const info = await this.bridgeClient.testStatus(cleanUrl, cleanTok);
      this.bridgeInfo = info;
      this.bridgeAccounts = info.accounts || [];
      this.bridgeStatusOk = info.ok;
      if (info.version) {
        AppStorage.setOrCreate(BRIDGE_REMOTE_API_VERSION_KEY, info.version);
        AppStorage.setOrCreate(BRIDGE_OTA_CAPABLE_KEY, info.otaCapable);
        const needUp = isBridgeApiUpgradeAvailable(info.version, BUNDLED_BRIDGE_API_VERSION);
        AppStorage.setOrCreate(BRIDGE_API_UPDATE_AVAILABLE_KEY, needUp);
        if (needUp) {
          this.showApiUpgradePanel = true;
        }
        if (info.otaCapable) {
          this.showSshEditor = false;
        }
      }
      if (info.ok && saveFirst) {
        this.showServerConfigEditor = false;
      }
      const acctCount = this.bridgeAccounts.length;
      const acct = info.signedIn ? ('@' + (info.handle || 'x')) : ui('未登录 X', this.locale);
      const httpsTag = info.httpsConfigured ? ('HTTPS · ' + info.domain) : (cleanUrl.startsWith('https://') ? 'HTTPS' : 'IP 模式');
      const qidTag = info.qidHasRefreshToken
        ? 'Q Push 30天续期'
        : (info.qidConnected ? 'Q Push 已绑定' : (info.qpushConfigured ? 'Q Push Key' : '推送未开启'));
      this.bridgeStatusNote = `${httpsTag} · ${acct}${acctCount > 1 ? `（共 ${acctCount} 个账号）` : ''} · DB ${info.dbSizeMb} MB · ${qidTag}`;
      if (saveFirst) {
        this.getUIContext().getPromptAction().showToast({ message: ui('VPS 连接测试通过', this.locale) });
      }
    } catch (err) {
      this.bridgeInfo = null;
      this.bridgeStatusOk = false;
      this.bridgeStatusNote = (err as Error)?.message || ui('无法连接到中继服务器', this.locale);
    } finally {
      this.bridgeBusy = false;
    }
  }

  private async fetchCloudAccountsViaQid(silent: boolean = false): Promise<void> {
    if (this.accountsLoading) return;
    const cleanUrl = normalizeBridgeUrl(this.draftBridgeUrl || this.bridgeUrl);
    if (!cleanUrl) {
      if (!silent) {
        this.qidCloudAccountsNote = ui('请先配置私人中继服务器地址', this.locale);
      }
      return;
    }
    this.accountsLoading = true;
    try {
      const res = await QidPushService.fetchCloudXAccounts(cleanUrl, (this.draftBridgeToken || this.bridgeToken).trim());
      if (res.ok) {
        this.bridgeAccounts = res.accounts;
        const modeLabel = res.authMethod === 'qid' ? 'QID 鉴权' : 'Bridge 令牌';
        this.qidCloudAccountsNote = res.accounts.length > 0
          ? `✓ 已通过 ${modeLabel} 读取 ${res.accounts.length} 个云端 X 账号`
          : `✓ 已通过 ${modeLabel} 连通私人云端（暂未添加 X 账号）`;
        if (!silent) {
          this.getUIContext().getPromptAction().showToast({ message: this.qidCloudAccountsNote });
        }
      } else {
        this.qidCloudAccountsNote = res.error || ui('读取云端 X 账号失败', this.locale);
        if (!silent) {
          this.getUIContext().getPromptAction().showToast({ message: this.qidCloudAccountsNote });
        }
      }
    } finally {
      this.accountsLoading = false;
    }
  }

  private confirmRemoveBridgeAccount(acc: BridgeAccountInfo): void {
    const label = acc.handle ? ('@' + acc.handle) : acc.accountId;
    try {
      this.getUIContext().showAlertDialog({
        title: ui('移除云端账号', this.locale),
        message: ui('确定从私人 VPS 移除 {0} 吗？该账号在云端的缓存与登录态将被清除，不影响其他已托管账号。', this.locale, label),
        autoCancel: true,
        primaryButton: { value: ui('取消', this.locale), action: () => {} },
        secondaryButton: {
          value: ui('确认移除', this.locale),
          fontColor: '#F4212E',
          action: () => {
            this.onRemoveBridgeAccount(acc.accountId);
            setTimeout(() => { this.testBridgeConnection(false); }, 650);
          }
        }
      });
    } catch (_) {
      this.onRemoveBridgeAccount(acc.accountId);
      setTimeout(() => { this.testBridgeConnection(false); }, 650);
    }
  }

  private displayBridgeHost(): string {
    const raw = normalizeBridgeUrl(this.draftBridgeUrl || this.bridgeUrl);
    if (!raw) return ui('尚未配置服务器', this.locale);
    return raw.replace(/^https?:\/\//i, '');
  }

  private maskedBridgeToken(): string {
    const tok = (this.draftBridgeToken || this.bridgeToken).trim();
    if (!tok) return ui('未填写', this.locale);
    if (tok.length <= 10) return '••••••';
    return tok.slice(0, 6) + '••••' + tok.slice(-4);
  }

  private hasConfiguredBridgeServer(): boolean {
    const cleanUrl = normalizeBridgeUrl(this.draftBridgeUrl || this.bridgeUrl);
    const cleanTok = (this.draftBridgeToken || this.bridgeToken).trim();
    return cleanUrl.length > 0 && cleanTok.length >= 16;
  }

  private copyPlainText(content: string, toastMsg: string): void {
    if (!content) return;
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, content);
      pasteboard.getSystemPasteboard().setData(data).then(() => {
        this.getUIContext().getPromptAction().showToast({ message: toastMsg });
      }).catch(() => {});
    } catch (_) {}
  }

  private formatTokenTime(ms: number): string {
    if (!ms || ms <= 0) return '';
    const d = new Date(ms);
    const mm = (d.getMonth() + 1).toString().padStart(2, '0');
    const dd = d.getDate().toString().padStart(2, '0');
    const hh = d.getHours().toString().padStart(2, '0');
    const mi = d.getMinutes().toString().padStart(2, '0');
    return `${mm}-${dd} ${hh}:${mi}`;
  }

  private formatClientTokenError(err: Error | undefined): string {
    const msg = (err?.message || '').trim();
    if (msg.includes('HTTP 404') || msg === 'not_found') {
      return `当前 VPS 服务端版本较旧，请先在下方点击「云端热更新至 v${BUNDLED_BRIDGE_API_VERSION}」后再生成新令牌`;
    }
    return msg || ui('操作失败，请稍后重试', this.locale);
  }

  private async loadClientTokens(silent: boolean = false): Promise<void> {
    if (this.clientTokensBusy) return;
    const cleanUrl = normalizeBridgeUrl(this.draftBridgeUrl || this.bridgeUrl);
    const cleanTok = (this.draftBridgeToken || this.bridgeToken).trim();
    if (!cleanUrl || cleanTok.length < 16 || !this.qidSignedIn) return;
    this.clientTokensBusy = true;
    if (!silent) {
      this.clientTokensNote = '';
      this.clientTokensError = false;
    }
    try {
      if (this.bridgeInfo && !this.bridgeInfo.qidConnected) {
        await QidPushService.syncToConfiguredBridgeSilently(false, cleanUrl, cleanTok);
      }
      const res = await this.bridgeClient.listClientTokens(cleanUrl, cleanTok);
      if (res.ok) {
        this.clientTokens = res.tokens;
        this.currentClientTokenId = res.currentTokenId;
      }
    } catch (err) {
      if (!silent) {
        this.clientTokensError = true;
        this.clientTokensNote = this.formatClientTokenError(err as Error);
      }
    } finally {
      this.clientTokensBusy = false;
    }
  }

  private async generateNewClientToken(): Promise<void> {
    if (this.clientTokensBusy) return;
    const cleanUrl = normalizeBridgeUrl(this.draftBridgeUrl || this.bridgeUrl);
    const cleanTok = (this.draftBridgeToken || this.bridgeToken).trim();
    if (!cleanUrl || cleanTok.length < 16) {
      this.clientTokensError = true;
      this.clientTokensNote = ui('请先配置有效的服务器地址与访问令牌', this.locale);
      return;
    }
    if (!this.qidSignedIn) {
      this.clientTokensError = true;
      this.clientTokensNote = ui('请先登录 QID 账户，仅允许为同一个 QID 下的其他终端生成令牌', this.locale);
      return;
    }
    this.clientTokensBusy = true;
    this.clientTokensError = false;
    this.clientTokensNote = '';
    try {
      if (!this.bridgeInfo || !this.bridgeInfo.qidConnected) {
        await QidPushService.syncToConfiguredBridgeSilently(false, cleanUrl, cleanTok);
      }
      const res = await this.bridgeClient.createClientToken(this.draftTokenLabel, cleanUrl, cleanTok);
      if (!res.ok || !res.token) {
        this.clientTokensError = true;
        this.clientTokensNote = res.error || ui('生成新令牌失败', this.locale);
        return;
      }
      this.newlyGeneratedToken = res.token;
      this.newlyGeneratedTokenLabel = res.item?.label || this.draftTokenLabel.trim() || ui('其他终端', this.locale);
      this.draftTokenLabel = '';
      this.clientTokens = res.tokens;
      this.clientTokensError = false;
      this.clientTokensNote = ui('✓ 已生成新令牌（仅允许登录同一个 QID 的 Qwitter 终端接入）', this.locale);
      this.getUIContext().getPromptAction().showToast({ message: ui('已生成新终端令牌', this.locale) });
    } catch (err) {
      this.clientTokensError = true;
      this.clientTokensNote = this.formatClientTokenError(err as Error);
    } finally {
      this.clientTokensBusy = false;
    }
  }

  private confirmRevokeClientToken(item: BridgeClientTokenItem): void {
    try {
      this.getUIContext().showAlertDialog({
        title: ui('吊销终端令牌', this.locale),
        message: ui('确定吊销「{0}」的访问令牌吗？吊销后该终端将立即失去此 VPS 的访问权限，不影响本机及其他终端。', this.locale, item.label),
        autoCancel: true,
        primaryButton: { value: ui('取消', this.locale), action: () => {} },
        secondaryButton: {
          value: ui('确认吊销', this.locale),
          fontColor: '#F4212E',
          action: () => { this.revokeClientTokenNow(item.id); }
        }
      });
    } catch (_) {
      this.revokeClientTokenNow(item.id);
    }
  }

  private async revokeClientTokenNow(tokenId: string): Promise<void> {
    if (this.clientTokensBusy || !tokenId) return;
    const cleanUrl = normalizeBridgeUrl(this.draftBridgeUrl || this.bridgeUrl);
    const cleanTok = (this.draftBridgeToken || this.bridgeToken).trim();
    if (!cleanUrl || cleanTok.length < 16) return;
    this.clientTokensBusy = true;
    this.clientTokensError = false;
    try {
      const next = await this.bridgeClient.revokeClientToken(tokenId, cleanUrl, cleanTok);
      this.clientTokens = next;
      this.clientTokensNote = ui('✓ 已吊销该终端令牌', this.locale);
      this.getUIContext().getPromptAction().showToast({ message: ui('令牌已吊销', this.locale) });
    } catch (err) {
      this.clientTokensError = true;
      this.clientTokensNote = this.formatClientTokenError(err as Error);
    } finally {
      this.clientTokensBusy = false;
    }
  }

  private isBridgeAccountActive(acc: BridgeAccountInfo): boolean {
    const cur = (this.handle || this.bridgeActiveAccount || this.bridgeInfo?.handle || '').replace(/^@+/, '').toLowerCase();
    if (!cur) return acc.isDefault;
    return acc.handle.toLowerCase() === cur || acc.accountId.toLowerCase() === cur;
  }

  private pushSummaryText(): string {
    if (!this.draftPushEnabled) return ui('未开启', this.locale);
    if (this.draftPushProvider === 'meow') return '已开启 · MeoW';
    if (this.draftPushProvider === 'webhook') return '已开启 · Webhook';
    if (this.bridgeInfo?.qidHasRefreshToken) return '已开启 · Q Push（30天自动续期）';
    if (this.qidSignedIn || this.bridgeInfo?.qidConnected) return '已开启 · Q Push（QID）';
    return '已开启 · Q Push';
  }

  private async syncBridgeSession(): Promise<void> {
    if (this.bridgeSyncing) return;
    const cleanUrl = normalizeBridgeUrl(this.draftBridgeUrl || this.bridgeUrl);
    const cleanTok = (this.draftBridgeToken || this.bridgeToken).trim();
    if (!cleanUrl || cleanTok.length < 16) {
      this.bridgeStatusOk = false;
      this.bridgeStatusNote = ui('请先填写服务器地址和访问令牌', this.locale);
      return;
    }
    this.bridgeSyncing = true;
    this.bridgeNeedLocalLogin = false;
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      await saveBridgeSettings(context, { serverUrl: cleanUrl, token: cleanTok });
      // Pass empty handle hint so VPS resolves the true X identity of the current WebView cookies cleanly!
      const res = await this.bridgeClient.syncCookiesFromWebView('', '', '', cleanUrl, cleanTok);
      if (!res.ok) {
        this.bridgeStatusOk = false;
        this.bridgeStatusNote = res.error || ui('同步 X 登录态失败', this.locale);
        if (this.bridgeStatusNote.includes('尚未登录')) {
          this.bridgeNeedLocalLogin = true;
        }
        return;
      }
      this.bridgeStatusOk = true;
      this.bridgeStatusNote = `${ui('已同步登录态', this.locale)} @${res.handle || this.handle || 'x'} · ${ui('已预抓推文', this.locale)} ${res.seededPosts}`;
      this.onBridgeSessionSynced(res.handle, res.name, res.avatar);
      this.getUIContext().getPromptAction().showToast({ message: ui('X 登录态已同步到 VPS', this.locale) });
      await this.testBridgeConnection(false);
    } catch (err) {
      this.bridgeStatusOk = false;
      this.bridgeStatusNote = (err as Error)?.message || ui('同步 X 登录态失败', this.locale);
    } finally {
      this.bridgeSyncing = false;
    }
  }

  private currentPushPayload(): BridgePushConfigPayload {
    return {
      enabled: this.draftPushEnabled,
      provider: this.draftPushProvider,
      qpushMode: 'auto',
      qpushBase: 'https://push.qabc.net',
      qpushKey: this.draftQpushKey.trim(),
      meowNick: this.draftMeowNick.trim(),
      webhookUrl: this.draftWebhookUrl.trim(),
      pollIntervalSec: 60,
      notifyMentionsReplies: this.draftPushReplies,
      notifyLikesReposts: this.draftPushLikes,
      notifyFollows: this.draftPushFollows,
      notifyDms: this.draftPushDms
    };
  }

  private async saveBridgePushToServer(): Promise<void> {
    if (this.bridgePushBusy) return;
    const cleanUrl = normalizeBridgeUrl(this.draftBridgeUrl || this.bridgeUrl);
    const cleanTok = (this.draftBridgeToken || this.bridgeToken).trim();
    if (!cleanUrl || cleanTok.length < 16) {
      this.getUIContext().getPromptAction().showToast({ message: ui('请先配置并测试 VPS 连接', this.locale) });
      return;
    }
    this.bridgePushBusy = true;
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      await saveBridgeSettings(context, {
        pushEnabled: this.draftPushEnabled,
        pushProvider: this.draftPushProvider,
        qpushKey: this.draftQpushKey.trim(),
        meowNick: this.draftMeowNick.trim(),
        webhookUrl: this.draftWebhookUrl.trim()
      });
      await this.bridgeClient.savePushConfig(this.currentPushPayload(), cleanUrl, cleanTok);
      this.getUIContext().getPromptAction().showToast({ message: ui('推送配置已同步到 VPS', this.locale) });
    } catch (err) {
      this.getUIContext().getPromptAction().showToast({
        message: (err as Error)?.message || ui('推送配置保存失败', this.locale)
      });
    } finally {
      this.bridgePushBusy = false;
    }
  }

  private async triggerBridgeTestPush(): Promise<void> {
    if (this.bridgePushBusy) return;
    const cleanUrl = normalizeBridgeUrl(this.draftBridgeUrl || this.bridgeUrl);
    const cleanTok = (this.draftBridgeToken || this.bridgeToken).trim();
    if (!cleanUrl || cleanTok.length < 16) {
      this.getUIContext().getPromptAction().showToast({ message: ui('请先配置 VPS 连接', this.locale) });
      return;
    }
    this.bridgePushBusy = true;
    try {
      const res = await this.bridgeClient.sendTestPush(this.currentPushPayload(), cleanUrl, cleanTok);
      this.getUIContext().getPromptAction().showToast({
        message: res === 'ok' ? ui('测试推送已发送', this.locale) : (ui('测试推送失败', this.locale) + ': ' + res)
      });
    } catch (err) {
      this.getUIContext().getPromptAction().showToast({
        message: (err as Error)?.message || ui('测试推送失败', this.locale)
      });
    } finally {
      this.bridgePushBusy = false;
    }
  }

  private languageOptions(forPosts: boolean): SelectOption[] {
    const first = forPosts ? ui('关闭翻译', this.locale) : ui('自动（跟随设备语言）', this.locale);
    return [{ value: first },
      ...APP_LANGUAGES.slice(1).map((language: AppLanguage): SelectOption => ({ value: language.name }))];
  }

  private selectedLanguage(forPosts: boolean): number {
    const value = forPosts ? this.translationLanguage : this.appLanguage;
    return Math.max(0, APP_LANGUAGES.findIndex((language: AppLanguage) => language.tag === value));
  }

  private async chooseLanguage(forPosts: boolean, index: number): Promise<void> {
    if (this.savingLanguage || !APP_LANGUAGES[index] || index === this.selectedLanguage(forPosts)) return;
    this.savingLanguage = true;
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      await saveLanguage(context, forPosts, forPosts && index === 0 ? '' : APP_LANGUAGES[index].tag);
    } catch (_) {
      this.getUIContext().getPromptAction().showToast({ message: ui('暂时无法保存语言设置', this.locale) });
    } finally {
      this.savingLanguage = false;
    }
  }

  private showLocalSetting(labels: string[]): boolean {
    const query = this.filter.trim().toLowerCase();
    return this.root && (!query || labels.some((label: string) =>
      label.length > 0 && ui(label, this.locale).toLowerCase().includes(query)));
  }

  @Builder
  sectionLabel(label: string) {
    Text(ui(label, this.locale)).fontSize(13).fontWeight(FontWeight.Medium).fontColor(MUTED)
      .width('100%').padding({ left: 22, right: 18, top: 16, bottom: 4 })
  }

  @Builder
  localLink(label: string, route: string, icon: Resource) {
    Row({ space: 14 }) {
      Image(icon).width(21).height(21).draggable(false)
      Text(ui(label, this.locale)).fontSize(16).fontColor(INK).fontWeight(FontWeight.Medium).layoutWeight(1)
      SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(15).fontColor([MUTED]).opacity(0.65)
    }.width('100%').constraintSize({ minHeight: 52 }).padding({ left: 22, right: 18 })
      .accessibilityText(ui(label, this.locale)).onClick(() => this.onOpen(label, route))
  }

  private qualityOptions(video: boolean): SelectOption[] {
    const labels = video ? ['自动', '1080p', '720p', '480p', '360p'] : ['原图', '高清', '标准', '省流'];
    return labels.map((label: string): SelectOption => ({ value: ui(label, this.locale) }));
  }

  private selectedQuality(video: boolean): number {
    return Math.max(0, video ? VIDEO_QUALITIES.indexOf(this.videoQuality) : IMAGE_QUALITIES.indexOf(this.imageQuality));
  }

  private async chooseQuality(video: boolean, index: number): Promise<void> {
    if (this.savingQuality || index === this.selectedQuality(video)) return;
    this.savingQuality = true;
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      await saveMediaQuality(context, video, index);
    } catch (_) {
      this.getUIContext().getPromptAction().showToast({ message: ui('暂时无法保存画质设置', this.locale) });
    } finally {
      this.savingQuality = false;
    }
  }

  private materialOptions(): SelectOption[] {
    return ['超薄', '薄', '标准', '厚', '超厚'].map((label: string): SelectOption => ({ value: ui(label, this.locale) }));
  }

  private async chooseAccent(color: string): Promise<void> {
    if (this.savingAppearance || color === this.accent) return;
    this.savingAppearance = true;
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      await saveAccent(context, color);
    } catch (_) {
      this.getUIContext().getPromptAction().showToast({ message: ui('暂时无法保存外观设置', this.locale) });
    } finally {
      this.savingAppearance = false;
    }
  }

  @Builder
  accentPicker() {
    Column({ space: 8 }) {
      Text(ui('主题色', this.locale)).fontSize(16).fontColor(INK)
      GridRow({ columns: 2, gutter: 8 }) {
        ForEach(ACCENT_CHOICES, (choice: AccentChoice) => {
          GridCol() {
            Button({ type: ButtonType.Normal }) {
              Row({ space: 8 }) {
                Stack({ alignContent: Alignment.Center }) {
                  Circle().width(30).height(30).fill(choice.color)
                  if (this.accent === choice.color) {
                    SymbolGlyph($r('sys.symbol.checkmark')).fontSize(16).fontColor([accentForeground(choice.color)])
                  }
                }.width(30).height(30)
                Text(ui(choice.name, this.locale)).fontSize(14).fontColor(INK).layoutWeight(1)
              }.width('100%').padding({ left: 4, right: 4 })
            }.width('100%').constraintSize({ minHeight: 44 }).padding(0).backgroundColor(Color.Transparent)
              .enabled(!this.savingAppearance).accessibilityText(ui(choice.name, this.locale))
              .accessibilitySelected(this.accent === choice.color).onClick(() => this.chooseAccent(choice.color))
          }
        }, (choice: AccentChoice) => choice.color)
      }.width('100%')
    }.width('100%').alignItems(HorizontalAlign.Start).padding({ left: 22, right: 18, top: 10, bottom: 10 })
  }

  private heightOptions(): SelectOption[] {
    return TAB_HEIGHTS.map((height: number): SelectOption => ({ value: height.toString() + ' vp' }));
  }

  private async chooseTabLayout(height: number, labels: boolean): Promise<void> {
    if (this.savingAppearance || (height === this.tabHeight && labels === this.tabLabels)) return;
    this.savingAppearance = true;
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      await saveTabLayout(context, height, labels);
    } catch (_) {
      this.getUIContext().getPromptAction().showToast({ message: ui('暂时无法保存外观设置', this.locale) });
    } finally {
      this.savingAppearance = false;
    }
  }

  private async chooseComposeGrip(enabled: boolean): Promise<void> {
    if (this.savingAppearance || enabled === this.gripAware) return;
    this.savingAppearance = true;
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      await saveComposeGrip(context, enabled);
    } catch (_) {
      this.getUIContext().getPromptAction().showToast({ message: ui('暂时无法保存外观设置', this.locale) });
    } finally {
      this.savingAppearance = false;
    }
  }

  private async chooseMaterial(index: number): Promise<void> {
    if (this.savingAppearance || index === this.tabMaterial) return;
    this.savingAppearance = true;
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      await saveTabMaterial(context, index);
    } catch (_) {
      this.getUIContext().getPromptAction().showToast({ message: ui('暂时无法保存外观设置', this.locale) });
    } finally {
      this.savingAppearance = false;
    }
  }

  private feedDensityLabel(density: FeedDensity): string {
    if (density === 'compact') return ui('紧凑', this.locale);
    if (density === 'relaxed') return ui('宽松', this.locale);
    return ui('默认', this.locale);
  }

  private feedDensitySummary(density: FeedDensity): string {
    if (density === 'compact') return ui('单屏可浏览更多帖子，间距更利落', this.locale);
    if (density === 'relaxed') return ui('更大留白与媒体高度，适合沉浸慢读', this.locale);
    return ui('均衡紧凑，兼顾阅读舒适与信息密度', this.locale);
  }

  private async chooseFeedDensity(density: FeedDensity): Promise<void> {
    if (this.savingAppearance || density === this.feedDensity) return;
    this.savingAppearance = true;
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      await saveFeedDensity(context, density);
    } catch (_) {
      this.getUIContext().getPromptAction().showToast({ message: ui('暂时无法保存外观设置', this.locale) });
    } finally {
      this.savingAppearance = false;
    }
  }

  @Builder
  feedDensityPreviewRow(author: string, handle: string, time: string, body: string, metrics: FeedDensityMetrics, showBottomRule: boolean) {
    Row({ space: metrics.colGap }) {
      Circle()
        .width(metrics.avatar)
        .height(metrics.avatar)
        .fill(SOFT)
        .margin({ top: metrics.padTop })
      Column({ space: metrics.contentSpace }) {
        Row({ space: 4 }) {
          Text(author)
            .fontSize(metrics.nameSize)
            .fontWeight(FontWeight.Bold)
            .fontColor(INK)
            .maxLines(1)
          Text(handle)
            .fontSize(metrics.handleSize)
            .fontColor(MUTED)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          Text(time)
            .fontSize(metrics.timeSize)
            .fontColor(MUTED)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        Text(body)
          .fontSize(metrics.bodySize)
          .lineHeight(metrics.bodyLineHeight)
          .fontColor(INK)
          .width('100%')
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })

        Row() {
          Image($r('app.media.feed_reply')).width(metrics.actionIcon).height(metrics.actionIcon).fillColor(MUTED).draggable(false)
          Image($r('app.media.feed_repost')).width(metrics.actionIcon).height(metrics.actionIcon).fillColor(MUTED).draggable(false)
          Image($r('app.media.feed_like')).width(metrics.actionIcon).height(metrics.actionIcon).fillColor(MUTED).draggable(false)
          Image($r('app.media.nav_bookmark')).width(metrics.actionSmallIcon).height(metrics.actionSmallIcon).fillColor(MUTED).draggable(false)
        }
        .width('100%')
        .height(metrics.actionHeight)
        .margin({ top: metrics.actionTop })
        .justifyContent(FlexAlign.SpaceBetween)
        .alignItems(VerticalAlign.Center)
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      .padding({ top: metrics.padTop, bottom: metrics.padBottom })
    }
    .width('100%')
    .padding({ left: metrics.padH, right: metrics.padH })
    .alignItems(VerticalAlign.Top)
    .border({ width: { bottom: showBottomRule ? 0.7 : 0 }, color: RULE })
  }

  @Builder
  feedDensityPicker() {
    Column({ space: 10 }) {
      Column({ space: 3 }) {
        Text(ui('时间线布局紧凑度', this.locale)).fontSize(16).fontColor(INK)
        Text(this.feedDensitySummary(this.feedDensity)).fontSize(13).fontColor(MUTED)
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)

      Row({ space: 6 }) {
        ForEach(FEED_DENSITIES, (density: FeedDensity) => {
          Button({ type: ButtonType.Normal }) {
            Text(this.feedDensityLabel(density))
              .fontSize(14)
              .fontWeight(this.feedDensity === density ? FontWeight.Bold : FontWeight.Medium)
              .fontColor(this.feedDensity === density ? accentForeground(this.accent) : INK)
          }
          .layoutWeight(1)
          .height(36)
          .borderRadius(10)
          .backgroundColor(this.feedDensity === density ? this.accent : Color.Transparent)
          .enabled(!this.savingAppearance)
          .accessibilityText(this.feedDensityLabel(density))
          .accessibilitySelected(this.feedDensity === density)
          .onClick(() => this.chooseFeedDensity(density))
        }, (density: FeedDensity) => density)
      }
      .width('100%')
      .padding(4)
      .borderRadius(13)
      .backgroundColor(SOFT)

      Column() {
        this.feedDensityPreviewRow(
          'Qwitter',
          '@qwitter_app',
          '2m',
          ui('单屏展示节奏与行距预览，切换紧凑度即时生效。', this.locale),
          feedDensityMetrics(this.feedDensity),
          true
        )
        this.feedDensityPreviewRow(
          'HarmonyOS',
          '@harmonyos',
          '8m',
          ui('头像尺寸、卡片上下边距与底部操作栏高度会同步调整。', this.locale),
          feedDensityMetrics(this.feedDensity),
          false
        )
      }
      .width('100%')
      .borderRadius(12)
      .clip(true)
      .backgroundColor(PAPER)
      .border({ width: 1, color: RULE })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding({ left: 22, right: 18, top: 10, bottom: 12 })
  }

  @Builder
  qualityRow(label: string, video: boolean) {
    Column({ space: 6 }) {
      Text(ui(label, this.locale)).fontSize(16).fontColor(INK)
      Select(this.qualityOptions(video)).selected(this.selectedQuality(video)).width('100%')
        .value(this.qualityOptions(video)[this.selectedQuality(video)].value)
        .enabled(!this.savingQuality).accessibilityText(ui(label, this.locale))
        .onSelect((index: number) => this.chooseQuality(video, index))
    }.width('100%').alignItems(HorizontalAlign.Start).padding({ left: 22, right: 18, top: 10, bottom: 10 })
  }

  @Builder
  languageRow(label: string, forPosts: boolean) {
    Column({ space: 6 }) {
      Text(ui(label, this.locale)).fontSize(16).fontColor(INK)
      Select(this.languageOptions(forPosts)).selected(this.selectedLanguage(forPosts)).width('100%')
        .value(this.languageOptions(forPosts)[this.selectedLanguage(forPosts)].value)
        .enabled(!this.savingLanguage).accessibilityText(ui(label, this.locale))
        .onSelect((index: number) => this.chooseLanguage(forPosts, index))
    }.width('100%').alignItems(HorizontalAlign.Start).padding({ left: 22, right: 18, top: 10, bottom: 10 })
  }

  @Builder
  vpsBridgePage() {
    Column({ space: 14 }) {
      // ── 1. Hero Connection Overview Card ────────────────────────────────
      Column({ space: 12 }) {
        Row({ space: 12 }) {
          Column({ space: 4 }) {
            Row({ space: 7 }) {
              Circle()
                .width(8)
                .height(8)
                .fill(this.bridgeStatusOk ? '#188038' : (this.bridgeEnabled ? '#D97706' : MUTED))
              Text(this.displayBridgeHost())
                .fontSize(16)
                .fontWeight(FontWeight.Bold)
                .fontColor(INK)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .flexShrink(1)
              if (this.bridgeInfo && this.bridgeInfo.version) {
                Text('v' + this.bridgeInfo.version)
                  .fontSize(11)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(this.accent)
                  .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                  .borderRadius(8)
                  .backgroundColor(PAPER)
              }
              if (this.isServerOtaCapable()) {
                Text(ui('免 SSH 热更', this.locale))
                  .fontSize(10.5)
                  .fontWeight(FontWeight.Medium)
                  .fontColor('#188038')
                  .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                  .borderRadius(8)
                  .backgroundColor('#1A188038')
              }
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)

            Text(this.bridgeEnabled
              ? ui('VPS 中继引擎运行中 · 0 后台 WebView', this.locale)
              : ui('当前为本地直连模式，开启后切换至私人 VPS', this.locale))
              .fontSize(12.5)
              .fontColor(MUTED)
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)

          Toggle({ type: ToggleType.Switch, isOn: this.bridgeEnabled })
            .selectedColor(this.accent)
            .onChange((checked: boolean) => this.toggleBridgeEnabled(checked))
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        if (this.bridgeStatusNote) {
          Row({ space: 8 }) {
            Text(this.bridgeStatusNote)
              .fontSize(12)
              .lineHeight(17)
              .fontColor(this.bridgeStatusOk ? '#188038' : '#C54A50')
              .layoutWeight(1)
            Text(this.bridgeBusy ? ui('刷新中', this.locale) : ui('刷新', this.locale))
              .fontSize(12)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.accent)
              .padding({ left: 6, top: 2, bottom: 2 })
              .onClick(() => {
                if (!this.bridgeBusy) this.testBridgeConnection(false);
              })
          }
          .width('100%')
          .padding({ left: 10, right: 10, top: 8, bottom: 8 })
          .borderRadius(10)
          .backgroundColor(PAPER)
          .alignItems(VerticalAlign.Center)
        }

        if (this.hasBridgeApiUpdate()) {
          Row({ space: 8 }) {
            Column({ space: 2 }) {
              Text(`发现服务端 API 新版本（v${this.effectiveRemoteApiVersion()} → v${BUNDLED_BRIDGE_API_VERSION}）`)
                .fontSize(12.5)
                .fontWeight(FontWeight.Bold)
                .fontColor('#B26A00')
              Text(this.apiUpgrading
                ? (this.apiUpgradeStage || ui('正在自动升级服务端 API…', this.locale))
                : (this.isServerOtaCapable()
                  ? ui('已支持云端免 SSH 热更新，点击 2 秒自动完成', this.locale)
                  : (this.hasAnySavedSshInfo()
                    ? ui('已保存本机 SSH 信息，点击即可一键无损升级', this.locale)
                    : ui('升级一次至 v1.6.2+ 后即可免 SSH 自动更新', this.locale))))
                .fontSize(11.5)
                .fontColor(MUTED)
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)

            Button(this.apiUpgrading
              ? ui('升级中…', this.locale)
              : (this.isServerOtaCapable()
                ? ui('云端热更', this.locale)
                : (this.hasAnySavedSshInfo() ? ui('立即升级', this.locale) : ui('去升级', this.locale))),
              { type: ButtonType.Capsule })
              .height(30)
              .fontSize(12)
              .fontColor(accentForeground(this.accent))
              .backgroundColor(this.accent)
              .padding({ left: 12, right: 12 })
              .enabled(!this.apiUpgrading)
              .onClick(() => {
                if (this.isServerOtaCapable() || this.hasAnySavedSshInfo()) {
                  this.triggerBridgeApiUpgrade();
                } else {
                  this.showApiUpgradePanel = true;
                  this.showSshEditor = true;
                }
              })
          }
          .width('100%')
          .padding({ left: 10, right: 10, top: 8, bottom: 8 })
          .borderRadius(10)
          .backgroundColor(PAPER)
          .alignItems(VerticalAlign.Center)
        }

        if (isIpOnlyBridgeUrl(this.draftBridgeUrl || this.bridgeUrl)) {
          Row({ space: 8 }) {
            Text(ui('当前为明文 IP，点击一键补绑域名与自动 HTTPS', this.locale))
              .fontSize(12.5)
              .fontWeight(FontWeight.Medium)
              .fontColor('#B26A00')
              .layoutWeight(1)
            SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(14).fontColor(['#B26A00'])
          }
          .width('100%')
          .padding({ left: 10, right: 10, top: 8, bottom: 8 })
          .borderRadius(10)
          .backgroundColor(PAPER)
          .onClick(() => this.onOpen('补绑域名与自动 HTTPS', VPS_UPGRADE_DOMAIN_ROUTE))
        }
      }
      .width('100%')
      .padding(14)
      .borderRadius(16)
      .backgroundColor(SOFT)

      // ── 2. Cloud Multi-Account Manager Card ─────────────────────────────
      if (normalizeBridgeUrl(this.draftBridgeUrl || this.bridgeUrl).length > 0 &&
        ((this.draftBridgeToken || this.bridgeToken).trim().length >= 16 || this.qidSignedIn)) {
        Column({ space: 10 }) {
          Row({ space: 8 }) {
            Text(ui('云端托管 X 账号', this.locale) + (this.bridgeAccounts.length > 0 ? `（${this.bridgeAccounts.length}）` : ''))
              .fontSize(14)
              .fontWeight(FontWeight.Bold)
              .fontColor(INK)
              .layoutWeight(1)
            if (this.accountsLoading || this.bridgeBusy) {
              LoadingProgress().width(14).height(14).color(this.accent)
            } else {
              Text(ui('同步列表', this.locale))
                .fontSize(12.5)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.accent)
                .onClick(() => {
                  if ((this.draftBridgeToken || this.bridgeToken).trim().length >= 16) {
                    this.testBridgeConnection(false);
                  } else {
                    this.fetchCloudAccountsViaQid(false);
                  }
                })
            }
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          if (this.bridgeAccounts.length > 0) {
            Column() {
              ForEach(this.bridgeAccounts, (acc: BridgeAccountInfo, idx: number) => {
                Column() {
                  if (idx > 0) {
                    Divider().color(RULE).margin({ left: 54 })
                  }
                  Row({ space: 10 }) {
                    Avatar({ src: acc.avatar, diameter: 36 })
                    Column({ space: 2 }) {
                      Row({ space: 6 }) {
                        Text(acc.name || ('@' + (acc.handle || acc.accountId)))
                          .fontSize(14.5)
                          .fontWeight(FontWeight.Bold)
                          .fontColor(INK)
                          .maxLines(1)
                          .textOverflow({ overflow: TextOverflow.Ellipsis })
                          .flexShrink(1)
                        if (this.isBridgeAccountActive(acc)) {
                          Text(ui('当前', this.locale))
                            .fontSize(10.5)
                            .fontWeight(FontWeight.Medium)
                            .fontColor('#188038')
                            .padding({ left: 6, right: 6, top: 1.5, bottom: 1.5 })
                            .borderRadius(8)
                            .backgroundColor('#1A188038')
                            .flexShrink(0)
                        }
                      }.alignItems(VerticalAlign.Center)
                      Text('@' + (acc.handle || acc.accountId) + (acc.e2eeUnlocked ? ' · 加密私信已解锁' : ''))
                        .fontSize(12)
                        .fontColor(MUTED)
                        .maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                    }
                    .layoutWeight(1)
                    .alignItems(HorizontalAlign.Start)

                    if (!this.isBridgeAccountActive(acc) && (this.draftBridgeToken || this.bridgeToken).trim().length >= 16) {
                      Button(ui('切换', this.locale), { type: ButtonType.Capsule })
                        .height(30)
                        .fontSize(12)
                        .fontColor(accentForeground(this.accent))
                        .backgroundColor(this.accent)
                        .padding({ left: 12, right: 12 })
                        .onClick(() => {
                          this.onSwitchBridgeAccount(acc.accountId);
                          setTimeout(() => { this.testBridgeConnection(false); }, 650);
                        })
                    }

                    if ((this.draftBridgeToken || this.bridgeToken).trim().length >= 16) {
                      Button({ type: ButtonType.Circle }) {
                        SymbolGlyph($r('sys.symbol.xmark')).fontSize(13).fontColor([MUTED])
                      }
                      .width(28)
                      .height(28)
                      .backgroundColor(SOFT)
                      .accessibilityText(ui('移除账号', this.locale))
                      .onClick(() => this.confirmRemoveBridgeAccount(acc))
                    }
                  }
                  .width('100%')
                  .padding({ left: 12, right: 10, top: 10, bottom: 10 })
                  .alignItems(VerticalAlign.Center)
                }
              }, (acc: BridgeAccountInfo) => acc.accountId + ':' + acc.handle + ':' + (this.isBridgeAccountActive(acc) ? '1' : '0'))
            }
            .width('100%')
            .borderRadius(12)
            .backgroundColor(PAPER)
          } else {
            Text(ui('暂无已同步的 X 账号。支持同时托管多个 X 账号（数据与私信完全隔离），可通过下方云端登录或本机网页登录添加。', this.locale))
              .fontSize(12.5)
              .lineHeight(18)
              .fontColor(MUTED)
              .padding(10)
              .borderRadius(10)
              .backgroundColor(PAPER)
              .width('100%')
          }

          if ((this.draftBridgeToken || this.bridgeToken).trim().length >= 16) {
            Row({ space: 8 }) {
              Button(this.showCloudLoginInSettings ? ui('收起云端登录', this.locale) : ui('云端登录添加', this.locale))
                .layoutWeight(1)
                .height(38)
                .fontSize(13)
                .fontWeight(FontWeight.Medium)
                .fontColor(accentForeground(this.accent))
                .backgroundColor(this.accent)
                .onClick(() => { this.showCloudLoginInSettings = !this.showCloudLoginInSettings; })

              Button(ui('本机网页添加', this.locale))
                .layoutWeight(1)
                .height(38)
                .fontSize(13)
                .fontWeight(FontWeight.Medium)
                .fontColor(INK)
                .backgroundColor(PAPER)
                .border({ width: 0.7, color: RULE })
                .onClick(() => this.onOpenAddLocalAccount())
            }
            .width('100%')

            if (this.showCloudLoginInSettings) {
              CloudLoginCard({
                serverUrl: normalizeBridgeUrl(this.draftBridgeUrl || this.bridgeUrl),
                token: (this.draftBridgeToken || this.bridgeToken).trim(),
                compact: true,
                onSuccess: (h: string, n: string, a: string) => {
                  this.showCloudLoginInSettings = false;
                  this.onBridgeSessionSynced(h, n, a);
                  this.testBridgeConnection(false);
                },
                onFallbackLocalSync: () => {
                  this.showCloudLoginInSettings = false;
                  this.onOpenAddLocalAccount();
                }
              })
            }
          }

          if (this.qidSignedIn) {
            Row({ space: 8 }) {
              Text(this.qidCloudAccountsNote || ui('已登录 QID，可通过 QID 接口读取私人云端 X 账号', this.locale))
                .fontSize(12)
                .lineHeight(17)
                .fontColor(MUTED)
                .layoutWeight(1)
              Text(ui('QID 读取', this.locale))
                .fontSize(12)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.accent)
                .padding({ left: 6, top: 2, bottom: 2 })
                .onClick(() => this.fetchCloudAccountsViaQid(false))
            }
            .width('100%')
            .padding({ left: 10, right: 10, top: 7, bottom: 7 })
            .borderRadius(10)
            .backgroundColor(PAPER)
            .alignItems(VerticalAlign.Center)
          }
        }
        .width('100%')
        .padding(14)
        .borderRadius(16)
        .backgroundColor(SOFT)
      }

      // ── 3. Connection & Media Grouped Card ──────────────────────────────
      Column() {
        Row({ space: 12 }) {
          Column({ space: 2 }) {
            Text(ui('经 VPS 代理图片与视频', this.locale)).fontSize(15).fontWeight(FontWeight.Medium).fontColor(INK)
            Text(ui('免本机代理直连加载媒体（消耗 VPS 流量）', this.locale)).fontSize(12).fontColor(MUTED)
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
          Toggle({ type: ToggleType.Switch, isOn: this.bridgeProxyMedia })
            .selectedColor(this.accent)
            .onChange((checked: boolean) => this.toggleBridgeProxyMedia(checked))
        }
        .width('100%')
        .padding({ left: 14, right: 14, top: 12, bottom: 12 })
        .alignItems(VerticalAlign.Center)

        Divider().color(RULE).margin({ left: 14, right: 14 })

        Row({ space: 10 }) {
          Column({ space: 2 }) {
            Text(ui('服务器地址与访问令牌', this.locale)).fontSize(15).fontWeight(FontWeight.Medium).fontColor(INK)
            Text(this.maskedBridgeToken()).fontSize(12).fontColor(MUTED)
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
          Text(this.showServerConfigEditor ? ui('收起', this.locale) : ui('编辑', this.locale))
            .fontSize(13).fontColor(this.accent)
        }
        .width('100%')
        .padding({ left: 14, right: 14, top: 12, bottom: 12 })
        .alignItems(VerticalAlign.Center)
        .onClick(() => { this.showServerConfigEditor = !this.showServerConfigEditor; })

        if (this.showServerConfigEditor) {
          Column({ space: 10 }) {
            TextInput({ text: this.draftBridgeUrl, placeholder: 'https://your-relay.example.com' })
              .width('100%').height(42).backgroundColor(PAPER).borderRadius(10)
              .border({ width: 0.7, color: RULE })
              .onChange((val: string) => { this.draftBridgeUrl = val; })

            TextInput({ text: this.draftBridgeToken, placeholder: 'Bridge Token (qwb_...)' })
              .type(InputType.Password)
              .width('100%').height(42).backgroundColor(PAPER).borderRadius(10)
              .border({ width: 0.7, color: RULE })
              .onChange((val: string) => { this.draftBridgeToken = val; })

            Row({ space: 8 }) {
              Button(this.bridgeBusy ? ui('测试中…', this.locale) : ui('保存并连接', this.locale))
                .layoutWeight(1).height(38).fontSize(13.5).fontWeight(FontWeight.Medium)
                .fontColor(accentForeground(this.accent)).backgroundColor(this.accent)
                .enabled(!this.bridgeBusy && !this.bridgeSyncing)
                .onClick(() => this.testBridgeConnection(true))

              Button(this.bridgeSyncing ? ui('同步中…', this.locale) : ui('同步本机 Cookie', this.locale))
                .layoutWeight(1).height(38).fontSize(13.5)
                .fontColor(INK).backgroundColor(PAPER)
                .border({ width: 0.7, color: RULE })
                .enabled(!this.bridgeBusy && !this.bridgeSyncing)
                .onClick(() => this.syncBridgeSession())
            }.width('100%')

            if (this.bridgeNeedLocalLogin) {
              Button(ui('本机尚未登录，前往网页登录 X', this.locale))
                .width('100%').height(36).fontSize(13)
                .fontColor(this.accent).backgroundColor(PAPER)
                .onClick(() => this.onOpenAddLocalAccount())
            }
          }
          .width('100%')
          .padding({ left: 14, right: 14, bottom: 14 })
        }

        if (this.hasConfiguredBridgeServer()) {
          Divider().color(RULE).margin({ left: 14, right: 14 })

          Row({ space: 10 }) {
            Column({ space: 2 }) {
              Text(ui('为其他终端生成新令牌', this.locale)).fontSize(15).fontWeight(FontWeight.Medium).fontColor(INK)
              Text(this.clientTokens.length > 0
                ? `已生成 ${this.clientTokens.length} 个独立令牌 · 仅限同一个 QID 终端接入`
                : ui('同 QID 下的其他 Qwitter 终端独立鉴权，可随时单独吊销', this.locale))
                .fontSize(12).fontColor(MUTED)
            }.layoutWeight(1).alignItems(HorizontalAlign.Start)
            Text(this.showClientTokensPanel ? ui('收起', this.locale) : ui('生成', this.locale))
              .fontSize(13).fontColor(this.accent)
          }
          .width('100%')
          .padding({ left: 14, right: 14, top: 12, bottom: 12 })
          .alignItems(VerticalAlign.Center)
          .onClick(() => {
            this.showClientTokensPanel = !this.showClientTokensPanel;
            if (this.showClientTokensPanel) {
              this.loadClientTokens(true);
            } else {
              this.newlyGeneratedToken = '';
              this.newlyGeneratedTokenLabel = '';
            }
          })

          if (this.showClientTokensPanel) {
            Column({ space: 10 }) {
              if (!this.qidSignedIn) {
                Text(ui('仅允许同一个 QID 账户下的终端生成与使用新令牌，请先登录 QID。', this.locale))
                  .fontSize(12.5).lineHeight(18).fontColor('#B26A00').width('100%')
                Button(ui('前往登录 QID', this.locale))
                  .width('100%').height(36).fontSize(13)
                  .fontColor(accentForeground(this.accent)).backgroundColor(this.accent)
                  .onClick(() => this.onOpen('QID、Q Push 与软总线同步', QID_PUSH_ROUTE))
              } else {
                Text(ui('生成的新令牌与主令牌相互独立，仅允许登录了同一个 QID 的 Qwitter 终端使用，可随时单独吊销。', this.locale))
                  .fontSize(12).lineHeight(17).fontColor(MUTED).width('100%')

                Row({ space: 8 }) {
                  TextInput({ text: this.draftTokenLabel, placeholder: ui('终端备注（如 Pura X / 平板，可选）', this.locale) })
                    .layoutWeight(1).height(38).backgroundColor(PAPER).borderRadius(10)
                    .border({ width: 0.7, color: RULE })
                    .onChange((val: string) => { this.draftTokenLabel = val; })

                  Button(this.clientTokensBusy ? ui('生成中…', this.locale) : ui('生成新令牌', this.locale))
                    .height(38).fontSize(13).fontWeight(FontWeight.Medium)
                    .fontColor(accentForeground(this.accent)).backgroundColor(this.accent)
                    .padding({ left: 14, right: 14 })
                    .enabled(!this.clientTokensBusy)
                    .onClick(() => this.generateNewClientToken())
                }.width('100%')

                if (this.newlyGeneratedToken) {
                  Column({ space: 8 }) {
                    Text(`${ui('新终端令牌已生成', this.locale)}（${this.newlyGeneratedTokenLabel}）`)
                      .fontSize(13).fontWeight(FontWeight.Bold).fontColor('#188038')
                    Text(`${ui('服务器', this.locale)}：${normalizeBridgeUrl(this.draftBridgeUrl || this.bridgeUrl)}`)
                      .fontSize(12).fontColor(INK).width('100%')
                    Text(this.newlyGeneratedToken)
                      .fontSize(12).fontColor(INK).width('100%')
                      .padding(8).borderRadius(8).backgroundColor(SOFT)
                    Text(ui('请立即复制到目标 Qwitter 终端（需在目标终端登录同一个 QID），收起后不再展示明文。', this.locale))
                      .fontSize(11.5).lineHeight(16).fontColor(MUTED).width('100%')
                    Row({ space: 8 }) {
                      Button(ui('复制令牌', this.locale))
                        .layoutWeight(1).height(34).fontSize(12.5).fontWeight(FontWeight.Medium)
                        .fontColor(accentForeground(this.accent)).backgroundColor(this.accent)
                        .onClick(() => this.copyPlainText(this.newlyGeneratedToken, ui('已复制新终端令牌', this.locale)))
                      Button(ui('复制地址与令牌', this.locale))
                        .layoutWeight(1).height(34).fontSize(12.5)
                        .fontColor(INK).backgroundColor(SOFT)
                        .onClick(() => {
                          const url = normalizeBridgeUrl(this.draftBridgeUrl || this.bridgeUrl);
                          this.copyPlainText(`服务器地址：${url}\n访问令牌：${this.newlyGeneratedToken}`, ui('已复制服务器地址与新令牌', this.locale));
                        })
                    }.width('100%')
                  }
                  .width('100%').alignItems(HorizontalAlign.Start)
                  .padding(12).borderRadius(12).backgroundColor(PAPER)
                  .border({ width: 0.8, color: '#188038' })
                }

                if (this.clientTokensNote) {
                  Text(this.clientTokensNote)
                    .fontSize(12).lineHeight(17)
                    .fontColor(this.clientTokensError ? '#C54A50' : '#188038')
                    .width('100%')
                }

                if (this.clientTokens.length > 0) {
                  Column() {
                    ForEach(this.clientTokens, (item: BridgeClientTokenItem, idx: number) => {
                      Column() {
                        if (idx > 0) Divider().color(RULE).margin({ left: 10, right: 10 })
                        Row({ space: 8 }) {
                          Column({ space: 2 }) {
                            Row({ space: 6 }) {
                              Text(item.label)
                                .fontSize(13.5).fontWeight(FontWeight.Medium).fontColor(INK)
                                .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).flexShrink(1)
                              if (item.id === this.currentClientTokenId) {
                                Text(ui('本机', this.locale))
                                  .fontSize(10).fontColor('#188038')
                                  .padding({ left: 5, right: 5, top: 1, bottom: 1 })
                                  .borderRadius(6).backgroundColor('#1A188038')
                              }
                            }
                            Text(`${item.prefix}••••${item.last4} · ${item.qidVerifiedAt > 0 ? ui('已验签同 QID', this.locale) : ui('待目标终端验签 QID', this.locale)}${item.createdAt > 0 ? ' · ' + this.formatTokenTime(item.createdAt) : ''}`)
                              .fontSize(11.5).fontColor(MUTED)
                              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                          }.layoutWeight(1).alignItems(HorizontalAlign.Start)

                          if (item.id !== this.currentClientTokenId) {
                            Button(ui('吊销', this.locale))
                              .height(28).fontSize(11.5).fontColor('#C54A50').backgroundColor(SOFT)
                              .padding({ left: 10, right: 10 })
                              .enabled(!this.clientTokensBusy)
                              .onClick(() => this.confirmRevokeClientToken(item))
                          }
                        }
                        .width('100%')
                        .padding({ left: 10, right: 10, top: 8, bottom: 8 })
                        .alignItems(VerticalAlign.Center)
                      }
                    }, (item: BridgeClientTokenItem) => item.id + ':' + item.qidVerifiedAt.toString())
                  }
                  .width('100%').borderRadius(10).backgroundColor(PAPER)
                }
              }
            }
            .width('100%')
            .padding({ left: 14, right: 14, bottom: 14 })
          }
        }
      }
      .width('100%')
      .borderRadius(16)
      .backgroundColor(SOFT)

      // ── 4. Collapsible VPS Background Push Card ─────────────────────────
      Column() {
        Row({ space: 10 }) {
          Column({ space: 2 }) {
            Text(ui('VPS 后台实时推送', this.locale)).fontSize(15).fontWeight(FontWeight.Medium).fontColor(INK)
            Text(this.pushSummaryText()).fontSize(12).fontColor(MUTED)
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
          Text(this.showPushConfigPanel ? ui('收起', this.locale) : ui('配置', this.locale))
            .fontSize(13).fontColor(this.accent)
        }
        .width('100%')
        .padding({ left: 14, right: 14, top: 12, bottom: 12 })
        .alignItems(VerticalAlign.Center)
        .onClick(() => { this.showPushConfigPanel = !this.showPushConfigPanel; })

        if (this.showPushConfigPanel) {
          Column({ space: 10 }) {
            Divider().color(RULE)

            Row({ space: 12 }) {
              Text(ui('启用 VPS 后台推送', this.locale)).fontSize(14.5).fontColor(INK).layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: this.draftPushEnabled })
                .selectedColor(this.accent)
                .onChange((checked: boolean) => { this.draftPushEnabled = checked; })
            }.width('100%').constraintSize({ minHeight: 42 })

            Select(this.pushProviderOptions())
              .selected(this.pushProviderIndex())
              .value(this.pushProviderOptions()[this.pushProviderIndex()].value)
              .width('100%')
              .onSelect((idx: number) => { this.draftPushProvider = this.pushProviderByIndex(idx); })

            if (this.draftPushProvider === 'qpush') {
              if (this.qidSignedIn || (this.bridgeInfo && this.bridgeInfo.qidConnected)) {
                Column({ space: 6 }) {
                  Text(this.bridgeInfo && this.bridgeInfo.qidHasRefreshToken
                    ? ui('✓ 已获得 30 天自动续期 Q Push 授权', this.locale)
                    : ui('✓ 已绑定 QID，建议授权 30 天离线续期', this.locale))
                    .fontSize(12.5).fontColor('#188038')
                  if (!this.bridgeInfo || !this.bridgeInfo.qidHasRefreshToken) {
                    Button(this.qidVpsBusy ? ui('授权中…', this.locale) : ui('授权 30 天长期 Q Push', this.locale))
                      .width('100%').height(36).fontSize(13)
                      .fontColor(accentForeground(this.accent)).backgroundColor(this.accent)
                      .enabled(!this.qidVpsBusy)
                      .onClick(() => this.authorizeVpsLongLivedQPush())
                  }
                }
                .width('100%').alignItems(HorizontalAlign.Start)
                .padding(10).borderRadius(10).backgroundColor(PAPER)
              } else {
                Button(ui('登录 QID 自动接入 Q Push', this.locale))
                  .width('100%').height(36).fontSize(13)
                  .fontColor(accentForeground(this.accent)).backgroundColor(this.accent)
                  .onClick(() => this.onOpen('QID 与 Q Push 推送', QID_PUSH_ROUTE))
              }
              TextInput({ text: this.draftQpushKey, placeholder: ui('备用 Q Push Key（已绑定 QID 时可留空）', this.locale) })
                .width('100%').height(40).backgroundColor(PAPER).borderRadius(10)
                .border({ width: 0.7, color: RULE })
                .onChange((val: string) => { this.draftQpushKey = val; })
            } else if (this.draftPushProvider === 'meow') {
              TextInput({ text: this.draftMeowNick, placeholder: ui('MeoW 昵称', this.locale) })
                .width('100%').height(40).backgroundColor(PAPER).borderRadius(10)
                .border({ width: 0.7, color: RULE })
                .onChange((val: string) => { this.draftMeowNick = val; })
            } else {
              TextInput({ text: this.draftWebhookUrl, placeholder: 'Webhook URL (https://...)' })
                .width('100%').height(40).backgroundColor(PAPER).borderRadius(10)
                .border({ width: 0.7, color: RULE })
                .onChange((val: string) => { this.draftWebhookUrl = val; })
            }

            Column() {
              Row() {
                Text(ui('回复 / @提及 / 引用', this.locale)).fontSize(14).fontColor(INK).layoutWeight(1)
                Toggle({ type: ToggleType.Switch, isOn: this.draftPushReplies }).selectedColor(this.accent)
                  .onChange((v: boolean) => { this.draftPushReplies = v; })
              }.width('100%').constraintSize({ minHeight: 40 })
              Row() {
                Text(ui('新私信提醒', this.locale)).fontSize(14).fontColor(INK).layoutWeight(1)
                Toggle({ type: ToggleType.Switch, isOn: this.draftPushDms }).selectedColor(this.accent)
                  .onChange((v: boolean) => { this.draftPushDms = v; })
              }.width('100%').constraintSize({ minHeight: 40 })
              Row() {
                Text(ui('新关注者提醒', this.locale)).fontSize(14).fontColor(INK).layoutWeight(1)
                Toggle({ type: ToggleType.Switch, isOn: this.draftPushFollows }).selectedColor(this.accent)
                  .onChange((v: boolean) => { this.draftPushFollows = v; })
              }.width('100%').constraintSize({ minHeight: 40 })
              Row() {
                Text(ui('点赞 / 转发提醒', this.locale)).fontSize(14).fontColor(INK).layoutWeight(1)
                Toggle({ type: ToggleType.Switch, isOn: this.draftPushLikes }).selectedColor(this.accent)
                  .onChange((v: boolean) => { this.draftPushLikes = v; })
              }.width('100%').constraintSize({ minHeight: 40 })
            }
            .width('100%')
            .padding({ left: 10, right: 10, top: 4, bottom: 4 })
            .borderRadius(10)
            .backgroundColor(PAPER)

            Row({ space: 8 }) {
              Button(this.bridgePushBusy ? ui('保存中…', this.locale) : ui('保存推送配置', this.locale))
                .layoutWeight(1).height(38).fontSize(13.5)
                .fontColor(accentForeground(this.accent)).backgroundColor(this.accent)
                .enabled(!this.bridgePushBusy)
                .onClick(() => this.saveBridgePushToServer())

              Button(ui('测试推送', this.locale))
                .layoutWeight(1).height(38).fontSize(13.5)
                .fontColor(INK).backgroundColor(PAPER)
                .border({ width: 0.7, color: RULE })
                .enabled(!this.bridgePushBusy)
                .onClick(() => this.triggerBridgeTestPush())
            }.width('100%')
          }
          .width('100%')
          .padding({ left: 14, right: 14, bottom: 14 })
        }
      }
      .width('100%')
      .borderRadius(16)
      .backgroundColor(SOFT)

      // ── 5. Deployment & Maintenance Grouped Rows ────────────────────────
      Column() {
        Row({ space: 10 }) {
          Column({ space: 2 }) {
            Text(ui('服务端 API 自动更新', this.locale)).fontSize(15).fontWeight(FontWeight.Medium).fontColor(INK)
            Text(this.isServerOtaCapable()
              ? `当前 v${this.effectiveRemoteApiVersion() || BUNDLED_BRIDGE_API_VERSION} · 内置 v${BUNDLED_BRIDGE_API_VERSION} · 云端免 SSH 热更新`
              : (this.hasAnySavedSshInfo()
                ? `当前 v${this.effectiveRemoteApiVersion() || '?'} · 已存本机 SSH（${this.savedSshUser || 'root'}@${this.savedSshHost}）`
                : `当前 v${this.effectiveRemoteApiVersion() || '?'} · 内置 v${BUNDLED_BRIDGE_API_VERSION}`))
              .fontSize(12)
              .fontColor(this.hasBridgeApiUpdate() ? '#B26A00' : MUTED)
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
          Text(this.showApiUpgradePanel ? ui('收起', this.locale) : (this.hasBridgeApiUpdate() ? ui('更新', this.locale) : ui('检查', this.locale)))
            .fontSize(13).fontColor(this.accent)
        }
        .width('100%')
        .padding({ left: 14, right: 14, top: 12, bottom: 12 })
        .alignItems(VerticalAlign.Center)
        .onClick(() => { this.showApiUpgradePanel = !this.showApiUpgradePanel; })

        if (this.showApiUpgradePanel) {
          Column({ space: 10 }) {
            Text(this.isServerOtaCapable()
              ? ui('✓ 你的 VPS 已支持云端 API 免 SSH 热更新：打开 App 检测到新版本时直接通过加密接口推包更新并无感重启（崩溃自动回滚），无需填写或保存任何 SSH 密码。', this.locale)
              : ui('升级一次至 v1.6.2+ 后即可永久开启云端免 SSH 自动热更新；若本机已保存 SSH 信息将自动沿用，无需重复填写。', this.locale))
              .fontSize(12).lineHeight(17)
              .fontColor(this.isServerOtaCapable() ? '#188038' : MUTED)
              .width('100%')

            if (this.apiUpgrading && this.apiUpgradeStage) {
              Row({ space: 8 }) {
                LoadingProgress().width(14).height(14).color(this.accent)
                Text(this.apiUpgradeStage).fontSize(12).fontColor(INK).layoutWeight(1)
              }.width('100%')
            }

            if (this.apiUpgradeNote) {
              Text(this.apiUpgradeNote)
                .fontSize(12).lineHeight(17)
                .fontColor(this.apiUpgradeOk ? '#188038' : '#C54A50')
                .width('100%')
            }

            Row({ space: 8 }) {
              Button(this.apiUpgrading
                ? ui('正在更新 VPS API…', this.locale)
                : (this.isServerOtaCapable()
                  ? (this.hasBridgeApiUpdate() ? `云端热更新至 v${BUNDLED_BRIDGE_API_VERSION}` : `重新同步云端 v${BUNDLED_BRIDGE_API_VERSION}`)
                  : `一键升级至 v${BUNDLED_BRIDGE_API_VERSION}`))
                .layoutWeight(1.5).height(38).fontSize(13).fontWeight(FontWeight.Medium)
                .fontColor(accentForeground(this.accent)).backgroundColor(this.accent)
                .enabled(!this.apiUpgrading)
                .onClick(() => this.triggerBridgeApiUpgrade(false))

              Button(ui('检查版本', this.locale))
                .layoutWeight(1).height(38).fontSize(12.5)
                .fontColor(INK).backgroundColor(PAPER)
                .border({ width: 0.7, color: RULE })
                .enabled(!this.apiUpgrading && !this.bridgeBusy)
                .onClick(() => this.testBridgeConnection(false))
            }.width('100%')

            // Compact saved-SSH summary pill (NEVER dumps raw inputs unless user chooses to edit or legacy server needs it!)
            if (this.hasAnySavedSshInfo() && !this.showSshEditor) {
              Row({ space: 8 }) {
                Text(`本机已存备用 SSH：${this.savedSshUser || 'root'}@${this.savedSshHost}`)
                  .fontSize(12).fontColor(MUTED).layoutWeight(1)
                  .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                Text(ui('修改', this.locale))
                  .fontSize(12).fontColor(this.accent)
                  .onClick(() => { this.showSshEditor = true; })
                Text(ui('清除', this.locale))
                  .fontSize(12).fontColor('#C54A50')
                  .onClick(() => this.clearSshServerInfo())
              }
              .width('100%')
              .padding({ left: 10, right: 10, top: 7, bottom: 7 })
              .borderRadius(10)
              .backgroundColor(PAPER)
              .alignItems(VerticalAlign.Center)
            } else if (!this.showSshEditor) {
              Row({ space: 8 }) {
                Text(ui('高级：备用 SSH 升级（仅本机保存）', this.locale))
                  .fontSize(12).fontColor(MUTED).layoutWeight(1)
                Text(ui('展开', this.locale)).fontSize(12).fontColor(this.accent)
              }
              .width('100%')
              .padding({ left: 2, right: 2, top: 2, bottom: 2 })
              .onClick(() => { this.showSshEditor = true; })
            }

            if (this.showSshEditor) {
              Column({ space: 8 }) {
                Row() {
                  Text(ui('备用 SSH 服务器信息（仅存本机，用于容器重建或旧版首次升级）', this.locale))
                    .fontSize(11.5).fontColor(MUTED).layoutWeight(1)
                  Text(ui('收起', this.locale)).fontSize(11.5).fontColor(this.accent)
                    .onClick(() => { this.showSshEditor = false; })
                }.width('100%')

                TextInput({ text: this.draftSshHost, placeholder: ui('VPS IP 或 IP:端口（如 203.0.113.10）', this.locale) })
                  .width('100%').height(38).backgroundColor(PAPER).borderRadius(10)
                  .border({ width: 0.7, color: RULE })
                  .onChange((val: string) => { this.draftSshHost = val; })

                Row({ space: 8 }) {
                  TextInput({ text: this.draftSshUser, placeholder: 'root' })
                    .layoutWeight(1).height(38).backgroundColor(PAPER).borderRadius(10)
                    .border({ width: 0.7, color: RULE })
                    .onChange((val: string) => { this.draftSshUser = val; })

                  TextInput({ text: this.draftSshPassword, placeholder: ui('SSH 密码（仅存本机）', this.locale) })
                    .type(InputType.Password)
                    .layoutWeight(1.4).height(38).backgroundColor(PAPER).borderRadius(10)
                    .border({ width: 0.7, color: RULE })
                    .onChange((val: string) => { this.draftSshPassword = val; })
                }.width('100%')

                Button(ui('保存本机 SSH', this.locale))
                  .width('100%').height(34).fontSize(12)
                  .fontColor(INK).backgroundColor(PAPER)
                  .border({ width: 0.7, color: RULE })
                  .enabled(!this.apiUpgrading)
                  .onClick(() => this.saveSshServerInfo())
              }
              .width('100%')
              .padding(10)
              .borderRadius(10)
              .backgroundColor(PAPER)
            }
          }
          .width('100%')
          .padding({ left: 14, right: 14, bottom: 14 })
        }

        Divider().color(RULE).margin({ left: 14, right: 14 })

        Row({ space: 10 }) {
          Column({ space: 2 }) {
            Text(ui('一键部署新 VPS（SSH 自动安装）', this.locale)).fontSize(15).fontWeight(FontWeight.Medium).fontColor(INK)
            Text(ui('自动安装 Docker 镜像、域名 HTTPS 证书与初始配置', this.locale)).fontSize(12).fontColor(MUTED)
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
          SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(15).fontColor([MUTED])
        }
        .width('100%')
        .padding({ left: 14, right: 14, top: 12, bottom: 12 })
        .alignItems(VerticalAlign.Center)
        .onClick(() => this.onOpen('一键部署 VPS 中继', VPS_INSTALLER_ROUTE))

        Divider().color(RULE).margin({ left: 14, right: 14 })

        Row({ space: 10 }) {
          Column({ space: 2 }) {
            Text(ui('补绑域名与自动 HTTPS', this.locale)).fontSize(15).fontWeight(FontWeight.Medium).fontColor(INK)
            Text(ui('为现有 VPS 绑定域名、签发证书并兼容 Cloudflare', this.locale)).fontSize(12).fontColor(MUTED)
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
          SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(15).fontColor([MUTED])
        }
        .width('100%')
        .padding({ left: 14, right: 14, top: 12, bottom: 12 })
        .alignItems(VerticalAlign.Center)
        .onClick(() => this.onOpen('补绑域名与自动 HTTPS', VPS_UPGRADE_DOMAIN_ROUTE))
      }
      .width('100%')
      .borderRadius(16)
      .backgroundColor(SOFT)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding({ left: 18, right: 18, top: 10, bottom: 24 })
  }

  @Builder
  qidPushPage() {
    Column({ space: 14 }) {
      Column({ space: 6 }) {
        Text(ui('QID 统一账户 · Q Push 实时推送', this.locale)).fontSize(15).fontWeight(FontWeight.Bold).fontColor(INK)
        Text(ui('登录 QID 后，Qwitter 将自动通过官方接口把 X 的新回复、@提及、关注与私信推送到你绑定同一 QID 的 Q Push 设备，点击通知直达对应页面，无需手动复制 Key。', this.locale))
          .fontSize(13).lineHeight(19).fontColor(MUTED)
      }
      .width('100%').alignItems(HorizontalAlign.Start)
      .padding(14).borderRadius(14).backgroundColor(SOFT)

      if (!this.qidSignedIn) {
        Button(this.qidBusy ? ui('正在认证 QID…', this.locale) : ui('使用 QID 一键登录', this.locale))
          .width('100%').height(44).fontSize(15).fontWeight(FontWeight.Medium)
          .fontColor(accentForeground(this.accent)).backgroundColor(this.accent)
          .enabled(!this.qidBusy)
          .onClick(() => this.signInQid())
      } else {
        Column({ space: 10 }) {
          Row({ space: 12 }) {
            Stack({ alignContent: Alignment.Center }) {
              Circle().width(44).height(44).fill(this.accent)
              Text((this.qidName || this.qidEmail || 'Q').slice(0, 1).toUpperCase())
                .fontSize(18).fontWeight(FontWeight.Bold).fontColor(accentForeground(this.accent))
              if (this.resolvedQidAvatarUrl()) {
                Image(this.resolvedQidAvatarUrl())
                  .width(44).height(44).borderRadius(22).objectFit(ImageFit.Cover).draggable(false)
                  .onError(() => this.onQidAvatarError())
              }
            }.width(44).height(44).clip(true)
            Column({ space: 2 }) {
              Text(this.qidName || 'QID 用户').fontSize(16).fontWeight(FontWeight.Bold).fontColor(INK)
              if (this.qidEmail) {
                Text(this.qidEmail).fontSize(13).fontColor(MUTED)
              }
            }.layoutWeight(1).alignItems(HorizontalAlign.Start)
            Button(ui('退出', this.locale))
              .height(32).fontSize(13).fontColor('#C54A50').backgroundColor(Color.Transparent)
              .enabled(!this.qidBusy)
              .onClick(() => this.signOutQid())
          }.width('100%')

          if (this.qpushStatus) {
            Text(this.qpushStatus.message)
              .fontSize(13).lineHeight(18)
              .fontColor(this.qpushStatus.ok ? '#188038' : '#C54A50')
              .width('100%')
          }

          Row({ space: 10 }) {
            Button(ui('检查 Q Push 状态', this.locale))
              .layoutWeight(1).height(38).fontSize(13)
              .fontColor(INK).backgroundColor(PAPER)
              .onClick(() => this.refreshQPushDeviceStatus())
            Button(this.qpushTestBusy ? ui('发送中…', this.locale) : ui('发送测试推送', this.locale))
              .layoutWeight(1).height(38).fontSize(13)
              .fontColor(accentForeground(this.accent)).backgroundColor(this.accent)
              .enabled(!this.qpushTestBusy)
              .onClick(() => this.triggerDirectQPushTest())
          }.width('100%')
        }
        .width('100%').alignItems(HorizontalAlign.Start)
        .padding(14).borderRadius(14).backgroundColor(SOFT)

        if (normalizeBridgeUrl(this.bridgeUrl).length > 0) {
          Column({ space: 10 }) {
            Row({ space: 8 }) {
              Text(ui('私有云端 X 账号（QID 鉴权读取）', this.locale))
                .fontSize(15).fontWeight(FontWeight.Bold).fontColor(INK).layoutWeight(1)
              Text(this.accountsLoading ? ui('读取中…', this.locale) : ui('刷新', this.locale))
                .fontSize(13).fontWeight(FontWeight.Medium).fontColor(this.accent)
                .onClick(() => this.fetchCloudAccountsViaQid(false))
            }.width('100%').alignItems(VerticalAlign.Center)

            if (this.qidCloudAccountsNote) {
              Text(this.qidCloudAccountsNote).fontSize(12.5).lineHeight(18).fontColor(MUTED).width('100%')
            }

            if (this.bridgeAccounts.length > 0) {
              Column() {
                ForEach(this.bridgeAccounts, (acc: BridgeAccountInfo, idx: number) => {
                  Column() {
                    if (idx > 0) Divider().color(RULE).margin({ left: 50 })
                    Row({ space: 10 }) {
                      Avatar({ src: acc.avatar, diameter: 32 })
                      Column({ space: 1 }) {
                        Text(acc.name || ('@' + (acc.handle || acc.accountId)))
                          .fontSize(14).fontWeight(FontWeight.Bold).fontColor(INK).maxLines(1)
                        Text('@' + (acc.handle || acc.accountId)).fontSize(12).fontColor(MUTED).maxLines(1)
                      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
                      if (this.isBridgeAccountActive(acc)) {
                        Text(ui('当前', this.locale)).fontSize(11).fontColor('#188038')
                      } else if (this.bridgeToken.trim().length >= 16) {
                        Button(ui('切换', this.locale), { type: ButtonType.Capsule })
                          .height(28).fontSize(11.5)
                          .fontColor(accentForeground(this.accent)).backgroundColor(this.accent)
                          .padding({ left: 10, right: 10 })
                          .onClick(() => this.onSwitchBridgeAccount(acc.accountId))
                      }
                    }
                    .width('100%').padding({ left: 10, right: 10, top: 8, bottom: 8 })
                    .alignItems(VerticalAlign.Center)
                  }
                }, (acc: BridgeAccountInfo) => 'qid:' + acc.accountId + ':' + acc.handle)
              }
              .width('100%').borderRadius(10).backgroundColor(PAPER)
            } else {
              Button(this.accountsLoading ? ui('正在读取…', this.locale) : ui('通过 QID 读取私有云端 X 账号', this.locale))
                .width('100%').height(38).fontSize(13)
                .fontColor(accentForeground(this.accent)).backgroundColor(this.accent)
                .enabled(!this.accountsLoading)
                .onClick(() => this.fetchCloudAccountsViaQid(false))
            }
          }
          .width('100%').alignItems(HorizontalAlign.Start)
          .padding(14).borderRadius(14).backgroundColor(SOFT)
        }
      }

      Divider().color(RULE)

      Row({ space: 12 }) {
        Column({ space: 3 }) {
          Text(ui('自动获取 X 通知与私信推送', this.locale)).fontSize(16).fontWeight(FontWeight.Medium).fontColor(INK)
          Text(ui('开启后从 X 接口检测到新回复、提及、关注或私信即自动推送至 Q Push', this.locale))
            .fontSize(13).lineHeight(18).fontColor(MUTED)
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        Toggle({ type: ToggleType.Switch, isOn: this.qpushAutoEnabled })
          .selectedColor(this.accent)
          .onChange((checked: boolean) => this.toggleQPushAuto(checked))
      }.width('100%').constraintSize({ minHeight: 58 })

      if (this.qidSignedIn) {
        Divider().color(RULE)
        Column({ space: 10 }) {
          Row({ space: 10 }) {
            Column({ space: 3 }) {
              Text(ui('鸿蒙软总线 · 多端设置同步', this.locale)).fontSize(15).fontWeight(FontWeight.Bold).fontColor(INK)
              Text(ui('在登录同一 QID 的鸿蒙手机 / 平板 / PC 间通过分布式软总线实时同步外观、布局紧凑度、图标、语言翻译、媒体清晰度等应用设置。', this.locale))
                .fontSize(12.5).lineHeight(18).fontColor(MUTED)
            }.layoutWeight(1).alignItems(HorizontalAlign.Start)
            Toggle({ type: ToggleType.Switch, isOn: this.softBusSyncEnabled })
              .selectedColor(this.accent)
              .enabled(!this.softBusBusy)
              .onChange((checked: boolean) => this.toggleSoftBusSync(checked))
          }.width('100%').alignItems(VerticalAlign.Top)

          if (this.softBusSyncEnabled) {
            Row({ space: 10 }) {
              Column({ space: 2 }) {
                Text(ui('同步私人中继服务器（VPS）配置', this.locale)).fontSize(14).fontColor(INK)
                Text(ui('通过加密软总线将中继地址、令牌与媒体代理配置同步至同账号终端', this.locale))
                  .fontSize(12).lineHeight(17).fontColor(MUTED)
              }.layoutWeight(1).alignItems(HorizontalAlign.Start)
              Toggle({ type: ToggleType.Switch, isOn: this.softBusSyncBridge })
                .selectedColor(this.accent)
                .onChange((checked: boolean) => this.toggleSoftBusBridgeSync(checked))
            }.width('100%').alignItems(VerticalAlign.Center)

            Column({ space: 4 }) {
              Row({ space: 8 }) {
                Text(this.softBusPermissionGranted
                  ? (this.softBusPeerCount > 0
                    ? `✓ 在线可信终端（${this.softBusPeerCount}）：${this.softBusPeersText}`
                    : ui('✓ 软总线已就绪 · 暂未发现附近在线的鸿蒙可信设备', this.locale))
                  : ui('尚未授予「多设备协同」权限，点击下方按钮授权后即可跨设备同步', this.locale))
                  .fontSize(12.5).lineHeight(18)
                  .fontColor(this.softBusPermissionGranted ? (this.softBusPeerCount > 0 ? '#188038' : MUTED) : '#B26A00')
                  .layoutWeight(1)
                if (this.softBusPermissionGranted) {
                  Text(ui('刷新', this.locale))
                    .fontSize(12.5).fontColor(this.accent)
                    .padding({ left: 6, right: 2, top: 2, bottom: 2 })
                    .onClick(() => this.refreshSoftBusPeers())
                }
              }.width('100%').alignItems(VerticalAlign.Top)

              if (this.softBusStatusText) {
                Text(this.softBusStatusText)
                  .fontSize(12).lineHeight(17).fontColor(MUTED).width('100%')
              }
            }
            .width('100%').padding(10).borderRadius(10).backgroundColor(PAPER)

            Row({ space: 10 }) {
              Button(this.softBusBusy
                ? ui('同步中…', this.locale)
                : (this.softBusPermissionGranted ? ui('从软总线拉取同步', this.locale) : ui('授权并开启软总线同步', this.locale)))
                .layoutWeight(1).height(38).fontSize(13)
                .fontColor(accentForeground(this.accent)).backgroundColor(this.accent)
                .enabled(!this.softBusBusy)
                .onClick(() => this.triggerSoftBusManualSync(false))

              Button(ui('推送本机设置', this.locale))
                .layoutWeight(1).height(38).fontSize(13)
                .fontColor(INK).backgroundColor(PAPER)
                .enabled(!this.softBusBusy)
                .onClick(() => this.triggerSoftBusManualSync(true))
            }.width('100%')
          }
        }
        .width('100%').alignItems(HorizontalAlign.Start)
        .padding(14).borderRadius(14).backgroundColor(SOFT)

        Divider().color(RULE)
        if (this.bridgeUrl && this.bridgeToken) {
          Column({ space: 8 }) {
            Text(ui('VPS 24 小时后台离线推送', this.locale)).fontSize(15).fontWeight(FontWeight.Bold).fontColor(INK)
            Text(this.bridgeInfo && this.bridgeInfo.qidHasRefreshToken
              ? ui('✓ 你的 VPS 已持有独立 30 天自动续期 QID 令牌，仅在开启推送时按智能退避节律检查 X 接口并实时推送，不刷时间线、降低风控噪声。', this.locale)
              : ui('授权你的私人 VPS 持有独立 30 天自动续期 QID 令牌后，VPS 仅在开启推送时按智能退避节律检查通知/私信并直接推送至 Q Push，完全不依赖本机常驻后台。', this.locale))
              .fontSize(13).lineHeight(19).fontColor(this.bridgeInfo && this.bridgeInfo.qidHasRefreshToken ? '#188038' : MUTED)
            Button(this.qidVpsBusy
              ? ui('授权中…', this.locale)
              : (this.bridgeInfo && this.bridgeInfo.qidHasRefreshToken
                ? ui('重新授权 VPS 长期推送', this.locale)
                : ui('一键授权 VPS 30 天后台自动推送', this.locale)))
              .width('100%').height(40).fontSize(14)
              .fontColor(accentForeground(this.accent)).backgroundColor(this.accent)
              .enabled(!this.qidVpsBusy)
              .onClick(() => this.authorizeVpsLongLivedQPush())
          }
          .width('100%').alignItems(HorizontalAlign.Start)
          .padding(14).borderRadius(14).backgroundColor(SOFT)
        } else {
          Column({ space: 8 }) {
            Text(ui('本地模式与 VPS 离线推送', this.locale)).fontSize(15).fontWeight(FontWeight.Medium).fontColor(INK)
            Text(ui('本地模式下，App 刷新到新的 X 通知或私信时会自动转发至 Q Push；若希望关闭 App 后也能 24 小时实时推送，可接入私人中继服务器（VPS）。', this.locale))
              .fontSize(13).lineHeight(19).fontColor(MUTED)
            Button(ui('配置私人中继服务器（VPS）', this.locale))
              .width('100%').height(38).fontSize(14)
              .fontColor(INK).backgroundColor(PAPER)
              .onClick(() => this.onOpen('私人中继服务器（VPS）', VPS_BRIDGE_ROUTE))
          }
          .width('100%').alignItems(HorizontalAlign.Start)
          .padding(14).borderRadius(14).backgroundColor(SOFT)
        }
      }

      if (this.qidStatusNote) {
        Text(this.qidStatusNote)
          .fontSize(13).lineHeight(18).fontColor(MUTED)
          .width('100%').padding({ left: 4, right: 4 })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding({ left: 22, right: 18, top: 10, bottom: 24 })
  }

  build() {
    Column() {
      Stack({ alignContent: Alignment.Center }) {
        Text(ui(this.title, this.locale)).fontSize(18).fontWeight(FontWeight.Bold).fontColor(INK).maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .constraintSize({ maxWidth: this.pcBorderless ? '65%' : '75%' })
        if (!this.embeddedInTab || !this.root) {
          Row() {
            Button({ type: ButtonType.Circle }) {
              SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(21).fontColor([INK])
            }.width(this.pcBorderless ? 40 : 44).height(this.pcBorderless ? 40 : 44)
              .backgroundColor(Color.Transparent).accessibilityText(ui('返回', this.locale))
              .onClick(() => this.onBack())
            Blank()
          }.width('100%').padding({ left: this.pcBorderless ? 8 : 5 })
        }
      }.width('100%').height(this.pcBorderless ? PC_DECOR_HEIGHT_VP : 50)
        .padding({ right: this.pcBorderless ? PC_DECOR_RIGHT_AVOID_VP : 0 })
        .backgroundColor(PAPER)
      if (this.root) {
        Search({ value: this.filter, placeholder: ui('搜索设置', this.locale) }).height(38).width('100%')
          .backgroundColor(SOFT).onChange((value: string) => { this.filter = value; })
          .margin({ top: 4, bottom: 8 }).constraintSize({ maxWidth: '91%' })
      }
      List() {
        if (this.localRoute === PRIVACY_ROUTE || this.localRoute === TERMS_ROUTE) {
          ForEach(legalSections(this.localRoute === PRIVACY_ROUTE, this.locale), (section: LegalSection) => {
            ListItem() {
              Column({ space: 8 }) {
                Text(section.title).fontSize(17).fontWeight(FontWeight.Medium).fontColor(INK)
                Text(section.body).fontSize(15).fontColor(INK)
              }.width('100%').alignItems(HorizontalAlign.Start)
                .padding({ left: 22, right: 22, top: 12, bottom: 12 })
            }
          }, (section: LegalSection) => section.title)
        }
        if (this.localRoute === APPEARANCE_ROUTE) {
          ListItem() { this.feedDensityPicker() }
          ListItem() {
            Column({ space: 6 }) {
              Text(ui('底部栏沉浸材质', this.locale)).fontSize(16).fontColor(INK)
              Select(this.materialOptions())
                .selected(Math.max(0, Math.min(this.tabMaterial, this.materialOptions().length - 1)))
                .width('100%')
                .value(this.materialOptions()[Math.max(0, Math.min(this.tabMaterial, this.materialOptions().length - 1))].value)
                .enabled(!this.savingAppearance).accessibilityText(ui('底部栏沉浸材质', this.locale))
                .onSelect((index: number) => this.chooseMaterial(index))
            }.width('100%').alignItems(HorizontalAlign.Start).padding({ left: 22, right: 18, top: 10, bottom: 10 })
          }
          ListItem() {
            Column({ space: 6 }) {
              Text(ui('底部栏高度', this.locale)).fontSize(16).fontColor(INK)
              Select(this.heightOptions()).selected(TAB_HEIGHTS.indexOf(this.tabHeight))
                .value(this.tabHeight.toString() + ' vp').width('100%').enabled(!this.savingAppearance)
                .accessibilityText(ui('底部栏高度', this.locale))
                .onSelect((index: number) => this.chooseTabLayout(TAB_HEIGHTS[index], this.tabLabels))
            }.width('100%').alignItems(HorizontalAlign.Start).padding({ left: 22, right: 18, top: 10, bottom: 10 })
          }
          ListItem() {
            Row({ space: 12 }) {
              Text(ui('显示页面名称', this.locale)).fontSize(16).fontColor(INK).layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: this.tabLabels }).selectedColor(this.accent).enabled(!this.savingAppearance)
                .accessibilityText(ui('显示页面名称', this.locale))
                .onChange((checked: boolean) => this.chooseTabLayout(this.tabHeight, checked))
            }.width('100%').constraintSize({ minHeight: 52 }).padding({ left: 22, right: 18 })
          }
          ListItem() {
            Row({ space: 12 }) {
              Column({ space: 4 }) {
                Text(ui('智感握姿', this.locale)).fontSize(16).fontColor(INK)
                Text(ui('发帖按钮随左手或右手握持换边', this.locale)).fontSize(13).fontColor(MUTED)
              }.layoutWeight(1).alignItems(HorizontalAlign.Start)
              Toggle({ type: ToggleType.Switch, isOn: this.gripAware }).selectedColor(this.accent)
                .enabled(!this.savingAppearance).accessibilityText(ui('智感握姿', this.locale))
                .onChange((enabled: boolean) => this.chooseComposeGrip(enabled))
            }.width('100%').constraintSize({ minHeight: 60 }).padding({ left: 22, right: 18 })
          }
          ListItem() { this.accentPicker() }
          ListItem() {
            LauncherIconPicker({ locale: this.locale })
              .padding({ left: 22, right: 18, top: 12, bottom: 18 })
          }
        }
        if (this.localRoute === VPS_BRIDGE_ROUTE) {
          ListItem() { this.vpsBridgePage() }
        }
        if (this.localRoute === VPS_INSTALLER_ROUTE || this.localRoute === VPS_UPGRADE_DOMAIN_ROUTE) {
          ListItem() {
            VpsInstallerWizard({
              upgradeDomainOnly: this.localRoute === VPS_UPGRADE_DOMAIN_ROUTE,
              handle: this.handle,
              onOpenLocalLogin: () => this.onOpenLogin(),
              onBridgeSessionSynced: (h: string, n: string, a: string) => this.onBridgeSessionSynced(h, n, a),
              onCompleted: () => {
                this.draftBridgeUrl = this.bridgeUrl;
                this.draftBridgeToken = this.bridgeToken;
                this.onBack();
              }
            })
          }
        }
        if (this.localRoute === QID_PUSH_ROUTE) {
          ListItem() { this.qidPushPage() }
        }
        if (this.showLocalSetting(['外观', '时间线布局紧凑度', '布局紧凑度', '紧凑', '宽松', '应用图标', '主题色', '底部栏沉浸材质', '底部栏高度', '显示页面名称',
          '智感握姿', '语言与翻译', '应用语言', '帖子翻译语言',
          '媒体清晰度', '默认图片清晰度', '默认视频清晰度', 'QID', 'Q Push', '推送', '软总线', '多端同步', '跨设备同步', '私人中继服务器（VPS）', 'VPS'])) {
          ListItem() { this.sectionLabel('应用偏好') }
        }
        if (this.showLocalSetting(['QID', 'Q Push', '推送', '通知推送', 'QID 与 Q Push 推送', '软总线', '多端同步', '跨设备同步', '同步设置'])) {
          ListItem() {
            Row({ space: 14 }) {
              Stack({ alignContent: Alignment.Center }) {
                if (this.qidSignedIn && this.resolvedQidAvatarUrl()) {
                  Circle().width(24).height(24).fill(this.accent)
                  Image(this.resolvedQidAvatarUrl())
                    .width(24).height(24).borderRadius(12).objectFit(ImageFit.Cover).draggable(false)
                    .onError(() => this.onQidAvatarError())
                } else {
                  SymbolGlyph($r('sys.symbol.bell')).fontSize(20).fontColor([INK])
                }
              }.width(24).height(24).clip(true)
              Column({ space: 2 }) {
                Text(ui('QID、Q Push 与软总线同步', this.locale)).fontSize(16).fontColor(INK).fontWeight(FontWeight.Medium)
                Text(this.qidSignedIn
                  ? `${this.qidName || this.qidEmail || 'QID'} · ${this.softBusSyncActive ? ui('软总线同步已就绪', this.locale) : (this.qpushAutoEnabled ? ui('X 自动推送已开启', this.locale) : ui('推送已暂停', this.locale))}`
                  : ui('登录 QID 开启 Q Push 推送与鸿蒙软总线多端设置同步', this.locale))
                  .fontSize(12.5).fontColor(MUTED).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              }.layoutWeight(1).alignItems(HorizontalAlign.Start)
              Text(this.qidSignedIn ? ui('已连接', this.locale) : ui('未登录', this.locale))
                .fontSize(13)
                .fontColor(this.qidSignedIn ? this.accent : MUTED)
              SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(15).fontColor([MUTED]).opacity(0.65)
            }.width('100%').constraintSize({ minHeight: 58 }).padding({ left: 22, right: 18, top: 8, bottom: 8 })
              .accessibilityText(ui('QID、Q Push 与软总线同步', this.locale))
              .onClick(() => this.onOpen('QID、Q Push 与软总线同步', QID_PUSH_ROUTE))
          }
        }
        if (this.showLocalSetting(['外观', '时间线布局紧凑度', '布局紧凑度', '紧凑', '宽松', '应用图标', '主题色', '底部栏沉浸材质', '底部栏高度', '显示页面名称', '智感握姿'])) {
          ListItem() {
            this.localLink('外观', APPEARANCE_ROUTE, $r('app.media.settings_look'))
          }
        }
        if (this.showLocalSetting(['语言与翻译', '应用语言', '帖子翻译语言'])) {
          ListItem() {
            this.localLink('语言与翻译', LANGUAGE_ROUTE, $r('app.media.settings_language'))
          }
        }
        if (this.showLocalSetting(['媒体清晰度', '默认图片清晰度', '默认视频清晰度'])) {
          ListItem() {
            this.localLink('媒体清晰度', MEDIA_ROUTE, $r('app.media.settings_storage'))
          }
        }
        if (this.showLocalSetting(['私人中继服务器（VPS）', 'VPS', '中继', '推送', 'Q Push'])) {
          ListItem() {
            Row({ space: 14 }) {
              Stack({ alignContent: Alignment.Center }) {
                SymbolGlyph($r('sys.symbol.cloud')).fontSize(20).fontColor([INK])
              }.width(21).height(21)
              Column({ space: 2 }) {
                Text(ui('私人中继服务器（VPS）', this.locale)).fontSize(16).fontColor(INK).fontWeight(FontWeight.Medium)
                Text(isBridgeConfigured(this.bridgeEnabled, this.bridgeUrl, this.bridgeToken)
                  ? ui('VPS 模式已启用 · 0 后台 WebView', this.locale)
                  : ui('可选接入私人 VPS 抓取推文与实时推送', this.locale))
                  .fontSize(12.5).fontColor(MUTED).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              }.layoutWeight(1).alignItems(HorizontalAlign.Start)
              Text(isBridgeConfigured(this.bridgeEnabled, this.bridgeUrl, this.bridgeToken)
                ? ui('已启用', this.locale)
                : ui('本地模式', this.locale))
                .fontSize(13)
                .fontColor(isBridgeConfigured(this.bridgeEnabled, this.bridgeUrl, this.bridgeToken) ? this.accent : MUTED)
              SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(15).fontColor([MUTED]).opacity(0.65)
            }.width('100%').constraintSize({ minHeight: 58 }).padding({ left: 22, right: 18, top: 8, bottom: 8 })
              .accessibilityText(ui('私人中继服务器（VPS）', this.locale))
              .onClick(() => this.onOpen('私人中继服务器（VPS）', VPS_BRIDGE_ROUTE))
          }
        }
        if (this.localRoute === LANGUAGE_ROUTE) {
          ListItem() { this.languageRow('应用语言', false) }
          ListItem() { this.languageRow('帖子翻译语言', true) }
        }
        if (this.localRoute === MEDIA_ROUTE) {
          ListItem() { this.qualityRow('默认图片清晰度', false) }
          ListItem() { this.qualityRow('默认视频清晰度', true) }
        }
        if (this.showLocalSetting(['X 账号', 'X 账号设置', '前往 X 页面管理账号、隐私与安全', this.handle])) {
          ListItem() { this.sectionLabel('X 账号') }
          ListItem() {
            Row({ space: 14 }) {
              Image($r('app.media.menu_settings')).width(21).height(21).draggable(false)
              Column({ space: 3 }) {
                Text(ui('X 账号设置', this.locale)).fontSize(16).fontColor(INK).fontWeight(FontWeight.Medium)
                Text(ui('前往 X 页面管理账号、隐私与安全', this.locale)).fontSize(13).fontColor(MUTED)
              }.layoutWeight(1).alignItems(HorizontalAlign.Start)
              if (this.handle) {
                Text('@' + this.handle).fontSize(13).fontColor(MUTED).maxLines(1)
              }
              SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(15).fontColor([MUTED]).opacity(0.65)
            }.width('100%').constraintSize({ minHeight: 58 }).padding({ left: 22, right: 18, top: 8, bottom: 8 })
              .accessibilityText(ui('X 账号设置', this.locale))
              .onClick(() => this.onOpenXSettings())
          }
        }
        if (this.showLocalSetting(['关于 Qwitter', '问题与 Bug 反馈', 'bug', 'debug', '反馈', '版本号', this.appVersion, '隐私协议', '使用条款'])) {
          ListItem() { this.sectionLabel('关于 Qwitter') }
        }
        if (this.showLocalSetting(['关于 Qwitter', '问题与 Bug 反馈', 'bug', 'debug', '反馈'])) {
          ListItem() {
            Row({ space: 14 }) {
              Stack({ alignContent: Alignment.Center }) {
                SymbolGlyph($r('sys.symbol.message')).fontSize(20).fontColor([INK])
              }.width(21).height(21)
              Text(ui('问题与 Bug 反馈', this.locale)).fontSize(16).fontColor(INK).fontWeight(FontWeight.Medium).layoutWeight(1)
              SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(15).fontColor([MUTED]).opacity(0.65)
            }.width('100%').constraintSize({ minHeight: 52 }).padding({ left: 22, right: 18 })
              .accessibilityText(ui('问题与 Bug 反馈', this.locale))
              .onClick(() => this.onOpenBugReport())
          }
        }
        if (this.showLocalSetting(['关于 Qwitter', '隐私协议'])) {
          ListItem() { this.localLink('隐私协议', PRIVACY_ROUTE, $r('app.media.settings_shield')) }
        }
        if (this.showLocalSetting(['关于 Qwitter', '使用条款'])) {
          ListItem() { this.localLink('使用条款', TERMS_ROUTE, $r('app.media.menu_help')) }
        }
        if (this.appVersion && this.showLocalSetting(['关于 Qwitter', '版本号', this.appVersion])) {
          ListItem() {
            Row({ space: 12 }) {
              Image(launcherIconImage(this.launcherIcon))
                .width(24)
                .height(24)
                .borderRadius(6)
                .clip(true)
                .draggable(false)
              Text(ui('版本号', this.locale)).fontSize(16).fontColor(INK).layoutWeight(1)
              Text(this.appVersion).fontSize(14).fontColor(MUTED)
            }.width('100%').constraintSize({ minHeight: 52 }).padding({ left: 22, right: 18 })
          }
        }
        if (this.root && (!this.filter.trim() || ui('退出登录', this.locale).toLowerCase().includes(this.filter.trim().toLowerCase()))) {
          ListItem() {
            Column() {
              Divider().color(RULE)
              Button(ui('退出登录', this.locale)).buttonStyle(ButtonStyleMode.TEXTUAL).fontColor('#C54A50')
                .width('100%').height(51).onClick(() => this.onLogout())
            }.width('100%').padding({ left: 22, right: 18, top: 7 })
          }
        }
      }.width('100%').layoutWeight(1).scrollBar(BarState.Off)
        .contentEndOffset(Math.max(this.bottomInset + (this.embeddedInTab && this.root ? this.tabBottomReserve : 0), this.keyboardInset) + 14)
    }.width('100%').height('100%').padding({ top: this.topInset, left: this.leftInset, right: this.rightInset }).backgroundColor(PAPER)
  }
}
