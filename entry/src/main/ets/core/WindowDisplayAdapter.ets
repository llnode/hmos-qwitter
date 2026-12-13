import { display, window } from '@kit.ArkUI';
import { deviceInfo } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  BigScreenOverride,
  BrowseOrientationKind,
  DisplayPolicyDecision,
  DisplaySnapshotInfo,
  evaluateDisplayPolicy,
  hasActiveMirrorOrExternalDisplay,
  isPcBorderlessDevice,
  isProjectedDisplayName,
  PC_DECOR_HEIGHT_VP
} from './DisplayLayoutPolicy';

const TAG = 'QyxDisplayAdapter';
const SCREEN_CAPTURE_BUNDLES: string[] = [
  'com.huawei.hmos.screenrecorder',
  'com.ohos.screenrecorder',
  'com.huawei.hmos.screenshot'
];

function isScreenRecorderCapturing(): boolean {
  try {
    return display.isCaptured(SCREEN_CAPTURE_BUNDLES) === true;
  } catch (_) {
    return false;
  }
}

function toWindowOrientation(kind: BrowseOrientationKind): window.Orientation {
  if (kind === 'landscape') {
    return window.Orientation.LANDSCAPE;
  }
  if (kind === 'auto_rotation') {
    return window.Orientation.AUTO_ROTATION;
  }
  if (kind === 'auto_rotation_landscape') {
    return window.Orientation.AUTO_ROTATION_LANDSCAPE;
  }
  if (kind === 'follow_desktop') {
    return window.Orientation.FOLLOW_DESKTOP;
  }
  if (kind === 'auto_rotation_unspecified') {
    return window.Orientation.AUTO_ROTATION_UNSPECIFIED;
  }
  if (kind === 'auto_rotation_restricted') {
    return window.Orientation.AUTO_ROTATION_RESTRICTED;
  }
  return window.Orientation.FOLLOW_DESKTOP;
}

function toDisplaySnapshot(item: display.Display): DisplaySnapshotInfo {
  const mode = item.sourceMode;
  return {
    id: item.id,
    name: typeof item.name === 'string' ? item.name : undefined,
    width: item.width,
    height: item.height,
    state: item.state,
    sourceMode: typeof mode === 'number' ? mode : undefined
  };
}

/**
 * Monitors HarmonyOS display topology, SuperLauncher / Super Desktop, HiCar / car head-units,
 * and external monitors (wired/wireless mirror, extend, standalone) to automatically switch
 * Qwitter into full-screen landscape big-screen mode and maximize narrow floating windows.
 * Synced with Qflick's SuperLauncher-verified WindowDisplayAdapter.
 */
export class WindowDisplayAdapter {
  private static mainWindow?: window.Window;
  private static onInsetsDirty?: () => void;
  private static attached: boolean = false;
  private static currentDecision: DisplayPolicyDecision = evaluateDisplayPolicy({
    deviceType: deviceInfo.deviceType,
    displayWidthVp: 0,
    displayHeightVp: 0,
    windowWidthVp: 0,
    windowHeightVp: 0,
    isExternalDisplay: false,
    isFloatingWindow: false,
    hasMirrorOrExternalDisplay: false,
    manualOverride: 'auto'
  });
  private static landscapeMultiWindowEnabled?: boolean;
  private static lastBrowseOrientation?: window.Orientation;
  private static lastOrientationDisplayId: number = -1;
  private static lastLayoutDisplayId: number = -1;
  private static manualOverride: BigScreenOverride = 'auto';
  private static videoPlaying: boolean = false;
  private static lastExternalOrMirrorActive: boolean = false;
  private static lastTopologyLog: string = '';
  private static lastWindowRectW: number = 0;
  private static lastWindowRectH: number = 0;
  private static autoMaximizeAttemptsByDisplay: Map<number, number> = new Map();
  private static cacheBustedDisplayIds: Set<number> = new Set();
  private static orientationRetryByDisplay: Map<number, number> = new Map();
  private static foreground: boolean = true;
  private static retryTimer: number = -1;
  private static debounceTimer: number = -1;
  private static pendingAutoMaximize: boolean = false;
  private static refreshChain: Promise<void> = Promise.resolve();

