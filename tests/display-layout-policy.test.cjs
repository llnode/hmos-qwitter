const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const { test } = require('node:test');
const assert = require('node:assert/strict');
const vm = require('node:vm');
const { stripTypeScriptTypes } = require('node:module');

function loadEtsModule(relPath) {
  const src = readFileSync(join(__dirname, '..', relPath), 'utf8');
  let js = stripTypeScriptTypes(src, { mode: 'transform' });
  js = js
    .replace(/export\s+const\s+(\w+)/g, 'const $1')
    .replace(/export\s+function\s+(\w+)/g, 'function $1')
    .replace(/export\s+class\s+(\w+)/g, 'class $1');
  const exportNames = Array.from(src.matchAll(/export\s+(?:const|class|function)\s+(\w+)/g), (m) => m[1]);
  js += '\n' + exportNames.map((n) => `exports.${n} = ${n};`).join('\n');
  const exports = {};
  vm.runInNewContext(js, { exports, Math, Number, String, Array, Object, RegExp, console }, { filename: relPath });
  return exports;
}

const Policy = loadEtsModule('entry/src/main/ets/core/DisplayLayoutPolicy.ets');

test('isProjectedDisplayName & isScreenCaptureDisplayName: matches projection displays while excluding screen recording', () => {
  assert.equal(Policy.isProjectedDisplayName('SuperLauncher'), true);
  assert.equal(Policy.isProjectedDisplayName('superlauncher_virtual_0'), true);
  assert.equal(Policy.isProjectedDisplayName('HiCarDisplay'), true);
  assert.equal(Policy.isProjectedDisplayName('CarlinkScreen'), true);
  assert.equal(Policy.isProjectedDisplayName('SmartScreenCast'), true);
  assert.equal(Policy.isProjectedDisplayName('Built-in Screen'), false);
  assert.equal(Policy.isProjectedDisplayName('ScreenRecorder'), false);
  assert.equal(Policy.isProjectedDisplayName(''), false);
  assert.equal(Policy.isProjectedDisplayName(undefined), false);

  assert.equal(Policy.isScreenCaptureDisplayName('ScreenRecorder'), true);
  assert.equal(Policy.isScreenCaptureDisplayName('AVScreenCapture_0'), true);
  assert.equal(Policy.isScreenCaptureDisplayName('screen_record_virtual'), true);
  assert.equal(Policy.isScreenCaptureDisplayName('SuperLauncher'), false);
});

test('hasActiveMirrorOrExternalDisplay: single phone screen returns false', () => {
  assert.equal(
    Policy.hasActiveMirrorOrExternalDisplay(
      [{ id: 0, name: 'Built-in', width: 1260, height: 2720, state: 2, sourceMode: 0 }],
      0
    ),
    false
  );
});

test('hasActiveMirrorOrExternalDisplay: screen recording on display 0 (sourceMode=2) or capture virtual display does NOT force phone landscape', () => {
  // HarmonyOS system screen recording flips primary display 0 to sourceMode=2 (MIRROR)
  assert.equal(
    Policy.hasActiveMirrorOrExternalDisplay(
      [{ id: 0, name: 'UNKNOWN', width: 1320, height: 2848, state: 2, sourceMode: 2 }],
      0
    ),
    false
  );
  // Portrait virtual capture display must NOT force landscape
  assert.equal(
    Policy.hasActiveMirrorOrExternalDisplay(
      [
        { id: 0, name: 'UNKNOWN', width: 1320, height: 2848, state: 2, sourceMode: 2 },
        { id: 1001, name: 'UNKNOWN', width: 1320, height: 2848, state: 2, sourceMode: 2 }
      ],
      0
    ),
    false
  );
  // Named ScreenRecorder / AVScreenCapture virtual display must NOT force landscape even if landscape dimensions
  assert.equal(
    Policy.hasActiveMirrorOrExternalDisplay(
      [
        { id: 0, name: 'UNKNOWN', width: 1320, height: 2848, state: 2, sourceMode: 2 },
        { id: 1002, name: 'ScreenRecorder', width: 1920, height: 1080, state: 2, sourceMode: 2 }
      ],
      0
    ),
    false
  );
  // Active system screen recorder flag suppresses external mirror rotation unconditionally
  assert.equal(
    Policy.hasActiveMirrorOrExternalDisplay(
      [
        { id: 0, name: 'UNKNOWN', width: 1320, height: 2848, state: 2, sourceMode: 2 },
        { id: 2, name: 'HDMI', width: 1920, height: 1080, state: 2, sourceMode: 2 }
      ],
      0,
      true
    ),
    false
  );
});

