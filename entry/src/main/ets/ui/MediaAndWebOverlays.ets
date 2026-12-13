import { common } from '@kit.AbilityKit';
import { webview } from '@kit.ArkWeb';
import { PC_DECOR_RIGHT_AVOID_VP } from '../core/DisplayLayoutPolicy';
import { accentForeground, DEFAULT_ACCENT } from '../data/AppearancePreferences';
import { ui, xLanguage } from '../i18n/LanguageSettings';
import { isSaveablePhotoUrl, savePhotoDirect } from '../web/MediaDownload';
import { BLANK, configureXWeb, imageAtSize, X_CONNECTIVITY, X_HIDE_SITE_TABS, X_ORIGIN } from '../web/XPage';

const LOGIN_DOC_START_SCRIPTS: ScriptItem[] = [
  { script: X_CONNECTIVITY, scriptRules: [X_ORIGIN, 'https://www.x.com'] }
];
const BROWSE_DOC_START_SCRIPTS: ScriptItem[] = [
  { script: X_CONNECTIVITY, scriptRules: [X_ORIGIN, 'https://www.x.com'] },
  { script: X_HIDE_SITE_TABS, scriptRules: [X_ORIGIN, 'https://www.x.com'] }
];

const INK: Resource = $r('app.color.ink');
const MUTED: Resource = $r('app.color.muted');
const PAPER: Resource = $r('app.color.paper');
const RULE: Resource = $r('app.color.rule');

class PhotoListDataSource implements IDataSource {
  private items: string[] = [];
  private listeners: DataChangeListener[] = [];

  setItems(next: string[]): void {
    this.items = next.slice();
    for (let i = 0; i < this.listeners.length; i++) {
      this.listeners[i].onDataReloaded();
    }
  }

  totalCount(): number {
    return this.items.length;
  }

  getData(index: number): string {
    return this.items[index] || '';
  }

  registerDataChangeListener(listener: DataChangeListener): void {
    if (!this.listeners.includes(listener)) {
      this.listeners.push(listener);
    }
  }

  unregisterDataChangeListener(listener: DataChangeListener): void {
    const idx = this.listeners.indexOf(listener);
    if (idx >= 0) this.listeners.splice(idx, 1);
  }
}

function initialTierForQuality(quality: string): number {
  if (quality === 'small' || quality === 'medium') return 2;
  if (quality === 'large') return 1;
  return 0;
}

/**
 * Pure @ComponentV2 zoomable photo tile.
 * - Respects user imageQuality preference with automatic fallback chain: orig -> large -> medium -> raw URL
 * - Double-tap & pinch zoom + zoomed pan; notifies parent Swiper to disable paging while zoomed
 * - Vertical drag dismisses cleanly when at 1x (with onActionCancel reset); single tap dismisses
 */
@ComponentV2
struct ZoomablePhotoV2 {
  @Param @Require rawSrc: string;
  @Param imageQuality: string = 'orig';
  @Param locale: string = 'zh-Hans';
  @Param onDismiss: () => void = () => {};
  @Param onZoomChange: (zoomed: boolean) => void = () => {};
  @Local private tier: number = 0; // 0=orig, 1=large, 2=medium, 3=raw
  @Local private loaded: boolean = false;
  @Local private failed: boolean = false;
  @Local private retrySeq: number = 0;
  @Local private zoomScale: number = 1;
  @Local private offsetX: number = 0;
  @Local private offsetY: number = 0;
  @Local private dismissDragY: number = 0;
  private viewportWidth: number = 0;
  private viewportHeight: number = 0;
  private imageRatio: number = 0;
  private startScale: number = 1;
  private startX: number = 0;
  private startY: number = 0;
  private pinchX: number = 0;
  private pinchY: number = 0;
  private lastZoomedReported: boolean = false;
  private readonly panOptions: PanGestureOptions = new PanGestureOptions({ fingers: 1, direction: PanDirection.Vertical });

  aboutToAppear(): void {
    this.tier = initialTierForQuality(this.imageQuality);
  }