  private static clearRetryTimer(): void {
    if (WindowDisplayAdapter.retryTimer >= 0) {
      clearTimeout(WindowDisplayAdapter.retryTimer);
      WindowDisplayAdapter.retryTimer = -1;
    }
  }

  private static clearDebounceTimer(): void {
    if (WindowDisplayAdapter.debounceTimer >= 0) {
      clearTimeout(WindowDisplayAdapter.debounceTimer);
      WindowDisplayAdapter.debounceTimer = -1;
    }
    WindowDisplayAdapter.pendingAutoMaximize = false;
  }

  private static scheduleExternalRetry(delayMs: number = 350): void {
    if (!WindowDisplayAdapter.foreground) return;
    WindowDisplayAdapter.clearRetryTimer();
    WindowDisplayAdapter.retryTimer = setTimeout(() => {
      WindowDisplayAdapter.retryTimer = -1;
      if (WindowDisplayAdapter.foreground) {
        WindowDisplayAdapter.scheduleRefresh(true, true);
      }
    }, delayMs);
  }

  private static readonly onDisplayIdChanged = (displayId: number): void => {
    // Always reset per-display tracking even if reparenting arrives before onForeground()!
    WindowDisplayAdapter.lastOrientationDisplayId = -1;
    WindowDisplayAdapter.cacheBustedDisplayIds.clear();
    WindowDisplayAdapter.orientationRetryByDisplay.clear();
    WindowDisplayAdapter.autoMaximizeAttemptsByDisplay.delete(displayId);
    if (!WindowDisplayAdapter.foreground) return;
    WindowDisplayAdapter.scheduleRefresh(true, true);
    WindowDisplayAdapter.scheduleExternalRetry(350);
  };

  private static readonly onSystemDisplayChanged = (_displayId: number): void => {
    if (!WindowDisplayAdapter.foreground) return;
    WindowDisplayAdapter.scheduleRefresh(true);
  };

  private static readonly onWindowSizeChanged = (_size: window.Size): void => {
    if (!WindowDisplayAdapter.foreground) return;
    // After SuperLauncher finishes async ResizeVirtualScreen (>350ms or staged), allow bounded auto-maximize check!
    WindowDisplayAdapter.scheduleRefresh(WindowDisplayAdapter.lastExternalOrMirrorActive);
  };

  private static readonly onWindowStatusChanged = (status: window.WindowStatusType): void => {
    AppStorage.setOrCreate('qyxWindowStatus', status);
    if (!WindowDisplayAdapter.foreground) return;
    WindowDisplayAdapter.scheduleRefresh(
      status === window.WindowStatusType.FLOATING || WindowDisplayAdapter.lastExternalOrMirrorActive
    );
  };

  private static readonly onAvoidAreaChanged = (_options: window.AvoidAreaOptions): void => {
    if (!WindowDisplayAdapter.foreground) return;
    WindowDisplayAdapter.onInsetsDirty?.();
  };

  static setForeground(active: boolean): void {
    WindowDisplayAdapter.foreground = active;
    if (!active) {
      WindowDisplayAdapter.clearRetryTimer();
      WindowDisplayAdapter.clearDebounceTimer();
      return;
    }
    // Re-evaluate maximize cleanly whenever resuming on SuperLauncher / external display.
    WindowDisplayAdapter.autoMaximizeAttemptsByDisplay.clear();
    WindowDisplayAdapter.scheduleRefresh(true, true);
  }

