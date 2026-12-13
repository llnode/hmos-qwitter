import { LengthMetrics, SymbolGlyphModifier, uiMaterial } from '@kit.ArkUI';
import { PostMenuKind } from '../core/AppController';
import { DEFAULT_FEED_DENSITY, FeedDensity, feedDensityMetrics, FeedDensityMetrics } from '../core/FeedDensityPolicy';
import { PostData, QuotedData } from '../core/FeedModels';
import { PostReactiveState } from '../core/PostInteractionStore';
import { TextToken, tokenizePostBody } from '../core/TextTokenizer';
import { DEFAULT_TAB_MATERIAL, TAB_MATERIAL_STYLES } from '../data/AppearancePreferences';
import { ui } from '../i18n/LanguageSettings';
import { imageAtSize } from '../web/XPage';

const INK: Resource = $r('app.color.ink');
const MUTED: Resource = $r('app.color.muted');
const PAPER: Resource = $r('app.color.paper');
const SOFT: Resource = $r('app.color.soft');
const RULE: Resource = $r('app.color.rule');
const QUOTE_PAPER: Resource = $r('app.color.quote_paper');

let cachedMenuMaterialIdx: number = -1;
let cachedMenuMaterial: uiMaterial.ImmersiveMaterial | null = null;

/**
 * Shared HarmonyOS 6 native Liquid Glass material for anchored action popups/menus.
 * Follows the app's configured material thickness (minimum THIN so menu text stays crisp).
 */
export function liquidGlassMenuMaterial(): uiMaterial.ImmersiveMaterial {
  const rawIdx = AppStorage.get<number>('qyxTabMaterial');
  const prefIdx = typeof rawIdx === 'number' && Number.isFinite(rawIdx) ? rawIdx : DEFAULT_TAB_MATERIAL;
  const idx = Math.max(1, Math.min(prefIdx, TAB_MATERIAL_STYLES.length - 1));
  if (cachedMenuMaterial && cachedMenuMaterialIdx === idx) {
    return cachedMenuMaterial;
  }
  cachedMenuMaterialIdx = idx;
  cachedMenuMaterial = new uiMaterial.ImmersiveMaterial({
    style: TAB_MATERIAL_STYLES[idx],
    materialColor: Color.Transparent,
    interactive: true,
    applyShadow: true,
    lightEffect: { color: Color.White }
  });
  return cachedMenuMaterial;
}

@ComponentV2
export struct AvatarV2 {
  @Param src: string = '';
  @Param diameter: number = 40;
  @Local private fallbackTier: number = 0; // 0=src, 1=_200x200, 2=_normal

  @Monitor('src')
  onSrcChanged(): void {
    this.fallbackTier = 0;
  }

