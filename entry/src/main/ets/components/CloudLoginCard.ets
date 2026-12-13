import { accentForeground, DEFAULT_ACCENT } from '../data/AppearancePreferences';
import { BridgeCloudLoginResult, RemoteBridgeClient } from '../core/RemoteBridgeClient';
import { ui } from '../i18n/LanguageSettings';
import { INK, MUTED, PAPER, RULE, SOFT } from './PostCard';

@Component
export struct CloudLoginCard {
  @StorageProp('qyxAccent') private accent: string = DEFAULT_ACCENT;
  @StorageProp('qyxLocale') private locale: string = 'zh-Hans';
  @Prop serverUrl: string = '';
  @Prop token: string = '';
  @Prop compact: boolean = false;
  onSuccess: (handle: string, name: string, avatar: string, seededPosts: number) => void = () => {};
  onFallbackLocalSync?: () => void;

  @State private identifier: string = '';
  @State private password: string = '';
  @State private challengeSessionId: string = '';
  @State private challengeType: string = '';
  @State private challengePrompt: string = '';
  @State private challengeAnswer: string = '';
  @State private challengeChoices: string[] = [];
  @State private canSwitchMethod: boolean = false;
  @State private switchMethodLabel: string = '';
  @State private busy: boolean = false;
  @State private statusMessage: string = '';
  @State private statusIsError: boolean = false;
  @State private captchaTriggered: boolean = false;
  private readonly bridgeClient: RemoteBridgeClient = new RemoteBridgeClient();

  private resetChallenge(): void {
    if (this.challengeSessionId && this.serverUrl && this.token) {
      this.bridgeClient.cancelCloudLogin(this.serverUrl, this.token).catch(() => {});
    }
    this.challengeSessionId = '';
    this.challengeType = '';
    this.challengePrompt = '';
    this.challengeAnswer = '';
    this.challengeChoices = [];
    this.canSwitchMethod = false;
    this.switchMethodLabel = '';
  }

  private handleLoginResult(res: BridgeCloudLoginResult): void {
    if (res.status === 'signed_in' && res.ok) {
      this.password = '';
      this.challengeAnswer = '';
      this.challengeSessionId = '';
      this.challengePrompt = '';
      this.challengeChoices = [];
      this.canSwitchMethod = false;
      this.switchMethodLabel = '';
      this.captchaTriggered = false;
      this.statusIsError = false;
      this.statusMessage = `✓ 已在 VPS 云端成功登录 @${res.handle || 'x'}（已预抓 ${res.seededPosts} 条推文）`;
      this.onSuccess(res.handle, res.name, res.avatar, res.seededPosts);
      return;
    }
    if (res.status === 'challenge' && res.sessionId) {
      this.challengeSessionId = res.sessionId;
      this.challengeType = res.challengeType;
      this.challengePrompt = res.prompt || ui('请输入 X 要求填写的验证码或确认信息', this.locale);
      this.challengeChoices = res.choices || [];
      this.canSwitchMethod = res.canSwitchMethod;
      this.switchMethodLabel = res.switchMethodLabel || '';
      this.challengeAnswer = '';
      this.captchaTriggered = false;
      if (res.message) {
        this.statusIsError = true;
        this.statusMessage = res.message;
      } else {
        this.statusIsError = false;
        this.statusMessage = '';
      }
      return;
    }
    if (res.status === 'captcha_required') {
      this.challengeSessionId = '';
      this.challengeChoices = [];
      this.captchaTriggered = true;
      this.statusIsError = true;
      this.statusMessage = res.message || ui('X 触发了人机验证（CAPTCHA），服务端无法自动完成；请改用本机登录后同步 Cookie，或稍后再试。', this.locale);
      return;
    }
    this.challengeSessionId = '';
    this.challengeChoices = [];
    this.statusIsError = true;
    this.statusMessage = res.message || ui('云端登录失败，请检查账号密码后重试', this.locale);
  }