  static async attach(mainWindow: window.Window, onInsetsDirty?: () => void): Promise<void> {
    if (WindowDisplayAdapter.attached && WindowDisplayAdapter.mainWindow === mainWindow) {
      WindowDisplayAdapter.onInsetsDirty = onInsetsDirty;
      await WindowDisplayAdapter.refresh(true);
      return;
    }
    WindowDisplayAdapter.detach();
    WindowDisplayAdapter.mainWindow = mainWindow;
    WindowDisplayAdapter.onInsetsDirty = onInsetsDirty;
    WindowDisplayAdapter.attached = true;
    WindowDisplayAdapter.foreground = true;
    WindowDisplayAdapter.landscapeMultiWindowEnabled = undefined;
    WindowDisplayAdapter.lastBrowseOrientation = undefined;
    WindowDisplayAdapter.lastOrientationDisplayId = -1;
    WindowDisplayAdapter.lastLayoutDisplayId = -1;

    try {
      mainWindow.on('displayIdChange', WindowDisplayAdapter.onDisplayIdChanged);
    } catch (_) {
      hilog.warn(0x0, TAG, 'displayIdChange listener unavailable');
    }
    try {
      mainWindow.on('windowSizeChange', WindowDisplayAdapter.onWindowSizeChanged);
    } catch (_) {
      hilog.warn(0x0, TAG, 'windowSizeChange listener unavailable');
    }
    try {
      mainWindow.on('windowStatusChange', WindowDisplayAdapter.onWindowStatusChanged);
    } catch (_) {
      hilog.warn(0x0, TAG, 'windowStatusChange listener unavailable');
    }
    try {
      mainWindow.on('avoidAreaChange', WindowDisplayAdapter.onAvoidAreaChanged);
    } catch (_) {
      hilog.warn(0x0, TAG, 'avoidAreaChange listener unavailable');
    }
    try {
      display.on('add', WindowDisplayAdapter.onSystemDisplayChanged);
      display.on('remove', WindowDisplayAdapter.onSystemDisplayChanged);
      display.on('change', WindowDisplayAdapter.onSystemDisplayChanged);
    } catch (_) {
      hilog.warn(0x0, TAG, 'system display listener unavailable');
    }

    await WindowDisplayAdapter.refresh(true);
  }

  static detach(): void {
    const win = WindowDisplayAdapter.mainWindow;
    if (win && WindowDisplayAdapter.attached) {
      try { win.off('displayIdChange', WindowDisplayAdapter.onDisplayIdChanged); } catch (_) {}
      try { win.off('windowSizeChange', WindowDisplayAdapter.onWindowSizeChanged); } catch (_) {}
      try { win.off('windowStatusChange', WindowDisplayAdapter.onWindowStatusChanged); } catch (_) {}
      try { win.off('avoidAreaChange', WindowDisplayAdapter.onAvoidAreaChanged); } catch (_) {}
    }
    if (WindowDisplayAdapter.attached) {
      try { display.off('add', WindowDisplayAdapter.onSystemDisplayChanged); } catch (_) {}
      try { display.off('remove', WindowDisplayAdapter.onSystemDisplayChanged); } catch (_) {}
      try { display.off('change', WindowDisplayAdapter.onSystemDisplayChanged); } catch (_) {}
    }
    WindowDisplayAdapter.clearRetryTimer();
    WindowDisplayAdapter.clearDebounceTimer();
    WindowDisplayAdapter.mainWindow = undefined;
    WindowDisplayAdapter.onInsetsDirty = undefined;
    WindowDisplayAdapter.attached = false;
    WindowDisplayAdapter.landscapeMultiWindowEnabled = undefined;
    WindowDisplayAdapter.lastBrowseOrientation = undefined;
    WindowDisplayAdapter.lastOrientationDisplayId = -1;
    WindowDisplayAdapter.lastLayoutDisplayId = -1;
    WindowDisplayAdapter.videoPlaying = false;
    WindowDisplayAdapter.lastTopologyLog = '';
    WindowDisplayAdapter.autoMaximizeAttemptsByDisplay.clear();
    WindowDisplayAdapter.cacheBustedDisplayIds.clear();
    WindowDisplayAdapter.orientationRetryByDisplay.clear();
  }

  static toggleBigScreenLandscape(): void {
    if (WindowDisplayAdapter.currentDecision.forcedLandscapeActive) {
      WindowDisplayAdapter.manualOverride = WindowDisplayAdapter.lastExternalOrMirrorActive ? 'portrait' : 'auto';
    } else {
      WindowDisplayAdapter.manualOverride = 'landscape';
    }
    WindowDisplayAdapter.orientationRetryByDisplay.clear();
    WindowDisplayAdapter.scheduleRefresh(true, true);
  }

