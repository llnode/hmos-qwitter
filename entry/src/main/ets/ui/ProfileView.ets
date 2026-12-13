import { AppController, PostMenuKind } from '../core/AppController';
import { PostData, ProfileData, QuotedData } from '../core/FeedModels';
import { postDataToLegacyProfile } from '../core/LegacyBridge';
import { ProfileHeader } from '../components/ProfileHeader';
import { accentForeground } from '../data/AppearancePreferences';
import { ui } from '../i18n/LanguageSettings';
import { Profile } from '../web/XPage';
import { PostCardV2 } from './PostCardV2';

const INK: Resource = $r('app.color.ink');
const MUTED: Resource = $r('app.color.muted');
const PAPER: Resource = $r('app.color.paper');
const RULE: Resource = $r('app.color.rule');

@ComponentV2
export struct ProfileView {
  @Param @Require ctrl: AppController;
  private readonly listScroller: Scroller = new Scroller();
  private cachedProfileRef: ProfileData | null = null;
  private cachedLegacyProfile: Profile = new Profile();

  private legacyProfileFor(p: ProfileData): Profile {
    if (this.cachedProfileRef !== p) {
      this.cachedProfileRef = p;
      this.cachedLegacyProfile = postDataToLegacyProfile(p);
    }
    return this.cachedLegacyProfile;
  }

  @Computed
  get profileTargetKey(): string {
    return this.ctrl.profile.handle + ':' + this.ctrl.profile.activeTab;
  }

  @Monitor('profileTargetKey')
  onProfileTargetChanged(): void {
    try {
      this.listScroller.scrollToIndex(0, false);
    } catch (_) {}
  }

  private mediaFilterIndex(): number {
    if (this.ctrl.profile.mediaFilter === 'photos') return 1;
    if (this.ctrl.profile.mediaFilter === 'videos') return 2;
    return 0;
  }

  private applyMediaFilterIndex(idx: number): void {
    if (idx === 1) this.ctrl.setProfileMediaFilter('photos');
    else if (idx === 2) this.ctrl.setProfileMediaFilter('videos');
    else this.ctrl.setProfileMediaFilter('all');
  }

  build() {
    Column() {
      Row({ space: 12 }) {
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(20).fontColor([INK])
        }
        .width(40).height(40).backgroundColor(Color.Transparent)
        .accessibilityText(ui('返回', this.ctrl.theme.locale))
        .onClick(() => this.ctrl.closeProfile())

        Column({ space: 1 }) {
          Text(this.ctrl.profile.profile?.name || ('@' + this.ctrl.profile.handle))
            .fontSize(16).fontWeight(FontWeight.Bold).fontColor(INK).maxLines(1)
          Text('@' + this.ctrl.profile.handle)
            .fontSize(12).fontColor(MUTED).maxLines(1)
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      }
      .width('100%')
      .padding({
        left: 10,
        right: 14 + this.ctrl.theme.pcRightAvoid(!(this.ctrl.detail.open && this.ctrl.theme.usesSplitPane())),
        top: this.ctrl.theme.pcBorderless ? 8 : this.ctrl.theme.statusInset + 4,
        bottom: this.ctrl.theme.pcBorderless ? 8 : 6
      })
      .backgroundColor(PAPER)
      .border({ width: { bottom: 0.7 }, color: RULE })
      .alignItems(VerticalAlign.Center)

      Refresh({ refreshing: this.ctrl.profile.refreshing!! }) {
        List({ scroller: this.listScroller }) {
          if (this.ctrl.profile.profile) {
            ListItem() {
              ProfileHeader({
                profile: this.legacyProfileFor(this.ctrl.profile.profile!),
                own: this.ctrl.profile.handle.toLowerCase() === this.ctrl.sessionState.ownHandle.toLowerCase(),
                selectedTab: this.ctrl.profile.activeTab,
                mediaFilter: this.mediaFilterIndex(),
                onShare: () => this.ctrl.copyProfileLink(this.ctrl.profile.handle),
                onToggleFollow: () => this.ctrl.toggleProfileFollow(this.ctrl.profile.handle),
                onRelationAction: (kind: string) => this.ctrl.runProfileRelationAction(this.ctrl.profile.handle, kind),
                onWeb: (title: string, path: string) => this.ctrl.openWebSheet(title, path),
                onWebsite: (url: string) => this.ctrl.openWebSheet(ui('网页', this.ctrl.theme.locale), url),
                onTab: (tab: string) => this.ctrl.selectProfileTab(tab),
                onMediaFilter: (idx: number) => this.applyMediaFilterIndex(idx)
              })
            }
          }

          if (this.ctrl.profile.loading && this.ctrl.profile.postCount === 0) {
            ListItem() {
              Column() {
                LoadingProgress().width(28).height(28).color(this.ctrl.theme.accentInk)
              }.width('100%').padding(32).alignItems(HorizontalAlign.Center)
            }
          } else if (!this.ctrl.profile.loading && this.ctrl.profile.postCount === 0) {
            ListItem() {
              Column({ space: 10 }) {
                Text(this.ctrl.profile.errorText || ui('暂无内容', this.ctrl.theme.locale)).fontSize(14).fontColor(MUTED)
                if (this.ctrl.profile.errorText) {
                  Button(ui('重试', this.ctrl.theme.locale))
                    .fontSize(13)
                    .fontColor(accentForeground(this.ctrl.theme.accent))
                    .backgroundColor(this.ctrl.theme.accent)
                    .onClick(() => this.ctrl.reloadProfile())
                }
              }.width('100%').padding(32).alignItems(HorizontalAlign.Center)
            }
          }

          LazyForEach(this.ctrl.profile.postsSource, (post: PostData) => {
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
                onOpenVideo: (p: PostData) => this.ctrl.openVideo(p, this.ctrl.profile.postsSource.all()),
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

          if (this.ctrl.profile.loadingMore) {
            ListItem() {
              Row({ space: 8 }) {
                LoadingProgress().width(18).height(18).color(this.ctrl.theme.accentInk)
                Text(ui('正在加载更多…', this.ctrl.theme.locale)).fontSize(13).fontColor(MUTED)
              }.width('100%').height(44).justifyContent(FlexAlign.Center)
            }
          }

          ListItem() {
            Row().width('100%').height(this.ctrl.theme.bottomInset + 24)
          }
        }
        .width('100%')
        .height('100%')
        .cachedCount(8)
        .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
        .onScrollIndex((first: number, last: number) => {
          this.ctrl.onProfileScrollState(first, last);
        })
        .onReachEnd(() => {
          if (!this.ctrl.profile.loading && this.ctrl.profile.postCount > 0) {
            this.ctrl.loadMoreProfile();
          }
        })
      }
      .width('100%')
      .constraintSize({
        maxWidth: this.ctrl.theme.usesSideRail() && !(this.ctrl.detail.open && this.ctrl.theme.usesSplitPane()) ? 820 : 9999
      })
      .layoutWeight(1)
      .onRefreshing(() => this.ctrl.refreshProfile())
    }
    .width('100%')
    .height('100%')
    .alignItems(HorizontalAlign.Center)
    .backgroundColor(PAPER)
  }
}
