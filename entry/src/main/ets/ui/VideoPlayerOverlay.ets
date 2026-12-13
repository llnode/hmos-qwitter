import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { PC_DECOR_RIGHT_AVOID_VP } from '../core/DisplayLayoutPolicy';
import { PostData } from '../core/FeedModels';
import { XSessionEngine } from '../core/XSessionEngine';
import { accentForeground } from '../data/AppearancePreferences';
import { ui } from '../i18n/LanguageSettings';
import { NativeVideoEngine, VideoPlaybackState } from '../video/NativeVideoEngine';
import { VideoDeckController } from '../video/VideoDeckController';
import { interceptHiddenWebRequest } from '../web/HiddenWebFilter';
import { HttpVideoSource } from '../web/HttpVideoSource';
import { createMediaSaveTarget, deleteFailedSaveTarget, resolveSaveVideoSource, saveVideo } from '../web/MediaDownload';
import { imageAtSize } from '../web/XPage';

function formatClock(seconds: number): string {
  if (!Number.isFinite(seconds) || seconds < 0) return '0:00';
  const total = Math.floor(seconds);
  const m = Math.floor(total / 60);
  const s = (total % 60).toString().padStart(2, '0');
  return m.toString() + ':' + s;
}

const SPEEDS: number[] = [0.75, 1.0, 1.25, 1.5, 2.0];
const QUALITIES: string[] = ['auto', 'p1080', 'p720', 'p480', 'p360'];

function qualityButtonLabel(pref: string, locale: string = 'zh-Hans'): string {
  const clean = (pref || '').trim().toLowerCase();
  if (!clean || clean === 'auto') return ui('自动', locale);
  if (clean.startsWith('p')) return clean.slice(1) + 'p';
  return clean;
}

/**
 * Isolated scrub bar observing ONLY the active VideoPlaybackState.position/duration.
 * Uses HitTestMode.Default + onTouch scrubbing guard so child Button/Slider remain 100% responsive
 * while parent vertical PanGesture never aborts seeking mid-drag!
 */
@ComponentV2
struct VideoScrubBarV2 {
  @Param @Require state: VideoPlaybackState;
  @Param accentInk: string = '#1685C7';
  @Param onSeek: (seconds: number) => void = () => {};
  @Param onTogglePlay: () => void = () => {};
  @Param onScrubbingChange: (active: boolean) => void = () => {};
  @Local private dragging: boolean = false;
  @Local private dragSeconds: number = 0;

  private clampedValue(): number {
    const maxVal = Math.max(1, this.state.duration);
    const raw = this.dragging ? this.dragSeconds : this.state.position;
    if (!Number.isFinite(raw) || raw < 0) return 0;
    return Math.min(maxVal, raw);
  }

  build() {
    Row({ space: 10 }) {
      Button({ type: ButtonType.Circle }) {
        SymbolGlyph(this.state.playing ? $r('sys.symbol.pause_fill') : $r('sys.symbol.play_fill'))
          .fontSize(18)
          .fontColor([Color.White])
      }
      .width(40)
      .height(40)
      .backgroundColor('#55000000')
      .onClick(() => this.onTogglePlay())

      Text(formatClock(this.dragging ? this.dragSeconds : this.state.position))
        .fontSize(12)
        .fontColor('#E6FFFFFF')
        .width(38)

      Slider({
        value: this.clampedValue(),
        min: 0,
        max: Math.max(1, this.state.duration),
        step: 0.2
      })
      .layoutWeight(1)
      .enabled(this.state.duration > 0)
      .trackColor('#55FFFFFF')
      .selectedColor(this.accentInk)
      .blockColor(Color.White)
      .onChange((value: number, mode: SliderChangeMode) => {
        if (this.state.duration <= 0) return;
        if (mode === SliderChangeMode.Begin || mode === SliderChangeMode.Moving) {
          if (!this.dragging) this.onScrubbingChange(true);
          this.dragging = true;
          this.dragSeconds = value;
        } else {
          this.dragging = false;
          this.onScrubbingChange(false);
          this.onSeek(value);
        }
      })

      Text(formatClock(this.state.duration))
        .fontSize(12)
        .fontColor('#B3FFFFFF')
        .width(38)
        .textAlign(TextAlign.End)
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .hitTestBehavior(HitTestMode.Default)
    .onTouch((event: TouchEvent) => {
      if (event.type === TouchType.Down) {
        this.onScrubbingChange(true);
      } else if (event.type === TouchType.Cancel) {
        this.dragging = false;
        this.onScrubbingChange(false);
      } else if (event.type === TouchType.Up) {
        if (!this.dragging) {
          this.onScrubbingChange(false);
        }
      }
    })
  }
}

/**
 * Single reusable XComponent slot (Slot 0 or Slot 1) in the ping-pong Shorts deck.
 */
@ComponentV2
struct VideoDeckSlotView {
  @Param slotId: string = 'qyx-mpv-0';
  @Param @Require engine: NativeVideoEngine;
  @Param post: PostData | null = null;
  @Param isActive: boolean = false;
  @Param awaitingSources: boolean = false;
  @Param bottomInset: number = 0;
  @Param accentInk: string = '#1685C7';
  @Param showCaptionOnly: boolean = false;
  @Param zoomScale: number = 1;
  @Param zoomOffsetX: number = 0;
  @Param zoomOffsetY: number = 0;
  @Param onRetry: () => void = () => {};

