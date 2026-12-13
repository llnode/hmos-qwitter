import { DEFAULT_FEED_DENSITY, FeedDensity, feedDensityMetrics, FeedDensityMetrics } from '../core/FeedDensityPolicy';
import { PostData, QuotedData, ReplyTreeNode } from '../core/FeedModels';
import { PostReactiveState } from '../core/PostInteractionStore';
import { TextToken, tokenizePostBody } from '../core/TextTokenizer';
import { ui } from '../i18n/LanguageSettings';
import { imageAtSize } from '../web/XPage';
import { AvatarV2, QuoteCardV2, RichTextV2 } from './PostCardV2';

const INK: Resource = $r('app.color.ink');
const MUTED: Resource = $r('app.color.muted');
const PAPER: Resource = $r('app.color.paper');
const SOFT: Resource = $r('app.color.soft');
const RULE: Resource = $r('app.color.rule');

class FlattenedReply {
  post: PostData;
  depth: number;

  constructor(post: PostData, depth: number) {
    this.post = post;
    this.depth = depth;
  }
}

function flattenDescendants(nodes: ReplyTreeNode[], depth: number, out: FlattenedReply[]): void {
  for (let i = 0; i < nodes.length; i++) {
    const child = nodes[i];
    out.push(new FlattenedReply(child.post, depth));
    if (child.children.length > 0 && depth < 6) {
      flattenDescendants(child.children, depth + 1, out);
    }
  }
}

@ComponentV2
struct ReplyActionsMini {
  @Param @Require state: PostReactiveState;
  @Param locale: string = 'zh-Hans';
  @Param density: FeedDensity = DEFAULT_FEED_DENSITY;
  @Param onReply: () => void = () => {};
  @Param onLike: () => void = () => {};

  @Computed
  get m(): FeedDensityMetrics {
    return feedDensityMetrics(this.density);
  }

  build() {
    Row({ space: 14 }) {
      Row({ space: 4 }) {
        Image($r('app.media.feed_reply'))
          .width(this.m.actionSmallIcon)
          .height(this.m.actionSmallIcon)
          .fillColor(MUTED)
          .draggable(false)
        if (this.state.replies) {
          Text(this.state.replies).fontSize(this.m.actionFont).fontColor(MUTED)
        }
      }
      .height(this.m.replyActionHeight)
      .padding({ right: 6 })
      .alignItems(VerticalAlign.Center)
      .accessibilityText(ui('回复', this.locale))
      .onClick(() => this.onReply())

      Row({ space: 4 }) {
        Image(this.state.liked ? $r('app.media.feed_liked') : $r('app.media.feed_like'))
          .width(this.m.actionSmallIcon).height(this.m.actionSmallIcon).draggable(false)
          .fillColor(this.state.liked ? '#F91880' : MUTED)
        if (this.state.likes) {
          Text(this.state.likes).fontSize(this.m.actionFont)
            .fontColor(this.state.liked ? '#F91880' : MUTED)
        }
      }
      .height(this.m.replyActionHeight)
      .padding({ left: 6, right: 6 })
      .alignItems(VerticalAlign.Center)
      .accessibilityText(ui('喜欢', this.locale))
      .onClick(() => this.onLike())
    }
    .width('100%')
    .margin({ top: this.m.actionTop })
  }
}

@ComponentV2
struct ReplyItemV2 {
  @Param @Require post: PostData;
  @Param isChild: boolean = false;
  @Param indentLevel: number = 0;
  @Param hasLineBelow: boolean = false;
  @Param stateLookup: (post: PostData) => PostReactiveState = (p: PostData) => new PostReactiveState(p.id);
  @Param accentInk: string = '#1685C7';
  @Param locale: string = 'zh-Hans';
  @Param translationLanguage: string = '';
  @Param density: FeedDensity = DEFAULT_FEED_DENSITY;
  @Param onOpenProfile: (handle: string) => void = () => {};
  @Param onOpenPost: (post: PostData) => void = () => {};
  @Param onOpenQuote: (outer: PostData, quote: QuotedData) => void = () => {};
  @Param onOpenPhotos: (photos: string[], index: number) => void = () => {};
  @Param onOpenVideo: (post: PostData) => void = () => {};
  @Param onLinkTap: (target: string) => void = () => {};
  @Param onReply: (post: PostData) => void = () => {};
  @Param onLike: (post: PostData) => void = () => {};
  private cachedTranslationKey: string = '';
  private cachedTranslationTokens: TextToken[] = [];