test('hasActiveMirrorOrExternalDisplay: genuine secondary landscape external mirror display returns true', () => {
  assert.equal(
    Policy.hasActiveMirrorOrExternalDisplay(
      [
        { id: 0, name: 'Built-in', width: 1260, height: 2720, state: 2, sourceMode: 2 },
        { id: 2, name: 'HDMI-TV', width: 1920, height: 1080, state: 2, sourceMode: 2 }
      ],
      0
    ),
    true
  );
  assert.equal(
    Policy.hasActiveMirrorOrExternalDisplay(
      [
        { id: 0, name: 'Built-in', width: 1260, height: 2720, state: 2, sourceMode: 2 },
        { id: 3, name: 'SmartScreenCast', width: 1280, height: 720, state: 2, sourceMode: 2 }
      ],
      0
    ),
    true
  );
});

test('hasActiveMirrorOrExternalDisplay: SuperLauncher ALONE (sourceMode=4) does NOT force phone display 0 to rotate', () => {
  assert.equal(
    Policy.hasActiveMirrorOrExternalDisplay(
      [
        { id: 0, name: 'Built-in', width: 1260, height: 2720, state: 2, sourceMode: 0 },
        { id: 1009, name: 'SuperLauncher', width: 1920, height: 720, state: 2, sourceMode: 4 }
      ],
      0
    ),
    false
  );
});

test('hasActiveMirrorOrExternalDisplay: ignores powered-off mirror display (state=1)', () => {
  assert.equal(
    Policy.hasActiveMirrorOrExternalDisplay(
      [
        { id: 0, width: 1260, height: 2720, state: 2, sourceMode: 0 },
        { id: 2, width: 1920, height: 1080, state: 1, sourceMode: 2 }
      ],
      0
    ),
    false
  );
});

test('evaluateDisplayPolicy: SuperLauncher virtual portrait screen requests explicit LANDSCAPE to trigger ResizeVirtualScreen', () => {
  const decision = Policy.evaluateDisplayPolicy({
    deviceType: 'phone',
    displayWidthVp: 420,
    displayHeightVp: 906,
    windowWidthVp: 420,
    windowHeightVp: 906,
    isExternalDisplay: true,
    isFloatingWindow: false,
    hasMirrorOrExternalDisplay: false,
    manualOverride: 'auto'
  });
  assert.equal(decision.bigLandscapeDisplay, true);
  assert.equal(decision.forcedLandscapeActive, true);
  assert.equal(decision.enableLandscapeMultiWindow, true);
  assert.equal(decision.browseOrientation, 'landscape');
  assert.equal(decision.shouldAutoMaximize, false);
});

test('evaluateDisplayPolicy: SuperLauncher wide external screen in narrow floating window requests LANDSCAPE and auto-maximizes', () => {
  const decision = Policy.evaluateDisplayPolicy({
    deviceType: 'phone',
    displayWidthVp: 1280,
    displayHeightVp: 720,
    windowWidthVp: 420,
    windowHeightVp: 700,
    isExternalDisplay: true,
    isFloatingWindow: true,
    hasMirrorOrExternalDisplay: false,
    manualOverride: 'auto'
  });
  assert.equal(decision.bigLandscapeDisplay, true);
  assert.equal(decision.forcedLandscapeActive, true);
  assert.equal(decision.enableLandscapeMultiWindow, true);
  assert.equal(decision.browseOrientation, 'landscape');
  assert.equal(decision.shouldAutoMaximize, true);
});

test('evaluateDisplayPolicy: native HarmonyOS car head-unit in narrow floating window auto-maximizes', () => {
  const decision = Policy.evaluateDisplayPolicy({
    deviceType: 'car',
    displayWidthVp: 1280,
    displayHeightVp: 480,
    windowWidthVp: 412,
    windowHeightVp: 480,
    isExternalDisplay: false,
    isFloatingWindow: true,
    hasMirrorOrExternalDisplay: false,
    manualOverride: 'auto'
  });
  assert.equal(decision.bigLandscapeDisplay, true);
  assert.equal(decision.forcedLandscapeActive, false);
  assert.equal(decision.enableLandscapeMultiWindow, true);
  assert.equal(decision.browseOrientation, 'unchanged');
  assert.equal(decision.shouldAutoMaximize, true);
});

