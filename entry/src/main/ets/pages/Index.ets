import { common } from '@kit.AbilityKit';
import { uiMaterial } from '@kit.ArkUI';
import { QmartBugReporterSheet, QmartBugSdk } from '@qmart/bug-sdk';
import { AccountMenu } from '../components/AccountMenu';
import { CloudLoginCard } from '../components/CloudLoginCard';
import { ComposeFloatingButton } from '../components/ComposeFloatingButton';
import { SettingsMenu } from '../components/SettingsMenu';
import { AppController } from '../core/AppController';
import { CachedAccount } from '../core/CacheStore';
import { PC_DECOR_HEIGHT_VP } from '../core/DisplayLayoutPolicy';
import { DEFAULT_FEED_DENSITY, FeedDensity } from '../core/FeedDensityPolicy';
import { PostData, ProfileData } from '../core/FeedModels';
import { postDataToLegacyProfile } from '../core/LegacyBridge';
import { PENDING_DEEP_LINK_KEY, PENDING_DEEP_LINK_SEQ_KEY } from '../core/QidPushService';
import { WindowDisplayAdapter } from '../core/WindowDisplayAdapter';
import {
  accentForeground,
  DEFAULT_ACCENT,
  DEFAULT_TAB_HEIGHT,
  DEFAULT_TAB_MATERIAL,
  TAB_MATERIAL_STYLES
} from '../data/AppearancePreferences';
import {
  BRIDGE_ACCOUNTS_SYNC_SEQ_KEY,
  BRIDGE_ENABLED_KEY,
  BRIDGE_PROXY_MEDIA_KEY,
  BRIDGE_TOKEN_KEY,
  BRIDGE_URL_KEY,
  VPS_BRIDGE_ROUTE
} from '../data/BridgePreferences';
import { KnownAccount } from '../data/ReaderStore';
import { LAUNCHER_ICON_STORAGE_KEY, launcherIconImage } from '../data/LauncherIconChoices';
import { ui } from '../i18n/LanguageSettings';
import { ChatView } from '../ui/ChatView';
import { AnimatedBrandIconV2 } from '../ui/AnimatedBrandIconV2';
import { ComposeSheetV2 } from '../ui/ComposeSheetV2';
import { HomeFeedView } from '../ui/HomeFeedView';
import { PhotoViewerOverlay, WebSheetOverlay } from '../ui/MediaAndWebOverlays';
import { NotificationsView } from '../ui/NotificationsView';
import { AvatarV2 } from '../ui/PostCardV2';
import { PostDetailView } from '../ui/PostDetailView';
import { PostMenuRunner } from '../ui/PostMenuRunner';
import { ProfileView } from '../ui/ProfileView';
import { SearchView } from '../ui/SearchView';
import { VideoPlayerOverlay } from '../ui/VideoPlayerOverlay';
import { interceptHiddenWebRequest } from '../web/HiddenWebFilter';
import { Profile, X_LOGIN, X_ORIGIN } from '../web/XPage';

const INK: Resource = $r('app.color.ink');
const MUTED: Resource = $r('app.color.muted');
const PAPER: Resource = $r('app.color.paper');
const SOFT: Resource = $r('app.color.soft');
const RULE: Resource = $r('app.color.rule');
const DRAWER_SHADOW: Resource = $r('app.color.drawer_shadow');
const SIDE_RAIL_WIDTH = 84;

interface BottomTabSpec {
  index: number;
  label: string;
  icon: Resource;
  activeIcon: Resource;
}

const BOTTOM_TABS: BottomTabSpec[] = [
  { index: 0, label: '首页', icon: $r('app.media.nav_home'), activeIcon: $r('app.media.nav_home_filled') },
  { index: 1, label: '搜索', icon: $r('app.media.nav_search'), activeIcon: $r('app.media.nav_search_filled') },
  { index: 2, label: '通知', icon: $r('app.media.nav_bell'), activeIcon: $r('app.media.nav_bell_filled') },
  { index: 3, label: '私信', icon: $r('app.media.nav_message'), activeIcon: $r('app.media.nav_message_filled') },
  { index: 4, label: '设置', icon: $r('app.media.menu_settings'), activeIcon: $r('app.media.nav_settings_filled') }
];

@ComponentV2
struct ToastOverlayV2 {
  @Param @Require ctrl: AppController;

  build() {
    if (this.ctrl.sessionState.toastText) {
      Text(this.ctrl.sessionState.toastText)
        .fontSize(13)
        .fontColor(Color.White)
        .padding({ left: 16, right: 16, top: 8, bottom: 8 })
        .borderRadius(18)
        .backgroundColor('#CC14171A')
        .margin({
          bottom: (this.ctrl.theme.usesSideRail() ?
            (this.ctrl.theme.bottomInset + 20) :
            (this.ctrl.theme.tabHeight + this.ctrl.theme.bottomInset + 24)) + this.ctrl.theme.keyboardInset
        })
        .hitTestBehavior(HitTestMode.None)
    }
  }
}

@ComponentV2
struct BridgeUpgradeBannerV2 {
  @Param @Require ctrl: AppController;
  @Param onOpenSettings: () => void = () => {};