  @Computed
  get m(): FeedDensityMetrics {
    return feedDensityMetrics(this.density);
  }

  private avatarSize(): number {
    return this.isChild ? this.m.replyChildAvatar : this.m.replyAvatar;
  }

  private effectiveTranslation(st: PostReactiveState): string {
    if (!this.translationLanguage) return '';
    const text = st.translation || this.post.translation;
    const lang = st.translationLanguage || this.post.translationLanguage;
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

  @Builder
  replyTranslationBadge() {
    if (this.effectiveTranslation(this.stateLookup(this.post))) {
      Row({ space: 3 }) {
        SymbolGlyph($r('sys.symbol.translate'))
          .fontSize(10.5)
          .fontColor([this.stateLookup(this.post).showOriginal ? MUTED : this.accentInk])
        Text(this.stateLookup(this.post).showOriginal ? ui('原文', this.locale) : ui('译文', this.locale))
          .fontSize(10.5)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.stateLookup(this.post).showOriginal ? MUTED : this.accentInk)
      }
      .padding({ left: 6, right: 7, top: 2, bottom: 2 })
      .margin({ top: 2 })
      .borderRadius(9)
      .backgroundColor(SOFT)
      .border({ width: 0.6, color: RULE })
      .alignItems(VerticalAlign.Center)
      .accessibilityText(this.stateLookup(this.post).showOriginal ? ui('切换为译文', this.locale) : ui('点击查看原文', this.locale))
      .onClick(() => {
        const st = this.stateLookup(this.post);
        st.showOriginal = !st.showOriginal;
      })
    }
  }

  @Builder
  threadLineBg() {
    if (this.hasLineBelow) {
      Row() {
        Column()
          .width(2)
          .height('100%')
          .backgroundColor(RULE)
      }
      .width('100%')
      .height('100%')
      .padding({
        left: this.indentLevel * this.m.replyIndentStep + this.avatarSize() / 2 - 1,
        top: this.avatarSize() + 4,
        bottom: 2
      })
      .alignItems(VerticalAlign.Top)
      .hitTestBehavior(HitTestMode.None)
    }
  }

