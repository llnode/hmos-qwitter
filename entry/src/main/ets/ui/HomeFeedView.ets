import { AppController, PostMenuKind } from '../core/AppController';
import { PC_DECOR_HEIGHT_VP } from '../core/DisplayLayoutPolicy';
import { PostData, QuotedData } from '../core/FeedModels';
import { accentForeground } from '../data/AppearancePreferences';
import { isWingedBirdIcon } from '../data/LauncherIconChoices';
import { ui } from '../i18n/LanguageSettings';
import { X_LOGIN } from '../web/XPage';
import { AnimatedBrandIconV2 } from './AnimatedBrandIconV2';
import { AvatarV2, PostCardV2 } from './PostCardV2';

const INK: Resource = $r('app.color.ink');
const MUTED: Resource = $r('app.color.muted');
const PAPER: Resource = $r('app.color.paper');
const SOFT: Resource = $r('app.color.soft');
const RULE: Resource = $r('app.color.rule');

@ComponentV2
export struct HomeFeedView {
  @Param @Require ctrl: AppController;
  @Param onOpenDrawer: () => void = () => {};
  @Param onOpenSettings: () => void = () => {};

  @Local private headerHideOffset: number = 0;
  @Local private pullRefreshOffset: number = 0;

  private readonly scrollers: Scroller[] = [new Scroller(), new Scroller()];
  private readonly handleOpenPost = (p: PostData): void => this.ctrl.openPost(p);
  private readonly handleOpenQuote = (outer: PostData, quote: QuotedData): void => this.ctrl.openQuotedPost(outer, quote);
  private readonly handleOpenProfile = (handle: string): void => this.ctrl.openProfile(handle);
  private readonly handleOpenPhotos = (photos: string[], idx: number): void => this.ctrl.openPhotos(photos, idx);
  private readonly handleOpenArticle = (title: string, path: string): void => this.ctrl.openWebSheet(title, path);
  private readonly handleLinkTap = (target: string): void => this.ctrl.openBodyLink(target);
  private readonly handleReply = (p: PostData): void => this.ctrl.openCompose(p);
  private readonly handleRepost = (p: PostData): void => this.ctrl.toggleRepost(p);
  private readonly handleLike = (p: PostData): void => this.ctrl.toggleLike(p);
  private readonly handleBookmark = (p: PostData): void => this.ctrl.toggleBookmark(p);
  private readonly handleShare = (p: PostData): void => this.ctrl.copyPostLink(p);
  private readonly handleMenuAction = (p: PostData, kind: PostMenuKind): void => this.ctrl.runPostMenuAction(p, kind);
  private readonly handleOpenVideoTab0 = (p: PostData): void => this.ctrl.openVideo(p, this.ctrl.home.sources[0].all());
  private readonly handleOpenVideoTab1 = (p: PostData): void => this.ctrl.openVideo(p, this.ctrl.home.sources[1].all());

  @Computed
  get scrollToTopSeq(): number {
    return this.ctrl.home.scrollToTopSeq;
  }

  @Computed
  get activeHomeTab(): number {
    return this.ctrl.home.activeTab;
  }

  @Monitor('scrollToTopSeq')
  onScrollToTopRequested(): void {
    this.expandHeader(true);
    this.scrollTopSafe(this.ctrl.home.activeTab);
  }

  @Monitor('activeHomeTab')
  onActiveHomeTabChanged(): void {
    this.expandHeader(true);
  }

  private isCurrentTabRefreshing(): boolean {
    return this.ctrl.home.isRefreshing(this.ctrl.home.activeTab);
  }

  private headerContentHeight(): number {
    if (this.ctrl.theme.pcBorderless) {
      return this.ctrl.theme.usesSideRail() ? PC_DECOR_HEIGHT_VP : (PC_DECOR_HEIGHT_VP + 44);
    }
    return this.ctrl.theme.usesSideRail() ? 44 : 88;
  }

  private headerTotalHeight(): number {
    return this.ctrl.theme.statusInset + this.headerContentHeight();
  }

  private effectiveHideOffset(): number {
    if (this.ctrl.theme.pcBorderless) return 0;
    const maxHide = this.headerContentHeight();
    return Math.max(0, Math.min(maxHide, this.headerHideOffset));
  }

  private collapseProgress(): number {
    if (this.ctrl.theme.pcBorderless) return 0;
    const maxHide = this.headerContentHeight();
    if (maxHide <= 0) return 0;
    return Math.max(0, Math.min(1, this.headerHideOffset / maxHide));
  }

