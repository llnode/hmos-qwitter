import {
  APPEARANCE_ROUTE,
  isLocalSettingsRoute,
  LANGUAGE_ROUTE,
  MEDIA_ROUTE,
  PRIVACY_ROUTE,
  TERMS_ROUTE
} from '../data/AppearancePreferences';
import { VPS_BRIDGE_ROUTE } from '../data/BridgePreferences';
import { QID_PUSH_ROUTE } from '../data/QmartFeedbackConfig';
import { VPS_INSTALLER_ROUTE, VPS_UPGRADE_DOMAIN_ROUTE } from '../core/VpsDeployService';
import { SETTINGS_ROOT, SETTINGS_TITLE } from '../web/SettingsPage';
import { SettingsPageView } from './SettingsPageView';
import { PAPER } from './PostCard';

@Component
export struct SettingsMenu {
  @Prop handle: string = '';
  @Prop topInset: number = 0;
  @Prop bottomInset: number = 0;
  @Prop leftInset: number = 0;
  @Prop rightInset: number = 0;
  @Prop pcBorderless: boolean = false;
  @Prop embeddedInTab: boolean = false;
  @Prop tabBottomReserve: number = 0;
  @Prop entryRoute: string = SETTINGS_ROOT;
  @Prop entryTitle: string = SETTINGS_TITLE;
  paths: NavPathStack = new NavPathStack();
  onClose: () => void = () => {};
  onSubpageChange: (hasSubpage: boolean) => void = () => {};
  onOpenXSettings: () => void = () => {};
  onOpenBugReport: () => void = () => {};
  onOpenLogin: () => void = () => {};
  onOpenAddLocalAccount: () => void = () => {};
  onSwitchBridgeAccount: (handle: string) => void = () => {};
  onRemoveBridgeAccount: (handle: string) => void = () => {};
  onBridgeSessionSynced: (handle: string, name: string, avatar: string) => void = () => {};
  onLogout: () => void = () => {};
  onRegisterBack: (fn: (() => void) | null) => void = () => {};
  @State private activeRoute: string = SETTINGS_ROOT;
  private titles: Map<string, string> = new Map();

  aboutToAppear(): void {
    this.activeRoute = this.entryRoute;
    this.onRegisterBack(() => this.back());
  }

  aboutToDisappear(): void {
    this.onRegisterBack(null);
  }

  private defaultTitle(route: string): string {
    if (route === this.entryRoute) return this.entryTitle;
    if (route === APPEARANCE_ROUTE) return '外观';
    if (route === LANGUAGE_ROUTE) return '语言与翻译';
    if (route === MEDIA_ROUTE) return '媒体清晰度';
    if (route === VPS_BRIDGE_ROUTE) return '私人中继服务器（VPS）';
    if (route === VPS_INSTALLER_ROUTE) return '一键部署 VPS 中继';
    if (route === VPS_UPGRADE_DOMAIN_ROUTE) return '补绑域名与自动 HTTPS';
    if (route === QID_PUSH_ROUTE) return 'QID 与 Q Push 推送';
    if (route === PRIVACY_ROUTE) return '隐私协议';
    if (route === TERMS_ROUTE) return '使用条款';
    return '设置';
  }

  private open(title: string, path: string): void {
    if (!path || path === this.activeRoute || this.paths.size() >= 8) return;
    if (path !== this.entryRoute && !isLocalSettingsRoute(path)) return;
    if (title) this.titles.set(path, title);
    const ancestors = this.paths.getAllPathName();
    const animated = !this.pcBorderless;
    if (path === this.entryRoute) {
      this.paths.clear(animated);
    } else if (ancestors.includes(path)) {
      this.paths.popToName(path, animated);
    } else {
      this.paths.pushPath({ name: path }, animated);
    }
    this.activeRoute = path;
    this.onSubpageChange(this.paths.size() > 0);
  }

  private back(): void {
    if (this.paths.size() > 0) {
      this.paths.pop(!this.pcBorderless);
      const names = this.paths.getAllPathName();
      this.activeRoute = names[names.length - 1] || this.entryRoute;
      this.onSubpageChange(this.paths.size() > 0);
    } else if (!this.embeddedInTab) {
      this.onClose();
    }
  }

  @Builder
  page(route: string) {
    SettingsPageView({
      title: this.titles.get(route) || this.defaultTitle(route),
      root: route === this.entryRoute,
      localRoute: isLocalSettingsRoute(route) ? route : '',
      handle: this.handle,
      topInset: this.topInset,
      bottomInset: this.bottomInset,
      leftInset: this.leftInset,
      rightInset: this.rightInset,
      pcBorderless: this.pcBorderless,
      embeddedInTab: this.embeddedInTab,
      tabBottomReserve: this.tabBottomReserve,
      onBack: () => this.back(),
      onOpen: (title: string, path: string) => this.open(title, path),
      onOpenXSettings: () => this.onOpenXSettings(),
      onOpenBugReport: () => this.onOpenBugReport(),
      onOpenLogin: () => this.onOpenLogin(),
      onOpenAddLocalAccount: () => this.onOpenAddLocalAccount(),
      onSwitchBridgeAccount: (h: string) => this.onSwitchBridgeAccount(h),
      onRemoveBridgeAccount: (h: string) => this.onRemoveBridgeAccount(h),
      onBridgeSessionSynced: (h: string, n: string, a: string) => this.onBridgeSessionSynced(h, n, a),
      onLogout: () => this.onLogout()
    })
  }

  @Builder
  destination(route: string) {
    NavDestination() {
      this.page(route)
    }.hideTitleBar(true).backgroundColor(PAPER)
      .systemTransition(this.pcBorderless ? NavigationSystemTransitionType.NONE : NavigationSystemTransitionType.DEFAULT)
      .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP, LayoutSafeAreaEdge.BOTTOM])
      .onWillShow(() => {
        this.activeRoute = route;
        this.onSubpageChange(true);
      })
      .onBackPressed(() => { this.back(); return true; })
  }

  build() {
    Stack() {
      Navigation(this.paths) {
        this.page(this.entryRoute)
      }.mode(NavigationMode.Stack).hideTitleBar(true).navDestination(this.destination)
        .onNavBarStateChange((visible: boolean) => {
          if (visible && !this.paths.size()) {
            this.activeRoute = this.entryRoute;
            this.onSubpageChange(false);
          }
        })
        .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP, LayoutSafeAreaEdge.BOTTOM])
        .width('100%').height('100%')
    }.width('100%').height('100%').backgroundColor(PAPER)
  }
}