  build() {
    if (this.ctrl.bridgeUpgrade.phase !== 'idle' && !this.ctrl.videoDeck.open && !this.ctrl.photoOverlay.open) {
      Column() {
        Row({ space: 10 }) {
          if (this.ctrl.bridgeUpgrade.phase === 'upgrading') {
            LoadingProgress().width(18).height(18).color(this.ctrl.theme.accent)
          } else {
            Circle()
              .width(8)
              .height(8)
              .fill(this.ctrl.bridgeUpgrade.phase === 'done'
                ? '#188038'
                : (this.ctrl.bridgeUpgrade.phase === 'error' ? '#C54A50' : '#D97706'))
          }
          Column({ space: 2 }) {
            Text(this.ctrl.bridgeUpgrade.phase === 'upgrading'
              ? `正在升级 VPS API（v${this.ctrl.bridgeUpgrade.remoteVersion} → v${this.ctrl.bridgeUpgrade.targetVersion}）`
              : (this.ctrl.bridgeUpgrade.phase === 'done'
                ? `✓ VPS API 已升级至 v${this.ctrl.bridgeUpgrade.remoteVersion || this.ctrl.bridgeUpgrade.targetVersion}`
                : (this.ctrl.bridgeUpgrade.phase === 'error'
                  ? `VPS API 自动升级失败（目标 v${this.ctrl.bridgeUpgrade.targetVersion}）`
                  : `发现 VPS API 新版本（v${this.ctrl.bridgeUpgrade.remoteVersion} → v${this.ctrl.bridgeUpgrade.targetVersion}）`)))
              .fontSize(13)
              .fontWeight(FontWeight.Bold)
              .fontColor(INK)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Text(this.ctrl.bridgeUpgrade.phase === 'upgrading'
              ? (this.ctrl.bridgeUpgrade.stage || ui('正在上传最新服务端代码并重启容器…', this.ctrl.theme.locale))
              : (this.ctrl.bridgeUpgrade.phase === 'done'
                ? ui('所有多账号与缓存均已无损保留', this.ctrl.theme.locale)
                : (this.ctrl.bridgeUpgrade.phase === 'error'
                  ? (this.ctrl.bridgeUpgrade.errorText || ui('请重试或前往设置查看升级方式', this.ctrl.theme.locale))
                  : ui('升级一次至 v1.6.2+ 后即可开启云端免 SSH 自动热更新', this.ctrl.theme.locale))))
              .fontSize(11.5)
              .fontColor(this.ctrl.bridgeUpgrade.phase === 'error' ? '#C54A50' : MUTED)
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)

          if (this.ctrl.bridgeUpgrade.phase === 'prompt') {
            Button(ui('去升级', this.ctrl.theme.locale), { type: ButtonType.Capsule })
              .height(28)
              .fontSize(12)
              .fontColor(accentForeground(this.ctrl.theme.accent))
              .backgroundColor(this.ctrl.theme.accent)
              .padding({ left: 10, right: 10 })
              .onClick(() => {
                this.ctrl.dismissBridgeUpgradeBanner();
                this.onOpenSettings();
              })
            Text(ui('稍后', this.ctrl.theme.locale))
              .fontSize(12)
              .fontColor(MUTED)
              .padding({ left: 4, right: 2, top: 4, bottom: 4 })
              .onClick(() => this.ctrl.dismissBridgeUpgradeBanner())
          } else if (this.ctrl.bridgeUpgrade.phase === 'error') {
            Button(ui('重试', this.ctrl.theme.locale), { type: ButtonType.Capsule })
              .height(28)
              .fontSize(12)
              .fontColor(accentForeground(this.ctrl.theme.accent))
              .backgroundColor(this.ctrl.theme.accent)
              .padding({ left: 10, right: 10 })
              .onClick(() => { this.ctrl.startBridgeApiAutoUpgrade(); })
            Text(ui('设置', this.ctrl.theme.locale))
              .fontSize(12)
              .fontColor(this.ctrl.theme.accent)
              .padding({ left: 4, right: 2, top: 4, bottom: 4 })
              .onClick(() => {
                this.ctrl.dismissBridgeUpgradeBanner();
                this.onOpenSettings();
              })
            Text('✕')
              .fontSize(13)
              .fontColor(MUTED)
              .padding({ left: 4, right: 2, top: 4, bottom: 4 })
              .onClick(() => this.ctrl.dismissBridgeUpgradeBanner())
          }
        }
        .width('100%')
        .constraintSize({ maxWidth: 520 })
        .padding({ left: 12, right: 12, top: 10, bottom: 10 })
        .borderRadius(14)
        .backgroundColor(PAPER)
        .border({ width: 0.8, color: RULE })
        .shadow({ radius: 14, color: '#24000000', offsetX: 0, offsetY: 4 })
        .alignItems(VerticalAlign.Center)
      }
      .width('100%')
      .padding({
        left: 14 + this.ctrl.theme.leftInset,
        right: 14 + this.ctrl.theme.rightInset,
        top: this.ctrl.theme.statusInset + 8
      })
      .alignItems(HorizontalAlign.Center)
      .position({ x: 0, y: 0 })
      .hitTestBehavior(HitTestMode.Transparent)
    }
  }
}

@ComponentV2
struct QwitterShell {
  @Param @Require ctrl: AppController;
  @Param @Require settingsPaths: NavPathStack;
  @Param dark: boolean = false;
  @Param onRegisterSettingsBack: (fn: (() => void) | null) => void = () => {};
  @Param onOpenBugReport: () => void = () => {};
  @Local private hookScriptsReady: boolean = false;
  @Local private webReadyToMount: boolean = false;
  @Local private settingsHasSubpage: boolean = false;
  private cachedMaterialIdx: number = -1;
  private cachedMaterial: uiMaterial.ImmersiveMaterial | null = null;
  private cachedAccountsRef?: CachedAccount[];
  private cachedKnownAccounts: KnownAccount[] = [];
  private cachedOwnProfileRef: ProfileData | null = null;
  private cachedOwnLegacyProfile: Profile | null = null;
  private lastHomeNavTapAt: number = 0;

  private openCloudAccountSwitch(): void {
    this.ctrl.openSettings();
    this.settingsPaths.clear(false);
    this.settingsPaths.pushPathByName(VPS_BRIDGE_ROUTE, null, !this.ctrl.theme.pcBorderless);
    this.ctrl.showToast(ui('已跳转至云端登录，可在此切换或重新登录 X 账号', this.ctrl.theme.locale));
  }

  private handleNavTabTap(idx: number): void {
    if (idx === 4 && this.ctrl.sessionState.activeNavTab === 4 && this.settingsPaths.size() > 0) {
      this.settingsPaths.clear(!this.ctrl.theme.pcBorderless);
      this.settingsHasSubpage = false;
      return;
    }
    if (idx !== 0) {
      this.lastHomeNavTapAt = 0;
      this.ctrl.selectNavTab(idx);
      return;
    }
    const wasOnHome = this.ctrl.sessionState.activeNavTab === 0 &&
      !this.ctrl.detail.open &&
      !this.ctrl.profile.open &&
      !this.ctrl.sessionState.settingsOpen &&
      !this.ctrl.sessionState.drawerOpen;
    const now = Date.now();
    const isDoubleTap = (now - this.lastHomeNavTapAt) <= 420;
    this.lastHomeNavTapAt = isDoubleTap ? 0 : now;
    if (!wasOnHome) {
      this.ctrl.selectNavTab(0, false);
      return;
    }
    if (isDoubleTap) {
      this.ctrl.requestHomeScrollTop(true);
    } else {
      this.ctrl.requestHomeScrollTop(false);
    }
  }

  private ownLegacyProfile(): Profile | null {
    const p = this.ctrl.sessionState.ownProfile;
    if (!p) {
      this.cachedOwnProfileRef = null;
      this.cachedOwnLegacyProfile = null;
      return null;
    }
    if (this.cachedOwnProfileRef !== p) {
      this.cachedOwnProfileRef = p;
      this.cachedOwnLegacyProfile = postDataToLegacyProfile(p);
    }
    return this.cachedOwnLegacyProfile;
  }

  @Computed
  get settingsOpenState(): boolean {
    return this.ctrl.sessionState.settingsOpen;
  }

  @Monitor('settingsOpenState')
  onSettingsOpenChanged(): void {
    if (!this.settingsOpenState) {
      this.settingsPaths.clear(false);
    }
  }

  aboutToAppear(): void {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    this.ctrl.start(context).then(() => {
      this.hookScriptsReady = true;
      this.webReadyToMount = true;
    }).catch(() => {
      this.webReadyToMount = true;
    });
  }

  private isLoginGateActive(): boolean {
    return this.ctrl.sessionState.needsLogin && this.ctrl.home.count0 === 0 && this.ctrl.home.count1 === 0;
  }

  private settingsInsideSideRail(): boolean {
    return this.ctrl.theme.pcBorderless && this.ctrl.theme.usesSideRail() && !this.isLoginGateActive();
  }

  private hasBlockingOverlay(): boolean {
    return this.ctrl.videoDeck.open ||
      this.ctrl.photoOverlay.open ||
      this.ctrl.webSheet.open ||
      this.ctrl.compose.open ||
      this.ctrl.sessionState.settingsOpen ||
      this.ctrl.sessionState.drawerOpen ||
      this.ctrl.theme.keyboardInset > 0;
  }

  private toKnownAccounts(list: CachedAccount[]): KnownAccount[] {
    if (this.cachedAccountsRef === list) return this.cachedKnownAccounts;
    const out: KnownAccount[] = [];
    for (let i = 0; i < list.length; i++) {
      const k = new KnownAccount();
      k.handle = list[i].handle;
      k.name = list[i].name;
      k.avatar = list[i].avatar;
      k.seen = list[i].seen;
      out.push(k);
    }
    this.cachedAccountsRef = list;
    this.cachedKnownAccounts = out;
    return out;
  }

