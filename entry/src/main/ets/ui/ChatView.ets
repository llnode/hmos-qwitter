import { pasteboard } from '@kit.BasicServicesKit';
import { AppController } from '../core/AppController';
import { PC_DECOR_HEIGHT_VP } from '../core/DisplayLayoutPolicy';
import {
  DmConversation,
  DmMessage,
  DmReaction,
  isJumboEmojiOnly,
  OFFICIAL_DM_QUICK_REACTIONS
} from '../core/DirectMessageNormalizer';
import { PostData } from '../core/FeedModels';
import { accentForeground } from '../data/AppearancePreferences';
import { ui } from '../i18n/LanguageSettings';
import { interceptHiddenChatWebRequest, passThroughWebResponse } from '../web/HiddenWebFilter';
import { selectPostAttachments } from '../web/PostComposerMedia';
import { imageAtSize, X_ORIGIN } from '../web/XPage';
import { AvatarV2 } from './PostCardV2';

const EXTENDED_DM_EMOJIS: string[] = [
  '❤️', '😂', '😮', '😢', '🔥', '👍', '👎', '🎉',
  '🙏', '💯', '🤔', '👏', '😍', '🥰', '😎', '🤯',
  '🥳', '🤝', '👀', '💪', '✨', '🫶', '💙', '💛',
  '💚', '💜', '🖤', '🤍', '🫡', '🚀', '🥂', '🌹',
  '😅', '😭', '😡', '😴', '🤗', '👌', '✌️', '⚡'
];

interface GroupedReaction {
  emoji: string;
  count: number;
  mine: boolean;
}

function groupReactions(list: DmReaction[]): GroupedReaction[] {
  if (!list || list.length === 0) return [];
  const order: GroupedReaction[] = [];
  const byEmoji = new Map<string, GroupedReaction>();
  for (let i = 0; i < list.length; i++) {
    const r = list[i];
    if (!r.emoji) continue;
    const existing = byEmoji.get(r.emoji);
    if (existing) {
      existing.count++;
      if (r.mine) existing.mine = true;
    } else {
      const g: GroupedReaction = { emoji: r.emoji, count: 1, mine: r.mine };
      byEmoji.set(r.emoji, g);
      order.push(g);
    }
  }
  return order;
}

const INK: Resource = $r('app.color.ink');
const MUTED: Resource = $r('app.color.muted');
const PAPER: Resource = $r('app.color.paper');
const SOFT: Resource = $r('app.color.soft');
const RULE: Resource = $r('app.color.rule');
const CHAT_OUT: Resource = $r('app.color.chat_outgoing');

@ComponentV2
struct DmConversationRowV2 {
  @Param @Require conv: DmConversation;
  @Param accentInk: string = '#1685C7';
  @Param onOpen: (conv: DmConversation) => void = () => {};

