import { AppController, PostMenuKind } from '../core/AppController';
import { PostData, ProfileData, QuotedData } from '../core/FeedModels';
import { ExploreTrendItem } from '../core/RemoteBridgeClient';
import { accentForeground } from '../data/AppearancePreferences';
import { ui } from '../i18n/LanguageSettings';
import { AvatarV2, PostCardV2 } from './PostCardV2';

const INK: Resource = $r('app.color.ink');
const MUTED: Resource = $r('app.color.muted');
const PAPER: Resource = $r('app.color.paper');
const SOFT: Resource = $r('app.color.soft');
const RULE: Resource = $r('app.color.rule');

interface SearchModeTab {
  mode: string;
  label: string;
}

const MODE_TABS: SearchModeTab[] = [
  { mode: 'top', label: '热门' },
  { mode: 'latest', label: '最新' },
  { mode: 'people', label: '用户' },
  { mode: 'videos', label: '视频' },
  { mode: 'photos', label: '图片' }
];

const EXPLORE_TABS: SearchModeTab[] = [
  { mode: 'for_you', label: '为你推荐' },
  { mode: 'trending', label: '趋势' },
  { mode: 'news', label: '新闻' },
  { mode: 'sports', label: '体育' },
  { mode: 'entertainment', label: '娱乐' }
];

@ComponentV2
struct ExploreTrendRowV2 {
  @Param @Require trend: ExploreTrendItem;
  @Param accentInk: string = '#1685C7';
  @Param onSelect: (query: string) => void = () => {};

