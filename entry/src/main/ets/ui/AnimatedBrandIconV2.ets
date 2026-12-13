import { PathShape } from '@kit.ArkUI';
import { launcherIconImage, launcherIconWingKind } from '../data/LauncherIconChoices';

/**
 * Builds SVG path commands (in px) tightly outlining the bird's wing in lg_01 / lg_02 icons.
 */
function buildWingClipCommands(px: number): string {
  const f = (ratio: number): string => (px * ratio).toFixed(1);
  return 'M ' + f(0.16) + ' ' + f(0.15) +
    ' C ' + f(0.28) + ' ' + f(0.23) + ' ' + f(0.45) + ' ' + f(0.32) + ' ' + f(0.58) + ' ' + f(0.42) +
    ' C ' + f(0.64) + ' ' + f(0.48) + ' ' + f(0.62) + ' ' + f(0.59) + ' ' + f(0.50) + ' ' + f(0.63) +
    ' C ' + f(0.36) + ' ' + f(0.63) + ' ' + f(0.24) + ' ' + f(0.54) + ' ' + f(0.18) + ' ' + f(0.39) +
    ' C ' + f(0.14) + ' ' + f(0.29) + ' ' + f(0.14) + ' ' + f(0.20) + ' ' + f(0.16) + ' ' + f(0.15) + ' Z';
}

/**
 * Builds SVG path commands (in px) covering ONLY the protruding upper-left wing over pure-black sky
 * so the static wing disappears behind the articulated pivoting wing without clipping head/belly/tail.
 */
function buildWingSkyMaskCommands(px: number): string {
  const f = (ratio: number): string => (px * ratio).toFixed(1);
  return 'M ' + f(0.10) + ' ' + f(0.12) +
    ' L ' + f(0.54) + ' ' + f(0.35) +
    ' L ' + f(0.45) + ' ' + f(0.49) +
    ' L ' + f(0.33) + ' ' + f(0.59) +
    ' L ' + f(0.12) + ' ' + f(0.54) + ' Z';
}

/**
 * Brand icon with articulated wing-flapping refresh animation.
 * - For winged bird icons (`lg_01` incl. default, `lg_02`), flaps the clipped wing independently around
 *   the bird's shoulder pivot with 3D foreshortening + gentle flight bob during refresh.
 * - For the bubble flying bird (`lg_04`), runs a wing-beat flight flutter during refresh.
 * - For non-bird icons (`lg_03` quill, `lg_05` interwoven X), remains crisp and static.
 */
@ComponentV2
export struct AnimatedBrandIconV2 {
  @Param iconId: string = '';
  @Param iconSize: number = 28;
  @Param radius: number = 7;
  @Param refreshing: boolean = false;
  @Param triggerSeq: number = 0;
  @Param onTap: () => void = () => {};

  @Local private flapping: boolean = false;
  @Local private wingAngle: number = 0;
  @Local private wingScaleX: number = 1;
  @Local private wingScaleY: number = 1;
  @Local private bodyOffsetY: number = 0;
  @Local private bubbleRotate: number = 0;
  @Local private bubbleScaleX: number = 1;
  @Local private bubbleScaleY: number = 1;

  private flapTimer: number = -1;
  private strokeDown: boolean = false;
  private minStrokesLeft: number = 0;
  private alive: boolean = true;

  aboutToAppear(): void {
    this.alive = true;
    if (this.refreshing && launcherIconWingKind(this.iconId) !== 'none') {
      this.startFlap(6);
    }
  }

  aboutToDisappear(): void {
    this.alive = false;
    this.stopFlapImmediate();
  }

  @Monitor('refreshing')
  onRefreshingChanged(): void {
    if (this.refreshing && launcherIconWingKind(this.iconId) !== 'none') {
      this.startFlap(6);
    }
  }

  @Monitor('triggerSeq')
  onTriggerChanged(): void {
    if (this.triggerSeq > 0 && launcherIconWingKind(this.iconId) !== 'none') {
      this.startFlap(6);
    }
  }

  @Monitor('iconId')
  onIconChanged(): void {
    if (launcherIconWingKind(this.iconId) === 'none') {
      this.stopFlapImmediate();
    }
  }

  private stopFlapImmediate(): void {
    if (this.flapTimer >= 0) {
      clearTimeout(this.flapTimer);
      this.flapTimer = -1;
    }
    this.flapping = false;
    this.wingAngle = 0;
    this.wingScaleX = 1;
    this.wingScaleY = 1;
    this.bodyOffsetY = 0;
    this.bubbleRotate = 0;
    this.bubbleScaleX = 1;
    this.bubbleScaleY = 1;
    this.minStrokesLeft = 0;
  }

  private startFlap(minStrokes: number): void {
    if (!this.alive || launcherIconWingKind(this.iconId) === 'none') return;
    this.minStrokesLeft = Math.max(this.minStrokesLeft, minStrokes);
    if (this.flapping) return;
    this.flapping = true;
    this.strokeDown = false;
    this.stepFlap();
  }