  build() {
    Row({ space: 12 }) {
      AvatarV2({ src: this.conv.avatar, diameter: 46 })

      Column({ space: 4 }) {
        Row({ space: 6 }) {
          Text(this.conv.title || '私信对话')
            .fontSize(15)
            .fontWeight(this.conv.unread ? FontWeight.Bold : FontWeight.Medium)
            .fontColor(INK)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .flexShrink(1)
          if (!this.conv.isGroup && this.conv.handle) {
            Text('@' + this.conv.handle)
              .fontSize(13)
              .fontColor(MUTED)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .flexShrink(1)
          }
          Blank()
          if (this.conv.time) {
            Text(this.conv.time).fontSize(12).fontColor(MUTED).flexShrink(0)
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        Row({ space: 8 }) {
          Text(this.conv.snippet || ' ')
            .fontSize(14)
            .fontColor(this.conv.unread ? INK : MUTED)
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          if (this.conv.unread) {
            Column().width(8).height(8).borderRadius(4).backgroundColor(this.accentInk)
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 12, bottom: 12 })
    .alignItems(VerticalAlign.Center)
    .backgroundColor(PAPER)
    .border({ width: { bottom: 0.7 }, color: RULE })
    .onClick(() => this.onOpen(this.conv))
  }
}

function isDefaultAvatarUrl(url: string): boolean {
  return !url || url.indexOf('default_profile_images/') >= 0;
}

@ComponentV2
struct DmMessageRowV2 {
  @Param @Require msg: DmMessage;
  @Param peerAvatar: string = '';
  @Param isGroup: boolean = false;
  @Param accentInk: string = '#1685C7';
  @Param locale: string = 'zh-Hans';
  @Param onOpenPhoto: (url: string) => void = () => {};
  @Param onOpenVideo: (msg: DmMessage) => void = () => {};
  @Param onOpenSharedTweet: (path: string) => void = () => {};
  @Param onOpenUrl: (url: string) => void = () => {};
  @Param onToggleReaction: (msg: DmMessage, emoji: string) => void = () => {};
  @Param onLongPressMessage: (msg: DmMessage) => void = () => {};

  private resolvedIncomingAvatar(): string {
    if (this.msg.senderAvatar && !isDefaultAvatarUrl(this.msg.senderAvatar)) {
      return this.msg.senderAvatar;
    }
    if (!this.isGroup && this.peerAvatar && !isDefaultAvatarUrl(this.peerAvatar)) {
      return this.peerAvatar;
    }
    return this.msg.senderAvatar || this.peerAvatar;
  }

  build() {
    Row({ space: 8 }) {
      if (this.msg.outgoing) {
        Blank()
      } else {
        AvatarV2({ src: this.resolvedIncomingAvatar(), diameter: 28 })
      }

      Column({ space: 4 }) {
        if (!this.msg.outgoing && this.isGroup && this.msg.senderName) {
          Text(this.msg.senderName)
            .fontSize(11.5)
            .fontWeight(FontWeight.Medium)
            .fontColor(MUTED)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .padding({ left: 4 })
        }

        // Quoted reply snippet
        if (this.msg.replyToText || this.msg.replyToSenderName) {
          Column({ space: 2 }) {
            if (this.msg.replyToSenderName) {
              Text(this.msg.replyToSenderName)
                .fontSize(11)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.accentInk)
                .maxLines(1)
            }
            if (this.msg.replyToText) {
              Text(this.msg.replyToText)
                .fontSize(12)
                .fontColor(MUTED)
                .maxLines(2)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
          }
          .alignItems(HorizontalAlign.Start)
          .padding({ left: 10, right: 10, top: 6, bottom: 6 })
          .borderRadius(10)
          .backgroundColor(SOFT)
          .border({ width: { left: 2.5 }, color: this.accentInk })
        }

        // Sticker attachment (transparent, frameless like official X stickers)
        if (this.msg.mediaUrl && this.msg.isSticker) {
          Image(this.msg.mediaUrl)
            .width(136)
            .height(136)
            .objectFit(ImageFit.Contain)
            .backgroundColor(Color.Transparent)
            .draggable(false)
            .accessibilityText(this.msg.stickerName || '贴纸')
            .onClick(() => this.onOpenPhoto(this.msg.mediaUrl))
            .gesture(LongPressGesture({ repeat: false }).onAction(() => this.onLongPressMessage(this.msg)))
        } else if (this.msg.mediaUrl) {
          Stack({ alignContent: Alignment.Center }) {
            Image(imageAtSize(this.msg.mediaUrl, 'medium'))
              .width(208)
              .constraintSize({ maxWidth: '100%' })
              .height(156)
              .borderRadius(14)
              .objectFit(ImageFit.Cover)
              .backgroundColor(SOFT)
              .draggable(false)
            if (this.msg.videoSources.length > 0) {
              Column() {
                SymbolGlyph($r('sys.symbol.play_fill')).fontSize(18).fontColor([Color.White])
              }
              .width(38).height(38).borderRadius(19).backgroundColor('#99000000')
              .justifyContent(FlexAlign.Center)
            }
            if (this.msg.isGif) {
              Text('GIF')
                .fontSize(10)
                .fontWeight(FontWeight.Bold)
                .fontColor(Color.White)
                .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                .borderRadius(5)
                .backgroundColor('#B3000000')
                .position({ left: 8, bottom: 8 })
            }
          }
          .onClick(() => {
            if (this.msg.videoSources.length > 0) this.onOpenVideo(this.msg);
            else this.onOpenPhoto(this.msg.mediaUrl);
          })
          .gesture(LongPressGesture({ repeat: false }).onAction(() => this.onLongPressMessage(this.msg)))
        }

        // Message text (Jumbo Emoji vs normal bubble)
        if (this.msg.text) {
          if (isJumboEmojiOnly(this.msg.text) && !this.msg.mediaUrl && !this.msg.cardTitle) {
            Text(this.msg.text)
              .fontSize(38)
              .lineHeight(46)
              .padding({ left: 4, right: 4, top: 2, bottom: 2 })
              .opacity(this.msg.pending ? 0.65 : 1)
              .gesture(LongPressGesture({ repeat: false }).onAction(() => this.onLongPressMessage(this.msg)))
          } else {
            Text(this.msg.text)
              .fontSize(15)
              .fontColor(INK)
              .lineHeight(21)
              .padding({ left: 12, right: 12, top: 8, bottom: 8 })
              .borderRadius(16)
              .backgroundColor(this.msg.outgoing ? CHAT_OUT : SOFT)
              .opacity(this.msg.pending ? 0.65 : 1)
              .gesture(LongPressGesture({ repeat: false }).onAction(() => this.onLongPressMessage(this.msg)))
          }
        }

        // Rich link preview card
        if (this.msg.cardTitle || this.msg.cardUrl) {
          Column({ space: 3 }) {
            if (this.msg.cardDomain) {
              Text(this.msg.cardDomain)
                .fontSize(11)
                .fontColor(MUTED)
                .maxLines(1)
            }
            if (this.msg.cardTitle) {
              Text(this.msg.cardTitle)
                .fontSize(14)
                .fontWeight(FontWeight.Medium)
                .fontColor(INK)
                .maxLines(2)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            if (this.msg.cardDescription) {
              Text(this.msg.cardDescription)
                .fontSize(12)
                .fontColor(MUTED)
                .maxLines(2)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .padding({ left: 11, right: 11, top: 8, bottom: 8 })
          .borderRadius(12)
          .backgroundColor(SOFT)
          .border({ width: 0.7, color: RULE })
          .onClick(() => {
            if (this.msg.cardUrl) this.onOpenUrl(this.msg.cardUrl);
          })
          .gesture(LongPressGesture({ repeat: false }).onAction(() => this.onLongPressMessage(this.msg)))
        }

        if (this.msg.sharedTweetPath) {
          Row({ space: 6 }) {
            Text(ui('查看分享的帖子', this.locale))
              .fontSize(13)
              .fontColor(this.accentInk)
          }
          .padding({ left: 10, right: 10, top: 6, bottom: 6 })
          .borderRadius(10)
          .backgroundColor(SOFT)
          .onClick(() => this.onOpenSharedTweet(this.msg.sharedTweetPath))
        }

        // Official X DM Reactions pills (tap any pill to toggle your reaction!)
        if (this.msg.reactions && this.msg.reactions.length > 0) {
          Flex({ wrap: FlexWrap.Wrap, justifyContent: this.msg.outgoing ? FlexAlign.End : FlexAlign.Start }) {
            ForEach(groupReactions(this.msg.reactions), (g: GroupedReaction) => {
              Row({ space: 3 }) {
                Text(g.emoji).fontSize(14)
                if (g.count > 1) {
                  Text(g.count.toString())
                    .fontSize(11)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(g.mine ? this.accentInk : MUTED)
                }
              }
              .padding({ left: 7, right: 7, top: 3, bottom: 3 })
              .margin({ right: 4, top: 2 })
              .borderRadius(12)
              .backgroundColor(g.mine ? CHAT_OUT : SOFT)
              .border({ width: g.mine ? 1 : 0.7, color: g.mine ? this.accentInk : RULE })
              .onClick(() => this.onToggleReaction(this.msg, g.emoji))
            }, (g: GroupedReaction) => g.emoji + ':' + g.count.toString() + ':' + (g.mine ? '1' : '0'))
          }
          .margin({ top: 1 })
        }

        if (this.msg.time || this.msg.edited) {
          Row({ space: 4 }) {
            if (this.msg.edited) {
              Text(ui('已编辑', this.locale)).fontSize(10.5).fontColor(MUTED)
            }
            if (this.msg.time) {
              Text(this.msg.time).fontSize(11).fontColor(MUTED)
            }
          }
          .padding({ left: 4, right: 4 })
        }
      }
      .constraintSize({ maxWidth: '78%' })
      .alignItems(this.msg.outgoing ? HorizontalAlign.End : HorizontalAlign.Start)

      if (!this.msg.outgoing) {
        Blank()
      }
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 5, bottom: 5 })
    .alignItems(VerticalAlign.Bottom)
  }
}

/**
 * Dedicated on-demand Private Messages (DM / XChat) View.
 * - Native DM composer with keyboard avoidance + optimistic message bubbles.
 * - Preserves native scroll state across interactive WebView toggles (Visibility.None instead of unmount).
 * - Adapts to responsive 2-column master-detail split layout on wide/car screens.
 */
let nextChatMountId: number = 1;

@ComponentV2
export struct ChatView {
  @Param @Require ctrl: AppController;
  @Param onOpenDrawer: () => void = () => {};
  @Local private draftMessage: string = '';
  @Local private replyingTo: DmMessage | null = null;
  @Local private actionMessage: DmMessage | null = null;
  @Local private showAllReactionEmojis: boolean = false;
  @Local private showEmojiPanel: boolean = false;
  @Local private unlockSheetOpen: boolean = false;
  @Local private unlockPinInput: string = '';
  @Local private unlockErrorText: string = '';
  @Local private pickingMedia: boolean = false;
  private readonly listScroller: Scroller = new Scroller();
  private readonly msgScroller: Scroller = new Scroller();
  private readonly mountId: number = nextChatMountId++;
  private readonly initialWebSrc: string = X_ORIGIN + '/messages';
  private scrollTimer: number = -1;

  aboutToAppear(): void {
    this.ctrl.onChatViewAppear(this.mountId);
  }

  aboutToDisappear(): void {
    if (this.scrollTimer >= 0) {
      clearTimeout(this.scrollTimer);
      this.scrollTimer = -1;
    }
    this.ctrl.onChatViewDisappear(this.mountId);
  }

  @Computed
  get activeConvId(): string {
    return this.ctrl.chat.activeConversation ? this.ctrl.chat.activeConversation.id : '';
  }

  @Monitor('activeConvId')
  onActiveConvChanged(): void {
    this.draftMessage = '';
    this.replyingTo = null;
    this.actionMessage = null;
    this.showEmojiPanel = false;
    this.showAllReactionEmojis = false;
  }

  @Computed
  get activeMsgWatchKey(): string {
    const id = this.ctrl.chat.activeConversation ? this.ctrl.chat.activeConversation.id : '';
    const count = this.ctrl.chat.messageCount;
    const last = count > 0 ? this.ctrl.chat.messagesSource.getData(count - 1) : undefined;
    // Key on conversation + newest (last) message ID so prepending older history at the top
    // does NOT slam scroll position back down to the bottom!
    return id + ':' + (last ? last.id + (last.pending ? ':p' : '') : '');
  }

  @Monitor('activeMsgWatchKey')
  onMessagesChanged(): void {
    if (this.ctrl.chat.activeConversation && this.ctrl.chat.messageCount > 0) {
      if (this.scrollTimer >= 0) clearTimeout(this.scrollTimer);
      this.scrollTimer = setTimeout(() => {
        this.scrollTimer = -1;
        try {
          this.msgScroller.scrollEdge(Edge.Bottom);
        } catch (_) {}
      }, 30);
    }
  }

  private openUnlockSheet(): void {
    this.unlockPinInput = '';
    this.unlockErrorText = '';
    this.unlockSheetOpen = true;
  }

  private async submitUnlockPin(): Promise<void> {
    if (this.ctrl.chat.e2eeUnlocking) return;
    const pin = this.unlockPinInput.trim();
    if (!pin) {
      this.unlockErrorText = ui('请输入加密私信 PIN', this.ctrl.theme.locale);
      return;
    }
    this.unlockErrorText = '';
    const err = await this.ctrl.unlockChatE2ee(pin);
    if (!err) {
      this.unlockPinInput = '';
      this.unlockErrorText = '';
      this.unlockSheetOpen = false;
    } else {
      this.unlockErrorText = err;
    }
  }

  private async pickAndSendMedia(): Promise<void> {
    if (!this.ctrl.theme.bridgeActive || this.pickingMedia || this.ctrl.chat.sending || !this.ctrl.chat.activeConversation) {
      return;
    }
    this.pickingMedia = true;
    try {
      const picked = await selectPostAttachments(1);
      if (!picked || picked.length === 0) return;
      const caption = this.draftMessage.trim();
      const replyTarget = this.replyingTo;
      this.draftMessage = '';
      this.replyingTo = null;
      this.showEmojiPanel = false;
      const ok = await this.ctrl.sendChatMediaAttachment(picked[0], caption, replyTarget);
      if (!ok && caption && !this.draftMessage) {
        this.draftMessage = caption;
        this.replyingTo = replyTarget;
      }
    } catch (err) {
      const msg = (err as Error)?.message || '';
      if (msg && !msg.includes('cancel')) {
        this.ctrl.showToast(ui('选择媒体失败，请重试', this.ctrl.theme.locale));
      }
    } finally {
      this.pickingMedia = false;
    }
  }

  private async submitDraft(): Promise<void> {
    const text = this.draftMessage.trim();
    const convId = this.ctrl.chat.activeConversation?.id || '';
    if (!text || !convId || this.ctrl.chat.sending) return;
    const replyTarget = this.replyingTo;
    this.draftMessage = '';
    this.replyingTo = null;
    this.showEmojiPanel = false;
    const ok = await this.ctrl.sendChatMessage(text, replyTarget);
    if (!ok && !this.draftMessage && this.ctrl.chat.activeConversation?.id === convId) {
      this.draftMessage = text;
      this.replyingTo = replyTarget;
    }
  }

  private copyMessageText(msg: DmMessage): void {
    const content = (msg.text || msg.cardUrl || '').trim();
    if (!content) return;
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, content);
      pasteboard.getSystemPasteboard().setData(data).then(() => {
        this.ctrl.showToast(ui('已复制', this.ctrl.theme.locale));
      }).catch(() => {});
    } catch (_) {}
  }

  private openDmVideo(msg: DmMessage): void {
    if (!msg.videoSources.length) return;
    const stub = new PostData();
    stub.id = 'dm-' + msg.id;
    stub.name = msg.senderName || this.ctrl.chat.activeConversation?.title || '';
    stub.handle = msg.senderHandle || this.ctrl.chat.activeConversation?.handle || '';
    stub.avatar = msg.senderAvatar || this.ctrl.chat.activeConversation?.avatar || '';
    stub.body = msg.text;
    stub.video = true;
    stub.videoPoster = msg.mediaUrl;
    stub.videoSources = msg.videoSources.slice();
    stub.finalizeTokens();
    this.ctrl.openVideo(stub, [stub]);
  }

  @Builder
  conversationListPane() {
    Column() {
      Stack({ alignContent: Alignment.Center }) {
        Text('私信').fontSize(18).fontWeight(FontWeight.Bold).fontColor(INK)
        Row() {
          if (!this.ctrl.theme.usesSideRail()) {
            Row() {
              AvatarV2({ src: this.ctrl.sessionState.ownAvatar, diameter: 32 })
            }
            .padding({ left: 14, right: 10 })
            .onClick(() => this.onOpenDrawer())
          }

          Blank()

          if (this.ctrl.theme.bridgeActive) {
            Text(this.ctrl.chat.e2eeUnlocked ? ui('已解锁', this.ctrl.theme.locale) : ui('加密解锁', this.ctrl.theme.locale))
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.ctrl.chat.e2eeUnlocked ? '#00BA7C' : this.ctrl.theme.accentInk)
              .padding({
                left: 10,
                right: 14 + this.ctrl.theme.pcRightAvoid(!this.ctrl.theme.usesSideRail()),
                top: 6,
                bottom: 6
              })
              .onClick(() => this.openUnlockSheet())
          } else {
            Text('实时模式')
              .fontSize(13)
              .fontColor(this.ctrl.theme.accentInk)
              .padding({
                left: 10,
                right: 14 + this.ctrl.theme.pcRightAvoid(!this.ctrl.theme.usesSideRail()),
                top: 6,
                bottom: 6
              })
              .onClick(() => this.ctrl.toggleChatInteractiveWeb(true))
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      }
      .width('100%')
      .height((this.ctrl.theme.pcBorderless ? PC_DECOR_HEIGHT_VP : (this.ctrl.theme.compactLandscape() ? 40 : 48)) + this.ctrl.theme.statusInset)
      .padding({ top: this.ctrl.theme.statusInset })
      .backgroundColor(PAPER)
      .border({ width: { bottom: 0.7 }, color: RULE })

      if (this.ctrl.theme.bridgeActive && !this.ctrl.chat.e2eeUnlocked) {
        Row({ space: 8 }) {
          Text('🔒').fontSize(15)
          Column({ space: 2 }) {
            Text(ui('加密私信尚未解锁', this.ctrl.theme.locale))
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor(INK)
            Text(ui('点击上报 XChat PIN 给云端，自动同步加密会话', this.ctrl.theme.locale))
              .fontSize(11.5)
              .fontColor(MUTED)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)

          Text(ui('去解锁', this.ctrl.theme.locale))
            .fontSize(12.5)
            .fontWeight(FontWeight.Medium)
            .fontColor(accentForeground(this.ctrl.theme.accent))
            .backgroundColor(this.ctrl.theme.accent)
            .padding({ left: 10, right: 10, top: 5, bottom: 5 })
            .borderRadius(12)
        }
        .width('100%')
        .padding({ left: 14, right: 14, top: 9, bottom: 9 })
        .backgroundColor(SOFT)
        .border({ width: { bottom: 0.7 }, color: RULE })
        .alignItems(VerticalAlign.Center)
        .onClick(() => this.openUnlockSheet())
      }

      Refresh({ refreshing: this.ctrl.chat.refreshing!! }) {
        if (this.ctrl.chat.conversationCount === 0) {
          Column({ space: 12 }) {
            if (this.ctrl.chat.loading) {
              LoadingProgress().width(30).height(30).color(this.ctrl.theme.accentInk)
              Text('正在加载私信列表…').fontSize(14).fontColor(MUTED)
            } else if (this.ctrl.chat.locked) {
              Text('私信已开启端到端加密，需要解锁 PIN').fontSize(14).fontColor(MUTED)
              Button('解锁加密私信')
                .fontSize(14)
                .fontColor(accentForeground(this.ctrl.theme.accent))
                .backgroundColor(this.ctrl.theme.accent)
                .onClick(() => {
                  if (this.ctrl.theme.bridgeActive) this.openUnlockSheet();
                  else this.ctrl.toggleChatInteractiveWeb(true);
                })
            } else {
              Text(this.ctrl.chat.errorText || '暂无私信会话').fontSize(14).fontColor(MUTED)
              Row({ space: 10 }) {
                Button('重试')
                  .fontSize(13).backgroundColor(SOFT).fontColor(INK)
                  .onClick(() => this.ctrl.refreshChat())
                Button(this.ctrl.theme.bridgeActive ? ui('解锁加密私信', this.ctrl.theme.locale) : '打开实时私信')
                  .fontSize(13)
                  .fontColor(accentForeground(this.ctrl.theme.accent))
                  .backgroundColor(this.ctrl.theme.accent)
                  .onClick(() => {
                    if (this.ctrl.theme.bridgeActive) this.openUnlockSheet();
                    else this.ctrl.toggleChatInteractiveWeb(true);
                  })
              }
            }
          }
          .width('100%').height('100%').justifyContent(FlexAlign.Center).padding(24)
        } else {
          List({ scroller: this.listScroller }) {
            LazyForEach(this.ctrl.chat.conversationsSource, (conv: DmConversation) => {
              ListItem() {
                DmConversationRowV2({
                  conv: conv,
                  accentInk: this.ctrl.theme.accentInk,
                  onOpen: (c: DmConversation) => this.ctrl.openChatConversation(c)
                })
              }
            }, (conv: DmConversation) => conv.id + ':' + conv.sortTimestampMs.toString() + ':' +
              (conv.unread ? '1' : '0') + ':' + conv.avatar + ':' + conv.handle + ':' + conv.title + ':' +
              conv.time + ':' + conv.snippet)

            ListItem() {
              Row().width('100%').height(this.ctrl.theme.usesSideRail() ?
                (this.ctrl.theme.bottomInset + 20) :
                (this.ctrl.theme.bottomInset + this.ctrl.theme.tabHeight + 28))
            }
          }
          .width('100%')
          .height('100%')
          .cachedCount(4)
          .edgeEffect(EdgeEffect.Spring)
          .onReachEnd(() => this.ctrl.loadMoreChatConversations())
        }
      }
      .width('100%')
      .layoutWeight(1)
      .onRefreshing(() => this.ctrl.refreshChatList())
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  conversationDetailPane() {
    Column() {
      if (this.ctrl.chat.activeConversation) {
        Row({ space: 10 }) {
          if (!this.ctrl.theme.usesSideRail()) {
            Button({ type: ButtonType.Circle }) {
              SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(20).fontColor([INK])
            }
            .width(40).height(40).backgroundColor(Color.Transparent)
            .accessibilityText(ui('返回', this.ctrl.theme.locale))
            .onClick(() => this.ctrl.closeChatConversation())
          }

          Row({ space: 8 }) {
            AvatarV2({ src: this.ctrl.chat.activeConversation!.avatar, diameter: 30 })
            Column({ space: 1 }) {
              Text(this.ctrl.chat.activeConversation!.title || ui('私信', this.ctrl.theme.locale))
                .fontSize(15.5).fontWeight(FontWeight.Bold).fontColor(INK)
                .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              if (!this.ctrl.chat.activeConversation!.isGroup && this.ctrl.chat.activeConversation!.handle) {
                Text('@' + this.ctrl.chat.activeConversation!.handle)
                  .fontSize(11.5).fontColor(MUTED)
                  .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
              }
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
          }
          .layoutWeight(1)
          .alignItems(VerticalAlign.Center)
          .onClick(() => {
            const handle = this.ctrl.chat.activeConversation?.handle || '';
            if (handle) this.ctrl.openProfile(handle);
          })

          if (this.ctrl.theme.bridgeActive) {
            if (!this.ctrl.chat.e2eeUnlocked) {
              Button(ui('加密解锁', this.ctrl.theme.locale))
                .fontSize(12).height(34)
                .fontColor(accentForeground(this.ctrl.theme.accent))
                .backgroundColor(this.ctrl.theme.accent)
                .onClick(() => this.openUnlockSheet())
            } else {
              Button(ui('刷新', this.ctrl.theme.locale))
                .fontSize(12).height(34)
                .fontColor(INK)
                .backgroundColor(SOFT)
                .onClick(() => this.ctrl.refreshChat())
            }
          } else {
            Button(ui('实时聊天', this.ctrl.theme.locale))
              .fontSize(12).height(34)
              .fontColor(accentForeground(this.ctrl.theme.accent))
              .backgroundColor(this.ctrl.theme.accent)
              .onClick(() => this.ctrl.toggleChatInteractiveWeb(true))
          }
        }
        .width('100%')
        .constraintSize({ minHeight: this.ctrl.theme.pcBorderless ? PC_DECOR_HEIGHT_VP : 0 })
        .padding({
          left: this.ctrl.theme.usesSideRail() ? 14 : 8,
          right: 14 + this.ctrl.theme.pcRightAvoid(!(this.ctrl.detail.open && this.ctrl.theme.usesSplitPane())),
          top: this.ctrl.theme.pcBorderless ? 8 : this.ctrl.theme.statusInset + 4,
          bottom: 8
        })
        .backgroundColor(PAPER)
        .border({ width: { bottom: 0.7 }, color: RULE })
        .alignItems(VerticalAlign.Center)

        if (this.ctrl.chat.messageCount === 0) {
          Column({ space: 12 }) {
            if (this.ctrl.chat.messagesLoading) {
              LoadingProgress().width(28).height(28).color(this.ctrl.theme.accentInk)
              Text(ui('正在加载私信记录…', this.ctrl.theme.locale)).fontSize(14).fontColor(MUTED)
            } else {
              Text(ui(this.ctrl.chat.locked ? '需要输入 X 加密私信 PIN 解锁' : '暂无消息记录', this.ctrl.theme.locale))
                .fontSize(14).fontColor(MUTED)
              Button(ui(this.ctrl.chat.locked ? '解锁加密私信' : (this.ctrl.theme.bridgeActive ? '刷新消息' : '打开实时对话'), this.ctrl.theme.locale))
                .fontSize(13)
                .fontColor(accentForeground(this.ctrl.theme.accent))
                .backgroundColor(this.ctrl.theme.accent)
                .onClick(() => {
                  if (this.ctrl.theme.bridgeActive) {
                    if (this.ctrl.chat.locked) this.openUnlockSheet();
                    else this.ctrl.refreshChat();
                  } else {
                    this.ctrl.toggleChatInteractiveWeb(true);
                  }
                })
            }
          }
          .width('100%').layoutWeight(1).justifyContent(FlexAlign.Center)
        } else {
          List({ scroller: this.msgScroller }) {
            if (this.ctrl.chat.backfillInProgress) {
              ListItem() {
                Row({ space: 6 }) {
                  LoadingProgress().width(14).height(14).color(this.ctrl.theme.accentInk)
                  Text(ui('正在后台同步全部历史消息', this.ctrl.theme.locale) +
                    (this.ctrl.chat.totalCachedMessages > 0 ? `（已缓存 ${this.ctrl.chat.totalCachedMessages} 条）…` : '…'))
                    .fontSize(11.5)
                    .fontColor(MUTED)
                }
                .width('100%')
                .padding({ top: 8, bottom: 2 })
                .justifyContent(FlexAlign.Center)
              }
            }

            if (this.ctrl.chat.hasOlderMessages || this.ctrl.chat.loadingOlderMessages) {
              ListItem() {
                Row({ space: 8 }) {
                  if (this.ctrl.chat.loadingOlderMessages) {
                    LoadingProgress().width(16).height(16).color(this.ctrl.theme.accentInk)
                    Text(ui('正在加载更早消息…', this.ctrl.theme.locale)).fontSize(12).fontColor(MUTED)
                  } else {
                    Text(ui('加载更早消息', this.ctrl.theme.locale) +
                      (this.ctrl.theme.bridgeActive && this.ctrl.chat.totalCachedMessages > this.ctrl.chat.messageCount
                        ? `（云端已缓存 ${this.ctrl.chat.totalCachedMessages} 条）` : ''))
                      .fontSize(13)
                      .fontColor(this.ctrl.theme.accentInk)
                      .padding({ left: 14, right: 14, top: 6, bottom: 6 })
                      .borderRadius(14)
                      .backgroundColor(SOFT)
                      .onClick(() => this.ctrl.loadOlderChatMessages())
                  }
                }
                .width('100%')
                .padding({ top: 8, bottom: 6 })
                .justifyContent(FlexAlign.Center)
              }
            } else if (this.ctrl.theme.bridgeActive && this.ctrl.chat.fullySynced && this.ctrl.chat.messageCount > 0) {
              ListItem() {
                Row() {
                  Text(ui('已同步全部历史消息', this.ctrl.theme.locale) +
                    `（共 ${Math.max(this.ctrl.chat.totalCachedMessages, this.ctrl.chat.messageCount)} 条）`)
                    .fontSize(11.5)
                    .fontColor(MUTED)
                }
                .width('100%')
                .padding({ top: 10, bottom: 6 })
                .justifyContent(FlexAlign.Center)
              }
            }

            LazyForEach(this.ctrl.chat.messagesSource, (msg: DmMessage) => {
              ListItem() {
                DmMessageRowV2({
                  msg: msg,
                  peerAvatar: this.ctrl.chat.activeConversation ? this.ctrl.chat.activeConversation!.avatar : '',
                  isGroup: this.ctrl.chat.activeConversation ? this.ctrl.chat.activeConversation!.isGroup : false,
                  accentInk: this.ctrl.theme.accentInk,
                  locale: this.ctrl.theme.locale,
                  onOpenPhoto: (url: string) => this.ctrl.openPhotos([url], 0),
                  onOpenVideo: (m: DmMessage) => this.openDmVideo(m),
                  onOpenSharedTweet: (path: string) => this.ctrl.openBodyLink(X_ORIGIN + path),
                  onOpenUrl: (url: string) => this.ctrl.openBodyLink(url),
                  onToggleReaction: (m: DmMessage, emoji: string) => {
                    this.ctrl.toggleChatReaction(m, emoji);
                  },
                  onLongPressMessage: (m: DmMessage) => {
                    this.actionMessage = m;
                    this.showAllReactionEmojis = false;
                  }
                })
              }
            }, (msg: DmMessage) => msg.id + (msg.pending ? ':p' : '') + ':' +
              msg.reactions.map((r: DmReaction) => r.emoji + (r.mine ? '*' : '')).join(',') + ':' +
              (msg.senderAvatar || (this.ctrl.chat.activeConversation ? this.ctrl.chat.activeConversation!.avatar : '')))

            ListItem() {
              Row().width('100%').height(16)
            }
          }
          .width('100%')
          .layoutWeight(1)
          .cachedCount(6)
          .edgeEffect(EdgeEffect.Spring)
          .onReachStart(() => {
            if (this.ctrl.chat.hasOlderMessages && !this.ctrl.chat.loadingOlderMessages &&
                !this.ctrl.chat.messagesLoading && this.ctrl.chat.messageCount >= 4) {
              this.ctrl.loadOlderChatMessages();
            }
          })
        }

        // Quoted reply bar above composer
        if (this.replyingTo) {
          Row({ space: 8 }) {
            Column({ space: 2 }) {
              Text(ui('回复', this.ctrl.theme.locale) + ' ' +
                (this.replyingTo!.outgoing ? ui('自己', this.ctrl.theme.locale) : (this.replyingTo!.senderName || this.ctrl.chat.activeConversation!.title)))
                .fontSize(12).fontWeight(FontWeight.Medium).fontColor(this.ctrl.theme.accentInk)
              Text(this.replyingTo!.text || (this.replyingTo!.isSticker ? '[贴纸]' : '[媒体]'))
                .fontSize(12).fontColor(MUTED).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)
            Button({ type: ButtonType.Circle }) {
              SymbolGlyph($r('sys.symbol.xmark')).fontSize(14).fontColor([MUTED])
            }
            .width(28).height(28).backgroundColor(Color.Transparent)
            .onClick(() => { this.replyingTo = null; })
          }
          .width('100%')
          .padding({ left: 14, right: 10, top: 7, bottom: 7 })
          .backgroundColor(SOFT)
          .border({ width: { top: 0.7 }, color: RULE })
        }

        // Native DM input composer (with Emoji picker & reply support)
        Column() {
          Row({ space: 8 }) {
            Button({ type: ButtonType.Circle }) {
              Text(this.showEmojiPanel ? '⌨️' : '😊').fontSize(18)
            }
            .width(38).height(38).backgroundColor(SOFT)
            .accessibilityText(ui('表情', this.ctrl.theme.locale))
            .onClick(() => { this.showEmojiPanel = !this.showEmojiPanel; })

            if (this.ctrl.theme.bridgeActive) {
              Button({ type: ButtonType.Circle }) {
                SymbolGlyph($r('sys.symbol.picture')).fontSize(18).fontColor([this.ctrl.theme.accentInk])
              }
              .width(38).height(38).backgroundColor(SOFT)
              .enabled(!this.pickingMedia && !this.ctrl.chat.sending)
              .opacity(this.pickingMedia || this.ctrl.chat.sending ? 0.45 : 1)
              .accessibilityText(ui('图片/视频', this.ctrl.theme.locale))
              .onClick(() => { this.pickAndSendMedia(); })
            }

            TextInput({ text: this.draftMessage, placeholder: ui('发送私信…', this.ctrl.theme.locale) })
              .layoutWeight(1)
              .height(40)
              .fontSize(14)
              .fontColor(INK)
              .placeholderColor(MUTED)
              .backgroundColor(SOFT)
              .borderRadius(20)
              .padding({ left: 14, right: 14 })
              .enterKeyType(EnterKeyType.Send)
              .enabled(!this.ctrl.chat.sending)
              .onFocus(() => { this.showEmojiPanel = false; })
              .onChange((val: string) => { this.draftMessage = val; })
              .onSubmit(() => { this.submitDraft(); })

            Button(ui('发送', this.ctrl.theme.locale), { type: ButtonType.Capsule })
              .height(40)
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor(accentForeground(this.ctrl.theme.accent))
              .backgroundColor(this.ctrl.theme.accent)
              .enabled(this.draftMessage.trim().length > 0 && !this.ctrl.chat.sending)
              .opacity(this.draftMessage.trim().length > 0 && !this.ctrl.chat.sending ? 1 : 0.45)
              .onClick(() => { this.submitDraft(); })
          }
          .width('100%')
          .padding({ left: 12, right: 12, top: 8, bottom: this.showEmojiPanel ? 8 : Math.max(this.ctrl.theme.bottomInset, this.ctrl.theme.keyboardInset) + 8 })

          if (this.showEmojiPanel) {
            Grid() {
              ForEach(EXTENDED_DM_EMOJIS, (emoji: string) => {
                GridItem() {
                  Text(emoji)
                    .fontSize(24)
                    .width('100%')
                    .height(40)
                    .textAlign(TextAlign.Center)
                    .onClick(() => {
                      this.draftMessage = this.draftMessage + emoji;
                    })
                }
              }, (emoji: string) => emoji)
            }
            .columnsTemplate('1fr 1fr 1fr 1fr 1fr 1fr 1fr 1fr')
            .rowsGap(4)
            .width('100%')
            .height(210)
            .padding({ left: 8, right: 8, bottom: this.ctrl.theme.bottomInset + 8 })
          }
        }
        .width('100%')
        .backgroundColor(PAPER)
        .border({ width: { top: 0.7 }, color: RULE })
      } else {
        Column({ space: 10 }) {
          Text(ui('选择左侧私信会话开始阅读', this.ctrl.theme.locale)).fontSize(15).fontColor(MUTED)
          if (this.ctrl.theme.bridgeActive) {
            if (!this.ctrl.chat.e2eeUnlocked) {
              Button(ui('解锁加密私信', this.ctrl.theme.locale))
                .fontSize(13)
                .fontColor(accentForeground(this.ctrl.theme.accent))
                .backgroundColor(this.ctrl.theme.accent)
                .onClick(() => this.openUnlockSheet())
            }
          } else {
            Button(ui('打开实时私信', this.ctrl.theme.locale))
              .fontSize(13)
              .fontColor(accentForeground(this.ctrl.theme.accent))
              .backgroundColor(this.ctrl.theme.accent)
              .onClick(() => this.ctrl.toggleChatInteractiveWeb(true))
          }
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
      }
    }
    .width('100%')
    .height('100%')
  }

  build() {
    Stack({ alignContent: Alignment.Top }) {
      Column() {
        if (this.ctrl.chat.interactiveWeb) {
          Row({ space: 10 }) {
            Button({ type: ButtonType.Circle }) {
              SymbolGlyph($r('sys.symbol.chevron_left')).fontSize(20).fontColor([INK])
            }
            .width(40).height(40).backgroundColor(Color.Transparent)
            .accessibilityText(ui('返回', this.ctrl.theme.locale))
            .onClick(() => this.ctrl.toggleChatInteractiveWeb(false))

            Text(this.ctrl.chat.activeConversation ? this.ctrl.chat.activeConversation!.title : ui('私信（实时网页）', this.ctrl.theme.locale))
              .fontSize(16).fontWeight(FontWeight.Bold).fontColor(INK).layoutWeight(1).maxLines(1)

            Button(ui('返回原生', this.ctrl.theme.locale))
              .fontSize(12).height(34)
              .fontColor(accentForeground(this.ctrl.theme.accent))
              .backgroundColor(this.ctrl.theme.accent)
              .onClick(() => this.ctrl.toggleChatInteractiveWeb(false))
          }
          .width('100%')
          .padding({
            left: 8,
            right: 14 + this.ctrl.theme.pcRightAvoid(!(this.ctrl.detail.open && this.ctrl.theme.usesSplitPane())),
            top: this.ctrl.theme.pcBorderless ? 8 : this.ctrl.theme.statusInset + 4,
            bottom: this.ctrl.theme.pcBorderless ? 8 : 6
          })
          .backgroundColor(PAPER)
          .border({ width: { bottom: 0.7 }, color: RULE })
          .alignItems(VerticalAlign.Center)
        }

        if (!this.ctrl.theme.bridgeActive || this.ctrl.chat.interactiveWeb) {
          Web({
            src: this.initialWebSrc,
            controller: this.ctrl.chatSession.controller
          })
            .width('100%')
            .layoutWeight(1)
            .focusable(this.ctrl.chat.interactiveWeb)
            .accessibilityLevel(this.ctrl.chat.interactiveWeb ? 'auto' : 'no-hide-descendants')
            .javaScriptAccess(true)
            .domStorageAccess(true)
            .databaseAccess(true)
            .fileAccess(false)
            .mixedMode(MixedMode.None)
            .darkMode(WebDarkMode.Auto)
            .forceDarkAccess(true)
            .onlineImageAccess(true)
            .runJavaScriptOnDocumentStart(this.ctrl.chatSession.getDocumentStartScripts())
            .onInterceptRequest((e) => this.ctrl.chat.interactiveWeb ? passThroughWebResponse() : interceptHiddenChatWebRequest(e))
            .onControllerAttached(() => this.ctrl.chatSession.onControllerAttached())
            .onPageBegin((e) => { if (e && e.url) this.ctrl.chatSession.onPageBegin(e.url); })
            .onPageVisible((e) => { if (e && e.url) this.ctrl.chatSession.onPageVisible(e.url); })
            .onProgressChange((e) => { if (e) this.ctrl.chatSession.onProgressChange(e.newProgress); })
            .onPageEnd((e) => { if (e && e.url) this.ctrl.chatSession.onPageEnd(e.url); })
            .onErrorReceive((e) => {
              if (e) {
                this.ctrl.chatSession.onErrorReceive(
                  e.error.getErrorInfo(),
                  e.request.isMainFrame(),
                  e.error.getErrorCode()
                );
              }
            })
            .onRenderExited(() => {
              this.ctrl.refreshChatList();
            })
        }
      }
      .width('100%')
      .height('100%')
      .padding({ bottom: this.ctrl.chat.interactiveWeb ? Math.max(this.ctrl.theme.bottomInset, this.ctrl.theme.keyboardInset) : 0 })
      .backgroundColor(PAPER)
      .opacity(this.ctrl.chat.interactiveWeb ? 1 : 0)
      .hitTestBehavior(this.ctrl.chat.interactiveWeb ? HitTestMode.Default : HitTestMode.None)
      .zIndex(this.ctrl.chat.interactiveWeb ? 5 : 0)

      // Keep native panes mounted via Visibility.None so scroll positions survive toggling interactiveWeb!
      Column() {
        if (this.ctrl.theme.usesSideRail()) {
          Row() {
            Column() {
              this.conversationListPane()
            }
            .width('38%')
            .constraintSize({ minWidth: 230, maxWidth: 320 })
            .height('100%')
            .border({ width: { right: 0.7 }, color: RULE })

            Column() {
              this.conversationDetailPane()
            }
            .layoutWeight(1)
            .height('100%')
          }
          .width('100%')
          .height('100%')
          .backgroundColor(PAPER)
        } else {
          Column() {
            if (this.ctrl.chat.activeConversation) {
              this.conversationDetailPane()
            } else {
              this.conversationListPane()
            }
          }
          .width('100%')
          .height('100%')
          .backgroundColor(PAPER)
        }
      }
      .width('100%')
      .height('100%')
      .visibility(this.ctrl.chat.interactiveWeb ? Visibility.None : Visibility.Visible)
      .zIndex(2)

      // Long-press official DM Reaction & Message Action Overlay
      if (this.actionMessage) {
        Stack({ alignContent: Alignment.Bottom }) {
          Column()
            .width('100%')
            .height('100%')
            .backgroundColor('#66000000')
            .onClick(() => { this.actionMessage = null; })

          Column({ space: 12 }) {
            // Official X 7 Quick Reactions + '+' expand button
            Row({ space: 6 }) {
              ForEach(OFFICIAL_DM_QUICK_REACTIONS, (emoji: string) => {
                Text(emoji)
                  .fontSize(26)
                  .layoutWeight(1)
                  .textAlign(TextAlign.Center)
                  .padding({ top: 6, bottom: 6 })
                  .borderRadius(12)
                  .backgroundColor(SOFT)
                  .onClick(() => {
                    const target = this.actionMessage;
                    this.actionMessage = null;
                    if (target) this.ctrl.toggleChatReaction(target, emoji);
                  })
              }, (emoji: string) => emoji)
              Text(this.showAllReactionEmojis ? '−' : '+')
                .fontSize(20)
                .fontWeight(FontWeight.Bold)
                .fontColor(INK)
                .width(38)
                .height(40)
                .textAlign(TextAlign.Center)
                .borderRadius(12)
                .backgroundColor(SOFT)
                .onClick(() => { this.showAllReactionEmojis = !this.showAllReactionEmojis; })
            }
            .width('100%')

            if (this.showAllReactionEmojis) {
              Grid() {
                ForEach(EXTENDED_DM_EMOJIS, (emoji: string) => {
                  GridItem() {
                    Text(emoji)
                      .fontSize(24)
                      .width('100%')
                      .height(38)
                      .textAlign(TextAlign.Center)
                      .onClick(() => {
                        const target = this.actionMessage;
                        this.actionMessage = null;
                        if (target) this.ctrl.toggleChatReaction(target, emoji);
                      })
                  }
                }, (emoji: string) => emoji)
              }
              .columnsTemplate('1fr 1fr 1fr 1fr 1fr 1fr 1fr 1fr')
              .width('100%')
              .height(160)
            }

            Row({ space: 10 }) {
              Button(ui('回复', this.ctrl.theme.locale))
                .layoutWeight(1).height(40).fontSize(14)
                .fontColor(INK).backgroundColor(SOFT)
                .onClick(() => {
                  this.replyingTo = this.actionMessage;
                  this.actionMessage = null;
                })
              if (this.actionMessage!.text || this.actionMessage!.cardUrl) {
                Button(ui('复制', this.ctrl.theme.locale))
                  .layoutWeight(1).height(40).fontSize(14)
                  .fontColor(INK).backgroundColor(SOFT)
                  .onClick(() => {
                    const target = this.actionMessage;
                    this.actionMessage = null;
                    if (target) this.copyMessageText(target);
                  })
              }
              if (this.ctrl.theme.bridgeActive && /^\d{1,24}$/.test(this.actionMessage!.id)) {
                Button(ui('删除', this.ctrl.theme.locale))
                  .layoutWeight(1).height(40).fontSize(14)
                  .fontColor('#F4212E').backgroundColor(SOFT)
                  .onClick(() => {
                    const target = this.actionMessage;
                    this.actionMessage = null;
                    if (target) this.ctrl.deleteChatMessage(target);
                  })
              }
              Button(ui('取消', this.ctrl.theme.locale))
                .layoutWeight(1).height(40).fontSize(14)
                .fontColor(MUTED).backgroundColor(SOFT)
                .onClick(() => { this.actionMessage = null; })
            }
            .width('100%')
          }
          .width('100%')
          .padding({ left: 16, right: 16, top: 16, bottom: this.ctrl.theme.bottomInset + 16 })
          .borderRadius({ topLeft: 20, topRight: 20 })
          .backgroundColor(PAPER)
        }
        .width('100%')
        .height('100%')
        .zIndex(12)
      }

      // Native XChat E2EE PIN Unlock Modal (VPS Cloud Unlock)
      if (this.unlockSheetOpen) {
        Stack({ alignContent: Alignment.Center }) {
          Column()
            .width('100%')
            .height('100%')
            .backgroundColor('#66000000')
            .onClick(() => {
              if (!this.ctrl.chat.e2eeUnlocking) {
                this.unlockSheetOpen = false;
              }
            })

          Column({ space: 12 }) {
            Row({ space: 8 }) {
              Text('🔒').fontSize(18)
              Text(ui('解锁加密私信（XChat）', this.ctrl.theme.locale))
                .fontSize(17)
                .fontWeight(FontWeight.Bold)
                .fontColor(INK)
                .layoutWeight(1)
              Button({ type: ButtonType.Circle }) {
                SymbolGlyph($r('sys.symbol.xmark')).fontSize(15).fontColor([MUTED])
              }
              .width(32).height(32).backgroundColor(Color.Transparent)
              .enabled(!this.ctrl.chat.e2eeUnlocking)
              .onClick(() => { this.unlockSheetOpen = false; })
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)

            Text(ui('请输入 X 加密私信密码（通常为 4 位 PIN）。密码仅提交至你的私人 VPS 用于在云端恢复解密密钥，不会在服务端明文落盘保存。', this.ctrl.theme.locale))
              .fontSize(13)
              .lineHeight(19)
              .fontColor(MUTED)
              .width('100%')

            TextInput({
              text: this.unlockPinInput,
              placeholder: ui('请输入加密私信 PIN / 恢复密码', this.ctrl.theme.locale)
            })
              .type(InputType.Password)
              .enterKeyType(EnterKeyType.Done)
              .height(44)
              .fontSize(15)
              .fontColor(INK)
              .placeholderColor(MUTED)
              .backgroundColor(SOFT)
              .borderRadius(12)
              .padding({ left: 14, right: 14 })
              .enabled(!this.ctrl.chat.e2eeUnlocking)
              .onChange((val: string) => {
                this.unlockPinInput = val;
                if (this.unlockErrorText) this.unlockErrorText = '';
              })
              .onSubmit(() => { this.submitUnlockPin(); })

            if (this.unlockErrorText) {
              Text(this.unlockErrorText)
                .fontSize(12.5)
                .lineHeight(18)
                .fontColor('#F4212E')
                .width('100%')
            }

            Row({ space: 10 }) {
              Button(ui('取消', this.ctrl.theme.locale))
                .layoutWeight(1)
                .height(42)
                .fontSize(14)
                .fontColor(INK)
                .backgroundColor(SOFT)
                .enabled(!this.ctrl.chat.e2eeUnlocking)
                .onClick(() => { this.unlockSheetOpen = false; })

              Button({ type: ButtonType.Capsule }) {
                Row({ space: 6 }) {
                  if (this.ctrl.chat.e2eeUnlocking) {
                    LoadingProgress()
                      .width(14)
                      .height(14)
                      .color(accentForeground(this.ctrl.theme.accent))
                  }
                  Text(this.ctrl.chat.e2eeUnlocking
                    ? ui('云端解锁中…', this.ctrl.theme.locale)
                    : ui('上报云端解锁', this.ctrl.theme.locale))
                    .fontSize(14)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(accentForeground(this.ctrl.theme.accent))
                }
              }
              .layoutWeight(1.4)
              .height(42)
              .backgroundColor(this.ctrl.theme.accent)
              .enabled(!this.ctrl.chat.e2eeUnlocking && this.unlockPinInput.trim().length > 0)
              .opacity(!this.ctrl.chat.e2eeUnlocking && this.unlockPinInput.trim().length > 0 ? 1 : 0.45)
              .onClick(() => { this.submitUnlockPin(); })
            }
            .width('100%')
            .margin({ top: 4 })
          }
          .width('88%')
          .constraintSize({ maxWidth: 400 })
          .padding(18)
          .borderRadius(18)
          .backgroundColor(PAPER)
          .margin({ bottom: this.ctrl.theme.keyboardInset > 0 ? this.ctrl.theme.keyboardInset * 0.45 : 0 })
        }
        .width('100%')
        .height('100%')
        .zIndex(14)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(PAPER)
  }
}