  static setVideoPlaying(active: boolean): void {
    if (WindowDisplayAdapter.videoPlaying === active) return;
    WindowDisplayAdapter.videoPlaying = active;
    WindowDisplayAdapter.scheduleRefresh(false, true);
  }

  static isBigScreenLandscapeActive(): boolean {
    return WindowDisplayAdapter.currentDecision.forcedLandscapeActive;
  }

  static preferredBrowseOrientation(): window.Orientation {
    if (WindowDisplayAdapter.currentDecision.browseOrientation === 'unchanged') {
      return window.Orientation.AUTO_ROTATION_UNSPECIFIED;
    }
    return toWindowOrientation(WindowDisplayAdapter.currentDecision.browseOrientation);
  }

  static isBigLandscapeDisplay(): boolean {
    return WindowDisplayAdapter.currentDecision.bigLandscapeDisplay;
  }

  static scheduleRefresh(allowAutoMaximize: boolean = false, immediate: boolean = false): void {
    if (immediate) {
      WindowDisplayAdapter.clearDebounceTimer();
      WindowDisplayAdapter.refreshChain = WindowDisplayAdapter.refreshChain
        .then(() => WindowDisplayAdapter.refresh(allowAutoMaximize))
        .catch(() => {});
      return;
    }
    WindowDisplayAdapter.pendingAutoMaximize = WindowDisplayAdapter.pendingAutoMaximize || allowAutoMaximize;
    if (WindowDisplayAdapter.debounceTimer >= 0) {
      clearTimeout(WindowDisplayAdapter.debounceTimer);
    }
    WindowDisplayAdapter.debounceTimer = setTimeout(() => {
      const autoMax = WindowDisplayAdapter.pendingAutoMaximize;
      WindowDisplayAdapter.debounceTimer = -1;
      WindowDisplayAdapter.pendingAutoMaximize = false;
      if (!WindowDisplayAdapter.foreground) return;
      WindowDisplayAdapter.refreshChain = WindowDisplayAdapter.refreshChain
        .then(() => WindowDisplayAdapter.refresh(autoMax))
        .catch(() => {});
    }, 60);
  }

  private static isWindowActive(win: window.Window): boolean {
    return WindowDisplayAdapter.attached && WindowDisplayAdapter.mainWindow === win;
  }

