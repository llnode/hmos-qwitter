import { AppController } from '../core/AppController';
import { PC_DECOR_HEIGHT_VP } from '../core/DisplayLayoutPolicy';
import { NotificationItem, NotificationKind } from '../core/NotificationsNormalizer';
import { accentForeground } from '../data/AppearancePreferences';
import { ui } from '../i18n/LanguageSettings';
import { imageAtSize } from '../web/XPage';
import { AvatarV2 } from './PostCardV2';

const INK: Resource = $r('app.color.ink');
const MUTED: Resource = $r('app.color.muted');
const PAPER: Resource = $r('app.color.paper');
const SOFT: Resource = $r('app.color.soft');
const RULE: Resource = $r('app.color.rule');

interface NotifyTab {
  index: number;
  label: string;
}

const NOTIFY_TABS: NotifyTab[] = [
  { index: 0, label: '全部' },
  { index: 1, label: '优先' },
  { index: 2, label: '提及' }
];

@ComponentV2
struct NotificationRowV2 {
  @Param @Require item: NotificationItem;
  @Param accentInk: string = '#1685C7';
  @Param onOpen: (item: NotificationItem) => void = () => {};

  private badgeIcon(kind: NotificationKind): Resource {
    if (kind === 'like') return $r('app.media.feed_liked');
    if (kind === 'repost') return $r('app.media.feed_repost');
    if (kind === 'reply' || kind === 'mention') return $r('app.media.feed_reply');
    if (kind === 'follow') return $r('app.media.menu_profile');
    return $r('app.media.nav_bell_filled');
  }

  private badgeColor(kind: NotificationKind): ResourceColor {
    if (kind === 'like') return '#F91880';
    if (kind === 'repost') return '#00BA7C';
    if (kind === 'follow' || kind === 'reply' || kind === 'mention') return this.accentInk;
    return this.accentInk;
  }