  @Monitor('rawSrc', 'imageQuality')
  onSrcChange(): void {
    this.tier = initialTierForQuality(this.imageQuality);
    this.loaded = false;
    this.failed = false;
    this.imageRatio = 0;
    this.zoomScale = 1;
    this.offsetX = 0;
    this.offsetY = 0;
    this.dismissDragY = 0;
    this.panOptions.setDirection(PanDirection.Vertical);
    if (this.lastZoomedReported) {
      this.lastZoomedReported = false;
      this.onZoomChange(false);
    }
  }

  private urlForTier(t: number): string {
    if (!this.rawSrc) return '';
    if (t === 0) return imageAtSize(this.rawSrc, 'orig');
    if (t === 1) return imageAtSize(this.rawSrc, 'large');
    if (t === 2) return imageAtSize(this.rawSrc, 'medium');
    return this.rawSrc;
  }

  private resolvedUrl(): string {
    const base = this.urlForTier(this.tier);
    if (!base || this.retrySeq === 0) return base;
    return base + (base.includes('?') ? '&' : '?') + '_r=' + this.retrySeq.toString();
  }

  private advanceFallbackTier(): void {
    const prevUrl = this.urlForTier(this.tier);
    let next = this.tier + 1;
    while (next <= 3 && this.urlForTier(next) === prevUrl) {
      next++;
    }
    if (next <= 3) {
      this.tier = next;
    } else {
      this.loaded = true;
      this.failed = true;
    }
  }

  private setTransform(scale: number, x: number, y: number): void {
    const clampedScale = Math.max(1, Math.min(4, scale));
    const fitWidth = this.imageRatio > 0 ?
      Math.min(this.viewportWidth, this.viewportHeight * this.imageRatio) : this.viewportWidth;
    const fitHeight = this.imageRatio > 0 ?
      Math.min(this.viewportHeight, this.viewportWidth / this.imageRatio) : this.viewportHeight;
    const limitX = Math.max(0, (fitWidth * clampedScale - this.viewportWidth) / 2);
    const limitY = Math.max(0, (fitHeight * clampedScale - this.viewportHeight) / 2);
    this.zoomScale = clampedScale;
    this.offsetX = Math.max(-limitX, Math.min(limitX, x));
    this.offsetY = Math.max(-limitY, Math.min(limitY, y));
    const zoomedNow = clampedScale > 1.05;
    if (zoomedNow !== this.lastZoomedReported) {
      this.lastZoomedReported = zoomedNow;
      this.panOptions.setDirection(zoomedNow ? PanDirection.All : PanDirection.Vertical);
      this.onZoomChange(zoomedNow);
    }
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      // Instant cached medium preview while higher resolution ('orig'/'large') downloads
      if (!this.loaded && this.rawSrc && this.tier < 2) {
        Image(imageAtSize(this.rawSrc, 'medium'))
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Contain)
          .draggable(false)
          .scale({ x: this.zoomScale, y: this.zoomScale })
          .translate({ x: this.offsetX, y: this.offsetY + this.dismissDragY })
      }

      Image(this.resolvedUrl())
        .width('100%')
        .height('100%')
        .objectFit(ImageFit.Contain)
        .draggable(false)
        .scale({ x: this.zoomScale, y: this.zoomScale })
        .translate({ x: this.offsetX, y: this.offsetY + this.dismissDragY })
        .onComplete((event) => {
          if (event && event.width > 0 && event.height > 0) {
            this.imageRatio = event.width / event.height;
            this.setTransform(this.zoomScale, this.offsetX, this.offsetY);
          }
          // Only dismiss cached medium preview once full decode is complete (loadingStatus === 1), preventing black flash!
          if (!event || event.loadingStatus === 1) {
            this.loaded = true;
            this.failed = false;
          }
        })
        .onError(() => {
          this.advanceFallbackTier();
        })

      if (!this.loaded) {
        LoadingProgress()
          .width(28)
          .height(28)
          .color('#CCFFFFFF')
      }