  private stepFlap(): void {
    if (!this.alive) return;
    const kind = launcherIconWingKind(this.iconId);
    if (kind === 'none' || (!this.refreshing && this.minStrokesLeft <= 0)) {
      this.settleRest();
      return;
    }
    this.strokeDown = !this.strokeDown;
    if (this.minStrokesLeft > 0) this.minStrokesLeft--;
    const down = this.strokeDown;
    try {
      this.getUIContext().animateTo({ duration: 145, curve: Curve.EaseInOut }, () => {
        if (kind === 'bird_wing') {
          this.wingAngle = down ? -24 : 15;
          this.wingScaleX = down ? 0.96 : 1.03;
          this.wingScaleY = down ? 0.78 : 1.05;
          this.bodyOffsetY = down ? -1.8 : 1.0;
        } else {
          this.bubbleRotate = down ? -9 : 7;
          this.bubbleScaleX = down ? 1.05 : 0.96;
          this.bubbleScaleY = down ? 0.90 : 1.06;
          this.bodyOffsetY = down ? -2.0 : 1.2;
        }
      });
    } catch (_) {}
    if (this.flapTimer >= 0) clearTimeout(this.flapTimer);
    this.flapTimer = setTimeout(() => {
      this.flapTimer = -1;
      this.stepFlap();
    }, 150);
  }

  private settleRest(): void {
    if (this.flapTimer >= 0) {
      clearTimeout(this.flapTimer);
      this.flapTimer = -1;
    }
    try {
      this.getUIContext().animateTo({ duration: 160, curve: Curve.EaseOut }, () => {
        this.wingAngle = 0;
        this.wingScaleX = 1;
        this.wingScaleY = 1;
        this.bodyOffsetY = 0;
        this.bubbleRotate = 0;
        this.bubbleScaleX = 1;
        this.bubbleScaleY = 1;
      });
    } catch (_) {}
    this.flapTimer = setTimeout(() => {
      this.flapTimer = -1;
      if (this.alive && !this.refreshing && this.minStrokesLeft <= 0) {
        this.flapping = false;
      }
    }, 170);
  }

  private iconPx(): number {
    try {
      return Math.max(24, this.getUIContext().vp2px(this.iconSize));
    } catch (_) {
      return Math.max(24, this.iconSize * 3);
    }
  }

  build() {
    if (this.flapping && launcherIconWingKind(this.iconId) === 'bird_wing') {
      Stack({ alignContent: Alignment.Center }) {
        // Bird body layer (with gentle vertical flight bob)
        Stack({ alignContent: Alignment.TopStart }) {
          Image(launcherIconImage(this.iconId))
            .width(this.iconSize)
            .height(this.iconSize)
            .draggable(false)

          // Mask out the static wing blade over pure-black sky so the pivoting wing leaves no ghost
          Path()
            .width(this.iconSize)
            .height(this.iconSize)
            .commands(buildWingSkyMaskCommands(this.iconPx()))
            .fill('#000000')
            .stroke(Color.Transparent)

          // Articulated flapping wing clipped cleanly and anchored at the shoulder joint
          Image(launcherIconImage(this.iconId))
            .width(this.iconSize)
            .height(this.iconSize)
            .draggable(false)
            .clipShape(new PathShape({ commands: buildWingClipCommands(this.iconPx()) }))
            .rotate({ angle: this.wingAngle, centerX: '54%', centerY: '48%' })
            .scale({ x: this.wingScaleX, y: this.wingScaleY, centerX: '54%', centerY: '48%' })
        }
        .width(this.iconSize)
        .height(this.iconSize)
        .translate({ y: this.bodyOffsetY })
      }
      .width(this.iconSize)
      .height(this.iconSize)
      .borderRadius(this.radius)
      .clip(true)
      .backgroundColor('#000000')
      .onClick(() => this.onTap())
    } else if (this.flapping && launcherIconWingKind(this.iconId) === 'bubble_bird') {
      Stack({ alignContent: Alignment.Center }) {
        Image(launcherIconImage(this.iconId))
          .width(this.iconSize)
          .height(this.iconSize)
          .draggable(false)
          .rotate({ angle: this.bubbleRotate, centerX: '50%', centerY: '50%' })
          .scale({ x: this.bubbleScaleX, y: this.bubbleScaleY, centerX: '50%', centerY: '50%' })
          .translate({ y: this.bodyOffsetY })
      }
      .width(this.iconSize)
      .height(this.iconSize)
      .borderRadius(this.radius)
      .clip(true)
      .backgroundColor('#000000')
      .onClick(() => this.onTap())
    } else {
      Image(launcherIconImage(this.iconId))
        .width(this.iconSize)
        .height(this.iconSize)
        .borderRadius(this.radius)
        .clip(true)
        .draggable(false)
        .onClick(() => this.onTap())
    }
  }
}