  private visibleHeaderBottom(): number {
    return Math.max(this.ctrl.theme.statusInset, this.headerTotalHeight() - this.effectiveHideOffset());
  }

  private expandHeader(animated: boolean = true): void {
    if (this.headerHideOffset <= 0.1) {
      this.headerHideOffset = 0;
      return;
    }
    if (!animated) {
      this.headerHideOffset = 0;
      return;
    }
    try {
      this.getUIContext().animateTo({ duration: 180, curve: Curve.EaseOut }, () => {
        this.headerHideOffset = 0;
      });
    } catch (_) {
      this.headerHideOffset = 0;
    }
  }

  private snapHeaderOnScrollStop(): void {
    if (this.ctrl.theme.pcBorderless) return;
    const maxHide = this.headerContentHeight();
    if (this.headerHideOffset <= 1 || this.headerHideOffset >= maxHide - 1) return;
    const target = this.headerHideOffset < maxHide * 0.45 ? 0 : maxHide;
    try {
      this.getUIContext().animateTo({ duration: 160, curve: Curve.EaseOut }, () => {
        this.headerHideOffset = target;
      });
    } catch (_) {
      this.headerHideOffset = target;
    }
  }

  private handleFeedDidScroll(tab: number, deltaY: number, _state: ScrollState): void {
    if (this.ctrl.theme.pcBorderless || tab !== this.ctrl.home.activeTab) return;
    if (!Number.isFinite(deltaY) || Math.abs(deltaY) < 0.2) return;
    const maxHide = this.headerContentHeight();
    if (this.pullRefreshOffset > 2) {
      if (this.headerHideOffset !== 0) this.headerHideOffset = 0;
      return;
    }
    const next = Math.max(0, Math.min(maxHide, this.headerHideOffset + deltaY));
    if (Math.abs(next - this.headerHideOffset) >= 0.4 || next === 0 || next === maxHide) {
      this.headerHideOffset = next;
    }
  }

  private statusBlurRadius(): number {
    if (this.ctrl.theme.pcBorderless || this.ctrl.theme.statusInset <= 0) return 0;
    const ratio = this.collapseProgress();
    return ratio > 0.02 ? Math.round(10 + 18 * ratio) : 0;
  }

  private statusBlurOptions(): LinearGradientBlurOptions {
    const vh = this.ctrl.theme.viewportHeight > 0 ? this.ctrl.theme.viewportHeight : 850;
    const inset = Math.max(0, this.ctrl.theme.statusInset);
    const plateau = Math.min(0.35, Math.max(0, (inset + 2) / vh));
    const end = Math.min(0.45, (inset + 26) / vh);
    return {
      direction: GradientDirection.Bottom,
      fractionStops: [[1, 0], [1, plateau], [0.58, (plateau + end) / 2], [0, end], [0, 1]]
    };
  }

  private scrollTopSafe(tab: number): void {
    const count = tab === 0 ? this.ctrl.home.count0 : this.ctrl.home.count1;
    if (count <= 0) return;
    try {
      this.scrollers[tab].scrollToIndex(0, true);
    } catch (_) {}
  }

  @Builder
  emptyRefreshBuilder() {
    Row().width(1).height(1)
  }

  @Builder
  tabButton(label: string, index: number) {
    if (this.ctrl.theme.pcBorderless && this.ctrl.theme.usesSideRail()) {
      Stack({ alignContent: Alignment.Bottom }) {
        Text(label)
          .fontSize(15)
          .fontWeight(this.ctrl.home.activeTab === index ? FontWeight.Bold : FontWeight.Medium)
          .fontColor(this.ctrl.home.activeTab === index ? INK : MUTED)
          .width('100%')
          .height('100%')
          .textAlign(TextAlign.Center)
        Column()
          .width(44)
          .height(3)
          .borderRadius(1.5)
          .backgroundColor(this.ctrl.home.activeTab === index ? this.ctrl.theme.accentInk : Color.Transparent)
      }
      .layoutWeight(1)
      .height(PC_DECOR_HEIGHT_VP)
      .onClick(() => {
        if (this.ctrl.home.activeTab === index) {
          this.expandHeader(true);
          this.scrollTopSafe(index);
        }
        this.ctrl.selectHomeTab(index);
      })
    } else {
      Column({ space: 6 }) {
        Text(label)
          .fontSize(15)
          .fontWeight(this.ctrl.home.activeTab === index ? FontWeight.Bold : FontWeight.Medium)
          .fontColor(this.ctrl.home.activeTab === index ? INK : MUTED)
        Column()
          .width(44)
          .height(3)
          .borderRadius(1.5)
          .backgroundColor(this.ctrl.home.activeTab === index ? this.ctrl.theme.accentInk : Color.Transparent)
      }
      .layoutWeight(1)
      .height(44)
      .justifyContent(FlexAlign.End)
      .alignItems(HorizontalAlign.Center)
      .onClick(() => {
        if (this.ctrl.home.activeTab === index) {
          this.expandHeader(true);
          this.scrollTopSafe(index);
        }
        this.ctrl.selectHomeTab(index);
      })
    }
  }

