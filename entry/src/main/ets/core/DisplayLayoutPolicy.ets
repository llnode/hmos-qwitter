/**
 * Display & Projection Layout Policy (synced with Qflick SuperLauncher-verified policy).
 * Pure, dependency-free decision logic for:
 * - HarmonyOS SuperLauncher / Super Desktop (virtual DisplayGroup, ResizeVirtualScreen via explicit LANDSCAPE)
 * - Huawei HiCar / Carlink / native HarmonyOS car head-units (`car`)
 * - Wired & wireless mirror / external displays
 * - MatePad / 2in1 wide landscape screens
 */
export type BrowseOrientationKind =
  'unchanged' |
  'follow_desktop' |
  'landscape' |
  'auto_rotation' |
  'auto_rotation_unspecified' |
  'auto_rotation_landscape' |
  'auto_rotation_restricted';

export type BigScreenOverride = 'auto' | 'landscape' | 'portrait';

export interface DisplaySnapshotInfo {
  id: number;
  name?: string;
  width: number;
  height: number;
  state: number;
  sourceMode?: number;
}

export interface DisplayPolicyInput {
  deviceType: string;
  displayWidthVp: number;
  displayHeightVp: number;
  windowWidthVp: number;
  windowHeightVp: number;
  isExternalDisplay: boolean;
  isFloatingWindow: boolean;
  hasMirrorOrExternalDisplay?: boolean;
  manualOverride?: BigScreenOverride;
  videoPlaying?: boolean;
}

export interface DisplayPolicyDecision {
  bigLandscapeDisplay: boolean;
  forcedLandscapeActive: boolean;
  enableLandscapeMultiWindow: boolean;
  browseOrientation: BrowseOrientationKind;
  shouldAutoMaximize: boolean;
}

export const PC_DECOR_HEIGHT_VP = 56;
export const PC_DECOR_RIGHT_AVOID_VP = 152;

const BIG_LANDSCAPE_MIN_WIDTH_VP = 720;
const SIDE_RAIL_MIN_WIDTH_VP = 720;
const SPLIT_PANE_MIN_WIDTH_VP = 960;
const COMPACT_LANDSCAPE_MAX_HEIGHT_VP = 560;
const AUTO_MAXIMIZE_COVERAGE_RATIO = 0.8;
const AUTO_MAXIMIZE_HEIGHT_RATIO = 0.92;
const DISPLAY_STATE_OFF = 1;
const DISPLAY_SOURCE_MIRROR = 2;
const EXTERNAL_MIRROR_MIN_WIDTH_PX = 1280;
const PROJECTED_DISPLAY_NAME_PATTERN = /superlauncher|hicar|carlink|smartscreen|cast|projection/i;
const SCREEN_CAPTURE_DISPLAY_NAME_PATTERN = /screenrecord|screen_?record|screencap|screen_?capture|avscreencapture|screenshot|scrcpy|record_?screen/i;

export function isPcBorderlessDevice(deviceType?: string): boolean {
  const normalized = (deviceType || '').toLowerCase();
  return normalized === '2in1' || normalized === 'pc';
}

export function isProjectedDisplayName(name?: string): boolean {
  if (typeof name !== 'string' || name.length === 0) return false;
  if (isScreenCaptureDisplayName(name)) return false;
  return PROJECTED_DISPLAY_NAME_PATTERN.test(name);
}

export function isScreenCaptureDisplayName(name?: string): boolean {
  return typeof name === 'string' && name.length > 0 && SCREEN_CAPTURE_DISPLAY_NAME_PATTERN.test(name);
}

export function hasActiveMirrorOrExternalDisplay(
  displays: DisplaySnapshotInfo[],
  defaultDisplayId: number,
  screenCapturedByRecorder: boolean = false
): boolean {
  // Never force-rotate the built-in phone screen while system screen recording / screen capture is active.
  if (screenCapturedByRecorder) {
    return false;
  }
  // On HarmonyOS, starting system screen recording, meeting screen sharing, or screenshot capture flips
  // the built-in primary display (id === 0 / defaultDisplayId) to sourceMode === MIRROR (2), or creates
  // a portrait/capture virtual display. Never auto-force landscape on the built-in display alone —
  // only return true when an actual active secondary external mirror display (non-capture, projected or
  // landscape >= 1280px) is present. SuperLauncher / HiCar / Carlink / USB-C extend move the window onto
  // an external displayId, which isExternalDisplay === true handles directly.
  for (let i = 0; i < displays.length; i++) {
    const item = displays[i];
    if (item.state === DISPLAY_STATE_OFF) {
      continue;
    }
    if (item.id === defaultDisplayId || item.id === 0) {
      continue;
    }
    if (isScreenCaptureDisplayName(item.name)) {
      continue;
    }
    if (item.sourceMode === DISPLAY_SOURCE_MIRROR) {
      const isLandscapeExternal = item.width > item.height && item.width >= EXTERNAL_MIRROR_MIN_WIDTH_PX;
      if (isProjectedDisplayName(item.name) || isLandscapeExternal) {
        return true;
      }
    }
  }
  return false;
}

