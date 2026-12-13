# `@qmart/qid-sdk` (HarmonyOS HAR)

QID 统一认证与资源能力门控 HarmonyOS SDK，支持：
1. **Qmart 本机一键 SSO（Broker 模式）**：检测到本机已安装 Qmart 时，静默拉起 `com.cex.qmart / QidSsoAbility` 一键授权，由 QID 服务端签发绑定目标 `client_id` + PKCE `S256` 的一次性 `authorization_code`（零 Token 泄漏）；未安装 Qmart 时自动无感回退标准浏览器 OIDC `start / poll`（100% 符合 AppGallery 合规要求）。
2. **单飞自动刷新**：`QidSdk.getBearerToken()` 可直接传给 `@qmart/bug-sdk` 的 `authTokenProvider` 及业务后端（`qilo-push` / `qodex-cloud`）。
3. **24h 离线 RS256 权益验签 & Capability Gate**：`await QidSdk.hasCapability('cap:push.realtime')`。

## 10 行接入示例

```ts
import { QidSdk } from '@qmart/qid-sdk';
import { QmartBugSdk } from '@qmart/bug-sdk';

// 1. EntryAbility.onCreate 初始化
await QidSdk.init(this.context, {
  clientId: 'qid_app_qly',
  redirectUri: 'qly://auth/callback',
});

// 2. 与 @qmart/bug-sdk 联动身份
QmartBugSdk.init(this.context, {
  endpoint: 'https://mart.qabc.net',
  ingestKey: 'qmb_live_...',
  authTokenProvider: () => QidSdk.getBearerToken(),
});

// 3. 一键登录（装了 Qmart 自动拉起 Qmart 授权，没装自动走浏览器）
const res = await QidSdk.signIn(uiContext);

// 4. 校验资源能力
const canUseRealtimePush = await QidSdk.hasCapability('cap:push.realtime');
```
