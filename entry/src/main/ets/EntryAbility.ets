import { AbilityConstant, Configuration, ConfigurationConstant, UIAbility, Want } from '@kit.AbilityKit';
import { deviceInfo } from '@kit.BasicServicesKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { KeyboardAvoidMode, window } from '@kit.ArkUI';
import { QmartBugSdk } from '@qmart/bug-sdk';
import { QidSdk } from '@qmart/qid-sdk';
import { isPcBorderlessDevice, PC_DECOR_HEIGHT_VP } from './core/DisplayLayoutPolicy';
import { PENDING_DEEP_LINK_KEY, PENDING_DEEP_LINK_SEQ_KEY, QidPushService } from './core/QidPushService';
import { SoftBusSettingsSync } from './core/SoftBusSettingsSync';
import { WindowDisplayAdapter } from './core/WindowDisplayAdapter';
import { followDeviceLanguage, initializeLanguages } from './i18n/LanguageSettings';
import { initializeMediaPreferences } from './data/MediaPreferences';
import { initializeAppearancePreferences, updateAccentInk } from './data/AppearancePreferences';
import { initializeBridgePreferences } from './data/BridgePreferences';
import { QMART_BUG_ENDPOINT, QMART_BUG_INGEST_KEY } from './data/QmartFeedbackConfig';
import {
  initializeLauncherIcon,
  LAUNCHER_ICON_STORAGE_KEY,
  readLauncherIcon,
  saveLauncherIconPreference
} from './data/LauncherIconChoices';

export default class EntryAbility extends UIAbility {
  private readonly isPcBorderless: boolean = isPcBorderlessDevice(deviceInfo.deviceType);
  private mainWindow?: window.Window;
  private keyboardHeightChanged = (height: number): void => {
    const current = this.mainWindow;
    if (current) AppStorage.setOrCreate('qyxKeyboardInset', current.getUIContext().px2vp(Math.max(0, height)));
  };

  private applyPcBorderlessDecor(main?: window.Window): void {
    if (!this.isPcBorderless || !main) return;
    try {
      main.setWindowDecorVisible(false);
    } catch (_) {}
    try {
      main.setWindowDecorHeight(PC_DECOR_HEIGHT_VP);
    } catch (_) {}
  }

  private captureDeepLinkWant(want: Want): void {
    const rawUri = typeof want?.uri === 'string' ? want.uri.trim() : '';
    if (!rawUri || !rawUri.toLowerCase().startsWith('qwitter://')) return;
    AppStorage.setOrCreate(PENDING_DEEP_LINK_KEY, rawUri);
    const nextSeq = (AppStorage.get<number>(PENDING_DEEP_LINK_SEQ_KEY) ?? 0) + 1;
    AppStorage.setOrCreate(PENDING_DEEP_LINK_SEQ_KEY, nextSeq);
  }

  onCreate(want: Want, _launchParam: AbilityConstant.LaunchParam): void {
    QidPushService.initializePreferences(this.context);
    SoftBusSettingsSync.initializePreferences(this.context);
    QidPushService.initSdk(this.context).then(() => {
      QidPushService.syncToConfiguredBridgeSilently(false).catch(() => {});
      SoftBusSettingsSync.startIfEligible(this.context, false).catch(() => {});
    }).catch(() => {});
    QmartBugSdk.init(this.context, {
      endpoint: QMART_BUG_ENDPOINT,
      ingestKey: QMART_BUG_INGEST_KEY,
      authTokenProvider: () => QidSdk.getBearerToken(),
      diagnosticProvider: () => ({
        'app': 'Qwitter',
        'foreground': AppStorage.get<boolean>('qyxForeground') === true,
        'pcBorderless': this.isPcBorderless,
        'locale': AppStorage.get<string>('qyxLocale') || 'zh-Hans',
        'feedDensity': AppStorage.get<string>('qyxFeedDensity') || 'default',
        'imageQuality': AppStorage.get<string>('qyxImageQuality') || 'orig',
        'videoQuality': AppStorage.get<string>('qyxVideoQuality') || 'auto',
        'qidSignedIn': QidSdk.isSignedIn(),
        'viewport': `${AppStorage.get<number>('qyxViewportWidth') ?? 0}x${AppStorage.get<number>('qyxViewportHeight') ?? 0}`
      }),
      localeProvider: () => AppStorage.get<string>('qyxLocale') || 'zh-Hans'
    });
    QmartBugSdk.addBreadcrumb('lifecycle', 'App created');
    this.captureDeepLinkWant(want);
  }

