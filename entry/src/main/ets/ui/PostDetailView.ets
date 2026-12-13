import { AppController, PostMenuKind } from '../core/AppController';
import { feedDensityMetrics } from '../core/FeedDensityPolicy';
import { PostData, QuotedData, ReplyTreeNode } from '../core/FeedModels';
import { accentForeground } from '../data/AppearancePreferences';
import { ui } from '../i18n/LanguageSettings';
import { PostCardV2 } from './PostCardV2';
import { ReplyThreadV2 } from './ReplyThreadV2';

const INK: Resource = $r('app.color.ink');
const MUTED: Resource = $r('app.color.muted');
const PAPER: Resource = $r('app.color.paper');
const SOFT: Resource = $r('app.color.soft');
const RULE: Resource = $r('app.color.rule');

/**
 * Post detail & strictly deduplicated comment tree view.
 */
@ComponentV2
export struct PostDetailView {
  @Param @Require ctrl: AppController;
  private readonly listScroller: Scroller = new Scroller();

  @Computed
  get detailFocalId(): string {
    return this.ctrl.detail.focalId;
  }

  @Monitor('detailFocalId')
  onFocalChanged(): void {
    try {
      this.listScroller.scrollToIndex(0, false);
    } catch (_) {}
  }

  build() {
    Column() {
      // Sticky top navigation bar
      Row({ space: 12 }) {
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(20).fontColor([INK])
        }
        .width(40)
        .height(40)
        .backgroundColor(Color.Transparent)
        .accessibilityText(ui('返回', this.ctrl.theme.locale))
        .onClick(() => this.ctrl.closeDetail())

        Text(ui('帖子', this.ctrl.theme.locale))
          .fontSize(17)
          .fontWeight(FontWeight.Bold)
          .fontColor(INK)

        Blank()

        if (this.ctrl.detail.focal) {
          Button({ type: ButtonType.Circle }) {
            Image($r('app.media.feed_share')).width(18).height(18).fillColor(INK).draggable(false)
          }
          .width(40)
          .height(40)
          .backgroundColor(Color.Transparent)
          .accessibilityText(ui('复制链接', this.ctrl.theme.locale))
          .onClick(() => {
            if (this.ctrl.detail.focal) this.ctrl.copyPostLink(this.ctrl.detail.focal);
          })
        }
      }
      .width('100%')
      .padding({
        left: 10,
        right: 12 + this.ctrl.theme.pcRightAvoid(true),
        top: this.ctrl.theme.pcBorderless ? 8 : this.ctrl.theme.statusInset + 4,
        bottom: this.ctrl.theme.pcBorderless ? 8 : 6
      })
      .backgroundColor(PAPER)
      .border({ width: { bottom: 0.7 }, color: RULE })
      .alignItems(VerticalAlign.Center)

      // Virtualized detail + comments List with native pull-to-refresh
      Refresh({ refreshing: this.ctrl.detail.refreshing!! }) {
        List({ scroller: this.listScroller }) {
          // Ancestor tweets above focal post (if this post is a reply in a thread)
          ForEach(this.ctrl.detail.ancestors, (ancestor: PostData) => {
            ListItem() {
              PostCardV2({
                post: ancestor,
                reactiveState: this.ctrl.stateForPost(ancestor),
                accentInk: this.ctrl.theme.accentInk,
                imageQuality: this.ctrl.theme.imageQuality,
                locale: this.ctrl.theme.locale,
                translationLanguage: this.ctrl.theme.translationLanguage,
                ownHandle: this.ctrl.sessionState.ownHandle,
                compactMedia: this.ctrl.theme.usesSideRail(),
                density: this.ctrl.theme.feedDensity,
                onOpenPost: (p: PostData) => this.ctrl.openPost(p),
                onOpenQuote: (outer: PostData, quote: QuotedData) => this.ctrl.openQuotedPost(outer, quote),
                onOpenProfile: (handle: string) => this.ctrl.openProfile(handle),
                onOpenPhotos: (photos: string[], idx: number) => this.ctrl.openPhotos(photos, idx),
                onOpenVideo: (p: PostData) => this.ctrl.openVideo(p, [p]),
                onOpenArticle: (title: string, path: string) => this.ctrl.openWebSheet(title, path),
                onLinkTap: (target: string) => this.ctrl.openBodyLink(target),
                onReply: (p: PostData) => this.ctrl.openCompose(p),
                onRepost: (p: PostData) => this.ctrl.toggleRepost(p),
                onLike: (p: PostData) => this.ctrl.toggleLike(p),
                onBookmark: (p: PostData) => this.ctrl.toggleBookmark(p),
                onShare: (p: PostData) => this.ctrl.copyPostLink(p),
                onMenuAction: (p: PostData, kind: PostMenuKind) => this.ctrl.runPostMenuAction(p, kind)
              })
            }
          }, (ancestor: PostData) => 'anc:' + ancestor.id + ':' + ancestor.rev.toString())

          // Focal post
          if (this.ctrl.detail.focal) {
            ListItem() {
              PostCardV2({
                post: this.ctrl.detail.focal!,
                reactiveState: this.ctrl.stateForPost(this.ctrl.detail.focal!),
                accentInk: this.ctrl.theme.accentInk,
                imageQuality: this.ctrl.theme.imageQuality,
                locale: this.ctrl.theme.locale,
                translationLanguage: this.ctrl.theme.translationLanguage,
                ownHandle: this.ctrl.sessionState.ownHandle,
                isFocal: true,
                compactMedia: this.ctrl.theme.usesSideRail(),
                density: this.ctrl.theme.feedDensity,
                onOpenPost: () => {},
                onOpenQuote: (outer: PostData, quote: QuotedData) => this.ctrl.openQuotedPost(outer, quote),
                onOpenProfile: (handle: string) => this.ctrl.openProfile(handle),
                onOpenPhotos: (photos: string[], idx: number) => this.ctrl.openPhotos(photos, idx),
                onOpenVideo: (p: PostData) => this.ctrl.openVideo(p, [p]),
                onOpenArticle: (title: string, path: string) => this.ctrl.openWebSheet(title, path),
                onLinkTap: (target: string) => this.ctrl.openBodyLink(target),
                onReply: (p: PostData) => this.ctrl.openCompose(p),
                onRepost: (p: PostData) => this.ctrl.toggleRepost(p),
                onLike: (p: PostData) => this.ctrl.toggleLike(p),
                onBookmark: (p: PostData) => this.ctrl.toggleBookmark(p),
                onShare: (p: PostData) => this.ctrl.copyPostLink(p),
                onMenuAction: (p: PostData, kind: PostMenuKind) => this.ctrl.runPostMenuAction(p, kind)
              })
            }
          }

          // Section divider between focal post and comments
          ListItem() {
            Row({ space: 8 }) {
              Text(ui('回复', this.ctrl.theme.locale)).fontSize(13).fontWeight(FontWeight.Medium).fontColor(MUTED)
              if (this.ctrl.detail.replyCount > 0) {
                Text(this.ctrl.detail.replyCount.toString()).fontSize(12).fontColor(MUTED)
              }
              Blank()
              if (this.ctrl.detail.loading) {
                LoadingProgress().width(16).height(16).color(this.ctrl.theme.accentInk)
              }
            }
            .width('100%')
            .padding({
              left: feedDensityMetrics(this.ctrl.theme.feedDensity).padH,
              right: feedDensityMetrics(this.ctrl.theme.feedDensity).padH,
              top: feedDensityMetrics(this.ctrl.theme.feedDensity).padTop,
              bottom: Math.max(4, feedDensityMetrics(this.ctrl.theme.feedDensity).padTop - 2)
            })
            .backgroundColor(SOFT)
          }

          // Virtualized, strictly deduplicated comment tree (versioned key ensures paginated sub-replies render while DetailState preserves expand state!)
          LazyForEach(this.ctrl.detail.repliesSource, (node: ReplyTreeNode) => {
            ListItem() {
              ReplyThreadV2({
                node: node,
                stateLookup: (p: PostData) => this.ctrl.stateForPost(p),
                accentInk: this.ctrl.theme.accentInk,
                locale: this.ctrl.theme.locale,
                translationLanguage: this.ctrl.theme.translationLanguage,
                density: this.ctrl.theme.feedDensity,
                expanded: this.ctrl.detail.isReplyExpanded(node.post.id),
                onToggleExpanded: () => this.ctrl.detail.toggleReplyExpanded(node.post.id),
                onOpenProfile: (handle: string) => this.ctrl.openProfile(handle),
                onOpenPost: (p: PostData) => this.ctrl.openPost(p),
                onOpenQuote: (outer: PostData, quote: QuotedData) => this.ctrl.openQuotedPost(outer, quote),
                onOpenPhotos: (photos: string[], idx: number) => this.ctrl.openPhotos(photos, idx),
                onOpenVideo: (p: PostData) => this.ctrl.openVideo(p, [p]),
                onLinkTap: (target: string) => this.ctrl.openBodyLink(target),
                onReply: (p: PostData) => this.ctrl.openCompose(p),
                onLike: (p: PostData) => this.ctrl.toggleLike(p)
              })
            }
          }, (node: ReplyTreeNode) => node.post.id + ':' + node.post.rev.toString() + ':' + node.descendantCount().toString())

          if (this.ctrl.detail.loadingMore) {
            ListItem() {
              Row({ space: 8 }) {
                LoadingProgress().width(18).height(18).color(this.ctrl.theme.accentInk)
                Text(ui('正在加载更多回复…', this.ctrl.theme.locale)).fontSize(13).fontColor(MUTED)
              }.width('100%').height(44).justifyContent(FlexAlign.Center)
            }
          }

          if (!this.ctrl.detail.loading && this.ctrl.detail.replyCount === 0) {
            ListItem() {
              Column({ space: 10 }) {
                Text(this.ctrl.detail.errorText || ui('暂无回复', this.ctrl.theme.locale)).fontSize(14).fontColor(MUTED)
                if (this.ctrl.detail.errorText && this.ctrl.detail.focalId) {
                  Button(ui('重试', this.ctrl.theme.locale))
                    .fontSize(13)
                    .fontColor(accentForeground(this.ctrl.theme.accent))
                    .backgroundColor(this.ctrl.theme.accent)
                    .onClick(() => this.ctrl.reloadDetail())
                }
              }
              .width('100%')
              .padding(32)
              .alignItems(HorizontalAlign.Center)
            }
          }

          ListItem() {
            Row().width('100%').height(24)
          }
        }
        .width('100%')
        .height('100%')
        .cachedCount(8)
        .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
        .onScrollIndex((first: number, last: number) => {
          this.ctrl.onDetailScrollState(first, last);
        })
        .onReachEnd(() => {
          if (!this.ctrl.detail.loading && this.ctrl.detail.replyCount > 0) {
            this.ctrl.loadMoreReplies();
          }
        })
      }
      .width('100%')
      .layoutWeight(1)
      .onRefreshing(() => this.ctrl.refreshDetail())

      // Bottom native quick reply bar
      Row({ space: 10 }) {
        Row() {
          Text(ui('发布你的回复…', this.ctrl.theme.locale))
            .fontSize(14)
            .fontColor(MUTED)
        }
        .layoutWeight(1)
        .height(40)
        .padding({ left: 14, right: 14 })
        .borderRadius(20)
        .backgroundColor(SOFT)
        .alignItems(VerticalAlign.Center)
        .onClick(() => this.ctrl.openCompose(this.ctrl.detail.focal))
      }
      .width('100%')
      .padding({ left: 14, right: 14, top: 8, bottom: this.ctrl.theme.bottomInset + 8 })
      .backgroundColor(PAPER)
      .border({ width: { top: 0.7 }, color: RULE })
    }
    .width('100%')
    .height('100%')
    .backgroundColor(PAPER)
  }
}
