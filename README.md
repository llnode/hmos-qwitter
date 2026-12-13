# Qwitter

**云上鸿蒙原生 X 客户端**

Qwitter 是一款面向 **HarmonyOS NEXT（API 26+）** 手机、平板与 PC / 2in1 设备的原生 X（Twitter）客户端。基于 **ArkUI V2 + C++ 原生影音引擎（mpv / OHAudio）+ 私人中继双引擎** 构建，在兼顾原生流畅体验的同时，**全程不依赖任何 X 官方付费开发者 API**。

> 最新安装包下载：[GitHub Releases](https://github.com/llnode/hmos-qwitter/releases/latest)

---

## 核心特性

### 1. 双引擎模式：本地直连 & 私人中继服务器（VPS）

Qwitter 支持在 **本地直连模式** 与 **私人中继服务器（VPS）模式** 之间一键切换：

- **本地直连模式**：开箱即用，通过本机 ArkWeb 会话读取 X 时间线、评论、私信、通知与搜索，并由 ArkUI V2 原生渲染。
- **私人中继服务器（VPS）模式（推荐，配套 `qwitter-bridge v1.6.10`）**：
  - **0 后台 WebView & 默认按需刷新（零无感轮询）**：手机端完全关闭常驻隐藏网页进程；服务端默认关闭定时刷时间线与本人资料预缓（`FEED_POLL_INTERVAL_SEC=0`），用户未刷新时不主动请求 X。
  - **类官方 API 的极速体验 & 熔断降级**：由用户自有 VPS 托管普通 X 网页会话，通过纯 HTTP GraphQL 直连快通道（含 403/429/226 熔断冷却）+ 按需无头 Firefox 兜底，提供秒开级首页时间线、评论树、个人资料、搜索与官方「探索 / 趋势（Explore）」。
  - **全量云端互动**：点赞、转发、书签、发帖（含图片/视频）、回复、引用推文、删帖、关注/取关、隐藏/屏蔽、私信发送（含媒体、撤回与已读回执）全部在云端执行。
  - **XChat 加密私信（E2EE）原生级体验**：
    - 支持本地上报加密 PIN 在云端解锁 XChat 加密私信，通过纯 HTTP GraphQL 极速同步加密会话目录与精确时间戳，并自动修复头像、昵称与群组归并。
    - 点击会话优先由 SQLite 缓存秒开，同时后台非阻塞分页向上回溯全部历史加密消息，不卡顿、不超时。
    - **完整表情互动（Reactions）**：同时兼容普通私信与 XChat 加密私信，支持原生快捷表情与全量表情选择器添加/取消互动及既有互动角标回显。
  - **多 X 账号完全隔离（最多 8 个）**：支持「VPS 云端直接登录（含 2FA / 验证方式选择，防风控）」与「本机网页多账号同步」双通道；每个账号独立 SQLite 数据库与隔离目录，请求按 `X-Qwitter-Account` 严格路由隔离，App 内一键切换，同时跨账号互斥复用最多 1 个按需 Firefox 进程。
  - **云端浏览器翻译**：开启翻译后由云端完成非目标语种推文翻译并缓存，卡片直接展示译文，轻点「译文 / 原文」胶囊即可对照原语言。
  - **媒体直连代理**：支持经 VPS 代理图片、高清视频与 HLS 流（严格限制 X CDN 域名白名单），手机免常驻代理也可直连加载。
  - **仅限 App 内一键部署、自动 HTTPS 与安装后清理**：
    - 私人中继部署与升级均在 Qwitter App 内完成（不提供独立终端一键脚本）；自动配置 Caddy + Let's Encrypt HTTPS 证书签发与轮换，全面兼容 **Cloudflare 灰云 / 橙云（自动 / 灵活 / 完全模式，无需改严格模式）**。
    - 安装或升级完成后自动清理 VPS 上临时上传的部署包与中间源码，宿主机仅保留 `.env`、`data/` 与 Compose/Caddy 运行配置；后续需要更新时再由 App 推送新版包执行后删除。
    - 打开 App 自动检测服务端 API 版本；支持 **免 SSH 云端 API 热更新（OTA）**，校验与语法预检后 ~2 秒无感热重启，若启动 8 秒内异常自动回滚，稳定后自动清理旧版备份。
    - **同 QID 多终端独立令牌**：已配置私人 VPS 后，可在 App 内直接为其他 Qwitter 终端生成独立访问令牌（服务端仅存储 SHA-256 哈希），并强制校验**仅同一个 QID** 才可生成、接入与吊销。
  - **低占用与自愈资源治理**：
    - 精简版 Firefox 镜像（相比全量镜像缩减 ~80%），配合 SQLite 载荷精简 + Deflate 压缩、全表条数上限裁剪与跨全账户定期 WAL 截断，单用户长期存储远低于 1 GB，部署脚本自动回收宿主机多余 Build Cache。
    - 容器启用 `init: true`（`docker-init`）彻底杜绝僵尸进程；支持按 `/proc` 进程树真实 PSS 监控防内存泄漏（默认上限 `900 MB`）与 **Firefox 5 分钟空闲自动休眠**，空闲纯 HTTP 运行时容器内存可降至 **~60 MiB**（1C / 2 GB RAM 的轻量 VPS 亦可稳定运行）。

### 2. 原生影音与鸿蒙 6 交互体验

- **C++ 原生视频播放器（mpv + OHAudio）**：优先匹配带音轨 MP4 / 多轨道 HLS 音视频流、首片极速起播、短视频式后台队列预加载、全屏手势缩放拖动、设备方向自动感应旋转。
- **鸿蒙 6 液态玻璃（Liquid Glass）与细节打磨**：推文与资料页菜单采用 API 26 原生 `ImmersiveMaterial` 液态玻璃效果与触感反馈；首页可收起顶栏与状态栏渐进模糊、双击首页图标回顶并刷新、带翼小鸟图标振翅刷新动效。
- **多形态自适应**：支持手机竖屏、平板双栏与 **HarmonyOS PC / 2in1 沉浸式无边框标题栏融合**（右上角系统三键融合避让、侧边栏常驻），并自动适配车机 / 超级桌面显示布局。
- **个性化外观**：支持主题强调色、时间线布局紧凑度（紧凑 / 默认 / 宽松）、多款可选应用图标（默认珍珠蓝宝，桌面与应用内同步切换）与图片/视频清晰度偏好。

### 3. QID、Q Push 24 小时离线推送与软总线多端同步

- **QID 统一账户 & Q Push 离线推送**：登录 QID 后一键授权私人 VPS 持有 30 天自动续期令牌；开启推送后 VPS 采用随机抖动 + 空闲退避节律检查新回复、@提及、关注或私信并即时推送至绑定同一 QID 的设备（关闭推送时零后台请求）。
- **鸿蒙分布式软总线多端同步**：登录同一 QID 的鸿蒙手机 / 平板 / PC 间自动同步外观、布局紧凑度、图标、语言翻译、媒体清晰度及可选 VPS 中继配置（本机 SSH 凭据严格隔离在本地，绝不经软总线同步）。

---

## 快速上手

### 安装客户端

1. 前往 [Releases](https://github.com/llnode/hmos-qwitter/releases/latest) 下载最新的 `Qwitter-*-unsigned.hap`（附带 `.sha256` 校验文件）。
2. 使用个人开发者证书签名后安装至 HarmonyOS API 26+ 设备。

### 部署私人中继服务器（可选）

私人中继服务端仅支持在 Qwitter App 内执行一键部署与更新（不提供独立终端脚本）：

1. 准备一台 Linux VPS（Debian / Ubuntu / CentOS / Rocky / Alma / Alpine，建议 1–2C / ≥2 GB RAM）。
2. 在 Qwitter App 内进入 **「设置 → 私人中继服务器（VPS）→ 一键部署新 VPS」**，按图形化引导完成部署与域名 HTTPS 绑定。
3. 安装或升级结束后，部署器会自动删除宿主机上的临时安装包与源码文件；后续有新版本时再次在 App 内一键更新即可。

---

## 本地构建与测试

### 编译 HarmonyOS Release HAP

在已配置 HarmonyOS API 26 SDK 与 DevEco Command Line Tools 的环境中运行：

```bash
hvigorw assembleHap --mode module -p product=default -p buildMode=release --no-daemon
```

未签名产物输出至 `entry/build/default/outputs/default/entry-default-unsigned.hap`。

### 运行单元测试

客户端核心逻辑配有零外网依赖的 Node 单元测试（7 组测试套）：

```bash
node --test \
  tests/softbus-settings-sync.test.cjs \
  tests/bridge-preferences.test.cjs \
  tests/display-layout-policy.test.cjs \
  tests/feed-density-policy.test.cjs \
  tests/graphql-normalizer.test.cjs \
  tests/inbox-normalizers.test.cjs \
  tests/vps-deploy.test.cjs
```

---

## 隐私与安全边界

- **无第三方托管**：本地模式直接连接 X；私人中继模式仅连接用户自己部署并掌控的 VPS，使用用户私有 `BRIDGE_TOKEN` 鉴权。
- **凭据安全**：本机可选保存的备用 SSH 信息严格隔离在本机存储中，绝不上传至任何第三方，也绝不经分布式软总线同步；`Bridge v1.6.2+` 日常 API 更新已完全免 SSH。

## 开源许可

本项目采用 [MIT License](LICENSE) 开源。公开仓库：[llnode/hmos-qwitter](https://github.com/llnode/hmos-qwitter)。