  private feedMaxWidth(): number {
    return this.ctrl.theme.usesSideRail() && !(this.ctrl.detail.open && this.ctrl.theme.usesSplitPane()) ? 820 : 9999;
  }

  @Builder
  headerBarContent() {
    Column() {
      if (!this.ctrl.theme.usesSideRail()) {
        Row() {
          Row() {
            AvatarV2({ src: this.ctrl.sessionState.ownAvatar, diameter: 32 })
          }
          .padding({ right: 8 })
          .onClick(() => this.onOpenDrawer())

          Blank()

          AnimatedBrandIconV2({
            iconId: this.ctrl.theme.launcherIcon,
            iconSize: 28,
            radius: 7,
            refreshing: this.isCurrentTabRefreshing(),
            triggerSeq: this.ctrl.home.refreshTriggerSeq,
            onTap: () => this.ctrl.requestHomeScrollTop(true)
          })

          Blank()

          Row()
            .width(40)
            .height(40)
        }
        .width('100%')
        .height(this.ctrl.theme.pcBorderless ? PC_DECOR_HEIGHT_VP : 44)
        .padding({ left: 14, right: 14 + this.ctrl.theme.pcRightAvoid(true) })
        .alignItems(VerticalAlign.Center)
      }

      Row() {
        this.tabButton(ui('为你推荐', this.ctrl.theme.locale), 0)
        this.tabButton(ui('正在关注', this.ctrl.theme.locale), 1)
      }
      .width('100%')
      .constraintSize({
        maxWidth: this.ctrl.theme.usesSideRail() && !(this.ctrl.detail.open && this.ctrl.theme.usesSplitPane()) ? 820 : 9999
      })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Center)
    .padding({
      right: this.ctrl.theme.usesSideRail() ?
        this.ctrl.theme.pcRightAvoid(!(this.ctrl.detail.open && this.ctrl.theme.usesSplitPane())) : 0
    })
    .backgroundColor(PAPER)
    .border({ width: { bottom: 0.7 }, color: RULE })
  }