  onNewWant(want: Want, _launchParam: AbilityConstant.LaunchParam): void {
    this.captureDeepLinkWant(want);
    WindowDisplayAdapter.scheduleRefresh(true);
  }

  onForeground(): void {
    AppStorage.setOrCreate('qyxForeground', true);
    QmartBugSdk.addBreadcrumb('lifecycle', 'App foreground');
    this.applyPcBorderlessDecor(this.mainWindow);
    this.updateBars(this.context.config.colorMode);
    this.updateInsets();
    WindowDisplayAdapter.setForeground(true);
    QidPushService.syncToConfiguredBridgeSilently(false).catch(() => {});
    SoftBusSettingsSync.startIfEligible(this.context, false).catch(() => {});
  }

  onBackground(): void {
    AppStorage.setOrCreate('qyxForeground', false);
    QmartBugSdk.addBreadcrumb('lifecycle', 'App background');
    WindowDisplayAdapter.setForeground(false);
  }

  onConfigurationUpdate(configuration: Configuration): void {
    this.updateBars(configuration.colorMode);
    followDeviceLanguage(this.context);
    this.updateInsets();
    WindowDisplayAdapter.scheduleRefresh(true);
  }

  onWindowStageCreate(stage: window.WindowStage): void {
    this.setupWindowStage(stage);
  }

  onWindowStageRestore(stage: window.WindowStage): void {
    this.setupWindowStage(stage);
  }

  private configureMainWindow(main: window.Window): void {
    if (this.mainWindow && this.mainWindow !== main) {
      try { this.mainWindow.off('keyboardHeightChange', this.keyboardHeightChanged); } catch (_) {}
    }
    this.mainWindow = main;
    AppStorage.setOrCreate('qyxPcBorderless', this.isPcBorderless);
    AppStorage.setOrCreate('qyxKeyboardInset', 0);
    AppStorage.setOrCreate('qyxLeftInset', 0);
    AppStorage.setOrCreate('qyxRightInset', 0);
    if (this.isPcBorderless) {
      AppStorage.setOrCreate('qyxStatusInset', 0);
    }
    this.applyPcBorderlessDecor(main);
    try {
      main.off('keyboardHeightChange', this.keyboardHeightChanged);
    } catch (_) {}
    try {
      main.on('keyboardHeightChange', this.keyboardHeightChanged);
    } catch (_) {}
    main.setWindowLayoutFullScreen(true).then(() => {
      this.applyPcBorderlessDecor(main);
      this.updateInsets();
      this.updateBars(this.context.config.colorMode);
    }).catch(() => {});
    this.updateInsets();
    this.updateBars(this.context.config.colorMode);
  }