test('evaluateDisplayPolicy: SuperLauncher full-width band with underfilled vertical height (<92%) auto-maximizes', () => {
  const decision = Policy.evaluateDisplayPolicy({
    deviceType: 'phone',
    displayWidthVp: 1280,
    displayHeightVp: 720,
    windowWidthVp: 1280,
    windowHeightVp: 600,
    isExternalDisplay: true,
    isFloatingWindow: false,
    hasMirrorOrExternalDisplay: false,
    manualOverride: 'auto'
  });
  assert.equal(decision.bigLandscapeDisplay, true);
  assert.equal(decision.forcedLandscapeActive, true);
  assert.equal(decision.browseOrientation, 'landscape');
  assert.equal(decision.shouldAutoMaximize, true);
});

test('evaluateDisplayPolicy: phone wireless mirror (not external display) uses auto_rotation_landscape', () => {
  const decision = Policy.evaluateDisplayPolicy({
    deviceType: 'phone',
    displayWidthVp: 420,
    displayHeightVp: 906,
    windowWidthVp: 420,
    windowHeightVp: 906,
    isExternalDisplay: false,
    isFloatingWindow: false,
    hasMirrorOrExternalDisplay: true,
    manualOverride: 'auto'
  });
  assert.equal(decision.bigLandscapeDisplay, true);
  assert.equal(decision.forcedLandscapeActive, true);
  assert.equal(decision.enableLandscapeMultiWindow, true);
  assert.equal(decision.browseOrientation, 'auto_rotation_landscape');
  assert.equal(decision.shouldAutoMaximize, false);
});

test('evaluateDisplayPolicy: normal portrait phone stays unchanged even when SuperLauncher virtual screen exists', () => {
  const decision = Policy.evaluateDisplayPolicy({
    deviceType: 'phone',
    displayWidthVp: 420,
    displayHeightVp: 906,
    windowWidthVp: 420,
    windowHeightVp: 906,
    isExternalDisplay: false,
    isFloatingWindow: false,
    hasMirrorOrExternalDisplay: false,
    manualOverride: 'auto'
  });
  assert.equal(decision.bigLandscapeDisplay, false);
  assert.equal(decision.forcedLandscapeActive, false);
  assert.equal(decision.enableLandscapeMultiWindow, false);
  assert.equal(decision.browseOrientation, 'unchanged');
  assert.equal(decision.shouldAutoMaximize, false);
});

test('evaluateDisplayPolicy: manual override toggles landscape on and returns to follow_desktop on portrait override', () => {
  const forcedOn = Policy.evaluateDisplayPolicy({
    deviceType: 'phone',
    displayWidthVp: 420,
    displayHeightVp: 906,
    windowWidthVp: 420,
    windowHeightVp: 906,
    isExternalDisplay: false,
    isFloatingWindow: false,
    hasMirrorOrExternalDisplay: false,
    manualOverride: 'landscape'
  });
  assert.equal(forcedOn.bigLandscapeDisplay, true);
  assert.equal(forcedOn.forcedLandscapeActive, true);
  assert.equal(forcedOn.browseOrientation, 'auto_rotation_landscape');

  const forcedOffOnSuperLauncher = Policy.evaluateDisplayPolicy({
    deviceType: 'phone',
    displayWidthVp: 1280,
    displayHeightVp: 720,
    windowWidthVp: 1280,
    windowHeightVp: 720,
    isExternalDisplay: true,
    isFloatingWindow: false,
    hasMirrorOrExternalDisplay: false,
    manualOverride: 'portrait'
  });
  assert.equal(forcedOffOnSuperLauncher.forcedLandscapeActive, false);
  assert.equal(forcedOffOnSuperLauncher.browseOrientation, 'follow_desktop');
});

test('evaluateDisplayPolicy: car floating window >= 80% display width does not re-trigger auto-maximize', () => {
  const decision = Policy.evaluateDisplayPolicy({
    deviceType: 'car',
    displayWidthVp: 1280,
    displayHeightVp: 720,
    windowWidthVp: 1050,
    windowHeightVp: 720,
    isExternalDisplay: false,
    isFloatingWindow: true,
    hasMirrorOrExternalDisplay: false,
    manualOverride: 'auto'
  });
  assert.equal(decision.shouldAutoMaximize, false);
});