  @Builder
  feedListBody(tab: number) {
    if ((tab === 0 ? this.ctrl.home.count0 : this.ctrl.home.count1) === 0) {
      Column({ space: 12 }) {
        if (this.ctrl.home.loading) {
          LoadingProgress().width(32).height(32).color(this.ctrl.theme.accentInk)
          Text(ui('正在加载时间线…', this.ctrl.theme.locale)).fontSize(14).fontColor(MUTED)
        } else if (this.ctrl.home.errorText) {
          Text(this.ctrl.home.errorText).fontSize(14).fontColor(MUTED).textAlign(TextAlign.Center)
          Button(ui('重新加载', this.ctrl.theme.locale))
            .fontSize(14)
            .fontColor(accentForeground(this.ctrl.theme.accent))
            .backgroundColor(this.ctrl.theme.accent)
            .onClick(() => this.ctrl.refreshHome())
        } else {
          Text(ui('暂无帖子，下拉刷新', this.ctrl.theme.locale)).fontSize(14).fontColor(MUTED)
        }
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
      .padding({
        top: this.ctrl.theme.pcBorderless ? 24 : this.headerTotalHeight() + 24,
        left: 24,
        right: 24,
        bottom: 24
      })
    } else {
      // List MUST be the direct child of Refresh so ArkUI nested pull-to-refresh vs vertical pan handoff works reliably!
      List({ scroller: this.scrollers[tab] }) {
        LazyForEach(this.ctrl.home.sources[tab], (post: PostData) => {
          ListItem() {
            PostCardV2({
              post: post,
              reactiveState: this.ctrl.stateForPost(post),
              accentInk: this.ctrl.theme.accentInk,
              imageQuality: this.ctrl.theme.imageQuality,
              locale: this.ctrl.theme.locale,
              translationLanguage: this.ctrl.theme.translationLanguage,
              ownHandle: this.ctrl.sessionState.ownHandle,
              compactMedia: this.ctrl.theme.usesSideRail(),
              density: this.ctrl.theme.feedDensity,
              onOpenPost: this.handleOpenPost,
              onOpenQuote: this.handleOpenQuote,
              onOpenProfile: this.handleOpenProfile,
              onOpenPhotos: this.handleOpenPhotos,
              onOpenVideo: tab === 0 ? this.handleOpenVideoTab0 : this.handleOpenVideoTab1,
              onOpenArticle: this.handleOpenArticle,
              onLinkTap: this.handleLinkTap,
              onReply: this.handleReply,
              onRepost: this.handleRepost,
              onLike: this.handleLike,
              onBookmark: this.handleBookmark,
              onShare: this.handleShare,
              onMenuAction: this.handleMenuAction
            })
          }
          .width('100%')
          .constraintSize({ maxWidth: this.feedMaxWidth() })
        }, (post: PostData) => post.id + ':' + post.rev.toString() + ':' +
          (post.connectedAbove ? '1' : '0') + (post.connectedBelow ? '1' : '0'))

        // Single stable footer ListItem prevents structural List child mutations while scrolling near bottom.
        ListItem() {
          Column() {
            if (this.ctrl.home.isLoadingMore(tab)) {
              Row({ space: 8 }) {
                LoadingProgress().width(18).height(18).color(this.ctrl.theme.accentInk)
                Text(ui('正在加载更多…', this.ctrl.theme.locale)).fontSize(13).fontColor(MUTED)
              }
              .width('100%')
              .height(44)
              .justifyContent(FlexAlign.Center)
            }
            Row()
              .width('100%')
              .height(this.ctrl.theme.usesSideRail() ?
                (this.ctrl.theme.bottomInset + 24) :
                (this.ctrl.theme.tabHeight * 2 + this.ctrl.theme.bottomInset + 36))
          }
          .width('100%')
        }
        .width('100%')
        .constraintSize({ maxWidth: this.feedMaxWidth() })
      }
      .width('100%')
      .height('100%')
      .contentStartOffset(this.ctrl.theme.pcBorderless ? 0 : this.headerTotalHeight())
      .backgroundColor(PAPER)
      .alignListItem(ListItemAlign.Center)
      .cachedCount(5)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
      .onDidScroll((scrollOffset: number, scrollState: ScrollState) => {
        this.handleFeedDidScroll(tab, scrollOffset, scrollState);
      })
      .onReachStart(() => {
        if (tab === this.ctrl.home.activeTab) {
          this.expandHeader(true);
        }
      })
      .onScrollIndex((first: number, last: number) => {
        this.ctrl.onHomeScrollState(tab, first, last);
      })
      .onScrollStop(() => {
        this.snapHeaderOnScrollStop();
        this.ctrl.onHomeScrollIdle(tab);
      })
      .onReachEnd(() => {
        this.ctrl.loadMoreHome(tab);
      })
    }
  }

  @Builder
  feedList(tab: number) {
    if (tab === 0) {
      if (this.ctrl.theme.pcBorderless) {
        Refresh({ refreshing: this.ctrl.home.refreshing0!! }) {
          this.feedListBody(0)
        }
        .refreshOffset(72)
        .pullDownRatio(0.6)
        .width('100%')
        .height('100%')
        .onRefreshing(() => {
          if (this.ctrl.home.activeTab === 0) this.ctrl.refreshHome();
        })
      } else {
        Refresh({ refreshing: this.ctrl.home.refreshing0!!, builder: this.emptyRefreshBuilder() }) {
          this.feedListBody(0)
        }
        .refreshOffset(68)
        .pullDownRatio(0.6)
        .width('100%')
        .height('100%')
        .onOffsetChange((offset: number) => {
          if (this.ctrl.home.activeTab === 0) {
            this.pullRefreshOffset = Math.max(0, offset);
          }
        })
        .onRefreshing(() => {
          if (this.ctrl.home.activeTab === 0) this.ctrl.refreshHome();
        })
      }
    } else {
      if (this.ctrl.theme.pcBorderless) {
        Refresh({ refreshing: this.ctrl.home.refreshing1!! }) {
          this.feedListBody(1)
        }
        .refreshOffset(72)
        .pullDownRatio(0.6)
        .width('100%')
        .height('100%')
        .onRefreshing(() => {
          if (this.ctrl.home.activeTab === 1) this.ctrl.refreshHome();
        })
      } else {
        Refresh({ refreshing: this.ctrl.home.refreshing1!!, builder: this.emptyRefreshBuilder() }) {
          this.feedListBody(1)
        }
        .refreshOffset(68)
        .pullDownRatio(0.6)
        .width('100%')
        .height('100%')
        .onOffsetChange((offset: number) => {
          if (this.ctrl.home.activeTab === 1) {
            this.pullRefreshOffset = Math.max(0, offset);
          }
        })
        .onRefreshing(() => {
          if (this.ctrl.home.activeTab === 1) this.ctrl.refreshHome();
        })
      }
    }
  }

  @Builder
  loginNoticeBanner() {
    if (this.ctrl.sessionState.needsLogin) {
      Row({ space: 10 }) {
        Text(ui('X 登录会话已失效，当前仅显示缓存内容', this.ctrl.theme.locale))
          .fontSize(13)
          .fontColor(INK)
          .layoutWeight(1)
          .maxLines(2)
        Button(ui('重新登录', this.ctrl.theme.locale))
          .fontSize(12)
          .height(34)
          .fontColor(accentForeground(this.ctrl.theme.accent))
          .backgroundColor(this.ctrl.theme.accent)
          .onClick(() => this.ctrl.openWebSheet(ui('登录 X', this.ctrl.theme.locale), X_LOGIN, true))
      }
      .width('100%')
      .padding({ left: 14, right: 14, top: 8, bottom: 8 })
      .backgroundColor(SOFT)
      .border({ width: { bottom: 0.7 }, color: RULE })
      .alignItems(VerticalAlign.Center)
    }
  }

  build() {
    if (this.ctrl.theme.pcBorderless) {
      // PC / 2in1 borderless mode keeps the 56vp title bar docked to align with system window controls.
      Stack({ alignContent: Alignment.Top }) {
        Column() {
          this.headerBarContent()
          this.loginNoticeBanner()
          Stack() {
            Column() {
              this.feedList(0)
            }
            .width('100%')
            .height('100%')
            .visibility(this.ctrl.home.activeTab === 0 ? Visibility.Visible : Visibility.None)
            .hitTestBehavior(this.ctrl.home.activeTab === 0 ? HitTestMode.Default : HitTestMode.None)

            Column() {
              this.feedList(1)
            }
            .width('100%')
            .height('100%')
            .visibility(this.ctrl.home.activeTab === 1 ? Visibility.Visible : Visibility.None)
            .hitTestBehavior(this.ctrl.home.activeTab === 1 ? HitTestMode.Default : HitTestMode.None)
          }
          .width('100%')
          .layoutWeight(1)
        }
        .width('100%')
        .height('100%')
        .backgroundColor(PAPER)

        if (this.ctrl.home.newPostCount > 0) {
          Button('查看 ' + this.ctrl.home.newPostCount.toString() + ' 条新帖')
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor(accentForeground(this.ctrl.theme.accent))
            .height(34)
            .padding({ left: 14, right: 14 })
            .borderRadius(17)
            .backgroundColor(this.ctrl.theme.accent)
            .shadow({ radius: 10, color: '#33000000', offsetY: 3 })
            .margin({ top: this.headerTotalHeight() + 8 })
            .onClick(() => {
              this.ctrl.applyPendingNewPosts();
              this.scrollTopSafe(this.ctrl.home.activeTab);
            })
        }
      }
      .width('100%')
      .height('100%')
    } else {
      // Phone / Tablet / Car immersive mode: collapsible header on scroll-up + GPU gradient-blurred status bar.
      Stack({ alignContent: Alignment.Top }) {
        // Layer 0: Full-height timeline with GPU linear gradient blur across the status bar region
        Stack() {
          Column() {
            this.feedList(0)
          }
          .width('100%')
          .height('100%')
          .visibility(this.ctrl.home.activeTab === 0 ? Visibility.Visible : Visibility.None)
          .hitTestBehavior(this.ctrl.home.activeTab === 0 ? HitTestMode.Default : HitTestMode.None)

          Column() {
            this.feedList(1)
          }
          .width('100%')
          .height('100%')
          .visibility(this.ctrl.home.activeTab === 1 ? Visibility.Visible : Visibility.None)
          .hitTestBehavior(this.ctrl.home.activeTab === 1 ? HitTestMode.Default : HitTestMode.None)
        }
        .width('100%')
        .height('100%')
        .backgroundColor(PAPER)
        .linearGradientBlur(this.statusBlurRadius(), this.statusBlurOptions())

        // Layer 1: Collapsible header clipped cleanly below the status bar so it never smears over status icons
        Column() {
          Column() {
            this.headerBarContent()
          }
          .width('100%')
          .translate({ y: -this.effectiveHideOffset() })
          .opacity(1 - this.collapseProgress() * 0.25)
        }
        .width('100%')
        .height(this.headerContentHeight())
        .margin({ top: this.ctrl.theme.statusInset })
        .clip(true)
        .hitTestBehavior(this.collapseProgress() >= 0.96 ? HitTestMode.None : HitTestMode.Default)
        .zIndex(3)

        // Layer 2: Status-bar progressive blur veil (solid PAPER when header open, frosted gradient when scrolled)
        if (this.ctrl.theme.statusInset > 0) {
          Stack({ alignContent: Alignment.Top }) {
            Row()
              .width('100%')
              .height(this.ctrl.theme.statusInset)
              .backgroundColor(PAPER)
              .opacity(1 - this.collapseProgress())

            Row()
              .width('100%')
              .height(this.ctrl.theme.statusInset + 22)
              .opacity(this.collapseProgress())
              .linearGradient({
                direction: GradientDirection.Bottom,
                colors: this.ctrl.theme.dark ?
                  [['#E6000000', 0], ['#B3000000', 0.62], ['#00000000', 1]] :
                  [['#E8FFFFFF', 0], ['#B8FFFFFF', 0.62], ['#00FFFFFF', 1]]
              })
          }
          .width('100%')
          .height(this.ctrl.theme.statusInset + 22)
          .hitTestBehavior(HitTestMode.None)
          .zIndex(4)
        }

        // Layer 3: Pull-to-refresh floating indicator cleanly positioned below the visible header
        if (this.pullRefreshOffset > 10 || this.isCurrentTabRefreshing()) {
          Row({ space: 8 }) {
            if (isWingedBirdIcon(this.ctrl.theme.launcherIcon)) {
              AnimatedBrandIconV2({
                iconId: this.ctrl.theme.launcherIcon,
                iconSize: 22,
                radius: 6,
                refreshing: this.isCurrentTabRefreshing() || this.pullRefreshOffset >= 56,
                triggerSeq: this.ctrl.home.refreshTriggerSeq
              })
            } else {
              LoadingProgress()
                .width(18)
                .height(18)
                .color(this.ctrl.theme.accentInk)
            }
            Text(ui(this.isCurrentTabRefreshing() ? '正在刷新…' : (this.pullRefreshOffset >= 64 ? '松开刷新' : '下拉刷新'), this.ctrl.theme.locale))
              .fontSize(12)
              .fontWeight(FontWeight.Medium)
              .fontColor(INK)
          }
          .height(32)
          .padding({ left: 12, right: 14 })
          .borderRadius(16)
          .backgroundColor(PAPER)
          .border({ width: 0.7, color: RULE })
          .shadow({ radius: 10, color: '#24000000', offsetY: 3 })
          .opacity(this.isCurrentTabRefreshing() ? 1 : Math.min(1, (this.pullRefreshOffset - 10) / 42))
          .margin({ top: this.visibleHeaderBottom() + 8 })
          .hitTestBehavior(HitTestMode.None)
          .zIndex(5)
        }

        // Layer 4: Login banner (when needed)
        if (this.ctrl.sessionState.needsLogin) {
          Column() {
            this.loginNoticeBanner()
          }
          .width('100%')
          .margin({ top: this.visibleHeaderBottom() })
          .zIndex(4)
        }

        // Layer 5: Floating "New Posts" pill tracking header position
        if (this.ctrl.home.newPostCount > 0) {
          Button('查看 ' + this.ctrl.home.newPostCount.toString() + ' 条新帖')
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor(accentForeground(this.ctrl.theme.accent))
            .height(34)
            .padding({ left: 14, right: 14 })
            .borderRadius(17)
            .backgroundColor(this.ctrl.theme.accent)
            .shadow({ radius: 10, color: '#33000000', offsetY: 3 })
            .margin({ top: this.visibleHeaderBottom() + (this.isCurrentTabRefreshing() ? 48 : 8) })
            .zIndex(6)
            .onClick(() => {
              this.expandHeader(true);
              this.ctrl.applyPendingNewPosts();
              this.scrollTopSafe(this.ctrl.home.activeTab);
            })
        }
      }
      .width('100%')
      .height('100%')
    }
  }
}