  private tabMaterial(): uiMaterial.ImmersiveMaterial {
    const idx = Math.max(0, Math.min(this.ctrl.theme.tabMaterial, TAB_MATERIAL_STYLES.length - 1));
    if (this.cachedMaterial && this.cachedMaterialIdx === idx) {
      return this.cachedMaterial;
    }
    this.cachedMaterialIdx = idx;
    this.cachedMaterial = new uiMaterial.ImmersiveMaterial({
      style: TAB_MATERIAL_STYLES[idx],
      materialColor: Color.Transparent,
      interactive: true,
      applyShadow: true,
      lightEffect: { color: Color.White }
    });
    return this.cachedMaterial;
  }

  @Builder
  tabIcon(tab: BottomTabSpec) {
    Column({ space: this.ctrl.theme.tabLabels ? 2 : 0 }) {
      Image(this.ctrl.sessionState.activeNavTab === tab.index ? tab.activeIcon : tab.icon)
        .width(this.ctrl.theme.tabLabels ? 20 : 22)
        .height(this.ctrl.theme.tabLabels ? 20 : 22)
        .draggable(false)
        .fillColor(this.ctrl.sessionState.activeNavTab === tab.index ? this.ctrl.theme.accentInk : INK)
      if (this.ctrl.theme.tabLabels) {
        Text(ui(tab.label, this.ctrl.theme.locale))
          .width('100%')
          .fontSize(10)
          .lineHeight(12)
          .textAlign(TextAlign.Center)
          .fontColor(this.ctrl.sessionState.activeNavTab === tab.index ? this.ctrl.theme.accentInk : INK)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .accessibilityText(ui(tab.label, this.ctrl.theme.locale))
  }

  @Builder
  sideRail() {
    Column() {
      Scroll() {
        Column({ space: this.ctrl.theme.compactLandscape() ? 4 : 10 }) {
          if (this.ctrl.theme.pcBorderless) {
            Stack({ alignContent: Alignment.Center }) {
              AnimatedBrandIconV2({
                iconId: this.ctrl.theme.launcherIcon,
                iconSize: 26,
                radius: 7,
                refreshing: this.ctrl.home.refreshing,
                triggerSeq: this.ctrl.home.refreshTriggerSeq,
                onTap: () => {
                  if (this.ctrl.sessionState.activeNavTab === 0 && !this.ctrl.sessionState.settingsOpen &&
                      !this.ctrl.detail.open && !this.ctrl.profile.open) {
                    this.ctrl.requestHomeScrollTop(true);
                  } else {
                    this.ctrl.selectNavTab(0, false);
                  }
                }
              })
            }
            .width('100%')
            .height(PC_DECOR_HEIGHT_VP)
            .accessibilityText('Qwitter')
          } else {
            Column() {
              AnimatedBrandIconV2({
                iconId: this.ctrl.theme.launcherIcon,
                iconSize: this.ctrl.theme.compactLandscape() ? 24 : 30,
                radius: this.ctrl.theme.compactLandscape() ? 6 : 8,
                refreshing: this.ctrl.home.refreshing,
                triggerSeq: this.ctrl.home.refreshTriggerSeq,
                onTap: () => {
                  if (this.ctrl.sessionState.activeNavTab === 0 && !this.ctrl.sessionState.settingsOpen &&
                      !this.ctrl.detail.open && !this.ctrl.profile.open) {
                    this.ctrl.requestHomeScrollTop(true);
                  } else {
                    this.ctrl.selectNavTab(0, false);
                  }
                }
              })
            }
            .margin({
              top: this.ctrl.theme.statusInset + (this.ctrl.theme.compactLandscape() ? 4 : 14)
            })
            .accessibilityText('Qwitter')
          }

          Row() {
            AvatarV2({ src: this.ctrl.sessionState.ownAvatar, diameter: this.ctrl.theme.compactLandscape() ? 30 : 36 })
          }
          .padding({
            top: this.ctrl.theme.compactLandscape() ? 0 : 2,
            bottom: this.ctrl.theme.compactLandscape() ? 2 : 4
          })
          .constraintSize({ minWidth: 40, minHeight: 40 })
          .justifyContent(FlexAlign.Center)
          .accessibilityText(ui('账号菜单', this.ctrl.theme.locale))
          .onClick(() => { this.ctrl.sessionState.drawerOpen = true; })

          ForEach(BOTTOM_TABS, (tab: BottomTabSpec) => {
            Column({ space: this.ctrl.theme.compactLandscape() ? 2 : 3 }) {
              Image((this.ctrl.sessionState.activeNavTab === tab.index && !(this.ctrl.theme.pcBorderless && this.ctrl.sessionState.settingsOpen)) ? tab.activeIcon : tab.icon)
                .width(this.ctrl.theme.compactLandscape() ? 18 : 22)
                .height(this.ctrl.theme.compactLandscape() ? 18 : 22)
                .draggable(false)
                .fillColor((this.ctrl.sessionState.activeNavTab === tab.index && !(this.ctrl.theme.pcBorderless && this.ctrl.sessionState.settingsOpen)) ? this.ctrl.theme.accentInk : INK)
              Text(ui(tab.label, this.ctrl.theme.locale))
                .fontSize(this.ctrl.theme.compactLandscape() ? 10 : 11)
                .fontWeight((this.ctrl.sessionState.activeNavTab === tab.index && !(this.ctrl.theme.pcBorderless && this.ctrl.sessionState.settingsOpen)) ? FontWeight.Bold : FontWeight.Medium)
                .fontColor((this.ctrl.sessionState.activeNavTab === tab.index && !(this.ctrl.theme.pcBorderless && this.ctrl.sessionState.settingsOpen)) ? this.ctrl.theme.accentInk : INK)
                .maxLines(1)
            }
            .width(68)
            .height(this.ctrl.theme.compactLandscape() ? 42 : 54)
            .borderRadius(this.ctrl.theme.compactLandscape() ? 10 : 14)
            .backgroundColor((this.ctrl.sessionState.activeNavTab === tab.index && !(this.ctrl.theme.pcBorderless && this.ctrl.sessionState.settingsOpen)) ? SOFT : Color.Transparent)
            .justifyContent(FlexAlign.Center)
            .alignItems(HorizontalAlign.Center)
            .accessibilityText(ui(tab.label, this.ctrl.theme.locale))
            .onClick(() => this.handleNavTabTap(tab.index))
          }, (tab: BottomTabSpec) => 'rail:' + tab.index.toString())

          Blank().constraintSize({ minHeight: this.ctrl.theme.compactLandscape() ? 6 : 12 })

          Button({ type: ButtonType.Circle }) {
            SymbolGlyph($r('sys.symbol.plus'))
              .fontSize(this.ctrl.theme.compactLandscape() ? 17 : 20)
              .fontColor([accentForeground(this.ctrl.theme.accent)])
          }
          .width(40)
          .height(40)
          .backgroundColor(this.ctrl.theme.accent)
          .accessibilityText(ui('发帖', this.ctrl.theme.locale))
          .onClick(() => this.ctrl.openCompose(null))
        }
        .width('100%')
        .constraintSize({ minHeight: '100%' })
        .alignItems(HorizontalAlign.Center)
        .padding({
          bottom: Math.max(this.ctrl.theme.compactLandscape() ? 6 : 10, this.ctrl.theme.bottomInset + 6)
        })
      }
      .width('100%')
      .height('100%')
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
    }
    .width(SIDE_RAIL_WIDTH + this.ctrl.theme.leftInset)
    .height('100%')
    .padding({
      left: 6 + this.ctrl.theme.leftInset,
      right: 6
    })
    .backgroundColor(PAPER)
    .border({ width: { right: 0.7 }, color: RULE })
  }

  @Builder
  primaryTabContent() {
    Stack() {
      Column() {
        HomeFeedView({
          ctrl: this.ctrl,
          onOpenDrawer: () => { this.ctrl.sessionState.drawerOpen = true; },
          onOpenSettings: () => this.ctrl.openSettings()
        })
      }
      .width('100%')
      .height('100%')
      .visibility(this.ctrl.sessionState.activeNavTab === 0 ? Visibility.Visible : Visibility.None)

      Column() {
        SearchView({ ctrl: this.ctrl })
      }
      .width('100%')
      .height('100%')
      .visibility(this.ctrl.sessionState.activeNavTab === 1 ? Visibility.Visible : Visibility.None)

      Column() {
        NotificationsView({
          ctrl: this.ctrl,
          onOpenDrawer: () => { this.ctrl.sessionState.drawerOpen = true; }
        })
      }
      .width('100%')
      .height('100%')
      .visibility(this.ctrl.sessionState.activeNavTab === 2 ? Visibility.Visible : Visibility.None)

      // Lazy-mount ChatView on first Tab 3 visit; keep alive & parked off-tab so re-entering DM is instant (0ms)!
      if (this.ctrl.chat.chatEverOpened) {
        Column() {
          ChatView({
            ctrl: this.ctrl,
            onOpenDrawer: () => { this.ctrl.sessionState.drawerOpen = true; }
          })
        }
        .width('100%')
        .height('100%')
        .visibility(this.ctrl.sessionState.activeNavTab === 3 ? Visibility.Visible : Visibility.None)
      }

      // Tab 4: Settings embedded directly as a first-class tab (keeps side rail on PC/tablet, floating bar on portrait root)
      Column() {
        SettingsMenu({
          handle: this.ctrl.sessionState.ownHandle,
          topInset: this.ctrl.theme.statusInset,
          bottomInset: this.ctrl.theme.bottomInset,
          leftInset: 0,
          rightInset: 0,
          pcBorderless: this.ctrl.theme.pcBorderless,
          embeddedInTab: true,
          tabBottomReserve: this.ctrl.theme.usesSideRail() ? 0 : (this.ctrl.theme.tabHeight + 24),
          paths: this.settingsPaths,
          onRegisterBack: (fn: (() => void) | null) => this.onRegisterSettingsBack(fn),
          onSubpageChange: (hasSubpage: boolean) => { this.settingsHasSubpage = hasSubpage; },
          onClose: () => {
            this.settingsPaths.clear(false);
            this.settingsHasSubpage = false;
            this.ctrl.selectNavTab(0, false);
          },
          onOpenXSettings: () => {
            this.ctrl.openWebSheet(ui('X 账号设置', this.ctrl.theme.locale), '/settings', false);
          },
          onOpenBugReport: () => this.onOpenBugReport(),
          onOpenLogin: () => {
            this.ctrl.openWebSheet(ui('登录 X', this.ctrl.theme.locale), X_LOGIN, true);
          },
          onOpenAddLocalAccount: () => {
            this.ctrl.openLocalWebLoginForNewAccount();
          },
          onSwitchBridgeAccount: (h: string) => {
            this.ctrl.switchBridgeAccount(h);
          },
          onRemoveBridgeAccount: (h: string) => {
            this.ctrl.removeBridgeAccount(h);
          },
          onBridgeSessionSynced: (h: string, n: string, a: string) => {
            this.ctrl.onBridgeSessionSynced(h, n, a);
          },
          onLogout: () => { this.ctrl.logout().catch(() => {}); }
        })
      }
      .width('100%')
      .height('100%')
      .visibility(this.ctrl.sessionState.activeNavTab === 4 ? Visibility.Visible : Visibility.None)
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  profileAndDetailOverlays() {
    // Fixed tree order + zIndex swap keeps both overlays alive with scroll position intact!
    if (this.ctrl.profile.open) {
      Column() {
        ProfileView({ ctrl: this.ctrl })
      }
      .width('100%')
      .height('100%')
      .zIndex(this.ctrl.theme.activeOverlay === 'profile' ? 4 : 3)
    }
    if (this.ctrl.detail.open) {
      Column() {
        PostDetailView({ ctrl: this.ctrl })
      }
      .width('100%')
      .height('100%')
      .zIndex(this.ctrl.theme.activeOverlay === 'detail' ? 4 : 3)
    }
  }

  @Builder
  bottomBar() {
    // Native HarmonyOS 6 floating liquid-glass Tabs bar constrained to pill footprint
    // so left/right screen margins never compete with timeline vertical swipe gestures.
    Tabs({ barPosition: BarPosition.End, index: this.ctrl.sessionState.activeNavTab }) {
      ForEach(BOTTOM_TABS, (tab: BottomTabSpec) => {
        TabContent() {}.hitTestBehavior(HitTestMode.None).tabBar(this.tabIcon(tab))
      }, (tab: BottomTabSpec) => tab.index.toString())
    }
    .width(332)
    .height(this.ctrl.theme.tabHeight + 11 + this.ctrl.theme.bottomInset)
    .scrollable(false)
    .animationMode(AnimationMode.NO_ANIMATION)
    .animationDuration(0)
    .barMode(BarMode.Fixed)
    .barHeight(this.ctrl.theme.tabHeight)
    .barOverlap(true)
    .barFloatingStyle({
      barWidth: { smallBarWidth: 296, mediumBarWidth: 300, largeBarWidth: 300 },
      barSideMargin: 12,
      barBottomMargin: 7 + this.ctrl.theme.bottomInset,
      maskHeight: 0,
      maskColor: Color.Transparent,
      systemMaterial: this.tabMaterial(),
      adaptToHandedness: false
    })
    .backgroundColor(Color.Transparent)
    .hitTestBehavior(HitTestMode.Transparent)
    .onTabBarClick((idx: number) => this.handleNavTabTap(idx))
  }

  @Builder
  loginPrompt() {
    Scroll() {
      Column({ space: 16 }) {
        Image(launcherIconImage(this.ctrl.theme.launcherIcon))
          .width(64)
          .height(64)
          .borderRadius(16)
          .clip(true)
          .draggable(false)
        Text(ui('欢迎使用 Qwitter', this.ctrl.theme.locale))
          .fontSize(22).fontWeight(FontWeight.Bold).fontColor(INK)

        if (this.ctrl.theme.bridgeActive) {
          Text(ui('已启用私人中继服务器（VPS），可直接通过云端桌面浏览器安全登录 X，无需在本机 WebView 登录。', this.ctrl.theme.locale))
            .fontSize(13.5).lineHeight(19).fontColor(MUTED).textAlign(TextAlign.Center)
            .padding({ left: 16, right: 16 })

          CloudLoginCard({
            serverUrl: AppStorage.get<string>(BRIDGE_URL_KEY) || '',
            token: AppStorage.get<string>(BRIDGE_TOKEN_KEY) || '',
            onSuccess: (h: string, n: string, a: string) => {
              this.ctrl.onBridgeSessionSynced(h, n, a);
            },
            onFallbackLocalSync: () => {
              this.ctrl.openWebSheet(ui('登录 X', this.ctrl.theme.locale), X_LOGIN, true);
            }
          })
            .constraintSize({ maxWidth: 440 })

          Row({ space: 16 }) {
            Button(ui('VPS 设置', this.ctrl.theme.locale))
              .buttonStyle(ButtonStyleMode.TEXTUAL).fontSize(13).fontColor(this.ctrl.theme.accentInk)
              .onClick(() => this.ctrl.openSettings())
            Button(ui('改用本机网页登录', this.ctrl.theme.locale))
              .buttonStyle(ButtonStyleMode.TEXTUAL).fontSize(13).fontColor(MUTED)
              .onClick(() => this.ctrl.openWebSheet(ui('登录 X', this.ctrl.theme.locale), X_LOGIN, true))
          }
        } else {
          Text(ui('通过官方 X 网页安全登录，或一键部署私人 VPS 在云端登录（防风控 + 自动推送）。', this.ctrl.theme.locale))
            .fontSize(14).fontColor(MUTED).textAlign(TextAlign.Center).padding({ left: 28, right: 28 })
          Button(ui('登录 X 账号', this.ctrl.theme.locale))
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor(accentForeground(this.ctrl.theme.accent))
            .height(44)
            .padding({ left: 28, right: 28 })
            .borderRadius(22)
            .backgroundColor(this.ctrl.theme.accent)
            .onClick(() => this.ctrl.openWebSheet(ui('登录 X', this.ctrl.theme.locale), X_LOGIN, true))
          Button(ui('配置 / 一键部署私人 VPS（免本机登录）', this.ctrl.theme.locale))
            .fontSize(13.5)
            .fontColor(this.ctrl.theme.accentInk)
            .backgroundColor(SOFT)
            .height(40)
            .padding({ left: 20, right: 20 })
            .borderRadius(20)
            .onClick(() => this.ctrl.openSettings())
        }
      }
      .width('100%')
      .constraintSize({ minHeight: '100%' })
      .padding({
        left: 20,
        right: 20,
        top: this.ctrl.theme.statusInset + 24,
        bottom: Math.max(this.ctrl.theme.bottomInset, this.ctrl.theme.keyboardInset) + 28
      })
      .justifyContent(FlexAlign.Center)
      .alignItems(HorizontalAlign.Center)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(PAPER)
    .scrollBar(BarState.Off)
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      // 1. SINGLE resident ArkWeb engine — completely skipped in VPS Bridge mode (0 background WebViews!)
      if (this.webReadyToMount && !this.ctrl.theme.bridgeActive) {
        Web({ src: X_ORIGIN + '/home', controller: this.ctrl.session.controller })
          .width('100%')
          .height('100%')
          .opacity(0)
          .focusable(false)
          .hitTestBehavior(HitTestMode.None)
          .accessibilityLevel('no-hide-descendants')
          .javaScriptAccess(true)
          .domStorageAccess(true)
          .databaseAccess(true)
          .fileAccess(false)
          .onlineImageAccess(false)
          .mixedMode(MixedMode.None)
          .runJavaScriptOnDocumentStart(this.hookScriptsReady ? this.ctrl.session.getDocumentStartScripts() : [])
          .onInterceptRequest((event) => interceptHiddenWebRequest(event))
          .onControllerAttached(() => this.ctrl.session.onControllerAttached())
          .onPageBegin((event) => {
            if (event && event.url) this.ctrl.session.onPageBegin(event.url);
          })
          .onPageVisible((event) => {
            if (event && event.url) this.ctrl.session.onPageVisible(event.url);
          })
          .onProgressChange((event) => {
            if (event) this.ctrl.session.onProgressChange(event.newProgress);
          })
          .onPageEnd((event) => {
            if (event && event.url) this.ctrl.session.onPageEnd(event.url);
          })
          .onErrorReceive((event) => {
            if (event) {
              this.ctrl.session.onErrorReceive(
                event.error.getErrorInfo(),
                event.request.isMainFrame(),
                event.error.getErrorCode()
              );
            }
          })
          .onRenderExited(() => {
            this.ctrl.session.loadHome(true);
          })
      }

      // 1b. On-demand isolated PostMenuRunner (Delete / Follow / Mute / Block; skipped in VPS Bridge mode!)
      if (!this.ctrl.theme.bridgeActive && this.ctrl.postMenu.active && this.ctrl.postMenu.action) {
        PostMenuRunner({
          action: this.ctrl.postMenu.action,
          locale: this.ctrl.theme.locale,
          onFinish: (stage: string) => this.ctrl.finishPostMenuAction(stage)
        })
      }

      // 2. Primary tab content (or Login gate)
      if (this.isLoginGateActive()) {
        this.loginPrompt()
      } else if (this.ctrl.theme.usesSideRail()) {
        // PC / 2in1 / Car / HiCar / HarmonyOS Space / External Big-Screen full-bleed landscape shell
        Row() {
          this.sideRail()

          Stack() {
            Row() {
              if (this.ctrl.theme.usesSplitPane()) {
                // Keep primaryTabContent mounted behind ProfileView so Home/Chat scroll state & WebView survive!
                Stack() {
                  Column() {
                    this.primaryTabContent()
                  }
                  .width('100%')
                  .height('100%')
                  .visibility(this.ctrl.profile.open ? Visibility.None : Visibility.Visible)

                  if (this.ctrl.profile.open) {
                    ProfileView({ ctrl: this.ctrl })
                  }
                }
                .layoutWeight(1)
                .height('100%')
                .padding({ right: this.ctrl.detail.open ? 0 : this.ctrl.theme.rightInset })

                if (this.ctrl.detail.open) {
                  Column() {
                    PostDetailView({ ctrl: this.ctrl })
                  }
                  .width('46%')
                  .constraintSize({ minWidth: 380, maxWidth: 580 })
                  .height('100%')
                  .padding({ right: this.ctrl.theme.rightInset })
                  .border({ width: { left: 0.7 }, color: RULE })
                }
              } else {
                Stack() {
                  this.primaryTabContent()
                  this.profileAndDetailOverlays()
                }
                .layoutWeight(1)
                .height('100%')
                .padding({ right: this.ctrl.theme.rightInset })
              }
            }
            .width('100%')
            .height('100%')
            .visibility(this.settingsInsideSideRail() && this.ctrl.sessionState.settingsOpen ? Visibility.None : Visibility.Visible)

            // Keep left side rail visible across Settings & its 2nd/3rd-level subpages on PC/2in1!
            if (this.settingsInsideSideRail() && this.ctrl.sessionState.settingsOpen) {
              SettingsMenu({
                handle: this.ctrl.sessionState.ownHandle,
                topInset: this.ctrl.theme.statusInset,
                bottomInset: this.ctrl.theme.bottomInset,
                leftInset: 0,
                rightInset: this.ctrl.theme.rightInset,
                pcBorderless: true,
                paths: this.settingsPaths,
                onRegisterBack: (fn: (() => void) | null) => this.onRegisterSettingsBack(fn),
                onClose: () => {
                  this.settingsPaths.clear(false);
                  this.ctrl.closeSettings();
                },
                onOpenXSettings: () => {
                  this.ctrl.openWebSheet(ui('X 账号设置', this.ctrl.theme.locale), '/settings', false);
                },
                onOpenBugReport: () => this.onOpenBugReport(),
                onOpenLogin: () => {
                  this.ctrl.openWebSheet(ui('登录 X', this.ctrl.theme.locale), X_LOGIN, true);
                },
                onOpenAddLocalAccount: () => {
                  this.ctrl.openLocalWebLoginForNewAccount();
                },
                onSwitchBridgeAccount: (h: string) => {
                  this.ctrl.switchBridgeAccount(h);
                },
                onRemoveBridgeAccount: (h: string) => {
                  this.ctrl.removeBridgeAccount(h);
                },
                onBridgeSessionSynced: (h: string, n: string, a: string) => {
                  this.ctrl.onBridgeSessionSynced(h, n, a);
                },
                onLogout: () => { this.ctrl.logout().catch(() => {}); }
              })
                .width('100%')
                .height('100%')
                .zIndex(5)
            }
          }
          .layoutWeight(1)
          .height('100%')
        }
        .width('100%')
        .height('100%')
      } else {
        Stack({ alignContent: Alignment.Bottom }) {
          this.primaryTabContent()

          if (!this.ctrl.detail.open && !this.ctrl.profile.open &&
              !this.ctrl.chat.activeConversation && !this.ctrl.chat.interactiveWeb &&
              !(this.ctrl.sessionState.activeNavTab === 4 && this.settingsHasSubpage) &&
              !this.hasBlockingOverlay()) {
            if (this.ctrl.sessionState.activeNavTab === 0) {
              ComposeFloatingButton({
                label: ui('发帖', this.ctrl.theme.locale),
                bottomOffset: this.ctrl.theme.bottomInset + this.ctrl.theme.tabHeight + 22,
                trackGrip: this.ctrl.theme.foreground && !this.hasBlockingOverlay(),
                onOpen: () => this.ctrl.openCompose(null)
              })
                .hitTestBehavior(HitTestMode.None)
            }
            this.bottomBar()
          }

          // 3 & 4. Portrait Profile / Post Detail overlays ordered by activeOverlay (zIndex preserves scroll!)
          this.profileAndDetailOverlays()
        }
        .width('100%')
        .height('100%')
        .padding({ left: this.ctrl.theme.leftInset, right: this.ctrl.theme.rightInset })
      }

      // 5. Left Account Drawer
      if (this.ctrl.sessionState.drawerOpen) {
        Row() {
          Column() {
            AccountMenu({
              handle: this.ctrl.sessionState.ownHandle,
              name: this.ctrl.sessionState.ownName,
              avatar: this.ctrl.sessionState.ownAvatar,
              topInset: this.ctrl.theme.statusInset,
              bottomInset: this.ctrl.theme.bottomInset,
              profile: this.ownLegacyProfile(),
              entries: this.ctrl.legacyStore.sidebarEntries(),
              accounts: this.toKnownAccounts(this.ctrl.sessionState.accounts),
              switching: this.ctrl.sessionState.switchingAccount,
              onProfile: () => {
                this.ctrl.sessionState.drawerOpen = false;
                this.ctrl.openProfile(this.ctrl.sessionState.ownHandle);
              },
              onSettings: () => {
                this.ctrl.sessionState.drawerOpen = false;
                this.ctrl.openSettings();
              },
              onWeb: (title: string, path: string) => {
                this.ctrl.sessionState.drawerOpen = false;
                if (this.ctrl.theme.bridgeActive && path === '/account/switch') {
                  this.openCloudAccountSwitch();
                  return;
                }
                this.ctrl.openWebSheet(title, path, path === '/account/switch');
              },
              onSwitchAccount: (targetHandle: string) => {
                this.ctrl.sessionState.drawerOpen = false;
                if (this.ctrl.theme.bridgeActive) {
                  if (targetHandle) {
                    this.ctrl.switchBridgeAccount(targetHandle);
                  } else {
                    this.openCloudAccountSwitch();
                  }
                  return;
                }
                this.ctrl.openWebSheet(ui('切换账号', this.ctrl.theme.locale), '/account/switch', true);
              },
              onAddAccount: () => {
                this.ctrl.sessionState.drawerOpen = false;
                if (this.ctrl.theme.bridgeActive) {
                  this.openCloudAccountSwitch();
                  return;
                }
                this.ctrl.openWebSheet(ui('添加账号', this.ctrl.theme.locale), '/account/switch', true);
              }
            })
          }
          .width('78%')
          .constraintSize({ maxWidth: 320 })
          .height('100%')
          .padding({ left: this.ctrl.theme.leftInset })
          .backgroundColor(PAPER)

          Column()
            .layoutWeight(1)
            .height('100%')
            .backgroundColor(DRAWER_SHADOW)
            .onClick(() => { this.ctrl.sessionState.drawerOpen = false; })
        }
        .width('100%')
        .height('100%')
        .zIndex(8)
      }

      // 6. Settings overlay (100% native local settings, 0 background WebViews; PC/2in1 wide keeps sideRail visible above)
      if (this.ctrl.sessionState.settingsOpen && !this.settingsInsideSideRail()) {
        SettingsMenu({
          handle: this.ctrl.sessionState.ownHandle,
          topInset: this.ctrl.theme.statusInset,
          bottomInset: this.ctrl.theme.bottomInset,
          leftInset: this.ctrl.theme.leftInset,
          rightInset: this.ctrl.theme.rightInset,
          pcBorderless: this.ctrl.theme.pcBorderless,
          paths: this.settingsPaths,
          onRegisterBack: (fn: (() => void) | null) => this.onRegisterSettingsBack(fn),
          onClose: () => {
            this.settingsPaths.clear(false);
            this.ctrl.closeSettings();
          },
          onOpenXSettings: () => {
            this.ctrl.openWebSheet(ui('X 账号设置', this.ctrl.theme.locale), '/settings', false);
          },
          onOpenBugReport: () => this.onOpenBugReport(),
          onOpenLogin: () => {
            this.ctrl.openWebSheet(ui('登录 X', this.ctrl.theme.locale), X_LOGIN, true);
          },
          onOpenAddLocalAccount: () => {
            this.ctrl.openLocalWebLoginForNewAccount();
          },
          onSwitchBridgeAccount: (h: string) => {
            this.ctrl.switchBridgeAccount(h);
          },
          onRemoveBridgeAccount: (h: string) => {
            this.ctrl.removeBridgeAccount(h);
          },
          onBridgeSessionSynced: (h: string, n: string, a: string) => {
            this.ctrl.onBridgeSessionSynced(h, n, a);
          },
          onLogout: () => { this.ctrl.logout().catch(() => {}); }
        })
          .zIndex(9)
      }

      // 7. Full-screen Photo Viewer overlay
      if (this.ctrl.photoOverlay.open) {
        PhotoViewerOverlay({
          photos: this.ctrl.photoOverlay.photos,
          initialIndex: this.ctrl.photoOverlay.index,
          imageQuality: this.ctrl.theme.imageQuality,
          topInset: this.ctrl.theme.statusInset,
          leftInset: this.ctrl.theme.leftInset,
          rightInset: this.ctrl.theme.rightInset,
          pcBorderless: this.ctrl.theme.pcBorderless,
          locale: this.ctrl.theme.locale,
          onClose: () => this.ctrl.closePhotos(),
          onToast: (msg: string) => this.ctrl.showToast(msg)
        })
          .zIndex(10)
      }

      // 8. Full-screen Qflick-Shorts-grade Ping-Pong Video Deck overlay (backed by X ImmersiveMedia recommendations)
      if (this.ctrl.videoDeck.open) {
        VideoPlayerOverlay({
          deck: this.ctrl.videoDeck,
          feedSession: this.ctrl.videoFeedSession,
          topInset: this.ctrl.theme.statusInset,
          bottomInset: this.ctrl.theme.bottomInset,
          leftInset: this.ctrl.theme.leftInset,
          rightInset: this.ctrl.theme.rightInset,
          pcBorderless: this.ctrl.theme.pcBorderless,
          bridgeActive: this.ctrl.theme.bridgeActive,
          accentInk: this.ctrl.theme.accentInk,
          locale: this.ctrl.theme.locale,
          onClose: () => this.ctrl.closeVideo(),
          onOpenPost: (p: PostData) => this.ctrl.openPost(p),
          onOpenProfile: (handle: string) => {
            this.ctrl.closeVideo();
            this.ctrl.openProfile(handle);
          },
          onReply: (p: PostData) => {
            this.ctrl.closeVideo();
            this.ctrl.openCompose(p);
          },
          onToast: (msg: string) => this.ctrl.showToast(msg)
        })
          .zIndex(11)
      }

      // 8b. 100% Native ArkUI V2 Compose & Reply Modal
      if (this.ctrl.compose.open) {
        ComposeSheetV2({
          ctrl: this.ctrl,
          replyTarget: this.ctrl.compose.replyTarget,
          quoteTarget: this.ctrl.compose.quoteTarget,
          seq: this.ctrl.compose.seq,
          topInset: this.ctrl.theme.statusInset,
          bottomInset: this.ctrl.theme.bottomInset,
          leftInset: this.ctrl.theme.leftInset,
          rightInset: this.ctrl.theme.rightInset,
          keyboardInset: this.ctrl.theme.keyboardInset,
          locale: this.ctrl.theme.locale,
          dark: this.dark,
          foreground: this.ctrl.theme.foreground,
          accentInk: this.ctrl.theme.accentInk,
          onClose: () => this.ctrl.closeCompose(),
          onSubmitted: (target: PostData | null, body: string, confirmedId: string) =>
            this.ctrl.onComposeSubmitted(target, body, confirmedId),
          onFallbackWeb: (url: string, title: string) => this.ctrl.fallbackComposeToWeb(url, title)
        })
          .zIndex(12)
      }

      // 9. On-demand Web Sheet (Login / Articles / External links / Optional Compose fallback)
      if (this.ctrl.webSheet.open) {
        WebSheetOverlay({
          title: this.ctrl.webSheet.title,
          url: this.ctrl.webSheet.url,
          isLogin: this.ctrl.webSheet.isLogin,
          foreground: this.ctrl.theme.foreground,
          accent: this.ctrl.theme.accent,
          topInset: this.ctrl.theme.statusInset,
          bottomInset: this.ctrl.theme.bottomInset,
          leftInset: this.ctrl.theme.leftInset,
          rightInset: this.ctrl.theme.rightInset,
          pcBorderless: this.ctrl.theme.pcBorderless,
          keyboardInset: this.ctrl.theme.keyboardInset,
          locale: this.ctrl.theme.locale,
          onClose: (completed: boolean) => this.ctrl.closeWebSheet(completed)
        })
          .zIndex(13)
      }

      // 9.5. Isolated VPS Bridge API Upgrade Status / Reminder Banner
      BridgeUpgradeBannerV2({
        ctrl: this.ctrl,
        onOpenSettings: () => {
          this.ctrl.openSettings();
          this.settingsPaths.clear(false);
          this.settingsPaths.pushPathByName(VPS_BRIDGE_ROUTE, null, !this.ctrl.theme.pcBorderless);
        }
      })
        .zIndex(14)

      // 10. Isolated Floating Toast (never invalidates parent shell on show/hide)
      ToastOverlayV2({ ctrl: this.ctrl })
        .zIndex(15)
        .hitTestBehavior(HitTestMode.None)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(PAPER)
    .onAreaChange((_old: Area, now: Area) => {
      const w = Math.round(Number(now.width) || 0);
      const h = Math.round(Number(now.height) || 0);
      if (w > 0 && h > 0) {
        if (this.ctrl.theme.viewportWidth !== w) this.ctrl.theme.viewportWidth = w;
        if (this.ctrl.theme.viewportHeight !== h) this.ctrl.theme.viewportHeight = h;
      }
    })
  }
}

/**
 * Ultra-thin @Entry shell.
 * Bridges AppStorage environment & multi-display signals into @ObservedV2 AppController.theme
 * with scoped @Watch handlers and top-down Z-order hardware back navigation.
 */
@Entry
@Component
struct Index {
  @StorageProp('qyxAccent') @Watch('syncAppearance') private accent: string = DEFAULT_ACCENT;
  @StorageProp('qyxAccentInk') @Watch('syncAppearance') private accentInk: string = DEFAULT_ACCENT;
  @StorageProp('qyxAccentDark') @Watch('syncAppearance') private accentDark: boolean = false;
  @StorageProp('qyxTabHeight') @Watch('syncAppearance') private tabHeight: number = DEFAULT_TAB_HEIGHT;
  @StorageProp('qyxTabLabels') @Watch('syncAppearance') private tabLabels: boolean = false;
  @StorageProp('qyxTabMaterial') @Watch('syncAppearance') private tabMaterial: number = DEFAULT_TAB_MATERIAL;
  @StorageProp('qyxFeedDensity') @Watch('syncAppearance') private feedDensity: FeedDensity = DEFAULT_FEED_DENSITY;
  @StorageProp(LAUNCHER_ICON_STORAGE_KEY) @Watch('syncAppearance') private launcherIcon: string = '';
  @StorageProp('qyxLocale') @Watch('syncMedia') private locale: string = 'zh-Hans';
  @StorageProp('qyxTranslationLanguage') @Watch('syncMedia') private translationLanguage: string = '';
  @StorageProp('qyxImageQuality') @Watch('syncMedia') private imageQuality: string = 'orig';
  @StorageProp('qyxVideoQuality') @Watch('syncMedia') private videoQuality: string = '';
  @StorageProp('qyxStatusInset') @Watch('syncInsets') private statusInset: number = 0;
  @StorageProp('qyxBottomInset') @Watch('syncInsets') private bottomInset: number = 0;
  @StorageProp('qyxLeftInset') @Watch('syncInsets') private leftInset: number = 0;
  @StorageProp('qyxRightInset') @Watch('syncInsets') private rightInset: number = 0;
  @StorageProp('qyxKeyboardInset') @Watch('syncInsets') private keyboardInset: number = 0;
  @StorageProp('qyxViewportWidth') @Watch('syncViewport') private viewportWidth: number = 0;
  @StorageProp('qyxViewportHeight') @Watch('syncViewport') private viewportHeight: number = 0;
  @StorageProp('qyxBigScreenLandscape') @Watch('syncDisplay') private bigScreenLandscape: boolean = false;
  @StorageProp('qyxExternalCastDetected') @Watch('syncDisplay') private externalCastDetected: boolean = false;
  @StorageProp('qyxPcBorderless') @Watch('syncDisplay') private pcBorderless: boolean = false;
  @StorageProp('qyxForeground') @Watch('syncForeground') private foreground: boolean = true;
  @StorageProp(BRIDGE_ENABLED_KEY) @Watch('syncBridge') private bridgeEnabled: boolean = false;
  @StorageProp(BRIDGE_URL_KEY) @Watch('syncBridge') private bridgeUrl: string = '';
  @StorageProp(BRIDGE_TOKEN_KEY) @Watch('syncBridge') private bridgeToken: string = '';
  @StorageProp(BRIDGE_PROXY_MEDIA_KEY) @Watch('syncBridge') private bridgeProxyMedia: boolean = false;
  @StorageProp(BRIDGE_ACCOUNTS_SYNC_SEQ_KEY) @Watch('onBridgeAccountsSync') private bridgeAccountsSyncSeq: number = 0;
  @StorageProp(PENDING_DEEP_LINK_SEQ_KEY) @Watch('consumePendingDeepLink') private pendingDeepLinkSeq: number = 0;

  private readonly ctrl: AppController = new AppController();
  private readonly settingsPaths: NavPathStack = new NavPathStack();
  private settingsBackHandler: (() => void) | null = null;
  @State private bugReporterOpen: boolean = false;

  aboutToAppear(): void {
    this.syncAppearance();
    this.syncMedia();
    this.syncInsets();
    this.syncViewport();
    this.syncDisplay();
    this.syncForeground();
    this.syncBridge();
    this.consumePendingDeepLink();
  }

  aboutToDisappear(): void {
    this.ctrl.destroy();
  }

  private syncAppearance(): void {
    if (this.ctrl.theme.accent !== this.accent) this.ctrl.theme.accent = this.accent;
    if (this.ctrl.theme.accentInk !== this.accentInk) this.ctrl.theme.accentInk = this.accentInk;
    if (this.ctrl.theme.dark !== this.accentDark) this.ctrl.theme.dark = this.accentDark;
    if (this.ctrl.theme.tabHeight !== this.tabHeight) this.ctrl.theme.tabHeight = this.tabHeight;
    if (this.ctrl.theme.tabLabels !== this.tabLabels) this.ctrl.theme.tabLabels = this.tabLabels;
    if (this.ctrl.theme.tabMaterial !== this.tabMaterial) this.ctrl.theme.tabMaterial = this.tabMaterial;
    if (this.ctrl.theme.feedDensity !== this.feedDensity) this.ctrl.theme.feedDensity = this.feedDensity;
    if (this.ctrl.theme.launcherIcon !== this.launcherIcon) this.ctrl.theme.launcherIcon = this.launcherIcon;
  }

  private syncMedia(): void {
    if (this.ctrl.theme.locale !== this.locale) this.ctrl.theme.locale = this.locale;
    if (this.ctrl.theme.translationLanguage !== this.translationLanguage) {
      this.ctrl.onTranslationLanguageChanged(this.translationLanguage);
    }
    if (this.ctrl.theme.imageQuality !== this.imageQuality) this.ctrl.theme.imageQuality = this.imageQuality;
    if (this.ctrl.theme.videoQuality !== this.videoQuality) this.ctrl.theme.videoQuality = this.videoQuality;
  }

  private syncInsets(): void {
    if (this.ctrl.theme.statusInset !== this.statusInset) this.ctrl.theme.statusInset = this.statusInset;
    if (this.ctrl.theme.bottomInset !== this.bottomInset) this.ctrl.theme.bottomInset = this.bottomInset;
    if (this.ctrl.theme.leftInset !== this.leftInset) this.ctrl.theme.leftInset = this.leftInset;
    if (this.ctrl.theme.rightInset !== this.rightInset) this.ctrl.theme.rightInset = this.rightInset;
    if (this.ctrl.theme.keyboardInset !== this.keyboardInset) this.ctrl.theme.keyboardInset = this.keyboardInset;
  }

  private syncViewport(): void {
    // Only seed before first onAreaChange; onAreaChange owns exact rounded viewport dimensions thereafter.
    if (this.ctrl.theme.viewportWidth === 0 && this.viewportWidth > 0) {
      this.ctrl.theme.viewportWidth = Math.round(this.viewportWidth);
    }
    if (this.ctrl.theme.viewportHeight === 0 && this.viewportHeight > 0) {
      this.ctrl.theme.viewportHeight = Math.round(this.viewportHeight);
    }
  }

  private syncDisplay(): void {
    if (this.ctrl.theme.bigScreenLandscape !== this.bigScreenLandscape) {
      this.ctrl.theme.bigScreenLandscape = this.bigScreenLandscape;
    }
    if (this.ctrl.theme.externalCastDetected !== this.externalCastDetected) {
      this.ctrl.theme.externalCastDetected = this.externalCastDetected;
    }
    if (this.ctrl.theme.pcBorderless !== this.pcBorderless) {
      this.ctrl.theme.pcBorderless = this.pcBorderless;
    }
  }

  private syncForeground(): void {
    this.ctrl.setForeground(this.foreground);
  }

  private syncBridge(): void {
    this.ctrl.configureBridge(this.bridgeEnabled, this.bridgeUrl, this.bridgeToken, this.bridgeProxyMedia);
  }

  private onBridgeAccountsSync(): void {
    if (this.bridgeAccountsSyncSeq > 0) {
      this.ctrl.refreshBridgeAccounts().catch(() => {});
    }
  }

  private consumePendingDeepLink(): void {
    const uri = (AppStorage.get<string>(PENDING_DEEP_LINK_KEY) || '').trim();
    if (!uri) return;
    AppStorage.setOrCreate(PENDING_DEEP_LINK_KEY, '');
    setTimeout(() => {
      this.ctrl.handleDeepLink(uri);
    }, 150);
  }

  onBackPress(): boolean {
    if (this.bugReporterOpen) {
      this.bugReporterOpen = false;
      return true;
    }
    if (this.ctrl.webSheet.open) {
      this.ctrl.closeWebSheet(false);
      return true;
    }
    if (this.ctrl.compose.open) {
      if (this.ctrl.compose.submitting) {
        this.ctrl.showToast(ui('正在发送中，请稍候…', this.ctrl.theme.locale));
        return true;
      }
      this.ctrl.closeCompose();
      return true;
    }
    if (this.ctrl.videoDeck.open) {
      this.ctrl.closeVideo();
      return true;
    }
    if (this.ctrl.photoOverlay.open) {
      this.ctrl.closePhotos();
      return true;
    }
    if (this.ctrl.sessionState.settingsOpen) {
      if (this.settingsBackHandler) {
        this.settingsBackHandler();
      } else if (this.settingsPaths.size() > 0) {
        this.settingsPaths.pop(!this.pcBorderless);
      } else {
        this.ctrl.closeSettings();
      }
      return true;
    }
    if (this.ctrl.sessionState.drawerOpen) {
      this.ctrl.sessionState.drawerOpen = false;
      return true;
    }
    if (this.ctrl.handleBackOverlay()) {
      return true;
    }
    if (this.ctrl.chat.interactiveWeb) {
      this.ctrl.toggleChatInteractiveWeb(false);
      return true;
    }
    if (this.ctrl.chat.activeConversation) {
      this.ctrl.closeChatConversation();
      return true;
    }
    if (this.ctrl.sessionState.activeNavTab === 4 && this.settingsPaths.size() > 0) {
      if (this.settingsBackHandler) {
        this.settingsBackHandler();
      } else {
        this.settingsPaths.pop(!this.pcBorderless);
      }
      return true;
    }
    if (this.ctrl.sessionState.activeNavTab !== 0) {
      this.ctrl.selectNavTab(0);
      return true;
    }
    return false;
  }

  pageTransition() {
    if (this.pcBorderless) {
      PageTransitionEnter({ duration: 0 });
      PageTransitionExit({ duration: 0 });
    }
  }

  @Builder
  private bugReporterSheet() {
    QmartBugReporterSheet({
      appDisplayName: 'Qwitter',
      darkMode: this.accentDark,
      accentColor: this.accent,
      locale: this.locale,
      bottomSafeInset: this.bottomInset,
      rightSafeInset: 0,
      onClose: () => {
        this.bugReporterOpen = false;
      },
      onSubmitted: (publicKey: string) => {
        QmartBugSdk.addBreadcrumb('ui', 'Submitted bug: ' + publicKey);
        this.ctrl.showToast(ui('感谢反馈，工单号：{0}', this.locale, publicKey));
      }
    })
  }

  build() {
    Column() {
      QwitterShell({
        ctrl: this.ctrl,
        settingsPaths: this.settingsPaths,
        dark: this.accentDark,
        onRegisterSettingsBack: (fn: (() => void) | null) => {
          this.settingsBackHandler = fn;
        },
        onOpenBugReport: () => {
          QmartBugSdk.addBreadcrumb('ui', 'Opened bug reporter');
          this.bugReporterOpen = true;
        }
      })
    }
    .width('100%')
    .height('100%')
    .bindSheet(
      $$this.bugReporterOpen,
      this.bugReporterSheet(),
      QmartBugSdk.nativeSheetOptions(
        this.accentDark,
        Math.max(this.viewportWidth, this.ctrl.theme.viewportWidth) >= 700 || this.pcBorderless,
        () => { this.bugReporterOpen = false; }
      )
    )
  }
}