  private async submitStart(): Promise<void> {
    if (this.busy) return;
    if (!this.serverUrl || this.token.length < 16) {
      this.statusIsError = true;
      this.statusMessage = ui('请先完成 VPS 服务器地址与访问令牌配置', this.locale);
      return;
    }
    if (!this.identifier.trim() || !this.password) {
      this.statusIsError = true;
      this.statusMessage = ui('请输入 X 用户名 / 邮箱 / 手机号及密码', this.locale);
      return;
    }
    this.busy = true;
    this.captchaTriggered = false;
    this.statusIsError = false;
    this.statusMessage = ui('正在通过你自己的 VPS 桌面端 Firefox 安全登录 X…', this.locale);
    try {
      const res = await this.bridgeClient.startCloudLogin(
        this.identifier.trim(),
        this.password,
        this.serverUrl,
        this.token
      );
      this.handleLoginResult(res);
    } catch (err) {
      this.statusIsError = true;
      this.statusMessage = (err as Error)?.message || ui('云端登录请求失败，请检查 VPS 连接', this.locale);
    } finally {
      this.busy = false;
    }
  }

  private async submitChallenge(overrideAnswer: string = '', action: string = ''): Promise<void> {
    if (this.busy || !this.challengeSessionId) return;
    const answer = (overrideAnswer || this.challengeAnswer).trim();
    if (action !== 'switch_method' && !answer) {
      this.statusIsError = true;
      this.statusMessage = ui('请输入验证内容', this.locale);
      return;
    }
    this.busy = true;
    this.statusIsError = false;
    this.statusMessage = action === 'switch_method'
      ? ui('正在切换其他验证方式…', this.locale)
      : ui('正在提交验证信息…', this.locale);
    try {
      const res = await this.bridgeClient.submitCloudLoginChallenge(
        this.challengeSessionId,
        answer,
        this.serverUrl,
        this.token,
        action
      );
      this.handleLoginResult(res);
    } catch (err) {
      this.statusIsError = true;
      this.statusMessage = (err as Error)?.message || ui('提交验证失败，请重试', this.locale);
    } finally {
      this.busy = false;
    }
  }