  build() {
    Row({ space: 12 }) {
      Column({ space: 3 }) {
        Row({ space: 5 }) {
          if (this.trend.rank > 0) {
            Text(this.trend.rank.toString())
              .fontSize(12)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.trend.rank <= 3 ? this.accentInk : MUTED)
          }
          if (this.trend.category) {
            Text((this.trend.rank > 0 ? '· ' : '') + this.trend.category)
              .fontSize(12)
              .fontColor(MUTED)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .flexShrink(1)
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        Text(this.trend.title)
          .fontSize(15.5)
          .fontWeight(FontWeight.Bold)
          .fontColor(INK)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')

        if (this.trend.meta) {
          Text(this.trend.meta)
            .fontSize(12.5)
            .fontColor(MUTED)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      if (this.trend.thumbnail) {
        Image(this.trend.thumbnail)
          .width(56)
          .height(56)
          .borderRadius(10)
          .objectFit(ImageFit.Cover)
          .backgroundColor(SOFT)
          .draggable(false)
      } else {
        SymbolGlyph($r('sys.symbol.chevron_right'))
          .fontSize(15)
          .fontColor([MUTED])
      }
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 11, bottom: 11 })
    .alignItems(VerticalAlign.Center)
    .backgroundColor(PAPER)
    .border({ width: { bottom: 0.6 }, color: RULE })
    .onClick(() => this.onSelect(this.trend.query || this.trend.title))
  }
}

@ComponentV2
struct UserRowV2 {
  @Param @Require user: ProfileData;
  @Param onOpenProfile: (handle: string) => void = () => {};

  build() {
    Row({ space: 12 }) {
      AvatarV2({ src: this.user.avatar, diameter: 44 })

      Column({ space: 3 }) {
        Row({ space: 5 }) {
          Text(this.user.name || ('@' + this.user.handle))
            .fontSize(15)
            .fontWeight(FontWeight.Bold)
            .fontColor(INK)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .flexShrink(1)
          if (this.user.verified) {
            Image($r('app.media.menu_verified')).width(14).height(14).draggable(false).flexShrink(0)
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        if (this.user.handle) {
          Text('@' + this.user.handle)
            .fontSize(13)
            .fontColor(MUTED)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }

        if (this.user.bio) {
          Text(this.user.bio)
            .fontSize(14)
            .fontColor(INK)
            .lineHeight(20)
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
        }

        if (this.user.followers) {
          Text(this.user.followers + ' 关注者')
            .fontSize(12)
            .fontColor(MUTED)
            .maxLines(1)
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 12, bottom: 12 })
    .alignItems(VerticalAlign.Top)
    .backgroundColor(PAPER)
    .border({ width: { bottom: 0.7 }, color: RULE })
    .onClick(() => this.onOpenProfile(this.user.handle))
  }
}

@ComponentV2
export struct SearchView {
  @Param @Require ctrl: AppController;
  @Local private draftQuery: string = '';
  private readonly listScroller: Scroller = new Scroller();
  private readonly exploreScroller: Scroller = new Scroller();

  aboutToAppear(): void {
    this.draftQuery = this.ctrl.search.query;
    if (this.ctrl.theme.bridgeActive && !this.ctrl.search.submittedQuery &&
        this.ctrl.search.exploreTrends.length === 0 && this.ctrl.search.explorePostCount === 0 &&
        !this.ctrl.search.exploreLoading) {
      this.ctrl.loadExploreFromBridge(this.ctrl.search.exploreTab, false);
    }
  }

  @Computed
  get searchQueryExternal(): string {
    return this.ctrl.search.query;
  }

  @Computed
  get searchTargetKey(): string {
    return this.ctrl.search.submittedQuery + ':' + this.ctrl.search.mode;
  }

  @Computed
  get exploreTabKey(): string {
    return this.ctrl.search.exploreTab;
  }

  @Monitor('searchQueryExternal')
  onQuerySynced(): void {
    if (this.ctrl.search.query !== this.draftQuery) {
      this.draftQuery = this.ctrl.search.query;
    }
  }

  @Monitor('searchTargetKey')
  onSearchTargetChanged(): void {
    try {
      this.listScroller.scrollToIndex(0, false);
    } catch (_) {}
  }

  @Monitor('exploreTabKey')
  onExploreTabChanged(): void {
    try {
      this.exploreScroller.scrollToIndex(0, false);
    } catch (_) {}
  }

  private submitSearch(mode: string = this.ctrl.search.mode): void {
    const clean = this.draftQuery.trim();
    if (!clean) {
      this.ctrl.clearSearchQuery();
      return;
    }
    this.ctrl.search.query = clean;
    this.ctrl.executeSearch(clean, mode);
  }

  private pickTrendQuery(query: string): void {
    const clean = (query || '').trim();
    if (!clean) return;
    this.draftQuery = clean;
    this.ctrl.search.query = clean;
    this.ctrl.executeSearch(clean, 'top');
  }

  private activeResultCount(): number {
    return this.ctrl.search.mode === 'people' ? this.ctrl.search.userCount : this.ctrl.search.postCount;
  }

  private showingExploreDefault(): boolean {
    return !this.ctrl.search.submittedQuery && this.ctrl.theme.bridgeActive;
  }

  build() {
    Column() {
      Column({ space: 8 }) {
        Row({ space: 8 }) {
          Row({ space: 6 }) {
            SymbolGlyph($r('sys.symbol.magnifyingglass'))
              .fontSize(16)
              .fontColor([MUTED])
              .margin({ left: 12 })

            TextInput({ text: this.draftQuery, placeholder: ui('搜索 X 帖子、用户、视频…', this.ctrl.theme.locale) })
              .layoutWeight(1)
              .height(40)
              .fontSize(14)
              .fontColor(INK)
              .placeholderColor(MUTED)
              .backgroundColor(Color.Transparent)
              .padding({ left: 4, right: 6 })
              .enterKeyType(EnterKeyType.Search)
              .onChange((val: string) => {
                this.draftQuery = val;
                if (!val.trim() && this.ctrl.search.submittedQuery) {
                  this.ctrl.clearSearchQuery();
                }
              })
              .onSubmit(() => this.submitSearch())

            if (this.draftQuery.length > 0 || this.ctrl.search.submittedQuery.length > 0) {
              Button({ type: ButtonType.Circle }) {
                SymbolGlyph($r('sys.symbol.xmark'))
                  .fontSize(12)
                  .fontColor([MUTED])
              }
              .width(26)
              .height(26)
              .margin({ right: 6 })
              .backgroundColor(Color.Transparent)
              .accessibilityText(ui('清除搜索', this.ctrl.theme.locale))
              .onClick(() => {
                this.draftQuery = '';
                this.ctrl.clearSearchQuery();
              })
            }
          }
          .layoutWeight(1)
          .height(40)
          .borderRadius(20)
          .backgroundColor(SOFT)
          .alignItems(VerticalAlign.Center)

          Button(ui('搜索', this.ctrl.theme.locale))
            .fontSize(13)
            .height(40)
            .fontColor(accentForeground(this.ctrl.theme.accent))
            .backgroundColor(this.ctrl.theme.accent)
            .onClick(() => this.submitSearch())
        }
        .width('100%')
        .padding({
          left: 14,
          right: 14 + this.ctrl.theme.pcRightAvoid(!(this.ctrl.detail.open && this.ctrl.theme.usesSplitPane()))
        })

        // Default Search page (VPS mode) -> Official X Explore Tabs; Active query -> 5 Search Result Mode Tabs
        if (this.showingExploreDefault()) {
          Row() {
            ForEach(EXPLORE_TABS, (tab: SearchModeTab) => {
              Column({ space: 5 }) {
                Text(ui(tab.label, this.ctrl.theme.locale))
                  .fontSize(14)
                  .fontWeight(this.ctrl.search.exploreTab === tab.mode ? FontWeight.Bold : FontWeight.Medium)
                  .fontColor(this.ctrl.search.exploreTab === tab.mode ? INK : MUTED)
                Column()
                  .width(28)
                  .height(2.5)
                  .borderRadius(1.25)
                  .backgroundColor(this.ctrl.search.exploreTab === tab.mode ? this.ctrl.theme.accentInk : Color.Transparent)
              }
              .layoutWeight(1)
              .height(40)
              .justifyContent(FlexAlign.End)
              .alignItems(HorizontalAlign.Center)
              .onClick(() => {
                const same = this.ctrl.search.exploreTab === tab.mode;
                this.ctrl.loadExploreFromBridge(tab.mode, same);
              })
            }, (tab: SearchModeTab) => tab.mode)
          }
          .width('100%')
        } else {
          Row() {
            ForEach(MODE_TABS, (tab: SearchModeTab) => {
              Column({ space: 5 }) {
                Text(ui(tab.label, this.ctrl.theme.locale))
                  .fontSize(14)
                  .fontWeight(this.ctrl.search.mode === tab.mode ? FontWeight.Bold : FontWeight.Medium)
                  .fontColor(this.ctrl.search.mode === tab.mode ? INK : MUTED)
                Column()
                  .width(28)
                  .height(2.5)
                  .borderRadius(1.25)
                  .backgroundColor(this.ctrl.search.mode === tab.mode ? this.ctrl.theme.accentInk : Color.Transparent)
              }
              .layoutWeight(1)
              .height(40)
              .justifyContent(FlexAlign.End)
              .alignItems(HorizontalAlign.Center)
              .onClick(() => {
                this.ctrl.search.mode = tab.mode;
                if (this.draftQuery.trim()) {
                  this.submitSearch(tab.mode);
                }
              })
            }, (tab: SearchModeTab) => tab.mode)
          }
          .width('100%')
        }
      }
      .width('100%')
      .padding({ top: this.ctrl.theme.statusInset + 8 })
      .backgroundColor(PAPER)
      .border({ width: { bottom: 0.7 }, color: RULE })

      if (this.showingExploreDefault()) {
        Refresh({ refreshing: this.ctrl.search.exploreRefreshing!! }) {
          if (this.ctrl.search.exploreLoading &&
              this.ctrl.search.exploreTrends.length === 0 &&
              this.ctrl.search.explorePostCount === 0) {
            Column({ space: 10 }) {
              LoadingProgress().width(30).height(30).color(this.ctrl.theme.accentInk)
              Text(ui('正在加载官方探索与趋势…', this.ctrl.theme.locale)).fontSize(14).fontColor(MUTED)
            }
            .width('100%')
            .height('100%')
            .justifyContent(FlexAlign.Center)
          } else if (this.ctrl.search.exploreTrends.length === 0 && this.ctrl.search.explorePostCount === 0) {
            Column({ space: 12 }) {
              Text(this.ctrl.search.exploreError || ui('暂无探索内容，下拉刷新重试', this.ctrl.theme.locale))
                .fontSize(14).fontColor(MUTED).textAlign(TextAlign.Center)
              Button(ui('刷新', this.ctrl.theme.locale))
                .fontSize(13)
                .fontColor(accentForeground(this.ctrl.theme.accent))
                .backgroundColor(this.ctrl.theme.accent)
                .onClick(() => this.ctrl.loadExploreFromBridge(this.ctrl.search.exploreTab, true))
            }
            .width('100%')
            .height('100%')
            .justifyContent(FlexAlign.Center)
            .padding(24)
          } else {
            List({ scroller: this.exploreScroller }) {
              // Featured Hero Banner (when X Explore provides a headline event)
              if (this.ctrl.search.exploreHero) {
                ListItem() {
                  Stack({ alignContent: Alignment.BottomStart }) {
                    if (this.ctrl.search.exploreHero!.thumbnail) {
                      Image(this.ctrl.search.exploreHero!.thumbnail)
                        .width('100%')
                        .height(176)
                        .objectFit(ImageFit.Cover)
                        .draggable(false)
                    } else {
                      Column().width('100%').height(132).backgroundColor(this.ctrl.theme.accent)
                    }
                    Column({ space: 4 }) {
                      if (this.ctrl.search.exploreHero!.category) {
                        Text(this.ctrl.search.exploreHero!.category)
                          .fontSize(11.5)
                          .fontWeight(FontWeight.Medium)
                          .fontColor('#E6FFFFFF')
                      }
                      Text(this.ctrl.search.exploreHero!.title)
                        .fontSize(17)
                        .fontWeight(FontWeight.Bold)
                        .fontColor(Color.White)
                        .maxLines(2)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                    }
                    .width('100%')
                    .padding({ left: 14, right: 14, top: 28, bottom: 12 })
                    .alignItems(HorizontalAlign.Start)
                    .linearGradient({
                      direction: GradientDirection.Bottom,
                      colors: [['#00000000', 0.0], ['#B8000000', 1.0]]
                    })
                  }
                  .width('100%')
                  .borderRadius(14)
                  .clip(true)
                  .margin({ left: 14, right: 14, top: 12, bottom: 6 })
                  .onClick(() => this.pickTrendQuery(this.ctrl.search.exploreHero!.query || this.ctrl.search.exploreHero!.title))
                }
              }

              // Official Trends section
              if (this.ctrl.search.exploreTrends.length > 0) {
                ListItem() {
                  Row({ space: 6 }) {
                    Text(this.ctrl.search.exploreSectionTitle || ui('当前趋势', this.ctrl.theme.locale))
                      .fontSize(16)
                      .fontWeight(FontWeight.Bold)
                      .fontColor(INK)
                    Blank()
                    Text(ui('点击查看', this.ctrl.theme.locale))
                      .fontSize(12)
                      .fontColor(MUTED)
                  }
                  .width('100%')
                  .padding({ left: 16, right: 16, top: 12, bottom: 8 })
                  .backgroundColor(PAPER)
                  .border({ width: { bottom: 0.6 }, color: RULE })
                }

                ForEach(this.ctrl.search.exploreTrends, (trend: ExploreTrendItem) => {
                  ListItem() {
                    ExploreTrendRowV2({
                      trend: trend,
                      accentInk: this.ctrl.theme.accentInk,
                      onSelect: (q: string) => this.pickTrendQuery(q)
                    })
                  }
                }, (trend: ExploreTrendItem) => trend.id + ':' + trend.title)
              }

              // Explore Live Posts section
              if (this.ctrl.search.explorePostCount > 0) {
                ListItem() {
                  Row() {
                    Text(this.ctrl.search.exploreTrends.length > 0
                      ? ui('热门讨论', this.ctrl.theme.locale)
                      : (this.ctrl.search.exploreSectionTitle || ui('热门帖子', this.ctrl.theme.locale)))
                      .fontSize(16)
                      .fontWeight(FontWeight.Bold)
                      .fontColor(INK)
                  }
                  .width('100%')
                  .padding({ left: 16, right: 16, top: 14, bottom: 8 })
                  .backgroundColor(PAPER)
                  .border({ width: { top: this.ctrl.search.exploreTrends.length > 0 ? 6 : 0, bottom: 0.6 }, color: RULE })
                }

                LazyForEach(this.ctrl.search.explorePostsSource, (post: PostData) => {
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
                      onOpenPost: (p: PostData) => this.ctrl.openPost(p),
                      onOpenQuote: (outer: PostData, quote: QuotedData) => this.ctrl.openQuotedPost(outer, quote),
                      onOpenProfile: (handle: string) => this.ctrl.openProfile(handle),
                      onOpenPhotos: (photos: string[], idx: number) => this.ctrl.openPhotos(photos, idx),
                      onOpenVideo: (p: PostData) => this.ctrl.openVideo(p, this.ctrl.search.explorePostsSource.all()),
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
                }, (post: PostData) => 'exp:' + post.id + ':' + post.rev.toString())
              }

              ListItem() {
                Row().width('100%').height(this.ctrl.theme.usesSideRail() ?
                  (this.ctrl.theme.bottomInset + 20) :
                  (this.ctrl.theme.tabHeight + this.ctrl.theme.bottomInset + 32))
              }
            }
            .width('100%')
            .constraintSize({
              maxWidth: this.ctrl.theme.usesSideRail() && !(this.ctrl.detail.open && this.ctrl.theme.usesSplitPane()) ? 820 : 9999
            })
            .height('100%')
            .cachedCount(6)
            .edgeEffect(EdgeEffect.Spring)
          }
        }
        .width('100%')
        .layoutWeight(1)
        .onRefreshing(() => this.ctrl.loadExploreFromBridge(this.ctrl.search.exploreTab, true))
      } else if (this.ctrl.search.loading && this.activeResultCount() === 0) {
        Column({ space: 10 }) {
          LoadingProgress().width(30).height(30).color(this.ctrl.theme.accentInk)
          Text(ui('正在搜索…', this.ctrl.theme.locale)).fontSize(14).fontColor(MUTED)
        }.width('100%').layoutWeight(1).justifyContent(FlexAlign.Center)
      } else if (this.activeResultCount() === 0) {
        Column({ space: 12 }) {
          Text(this.ctrl.search.errorText || ui(this.ctrl.search.submittedQuery ? '未找到相关内容' : '输入关键词搜索帖子、用户、视频或图片', this.ctrl.theme.locale))
            .fontSize(14).fontColor(MUTED).textAlign(TextAlign.Center)
          if (this.ctrl.search.errorText && this.ctrl.search.submittedQuery) {
            Button(ui('重试', this.ctrl.theme.locale))
              .fontSize(13)
              .fontColor(accentForeground(this.ctrl.theme.accent))
              .backgroundColor(this.ctrl.theme.accent)
              .onClick(() => this.submitSearch())
          }
        }.width('100%').layoutWeight(1).justifyContent(FlexAlign.Center).padding(24)
      } else if (this.ctrl.search.mode === 'people') {
        List({ scroller: this.listScroller }) {
          LazyForEach(this.ctrl.search.usersSource, (user: ProfileData) => {
            ListItem() {
              UserRowV2({
                user: user,
                onOpenProfile: (handle: string) => this.ctrl.openProfile(handle)
              })
            }
          }, (user: ProfileData) => user.handle.toLowerCase())

          if (this.ctrl.search.loadingMore) {
            ListItem() {
              Row({ space: 8 }) {
                LoadingProgress().width(18).height(18).color(this.ctrl.theme.accentInk)
                Text(ui('正在加载更多…', this.ctrl.theme.locale)).fontSize(13).fontColor(MUTED)
              }.width('100%').height(44).justifyContent(FlexAlign.Center)
            }
          }

          ListItem() {
            Row().width('100%').height(this.ctrl.theme.usesSideRail() ?
              (this.ctrl.theme.bottomInset + 20) :
              (this.ctrl.theme.tabHeight + this.ctrl.theme.bottomInset + 32))
          }
        }
        .width('100%')
        .constraintSize({
          maxWidth: this.ctrl.theme.usesSideRail() && !(this.ctrl.detail.open && this.ctrl.theme.usesSplitPane()) ? 820 : 9999
        })
        .layoutWeight(1)
        .cachedCount(6)
        .edgeEffect(EdgeEffect.Spring)
        .onScrollIndex((first: number, last: number) => {
          this.ctrl.onSearchScrollState(first, last);
        })
        .onReachEnd(() => {
          if (!this.ctrl.search.loading && this.ctrl.search.userCount > 0) {
            this.ctrl.loadMoreSearch();
          }
        })
      } else {
        List({ scroller: this.listScroller }) {
          LazyForEach(this.ctrl.search.postsSource, (post: PostData) => {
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
                onOpenPost: (p: PostData) => this.ctrl.openPost(p),
                onOpenQuote: (outer: PostData, quote: QuotedData) => this.ctrl.openQuotedPost(outer, quote),
                onOpenProfile: (handle: string) => this.ctrl.openProfile(handle),
                onOpenPhotos: (photos: string[], idx: number) => this.ctrl.openPhotos(photos, idx),
                onOpenVideo: (p: PostData) => this.ctrl.openVideo(p, this.ctrl.search.postsSource.all()),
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
          }, (post: PostData) => post.id + ':' + post.rev.toString())

          if (this.ctrl.search.loadingMore) {
            ListItem() {
              Row({ space: 8 }) {
                LoadingProgress().width(18).height(18).color(this.ctrl.theme.accentInk)
                Text(ui('正在加载更多…', this.ctrl.theme.locale)).fontSize(13).fontColor(MUTED)
              }.width('100%').height(44).justifyContent(FlexAlign.Center)
            }
          }

          ListItem() {
            Row().width('100%').height(this.ctrl.theme.usesSideRail() ?
              (this.ctrl.theme.bottomInset + 20) :
              (this.ctrl.theme.tabHeight + this.ctrl.theme.bottomInset + 32))
          }
        }
        .width('100%')
        .constraintSize({
          maxWidth: this.ctrl.theme.usesSideRail() && !(this.ctrl.detail.open && this.ctrl.theme.usesSplitPane()) ? 820 : 9999
        })
        .layoutWeight(1)
        .cachedCount(8)
        .edgeEffect(EdgeEffect.Spring)
        .onScrollIndex((first: number, last: number) => {
          this.ctrl.onSearchScrollState(first, last);
        })
        .onReachEnd(() => {
          if (!this.ctrl.search.loading && this.ctrl.search.postCount > 0) {
            this.ctrl.loadMoreSearch();
          }
        })
      }
    }
    .width('100%')
    .height('100%')
    .alignItems(HorizontalAlign.Center)
    .backgroundColor(PAPER)
  }
}