      if (this.failed) {
        Column({ space: 10 }) {
          Text(ui('图片加载失败', this.locale)).fontSize(14).fontColor(Color.White)
          Button(ui('重试', this.locale))
            .fontSize(13)
            .fontColor(Color.White)
            .backgroundColor('#66FFFFFF')
            .onClick(() => {
              this.failed = false;
              this.loaded = false;
              this.tier = initialTierForQuality(this.imageQuality);
              this.retrySeq++;
            })
        }
        .padding(16)
        .borderRadius(12)
        .backgroundColor('#B0000000')
      }
    }
    .width('100%')
    .height('100%')
    .clip(true)
    .onSizeChange((_old: SizeOptions, size: SizeOptions) => {
      this.viewportWidth = Number(size.width) || 0;
      this.viewportHeight = Number(size.height) || 0;
      this.setTransform(this.zoomScale, this.offsetX, this.offsetY);
    })
    .gesture(
      GestureGroup(GestureMode.Exclusive,
        TapGesture({ count: 2 }).onAction(() => {
          this.getUIContext().animateTo({ duration: 180, curve: Curve.EaseOut }, () => {
            this.setTransform(this.zoomScale > 1.05 ? 1 : 2.2, 0, 0);
          });
        }),
        PinchGesture({ fingers: 2 })
          .onActionStart((event: GestureEvent) => {
            this.startScale = this.zoomScale;
            this.startX = this.offsetX;
            this.startY = this.offsetY;
            this.pinchX = event.pinchCenterX - this.viewportWidth / 2;
            this.pinchY = event.pinchCenterY - this.viewportHeight / 2;
          })
          .onActionUpdate((event: GestureEvent) => {
            const nextScale = Math.max(1, Math.min(4, this.startScale * event.scale));
            const factor = nextScale / this.startScale;
            this.setTransform(nextScale,
              event.pinchCenterX - this.viewportWidth / 2 - (this.pinchX - this.startX) * factor,
              event.pinchCenterY - this.viewportHeight / 2 - (this.pinchY - this.startY) * factor);
          }),
        // Vertical-only swipe when unzoomed -> NEVER fights Swiper's horizontal paging; PanGestureOptions updates dynamically when zoomed!
        PanGesture(this.panOptions)
          .onActionStart(() => {
            this.startX = this.offsetX;
            this.startY = this.offsetY;
            this.dismissDragY = 0;
          })
          .onActionUpdate((event: GestureEvent) => {
            if (this.zoomScale > 1.05) {
              this.setTransform(this.zoomScale, this.startX + event.offsetX, this.startY + event.offsetY);
            } else {
              this.dismissDragY = event.offsetY;
            }
          })
          .onActionEnd((event: GestureEvent) => {
            if (this.zoomScale > 1.05) return;
            if (Math.abs(this.dismissDragY) >= 95 || Math.abs(event.velocityY) >= 900) {
              this.dismissDragY = 0;
              this.onDismiss();
            } else {
              this.getUIContext().animateTo({ duration: 160, curve: Curve.EaseOut }, () => {
                this.dismissDragY = 0;
              });
            }
          })
          .onActionCancel(() => {
            this.dismissDragY = 0;
          }),
        TapGesture({ count: 1 }).onAction(() => {
          if (this.zoomScale <= 1.05) {
            this.onDismiss();
          }
        })
      )
    )
  }
}

@ComponentV2
export struct PhotoViewerOverlay {
  @Param photos: string[] = [];
  @Param initialIndex: number = 0;
  @Param imageQuality: string = 'orig';
  @Param topInset: number = 0;
  @Param leftInset: number = 0;
  @Param rightInset: number = 0;
  @Param pcBorderless: boolean = false;
  @Param locale: string = 'zh-Hans';
  @Param onClose: () => void = () => {};
  @Param onToast: (msg: string) => void = () => {};
  @Local private current: number = 0;
  @Local private currentZoomed: boolean = false;
  @Local private savingPhoto: boolean = false;
  private readonly swiperController: SwiperController = new SwiperController();
  private readonly dataSource: PhotoListDataSource = new PhotoListDataSource();

