import { common } from '@kit.AbilityKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { accentForeground, DEFAULT_ACCENT } from '../data/AppearancePreferences';
import {
  BRIDGE_SSH_HOST_KEY,
  BRIDGE_SSH_PASSWORD_KEY,
  BRIDGE_SSH_SAVE_CREDS_KEY,
  BRIDGE_SSH_USER_KEY,
  BRIDGE_TOKEN_KEY,
  BRIDGE_URL_KEY,
  saveBridgeSettings
} from '../data/BridgePreferences';
import { QidPushService } from '../core/QidPushService';
import { RemoteBridgeClient } from '../core/RemoteBridgeClient';
import {
  deployBridgeViaSsh,
  DnsCheckResult,
  extractHostFromBridgeUrl,
  normalizeDomainInput,
  parseHostAndPort,
  testVpsSshConnection,
  verifyDomainDns,
  VpsInstallOutput
} from '../core/VpsDeployService';
import { ui } from '../i18n/LanguageSettings';
import { CloudLoginCard } from './CloudLoginCard';
import { INK, MUTED, PAPER, RULE, SOFT } from './PostCard';

@Component
export struct VpsInstallerWizard {
  @StorageProp('qyxAccent') private accent: string = DEFAULT_ACCENT;
  @StorageProp('qyxLocale') private locale: string = 'zh-Hans';
  @StorageProp(BRIDGE_URL_KEY) private existingBridgeUrl: string = '';
  @StorageProp(BRIDGE_TOKEN_KEY) private existingBridgeToken: string = '';
  @StorageProp(BRIDGE_SSH_HOST_KEY) private savedSshHost: string = '';
  @StorageProp(BRIDGE_SSH_USER_KEY) private savedSshUser: string = 'root';
  @StorageProp(BRIDGE_SSH_PASSWORD_KEY) private savedSshPassword: string = '';
  @StorageProp(BRIDGE_SSH_SAVE_CREDS_KEY) private savedSshKeepFlag: boolean = true;
  @Prop upgradeDomainOnly: boolean = false;
  @Prop handle: string = '';
  onOpenLocalLogin: () => void = () => {};
  onBridgeSessionSynced: (handle: string, name: string, avatar: string) => void = () => {};
  onCompleted: () => void = () => {};

  // Wizard step:
  // 1 = SSH + Domain + Consent
  // 2 = DNS Setup & Check (skipped when no domain)
  // 3 = Automatic SSH Deployment + Cert Issuance + Pull Token
  // 4 = X Account Login (Cloud Login / Local Cookie Sync) — skipped in upgradeDomainOnly if already signed in
  // 5 = Review & Confirm Start Service
  @State private step: number = 1;
  @State private hostInput: string = '';
  @State private userInput: string = 'root';
  @State private passwordInput: string = '';
  @State private domainInput: string = '';
  @State private saveSshForAutoUpgrade: boolean = true;
  @State private consentAccepted: boolean = false;

  @State private sshTesting: boolean = false;
  @State private sshTestNote: string = '';
  @State private sshTestOk: boolean = false;

  @State private dnsChecking: boolean = false;
  @State private dnsResult: DnsCheckResult | null = null;

  @State private deploying: boolean = false;
  @State private deployStage: string = '';
  @State private deployLogs: string[] = [];
  @State private deployError: string = '';
  @State private installOutput: VpsInstallOutput | null = null;
  @State private httpsHealthOk: boolean = false;

  @State private loginSyncBusy: boolean = false;
  @State private loginStatusNote: string = '';
  @State private loginSyncedHandle: string = '';
  @State private loginNeedLocalWeb: boolean = false;
  @State private finishing: boolean = false;

  private readonly bridgeClient: RemoteBridgeClient = new RemoteBridgeClient();
  private readonly logScroller: Scroller = new Scroller();

