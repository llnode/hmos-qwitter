import { common } from '@kit.AbilityKit';
import { webview } from '@kit.ArkWeb';
import { util } from '@kit.ArkTS';
import { fileIo } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AppController } from '../core/AppController';
import { PostData } from '../core/FeedModels';
import { XSessionEngine } from '../core/XSessionEngine';
import { accentForeground } from '../data/AppearancePreferences';
import { ui, xLanguage } from '../i18n/LanguageSettings';
import { interceptComposerWebRequest } from '../web/HiddenWebFilter';
import { PostAttachment, PostMediaBridge, selectPostAttachments } from '../web/PostComposerMedia';
import { submitWebPost, submitWebReply } from '../web/ReplySubmission';
import { configureXWeb, X_CONNECTIVITY, X_ORIGIN } from '../web/XPage';

const TAG = 'QyxComposeV2';
const DOC_START_SCRIPTS: ScriptItem[] = [
  { script: X_CONNECTIVITY, scriptRules: [X_ORIGIN, 'https://www.x.com'] }
];

/**
 * 100% Native ArkUI V2 Compose & Reply Sheet.
 * Pre-warms an isolated short-lived off-screen ArkWeb (390x760 so X layout keeps editor/buttons visible)
 * and drives `rawfile/write-composer.js` + `ReplySubmission.ets`, with native photo/video attachments
 * via `PostMediaBridge` (`/.qwitter-local-media/`).
 */
@ComponentV2
export struct ComposeSheetV2 {
  @Param ctrl: AppController = new AppController();
  @Param replyTarget: PostData | null = null;
  @Param quoteTarget: PostData | null = null;
  @Param seq: number = 0;
  @Param topInset: number = 0;
  @Param bottomInset: number = 0;
  @Param leftInset: number = 0;
  @Param rightInset: number = 0;
  @Param keyboardInset: number = 0;
  @Param locale: string = 'zh-Hans';
  @Param dark: boolean = false;
  @Param foreground: boolean = true;
  @Param accentInk: string = '#1D9BF0';
  @Param onClose: () => void = () => {};
  @Param onSubmitted: (replyTarget: PostData | null, body: string, confirmedId: string) => void = () => {};
  @Param onFallbackWeb: (url: string, title: string) => void = () => {};

  @Local draftText: string = '';
  @Local attachments: PostAttachment[] = [];
  @Local webReady: boolean = false;
  @Local submitting: boolean = false;
  @Local pickingMedia: boolean = false;
  @Local uploadProgressText: string = '';
  @Local errorText: string = '';
  @Local suggestWebFallback: boolean = false;

  private readonly webController: webview.WebviewController = new webview.WebviewController();
  private readonly mediaBridge: PostMediaBridge = new PostMediaBridge();
  private composerScript: string = '';
  private alive: boolean = true;
  private webAttached: boolean = false;
  private needsWebReload: boolean = false;

  @Monitor('foreground')
  onForegroundChange(): void {
    if (!this.webAttached) return;
    try {
      if (this.foreground) {
        this.webController.onActive();
      } else {
        this.webController.pauseAllMedia();
        this.webController.onInactive();
      }
    } catch (_) {}
  }

  @Monitor('seq')
  onSessionSeqChange(): void {
    if (this.submitting) return;
    this.draftText = '';
    this.attachments = [];
    this.uploadProgressText = '';
    this.errorText = '';
    this.suggestWebFallback = false;
    this.needsWebReload = false;
    this.mediaBridge.clear();
    if (this.webAttached) {
      this.reloadComposerWeb();
    }
  }

  private reloadComposerWeb(): void {
    this.webReady = false;
    this.needsWebReload = false;
    try {
      this.webController.loadUrl(this.targetWebUrl(), [
        { headerKey: 'Accept-Language', headerValue: xLanguage(this.locale) }
      ]);
    } catch (_) {}
  }

  private setSubmittingFlag(busy: boolean): void {
    this.submitting = busy;
    this.ctrl.compose.submitting = busy;
  }