  build() {
    Column({ space: 10 }) {
      Column({ space: 4 }) {
        Text(ui('VPS 云端直接登录 X（推荐 · 防风控）', this.locale))
          .fontSize(15).fontWeight(FontWeight.Bold).fontColor(INK)
        if (!this.compact) {
          Text(ui('直接在你自己的 VPS 桌面浏览器内完成登录，彻底不经过手机 WebView。支持二步验证（2FA）：提交账号和密码后，若账号开启了验证器 App、邮箱/短信验证码或备用码，将自动弹出验证码输入框；密码仅本次提交，绝不保存。', this.locale))
            .fontSize(12.5).lineHeight(18).fontColor(MUTED)
        }
      }.width('100%').alignItems(HorizontalAlign.Start)

      if (!this.challengeSessionId) {
        TextInput({ text: this.identifier, placeholder: ui('X 用户名 / 邮箱 / 手机号', this.locale) })
          .width('100%').height(42).backgroundColor(PAPER).borderRadius(10)
          .border({ width: 0.7, color: RULE })
          .enabled(!this.busy)
          .onChange((v: string) => { this.identifier = v; })

        TextInput({ text: this.password, placeholder: ui('X 登录密码（仅本次使用，不保存）', this.locale) })
          .type(InputType.Password)
          .width('100%').height(42).backgroundColor(PAPER).borderRadius(10)
          .border({ width: 0.7, color: RULE })
          .enabled(!this.busy)
          .onChange((v: string) => { this.password = v; })

        Button(this.busy ? ui('正在云端登录 X…', this.locale) : ui('在 VPS 云端登录 X', this.locale))
          .width('100%').height(42).fontSize(14).fontWeight(FontWeight.Medium)
          .fontColor(accentForeground(this.accent)).backgroundColor(this.accent)
          .enabled(!this.busy)
          .onClick(() => this.submitStart())
      } else {
        Column({ space: 8 }) {
          Text(this.challengeType === 'choose_method'
            ? ui('选择验证方式', this.locale)
            : (this.challengeType === '2fa' ? ui('二步验证（2FA / 验证码）', this.locale) : ui('X 安全确认', this.locale)))
            .fontSize(14).fontWeight(FontWeight.Bold).fontColor(this.accent)
          Text(this.challengePrompt)
            .fontSize(13).lineHeight(19).fontColor(INK)

          if (this.challengeType === 'choose_method') {
            if (this.challengeChoices.length > 0) {
              Column({ space: 8 }) {
                ForEach(this.challengeChoices, (choice: string) => {
                  Row({ space: 8 }) {
                    Text(choice)
                      .fontSize(13.5)
                      .fontWeight(FontWeight.Medium)
                      .fontColor(INK)
                      .lineHeight(19)
                      .layoutWeight(1)
                    SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(15).fontColor([MUTED])
                  }
                  .width('100%')
                  .constraintSize({ minHeight: 44 })
                  .padding({ left: 14, right: 12, top: 10, bottom: 10 })
                  .borderRadius(10)
                  .backgroundColor(PAPER)
                  .border({ width: 0.8, color: RULE })
                  .enabled(!this.busy)
                  .onClick(() => this.submitChallenge(choice))
                }, (choice: string) => choice)
              }.width('100%')
            } else {
              Text(ui('当前页面未解析到可点击选项，请点击下方切换验证方式或重新发起登录。', this.locale))
                .fontSize(12.5).lineHeight(18).fontColor(MUTED)
              if (this.canSwitchMethod) {
                Button(this.switchMethodLabel || ui('切换其他验证方式', this.locale))
                  .width('100%').height(38).fontSize(13)
                  .fontColor(accentForeground(this.accent)).backgroundColor(this.accent)
                  .enabled(!this.busy)
                  .onClick(() => this.submitChallenge(this.switchMethodLabel, 'switch_method'))
              }
            }

            Button(ui('取消', this.locale))
              .width('100%').height(38).fontSize(13.5)
              .fontColor(MUTED).backgroundColor(PAPER)
              .enabled(!this.busy)
              .onClick(() => this.resetChallenge())
          } else {
            TextInput({
              text: this.challengeAnswer,
              placeholder: this.challengeType === '2fa'
                ? ui('输入 6 位验证器 / 邮箱 / 短信验证码或备用码', this.locale)
                : ui('输入用户名、邮箱或手机号', this.locale)
            })
              .width('100%').height(42).backgroundColor(PAPER).borderRadius(10)
              .border({ width: 0.7, color: RULE })
              .enabled(!this.busy)
              .onChange((v: string) => { this.challengeAnswer = v; })
            Row({ space: 10 }) {
              Button(ui('取消', this.locale))
                .layoutWeight(1).height(40).fontSize(14)
                .fontColor(INK).backgroundColor(PAPER)
                .enabled(!this.busy)
                .onClick(() => this.resetChallenge())
              Button(this.busy ? ui('提交中…', this.locale) : ui('提交验证', this.locale))
                .layoutWeight(2).height(40).fontSize(14)
                .fontColor(accentForeground(this.accent)).backgroundColor(this.accent)
                .enabled(!this.busy)
                .onClick(() => this.submitChallenge())
            }.width('100%')

            if (this.canSwitchMethod) {
              Button(this.switchMethodLabel || ui('切换其他验证方式', this.locale))
                .width('100%').height(36).fontSize(12.5)
                .fontColor(this.accent).backgroundColor(Color.Transparent)
                .enabled(!this.busy)
                .onClick(() => this.submitChallenge(this.switchMethodLabel, 'switch_method'))
            }
          }
        }.width('100%').alignItems(HorizontalAlign.Start)
      }

      if (this.statusMessage) {
        Text(this.statusMessage)
          .fontSize(12.5).lineHeight(18)
          .fontColor(this.statusIsError ? '#C54A50' : '#188038')
          .width('100%')
      }

      if ((this.captchaTriggered || this.statusIsError || (this.challengeSessionId && this.challengeType === 'choose_method' && this.challengeChoices.length === 0)) && this.onFallbackLocalSync) {
        Button(ui('改用本机网页登录并同步到云端', this.locale))
          .width('100%').height(38).fontSize(13)
          .fontColor(INK).backgroundColor(PAPER)
          .border({ width: 0.7, color: RULE })
          .onClick(() => {
            if (this.onFallbackLocalSync) this.onFallbackLocalSync();
          })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(14)
    .borderRadius(14)
    .backgroundColor(SOFT)
  }
}