  private readonly xController: XComponentController = new XComponentController();
  private boundSurfaceId: string = '';

  build() {
    Stack({ alignContent: Alignment.Center }) {
      // Transform only the video surface + poster cover so loading/error/caption overlays stay anchored.
      Stack({ alignContent: Alignment.Center }) {
        XComponent({
          id: this.slotId,
          type: XComponentType.SURFACE,
          controller: this.xController
        })
          .width('100%')
          .height('100%')
          .onLoad(() => {
            const surfaceId = this.xController.getXComponentSurfaceId();
            this.boundSurfaceId = surfaceId;
            const rect = this.xController.getXComponentSurfaceRect();
            // Pass raw surfaceWidth/surfaceHeight so attachSurface preserves real onSizeChange size if rect is 0.
            this.engine.attachSurface(surfaceId, rect.surfaceWidth || 0, rect.surfaceHeight || 0);
          })
          .onDestroy(() => {
            this.engine.detachSurface(this.boundSurfaceId);
            this.boundSurfaceId = '';
          })
          .onSizeChange((_old: SizeOptions, now: SizeOptions) => {
            const w = Number(now.width);
            const h = Number(now.height);
            if (w > 0 && h > 0) {
              const ui = this.getUIContext();
              this.engine.resizeSurface(ui.vp2px(w), ui.vp2px(h));
            }
          })

        // Poster cover shown until first frame renders
        if (!this.engine.state.started && this.post && this.post.videoPoster) {
          Image(imageAtSize(this.post.videoPoster, 'medium'))
            .width('100%')
            .height('100%')
            .objectFit(ImageFit.Contain)
            .draggable(false)
            .hitTestBehavior(HitTestMode.None)
        }
      }
      .width('100%')
      .height('100%')
      .scale({ x: this.isActive ? this.zoomScale : 1, y: this.isActive ? this.zoomScale : 1 })
      .translate({ x: this.isActive ? this.zoomOffsetX : 0, y: this.isActive ? this.zoomOffsetY : 0 })

      if (this.isActive && (this.awaitingSources || (this.engine.state.buffering && !this.engine.state.errorText))) {
        LoadingProgress()
          .width(42)
          .height(42)
          .color(Color.White)
          .hitTestBehavior(HitTestMode.None)
      }

      if (this.isActive && this.engine.state.errorText) {
        Column({ space: 10 }) {
          Text(this.engine.state.errorText).fontSize(14).fontColor(Color.White)
          Button('重试')
            .fontSize(13)
            .fontColor(accentForeground(this.accentInk))
            .backgroundColor(this.accentInk)
            .onClick(() => this.onRetry())
        }
        .padding(16)
        .borderRadius(12)
        .backgroundColor('#B0000000')
      }

      if (this.showCaptionOnly && this.post) {
        Column() {
          Blank()
          Column({ space: 4 }) {
            Text((this.post.name || '') + (this.post.handle ? '  @' + this.post.handle : ''))
              .fontSize(14).fontWeight(FontWeight.Bold).fontColor(Color.White).maxLines(1)
            if (this.post.body) {
              Text(this.post.body)
                .fontSize(13).fontColor('#E6FFFFFF').maxLines(2)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .padding({ left: 14, right: 14, top: 14, bottom: this.bottomInset + 64 })
          .linearGradient({ angle: 180, colors: [[Color.Transparent, 0], ['#B8000000', 1]] })
        }
        .width('100%')
        .height('100%')
        .hitTestBehavior(HitTestMode.None)
      }
    }
    .width('100%')
    .height('100%')
    .clip(true)
    .backgroundColor(Color.Black)
  }
}

@ComponentV2
struct VideoPosterCardV2 {
  @Param @Require post: PostData;
  @Param bottomInset: number = 0;

  build() {
    Stack({ alignContent: Alignment.Center }) {
      if (this.post.videoPoster) {
        Image(imageAtSize(this.post.videoPoster, 'medium'))
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Contain)
          .draggable(false)
      }
      Column() {
        Blank()
        Column({ space: 4 }) {
          Text((this.post.name || '') + (this.post.handle ? '  @' + this.post.handle : ''))
            .fontSize(14).fontWeight(FontWeight.Bold).fontColor(Color.White).maxLines(1)
          if (this.post.body) {
            Text(this.post.body)
              .fontSize(13).fontColor('#E6FFFFFF').maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .padding({ left: 14, right: 14, top: 14, bottom: this.bottomInset + 64 })
        .linearGradient({ angle: 180, colors: [[Color.Transparent, 0], ['#B8000000', 1]] })
      }
      .width('100%')
      .height('100%')
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Color.Black)
    .hitTestBehavior(HitTestMode.None)
  }
}

/**
 * Full-screen vertical swipeable video player backed by X ImmersiveMedia recommendations.
 */
@ComponentV2
export struct VideoPlayerOverlay {
  @Param @Require deck: VideoDeckController;
  @Param @Require feedSession: XSessionEngine;
  @Param topInset: number = 0;
  @Param bottomInset: number = 0;
  @Param leftInset: number = 0;
  @Param rightInset: number = 0;
  @Param pcBorderless: boolean = false;
  @Param bridgeActive: boolean = false;
  @Param accentInk: string = '#1685C7';
  @Param locale: string = 'zh-Hans';
  @Param onClose: () => void = () => {};
  @Param onOpenPost: (post: PostData) => void = () => {};
  @Param onOpenProfile: (handle: string) => void = () => {};
  @Param onReply: (post: PostData) => void = () => {};
  @Param onToast: (msg: string) => void = () => {};

  @Local private controlsVisible: boolean = true;
  @Local private viewportWidth: number = 0;
  @Local private viewportHeight: number = 0;
  @Local private dragOffset: number = 0;
  @Local private dragging: boolean = false;
  @Local private sliding: boolean = false;
  @Local private pinching: boolean = false;
  @Local private zoomScale: number = 1;
  @Local private zoomOffsetX: number = 0;
  @Local private zoomOffsetY: number = 0;
  @Local private statusHint: string = '';
  @Local private savingVideo: boolean = false;
  @Local private savePercent: number = 0;
  private scrubbing: boolean = false;
  private pendingAutoAdvance: boolean = false;
  private pendingAdvanceUntil: number = 0;
  private slideGeneration: number = 0;
  private statusHintTimer: number = -1;
  private alive: boolean = true;
  private zoomStartScale: number = 1;
  private zoomStartX: number = 0;
  private zoomStartY: number = 0;
  private pinchOriginX: number = 0;
  private pinchOriginY: number = 0;
  private panMode: 'none' | 'zoom' | 'switch' = 'none';
  private readonly panOptions: PanGestureOptions = new PanGestureOptions({
    fingers: 1,
    direction: PanDirection.Vertical,
    distance: 8
  });
  private readonly httpVideoSource: HttpVideoSource = new HttpVideoSource();

  @Monitor('deck.currentIndex')
  onCurrentVideoChanged(): void {
    this.resetZoom(false);
  }

  private setZoomTransform(scale: number, x: number, y: number): void {
    const clampedScale = Math.max(1, Math.min(4, Number.isFinite(scale) ? scale : 1));
    const vw = this.viewportWidth;
    const vh = this.viewportHeight;
    const rawRatio = this.deck.currentPost?.videoRatio || 0;
    const ratio = rawRatio > 0.2 && rawRatio < 5 ? rawRatio : 0;
    const fitW = (ratio > 0 && vw > 0 && vh > 0) ? Math.min(vw, vh * ratio) : vw;
    const fitH = (ratio > 0 && vw > 0 && vh > 0) ? Math.min(vh, vw / ratio) : vh;
    const limitX = vw > 0 ? Math.max(0, (fitW * clampedScale - vw) / 2) : 0;
    const limitY = vh > 0 ? Math.max(0, (fitH * clampedScale - vh) / 2) : 0;
    this.zoomScale = clampedScale;
    this.zoomOffsetX = clampedScale > 1.01 ? Math.max(-limitX, Math.min(limitX, Number.isFinite(x) ? x : 0)) : 0;
    this.zoomOffsetY = clampedScale > 1.01 ? Math.max(-limitY, Math.min(limitY, Number.isFinite(y) ? y : 0)) : 0;
    this.panOptions.setDirection(clampedScale > 1.04 ? PanDirection.All : PanDirection.Vertical);
  }

  private resetZoom(animated: boolean = true): void {
    this.panOptions.setDirection(PanDirection.Vertical);
    if (this.zoomScale === 1 && this.zoomOffsetX === 0 && this.zoomOffsetY === 0) return;
    if (!animated) {
      this.zoomScale = 1;
      this.zoomOffsetX = 0;
      this.zoomOffsetY = 0;
      return;
    }
    this.getUIContext().animateTo({ duration: 180, curve: Curve.EaseOut }, () => {
      this.zoomScale = 1;
      this.zoomOffsetX = 0;
      this.zoomOffsetY = 0;
    });
  }

  @Monitor('deck.totalCount')
  onDeckTotalChanged(): void {
    if (!this.pendingAutoAdvance) return;
    if (Date.now() > this.pendingAdvanceUntil) {
      this.pendingAutoAdvance = false;
      return;
    }
    const target = this.deck.currentIndex + 1;
    if (target < this.deck.totalCount && !this.dragging && !this.sliding && this.viewportHeight > 0) {
      this.pendingAutoAdvance = false;
      this.statusHint = '';
      this.animateToAdjacent(target, 1);
    }
  }

  aboutToDisappear(): void {
    // Invalidate any in-flight animateTo onFinish callbacks & cancel downloads on unmount.
    this.alive = false;
    this.httpVideoSource.close();
    this.slideGeneration++;
    this.pendingAutoAdvance = false;
    this.scrubbing = false;
    if (this.statusHintTimer >= 0) {
      clearTimeout(this.statusHintTimer);
      this.statusHintTimer = -1;
    }
  }

  private animateToAdjacent(target: number, dir: number): void {
    const h = this.viewportHeight;
    if (!h) return;
    const targetPostId = this.deck.postAt(target)?.id || '';
    this.deck.stageAdjacent(target);
    const gen = ++this.slideGeneration;
    this.sliding = true;
    this.getUIContext().animateTo({
      duration: 235,
      curve: Curve.EaseOut,
      onFinish: () => {
        if (gen !== this.slideGeneration) return;
        const resolvedIdx = targetPostId ? this.deck.indexOfPost(targetPostId) : target;
        const finalTarget = resolvedIdx >= 0 ? resolvedIdx : target;
        this.deck.commitSwitch(finalTarget);
        this.dragOffset = 0;
        this.sliding = false;
        this.dragging = false;
      }
    }, () => {
      this.dragOffset = dir > 0 ? -h : h;
    });
  }

  private showStatusHint(text: string): void {
    this.statusHint = text;
    if (this.statusHintTimer >= 0) clearTimeout(this.statusHintTimer);
    this.statusHintTimer = setTimeout(() => {
      this.statusHintTimer = -1;
      this.statusHint = '';
    }, 2000);
  }

  private speedMenuItems(): MenuElement[] {
    return SPEEDS.map((s: number): MenuElement => ({
      value: (this.deck.speed === s ? '✓ ' : '    ') + s.toString() + '×',
      action: () => this.deck.setSpeed(s)
    }));
  }

  private qualityMenuItems(): MenuElement[] {
    const cur = (this.deck.preferredResolution || 'auto').trim().toLowerCase() || 'auto';
    return QUALITIES.map((q: string): MenuElement => ({
      value: (cur === q ? '✓ ' : '    ') + qualityButtonLabel(q, this.locale),
      action: () => this.deck.setResolution(q)
    }));
  }

  private async handleSaveCurrentVideo(): Promise<void> {
    if (this.savingVideo) return;
    const post = this.deck.currentPost;
    const sources = post ? this.deck.resolveSourcesForPost(post) : [];
    const resolvedSource = resolveSaveVideoSource(sources);
    if (!post || !resolvedSource) {
      this.onToast(ui('视频源尚未就绪，请稍后再试', this.locale));
      return;
    }
    const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
    if (!ctx) return;
    this.savingVideo = true;
    this.savePercent = 0;
    let targetUri = '';
    let targetFile: fileIo.File | undefined = undefined;
    try {
      const name = 'Qwitter_' + (post.id || Date.now().toString());
      const target = await createMediaSaveTarget(ctx, name, '');
      targetUri = target.uri;
      targetFile = target.file;
      this.showStatusHint(ui('正在保存视频…', this.locale));
      await saveVideo(
        ctx,
        sources,
        this.httpVideoSource,
        name,
        () => this.alive,
        target,
        (fraction: number) => {
          this.savePercent = Math.round(Math.max(0, Math.min(1, fraction)) * 100);
        }
      );
      await fileIo.close(targetFile).catch(() => {});
      targetFile = undefined;
      if (this.alive) {
        this.onToast(ui('视频已保存到相册', this.locale));
      }
    } catch (_) {
      if (targetFile) {
        await fileIo.close(targetFile).catch(() => {});
        targetFile = undefined;
      }
      if (targetUri) {
        await deleteFailedSaveTarget(ctx, targetUri);
      }
      if (this.alive) {
        this.onToast(ui('保存视频失败，请重试', this.locale));
      }
    } finally {
      if (targetFile) {
        fileIo.close(targetFile).catch(() => {});
      }
      this.savingVideo = false;
      this.savePercent = 0;
    }
  }

  private slotPost(slot: number): PostData | null {
    if (slot === this.deck.activeSlot) return this.deck.currentPost;
    return this.deck.postAt(this.deck.standbyIndex);
  }

  private slotOffset(slot: number): number {
    if (slot === this.deck.activeSlot) {
      return this.dragOffset;
    }
    const h = this.viewportHeight > 0 ? this.viewportHeight : 4000;
    if (this.deck.standbyIndex === this.deck.currentIndex + 1) {
      return this.dragOffset + h;
    }
    if (this.deck.standbyIndex === this.deck.currentIndex - 1) {
      return this.dragOffset - h;
    }
    return h * 2;
  }

  private slotZIndex(slot: number): number {
    if (slot === this.deck.activeSlot) return 3;
    if (this.deck.standbyIndex === this.deck.currentIndex + 1 ||
        this.deck.standbyIndex === this.deck.currentIndex - 1) {
      return 2;
    }
    return 1;
  }

  private cycleSpeed(): void {
    const idx = SPEEDS.indexOf(this.deck.speed);
    this.deck.setSpeed(SPEEDS[(idx + 1) % SPEEDS.length]);
  }

  private cycleQuality(): void {
    const idx = QUALITIES.indexOf(this.deck.preferredResolution);
    this.deck.setResolution(QUALITIES[(idx + 1) % QUALITIES.length]);
  }

  private handleDragStart(): void {
    if (this.sliding || this.scrubbing || !this.viewportHeight) return;
    this.dragging = true;
  }

  private handleDragMove(offset: number): void {
    if (!this.dragging || this.sliding || this.scrubbing || !Number.isFinite(offset) || !this.viewportHeight) return;
    const dir = offset > 0 ? -1 : 1;
    const target = this.deck.currentIndex + dir;
    if (target >= 0 && target < this.deck.totalCount) {
      // Deadband of 24vp prevents mid-drag sign reversals from thrashing mpv loadfile on the standby slot.
      if (Math.abs(offset) >= 24) {
        this.deck.stageAdjacent(target);
      }
      this.dragOffset = Math.max(-this.viewportHeight, Math.min(this.viewportHeight, offset));
    } else {
      this.dragOffset = Math.sign(offset) * Math.min(72, Math.abs(offset) * 0.24);
    }
  }

  private handleDragEnd(offset: number, velocity: number): void {
    if (!this.dragging || this.sliding) return;
    const h = this.viewportHeight;
    if (!h) {
      this.dragging = false;
      this.dragOffset = 0;
      return;
    }
    const dir = offset > 0 ? -1 : 1;
    const target = this.deck.currentIndex + dir;
    const hasAdjacent = target >= 0 && target < this.deck.totalCount;
    const distance = Math.abs(offset);
    const flick = distance >= 22 && Math.abs(velocity) >= 700 && Math.sign(velocity) === Math.sign(offset);
    const commit = distance >= Math.min(140, Math.max(54, h * 0.20)) || flick;

    if (!hasAdjacent && dir < 0 && this.deck.currentIndex === 0 && (distance > 120 || flick)) {
      const gen = ++this.slideGeneration;
      this.sliding = true;
      this.getUIContext().animateTo({
        duration: 210,
        curve: Curve.EaseOut,
        onFinish: () => {
          if (gen !== this.slideGeneration) return;
          this.sliding = false;
          this.dragging = false;
          this.dragOffset = 0;
          this.onClose();
        }
      }, () => {
        this.dragOffset = h;
      });
      return;
    }

    if (commit && hasAdjacent) {
      this.pendingAutoAdvance = false;
      this.animateToAdjacent(target, dir);
      return;
    }

    if (commit && !hasAdjacent && dir > 0) {
      this.pendingAutoAdvance = true;
      this.pendingAdvanceUntil = Date.now() + 5000;
      this.deck.requestMoreRecommendations();
      this.showStatusHint('正在获取 X 推荐视频…');
    } else if (dir < 0) {
      this.pendingAutoAdvance = false;
    }

    const gen = ++this.slideGeneration;
    this.sliding = true;
    this.getUIContext().animateTo({
      duration: 200,
      curve: Curve.EaseOut,
      onFinish: () => {
        if (gen !== this.slideGeneration) return;
        this.sliding = false;
        this.dragging = false;
      }
    }, () => {
      this.dragOffset = 0;
    });
  }

  private chromeShown(): boolean {
    return this.controlsVisible && !this.dragging && !this.sliding && !this.pinching;
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      // Dedicated on-demand X ImmersiveMedia recommendation WebView (skipped in VPS Bridge mode; deferred until frame 0!).
      if (this.deck.initialUrl && this.deck.feedWebAllowed && !this.bridgeActive) {
        Web({ src: this.deck.initialUrl, controller: this.feedSession.controller })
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
          .runJavaScriptOnDocumentStart(this.feedSession.getDocumentStartScripts())
          .onInterceptRequest((event) => interceptHiddenWebRequest(event))
          .onControllerAttached(() => this.feedSession.onControllerAttached())
          .onPageBegin((e) => { if (e && e.url) this.feedSession.onPageBegin(e.url); })
          .onPageVisible((e) => { if (e && e.url) this.feedSession.onPageVisible(e.url); })
          .onProgressChange((e) => { if (e) this.feedSession.onProgressChange(e.newProgress); })
          .onPageEnd((e) => { if (e && e.url) this.feedSession.onPageEnd(e.url); })
          .onErrorReceive((e) => {
            if (e) {
              this.feedSession.onErrorReceive(
                e.error.getErrorInfo(),
                e.request.isMainFrame(),
                e.error.getErrorCode()
              );
            }
          })
          .onRenderExited(() => {
            if (this.deck.initialUrl) {
              this.feedSession.loadAbsoluteUrl(this.deck.initialUrl, true);
            }
          })
          .zIndex(0)
      }

      if (this.viewportHeight > 0 && this.deck.prevPost && this.deck.standbyIndex !== this.deck.currentIndex - 1) {
        VideoPosterCardV2({ post: this.deck.prevPost, bottomInset: this.bottomInset })
          .translate({ y: this.dragOffset - this.viewportHeight })
          .zIndex(1)
      }
      if (this.viewportHeight > 0 && this.deck.nextPost && this.deck.standbyIndex !== this.deck.currentIndex + 1) {
        VideoPosterCardV2({ post: this.deck.nextPost, bottomInset: this.bottomInset })
          .translate({ y: this.dragOffset + this.viewportHeight })
          .zIndex(1)
      }

      VideoDeckSlotView({
        slotId: 'qyx-mpv-0',
        engine: this.deck.engines[0],
        post: this.slotPost(0),
        isActive: this.deck.activeSlot === 0,
        awaitingSources: this.deck.activeSlot === 0 && this.deck.awaitingSources,
        bottomInset: this.bottomInset,
        accentInk: this.accentInk,
        showCaptionOnly: this.dragging || this.sliding || this.deck.activeSlot !== 0,
        zoomScale: this.zoomScale,
        zoomOffsetX: this.zoomOffsetX,
        zoomOffsetY: this.zoomOffsetY,
        onRetry: () => this.deck.retryCurrent()
      })
        .translate({ y: this.slotOffset(0) })
        .zIndex(this.slotZIndex(0))

      VideoDeckSlotView({
        slotId: 'qyx-mpv-1',
        engine: this.deck.engines[1],
        post: this.slotPost(1),
        isActive: this.deck.activeSlot === 1,
        awaitingSources: this.deck.activeSlot === 1 && this.deck.awaitingSources,
        bottomInset: this.bottomInset,
        accentInk: this.accentInk,
        showCaptionOnly: this.dragging || this.sliding || this.deck.activeSlot !== 1,
        zoomScale: this.zoomScale,
        zoomOffsetX: this.zoomOffsetX,
        zoomOffsetY: this.zoomOffsetY,
        onRetry: () => this.deck.retryCurrent()
      })
        .translate({ y: this.slotOffset(1) })
        .zIndex(this.slotZIndex(1))

      // Keep Floating Chrome mounted but strictly disabled & Visibility.Hidden when controls are hidden!
      Column() {
        Row({ space: 8 }) {
          Button({ type: ButtonType.Circle }) {
            SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(20).fontColor([Color.White])
          }
          .width(40).height(40).backgroundColor('#66000000')
          .accessibilityText(ui('返回', this.locale))
          .onClick(() => this.onClose())

          Blank()

          if (this.zoomScale > 1.04) {
            Button(this.zoomScale.toFixed(1) + '×')
              .fontSize(12).fontColor(Color.White).height(34)
              .padding({ left: 10, right: 10 }).backgroundColor('#88000000')
              .accessibilityText(ui('重置缩放', this.locale))
              .onClick(() => this.resetZoom(true))
          }

          if (this.deck.recommendationLabel) {
            Text(this.deck.recommendationLabel)
              .fontSize(12).fontColor('#E6FFFFFF')
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).flexShrink(1)
              .padding({ left: 8, right: 8, top: 4, bottom: 4 })
              .borderRadius(12).backgroundColor('#66000000')
          } else if (this.deck.totalCount > 1) {
            Text((this.deck.currentIndex + 1).toString() + ' / ' +
                this.deck.totalCount.toString() + (this.deck.recommendationsExhausted ? '' : '+'))
              .fontSize(12).fontColor('#CCFFFFFF')
              .maxLines(1).flexShrink(1)
              .padding({ left: 8, right: 8, top: 4, bottom: 4 })
              .borderRadius(12).backgroundColor('#66000000')
          } else if (this.deck.loadingRecommendations) {
            Text(ui('推荐加载中…', this.locale))
              .fontSize(11).fontColor('#CCFFFFFF')
              .maxLines(1).flexShrink(1)
              .padding({ left: 8, right: 8, top: 4, bottom: 4 })
              .borderRadius(12).backgroundColor('#66000000')
          }

          Button(this.deck.speed.toString() + '×')
            .fontSize(12).fontColor(Color.White).height(36)
            .padding({ left: 10, right: 10 }).backgroundColor('#66000000')
            .bindMenu(this.speedMenuItems())

          if (!this.deck.currentPost?.isGif) {
            Button(qualityButtonLabel(this.deck.preferredResolution, this.locale))
              .fontSize(12).fontColor(Color.White).height(36)
              .padding({ left: 10, right: 10 }).backgroundColor('#66000000')
              .bindMenu(this.qualityMenuItems())

            Button({ type: ButtonType.Circle }) {
              SymbolGlyph(this.deck.muted ? $r('sys.symbol.speaker_slash') : $r('sys.symbol.speaker_wave_2'))
                .fontSize(18).fontColor([Color.White])
            }
            .width(38).height(38).backgroundColor('#66000000')
            .accessibilityText(ui(this.deck.muted ? '取消静音' : '静音', this.locale))
            .onClick(() => this.deck.toggleMute())
          }

          if (this.savingVideo) {
            Row({ space: 4 }) {
              LoadingProgress().width(16).height(16).color(Color.White)
              if (this.savePercent > 0) {
                Text(this.savePercent.toString() + '%').fontSize(11).fontColor(Color.White)
              }
            }
            .height(38)
            .padding({ left: 8, right: 8 })
            .borderRadius(19)
            .backgroundColor('#66000000')
          } else {
            SaveButton({ icon: SaveIconStyle.LINES, buttonType: ButtonType.Circle })
              .width(38).height(38)
              .backgroundColor('#66000000')
              .iconColor(Color.White)
              .onClick((_event: ClickEvent, result: SaveButtonOnClickResult) => {
                if (result === SaveButtonOnClickResult.SUCCESS) {
                  this.handleSaveCurrentVideo();
                }
              })
          }
        }
        .width('100%')
        .padding({
          left: 14 + this.leftInset,
          right: 14 + this.rightInset + (this.pcBorderless ? PC_DECOR_RIGHT_AVOID_VP : 0),
          top: this.pcBorderless ? 8 : this.topInset + 10
        })

        Blank()

        Column({ space: 10 }) {
          if (this.deck.currentPost) {
            Row({ space: 10 }) {
              Column({ space: 4 }) {
                Text((this.deck.currentPost.name || '') + (this.deck.currentPost.handle ? '  @' + this.deck.currentPost.handle : ''))
                  .fontSize(14).fontWeight(FontWeight.Bold).fontColor(Color.White).maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .onClick(() => {
                    const h = this.deck.currentPost?.handle || '';
                    if (h) this.onOpenProfile(h);
                  })
                if (this.deck.currentPost.body) {
                  Text(this.deck.currentPost.body)
                    .fontSize(13).fontColor('#E6FFFFFF').maxLines(2)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .onClick(() => {
                      if (this.deck.currentPost && /^\d+$/.test(this.deck.currentPost.id || '')) {
                        const target = this.deck.currentPost;
                        this.onClose();
                        this.onOpenPost(target);
                      }
                    })
                }
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start)

              if (/^\d+$/.test(this.deck.currentPost.id || '')) {
                Button({ type: ButtonType.Circle }) {
                  Image($r('app.media.feed_reply')).width(18).height(18).fillColor(Color.White).draggable(false)
                }
                .width(40).height(40).backgroundColor('#66000000')
                .accessibilityText(ui('回复', this.locale))
                .onClick(() => {
                  if (this.deck.currentPost) {
                    this.onReply(this.deck.currentPost);
                  }
                })
              }
            }
            .width('100%')
            .alignItems(VerticalAlign.Bottom)
          }

          VideoScrubBarV2({
            state: this.deck.activeEngine().state,
            accentInk: this.accentInk,
            onSeek: (sec: number) => this.deck.activeEngine().seek(sec),
            onTogglePlay: () => this.deck.activeEngine().togglePlay(),
            onScrubbingChange: (active: boolean) => { this.scrubbing = active; }
          })
        }
        .width('100%')
        .padding({
          left: 14 + this.leftInset,
          right: 14 + this.rightInset,
          top: 14,
          bottom: this.bottomInset + 16
        })
        .linearGradient({ angle: 180, colors: [[Color.Transparent, 0], ['#CC000000', 1]] })
      }
      .width('100%')
      .height('100%')
      .visibility(this.chromeShown() ? Visibility.Visible : Visibility.Hidden)
      .enabled(this.chromeShown())
      .zIndex(5)

      if (this.statusHint) {
        Text(this.statusHint)
          .fontSize(13)
          .fontColor(Color.White)
          .padding({ left: 14, right: 14, top: 8, bottom: 8 })
          .borderRadius(18)
          .backgroundColor('#B3000000')
          .zIndex(6)
          .hitTestBehavior(HitTestMode.None)
      }
    }
    .width('100%')
    .height('100%')
    .clip(true)
    .backgroundColor(Color.Black)
    .onSizeChange((_old: SizeOptions, now: SizeOptions) => {
      const w = Number(now.width);
      const h = Number(now.height);
      let changed = false;
      if (w > 0 && w !== this.viewportWidth) {
        this.viewportWidth = w;
        changed = true;
      }
      if (h > 0 && h !== this.viewportHeight) {
        this.viewportHeight = h;
        changed = true;
      }
      if (changed && this.zoomScale > 1) {
        this.setZoomTransform(this.zoomScale, this.zoomOffsetX, this.zoomOffsetY);
      }
    })
    .gesture(
      GestureGroup(GestureMode.Exclusive,
        PinchGesture({ fingers: 2 })
          .onActionStart((event: GestureEvent) => {
            if (this.sliding || this.scrubbing || !this.viewportWidth || !this.viewportHeight) return;
            if (this.dragging) {
              this.dragging = false;
              this.dragOffset = 0;
            }
            this.panMode = 'none';
            this.pinching = true;
            this.zoomStartScale = this.zoomScale;
            this.zoomStartX = this.zoomOffsetX;
            this.zoomStartY = this.zoomOffsetY;
            this.pinchOriginX = event.pinchCenterX - this.viewportWidth / 2;
            this.pinchOriginY = event.pinchCenterY - this.viewportHeight / 2;
          })
          .onActionUpdate((event: GestureEvent) => {
            if (!this.pinching || !this.viewportWidth || !this.viewportHeight) return;
            const nextScale = Math.max(1, Math.min(4, this.zoomStartScale * event.scale));
            const factor = nextScale / Math.max(0.01, this.zoomStartScale);
            this.setZoomTransform(
              nextScale,
              event.pinchCenterX - this.viewportWidth / 2 - (this.pinchOriginX - this.zoomStartX) * factor,
              event.pinchCenterY - this.viewportHeight / 2 - (this.pinchOriginY - this.zoomStartY) * factor
            );
          })
          .onActionEnd(() => {
            this.pinching = false;
            if (this.zoomScale <= 1.04) {
              this.resetZoom(true);
            }
          })
          .onActionCancel(() => {
            this.pinching = false;
            if (this.zoomScale <= 1.04) {
              this.resetZoom(true);
            }
          }),
        PanGesture(this.panOptions)
          .onActionStart(() => {
            if (this.sliding || this.scrubbing || this.pinching) return;
            if (this.zoomScale > 1.04) {
              this.panMode = 'zoom';
              this.zoomStartX = this.zoomOffsetX;
              this.zoomStartY = this.zoomOffsetY;
            } else {
              this.panMode = 'switch';
              this.handleDragStart();
            }
          })
          .onActionUpdate((event: GestureEvent) => {
            if (this.panMode === 'zoom') {
              this.setZoomTransform(this.zoomScale, this.zoomStartX + event.offsetX, this.zoomStartY + event.offsetY);
            } else if (this.panMode === 'switch') {
              this.handleDragMove(event.offsetY);
            }
          })
          .onActionEnd((event: GestureEvent) => {
            const mode = this.panMode;
            this.panMode = 'none';
            if (mode === 'switch') {
              this.handleDragEnd(event.offsetY, event.velocityY);
            }
          })
          .onActionCancel(() => {
            const mode = this.panMode;
            this.panMode = 'none';
            if (mode === 'switch') {
              this.handleDragEnd(0, 0);
            }
          }),
        TapGesture({ count: 2 }).onAction(() => {
          if (this.zoomScale > 1.04) {
            this.resetZoom(true);
          } else {
            this.deck.activeEngine().togglePlay();
          }
        }),
        TapGesture({ count: 1 }).onAction(() => { this.controlsVisible = !this.controlsVisible; })
      )
    )
  }
}