  aboutToAppear(): void {
    this.alive = true;
    this.setSubmittingFlag(false);
    this.composerScript = XSessionEngine.composerScript();
    if (!this.composerScript) {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
      if (ctx) {
        ctx.resourceManager.getRawFileContent('write-composer.js').then((bytes: Uint8Array) => {
          this.composerScript = util.TextDecoder.create('utf-8').decodeToString(bytes);
        }).catch(() => {});
      }
    }
  }

  aboutToDisappear(): void {
    this.alive = false;
    this.setSubmittingFlag(false);
    this.mediaBridge.clear();
    if (this.webAttached) {
      try {
        this.webController.pauseAllMedia();
        this.webController.onInactive();
        this.webController.loadUrl('about:blank');
      } catch (_) {}
      this.webAttached = false;
    }
  }

  private targetWebUrl(): string {
    if (this.replyTarget && this.replyTarget.id) {
      return X_ORIGIN + this.replyTarget.statusPath();
    }
    if (this.quoteTarget && this.quoteTarget.id) {
      return X_ORIGIN + '/intent/post?url=' + encodeURIComponent(X_ORIGIN + this.quoteTarget.statusPath());
    }
    return X_ORIGIN + '/compose/post';
  }

  private webFallbackUrl(): string {
    if (this.replyTarget && this.replyTarget.id) {
      return X_ORIGIN + '/intent/post?in_reply_to=' + encodeURIComponent(this.replyTarget.id);
    }
    if (this.quoteTarget && this.quoteTarget.id) {
      return X_ORIGIN + '/intent/post?url=' + encodeURIComponent(X_ORIGIN + this.quoteTarget.statusPath());
    }
    return X_ORIGIN + '/compose/post';
  }

  private canSubmit(): boolean {
    if (this.submitting || this.pickingMedia) return false;
    return this.draftText.trim().length > 0 || this.attachments.length > 0 || !!(this.quoteTarget && this.quoteTarget.id);
  }

  private unquote(raw: string): string {
    if (!raw) return '';
    try {
      const parsed = JSON.parse(raw) as Object;
      return typeof parsed === 'string' ? parsed : raw;
    } catch (_) {
      return raw;
    }
  }

  private isSingleSlotMedia(att: PostAttachment): boolean {
    return att.type.startsWith('video/') || att.type === 'image/gif';
  }

  private canAddMoreMedia(): boolean {
    if (this.attachments.length >= 4) return false;
    return !this.attachments.some((a: PostAttachment) => this.isSingleSlotMedia(a));
  }

  private async pickAttachments(): Promise<void> {
    if (this.submitting || this.pickingMedia || !this.canAddMoreMedia()) return;
    this.pickingMedia = true;
    try {
      const remaining = Math.max(1, 4 - this.attachments.length);
      const picked = await selectPostAttachments(remaining);
      if (!this.alive || !picked.length) return;
      const prevCount = this.attachments.length;
      const merged = this.attachments.slice();
      let mixError = '';
      for (let i = 0; i < picked.length && merged.length < 4; i++) {
        const item = picked[i];
        if (merged.some((existing: PostAttachment) => existing.uri === item.uri)) continue;
        // Enforce X media rules: max 1 video or 1 GIF (cannot be mixed with other media), or up to 4 static images.
        if (this.isSingleSlotMedia(item)) {
          if (merged.length > 0) {
            mixError = ui('视频或 GIF 每次仅支持单独附加 1 个', this.locale);
            continue;
          }
          merged.push(item);
          break;
        }
        if (merged.some((existing: PostAttachment) => this.isSingleSlotMedia(existing))) {
          mixError = ui('视频或 GIF 不可与图片混发', this.locale);
          break;
        }
        merged.push(item);
      }
      this.attachments = merged;
      if (mixError) {
        this.errorText = mixError;
      } else if (merged.length > prevCount) {
        this.errorText = '';
      }
    } catch (err) {
      const msg = (err as Error)?.message || '';
      if (msg.includes('unsupported')) {
        this.errorText = ui('不支持所选媒体格式', this.locale);
      } else if (msg.includes('empty')) {
        this.errorText = ui('所选文件为空', this.locale);
      }
    } finally {
      this.pickingMedia = false;
    }
  }