  static async refresh(allowAutoMaximize: boolean = false): Promise<void> {
    const win = WindowDisplayAdapter.mainWindow;
    if (!win || !WindowDisplayAdapter.attached) {
      return;
    }

    let props: window.WindowProperties | undefined = undefined;
    try {
      props = win.getWindowProperties();
    } catch (_) {
      return;
    }

    let defaultDisplay: display.Display | undefined = undefined;
    try {
      defaultDisplay = display.getDefaultDisplaySync();
    } catch (_) {
      defaultDisplay = undefined;
    }

    const defaultDisplayId = defaultDisplay ? defaultDisplay.id : 0;
    const activeDisplayId = typeof props.displayId === 'number' ?
      props.displayId : defaultDisplayId;
    let activeDisplay: display.Display | undefined = defaultDisplay;
    if (typeof props.displayId === 'number' && (!defaultDisplay || props.displayId !== defaultDisplay.id)) {
      try {
        activeDisplay = display.getDisplayByIdSync(props.displayId);
      } catch (_) {
        activeDisplay = defaultDisplay;
      }
    }

    let allSnapshots: DisplaySnapshotInfo[] = [];
    try {
      const allDisplays = await display.getAllDisplays();
      if (!WindowDisplayAdapter.isWindowActive(win)) return;
      allSnapshots = allDisplays.map((item: display.Display) => toDisplaySnapshot(item));
    } catch (_) {
      if (!WindowDisplayAdapter.isWindowActive(win)) return;
      if (defaultDisplay) {
        allSnapshots = [toDisplaySnapshot(defaultDisplay)];
      }
    }

    const screenRecording = isScreenRecorderCapturing();
    const activeDisplayName = activeDisplay?.name ?? '';
    // On HarmonyOS SuperLauncher, the virtual display lives in its own DisplayGroup (e.g. screenId=1009,
    // MainDisplayIdOfGroup=1009), so defaultDisplay.id may equal activeDisplayId. Check id !== 0 and name too.
    const isExternalDisplay = activeDisplayId !== 0 ||
      (defaultDisplay !== undefined && activeDisplayId !== defaultDisplay.id) ||
      isProjectedDisplayName(activeDisplayName);
    const hasMirrorOrExternal = hasActiveMirrorOrExternalDisplay(allSnapshots, defaultDisplayId, screenRecording);
    const externalOrMirrorNow = isExternalDisplay || hasMirrorOrExternal;
    if (WindowDisplayAdapter.lastExternalOrMirrorActive && !externalOrMirrorNow &&
      WindowDisplayAdapter.manualOverride === 'portrait') {
      WindowDisplayAdapter.manualOverride = 'auto';
    }
    if (!externalOrMirrorNow) {
      // Clear previous external display maximize records so re-connecting to SuperLauncher/car re-maximizes cleanly.
      WindowDisplayAdapter.autoMaximizeAttemptsByDisplay.clear();
    }
    WindowDisplayAdapter.lastExternalOrMirrorActive = externalOrMirrorNow;

    // Trust activeDisplay.densityPixels when valid so external/SuperLauncher switches aren't distorted by stale phone UIContext DPI!
    const hasValidDensity = !!(activeDisplay && activeDisplay.densityPixels > 0);
    const density = hasValidDensity ? activeDisplay!.densityPixels : 3;
    let displayWidthVp = activeDisplay ? activeDisplay.width / density : 0;
    let displayHeightVp = activeDisplay ? activeDisplay.height / density : 0;
    let windowWidthVp = props.windowRect.width > 0 ? props.windowRect.width / density : 0;
    let windowHeightVp = props.windowRect.height > 0 ? props.windowRect.height / density : 0;
    if (!hasValidDensity) {
      try {
        const ui = win.getUIContext();
        if (props.windowRect.width > 0) windowWidthVp = ui.px2vp(props.windowRect.width);
        if (props.windowRect.height > 0) windowHeightVp = ui.px2vp(props.windowRect.height);
        if (activeDisplay && activeDisplay.width > 0) displayWidthVp = ui.px2vp(activeDisplay.width);
        if (activeDisplay && activeDisplay.height > 0) displayHeightVp = ui.px2vp(activeDisplay.height);
      } catch (_) {}
    }

    const rectSizeChanged = props.windowRect.width !== WindowDisplayAdapter.lastWindowRectW ||
      props.windowRect.height !== WindowDisplayAdapter.lastWindowRectH;
    if (rectSizeChanged) {
      WindowDisplayAdapter.lastWindowRectW = props.windowRect.width;
      WindowDisplayAdapter.lastWindowRectH = props.windowRect.height;
    }

    let windowStatus = window.WindowStatusType.UNDEFINED;
    try {
      windowStatus = win.getWindowStatus();
    } catch (_) {
      windowStatus = window.WindowStatusType.UNDEFINED;
    }

    const decision = evaluateDisplayPolicy({
      deviceType: deviceInfo.deviceType,
      displayWidthVp,
      displayHeightVp,
      windowWidthVp,
      windowHeightVp,
      isExternalDisplay,
      isFloatingWindow: windowStatus === window.WindowStatusType.FLOATING,
      hasMirrorOrExternalDisplay: hasMirrorOrExternal,
      manualOverride: WindowDisplayAdapter.manualOverride,
      videoPlaying: WindowDisplayAdapter.videoPlaying
    });

    const topologySummary = allSnapshots
      .map((d: DisplaySnapshotInfo) => `${d.id}(${d.name ?? ''}):${d.width}x${d.height}:st=${d.state}:sm=${d.sourceMode ?? -1}`)
      .join(',') +
      `|act=${activeDisplayId}(${activeDisplayName})|disp=${Math.round(displayWidthVp)}x${Math.round(displayHeightVp)}` +
      `|win=${Math.round(windowWidthVp)}x${Math.round(windowHeightVp)}|st=${windowStatus}` +
      `|ext=${isExternalDisplay}|mir=${hasMirrorOrExternal}|rec=${screenRecording}|ovr=${WindowDisplayAdapter.manualOverride}|ori=${decision.browseOrientation}`;
    if (topologySummary !== WindowDisplayAdapter.lastTopologyLog) {
      WindowDisplayAdapter.lastTopologyLog = topologySummary;
      hilog.info(0x0, TAG, 'DisplayTopology %{public}s', topologySummary);
    }

    WindowDisplayAdapter.currentDecision = decision;
    AppStorage.setOrCreate('qyxDisplayId', activeDisplayId);
    AppStorage.setOrCreate('qyxDisplayWide', decision.bigLandscapeDisplay);
    AppStorage.setOrCreate('qyxBigScreenLandscape', decision.forcedLandscapeActive);
    AppStorage.setOrCreate('qyxExternalCastDetected', externalOrMirrorNow);
    AppStorage.setOrCreate('qyxWindowStatus', windowStatus);
    if (windowWidthVp > 0) AppStorage.setOrCreate('qyxViewportWidth', Math.round(windowWidthVp));
    if (windowHeightVp > 0) AppStorage.setOrCreate('qyxViewportHeight', Math.round(windowHeightVp));

    // Re-apply full-screen layout, clear aspect-ratio lock & refresh safe-area insets whenever window moves across displays.
    const movedDisplay = WindowDisplayAdapter.lastLayoutDisplayId !== activeDisplayId;
    if (movedDisplay) {
      WindowDisplayAdapter.lastLayoutDisplayId = activeDisplayId;
      WindowDisplayAdapter.cacheBustedDisplayIds.delete(activeDisplayId);
      WindowDisplayAdapter.orientationRetryByDisplay.delete(activeDisplayId);
      WindowDisplayAdapter.autoMaximizeAttemptsByDisplay.delete(activeDisplayId);
      try {
        await win.setWindowLayoutFullScreen(true);
      } catch (_) {}
      if (!WindowDisplayAdapter.isWindowActive(win)) return;
      if (isPcBorderlessDevice(deviceInfo.deviceType)) {
        try { win.setWindowDecorVisible(false); } catch (_) {}
        try { win.setWindowDecorHeight(PC_DECOR_HEIGHT_VP); } catch (_) {}
      }
      if (isExternalDisplay || deviceInfo.deviceType === 'car') {
        try {
          await win.resetAspectRatio();
        } catch (_) {}
        if (!WindowDisplayAdapter.isWindowActive(win)) return;
      }
      WindowDisplayAdapter.onInsetsDirty?.();
    } else if (rectSizeChanged) {
      WindowDisplayAdapter.onInsetsDirty?.();
    }

    if (deviceInfo.deviceType === 'tv') {
      return;
    }

    // 1. Toggle landscape multi-window mode (requires preferMultiWindowOrientation: "landscape_auto" in module.json5).
    if (WindowDisplayAdapter.landscapeMultiWindowEnabled !== decision.enableLandscapeMultiWindow) {
      try {
        if (decision.enableLandscapeMultiWindow) {
          await win.enableLandscapeMultiWindow();
        } else {
          await win.disableLandscapeMultiWindow();
        }
        if (!WindowDisplayAdapter.isWindowActive(win)) return;
        WindowDisplayAdapter.landscapeMultiWindowEnabled = decision.enableLandscapeMultiWindow;
      } catch (_) {
        // Not all devices/window states support toggling landscape multi-window.
      }
    }

    // 2. Apply browse orientation (supported only on phone/tablet per HarmonyOS SDK).
    const supportsOrientationApi = deviceInfo.deviceType === 'phone' || deviceInfo.deviceType === 'tablet';
    let requestedLandscapeRotation = false;
    if (supportsOrientationApi && decision.browseOrientation !== 'unchanged') {
      const targetOrientation = toWindowOrientation(decision.browseOrientation);
      const stillPortraitWhenLandscapeWanted = decision.forcedLandscapeActive &&
        windowWidthVp > 0 && windowHeightVp > windowWidthVp;
      if (!stillPortraitWhenLandscapeWanted) {
        WindowDisplayAdapter.orientationRetryByDisplay.delete(activeDisplayId);
      }
      const retries = WindowDisplayAdapter.orientationRetryByDisplay.get(activeDisplayId) ?? 0;
      const displaySwitched = WindowDisplayAdapter.lastOrientationDisplayId !== activeDisplayId;
      const canRetryPortrait = stillPortraitWhenLandscapeWanted && retries < 2;
      if (WindowDisplayAdapter.lastBrowseOrientation !== targetOrientation ||
        displaySwitched ||
        canRetryPortrait) {
        if (stillPortraitWhenLandscapeWanted && !displaySwitched &&
          WindowDisplayAdapter.lastBrowseOrientation === targetOrientation) {
          WindowDisplayAdapter.orientationRetryByDisplay.set(activeDisplayId, retries + 1);
        }
        try {
          let currentPreferred = -1;
          try {
            currentPreferred = win.getPreferredOrientation();
          } catch (_) {
            currentPreferred = -1;
          }
          if (isExternalDisplay && stillPortraitWhenLandscapeWanted && !displaySwitched &&
            currentPreferred === targetOrientation &&
            !WindowDisplayAdapter.cacheBustedDisplayIds.has(activeDisplayId)) {
            WindowDisplayAdapter.cacheBustedDisplayIds.add(activeDisplayId);
            const bounce = targetOrientation === window.Orientation.LANDSCAPE ?
              window.Orientation.AUTO_ROTATION_LANDSCAPE : window.Orientation.LANDSCAPE;
            await win.setPreferredOrientation(bounce);
            if (!WindowDisplayAdapter.isWindowActive(win)) return;
          }
          await win.setPreferredOrientation(targetOrientation);
          if (!WindowDisplayAdapter.isWindowActive(win)) return;
          requestedLandscapeRotation = isExternalDisplay && stillPortraitWhenLandscapeWanted;
          let afterPreferred = -1;
          try {
            afterPreferred = win.getPreferredOrientation();
          } catch (_) {
            afterPreferred = -1;
          }
          hilog.info(0x0, TAG,
            'Applied orientation target=%{public}d before=%{public}d after=%{public}d display=%{public}d win=%{public}dx%{public}d',
            targetOrientation, currentPreferred, afterPreferred, activeDisplayId,
            Math.round(windowWidthVp), Math.round(windowHeightVp));
          WindowDisplayAdapter.lastBrowseOrientation = targetOrientation;
          WindowDisplayAdapter.lastOrientationDisplayId = activeDisplayId;
          if (isExternalDisplay && stillPortraitWhenLandscapeWanted &&
            !WindowDisplayAdapter.cacheBustedDisplayIds.has(activeDisplayId)) {
            WindowDisplayAdapter.scheduleExternalRetry(350);
          }
        } catch (_) {
          hilog.warn(0x0, TAG, 'Could not update browse orientation for display %{public}d', activeDisplayId);
        }
      }
    } else if (supportsOrientationApi && WindowDisplayAdapter.lastBrowseOrientation !== undefined) {
      // Restore module.json5 follow_desktop after exiting forced big-screen landscape.
      try {
        await win.setPreferredOrientation(window.Orientation.FOLLOW_DESKTOP);
        if (!WindowDisplayAdapter.isWindowActive(win)) return;
        WindowDisplayAdapter.lastBrowseOrientation = undefined;
        WindowDisplayAdapter.lastOrientationDisplayId = activeDisplayId;
        WindowDisplayAdapter.cacheBustedDisplayIds.clear();
        WindowDisplayAdapter.orientationRetryByDisplay.clear();
        WindowDisplayAdapter.clearRetryTimer();
        hilog.info(0x0, TAG, 'Restored follow_desktop orientation on display %{public}d', activeDisplayId);
      } catch (_) {
        hilog.warn(0x0, TAG, 'Could not restore follow_desktop orientation for display %{public}d', activeDisplayId);
      }
    }

    // 3. When projected onto SuperLauncher / HarmonySpace / car / external display and the window leaves
    //    horizontal OR vertical display space unused, clear aspect-ratio lock, request immersive maximize
    //    (where supported), and fall back to axis-normalized moveWindowTo + resize if still floating.
    //    Bounded to 4 attempts per display so staged ResizeVirtualScreen events still maximize reliably!
    const maxAttempts = WindowDisplayAdapter.autoMaximizeAttemptsByDisplay.get(activeDisplayId) ?? 0;
    if (!decision.shouldAutoMaximize && maxAttempts > 0) {
      WindowDisplayAdapter.autoMaximizeAttemptsByDisplay.delete(activeDisplayId);
    }
    if (allowAutoMaximize && decision.shouldAutoMaximize && !requestedLandscapeRotation && maxAttempts < 4) {
      WindowDisplayAdapter.autoMaximizeAttemptsByDisplay.set(activeDisplayId, maxAttempts + 1);
      try {
        await win.resetAspectRatio();
      } catch (_) {}
      if (!WindowDisplayAdapter.isWindowActive(win)) return;
      const supportsMaximizeApi = deviceInfo.deviceType !== 'car' && deviceInfo.deviceType !== 'tv';
      if (supportsMaximizeApi) {
        try {
          await win.maximize(window.MaximizePresentation.ENTER_IMMERSIVE);
          if (!WindowDisplayAdapter.isWindowActive(win)) return;
          hilog.info(0x0, TAG,
            'Auto-maximized(ENTER_IMMERSIVE) attempt=%{public}d display=%{public}d disp=%{public}dx%{public}d win=%{public}dx%{public}d',
            maxAttempts + 1, activeDisplayId, Math.round(displayWidthVp), Math.round(displayHeightVp),
            Math.round(windowWidthVp), Math.round(windowHeightVp));
        } catch (_) {
          try {
            await win.maximize();
            if (!WindowDisplayAdapter.isWindowActive(win)) return;
            hilog.info(0x0, TAG, 'Auto-maximized(default) attempt=%{public}d display=%{public}d', maxAttempts + 1, activeDisplayId);
          } catch (_) {}
        }
      }
      if (!WindowDisplayAdapter.isWindowActive(win)) return;
      // Re-fetch fresh display & status after awaits; only invoke moveWindowTo + resize in FLOATING mode with landscape-normalized axes!
      try {
        const afterStatus = win.getWindowStatus();
        const afterProps = win.getWindowProperties();
        let freshDisplay: display.Display | undefined = activeDisplay;
        try {
          freshDisplay = display.getDisplayByIdSync(afterProps.displayId);
        } catch (_) {}
        if (afterStatus === window.WindowStatusType.FLOATING &&
          freshDisplay && freshDisplay.width > 0 && freshDisplay.height > 0) {
          const wantLandscape = decision.forcedLandscapeActive ||
            afterProps.windowRect.width >= afterProps.windowRect.height;
          const targetW = wantLandscape ? Math.max(freshDisplay.width, freshDisplay.height) : freshDisplay.width;
          const targetH = wantLandscape ? Math.min(freshDisplay.width, freshDisplay.height) : freshDisplay.height;
          if (afterProps.windowRect.height < targetH * 0.92 || afterProps.windowRect.width < targetW * 0.8) {
            try { await win.moveWindowTo(0, 0); } catch (_) {}
            if (!WindowDisplayAdapter.isWindowActive(win)) return;
            await win.resize(targetW, targetH);
            if (!WindowDisplayAdapter.isWindowActive(win)) return;
            await win.setWindowLayoutFullScreen(true);
            if (!WindowDisplayAdapter.isWindowActive(win)) return;
            hilog.info(0x0, TAG, 'Resized floating external window to %{public}dx%{public}d px', targetW, targetH);
          }
        }
      } catch (_) {}
      WindowDisplayAdapter.onInsetsDirty?.();
      if (maxAttempts === 0) {
        // Post-transition check (~300ms) in case WMS commits maximize/ResizeVirtualScreen asynchronously.
        WindowDisplayAdapter.scheduleExternalRetry(300);
      }
    } else if (requestedLandscapeRotation && isExternalDisplay) {
      WindowDisplayAdapter.scheduleExternalRetry(350);
    }
  }
}