  aboutToAppear(): void {
    this.dataSource.setItems(this.photos);
    this.current = Math.max(0, Math.min(this.initialIndex, Math.max(0, this.photos.length - 1)));
    this.currentZoomed = false;
  }

  @Monitor('photos', 'initialIndex')
  onPhotosChanged(): void {
    this.dataSource.setItems(this.photos);
    this.current = Math.max(0, Math.min(this.initialIndex, Math.max(0, this.photos.length - 1)));
    this.currentZoomed = false;
  }

  private async handleSaveCurrentPhoto(): Promise<void> {
    if (this.savingPhoto) return;
    const src = this.photos[this.current] || '';
    if (!src || !isSaveablePhotoUrl(src)) {
      this.onToast(ui('该图片暂不支持保存', this.locale));
      return;
    }
    const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
    if (!ctx) return;
    this.savingPhoto = true;
    try {
      const name = 'Qwitter_' + Date.now().toString();
      await savePhotoDirect(ctx, src, name);
      this.onToast(ui('图片已保存到相册', this.locale));
    } catch (_) {
      this.onToast(ui('保存图片失败，请重试', this.locale));
    } finally {
      this.savingPhoto = false;
    }
  }

  build() {
    Stack({ alignContent: Alignment.Top }) {
      Swiper(this.swiperController) {
        LazyForEach(this.dataSource, (src: string, idx: number) => {
          ZoomablePhotoV2({
            rawSrc: src,
            imageQuality: this.imageQuality,
            locale: this.locale,
            onDismiss: () => this.onClose(),
            onZoomChange: (zoomed: boolean) => {
              if (idx === this.current) {
                this.currentZoomed = zoomed;
              }
            }
          })
        }, (src: string, idx: number) => idx.toString() + ':' + src)
      }
      .index(this.current)
      .cachedCount(1)
      .disableSwipe(this.currentZoomed)
      .loop(false)
      .indicator(false)
      .width('100%')
      .height('100%')
      .onChange((idx: number) => {
        this.current = idx;
        this.currentZoomed = false;
      })

      Row({ space: 10 }) {
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.xmark')).fontSize(18).fontColor([Color.White])
        }
        .width(40).height(40).backgroundColor('#66000000')
        .accessibilityText(ui('关闭', this.locale))
        .onClick(() => this.onClose())

        Blank()

        if (this.photos.length > 1) {
          Text((this.current + 1).toString() + ' / ' + this.photos.length.toString())
            .fontSize(13).fontColor(Color.White)
            .padding({ left: 10, right: 10, top: 4, bottom: 4 })
            .borderRadius(12).backgroundColor('#66000000')
        }

        if (this.savingPhoto) {
          Stack({ alignContent: Alignment.Center }) {
            LoadingProgress().width(18).height(18).color(Color.White)
          }
          .width(40).height(40).borderRadius(20).backgroundColor('#66000000')
        } else {
          SaveButton({ icon: SaveIconStyle.LINES, buttonType: ButtonType.Circle })
            .width(40).height(40)
            .backgroundColor('#66000000')
            .iconColor(Color.White)
            .onClick((_event: ClickEvent, result: SaveButtonOnClickResult) => {
              if (result === SaveButtonOnClickResult.SUCCESS) {
                this.handleSaveCurrentPhoto();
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
      .hitTestBehavior(HitTestMode.Transparent)
      .zIndex(5)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Color.Black)
  }
}

/**
 * On-demand foreground Web sheet (Login, Articles, External links, Optional Compose fallback).
 * Supports SPA /home login completion detection, URL updates while mounted, and clean background pause.
 */
@ComponentV2
export struct WebSheetOverlay {
  @Param title: string = '';
  @Param url: string = '';
  @Param isLogin: boolean = false;
  @Param foreground: boolean = true;
  @Param accent: string = DEFAULT_ACCENT;
  @Param topInset: number = 0;
  @Param bottomInset: number = 0;
  @Param leftInset: number = 0;
  @Param rightInset: number = 0;
  @Param pcBorderless: boolean = false;
  @Param keyboardInset: number = 0;
  @Param locale: string = 'zh-Hans';
  @Param onClose: (completed: boolean) => void = () => {};
  @Local private progress: number = 0;
  @Local private loading: boolean = true;
  @Local private errorText: string = '';
  @Local private canGoBack: boolean = false;
  private attached: boolean = false;
  private loginCompleted: boolean = false;
  private sawLoginStep: boolean = false;
  private readonly controller: webview.WebviewController = new webview.WebviewController();

  @Monitor('foreground')
  onForegroundChange(): void {
    if (!this.attached) return;
    try {
      if (this.foreground) {
        this.controller.onActive();
      } else {
        this.controller.pauseAllMedia();
        this.controller.onInactive();
      }
    } catch (_) {}
  }

  @Monitor('url')
  onUrlChanged(): void {
    this.loginCompleted = false;
    this.sawLoginStep = false;
    if (!this.attached || !this.url) return;
    try {
      this.errorText = '';
      this.loading = true;
      this.controller.loadUrl(this.url, [
        { headerKey: 'Accept-Language', headerValue: xLanguage(this.locale) }
      ]);
    } catch (_) {}
  }

  aboutToDisappear(): void {
    this.attached = false;
    try {
      this.controller.pauseAllMedia();
      this.controller.onInactive();
      this.controller.loadUrl(BLANK);
      webview.WebCookieManager.saveCookieAsync().catch(() => {});
    } catch (_) {}
  }

  private refreshNavState(): void {
    try {
      this.canGoBack = this.controller.accessBackward();
    } catch (_) {
      this.canGoBack = false;
    }
  }

  private checkLoginCompleted(currentUrl: string): void {
    if (!this.isLogin || this.loginCompleted || !currentUrl) return;
    const isHome = /^https:\/\/(?:www\.)?x\.com\/home(?:\/|\?|$)/i.test(currentUrl);
    if (!isHome) {
      if (/^https:\/\/(?:www\.)?x\.com\/(?:i\/flow\/login|i\/jf\/onboarding|login|account\/switch|i\/flow\/)/i.test(currentUrl)) {
        this.sawLoginStep = true;
      }
      return;
    }
    if (!this.sawLoginStep) return;
    this.loginCompleted = true;
    webview.WebCookieManager.saveCookieAsync().catch(() => {});
    this.onClose(true);
  }

  build() {
    Column() {
      Row({ space: 6 }) {
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.xmark')).fontSize(18).fontColor([INK])
        }
        .width(40).height(40).backgroundColor(Color.Transparent)
        .accessibilityText(ui('关闭', this.locale))
        .onClick(() => this.onClose(false))

        if (this.canGoBack) {
          Button({ type: ButtonType.Circle }) {
            SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(19).fontColor([INK])
          }
          .width(40).height(40).backgroundColor(Color.Transparent)
          .accessibilityText(ui('返回', this.locale))
          .onClick(() => {
            try {
              if (this.controller.accessBackward()) this.controller.backward();
            } catch (_) {}
          })
        }

        Text(this.title || 'X')
          .fontSize(16)
          .fontWeight(FontWeight.Bold)
          .fontColor(INK)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)

        if (this.isLogin) {
          Button(ui('完成', this.locale))
            .fontSize(13)
            .height(34)
            .fontColor(accentForeground(this.accent))
            .backgroundColor(this.accent)
            .onClick(() => {
              webview.WebCookieManager.saveCookieAsync().catch(() => {});
              this.onClose(true);
            })
        }
      }
      .width('100%')
      .padding({
        left: 10 + this.leftInset,
        right: 14 + this.rightInset + (this.pcBorderless ? PC_DECOR_RIGHT_AVOID_VP : 0),
        top: this.pcBorderless ? 8 : this.topInset + 6,
        bottom: this.pcBorderless ? 8 : 6
      })
      .backgroundColor(PAPER)
      .border({ width: { bottom: 0.7 }, color: RULE })
      .alignItems(VerticalAlign.Center)

      if (this.loading && this.progress > 0 && this.progress < 100) {
        Progress({ value: this.progress, total: 100, type: ProgressType.Linear })
          .width('100%')
          .height(2)
          .color(this.accent)
          .backgroundColor(Color.Transparent)
      }

      Stack({ alignContent: Alignment.Center }) {
        Web({ src: this.url || X_ORIGIN, controller: this.controller })
          .width('100%')
          .height('100%')
          .javaScriptAccess(true)
          .domStorageAccess(true)
          .databaseAccess(true)
          .fileAccess(false)
          .mixedMode(MixedMode.None)
          .darkMode(WebDarkMode.Auto)
          .forceDarkAccess(true)
          .multiWindowAccess(this.isLogin)
          .allowWindowOpenMethod(this.isLogin)
          .runJavaScriptOnDocumentStart(this.isLogin ? LOGIN_DOC_START_SCRIPTS : BROWSE_DOC_START_SCRIPTS)
          .onControllerAttached(() => {
            this.attached = true;
            configureXWeb(this.controller, false, this.isLogin);
            try {
              this.controller.loadUrl(this.url || X_ORIGIN, [
                { headerKey: 'Accept-Language', headerValue: xLanguage(this.locale) }
              ]);
            } catch (_) {}
            if (!this.foreground) {
              try {
                this.controller.pauseAllMedia();
                this.controller.onInactive();
              } catch (_) {}
            }
          })
          .onWindowNew((event) => {
            try {
              event.handler.setWebController(null);
              if (event.targetUrl && /^https?:\/\//i.test(event.targetUrl)) {
                this.controller.loadUrl(event.targetUrl);
              }
            } catch (_) {}
          })
          .onRefreshAccessedHistory((event) => {
            this.refreshNavState();
            if (event && event.url) {
              this.checkLoginCompleted(event.url);
            }
          })
          .onProgressChange((event) => {
            if (event) {
              this.progress = event.newProgress;
              this.loading = event.newProgress < 100;
            }
          })
          .onPageBegin(() => {
            this.loading = true;
            this.errorText = '';
          })
          .onPageEnd((event) => {
            this.loading = false;
            this.refreshNavState();
            webview.WebCookieManager.saveCookieAsync().catch(() => {});
            if (event && event.url) {
              this.checkLoginCompleted(event.url);
            }
          })
          .onErrorReceive((event) => {
            if (event && event.request.isMainFrame() && event.error.getErrorCode() !== -3) {
              this.loading = false;
              this.errorText = ui('网页加载失败，请检查网络后重试', this.locale);
            }
          })
          .onRenderExited(() => {
            if (this.attached) {
              try { this.controller.loadUrl(this.url || X_ORIGIN); } catch (_) {}
            }
          })

        if (this.errorText) {
          Column({ space: 12 }) {
            Text(this.errorText).fontSize(14).fontColor(MUTED).textAlign(TextAlign.Center)
            Button(ui('重试', this.locale))
              .fontSize(13)
              .fontColor(accentForeground(this.accent))
              .backgroundColor(this.accent)
              .onClick(() => {
                this.errorText = '';
                this.loading = true;
                try {
                  const curUrl = this.controller.getUrl();
                  if (!curUrl || curUrl === BLANK) {
                    this.controller.loadUrl(this.url || X_ORIGIN);
                  } else {
                    this.controller.refresh();
                  }
                } catch (_) {
                  try { this.controller.loadUrl(this.url || X_ORIGIN); } catch (_e) {}
                }
              })
          }
          .width('100%')
          .height('100%')
          .justifyContent(FlexAlign.Center)
          .alignItems(HorizontalAlign.Center)
          .backgroundColor(PAPER)
          .padding(24)
        }
      }
      .width('100%')
      .layoutWeight(1)
    }
    .width('100%')
    .height('100%')
    .padding({ bottom: Math.max(this.bottomInset, this.keyboardInset) })
    .backgroundColor(PAPER)
  }
}