  private removeAttachment(index: number): void {
    if (this.submitting) return;
    const next = this.attachments.slice();
    next.splice(index, 1);
    this.attachments = next;
  }

  private async ensureComposerScript(): Promise<string> {
    if (this.composerScript) return this.composerScript;
    const cached = XSessionEngine.composerScript();
    if (cached) {
      this.composerScript = cached;
      return cached;
    }
    const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
    if (!ctx) return '';
    try {
      const bytes = await ctx.resourceManager.getRawFileContent('write-composer.js');
      this.composerScript = util.TextDecoder.create('utf-8').decodeToString(bytes);
      return this.composerScript;
    } catch (_) {
      return '';
    }
  }

  private readAttachmentBase64(att: PostAttachment): string {
    if (att.size > 25 * 1024 * 1024) {
      throw new Error(ui('媒体文件超过 25MB 上限', this.locale));
    }
    const opened = fileIo.openSync(att.uri, fileIo.OpenMode.READ_ONLY);
    try {
      const buf = new ArrayBuffer(att.size);
      let offset = 0;
      while (offset < att.size) {
        const readLen = fileIo.readSync(opened.fd, buf, { offset, length: att.size - offset });
        if (readLen <= 0) break;
        offset += readLen;
      }
      const bytes = offset === att.size ? new Uint8Array(buf) : new Uint8Array(buf, 0, offset);
      return new util.Base64Helper().encodeToStringSync(bytes);
    } finally {
      try { fileIo.closeSync(opened); } catch (_) {}
    }
  }