export function evaluateDisplayPolicy(input: DisplayPolicyInput): DisplayPolicyDecision {
  const device = input.deviceType || 'phone';
  if (device === 'tv') {
    return {
      bigLandscapeDisplay: true,
      forcedLandscapeActive: false,
      enableLandscapeMultiWindow: false,
      browseOrientation: 'unchanged',
      shouldAutoMaximize: false
    };
  }

  const isCar = device === 'car';
  const isPc = isPcBorderlessDevice(device);
  const isLargeDevice = device === 'tablet' || isPc;
  const isWideLandscapeDisplay = input.displayWidthVp >= BIG_LANDSCAPE_MIN_WIDTH_VP &&
    input.displayHeightVp > 0 && input.displayWidthVp > input.displayHeightVp;
  const isExternalWide = input.isExternalDisplay &&
    input.displayWidthVp >= 600 && input.displayHeightVp > 0 && input.displayWidthVp >= input.displayHeightVp;

  const manualOverride: BigScreenOverride = input.manualOverride ?? 'auto';
  const hasMirrorOrExternal = input.hasMirrorOrExternalDisplay === true;
  // On phones, both wireless mirror displays (e.g. TV) and virtual external displays (e.g. SuperLauncher)
  // default to portrait phone bounds unless the app requests landscape.
  const forcedLandscapeActive = manualOverride === 'landscape' ||
    (manualOverride === 'auto' && (input.isExternalDisplay || hasMirrorOrExternal) && !isCar && !isLargeDevice);

  const bigLandscapeDisplay = isCar || isWideLandscapeDisplay || isExternalWide || forcedLandscapeActive || input.isExternalDisplay;

  let browseOrientation: BrowseOrientationKind = 'unchanged';
  if (forcedLandscapeActive) {
    // External/virtual projected displays (SuperLauncher / HiCar / Carlink) often run with the phone screen off
    // and motion sensors disabled, and SuperLauncher only triggers ResizeVirtualScreen to landscape for explicit
    // window.Orientation.LANDSCAPE (not sensor-driven AUTO_ROTATION_LANDSCAPE).
    browseOrientation = input.isExternalDisplay ? 'landscape' : 'auto_rotation_landscape';
  } else if (input.videoPlaying === true && !isCar && !isPc) {
    // During full-screen video playback on phone/tablet, follow physical device orientation via sensor
    // (AUTO_ROTATION works even when Control Panel rotation lock is enabled).
    browseOrientation = 'auto_rotation';
  } else if (manualOverride === 'portrait') {
    browseOrientation = 'follow_desktop';
  } else if (isCar || isPc) {
    // setPreferredOrientation is unsupported on car/2in1/pc in HarmonyOS SDK; keep 'unchanged'.
    browseOrientation = 'unchanged';
  } else if (isExternalWide) {
    browseOrientation = 'auto_rotation_unspecified';
  } else if (isLargeDevice) {
    browseOrientation = 'follow_desktop';
  }

  const enableLandscapeMultiWindow = bigLandscapeDisplay || isLargeDevice;
  const widthUnderfilled = input.windowWidthVp > 0 && input.displayWidthVp > 0 &&
    input.windowWidthVp < input.displayWidthVp * AUTO_MAXIMIZE_COVERAGE_RATIO;
  const heightUnderfilled = input.windowHeightVp > 0 && input.displayHeightVp > 0 &&
    input.windowHeightVp < input.displayHeightVp * AUTO_MAXIMIZE_HEIGHT_RATIO;
  const windowSmallerThanDisplay = widthUnderfilled || heightUnderfilled;
  // On SuperLauncher / car external displays, request maximize/resize whenever width OR height underfills
  // the display (covers both floating windows and full-width phone-aspect-ratio bands on 16:9/wide car screens).
  const shouldAutoMaximize = (isCar || input.isExternalDisplay) && windowSmallerThanDisplay &&
    (input.isFloatingWindow || input.isExternalDisplay);

  return {
    bigLandscapeDisplay,
    forcedLandscapeActive,
    enableLandscapeMultiWindow,
    browseOrientation,
    shouldAutoMaximize
  };
}

export function shouldUseSideRail(viewportWidthVp: number, viewportHeightVp: number): boolean {
  return viewportWidthVp >= SIDE_RAIL_MIN_WIDTH_VP &&
    viewportHeightVp > 0 &&
    viewportWidthVp > viewportHeightVp;
}

export function shouldUseSplitPane(viewportWidthVp: number, viewportHeightVp: number): boolean {
  return viewportWidthVp >= SPLIT_PANE_MIN_WIDTH_VP &&
    viewportHeightVp > 0 &&
    viewportWidthVp > viewportHeightVp;
}

export function isCompactLandscape(viewportWidthVp: number, viewportHeightVp: number): boolean {
  return shouldUseSideRail(viewportWidthVp, viewportHeightVp) &&
    viewportHeightVp < COMPACT_LANDSCAPE_MAX_HEIGHT_VP;
}