  build() {
    Row({ space: 12 }) {
      // Left action badge column
      Column() {
        Image(this.badgeIcon(this.item.kind))
          .width(20)
          .height(20)
          .fillColor(this.badgeColor(this.item.kind))
          .draggable(false)
      }
      .width(30)
      .padding({ top: 3 })
      .alignItems(HorizontalAlign.End)

      // Right notification body
      Column({ space: 6 }) {
        if (this.item.actorAvatars.length > 0) {
          Row({ space: 6 }) {
            ForEach(this.item.actorAvatars.slice(0, 4), (src: string, idx: number) => {
              AvatarV2({ src: src, diameter: 30 })
            }, (src: string, idx: number) => this.item.id + ':' + idx.toString() + ':' + src)
            Blank()
            if (this.item.time) {
              Text(this.item.time).fontSize(12).fontColor(MUTED)
            }
            if (this.item.unread) {
              Column().width(7).height(7).borderRadius(3.5).backgroundColor(this.accentInk)
            }
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
        }

        Row({ space: 6 }) {
          Text(this.item.headline)
            .fontSize(14)
            .fontWeight(this.item.unread ? FontWeight.Bold : FontWeight.Medium)
            .fontColor(INK)
            .lineHeight(20)
            .maxLines(3)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          if (this.item.actorAvatars.length === 0 && this.item.time) {
            Text(this.item.time).fontSize(12).fontColor(MUTED)
          }
          if (this.item.actorAvatars.length === 0 && this.item.unread) {
            Column().width(7).height(7).borderRadius(3.5).backgroundColor(this.accentInk)
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        if (this.item.body) {
          Text(this.item.body)
            .fontSize(14)
            .fontColor(this.item.kind === 'reply' || this.item.kind === 'mention' ? INK : MUTED)
            .lineHeight(20)
            .maxLines(4)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
        }

        if (this.item.mediaPreview) {
          Image(imageAtSize(this.item.mediaPreview, 'small'))
            .width(120)
            .height(72)
            .borderRadius(8)
            .objectFit(ImageFit.Cover)
            .backgroundColor(SOFT)
            .draggable(false)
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
    .onClick(() => this.onOpen(this.item))
  }
}

@ComponentV2
export struct NotificationsView {
  @Param @Require ctrl: AppController;
  @Param onOpenDrawer: () => void = () => {};
  private readonly scrollers: Scroller[] = [new Scroller(), new Scroller(), new Scroller()];

  private listMaxWidth(): number {
    return this.ctrl.theme.usesSideRail() && !(this.ctrl.detail.open && this.ctrl.theme.usesSplitPane()) ? 820 : 9999;
  }

  @Builder
  categoryListBody(idx: number) {
    if (this.ctrl.notifications.countFor(idx) === 0) {
      Column({ space: 12 }) {
        if (this.ctrl.notifications.isLoading(idx)) {
          LoadingProgress().width(30).height(30).color(this.ctrl.theme.accentInk)
          Text(ui('正在加载通知…', this.ctrl.theme.locale)).fontSize(14).fontColor(MUTED)
        } else {
          Text(this.ctrl.notifications.errorText || ui('暂无通知，下拉刷新', this.ctrl.theme.locale))
            .fontSize(14).fontColor(MUTED).textAlign(TextAlign.Center)
          Button(ui('重新加载', this.ctrl.theme.locale))
            .fontSize(13)
            .fontColor(accentForeground(this.ctrl.theme.accent))
            .backgroundColor(this.ctrl.theme.accent)
            .onClick(() => this.ctrl.refreshNotifications())
        }
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
      .padding(24)
    } else {
      // List is direct child of Refresh for reliable nested pull-to-refresh vs scroll gesture handoff.
      List({ scroller: this.scrollers[idx] }) {
        LazyForEach(this.ctrl.notifications.sources[idx], (item: NotificationItem) => {
          ListItem() {
            NotificationRowV2({
              item: item,
              accentInk: this.ctrl.theme.accentInk,
              onOpen: (n: NotificationItem) => this.ctrl.openNotificationItem(n)
            })
          }
          .width('100%')
          .constraintSize({ maxWidth: this.listMaxWidth() })
        }, (item: NotificationItem) => item.id + ':' + (item.unread ? '1' : '0') + ':' +
          item.headline.length.toString() + ':' + item.actorAvatars.length.toString())

        ListItem() {
          Column() {
            if (this.ctrl.notifications.loadingMore) {
              Row({ space: 8 }) {
                LoadingProgress().width(18).height(18).color(this.ctrl.theme.accentInk)
                Text(ui('正在加载更多…', this.ctrl.theme.locale)).fontSize(13).fontColor(MUTED)
              }.width('100%').height(44).justifyContent(FlexAlign.Center)
            }
            Row().width('100%').height(this.ctrl.theme.usesSideRail() ?
              (this.ctrl.theme.bottomInset + 20) :
              (this.ctrl.theme.bottomInset + this.ctrl.theme.tabHeight + 28))
          }
          .width('100%')
        }
        .width('100%')
        .constraintSize({ maxWidth: this.listMaxWidth() })
      }
      .width('100%')
      .height('100%')
      .alignListItem(ListItemAlign.Center)
      .cachedCount(4)
      .edgeEffect(EdgeEffect.Spring)
      .onScrollIndex((first: number, last: number) => {
        this.ctrl.onNotificationsScrollState(idx, first, last);
      })
      .onReachEnd(() => {
        if (!this.ctrl.notifications.isLoading(idx) && this.ctrl.notifications.countFor(idx) > 0) {
          this.ctrl.loadMoreNotifications(idx);
        }
      })
    }
  }

  @Builder
  categoryList(idx: number) {
    if (idx === 0) {
      Refresh({ refreshing: this.ctrl.notifications.refreshing0!! }) {
        this.categoryListBody(0)
      }
      .width('100%')
      .height('100%')
      .onRefreshing(() => {
        if (this.ctrl.notifications.categoryIndex === 0) this.ctrl.refreshNotifications();
      })
    } else if (idx === 1) {
      Refresh({ refreshing: this.ctrl.notifications.refreshing1!! }) {
        this.categoryListBody(1)
      }
      .width('100%')
      .height('100%')
      .onRefreshing(() => {
        if (this.ctrl.notifications.categoryIndex === 1) this.ctrl.refreshNotifications();
      })
    } else {
      Refresh({ refreshing: this.ctrl.notifications.refreshing2!! }) {
        this.categoryListBody(2)
      }
      .width('100%')
      .height('100%')
      .onRefreshing(() => {
        if (this.ctrl.notifications.categoryIndex === 2) this.ctrl.refreshNotifications();
      })
    }
  }

  build() {
    Column() {
      Column() {
        Stack({ alignContent: Alignment.Center }) {
          Text(ui('通知', this.ctrl.theme.locale))
            .fontSize(18)
            .fontWeight(FontWeight.Bold)
            .fontColor(INK)
          if (!this.ctrl.theme.usesSideRail()) {
            Row() {
              Row() {
                AvatarV2({ src: this.ctrl.sessionState.ownAvatar, diameter: 32 })
              }
              .padding({ left: 14, right: 10 })
              .onClick(() => this.onOpenDrawer())
              Blank()
            }
            .width('100%')
          }
        }
        .width('100%')
        .height(this.ctrl.theme.pcBorderless ? PC_DECOR_HEIGHT_VP : (this.ctrl.theme.compactLandscape() ? 38 : 46))
        .padding({
          right: this.ctrl.theme.pcRightAvoid(!(this.ctrl.detail.open && this.ctrl.theme.usesSplitPane()))
        })

        Row() {
          ForEach(NOTIFY_TABS, (tab: NotifyTab) => {
            Column({ space: 6 }) {
              Text(ui(tab.label, this.ctrl.theme.locale))
                .fontSize(15)
                .fontWeight(this.ctrl.notifications.categoryIndex === tab.index ? FontWeight.Bold : FontWeight.Medium)
                .fontColor(this.ctrl.notifications.categoryIndex === tab.index ? INK : MUTED)
              Column()
                .width(36)
                .height(3)
                .borderRadius(1.5)
                .backgroundColor(this.ctrl.notifications.categoryIndex === tab.index ? this.ctrl.theme.accentInk : Color.Transparent)
            }
            .layoutWeight(1)
            .height(40)
            .justifyContent(FlexAlign.End)
            .alignItems(HorizontalAlign.Center)
            .onClick(() => this.ctrl.openNotifications(tab.index, false))
          }, (tab: NotifyTab) => tab.index.toString())
        }
        .width('100%')
      }
      .width('100%')
      .padding({ top: this.ctrl.theme.statusInset })
      .backgroundColor(PAPER)
      .border({ width: { bottom: 0.7 }, color: RULE })

      Stack() {
        Column() {
          this.categoryList(0)
        }
        .width('100%')
        .height('100%')
        .visibility(this.ctrl.notifications.categoryIndex === 0 ? Visibility.Visible : Visibility.None)

        Column() {
          this.categoryList(1)
        }
        .width('100%')
        .height('100%')
        .visibility(this.ctrl.notifications.categoryIndex === 1 ? Visibility.Visible : Visibility.None)

        Column() {
          this.categoryList(2)
        }
        .width('100%')
        .height('100%')
        .visibility(this.ctrl.notifications.categoryIndex === 2 ? Visibility.Visible : Visibility.None)
      }
      .width('100%')
      .layoutWeight(1)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(PAPER)
  }
}
