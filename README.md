# Qwitter

**更轻、更快的鸿蒙原生 X 客户端**

Qwitter 是一款面向 **HarmonyOS NEXT（API 26+）** 手机、平板与 PC / 2in1 设备的原生 X（Twitter）客户端。基于 **ArkUI V2 + C++ 原生影音引擎（mpv / OHAudio）+ 私人中继双引擎** 构建，在兼顾原生流畅体验的同时，**全程不依赖任何 X 官方付费开发者 API**。

> 最新安装包下载：[GitHub Releases](https://github.com/llnode/hmos-qwitter/releases/latest)

---

## 核心特性

### 1. 双引擎模式：本地直连 & 私人中继服务器（VPS）

Qwitter 支持在 **本地直连模式** 与 **私人中继服务器（VPS）模式** 之间一键切换：

- **本地直连模式**：开箱即用，通过本机 ArkWeb 会话读取 X 时间线、评论、私信、通知与搜索，并由 ArkUI V2 原生渲染。
- **私人中继服务器（VPS）模式（推荐，配套 `qwitter-bridge v1.6.6`）**：
  - **0 后台 WebView**：手机端完全关闭常驻隐藏网页进程，大幅降低发热与后台耗电。
  - **类官方 API 的极速体验**：由用户自有 VPS 托管普通 X 网页会话，通过纯 HTTP GraphQL 直连快通道 + 按需无头 Firefox 兜底，提供秒开级首页时间线、评论树、个人资料（含帖子 / 回复 / 亮点 / 媒体 / 视频 / 喜欢，本人资料页每 Tab 自动预缓最多 400 条）、搜索与官方「探索 / 趋势（Explore）」。
  - **全量云端互动**：点赞、转发、书签、发帖（含图片/视频）、回复、引用推文、删帖、关注/取关、隐藏/屏蔽、私信发送（含媒体、撤回与已读回执）全部在云端执行。
  - **XChat 加密私信（E2EE）原生级体验**：
    - 支持本地上报加密 PIN 在云端解锁 XChat 加密私信，通过纯 HTTP GraphQL 极速同步加密会话目录与精确时间戳，并自动修复头像、昵称与群组归并。
    - 点击会话优先由 SQLite 缓存秒开，同时后台非阻塞分页向上回溯全部历史加密消息，不卡顿、不超时。
    - **完整表情互动（Reactions）**：同时兼容普通私信与 XChat 加密私信，支持原生快捷表情与全量表情选择器添加/取消互动及既有互动角标回显。
  - **多 X 账号完全隔离（最多 8 个）**：支持「VPS 云端直接登录（含 2FA / 验证方式选择，防风控）」与「本机网页多账号同步」双通道；每个账号独立 SQLite 数据库与隔离目录，请求按 `X-Qwitter-Account` 严格路由隔离，App 内一键切换，同时跨账号互斥复用最多 1 个按需 Firefox 进程。
  - **云端浏览器翻译**：开启翻译后由云端完成非目标语种推文翻译并缓存，卡片直接展示译文，轻点「译文 / 原文」胶囊即可对照原语言。
  - **媒体直连代理**：支持经 VPS 代理图片、高清视频与 HLS 流（严格限制 X CDN 域名白名单），手机免常驻代理也可直连加载。
  - **一键部署、自动 HTTPS 与免 SSH 云端热更新**：
    - 支持 App 内一键 SSH 自动部署，或使用独立终端脚本安装；自动配置 Caddy + Let's Encrypt HTTPS 证书签发与轮换，全面兼容 **Cloudflare 灰云 / 橙云（自动 / 灵活 / 完全模式，无需改严格模式）**。
    - 打开 App 自动检测服务端 API 版本；支持 **免 SSH 云端 API 热更新（OTA）**，加密推送代码包后自动完成路径安全校验、依赖检查、语法预检与 ~2 秒无感热重启，若启动 8 秒内异常自动回滚，永不变砖。
  - **低占用与自愈资源治理**：
    - 精简版 Firefox 镜像（相比全量镜像缩减 ~80%），配合 SQLite 载荷精简 + Deflate 压缩、全表条数上限裁剪与跨全账户定期 WAL 截断，单用户长期存储远低于 1 GB，部署脚本自动回收宿主机多余 Build Cache。
    - 容器启用 `init: true`（`docker-init`）彻底杜绝僵尸进程；支持按 `/proc` 进程树真实 PSS 监控防内存泄漏（默认上限 `900 MB`）与 **Firefox 5 分钟空闲自动休眠**，空闲纯 HTTP 运行时容器内存可降至 **~60 MiB**（1C / 2 GB RAM 的轻量 VPS 亦可稳定运行）。

### 2. 原生影音与鸿蒙 6 交互体验

- **C++ 原生视频播放器（mpv + OHAudio）**：优先匹配带音轨 MP4 / 多轨道 HLS 音视频流、首片极速起播、短视频式后台队列预加载、全屏手势缩放拖动、设备方向自动感应旋转。
- **鸿蒙 6 液态玻璃（Liquid Glass）与细节打磨**：推文与资料页菜单采用 API 26 原生 `ImmersiveMaterial` 液态玻璃效果与触感反馈；首页可收起顶栏与状态栏渐进模糊、双击首页图标回顶并刷新、带翼小鸟图标振翅刷新动效。
- **多形态自适应**：支持手机竖屏、平板双栏与 **HarmonyOS PC / 2in1 沉浸式无边框标题栏融合**（右上角系统三键融合避让、侧边栏常驻），并自动适配车机 / 超级桌面显示布局。
- **个性化外观**：支持主题强调色、时间线布局紧凑度（紧凑 / 默认 / 宽松）、多款可选应用图标（默认珍珠蓝宝，桌面与应用内同步切换）与图片/视频清晰度偏好。

### 3. QID、Q Push 24 小时离线推送与软总线多端同步

- **QID 统一账户 & Q Push 离线推送**：登录 QID 后一键授权私人 VPS 持有 30 天自动续期令牌，VPS 每分钟轮询 X 接口，新回复、@提及、关注或私信即时推送至绑定同一 QID 的设备，点击通知直达目标页面；登录后亦可通过 QID 鉴权读取私有云端托管的 X 账号列表。
- **鸿蒙分布式软总线多端同步**：登录同一 QID 的鸿蒙手机 / 平板 / PC 间自动同步外观、布局紧凑度、图标、语言翻译、媒体清晰度及可选 VPS 中继配置（本机 SSH 凭据严格隔离在本地，绝不经软总线同步）。

---

## 快速上手

### 安装客户端

1. 前往 [Releases](https://github.com/llnode/hmos-qwitter/releases/latest) 下载最新的 `Qwitter-*-unsigned.hap`（附带 `.sha256` 校验文件）。
2. 使用个人开发者证书签名后安装至 HarmonyOS API 26+ 设备。

### 部署私人中继服务器（可选）

你可以在 Qwitter 内 **「设置 → 私人中继服务器（VPS）→ 一键部署新 VPS」** 图形化引导完成部署，或在任意 Linux VPS（Debian / Ubuntu / CentOS / Rocky / Alma / Alpine，建议 1–2C / ≥2 GB RAM）终端直接运行：

```bash
# 带域名与自动 HTTPS（推荐，兼容 Cloudflare 自动/灵活/完全模式）
curl -fsSL https://raw.githubusercontent.com/llnode/hmos-qwitter/main/bridge/install.sh | sudo bash -s -- --domain relay.example.com

# 纯 IP 模式（后续可随时运行 --upgrade-domain 无损补绑域名 HTTPS）
curl -fsSL https://raw.githubusercontent.com/llnode/hmos-qwitter/main/bridge/install.sh | sudo bash

# 已有 VPS 原地无损升级（保留 Token、多账号、缓存与 HTTPS 证书）
curl -fsSL https://raw.githubusercontent.com/llnode/hmos-qwitter/main/bridge/install.sh | sudo bash -s -- --upgrade-service
```

更多服务端架构、环境变量与接口说明请查看 [bridge/README.md](bridge/README.md)。

---

## 本地构建与测试

### 编译 HarmonyOS Release HAP

在已配置 HarmonyOS API 26 SDK 与 DevEco Command Line Tools 的环境中运行：

```bash
hvigorw assembleHap --mode module -p product=default -p buildMode=release --no-daemon
```

未签名产物输出至 `entry/build/default/outputs/default/entry-default-unsigned.hap`。

### 运行单元测试

客户端核心逻辑与服务端中继均配有零外网依赖的 Node 单元测试（8 组测试套）：

```bash
node --test \
  tests/softbus-settings-sync.test.cjs \
  tests/bridge-preferences.test.cjs \
  tests/display-layout-policy.test.cjs \
  tests/feed-density.test.cjs \
  tests/graphql-normalizer.test.cjs \
  tests/inbox-normalizers.test.cjs \
  tests/vps-deploy.test.cjs \
  bridge/test/bridge.test.mjs
```

---

## 隐私与安全边界

- **无第三方托管**：本地模式直接连接 X；私人中继模式仅连接用户自己部署并掌控的 VPS，使用用户私有 `BRIDGE_TOKEN` 鉴权。
- **凭据安全**：本机可选保存的备用 SSH 信息严格隔离在本机存储中，绝不上传至任何第三方，也绝不经分布式软总线同步；`Bridge v1.6.2+` 日常 API 更新已完全免 SSH。

## 开源许可

本项目采用 [MIT License](LICENSE) 开源。公开仓库：[llnode/hmos-qwitter](https://github.com/llnode/hmos-qwitter)。
