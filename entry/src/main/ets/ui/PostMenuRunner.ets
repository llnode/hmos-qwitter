import { common } from '@kit.AbilityKit';
import { webview } from '@kit.ArkWeb';
import { util } from '@kit.ArkTS';
import { PostMenuAction } from '../core/AppController';
import { xLanguage } from '../i18n/LanguageSettings';
import { interceptHiddenWebRequest } from '../web/HiddenWebFilter';
import { configureXWeb, isXUrl, X_CONNECTIVITY, X_ORIGIN } from '../web/XPage';

const DOC_START_SCRIPTS: ScriptItem[] = [
  { script: X_CONNECTIVITY, scriptRules: [X_ORIGIN, 'https://www.x.com'] }
];

const TERMINAL_STAGES: Set<string> = new Set([
  'done',
  'already',
  'invalid',
  'no-delete',
  'no-item',
  'not-applied',
  'no-menu'
]);

/**
 * Short-lived isolated hidden WebView runner executing `rawfile/post-menu.js`
 * for native Delete / Follow / Mute / Block post actions.
 */
@ComponentV2
export struct PostMenuRunner {
  @Param action: PostMenuAction | null = null;
  @Param locale: string = 'zh-Hans';
  @Param onFinish: (stage: string) => void = () => {};

  private readonly controller: webview.WebviewController = new webview.WebviewController();
  private script: string = '';
  private attached: boolean = false;
  private finished: boolean = false;
  private pollTimer: number = -1;
  private deadlineTimer: number = -1;
  private deadline: number = 0;

  aboutToAppear(): void {
    this.finished = false;
    this.deadline = Date.now() + 16000;
    this.deadlineTimer = setTimeout(() => {
      this.deadlineTimer = -1;
      this.complete('timeout');
    }, 16000);
    const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext | undefined;
    if (ctx) {
      ctx.resourceManager.getRawFileContent('post-menu.js').then((bytes: Uint8Array) => {
        this.script = util.TextDecoder.create('utf-8').decodeToString(bytes);
      }).catch(() => {});
    }
  }

  aboutToDisappear(): void {
    this.clearTimer();
    this.finished = true;
    if (this.attached) {
      try {
        this.controller.pauseAllMedia();
        this.controller.onInactive();
        this.controller.loadUrl('about:blank');
      } catch (_) {}
      this.attached = false;
    }
  }

  private clearTimer(): void {
    if (this.pollTimer >= 0) {
      clearTimeout(this.pollTimer);
      this.pollTimer = -1;
    }
    if (this.deadlineTimer >= 0) {
      clearTimeout(this.deadlineTimer);
      this.deadlineTimer = -1;
    }
  }

  private targetUrl(): string {
    const path = this.action?.statusPath || '/';
    return X_ORIGIN + (path.startsWith('/') ? path : '/' + path);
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

  private complete(stage: string): void {
    if (this.finished) return;
    this.finished = true;
    this.clearTimer();
    this.onFinish(stage);
  }

  private schedulePoll(delayMs: number = 350): void {
    if (this.finished) return;
    if (this.pollTimer >= 0) {
      clearTimeout(this.pollTimer);
      this.pollTimer = -1;
    }
    this.pollTimer = setTimeout(() => {
      this.pollTimer = -1;
      this.stepOnce();
    }, delayMs);
  }

  private stepOnce(): void {
    if (this.finished || !this.action) return;
    if (Date.now() > this.deadline) {
      this.complete('timeout');
      return;
    }
    if (!this.attached || !this.script) {
      this.schedulePoll(300);
      return;
    }
    let currentUrl = '';
    try {
      currentUrl = this.controller.getUrl() || '';
    } catch (_) {}
    if (!isXUrl(currentUrl)) {
      this.schedulePoll(350);
      return;
    }
    const payload = JSON.stringify({
      token: this.action.token,
      id: this.action.postId,
      handle: this.action.handle,
      kind: this.action.kind
    });
    const js = '(' + this.script + ')(' + payload + ')';
    this.controller.runJavaScript(js).then((raw: string) => {
      if (this.finished) return;
      const stage = this.unquote(raw);
      if (TERMINAL_STAGES.has(stage)) {
        this.complete(stage);
      } else {
        this.schedulePoll(350);
      }
    }).catch(() => {
      if (!this.finished) this.schedulePoll(400);
    });
  }

  build() {
    Web({ src: '', controller: this.controller })
      .width(390)
      .height(760)
      .position({ x: -2800, y: 0 })
      .opacity(0.01)
      .focusable(false)
      .accessibilityLevel('no-hide-descendants')
      .hitTestBehavior(HitTestMode.None)
      .javaScriptAccess(true)
      .domStorageAccess(true)
      .databaseAccess(true)
      .cacheMode(CacheMode.Default)
      .fileAccess(false)
      .onlineImageAccess(false)
      .mixedMode(MixedMode.None)
      .runJavaScriptOnDocumentStart(DOC_START_SCRIPTS)
      .onControllerAttached(() => {
        this.attached = true;
        configureXWeb(this.controller, true, false);
        try {
          this.controller.loadUrl(this.targetUrl(), [
            { headerKey: 'Accept-Language', headerValue: xLanguage(this.locale) }
          ]);
        } catch (_) {}
      })
      .onInterceptRequest((e) => interceptHiddenWebRequest(e))
      .onPageVisible(() => {
        this.schedulePoll(450);
      })
      .onPageEnd(() => {
        this.schedulePoll(350);
      })
      .onErrorReceive((e) => {
        if (e.request.isMainFrame() && e.error.getErrorCode() !== -3) {
          this.complete('error');
        }
      })
      .onHttpErrorReceive((e) => {
        if (e && e.request && e.request.isMainFrame() && e.response && e.response.getResponseCode() >= 400) {
          this.complete('error');
        }
      })
      .onRenderExited(() => {
        this.complete('error');
      })
  }
}