test('layout breakpoints: car ultra-wide, medium compact/tall landscape, and portrait phone', () => {
  assert.equal(Policy.shouldUseSideRail(1280, 440), true);
  assert.equal(Policy.shouldUseSplitPane(1280, 440), true);
  assert.equal(Policy.isCompactLandscape(1280, 440), true);

  // 520vp height uses compact side rail to avoid clipping buttons on car/split screens (< 560vp)
  assert.equal(Policy.shouldUseSideRail(840, 520), true);
  assert.equal(Policy.shouldUseSplitPane(840, 520), false);
  assert.equal(Policy.isCompactLandscape(840, 520), true);

  assert.equal(Policy.shouldUseSideRail(900, 640), true);
  assert.equal(Policy.shouldUseSplitPane(900, 640), false);
  assert.equal(Policy.isCompactLandscape(900, 640), false);

  assert.equal(Policy.shouldUseSideRail(412, 915), false);
  assert.equal(Policy.shouldUseSplitPane(412, 915), false);
  assert.equal(Policy.isCompactLandscape(412, 915), false);
});

test('evaluateDisplayPolicy: video playback on phone/tablet follows device orientation while SuperLauncher keeps landscape', () => {
  const phoneVideo = Policy.evaluateDisplayPolicy({
    deviceType: 'phone',
    displayWidthVp: 420,
    displayHeightVp: 906,
    windowWidthVp: 420,
    windowHeightVp: 906,
    isExternalDisplay: false,
    isFloatingWindow: false,
    hasMirrorOrExternalDisplay: false,
    manualOverride: 'auto',
    videoPlaying: true
  });
  assert.equal(phoneVideo.browseOrientation, 'auto_rotation');
  assert.equal(phoneVideo.forcedLandscapeActive, false);

  const superLauncherVideo = Policy.evaluateDisplayPolicy({
    deviceType: 'phone',
    displayWidthVp: 1280,
    displayHeightVp: 720,
    windowWidthVp: 1280,
    windowHeightVp: 720,
    isExternalDisplay: true,
    isFloatingWindow: false,
    hasMirrorOrExternalDisplay: false,
    manualOverride: 'auto',
    videoPlaying: true
  });
  assert.equal(superLauncherVideo.forcedLandscapeActive, true);
  assert.equal(superLauncherVideo.browseOrientation, 'landscape');
});

test('isPcBorderlessDevice & decor constants: matches 2in1/pc case-insensitively and excludes phone/tablet/car/tv', () => {
  assert.equal(Policy.PC_DECOR_HEIGHT_VP, 56);
  assert.equal(Policy.PC_DECOR_RIGHT_AVOID_VP, 152);
  assert.equal(Policy.isPcBorderlessDevice('2in1'), true);
  assert.equal(Policy.isPcBorderlessDevice('2IN1'), true);
  assert.equal(Policy.isPcBorderlessDevice('pc'), true);
  assert.equal(Policy.isPcBorderlessDevice('PC'), true);
  assert.equal(Policy.isPcBorderlessDevice('phone'), false);
  assert.equal(Policy.isPcBorderlessDevice('tablet'), false);
  assert.equal(Policy.isPcBorderlessDevice('car'), false);
  assert.equal(Policy.isPcBorderlessDevice('tv'), false);
  assert.equal(Policy.isPcBorderlessDevice(''), false);
  assert.equal(Policy.isPcBorderlessDevice(undefined), false);
});

test('evaluateDisplayPolicy: 2in1 and pc keep orientation unchanged even during video playback', () => {
  for (const deviceType of ['2in1', 'pc']) {
    const decision = Policy.evaluateDisplayPolicy({
      deviceType,
      displayWidthVp: 1440,
      displayHeightVp: 900,
      windowWidthVp: 1280,
      windowHeightVp: 800,
      isExternalDisplay: false,
      isFloatingWindow: false,
      hasMirrorOrExternalDisplay: false,
      manualOverride: 'auto',
      videoPlaying: true
    });
    assert.equal(decision.bigLandscapeDisplay, true);
    assert.equal(decision.forcedLandscapeActive, false);
    assert.equal(decision.browseOrientation, 'unchanged');
    assert.equal(decision.shouldAutoMaximize, false);
  }
});