  private async handleSubmit(): Promise<void> {
    if (!this.canSubmit()) return;
    const text = this.draftText.trim();
    const isReply = !!(this.replyTarget && this.replyTarget.id);
    const isQuote = !isReply && !!(this.quoteTarget && this.quoteTarget.id);
    const targetId = this.replyTarget ? this.replyTarget.id : '';
    const quoteUrl = isQuote && this.quoteTarget ? (X_ORIGIN + this.quoteTarget.statusPath()) : '';

    // In VPS Bridge mode, BOTH text-only AND photo/GIF/video posts/replies/quotes submit 100% via Cloud API (0 local WebViews!)
    if (this.ctrl.theme.bridgeActive) {
      this.setSubmittingFlag(true);
      this.uploadProgressText = '';
      this.errorText = '';
      this.suggestWebFallback = false;
      try {
        const mediaIds: string[] = [];
        for (let i = 0; i < this.attachments.length; i++) {
          if (!this.alive) return;
          const att = this.attachments[i];
          this.uploadProgressText = ui('正在上传媒体', this.locale) +
            ' (' + (i + 1).toString() + '/' + this.attachments.length.toString() + ')…';
          const b64 = this.readAttachmentBase64(att);
          const upRes = await this.ctrl.bridge.uploadMedia(b64, att.type);
          if (!this.alive) return;
          if (!upRes.ok || !upRes.mediaId) {
            this.uploadProgressText = '';
            this.setSubmittingFlag(false);
            this.errorText = upRes.detail || ui('经 VPS 上传媒体失败，请重试', this.locale);
            return;
          }
          mediaIds.push(upRes.mediaId);
        }
        this.uploadProgressText = ui('正在发布…', this.locale);
        const actionKind = isReply ? 'reply' : (isQuote ? 'quote' : 'tweet');
        const startedAt = Date.now();
        hilog.warn(0, TAG, 'Bridge compose submit action=%{public}s target=%{public}s len=%{public}d media=%{public}d',
          actionKind, targetId || '-', text.length, mediaIds.length);
        const res = await this.ctrl.bridge.performAction(actionKind, targetId, text, '', mediaIds, quoteUrl);
        if (!this.alive) return;
        this.uploadProgressText = '';
        this.setSubmittingFlag(false);
        const confirmedId = (res.tweetId || '').trim();
        const confirmed = res.ok && /^\d{1,24}$/.test(confirmedId);
        if (confirmed) {
          hilog.warn(0, TAG, 'Bridge compose confirmed action=%{public}s tweetId=%{public}s ms=%{public}d',
            actionKind, confirmedId, Date.now() - startedAt);
          this.onSubmitted(this.replyTarget, text, confirmedId);
          return;
        }
        hilog.warn(0, TAG, 'Bridge compose unconfirmed action=%{public}s ok=%{public}s tweetId=%{public}s detail=%{public}s ms=%{public}d',
          actionKind, res.ok ? 'true' : 'false', confirmedId || '-', res.detail || '-', Date.now() - startedAt);
        if (res.ok && !confirmedId) {
          this.errorText = ui('未收到 X 发帖确认 ID，可能未发布成功，请更新中继服务后重试', this.locale);
        } else {
          this.errorText = res.detail || ui('经 VPS 发布失败，请重试', this.locale);
        }
        this.suggestWebFallback = true;
      } catch (err) {
        if (!this.alive) return;
        this.uploadProgressText = '';
        this.setSubmittingFlag(false);
        const msg = (err as Error)?.message || '';
        hilog.warn(0, TAG, 'Bridge compose threw err=%{public}s', msg || String(err));
        this.errorText = msg || ui('经 VPS 发布失败，请重试', this.locale);
        this.suggestWebFallback = true;
      }
      return;
    }

    const submitText = isQuote && quoteUrl ? (text ? (text + '\n' + quoteUrl) : quoteUrl) : text;

    const script = await this.ensureComposerScript();
    if (!script) {
      this.errorText = ui('发布组件未就绪，请重试', this.locale);
      return;
    }

    this.setSubmittingFlag(true);
    this.errorText = '';
    this.suggestWebFallback = false;

    const uploads = this.attachments.length > 0 ? this.mediaBridge.prepare(this.attachments) : [];
    const reqKey = 'c-' + this.seq.toString() + '-' + Date.now().toString();

    const waitMs = (ms: number): Promise<void> => new Promise<void>((resolve) => {
      setTimeout(() => resolve(), ms);
    });

    try {
      if (this.needsWebReload && this.webAttached) {
        this.reloadComposerWeb();
      }
      // Wait briefly if hidden WebView is still finishing initial load or retry reload.
      const readyDeadline = Date.now() + 9000;
      while (this.alive && !this.webReady && Date.now() < readyDeadline) {
        await waitMs(150);
      }

      const runStep = async (step: string): Promise<string> => {
        if (!this.alive || !this.webAttached) return 'unavailable';
        const payload = JSON.stringify({
          mode: isReply ? 'reply' : 'post',
          step,
          key: reqKey,
          target: targetId,
          text: submitText,
          uploads
        });
        const js = '(() => { var qyxComposeRequest = ' + payload +
          '; var qyxComposeConversation = ""; return ' + script + '; })()';
        const raw = await this.webController.runJavaScript(js);
        return this.unquote(raw) || 'unavailable';
      };

      const timeoutMs = uploads.length > 0 ? 90000 : 18000;
      const noopBusy = (_busy: boolean): void => {};
      const result = isReply ?
        await submitWebReply(
          runStep,
          () => this.alive,
          () => this.alive,
          waitMs,
          noopBusy,
          timeoutMs
        ) :
        await submitWebPost(
          runStep,
          () => this.alive,
          () => this.alive,
          waitMs,
          noopBusy,
          timeoutMs
        );

      if (!this.alive) return;
      const confirmedMatch = /^confirmed(?::(\d{1,24}))?$/.exec(result.stage);
      if (confirmedMatch) {
        this.setSubmittingFlag(false);
        this.onSubmitted(this.replyTarget, text, confirmedMatch[1] || '');
        return;
      }

      hilog.warn(0, TAG, 'Compose did not confirm stage=%{public}s mayHaveSubmitted=%{public}s',
        result.stage, result.mayHaveSubmitted ? '1' : '0');

      // Reload composer WebView on next retry so stale SPA modal route or __qyxPostMedia never causes false draft-conflict.
      if (!result.mayHaveSubmitted && (isReply || uploads.length > 0 || result.stage === 'draft-conflict')) {
        this.needsWebReload = true;
      }

      if (result.stage === 'attachment-failed') {
        this.errorText = ui('媒体附件上传失败，请重新选择或仅发送文字', this.locale);
      } else if (result.stage === 'draft-conflict') {
        this.errorText = ui('X 网页端已有未完成的草稿，请重试或在网页中处理', this.locale);
        this.suggestWebFallback = true;
      } else if (result.stage === 'reply-x-flow') {
        this.errorText = ui('X 需要额外的身份或安全验证，请在网页中完成', this.locale);
        this.suggestWebFallback = true;
      } else if (result.mayHaveSubmitted) {
        this.errorText = ui('已提交但未收到 X 确认，请稍后刷新查看以免重复发送', this.locale);
      } else {
        this.errorText = ui('未能完成发送，请重试或改用网页发布', this.locale);
        this.suggestWebFallback = true;
      }
    } catch (_) {
      if (!this.alive) return;
      this.needsWebReload = true;
      this.errorText = ui('发布失败，请检查网络后重试', this.locale);
      this.suggestWebFallback = true;
    } finally {
      if (this.alive) {
        this.setSubmittingFlag(false);
      }
    }
  }