  build() {
    Row({ space: this.m.colGap }) {
      Row() {
        AvatarV2({ src: this.post.avatar, diameter: this.avatarSize() })
      }
      .width(this.avatarSize())
      .onClick(() => this.onOpenProfile(this.post.handle))

      Column({ space: this.m.contentSpace }) {
        Row({ space: 4 }) {
          Text(this.post.name || '@' + this.post.handle)
            .fontSize(this.isChild ? Math.max(12, this.m.nameSize - 2) : Math.max(13, this.m.nameSize - 1))
            .fontWeight(FontWeight.Bold)
            .fontColor(INK)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .flexShrink(1)
          if (this.post.verified) {
            Image($r('app.media.menu_verified')).width(12).height(12).draggable(false).flexShrink(0)
          }
          if (this.post.handle) {
            Text('@' + this.post.handle)
              .fontSize(Math.max(11, this.m.handleSize - 1))
              .fontColor(MUTED)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .flexShrink(1)
          }
          Blank()
          if (this.post.time) {
            Text(this.post.time).fontSize(this.m.timeSize).fontColor(MUTED).flexShrink(0)
          }
        }
        .width('100%')
        .onClick(() => this.onOpenProfile(this.post.handle))

        if (this.post.body) {
          if (this.effectiveTranslation(this.stateLookup(this.post)) && !this.stateLookup(this.post).showOriginal) {
            RichTextV2({
              contentKey: 'rt:' + this.post.id + ':' + this.post.rev.toString(),
              tokens: this.translationTokens(this.effectiveTranslation(this.stateLookup(this.post))),
              fallbackText: this.effectiveTranslation(this.stateLookup(this.post)),
              accentInk: this.accentInk,
              fontSize: this.isChild ? this.m.bodySize - 1 : this.m.bodySize,
              lineHeight: this.isChild ? this.m.bodyLineHeight - 1 : this.m.bodyLineHeight,
              selectable: false,
              onLinkTap: (t: string) => this.onLinkTap(t)
            })
          } else {
            RichTextV2({
              contentKey: 'r:' + this.post.id + ':' + this.post.rev.toString(),
              tokens: this.post.tokens,
              fallbackText: this.post.body,
              accentInk: this.accentInk,
              fontSize: this.isChild ? this.m.bodySize - 1 : this.m.bodySize,
              lineHeight: this.isChild ? this.m.bodyLineHeight - 1 : this.m.bodyLineHeight,
              selectable: false,
              onLinkTap: (t: string) => this.onLinkTap(t)
            })
          }
          this.replyTranslationBadge()
        }

        if (this.post.photos.length > 0) {
          Row({ space: 4 }) {
            ForEach(this.post.photos.slice(0, 4), (src: string, idx: number) => {
              Image(imageAtSize(src, 'small'))
                .width(this.post.photos.length >= 4 ? this.m.replyPhotoQuadThumb : this.m.replyPhotoThumb)
                .height(this.post.photos.length >= 4 ? this.m.replyPhotoQuadThumb : this.m.replyPhotoThumb)
                .borderRadius(6)
                .objectFit(ImageFit.Cover)
                .backgroundColor(SOFT)
                .draggable(false)
                .onClick(() => this.onOpenPhotos(this.post.photos, idx))
            }, (src: string, idx: number) => this.post.id + ':' + idx.toString() + ':' + src)
          }.margin({ top: this.m.mediaTop })
        }

        if (this.post.video) {
          Stack({ alignContent: Alignment.Center }) {
            if (this.post.videoPoster) {
              Image(imageAtSize(this.post.videoPoster, 'small'))
                .width('100%').height('100%').objectFit(ImageFit.Cover).draggable(false)
            }
            SymbolGlyph($r('sys.symbol.play_fill')).fontSize(18).fontColor([Color.White])
          }
          .width(this.m.replyVideoW)
          .height(this.m.replyVideoH)
          .borderRadius(6)
          .clip(true)
          .backgroundColor('#181B20')
          .margin({ top: this.m.mediaTop })
          .onClick(() => this.onOpenVideo(this.post))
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
        }

        ReplyActionsMini({
          state: this.stateLookup(this.post),
          locale: this.locale,
          density: this.density,
          onReply: () => this.onReply(this.post),
          onLike: () => this.onLike(this.post)
        })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      .padding({ bottom: this.hasLineBelow ? this.m.replyLineBottom : this.m.replyLeafBottom })
    }
    .width('100%')
    .padding({ left: this.indentLevel * this.m.replyIndentStep })
    .alignItems(VerticalAlign.Top)
    .background(this.hasLineBelow ? this.threadLineBg() : undefined)
    .onClick(() => this.onOpenPost(this.post))
  }
}

/**
 * Virtualized V2 Comment Thread Row.
 * Flattens all nested sub-reply depths (depth 1..6) so deeply nested conversations remain visible.
 */
@ComponentV2
export struct ReplyThreadV2 {
  @Param @Require node: ReplyTreeNode;
  @Param stateLookup: (post: PostData) => PostReactiveState = (p: PostData) => new PostReactiveState(p.id);
  @Param accentInk: string = '#1685C7';
  @Param locale: string = 'zh-Hans';
  @Param translationLanguage: string = '';
  @Param density: FeedDensity = DEFAULT_FEED_DENSITY;
  @Param expanded: boolean = false;
  @Param onToggleExpanded: () => void = () => {};
  @Param onOpenProfile: (handle: string) => void = () => {};
  @Param onOpenPost: (post: PostData) => void = () => {};
  @Param onOpenQuote: (outer: PostData, quote: QuotedData) => void = () => {};
  @Param onOpenPhotos: (photos: string[], index: number) => void = () => {};
  @Param onOpenVideo: (post: PostData) => void = () => {};
  @Param onLinkTap: (target: string) => void = () => {};
  @Param onReply: (post: PostData) => void = () => {};
  @Param onLike: (post: PostData) => void = () => {};