  private setupWindowStage(stage: window.WindowStage): void {
    AppStorage.setOrCreate('qyxPcBorderless', this.isPcBorderless);
    if (this.isPcBorderless) {
      AppStorage.setOrCreate('qyxStatusInset', 0);
    }
    try {
      this.configureMainWindow(stage.getMainWindowSync());
    } catch (_) {
      // Keep the default window if system bar configuration is unavailable.
    }
    initializeLanguages(this.context);
    initializeMediaPreferences(this.context);
    initializeAppearancePreferences(this.context);
    initializeBridgePreferences(this.context);
    initializeLauncherIcon(this.context);
    try {
      const shaderDir = this.context.cacheDir + '/mpv-shaders';
      if (!fs.accessSync(shaderDir)) {
        fs.mkdirSync(shaderDir);
      }
      AppStorage.setOrCreate('qyxShaderCacheDir', shaderDir);
    } catch (_) {
      AppStorage.setOrCreate('qyxShaderCacheDir', '');
    }
    readLauncherIcon().then((id: string) => {
      saveLauncherIconPreference(this.context, id, false).catch(() => {});
    }).catch(() => {
      const current = AppStorage.get<string>(LAUNCHER_ICON_STORAGE_KEY);
      if (current === undefined || current === 'pending') {
        AppStorage.setOrCreate(LAUNCHER_ICON_STORAGE_KEY, '');
      }
    });
    stage.loadContent('pages/Index', (err) => {
      if (err) {
        QmartBugSdk.recordError(String(err), 'EntryAbility.loadContent');
      }
      if (!err && this.mainWindow) {
        this.applyPcBorderlessDecor(this.mainWindow);
      }
      this.applyKeyboardAvoidMode();
      this.updateInsets();
      if (this.mainWindow) {
        WindowDisplayAdapter.attach(this.mainWindow, () => this.updateInsets()).catch(() => {});
      } else {
        stage.getMainWindow().then((main: window.Window) => {
          this.configureMainWindow(main);
          if (!err) {
            this.applyPcBorderlessDecor(main);
          }
          this.applyKeyboardAvoidMode();
          WindowDisplayAdapter.attach(main, () => this.updateInsets()).catch(() => {});
        }).catch(() => {});
      }
    });
  }

  private applyKeyboardAvoidMode(): void {
    try {
      this.mainWindow?.getUIContext().setKeyboardAvoidMode(KeyboardAvoidMode.NONE);
    } catch (_) {}
  }

  onWindowStageDestroy(): void {
    WindowDisplayAdapter.detach();
    try {
      this.mainWindow?.off('keyboardHeightChange', this.keyboardHeightChanged);
    } catch (_) {}
    AppStorage.setOrCreate('qyxKeyboardInset', 0);
    this.mainWindow = undefined;
  }

  onDestroy(): void {
    SoftBusSettingsSync.stop();
    WindowDisplayAdapter.detach();
  }

  private updateBars(mode?: ConfigurationConstant.ColorMode): void {
    const dark = mode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    updateAccentInk(dark);
    const content = dark ? '#FFEFF3F4' : '#FF0F1419';
    this.mainWindow?.setWindowSystemBarProperties({
      statusBarColor: '#00000000',
      navigationBarColor: '#00000000',
      statusBarContentColor: content,
      navigationBarContentColor: content
    }).catch(() => {});
  }

  private updateInsets(): void {
    if (this.isPcBorderless) {
      AppStorage.setOrCreate('qyxStatusInset', 0);
    }
    const current = this.mainWindow;
    if (!current) return;
    try {
      const system = current.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
      const cutout = current.getWindowAvoidArea(window.AvoidAreaType.TYPE_CUTOUT);
      const navigation = current.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR);
      const ui = current.getUIContext();
      AppStorage.setOrCreate('qyxStatusInset', this.isPcBorderless ? 0 : ui.px2vp(Math.max(system.topRect.height,
        cutout.topRect.top + cutout.topRect.height)));
      AppStorage.setOrCreate('qyxBottomInset', ui.px2vp(Math.max(system.bottomRect.height, navigation.bottomRect.height)));
      const winWidth = current.getWindowProperties().windowRect.width;
      const leftPx = Math.max(
        system.leftRect.width > 0 ? system.leftRect.left + system.leftRect.width : 0,
        cutout.leftRect.width > 0 ? cutout.leftRect.left + cutout.leftRect.width : 0
      );
      const sysRight = system.rightRect.width > 0 ?
        (winWidth > 0 ? Math.max(system.rightRect.width, winWidth - system.rightRect.left) : system.rightRect.width) : 0;
      const cutRight = cutout.rightRect.width > 0 ?
        (winWidth > 0 ? Math.max(cutout.rightRect.width, winWidth - cutout.rightRect.left) : cutout.rightRect.width) : 0;
      const rightPx = Math.max(sysRight, cutRight);
      AppStorage.setOrCreate('qyxLeftInset', ui.px2vp(leftPx));
      AppStorage.setOrCreate('qyxRightInset', ui.px2vp(rightPx));
    } catch (_) {
      // The first layout callback retries once UIContext is ready.
    }
  }
}