  private resolvedUrl(): string {
    if (!this.src) return '';
    if (this.fallbackTier === 0) return this.src;
    const suffix = this.fallbackTier === 1 ? '_200x200' : '_normal';
    const next = this.src.replace(/_(?:normal|bigger|mini|200x200|400x400)(?=\.[a-zA-Z]+(?:[?#]|$))/, suffix);
    return next !== this.src ? next : this.src;
  }

  build() {
    if (this.src) {
      Image(this.resolvedUrl())
        .width(this.diameter)
        .height(this.diameter)
        .borderRadius(this.diameter / 2)
        .objectFit(ImageFit.Cover)
        .backgroundColor(SOFT)
        .draggable(false)
        .onError(() => {
          if (this.fallbackTier < 2) this.fallbackTier++;
        })
    } else {
      Stack({ alignContent: Alignment.Center }) {
        Image($r('app.media.menu_profile'))
          .width(this.diameter * 0.52)
          .height(this.diameter * 0.52)
          .fillColor(MUTED)
          .opacity(0.65)
          .draggable(false)
      }
      .width(this.diameter)
      .height(this.diameter)
      .borderRadius(this.diameter / 2)
      .backgroundColor(SOFT)
    }
  }
}

/**
 * Zero-regex pre-tokenized rich text view.
 * Avoids CopyOptions.LocalDevice in feed cards so single taps (especially on quoted tweets)
 * are never stolen by ArkUI text-selection focus.
 */
@ComponentV2
export struct RichTextV2 {
  @Param contentKey: string = '';
  @Param tokens: TextToken[] = [];
  @Param fallbackText: string = '';
  @Param accentInk: string = '#1685C7';
  @Param fontSize: number = 15;
  @Param lineHeight: number = 22;
  @Param maxLines: number = 0;
  @Param selectable: boolean = false;
  @Param onLinkTap: (target: string) => void = () => {};

  private isPlainSingleText(): boolean {
    return this.tokens.length === 0 || (this.tokens.length === 1 && this.tokens[0].kind === 'text');
  }

  private plainText(): string {
    if (this.tokens.length === 1 && this.tokens[0].kind === 'text') {
      return this.tokens[0].label;
    }
    return this.fallbackText;
  }

  build() {
    if (this.isPlainSingleText()) {
      Text(this.plainText())
        .width('100%')
        .fontColor(INK)
        .fontSize(this.fontSize)
        .lineHeight(this.lineHeight)
        .maxLines(this.maxLines > 0 ? this.maxLines : 200)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .copyOption(this.selectable ? CopyOptions.LocalDevice : CopyOptions.None)
    } else {
      Text() {
        ForEach(this.tokens, (tok: TextToken, idx: number) => {
          if (tok.kind === 'text') {
            Span(tok.label)
              .fontColor(INK)
              .fontSize(this.fontSize)
          } else {
            Span(tok.label)
              .fontColor(this.accentInk)
              .fontSize(this.fontSize)
              .onClick(() => this.onLinkTap(tok.target))
          }
        }, (tok: TextToken, idx: number) =>
          this.contentKey + ':' + idx.toString() + ':' + tok.kind + ':' + tok.label + ':' + tok.target)
      }
      .width('100%')
      .lineHeight(this.lineHeight)
      .maxLines(this.maxLines > 0 ? this.maxLines : 200)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
      .copyOption(this.selectable ? CopyOptions.LocalDevice : CopyOptions.None)
    }
  }
}

@ComponentV2
export struct QuoteCardV2 {
  @Param @Require outerPost: PostData;
  @Param @Require quote: QuotedData;
  @Param accentInk: string = '#1685C7';
  @Param density: FeedDensity = DEFAULT_FEED_DENSITY;
  @Param onOpenQuote: (outer: PostData, quote: QuotedData) => void = () => {};
  @Param onOpenPhotos: (photos: string[], index: number) => void = () => {};
  @Param onOpenVideo: (post: PostData) => void = () => {};
  @Param onLinkTap: (target: string) => void = () => {};

  @Computed
  get m(): FeedDensityMetrics {
    return feedDensityMetrics(this.density);
  }

  private mediaAspectRatio(): number {
    const raw = this.quote.video ?
      this.quote.videoRatio :
      (this.quote.photoRatios.length > 0 ? this.quote.photoRatios[0] : 0);
    if (raw > 0.5 && raw < 2.4) return raw;
    return this.quote.video ? 1.77 : 1.5;
  }

  build() {
    Column({ space: this.m.quoteSpace }) {
      Row({ space: 6 }) {
        AvatarV2({ src: this.quote.avatar, diameter: this.density === 'compact' ? 18 : 20 })
        Text(this.quote.name || (this.quote.handle ? '@' + this.quote.handle : '引用推文'))
          .fontSize(13)
          .fontWeight(FontWeight.Bold)
          .fontColor(INK)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .flexShrink(1)
        if (this.quote.verified) {
          Image($r('app.media.menu_verified')).width(12).height(12).draggable(false).flexShrink(0)
        }
        if (this.quote.handle) {
          Text('@' + this.quote.handle)
            .fontSize(12)
            .fontColor(MUTED)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .flexShrink(1)
        }
        if (this.quote.time) {
          Text('· ' + this.quote.time).fontSize(12).fontColor(MUTED).flexShrink(0)
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (this.quote.body) {
        RichTextV2({
          contentKey: 'q:' + (this.quote.id || this.outerPost.id),
          tokens: this.quote.tokens,
          fallbackText: this.quote.body,
          accentInk: this.accentInk,
          fontSize: this.m.quoteBodySize,
          lineHeight: this.m.quoteBodyLineHeight,
          maxLines: 6,
          selectable: false,
          onLinkTap: (t: string) => this.onLinkTap(t)
        })
      }

      if (this.quote.articleTitle) {
        Text(this.quote.articleTitle)
          .fontSize(this.m.quoteBodySize)
          .fontWeight(FontWeight.Bold)
          .fontColor(INK)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }

      if (this.quote.video || this.quote.videoPoster || this.quote.photo) {
        Stack({ alignContent: Alignment.Center }) {
          Image(imageAtSize(this.quote.videoPoster || this.quote.photo, 'medium'))
            .width('100%')
            .height('100%')
            .objectFit(ImageFit.Cover)
            .draggable(false)
          if (this.quote.video) {
            Column() {
              SymbolGlyph($r('sys.symbol.play_fill')).fontSize(18).fontColor([Color.White])
            }
            .width(36).height(36).borderRadius(18).backgroundColor('#88000000')
            .justifyContent(FlexAlign.Center)
          }
          if (this.quote.isGif) {
            Text('GIF')
              .fontSize(10)
              .fontWeight(FontWeight.Bold)
              .fontColor(Color.White)
              .padding({ left: 5, right: 5, top: 2, bottom: 2 })
              .borderRadius(4)
              .backgroundColor('#B3000000')
              .position({ x: 8, y: '100%' })
              .translate({ y: -24 })
          }
        }
        .width('100%')
        .aspectRatio(this.mediaAspectRatio())
        .constraintSize({ maxHeight: this.m.quoteMediaMaxH })
        .borderRadius(8)
        .clip(true)
        .backgroundColor(SOFT)
        .onClick(() => {
          if (this.quote.video) {
            const focus = this.outerPost.toQuotedFocusPost();
            if (focus) {
              this.onOpenVideo(focus);
              return;
            }
          }
          if (!this.quote.video && (this.quote.photos.length > 0 || this.quote.photo)) {
            const list = this.quote.photos.length > 0 ? this.quote.photos : [this.quote.photo];
            this.onOpenPhotos(list, 0);
          } else {
            this.onOpenQuote(this.outerPost, this.quote);
          }
        })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(this.m.quotePad)
    .margin({ top: this.m.quoteTop })
    .borderRadius(10)
    .backgroundColor(QUOTE_PAPER)
    .border({ width: 1, color: RULE })
    // Issue 4 Fix: clean single-tap target without CopyOptions.LocalDevice conflict!
    .onClick(() => this.onOpenQuote(this.outerPost, this.quote))
  }
}

/**
 * Isolated V2 action bar observing ONLY one post's @ObservedV2 PostReactiveState.
 * Toggling like/repost/bookmark redraws ONLY this row, zero parent card or list invalidation.
 */
@ComponentV2
export struct PostActionBarV2 {
  @Param @Require state: PostReactiveState;
  @Param accentInk: string = '#1685C7';
  @Param locale: string = 'zh-Hans';
  @Param density: FeedDensity = DEFAULT_FEED_DENSITY;
  @Param onReply: () => void = () => {};
  @Param onRepost: () => void = () => {};
  @Param onLike: () => void = () => {};
  @Param onBookmark: () => void = () => {};
  @Param onShare: () => void = () => {};

  @Computed
  get m(): FeedDensityMetrics {
    return feedDensityMetrics(this.density);
  }

  build() {
    Row() {
      Row({ space: 4 }) {
        Image($r('app.media.feed_reply')).width(this.m.actionIcon).height(this.m.actionIcon).fillColor(MUTED).draggable(false)
        if (this.state.replies) {
          Text(this.state.replies).fontSize(this.m.actionFont).fontColor(MUTED).maxLines(1)
        }
      }
      .height(this.m.actionHeight).padding({ right: 10 }).alignItems(VerticalAlign.Center)
      .accessibilityText(ui('回复', this.locale))
      .onClick(() => this.onReply())

      Row({ space: 4 }) {
        Image($r('app.media.feed_repost')).width(this.m.actionIcon).height(this.m.actionIcon).draggable(false)
          .fillColor(this.state.reposted ? '#00BA7C' : MUTED)
        if (this.state.reposts) {
          Text(this.state.reposts).fontSize(this.m.actionFont)
            .fontColor(this.state.reposted ? '#00BA7C' : MUTED).maxLines(1)
        }
      }
      .height(this.m.actionHeight).padding({ left: 8, right: 10 }).alignItems(VerticalAlign.Center)
      .accessibilityText(ui('转帖', this.locale))
      .onClick(() => this.onRepost())

      Row({ space: 4 }) {
        Image(this.state.liked ? $r('app.media.feed_liked') : $r('app.media.feed_like'))
          .width(this.m.actionIcon).height(this.m.actionIcon).draggable(false)
          .fillColor(this.state.liked ? '#F91880' : MUTED)
        if (this.state.likes) {
          Text(this.state.likes).fontSize(this.m.actionFont)
            .fontColor(this.state.liked ? '#F91880' : MUTED).maxLines(1)
        }
      }
      .height(this.m.actionHeight).padding({ left: 8, right: 10 }).alignItems(VerticalAlign.Center)
      .accessibilityText(ui('喜欢', this.locale))
      .onClick(() => this.onLike())

      if (this.state.views) {
        Row({ space: 4 }) {
          Image($r('app.media.feed_views')).width(this.m.actionSmallIcon).height(this.m.actionSmallIcon).fillColor(MUTED).draggable(false)
          Text(this.state.views).fontSize(this.m.actionFont).fontColor(MUTED).maxLines(1)
        }
        .height(this.m.actionHeight).padding({ left: 6, right: 6 }).alignItems(VerticalAlign.Center)
      }

      Row() {
        Image($r('app.media.nav_bookmark')).width(this.m.actionSmallIcon).height(this.m.actionSmallIcon).draggable(false)
          .fillColor(this.state.bookmarked ? this.accentInk : MUTED)
      }
      .height(this.m.actionHeight).padding({ left: 8, right: 8 }).alignItems(VerticalAlign.Center)
      .accessibilityText(ui('书签', this.locale))
      .onClick(() => this.onBookmark())

      Row() {
        Image($r('app.media.feed_share')).width(this.m.actionSmallIcon).height(this.m.actionSmallIcon).fillColor(MUTED).draggable(false)
      }
      .height(this.m.actionHeight).padding({ left: 8 }).alignItems(VerticalAlign.Center)
      .accessibilityText(ui('分享', this.locale))
      .onClick(() => this.onShare())
    }
    .width('100%')
    .justifyContent(FlexAlign.SpaceBetween)
    .margin({ top: this.m.actionTop })
  }
}

/**
 * V2 feed & detail card (virtualized via LazyForEach; intentionally non-recycled across
 * heterogeneous card layouts so text, images, quotes, and tap targets can never bleed across posts).
 */
@ComponentV2
export struct PostCardV2 {
  @Param @Require post: PostData;
  @Param @Require reactiveState: PostReactiveState;
  @Param accentInk: string = '#1685C7';
  @Param imageQuality: string = 'medium';
  @Param locale: string = 'zh-Hans';
  @Param translationLanguage: string = '';
  @Param ownHandle: string = '';
  @Param isFocal: boolean = false;
  @Param compactMedia: boolean = false;
  @Param density: FeedDensity = DEFAULT_FEED_DENSITY;
  @Param onOpenPost: (post: PostData) => void = () => {};
  @Param onOpenQuote: (outer: PostData, quote: QuotedData) => void = () => {};
  @Param onOpenProfile: (handle: string) => void = () => {};
  @Param onOpenPhotos: (photos: string[], index: number) => void = () => {};
  @Param onOpenVideo: (post: PostData) => void = () => {};
  @Param onOpenArticle: (title: string, path: string) => void = () => {};
  @Param onLinkTap: (target: string) => void = () => {};
  @Param onReply: (post: PostData) => void = () => {};
  @Param onRepost: (post: PostData) => void = () => {};
  @Param onLike: (post: PostData) => void = () => {};
  @Param onBookmark: (post: PostData) => void = () => {};
  @Param onShare: (post: PostData) => void = () => {};
  @Param onMenuAction: (post: PostData, kind: PostMenuKind) => void = () => {};
  @Local private menuOpen: boolean = false;
  private cachedTranslationKey: string = '';
  private cachedTranslationTokens: TextToken[] = [];

  private metrics(): FeedDensityMetrics {
    return feedDensityMetrics(this.density);
  }

  private avatarDiameter(): number {
    return this.isFocal ? this.metrics().focalAvatar : this.metrics().avatar;
  }

  private cardTopPad(): number {
    const m = this.metrics();
    return this.post.connectedAbove ? m.padTopConnected : (this.post.context ? m.padTopContext : m.padTop);
  }

  private isOwnPost(): boolean {
    return !!this.ownHandle && !!this.post.handle &&
      this.ownHandle.toLowerCase() === this.post.handle.toLowerCase();
  }

  private confirmDestructiveAction(kind: PostMenuKind, title: string, message: string): void {
    try {
      this.getUIContext().showAlertDialog({
        title,
        message,
        autoCancel: true,
        primaryButton: {
          value: ui('取消', this.locale),
          action: () => {}
        },
        secondaryButton: {
          value: ui('确认', this.locale),
          fontColor: '#F4212E',
          action: () => this.onMenuAction(this.post, kind)
        }
      });
    } catch (_) {
      this.onMenuAction(this.post, kind);
    }
  }

  @Builder
  postActionMenu() {
    Menu() {
      MenuItemGroup() {
        MenuItem({
          symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.quote')).fontSize(18).fontColor([INK]),
          content: ui('引用帖子', this.locale)
        })
          .onClick(() => {
            this.menuOpen = false;
            this.onMenuAction(this.post, 'quote');
          })

        MenuItem({
          symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.link')).fontSize(18).fontColor([INK]),
          content: ui('复制链接', this.locale)
        })
          .onClick(() => {
            this.menuOpen = false;
            this.onShare(this.post);
          })

        if (this.effectiveTranslation()) {
          MenuItem({
            symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.translate')).fontSize(18).fontColor([this.accentInk]),
            content: this.reactiveState.showOriginal ? ui('查看译文', this.locale) : ui('查看原文', this.locale)
          })
            .onClick(() => {
              this.menuOpen = false;
              this.reactiveState.showOriginal = !this.reactiveState.showOriginal;
            })
        }
      }

      if (this.isOwnPost()) {
        MenuItemGroup() {
          MenuItem({
            symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.trash')).fontSize(18).fontColor(['#F4212E']),
            content: ui('删除帖子', this.locale)
          })
            .contentFontColor('#F4212E')
            .onClick(() => {
              this.menuOpen = false;
              setTimeout(() => {
                this.confirmDestructiveAction(
                  'delete',
                  ui('删除帖子', this.locale),
                  ui('删除后无法恢复，确定删除这条帖子吗？', this.locale)
                );
              }, 80);
            })
        }
      } else if (this.post.handle) {
        MenuItemGroup() {
          MenuItem({
            symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.person_badge_plus')).fontSize(18).fontColor([INK]),
            content: ui('关注', this.locale) + ' @' + this.post.handle
          })
            .onClick(() => {
              this.menuOpen = false;
              this.onMenuAction(this.post, 'follow');
            })

          MenuItem({
            symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.eye_slash')).fontSize(18).fontColor([INK]),
            content: ui('隐藏', this.locale) + ' @' + this.post.handle
          })
            .onClick(() => {
              this.menuOpen = false;
              this.onMenuAction(this.post, 'mute');
            })

          MenuItem({
            symbolStartIcon: new SymbolGlyphModifier($r('sys.symbol.nosign')).fontSize(18).fontColor(['#F4212E']),
            content: ui('屏蔽', this.locale) + ' @' + this.post.handle
          })
            .contentFontColor('#F4212E')
            .onClick(() => {
              this.menuOpen = false;
              setTimeout(() => {
                this.confirmDestructiveAction(
                  'block',
                  ui('屏蔽', this.locale) + ' @' + this.post.handle,
                  ui('屏蔽后将不再看到对方的内容，确定继续吗？', this.locale)
                );
              }, 80);
            })
        }
      }
    }
    .width(228)
    .radius(22)
    .font({ size: 15, weight: FontWeight.Medium })
    .fontColor(INK)
    .menuItemDivider({
      strokeWidth: LengthMetrics.vp(0.5),
      color: RULE,
      startMargin: LengthMetrics.vp(44),
      endMargin: LengthMetrics.vp(14)
    })
    .menuItemGroupDivider({
      strokeWidth: LengthMetrics.vp(1),
      color: RULE,
      startMargin: LengthMetrics.vp(12),
      endMargin: LengthMetrics.vp(12)
    })
  }

  private effectiveTranslation(): string {
    if (!this.translationLanguage) return '';
    const text = this.reactiveState.translation || this.post.translation;
    const lang = this.reactiveState.translationLanguage || this.post.translationLanguage;
    if (!text || text === this.post.body) return '';
    if (lang && lang.toLowerCase() !== this.translationLanguage.toLowerCase()) return '';
    return text;
  }

  private translationTokens(translated: string): TextToken[] {
    const key = this.post.id + ':' + translated;
    if (this.cachedTranslationKey !== key) {
      this.cachedTranslationKey = key;
      this.cachedTranslationTokens = tokenizePostBody(translated, this.post.bodyLinks);
    }
    return this.cachedTranslationTokens;
  }

  private feedPhotoUrl(src: string, isGrid: boolean = false): string {
    if (isGrid) {
      return imageAtSize(src, 'small');
    }
    const q = this.imageQuality === 'orig' ? 'large' : (this.imageQuality || 'medium');
    return imageAtSize(src, q);
  }

  private clampedSingleRatio(): number {
    if (this.post.photoRatios.length > 0 && this.post.photoRatios[0] > 0) {
      return Math.max(0.62, Math.min(2.2, this.post.photoRatios[0]));
    }
    return 1.35;
  }

  private singlePhotoMaxWidth(): number {
    if (!this.compactMedia) return 9999;
    return Math.max(240, Math.round(340 * this.clampedSingleRatio()));
  }

  private clampedVideoRatio(): number {
    return this.post.videoRatio > 0.45 && this.post.videoRatio < 2.5 ? this.post.videoRatio : 1.77;
  }

  private videoMaxWidth(): number {
    if (!this.compactMedia) return 9999;
    return Math.min(560, Math.max(220, Math.round(320 * this.clampedVideoRatio())));
  }

  @Builder
  mediaGallery() {
    if (this.post.photos.length === 1) {
      Image(this.feedPhotoUrl(this.post.photos[0], false))
        .width('100%')
        .aspectRatio(this.clampedSingleRatio())
        .constraintSize({
          maxHeight: this.compactMedia ? this.metrics().singlePhotoCompactMaxH : this.metrics().singlePhotoMaxH,
          maxWidth: this.singlePhotoMaxWidth()
        })
        .objectFit(ImageFit.Cover)
        .borderRadius(10)
        .backgroundColor(SOFT)
        .draggable(false)
        .margin({ top: this.metrics().mediaTop })
        .onClick(() => this.onOpenPhotos(this.post.photos, 0))
    } else if (this.post.photos.length === 2) {
      Row({ space: 4 }) {
        Image(this.feedPhotoUrl(this.post.photos[0], true))
          .layoutWeight(1)
          .height(this.compactMedia ? this.metrics().twoPhotoCompactH : this.metrics().twoPhotoH)
          .objectFit(ImageFit.Cover)
          .borderRadius({ topLeft: 10, bottomLeft: 10, topRight: 4, bottomRight: 4 })
          .backgroundColor(SOFT)
          .draggable(false)
          .onClick(() => this.onOpenPhotos(this.post.photos, 0))
        Image(this.feedPhotoUrl(this.post.photos[1], true))
          .layoutWeight(1)
          .height(this.compactMedia ? this.metrics().twoPhotoCompactH : this.metrics().twoPhotoH)
          .objectFit(ImageFit.Cover)
          .borderRadius({ topLeft: 4, bottomLeft: 4, topRight: 10, bottomRight: 10 })
          .backgroundColor(SOFT)
          .draggable(false)
          .onClick(() => this.onOpenPhotos(this.post.photos, 1))
      }
      .width('100%')
      .margin({ top: this.metrics().mediaTop })
    } else if (this.post.photos.length === 3) {
      Row({ space: 4 }) {
        Image(this.feedPhotoUrl(this.post.photos[0], true))
          .layoutWeight(1)
          .height(this.compactMedia ? this.metrics().threePhotoCompactTallH : this.metrics().threePhotoTallH)
          .objectFit(ImageFit.Cover)
          .borderRadius({ topLeft: 10, bottomLeft: 10, topRight: 4, bottomRight: 4 })
          .backgroundColor(SOFT)
          .draggable(false)
          .onClick(() => this.onOpenPhotos(this.post.photos, 0))
        Column({ space: 4 }) {
          Image(this.feedPhotoUrl(this.post.photos[1], true))
            .width('100%')
            .height(this.compactMedia ? this.metrics().threePhotoCompactHalfH : this.metrics().threePhotoHalfH)
            .objectFit(ImageFit.Cover)
            .borderRadius({ topLeft: 4, bottomLeft: 4, topRight: 10, bottomRight: 4 })
            .backgroundColor(SOFT)
            .draggable(false)
            .onClick(() => this.onOpenPhotos(this.post.photos, 1))
          Image(this.feedPhotoUrl(this.post.photos[2], true))
            .width('100%')
            .height(this.compactMedia ? this.metrics().threePhotoCompactHalfH : this.metrics().threePhotoHalfH)
            .objectFit(ImageFit.Cover)
            .borderRadius({ topLeft: 4, bottomLeft: 4, topRight: 4, bottomRight: 10 })
            .backgroundColor(SOFT)
            .draggable(false)
            .onClick(() => this.onOpenPhotos(this.post.photos, 2))
        }
        .layoutWeight(1)
      }
      .width('100%')
      .margin({ top: this.metrics().mediaTop })
    } else if (this.post.photos.length >= 4) {
      Column({ space: 4 }) {
        Row({ space: 4 }) {
          Image(this.feedPhotoUrl(this.post.photos[0], true))
            .layoutWeight(1)
            .height(this.compactMedia ? this.metrics().fourPhotoCompactH : this.metrics().fourPhotoH)
            .objectFit(ImageFit.Cover)
            .borderRadius({ topLeft: 10, topRight: 4, bottomLeft: 4, bottomRight: 4 })
            .backgroundColor(SOFT)
            .draggable(false)
            .onClick(() => this.onOpenPhotos(this.post.photos, 0))
          Image(this.feedPhotoUrl(this.post.photos[1], true))
            .layoutWeight(1)
            .height(this.compactMedia ? this.metrics().fourPhotoCompactH : this.metrics().fourPhotoH)
            .objectFit(ImageFit.Cover)
            .borderRadius({ topLeft: 4, topRight: 10, bottomLeft: 4, bottomRight: 4 })
            .backgroundColor(SOFT)
            .draggable(false)
            .onClick(() => this.onOpenPhotos(this.post.photos, 1))
        }
        .width('100%')

        Row({ space: 4 }) {
          Image(this.feedPhotoUrl(this.post.photos[2], true))
            .layoutWeight(1)
            .height(this.compactMedia ? this.metrics().fourPhotoCompactH : this.metrics().fourPhotoH)
            .objectFit(ImageFit.Cover)
            .borderRadius({ topLeft: 4, topRight: 4, bottomLeft: 10, bottomRight: 4 })
            .backgroundColor(SOFT)
            .draggable(false)
            .onClick(() => this.onOpenPhotos(this.post.photos, 2))
          Image(this.feedPhotoUrl(this.post.photos[3], true))
            .layoutWeight(1)
            .height(this.compactMedia ? this.metrics().fourPhotoCompactH : this.metrics().fourPhotoH)
            .objectFit(ImageFit.Cover)
            .borderRadius({ topLeft: 4, topRight: 4, bottomLeft: 4, bottomRight: 10 })
            .backgroundColor(SOFT)
            .draggable(false)
            .onClick(() => this.onOpenPhotos(this.post.photos, 3))
        }
        .width('100%')
      }
      .width('100%')
      .margin({ top: this.metrics().mediaTop })
    }
  }

  @Builder
  videoCard() {
    Stack({ alignContent: Alignment.Center }) {
      if (this.post.videoPoster) {
        Image(imageAtSize(this.post.videoPoster, 'medium'))
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Cover)
          .draggable(false)
      }
      Column() {
        SymbolGlyph($r('sys.symbol.play_fill'))
          .fontSize(24)
          .fontColor([Color.White])
      }
      .width(48)
      .height(48)
      .borderRadius(24)
      .backgroundColor('#99000000')
      .justifyContent(FlexAlign.Center)

      if (this.post.isGif || this.post.videoDuration) {
        Row() {
          Text(this.post.isGif ? 'GIF' : this.post.videoDuration)
            .fontSize(11)
            .fontWeight(FontWeight.Medium)
            .fontColor(Color.White)
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
            .borderRadius(4)
            .backgroundColor('#B3000000')
        }
        .position({ x: 8, y: '100%' })
        .translate({ y: -26 })
      }
    }
    .width(this.post.videoRatio > 0 && this.post.videoRatio < 0.85 ? (this.compactMedia ? '52%' : '72%') : '100%')
    .aspectRatio(this.clampedVideoRatio())
    .constraintSize({
      maxHeight: this.compactMedia ? this.metrics().videoCompactMaxH : this.metrics().videoMaxH,
      maxWidth: this.videoMaxWidth()
    })
    .borderRadius(10)
    .clip(true)
    .backgroundColor('#181B20')
    .margin({ top: this.metrics().mediaTop })
    .onClick(() => this.onOpenVideo(this.post))
  }

  @Builder
  articleCard() {
    Column({ space: 6 }) {
      if (this.post.articleCover) {
        Image(this.feedPhotoUrl(this.post.articleCover))
          .width('100%')
          .aspectRatio(1.85)
          .objectFit(ImageFit.Cover)
          .draggable(false)
      }
      Text(this.post.articleTitle || '阅读文章')
        .fontSize(15)
        .fontWeight(FontWeight.Bold)
        .fontColor(INK)
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .padding({ left: 10, right: 10, bottom: 10, top: this.post.articleCover ? 2 : 10 })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .borderRadius(10)
    .clip(true)
    .backgroundColor(QUOTE_PAPER)
    .border({ width: 1, color: RULE })
    .margin({ top: this.metrics().mediaTop })
    .onClick(() => this.onOpenArticle(this.post.articleTitle || '文章', this.post.articlePath))
  }

  @Builder
  threadConnectorsBg() {
    if (this.post.connectedAbove || this.post.connectedBelow) {
      Stack({ alignContent: Alignment.TopStart }) {
        if (this.post.connectedAbove) {
          Column()
            .width(2)
            .height(this.metrics().padTopConnected)
            .margin({ left: this.metrics().padH + Math.round(this.avatarDiameter() / 2) - 1, top: 0 })
            .backgroundColor(RULE)
        }
        if (this.post.connectedBelow) {
          Row() {
            Column()
              .width(2)
              .height('100%')
              .backgroundColor(RULE)
          }
          .width('100%')
          .height('100%')
          .padding({
            left: this.metrics().padH + Math.round(this.avatarDiameter() / 2) - 1,
            top: this.cardTopPad() + this.avatarDiameter() + 3
          })
          .alignItems(VerticalAlign.Top)
        }
      }
      .width('100%')
      .height('100%')
      .hitTestBehavior(HitTestMode.None)
    }
  }

  build() {
    Column() {
      if (this.post.context && !this.post.connectedAbove) {
        Row({ space: 6 }) {
          Image($r('app.media.feed_repost')).width(13).height(13).draggable(false).opacity(0.65)
          Text(this.post.context)
            .fontSize(12)
            .fontWeight(FontWeight.Medium)
            .fontColor(MUTED)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .width('100%')
        .padding({
          left: this.metrics().padH + Math.max(16, this.metrics().avatar - 18),
          right: this.metrics().padH,
          top: this.metrics().contextTop,
          bottom: this.metrics().contextBottom
        })
      }

      Row({ space: this.metrics().colGap }) {
        // Left avatar rail (fixed natural size — thread connector lines drawn via .background() so height never inflates!)
        Row() {
          AvatarV2({ src: this.post.avatar, diameter: this.avatarDiameter() })
        }
        .width(this.avatarDiameter())
        .margin({ top: this.cardTopPad() })
        .onClick(() => this.onOpenProfile(this.post.handle))

        // Right main content column
        Column({ space: this.metrics().contentSpace }) {
          Row({ space: 4 }) {
            Row({ space: 4 }) {
              Text(this.post.name || '@' + this.post.handle)
                .fontSize(this.isFocal ? this.metrics().focalNameSize : this.metrics().nameSize)
                .fontWeight(FontWeight.Bold)
                .fontColor(INK)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .flexShrink(1)
              if (this.post.verified) {
                Image($r('app.media.menu_verified')).width(14).height(14).draggable(false).flexShrink(0)
              }
              if (this.post.handle) {
                Text('@' + this.post.handle)
                  .fontSize(this.metrics().handleSize)
                  .fontColor(MUTED)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .flexShrink(1)
              }
              Blank()
              if (this.post.time) {
                Text(this.post.time).fontSize(this.metrics().timeSize).fontColor(MUTED).flexShrink(0)
              }
            }
            .layoutWeight(1)
            .alignItems(VerticalAlign.Center)
            .onClick(() => this.onOpenProfile(this.post.handle))

            Row() {
              SymbolGlyph($r('sys.symbol.dot_grid_1x2'))
                .fontSize(15)
                .fontColor([MUTED])
            }
            .width(32)
            .height(this.metrics().moreHeight)
            .justifyContent(FlexAlign.End)
            .alignItems(VerticalAlign.Center)
            .accessibilityText(ui('更多操作', this.locale))
            .onClick(() => { this.menuOpen = true; })
            .bindMenu(this.menuOpen, this.postActionMenu(), {
              placement: Placement.BottomRight,
              enableArrow: false,
              borderRadius: 22,
              hapticFeedbackMode: HapticFeedbackMode.ENABLED,
              systemMaterial: liquidGlassMenuMaterial(),
              onDisappear: () => { this.menuOpen = false; }
            })
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          if (this.post.replyToHandle && !this.post.connectedAbove && !this.isFocal) {
            Text(ui('回复', this.locale) + ' @' + this.post.replyToHandle)
              .fontSize(this.metrics().timeSize)
              .fontColor(MUTED)
              .maxLines(1)
          }

          if (this.post.body) {
            if (this.effectiveTranslation() && !this.reactiveState.showOriginal) {
              RichTextV2({
                contentKey: 'pt:' + this.post.id + ':' + this.post.rev.toString(),
                tokens: this.translationTokens(this.effectiveTranslation()),
                fallbackText: this.effectiveTranslation(),
                accentInk: this.accentInk,
                fontSize: this.isFocal ? this.metrics().focalBodySize : this.metrics().bodySize,
                lineHeight: this.isFocal ? this.metrics().focalBodyLineHeight : this.metrics().bodyLineHeight,
                selectable: this.isFocal,
                onLinkTap: (t: string) => this.onLinkTap(t)
              })
            } else {
              RichTextV2({
                contentKey: 'p:' + this.post.id + ':' + this.post.rev.toString(),
                tokens: this.post.tokens,
                fallbackText: this.post.body,
                accentInk: this.accentInk,
                fontSize: this.isFocal ? this.metrics().focalBodySize : this.metrics().bodySize,
                lineHeight: this.isFocal ? this.metrics().focalBodyLineHeight : this.metrics().bodyLineHeight,
                selectable: this.isFocal,
                onLinkTap: (t: string) => this.onLinkTap(t)
              })
            }

            if (this.effectiveTranslation() || (this.post.truncated && !this.isFocal)) {
              Row({ space: 10 }) {
                if (this.effectiveTranslation()) {
                  Row({ space: 3 }) {
                    SymbolGlyph($r('sys.symbol.translate'))
                      .fontSize(11)
                      .fontColor([this.reactiveState.showOriginal ? MUTED : this.accentInk])
                    Text(this.reactiveState.showOriginal ? ui('原文', this.locale) : ui('译文', this.locale))
                      .fontSize(11)
                      .fontWeight(FontWeight.Medium)
                      .fontColor(this.reactiveState.showOriginal ? MUTED : this.accentInk)
                  }
                  .padding({ left: 7, right: 8, top: 2.5, bottom: 2.5 })
                  .borderRadius(10)
                  .backgroundColor(SOFT)
                  .border({ width: 0.6, color: RULE })
                  .alignItems(VerticalAlign.Center)
                  .accessibilityText(this.reactiveState.showOriginal ? ui('切换为译文', this.locale) : ui('点击查看原文', this.locale))
                  .onClick(() => {
                    this.reactiveState.showOriginal = !this.reactiveState.showOriginal;
                  })
                }
                if (this.post.truncated && !this.isFocal) {
                  Text(ui('显示更多', this.locale))
                    .fontSize(this.metrics().bodySize - 1)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(this.accentInk)
                    .padding({ top: 2, bottom: 2 })
                    .onClick(() => this.onOpenPost(this.post))
                }
              }
              .alignItems(VerticalAlign.Center)
              .margin({ top: 2 })
            }
          }

          if (this.post.photos.length > 0) {
            this.mediaGallery()
          }
          if (this.post.video) {
            this.videoCard()
          }
          if (this.post.articlePath) {
            this.articleCard()
          }
          if (this.post.quotedPost) {
            QuoteCardV2({
              outerPost: this.post,
              quote: this.post.quotedPost!,
              accentInk: this.accentInk,
              density: this.density,
              onOpenQuote: (outer: PostData, quote: QuotedData) => this.onOpenQuote(outer, quote),
              onOpenPhotos: (photos: string[], idx: number) => this.onOpenPhotos(photos, idx),
              onOpenVideo: (p: PostData) => this.onOpenVideo(p),
              onLinkTap: (t: string) => this.onLinkTap(t)
            })
          } else if (this.post.quote) {
            Row({ space: 6 }) {
              Text(ui('查看引用帖子', this.locale))
                .fontSize(13)
                .fontColor(MUTED)
            }
            .width('100%')
            .padding({ left: 10, right: 10, top: this.metrics().quotePad, bottom: this.metrics().quotePad })
            .margin({ top: this.metrics().quoteTop })
            .borderRadius(10)
            .backgroundColor(QUOTE_PAPER)
            .border({ width: 1, color: RULE })
            .onClick(() => {
              if (!this.isFocal) this.onOpenPost(this.post);
            })
          }

          PostActionBarV2({
            state: this.reactiveState,
            accentInk: this.accentInk,
            locale: this.locale,
            density: this.density,
            onReply: () => this.onReply(this.post),
            onRepost: () => this.onRepost(this.post),
            onLike: () => this.onLike(this.post),
            onBookmark: () => this.onBookmark(this.post),
            onShare: () => this.onShare(this.post)
          })
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        .padding({
          top: this.cardTopPad(),
          bottom: this.post.connectedBelow ? this.metrics().padBottomConnected : this.metrics().padBottom
        })
      }
      .width('100%')
      .padding({ left: this.metrics().padH, right: this.metrics().padH })
      .alignItems(VerticalAlign.Top)
      .background((this.post.connectedAbove || this.post.connectedBelow) ? this.threadConnectorsBg() : undefined)
    }
    .width('100%')
    .backgroundColor(PAPER)
    .border({ width: { bottom: this.post.connectedBelow ? 0 : 0.7 }, color: RULE })
    .onClick(() => {
      if (!this.isFocal) this.onOpenPost(this.post);
    })
  }
}