  @Computed
  get m(): FeedDensityMetrics {
    return feedDensityMetrics(this.density);
  }

  @Computed
  get descendants(): FlattenedReply[] {
    const out: FlattenedReply[] = [];
    if (this.node.children.length > 0) {
      flattenDescendants(this.node.children, 1, out);
    }
    return out;
  }

  @Computed
  get visibleList(): FlattenedReply[] {
    const all = this.descendants;
    if (!all.length) return [];
    return this.expanded ? all : all.slice(0, 2);
  }

  build() {
    Column({ space: this.m.replyThreadSpace }) {
      ReplyItemV2({
        post: this.node.post,
        isChild: false,
        indentLevel: 0,
        hasLineBelow: this.node.children.length > 0,
        stateLookup: this.stateLookup,
        accentInk: this.accentInk,
        locale: this.locale,
        translationLanguage: this.translationLanguage,
        density: this.density,
        onOpenProfile: this.onOpenProfile,
        onOpenPost: this.onOpenPost,
        onOpenQuote: this.onOpenQuote,
        onOpenPhotos: this.onOpenPhotos,
        onOpenVideo: this.onOpenVideo,
        onLinkTap: this.onLinkTap,
        onReply: this.onReply,
        onLike: this.onLike
      })

      if (this.visibleList.length > 0) {
        Column({ space: this.m.replyChildSpace }) {
          ForEach(this.visibleList, (item: FlattenedReply, idx: number) => {
            ReplyItemV2({
              post: item.post,
              isChild: true,
              indentLevel: Math.min(item.depth - 1, 2),
              hasLineBelow: idx + 1 < this.visibleList.length,
              stateLookup: this.stateLookup,
              accentInk: this.accentInk,
              locale: this.locale,
              translationLanguage: this.translationLanguage,
              density: this.density,
              onOpenProfile: this.onOpenProfile,
              onOpenPost: this.onOpenPost,
              onOpenQuote: this.onOpenQuote,
              onOpenPhotos: this.onOpenPhotos,
              onOpenVideo: this.onOpenVideo,
              onLinkTap: this.onLinkTap,
              onReply: this.onReply,
              onLike: this.onLike
            })
          }, (item: FlattenedReply, idx: number) =>
            this.node.post.id + ':' + item.post.id + ':' + item.post.rev.toString() + ':' +
              (idx + 1 < this.visibleList.length ? '1' : '0'))

          if (this.descendants.length > 2) {
            Text(this.expanded ?
              ui('收起回复', this.locale) :
              ui('展开其余 {0} 条回复', this.locale, (this.descendants.length - 2).toString()))
              .fontSize(this.m.handleSize)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.accentInk)
              .padding({
                left: this.m.replyChildAvatar + this.m.colGap,
                top: this.m.replyExpandPadV,
                bottom: this.m.replyExpandPadV
              })
              .onClick(() => { this.onToggleExpanded(); })
          }
        }
        .width('100%')
        .padding({ left: this.m.replyChildIndent })
      }
    }
    .width('100%')
    .padding({ left: this.m.padH, right: this.m.padH, top: this.m.padTop, bottom: this.m.padBottom })
    .backgroundColor(PAPER)
    .border({ width: { bottom: 0.7 }, color: RULE })
  }
}