  aboutToAppear(): void {
    this.saveSshForAutoUpgrade = this.savedSshKeepFlag;
    if (this.savedSshHost) {
      this.hostInput = this.savedSshHost;
    } else if (this.upgradeDomainOnly && this.existingBridgeUrl) {
      this.hostInput = extractHostFromBridgeUrl(this.existingBridgeUrl);
    }
    if (this.savedSshUser) {
      this.userInput = this.savedSshUser;
    }
    if (this.savedSshPassword) {
      this.passwordInput = this.savedSshPassword;
    }
    if (this.upgradeDomainOnly) {
      this.consentAccepted = true;
    }
  }

  private copyText(content: string, label: string): void {
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, content);
      pasteboard.getSystemPasteboard().setData(data).then(() => {
        this.getUIContext().getPromptAction().showToast({ message: label });
      }).catch(() => {});
    } catch (_) {}
  }

  private cleanDomain(): string {
    return normalizeDomainInput(this.domainInput);
  }

  private parsedHost(): string {
    return parseHostAndPort(this.hostInput).host;
  }

  private appendLog(line: string): void {
    const clean = (line || '').trim();
    if (!clean) return;
    // Never echo raw token in visible scroll log
    const safeLine = clean.startsWith('QWITTER_INSTALL_RESULT=') ? '[qwitter-installer] 已拉取服务端配置与访问密钥' : clean;
    if (safeLine.includes('[STEP]')) {
      this.deployStage = safeLine.replace(/^.*\[STEP\]\s*/, '');
    }
    const next = this.deployLogs.slice(-140);
    next.push(safeLine);
    this.deployLogs = next;
    setTimeout(() => {
      try {
        this.logScroller.scrollEdge(Edge.Bottom);
      } catch (_) {}
    }, 30);
  }

  private async proceedFromStep1(): Promise<void> {
    if (this.sshTesting) return;
    const host = this.parsedHost();
    if (!host) {
      this.sshTestOk = false;
      this.sshTestNote = ui('请填写 VPS IP 地址', this.locale);
      return;
    }
    if (!this.userInput.trim() || !this.passwordInput) {
      this.sshTestOk = false;
      this.sshTestNote = ui('请填写 SSH 用户名与密码', this.locale);
      return;
    }
    if (this.upgradeDomainOnly && !this.cleanDomain()) {
      this.sshTestOk = false;
      this.sshTestNote = ui('请填写有效的域名（例如 relay.example.com）', this.locale);
      return;
    }
    if (this.domainInput.trim().length > 0 && !this.cleanDomain()) {
      this.sshTestOk = false;
      this.sshTestNote = ui('域名格式无效，请填写如 relay.example.com 的域名', this.locale);
      return;
    }
    if (!this.upgradeDomainOnly && !this.consentAccepted) {
      this.sshTestOk = false;
      this.sshTestNote = ui('请先勾选确认将 X 登录信息托管到你自己的 VPS', this.locale);
      return;
    }

    this.sshTesting = true;
    this.sshTestNote = ui('正在验证 SSH 连通性与登录凭据…', this.locale);
    this.sshTestOk = false;
    try {
      const res = await testVpsSshConnection(this.hostInput, this.userInput, this.passwordInput);
      if (!res.ok) {
        this.sshTestOk = false;
        this.sshTestNote = res.error || ui('SSH 连接失败，请检查 IP、端口、用户名和密码', this.locale);
        return;
      }
      this.sshTestOk = true;
      this.sshTestNote = ui('✓ SSH 连接验证通过', this.locale);
      if (this.cleanDomain()) {
        this.step = 2;
        this.runDnsCheck();
      } else {
        this.step = 3;
        this.runAutoDeploy();
      }
    } finally {
      this.sshTesting = false;
    }
  }

  private async runDnsCheck(): Promise<void> {
    if (this.dnsChecking) return;
    const dom = this.cleanDomain();
    if (!dom) return;
    this.dnsChecking = true;
    try {
      this.dnsResult = await verifyDomainDns(dom, this.parsedHost());
    } finally {
      this.dnsChecking = false;
    }
  }

  private async runAutoDeploy(): Promise<void> {
    if (this.deploying) return;
    this.deploying = true;
    this.deployError = '';
    this.installOutput = null;
    this.httpsHealthOk = false;
    this.deployLogs = [];
    this.deployStage = this.upgradeDomainOnly
      ? ui('正在为已有 VPS 部署 Caddy 自动 HTTPS 与证书轮换…', this.locale)
      : ui('正在连接 VPS 并自动部署 Qwitter Bridge…', this.locale);

    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const usedHost = this.hostInput.trim();
      const usedUser = this.userInput.trim() || 'root';
      const usedPassword = this.passwordInput;
      const out = await deployBridgeViaSsh(
        context,
        usedHost,
        usedUser,
        usedPassword,
        this.cleanDomain(),
        this.upgradeDomainOnly,
        (line: string) => this.appendLog(line)
      );
      // Wipe SSH password from component memory right after deployment finishes!
      this.passwordInput = '';

      if (!out.ok || !out.token || !out.url) {
        this.deployError = out.error || ui('自动部署失败，请检查日志后重试', this.locale);
        return;
      }
      this.installOutput = out;
      this.deployStage = ui('正在检测域名 DNS 与 HTTPS 连通性并拉取服务状态…', this.locale);

      // Save URL & pulled Bridge Token immediately (plus local-only SSH info if user opted in for auto-upgrades)
      await saveBridgeSettings(context, {
        serverUrl: out.url,
        token: out.token,
        sshSaveCreds: this.saveSshForAutoUpgrade,
        sshHost: this.saveSshForAutoUpgrade ? usedHost : '',
        sshUser: this.saveSshForAutoUpgrade ? usedUser : 'root',
        sshPassword: this.saveSshForAutoUpgrade ? usedPassword : ''
      });

      this.httpsHealthOk = await this.bridgeClient.checkPublicHealth(out.url);
      let existingHandle = '';
      try {
        const st = await this.bridgeClient.testStatus(out.url, out.token);
        if (st.signedIn && st.handle) {
          existingHandle = st.handle;
          this.loginSyncedHandle = st.handle;
        }
      } catch (_) {}

      // Sync QID push identity silently if already logged into QID
      QidPushService.syncToConfiguredBridgeSilently(true, out.url, out.token).catch(() => {});

      this.appendLog('[Qwitter] ✓ 已拉取访问令牌并保存至本机安全配置');
      if (this.upgradeDomainOnly && existingHandle) {
        this.step = 5;
      } else {
        this.step = 4;
      }
    } catch (err) {
      this.passwordInput = '';
      this.deployError = (err as Error)?.message || ui('远程部署过程发生异常', this.locale);
    } finally {
      this.deploying = false;
    }
  }

  private async uploadLocalCookiesToVps(): Promise<void> {
    if (this.loginSyncBusy || !this.installOutput) return;
    this.loginSyncBusy = true;
    this.loginNeedLocalWeb = false;
    this.loginStatusNote = ui('正在将本机 X 登录态上传至你的私人 VPS…', this.locale);
    try {
      const res = await this.bridgeClient.syncCookiesFromWebView(
        this.handle,
        '',
        '',
        this.installOutput.url,
        this.installOutput.token
      );
      if (!res.ok) {
        this.loginStatusNote = res.error || ui('本机尚未登录 X，建议直接使用上方「VPS 云端直接登录 X」', this.locale);
        if (this.loginStatusNote.includes('尚未登录')) {
          this.loginNeedLocalWeb = true;
        }
        return;
      }
      this.loginSyncedHandle = res.handle || this.handle || 'x';
      this.loginStatusNote = `✓ 已上传本机登录态 @${this.loginSyncedHandle}（已预抓 ${res.seededPosts} 条推文）`;
      this.onBridgeSessionSynced(res.handle, res.name, res.avatar);
      this.step = 5;
    } catch (err) {
      this.loginStatusNote = (err as Error)?.message || ui('上传登录态失败，请重试', this.locale);
    } finally {
      this.loginSyncBusy = false;
    }
  }

  private async confirmStartService(): Promise<void> {
    if (this.finishing || !this.installOutput) return;
    this.finishing = true;
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      await saveBridgeSettings(context, {
        enabled: true,
        serverUrl: this.installOutput.url,
        token: this.installOutput.token
      });
      await QidPushService.syncToConfiguredBridgeSilently(true, this.installOutput.url, this.installOutput.token);
      this.getUIContext().getPromptAction().showToast({
        message: this.upgradeDomainOnly
          ? ui('已升级并切换至 HTTPS 域名服务！', this.locale)
          : ui('私人中继服务器已启用！', this.locale)
      });
      this.onCompleted();
    } finally {
      this.finishing = false;
    }
  }

  @Builder
  stepHeader() {
    Row({ space: 6 }) {
      ForEach([1, 2, 3, 4, 5], (idx: number) => {
        Column()
          .layoutWeight(1)
          .height(4)
          .borderRadius(2)
          .backgroundColor(this.step >= idx ? this.accent : SOFT)
      }, (idx: number) => idx.toString())
    }.width('100%').margin({ bottom: 6 })
  }

  @Builder
  step1View() {
    Column({ space: 14 }) {
      Column({ space: 6 }) {
        Text(this.upgradeDomainOnly
          ? ui('为已有 VPS 补绑域名与自动 HTTPS', this.locale)
          : ui('一键部署你的私人中继服务器（VPS）', this.locale))
          .fontSize(16).fontWeight(FontWeight.Bold).fontColor(INK)
        Text(this.upgradeDomainOnly
          ? ui('将为你的既有 VPS 增量部署 Caddy + Let\'s Encrypt 自动证书与每 60 天自动轮换，完美兼容 Cloudflare 代理保护，保留已有访问令牌、缓存、X 登录态与 Q Push 绑定，零数据丢失。', this.locale)
          : ui('输入你的 Linux VPS SSH 信息（Debian / Ubuntu / CentOS / Rocky 等），Qwitter 将自动安装 Docker、部署服务端、签发 HTTPS 证书并拉取访问密钥。', this.locale))
          .fontSize(13).lineHeight(19).fontColor(MUTED)
      }
      .width('100%').alignItems(HorizontalAlign.Start)
      .padding(14).borderRadius(14).backgroundColor(SOFT)

      Column({ space: 6 }) {
        Text(ui('VPS IP 地址（非 22 端口可写 IP:端口）', this.locale)).fontSize(14).fontWeight(FontWeight.Medium).fontColor(INK)
        TextInput({ text: this.hostInput, placeholder: '例如 203.0.113.10 或 203.0.113.10:2222' })
          .width('100%').height(42).backgroundColor(SOFT).borderRadius(10)
          .onChange((v: string) => { this.hostInput = v; })
      }.width('100%').alignItems(HorizontalAlign.Start)

      Row({ space: 10 }) {
        Column({ space: 6 }) {
          Text(ui('SSH 用户名', this.locale)).fontSize(14).fontWeight(FontWeight.Medium).fontColor(INK)
          TextInput({ text: this.userInput, placeholder: 'root' })
            .width('100%').height(42).backgroundColor(SOFT).borderRadius(10)
            .onChange((v: string) => { this.userInput = v; })
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)

        Column({ space: 6 }) {
          Text(ui('SSH 密码', this.locale)).fontSize(14).fontWeight(FontWeight.Medium).fontColor(INK)
          TextInput({ text: this.passwordInput, placeholder: ui('仅用于本次直连', this.locale) })
            .type(InputType.Password)
            .width('100%').height(42).backgroundColor(SOFT).borderRadius(10)
            .onChange((v: string) => { this.passwordInput = v; })
        }.layoutWeight(1.4).alignItems(HorizontalAlign.Start)
      }.width('100%')

      Column({ space: 6 }) {
        Text(this.upgradeDomainOnly
          ? ui('绑定域名（必填，用于开启 HTTPS）', this.locale)
          : ui('绑定域名（可选，强烈推荐开启 HTTPS 与 Cloudflare 保护）', this.locale))
          .fontSize(14).fontWeight(FontWeight.Medium).fontColor(INK)
        TextInput({ text: this.domainInput, placeholder: '例如 relay.example.com' })
          .width('100%').height(42).backgroundColor(SOFT).borderRadius(10)
          .onChange((v: string) => { this.domainInput = v; })
      }.width('100%').alignItems(HorizontalAlign.Start)

      Row({ space: 8 }) {
        Checkbox({ name: 'vps_save_ssh' })
          .select(this.saveSshForAutoUpgrade)
          .selectedColor(this.accent)
          .onChange((checked: boolean) => { this.saveSshForAutoUpgrade = checked; })
        Text(ui('仅在本机保存服务器 SSH 信息，后续 App 更新时自动升级服务端 API（绝不经云端或软总线同步）', this.locale))
          .fontSize(12.5).lineHeight(18).fontColor(INK).layoutWeight(1)
      }
      .width('100%')
      .padding({ left: 10, right: 10, top: 8, bottom: 8 })
      .borderRadius(10)
      .backgroundColor(SOFT)
      .onClick(() => { this.saveSshForAutoUpgrade = !this.saveSshForAutoUpgrade; })

      // Mandatory explicit disclosure before proceeding
      if (!this.upgradeDomainOnly) {
        Column({ space: 8 }) {
          Text(ui('隐私与安全告知', this.locale)).fontSize(14).fontWeight(FontWeight.Bold).fontColor('#B26A00')
          Text(ui('1. 部署完成后，你可以选择在自己的 VPS 上直接云端登录 X（免手机 WebView 防风控），或由 Qwitter 自动将本机 X 登录信息上传至你自己提供的这台 VPS。\n2. 你的 SSH 凭据仅用于本机直连你自己的 VPS（若勾选上方选项则仅保存在本机，绝不上传至任何第三方）。', this.locale))
            .fontSize(12.5).lineHeight(18).fontColor(INK)
          Row({ space: 8 }) {
            Checkbox({ name: 'vps_consent' })
              .select(this.consentAccepted)
              .selectedColor(this.accent)
              .onChange((checked: boolean) => { this.consentAccepted = checked; })
            Text(ui('我已知晓并同意将 X 会话托管到我自己提供的 VPS', this.locale))
              .fontSize(13).fontWeight(FontWeight.Medium).fontColor(INK).layoutWeight(1)
          }
          .width('100%')
          .onClick(() => { this.consentAccepted = !this.consentAccepted; })
        }
        .width('100%').alignItems(HorizontalAlign.Start)
        .padding(12).borderRadius(12).backgroundColor(SOFT)
        .border({ width: 0.8, color: RULE })
      }

      if (this.sshTestNote) {
        Text(this.sshTestNote)
          .fontSize(13).lineHeight(18)
          .fontColor(this.sshTestOk ? '#188038' : '#C54A50')
          .width('100%')
      }

      Button(this.sshTesting
        ? ui('正在连接并验证 SSH…', this.locale)
        : (this.cleanDomain() ? ui('下一步：配置域名解析', this.locale) : ui('下一步：开始自动部署', this.locale)))
        .width('100%').height(44).fontSize(15).fontWeight(FontWeight.Medium)
        .fontColor(accentForeground(this.accent)).backgroundColor(this.accent)
        .enabled(!this.sshTesting)
        .onClick(() => this.proceedFromStep1())
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  @Builder
  step2DnsView() {
    Column({ space: 14 }) {
      Column({ space: 6 }) {
        Text(ui('第 2 步 · 添加域名 DNS 解析', this.locale)).fontSize(16).fontWeight(FontWeight.Bold).fontColor(INK)
        Text(ui('请前往你的域名服务商（如 Cloudflare、DNSPod、阿里云等）添加如下 A 记录，解析生效后点击下方开始自动签发 HTTPS 证书：', this.locale))
          .fontSize(13).lineHeight(19).fontColor(MUTED)
      }.width('100%').alignItems(HorizontalAlign.Start)

      Column({ space: 10 }) {
        Row() {
          Text(ui('记录类型', this.locale)).fontSize(13).fontColor(MUTED).width(76)
          Text('A').fontSize(14).fontWeight(FontWeight.Bold).fontColor(INK)
        }.width('100%')
        Divider().color(RULE)
        Row() {
          Text(ui('域名', this.locale)).fontSize(13).fontColor(MUTED).width(76)
          Text(this.cleanDomain()).fontSize(14).fontWeight(FontWeight.Medium).fontColor(INK).layoutWeight(1)
        }.width('100%')
        Divider().color(RULE)
        Row() {
          Text(ui('指向 IP', this.locale)).fontSize(13).fontColor(MUTED).width(76)
          Text(this.parsedHost()).fontSize(14).fontWeight(FontWeight.Bold).fontColor(this.accent).layoutWeight(1)
          Button(ui('复制 IP', this.locale))
            .height(30).fontSize(12).fontColor(INK).backgroundColor(PAPER)
            .onClick(() => this.copyText(this.parsedHost(), ui('已复制 VPS IP', this.locale)))
        }.width('100%').alignItems(VerticalAlign.Center)
      }
      .width('100%').padding(14).borderRadius(14).backgroundColor(SOFT)

      Column({ space: 4 }) {
        Text(ui('Cloudflare 保护兼容说明', this.locale)).fontSize(13.5).fontWeight(FontWeight.Bold).fontColor(INK)
        Text(ui('• 支持「仅 DNS（灰云）」直连，也支持开启「代理（橙云）」隐藏源站 IP。\n• 开启橙云代理时，Cloudflare「SSL/TLS」保持「自动（Automatic）」「灵活（Flexible）」或「完全（Full）」均可直接兼容，无需改为严格模式，不影响同域名其他业务。\n• 请确认 VPS 安全组已放行 TCP 80 与 443 端口。', this.locale))
          .fontSize(12.5).lineHeight(18).fontColor(MUTED)
      }
      .width('100%').alignItems(HorizontalAlign.Start)
      .padding(12).borderRadius(12).backgroundColor(SOFT)

      if (this.dnsResult) {
        Text(this.dnsResult.summary)
          .fontSize(13).lineHeight(19)
          .fontColor(this.dnsResult.matchesVpsIp || this.dnsResult.likelyCloudflare ? '#188038' : '#B26A00')
          .width('100%').padding(12).borderRadius(12).backgroundColor(SOFT)
      }

      Row({ space: 10 }) {
        Button(this.dnsChecking ? ui('检测中…', this.locale) : ui('检测 DNS 是否生效', this.locale))
          .layoutWeight(1).height(42).fontSize(14)
          .fontColor(INK).backgroundColor(SOFT)
          .enabled(!this.dnsChecking)
          .onClick(() => this.runDnsCheck())

        Button(ui('我已添加解析，开始部署', this.locale))
          .layoutWeight(1.3).height(42).fontSize(14).fontWeight(FontWeight.Medium)
          .fontColor(accentForeground(this.accent)).backgroundColor(this.accent)
          .onClick(() => {
            this.step = 3;
            this.runAutoDeploy();
          })
      }.width('100%')

      Button(ui('返回修改信息', this.locale))
        .width('100%').height(38).fontSize(13).fontColor(MUTED).backgroundColor(Color.Transparent)
        .onClick(() => { this.step = 1; })
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  @Builder
  step3DeployView() {
    Column({ space: 14 }) {
      Row({ space: 10 }) {
        if (this.deploying) {
          LoadingProgress().width(22).height(22).color(this.accent)
        }
        Column({ space: 2 }) {
          Text(this.deploying
            ? ui('正在自动部署并签发证书…', this.locale)
            : (this.deployError ? ui('部署未完成', this.locale) : ui('部署已完成', this.locale)))
            .fontSize(16).fontWeight(FontWeight.Bold).fontColor(this.deployError ? '#C54A50' : INK)
          if (this.deployStage) {
            Text(this.deployStage).fontSize(13).fontColor(MUTED)
          }
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      }.width('100%')

      Text(ui('首次安装会拉取 Docker 与浏览器镜像，通常耗时 1–3 分钟，请保持页面在前台。', this.locale))
        .fontSize(12.5).fontColor(MUTED)

      Scroll(this.logScroller) {
        Column({ space: 3 }) {
          ForEach(this.deployLogs, (line: string, idx: number) => {
            Text(line)
              .fontSize(11.5)
              .lineHeight(16)
              .fontColor('#D0D7DE')
              .width('100%')
          }, (_line: string, idx: number) => idx.toString())
        }.width('100%').alignItems(HorizontalAlign.Start).padding(10)
      }
      .width('100%')
      .height(260)
      .borderRadius(12)
      .backgroundColor('#161B22')
      .scrollBar(BarState.Auto)

      if (this.deployError) {
        Text(this.deployError)
          .fontSize(13).lineHeight(18).fontColor('#C54A50').width('100%')
        Row({ space: 10 }) {
          Button(ui('返回修改信息', this.locale))
            .layoutWeight(1).height(40).fontSize(14).fontColor(INK).backgroundColor(SOFT)
            .onClick(() => { this.step = 1; })
          Button(ui('重新输入密码重试', this.locale))
            .layoutWeight(1).height(40).fontSize(14)
            .fontColor(accentForeground(this.accent)).backgroundColor(this.accent)
            .onClick(() => { this.step = 1; })
        }.width('100%')
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  @Builder
  step4LoginView() {
    Column({ space: 14 }) {
      Column({ space: 4 }) {
        Text(ui('第 4 步 · 在 VPS 上登录 X 账号', this.locale)).fontSize(16).fontWeight(FontWeight.Bold).fontColor(INK)
        Text(ui('服务端代码、HTTPS 证书与访问密钥已全部就绪！请选择下方任意一种方式让你的私人 VPS 登录 X：', this.locale))
          .fontSize(13).lineHeight(19).fontColor(MUTED)
      }.width('100%').alignItems(HorizontalAlign.Start)

      if (this.installOutput) {
        // Option 1 (Recommended): Direct Cloud X Login on VPS Firefox
        CloudLoginCard({
          serverUrl: this.installOutput.url,
          token: this.installOutput.token,
          onSuccess: (h: string, n: string, a: string) => {
            this.loginSyncedHandle = h || 'x';
            this.onBridgeSessionSynced(h, n, a);
            this.step = 5;
          },
          onFallbackLocalSync: () => this.uploadLocalCookiesToVps()
        })

        // Option 2: Upload local WebView X cookies to VPS
        Column({ space: 8 }) {
          Text(ui('或：自动上传本机已登录的 X 会话', this.locale))
            .fontSize(14).fontWeight(FontWeight.Medium).fontColor(INK)
          Text(ui('若本机已在 Qwitter 内登录过 X，可直接一键将 Cookie 上传到你的 VPS。', this.locale))
            .fontSize(12.5).lineHeight(18).fontColor(MUTED)
          Button(this.loginSyncBusy ? ui('正在上传本机登录态…', this.locale) : ui('自动上传本机 X 登录态到 VPS', this.locale))
            .width('100%').height(40).fontSize(14)
            .fontColor(INK).backgroundColor(PAPER)
            .enabled(!this.loginSyncBusy)
            .onClick(() => this.uploadLocalCookiesToVps())

          if (this.loginStatusNote) {
            Text(this.loginStatusNote).fontSize(12.5).lineHeight(18).fontColor(MUTED)
          }
          if (this.loginNeedLocalWeb) {
            Button(ui('前往本机登录 X', this.locale))
              .height(34).fontSize(13)
              .fontColor(accentForeground(this.accent)).backgroundColor(this.accent)
              .onClick(() => this.onOpenLocalLogin())
          }
        }
        .width('100%').alignItems(HorizontalAlign.Start)
        .padding(14).borderRadius(14).backgroundColor(SOFT)
      }

      Button(ui('稍后再登录，先确认并启用服务', this.locale))
        .width('100%').height(38).fontSize(13).fontColor(MUTED).backgroundColor(Color.Transparent)
        .onClick(() => { this.step = 5; })
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  @Builder
  step5ConfirmView() {
    Column({ space: 14 }) {
      Column({ space: 6 }) {
        Text(this.upgradeDomainOnly
          ? ui('✓ 域名 HTTPS 与证书自动轮换已就绪', this.locale)
          : ui('✓ 你的私人中继服务器已部署完成', this.locale))
          .fontSize(17).fontWeight(FontWeight.Bold).fontColor('#188038')
        Text(ui('请确认以下连接信息，点击下方按钮立即启用服务并结束引导：', this.locale))
          .fontSize(13).fontColor(MUTED)
      }.width('100%').alignItems(HorizontalAlign.Start)

      if (this.installOutput) {
        Column({ space: 10 }) {
          Row() {
            Text(ui('服务地址', this.locale)).fontSize(13).fontColor(MUTED).width(78)
            Text(this.installOutput.url).fontSize(14).fontWeight(FontWeight.Bold).fontColor(INK).layoutWeight(1)
          }.width('100%')
          Divider().color(RULE)
          Row() {
            Text(ui('HTTPS 证书', this.locale)).fontSize(13).fontColor(MUTED).width(78)
            Text(this.installOutput.https
              ? (this.httpsHealthOk || this.installOutput.httpsVerified
                ? ui('✓ Let\'s Encrypt 已签发（自动轮换）', this.locale)
                : ui('已配置自动签发与轮换（等待 DNS/安全组生效）', this.locale))
              : ui('纯 IP 模式（后续可随时补绑域名 HTTPS）', this.locale))
              .fontSize(13).fontColor(this.installOutput.https ? '#188038' : MUTED).layoutWeight(1)
          }.width('100%')
          Divider().color(RULE)
          Row() {
            Text(ui('访问令牌', this.locale)).fontSize(13).fontColor(MUTED).width(78)
            Text(this.installOutput.token.slice(0, 10) + '••••••' + this.installOutput.token.slice(-4))
              .fontSize(13).fontColor(INK).layoutWeight(1)
            Button(ui('复制备份', this.locale))
              .height(28).fontSize(12).fontColor(INK).backgroundColor(PAPER)
              .onClick(() => this.copyText(this.installOutput!.token, ui('已复制访问令牌', this.locale)))
          }.width('100%').alignItems(VerticalAlign.Center)
          if (this.loginSyncedHandle) {
            Divider().color(RULE)
            Row() {
              Text(ui('X 账号', this.locale)).fontSize(13).fontColor(MUTED).width(78)
              Text('@' + this.loginSyncedHandle).fontSize(14).fontWeight(FontWeight.Medium).fontColor('#188038').layoutWeight(1)
            }.width('100%')
          }
        }
        .width('100%').padding(14).borderRadius(14).backgroundColor(SOFT)
      }

      Button(this.finishing
        ? ui('正在启用…', this.locale)
        : (this.upgradeDomainOnly ? ui('确认切换为 HTTPS 域名服务', this.locale) : ui('确认开始服务', this.locale)))
        .width('100%').height(46).fontSize(15).fontWeight(FontWeight.Bold)
        .fontColor(accentForeground(this.accent)).backgroundColor(this.accent)
        .enabled(!this.finishing)
        .onClick(() => this.confirmStartService())
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  build() {
    Column({ space: 12 }) {
      this.stepHeader()
      if (this.step === 1) {
        this.step1View()
      } else if (this.step === 2) {
        this.step2DnsView()
      } else if (this.step === 3) {
        this.step3DeployView()
      } else if (this.step === 4) {
        this.step4LoginView()
      } else {
        this.step5ConfirmView()
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding({ left: 22, right: 18, top: 10, bottom: 28 })
  }
}