  private surfaceBg(): ResourceColor {
    return this.dark ? '#000000' : '#FFFFFF';
  }

  private cardBg(): ResourceColor {
    return this.dark ? '#16181C' : '#F7F9F9';
  }

  private primaryInk(): ResourceColor {
    return this.dark ? '#E7E9EA' : '#0F1419';
  }

  private mutedInk(): ResourceColor {
    return this.dark ? '#8B98A5' : '#536471';
  }

  private hairline(): ResourceColor {
    return this.dark ? '#2F3336' : '#EFF3F4';
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      // Isolated off-screen X composer WebView (completely disabled in VPS Bridge mode -> 0 local WebViews!).
      if (!this.ctrl.theme.bridgeActive) {
        Web({ src: '', controller: this.webController })
          .width(390)
          .height(760)
          .position({ x: -2400, y: 0 })
          .opacity(0.01)
          .focusable(this.submitting)
          .accessibilityLevel('no-hide-descendants')
          .hitTestBehavior(HitTestMode.None)
          .javaScriptAccess(true)
          .domStorageAccess(true)
          .databaseAccess(true)
          .cacheMode(CacheMode.Default)
          .fileAccess(false)
          .mixedMode(MixedMode.None)
          .mediaPlayGestureAccess(true)
          .runJavaScriptOnDocumentStart(DOC_START_SCRIPTS)
          .onControllerAttached(() => {
            this.webAttached = true;
            configureXWeb(this.webController, true, false);
            this.reloadComposerWeb();
          })
          .onInterceptRequest((e) => {
            if (e && e.request) {
              const mediaResp = this.mediaBridge.respond(e.request);
              if (mediaResp) return mediaResp;
            }
            return interceptComposerWebRequest(e);
          })
          .onPageBegin(() => {
            this.webReady = false;
          })
          .onPageVisible(() => {
            this.webReady = true;
          })
          .onPageEnd(() => {
            this.webReady = true;
          })
          .onRenderExited(() => {
            this.webReady = false;
            if (this.alive && this.webAttached) {
              this.reloadComposerWeb();
            }
          })
      }

      // Native Compose / Reply Sheet UI
      Column() {
        // Header bar
        Row() {
          Button(ui('取消', this.locale), { type: ButtonType.Normal })
            .height(40)
            .backgroundColor(Color.Transparent)
            .fontColor(this.primaryInk())
            .fontSize(15)
            .padding({ left: 8, right: 8 })
            .enabled(!this.submitting)
            .onClick(() => this.onClose())

          Blank()

          Text(this.replyTarget ? ui('回复', this.locale) : (this.quoteTarget ? ui('引用', this.locale) : ui('发帖', this.locale)))
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.primaryInk())

          Blank()

          Button({ type: ButtonType.Capsule }) {
            Row({ space: 6 }) {
              if (this.submitting) {
                LoadingProgress()
                  .width(14)
                  .height(14)
                  .color(accentForeground(this.accentInk))
              }
              Text(this.replyTarget ? ui('回复', this.locale) : ui('发布', this.locale))
                .fontSize(14)
                .fontWeight(FontWeight.Bold)
                .fontColor(accentForeground(this.accentInk))
            }
          }
          .height(36)
          .padding({ left: 16, right: 16 })
          .backgroundColor(this.accentInk)
          .opacity(this.canSubmit() ? 1 : 0.45)
          .enabled(this.canSubmit())
          .onClick(() => { this.handleSubmit(); })
        }
        .width('100%')
        .height(56 + this.topInset)
        .padding({
          top: this.topInset,
          left: 12 + this.leftInset,
          right: 12 + this.rightInset + this.ctrl.theme.pcRightAvoid(true)
        })
        .border({ width: { bottom: 0.5 }, color: this.hairline() })

        // Scrollable compose area
        Scroll() {
          Column({ space: 12 }) {
            // Original post context card when replying
            if (this.replyTarget) {
              Row({ space: 10 }) {
                Column({ space: 6 }) {
                  if (this.replyTarget.avatar) {
                    Image(this.replyTarget.avatar)
                      .width(36)
                      .height(36)
                      .borderRadius(18)
                      .objectFit(ImageFit.Cover)
                  } else {
                    Stack() {
                      Text((this.replyTarget.name || this.replyTarget.handle || 'X').slice(0, 1).toUpperCase())
                        .fontSize(14)
                        .fontWeight(FontWeight.Bold)
                        .fontColor('#FFFFFF')
                    }
                    .width(36)
                    .height(36)
                    .borderRadius(18)
                    .backgroundColor(this.accentInk)
                  }
                  Column()
                    .width(2)
                    .height(28)
                    .borderRadius(1)
                    .backgroundColor(this.hairline())
                }
                .alignItems(HorizontalAlign.Center)

                Column({ space: 4 }) {
                  Row({ space: 6 }) {
                    Text(this.replyTarget.name || ('@' + this.replyTarget.handle))
                      .fontSize(14)
                      .fontWeight(FontWeight.Bold)
                      .fontColor(this.primaryInk())
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .constraintSize({ maxWidth: '55%' })
                    if (this.replyTarget.handle) {
                      Text('@' + this.replyTarget.handle)
                        .fontSize(13)
                        .fontColor(this.mutedInk())
                        .maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                        .layoutWeight(1)
                    }
                    if (this.replyTarget.time) {
                      Text(this.replyTarget.time)
                        .fontSize(12)
                        .fontColor(this.mutedInk())
                    }
                  }
                  .width('100%')

                  if (this.replyTarget.body) {
                    Text(this.replyTarget.body)
                      .fontSize(14)
                      .lineHeight(20)
                      .fontColor(this.primaryInk())
                      .maxLines(4)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .width('100%')
                  }

                  Text(ui('回复', this.locale) + ' @' + (this.replyTarget.handle || 'x'))
                    .fontSize(13)
                    .fontColor(this.accentInk)
                    .margin({ top: 2 })
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
              }
              .width('100%')
              .alignItems(VerticalAlign.Top)
              .padding(12)
              .borderRadius(12)
              .backgroundColor(this.cardBg())
            }

            // Native editor
            Row({ space: 10 }) {
              if (this.ctrl.sessionState.ownAvatar) {
                Image(this.ctrl.sessionState.ownAvatar)
                  .width(36)
                  .height(36)
                  .borderRadius(18)
                  .objectFit(ImageFit.Cover)
              } else {
                Stack() {
                  Text((this.ctrl.sessionState.ownName || this.ctrl.sessionState.ownHandle || 'X').slice(0, 1).toUpperCase())
                    .fontSize(14)
                    .fontWeight(FontWeight.Bold)
                    .fontColor('#FFFFFF')
                }
                .width(36)
                .height(36)
                .borderRadius(18)
                .backgroundColor(this.accentInk)
              }

              TextArea({
                text: this.draftText,
                placeholder: this.replyTarget ?
                  ui('发布你的回复…', this.locale) :
                  (this.quoteTarget ? ui('添加评论…', this.locale) : ui('有什么新鲜事？', this.locale))
              })
                .defaultFocus(true)
                .fontSize(16)
                .lineHeight(23)
                .fontColor(this.primaryInk())
                .placeholderColor(this.mutedInk())
                .backgroundColor(Color.Transparent)
                .caretColor(this.accentInk)
                .padding({ top: 4, bottom: 8, left: 0, right: 0 })
                .constraintSize({ minHeight: 140 })
                .layoutWeight(1)
                .enabled(!this.submitting)
                .onChange((val: string) => {
                  this.draftText = val;
                  if (this.errorText) this.errorText = '';
                })
            }
            .width('100%')
            .alignItems(VerticalAlign.Top)

            // Selected media attachments preview
            if (this.attachments.length > 0) {
              Scroll() {
                Row({ space: 10 }) {
                  ForEach(this.attachments, (att: PostAttachment, idx: number) => {
                    Stack({ alignContent: Alignment.TopEnd }) {
                      if (att.type.startsWith('video/')) {
                        Column({ space: 4 }) {
                          SymbolGlyph($r('sys.symbol.play_circle_fill'))
                            .fontSize(30)
                            .fontColor([this.accentInk])
                          Text(att.name)
                            .fontSize(10)
                            .fontColor(this.mutedInk())
                            .maxLines(1)
                            .textOverflow({ overflow: TextOverflow.Ellipsis })
                            .width(80)
                            .textAlign(TextAlign.Center)
                        }
                        .width(92)
                        .height(92)
                        .borderRadius(12)
                        .backgroundColor(this.cardBg())
                        .justifyContent(FlexAlign.Center)
                        .alignItems(HorizontalAlign.Center)
                      } else {
                        Image(att.uri)
                          .width(92)
                          .height(92)
                          .borderRadius(12)
                          .objectFit(ImageFit.Cover)
                          .backgroundColor(this.cardBg())
                      }

                      if (att.type.startsWith('video/')) {
                        Text('VIDEO')
                          .fontSize(10)
                          .fontWeight(FontWeight.Bold)
                          .fontColor('#FFFFFF')
                          .backgroundColor('#AA000000')
                          .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                          .borderRadius(6)
                          .position({ x: 6, y: 68 })
                      }

                      Button({ type: ButtonType.Circle }) {
                        Text('×')
                          .fontSize(16)
                          .fontColor('#FFFFFF')
                      }
                      .width(28)
                      .height(28)
                      .margin({ top: 4, right: 4 })
                      .backgroundColor('#B3000000')
                      .enabled(!this.submitting)
                      .onClick(() => this.removeAttachment(idx))
                    }
                    .width(92)
                    .height(92)
                  }, (att: PostAttachment) => att.uri)
                }
              }
              .scrollable(ScrollDirection.Horizontal)
              .scrollBar(BarState.Off)
              .width('100%')
            }

            // Quoted post preview card when quoting
            if (!this.replyTarget && this.quoteTarget) {
              Column({ space: 6 }) {
                Row({ space: 6 }) {
                  if (this.quoteTarget.avatar) {
                    Image(this.quoteTarget.avatar)
                      .width(20)
                      .height(20)
                      .borderRadius(10)
                      .objectFit(ImageFit.Cover)
                  }
                  Text(this.quoteTarget.name || ('@' + this.quoteTarget.handle))
                    .fontSize(13)
                    .fontWeight(FontWeight.Bold)
                    .fontColor(this.primaryInk())
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .constraintSize({ maxWidth: '50%' })
                  if (this.quoteTarget.handle) {
                    Text('@' + this.quoteTarget.handle)
                      .fontSize(12)
                      .fontColor(this.mutedInk())
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .layoutWeight(1)
                  }
                  if (this.quoteTarget.time) {
                    Text(this.quoteTarget.time)
                      .fontSize(11)
                      .fontColor(this.mutedInk())
                  }
                }
                .width('100%')
                .alignItems(VerticalAlign.Center)

                if (this.quoteTarget.body) {
                  Text(this.quoteTarget.body)
                    .fontSize(13.5)
                    .lineHeight(19)
                    .fontColor(this.primaryInk())
                    .maxLines(4)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .width('100%')
                }
              }
              .width('100%')
              .alignItems(HorizontalAlign.Start)
              .padding(12)
              .borderRadius(12)
              .backgroundColor(this.cardBg())
              .border({ width: 1, color: this.hairline() })
            }

            // Error & optional fallback card
            if (this.errorText) {
              Column({ space: 8 }) {
                Text(this.errorText)
                  .fontSize(13)
                  .fontColor('#F4212E')
                  .width('100%')
                if (this.suggestWebFallback) {
                  Button(ui('在 X 网页中继续', this.locale), { type: ButtonType.Capsule })
                    .height(34)
                    .fontSize(13)
                    .fontColor(accentForeground(this.accentInk))
                    .backgroundColor(this.accentInk)
                    .onClick(() => {
                      this.onFallbackWeb(
                        this.webFallbackUrl(),
                        this.replyTarget ? ui('回复', this.locale) : (this.quoteTarget ? ui('引用', this.locale) : ui('发帖', this.locale))
                      );
                    })
                }
              }
              .width('100%')
              .alignItems(HorizontalAlign.Start)
              .padding(12)
              .borderRadius(12)
              .backgroundColor(this.dark ? '#2B1418' : '#FFF1F2')
            }
          }
          .width('100%')
          .padding({
            top: 14,
            bottom: 20,
            left: 16 + this.leftInset,
            right: 16 + this.rightInset
          })
        }
        .layoutWeight(1)
        .width('100%')
        .scrollBar(BarState.Off)

        // Bottom toolbar above keyboard / safe area
        Row({ space: 12 }) {
          Button({ type: ButtonType.Normal }) {
            Row({ space: 6 }) {
              SymbolGlyph($r('sys.symbol.picture'))
                .fontSize(20)
                .fontColor([this.accentInk])
              Text(this.attachments.length > 0 ?
                ui('媒体', this.locale) + ' (' + this.attachments.length.toString() + '/4)' :
                ui('图片/视频', this.locale))
                .fontSize(13)
                .fontColor(this.accentInk)
            }
          }
          .height(40)
          .padding({ left: 10, right: 10 })
          .borderRadius(20)
          .backgroundColor(Color.Transparent)
          .enabled(!this.submitting && !this.pickingMedia && this.canAddMoreMedia())
          .opacity(this.canAddMoreMedia() ? 1 : 0.45)
          .onClick(() => { this.pickAttachments(); })

          Blank()

          if (this.submitting) {
            Text(this.uploadProgressText || ui('正在发送…', this.locale))
              .fontSize(12)
              .fontColor(this.accentInk)
          } else if (!this.ctrl.theme.bridgeActive && !this.webReady) {
            Text(ui('连接中…', this.locale))
              .fontSize(12)
              .fontColor(this.mutedInk())
          }

          Text(this.draftText.length.toString() + '/280')
            .fontSize(12)
            .fontColor(this.draftText.length > 280 ? '#F4212E' : this.mutedInk())
        }
        .width('100%')
        .padding({
          top: 8,
          bottom: 8 + Math.max(this.bottomInset, this.keyboardInset),
          left: 12 + this.leftInset,
          right: 16 + this.rightInset
        })
        .border({ width: { top: 0.5 }, color: this.hairline() })
        .backgroundColor(this.surfaceBg())
      }
      .width('100%')
      .height('100%')
      .backgroundColor(this.surfaceBg())
    }
    .width('100%')
    .height('100%')
  }
}
