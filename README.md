# Clash Mini

[English](README.en.md)

Clash Mini 是一款面向 macOS 的原生代理客户端。项目目标是用 Swift 和 AppKit 提供原生窗口、菜单栏和设置界面，在保留日常代理管理与诊断能力的同时，尽可能降低客户端的常驻内存占用和后台开销。代理由内置的 MetaCubeX 官方稳定版 Mihomo 处理。

关闭窗口（⌘W）后，应用会释放主窗口并停止页面轮询，Mihomo 和菜单栏继续运行。重新打开时恢复窗口位置、页面和筛选条件。菜单栏可查看实时速率和内核状态，也可直接切换代理模式、节点和配置。

支持 macOS 13 及以上版本，提供 Apple 芯片和 Intel 安装包。应用设置可切换简体中文和英文、调整浅色或深色外观，以及设置菜单栏图标和登录时启动。

## 功能

### 代理与订阅

- **代理模式与系统接入** · 在规则、全局和直连模式之间切换。系统代理支持手动模式、绕过列表和自定义 PAC。TUN 虚拟网卡支持自定义路由、MTU 和 DNS 劫持。系统代理与 TUN 互斥，关闭系统代理或正常退出时会恢复应用修改前的系统代理设置。标题栏支持一键切换 **Mini 模式**，以紧凑窗口展示核心开关、当前配置与实时速率。
- **配置与订阅** · 导入本地 `.yaml`、`.yml` 或远程订阅 URL。支持切换配置、手动或自动刷新订阅，以及查看订阅额度、用量和到期日期。候选配置通过 Mihomo 校验后才会生效。
- **代理组与节点** · 浏览分组，搜索和定位节点，查看协议、UDP 支持和延迟。可测试单个节点或整组节点，并在支持手动选择的分组内切换节点。

### 分流与配置

- **规则与 YAML 覆写** · 按匹配顺序查看规则、目标策略和命中统计，在运行时启停单条规则。可新建、导入和编辑 YAML 覆写，按顺序全局应用或绑定到指定配置，支持列表前置／追加和整块替换（详见[YAML 覆写语法说明](doc/override-syntax.md)）。原始订阅内容会保留。
- **内核与网络设置** · 配置代理端口、局域网访问和认证、DNS 与域名分流，以及 HTTP、TLS、QUIC 嗅探。GeoIP、GeoSite、MMDB 和 ASN 资源支持手动刷新与定时更新。可查看 Mihomo 版本和内存占用、重启内核，并支持直接从界面**手动更新最新版官方稳定版 Mihomo**（可选直连、当前代理或国内 GitHub 镜像代理）。
- **macOS 菜单栏** · 显示实时上传与下载速率、内核运行状态及各代理组当前节点；支持切换代理模式、系统代理、虚拟网卡、手动选择组节点与配置，以及导入本地 YAML、显示主窗口和退出应用。

### 连接与诊断

- **连接与日志** · 查看实时上传和下载速率、活动和近期已关闭连接，以及关联进程、目标、代理和流量。支持暂停刷新、筛选和断开活动连接。Mihomo 日志可按关键词和级别筛选。
- **网络信息与用量** · 按需查看公网 IP、地区和 ASN，可隐藏 IP。通过活动连接拓扑检查流量走过的代理节点和规则，也可测试指定目标的延迟。可开关用量记录，按设备、域名、代理或进程查看本地汇总，最多保留 30 天。

## 界面预览

以下截图取自原生 AppKit 界面，使用独立的演示配置和示例域名。

![代理组页面，展开演示分组并显示可选节点](doc/images/proxy-groups.png)

![路由规则页面，显示示例域名、分流目标和规则开关](doc/images/routing-rules.png)

![Mini 模式窗口，显示代理模式、系统代理、虚拟网卡、当前配置和实时速率](doc/images/mini-mode.png)

[交互设计原型](doc/clash-min-prototype.html)使用模拟数据演示当前的紧凑侧栏、页面和操作反馈。

![交互设计原型，显示 220 点侧栏、连接卡片和展开的代理组](doc/clash-mini-compact-sidebar.png)

## 下载与安装

从 [GitHub 最新版本](https://github.com/chp-dev-ai/clash-mini/releases/latest) 下载对应架构的 DMG。也可以在 **Actions** 中打开成功的 CI 运行，从 **Artifacts** 下载。

| Mac | 安装包 |
| --- | --- |
| Apple 芯片 | `Clash-Mini-<版本>-arm64.dmg` |
| Intel | `Clash-Mini-<版本>-x86_64.dmg` |

打开 DMG，将 `Clash Mini.app` 拖入「应用程序」。CI 测试包使用 ad hoc 签名，尚未通过 Apple 公证。启用系统代理或 TUN 时，按 macOS 提示提供管理员授权。

## 从源码构建和测试

安装 Xcode 26 或更新版本，然后在仓库根目录运行：

```sh
./scripts/build-app.sh
open "dist/Clash Mini.app"
swift test
./scripts/package-release.sh
```

构建脚本按本机架构下载固定版本的 Mihomo 和 age，校验 SHA-256 后嵌入应用包。Swift 测试使用刚打包的 Mihomo，也可通过 `CLASH_MIN_TEST_MIHOMO` 指定本地官方稳定版内核。打包脚本在 `dist/` 生成 DMG，并挂载镜像校验应用签名和可执行文件。

应用数据位于 `~/Library/Application Support/clash-min`。可通过 `CLASH_MIN_DATA` 指定隔离的数据目录。本机系统代理恢复及管理员授权后的 TUN 路由仍需要真机验收。

## GitHub Actions

推送、拉取请求和手动触发都会运行 CI。Apple 芯片和 Intel 作业各自构建应用、运行 Swift 测试、验证 DMG 并上传产物。推送与 `scripts/Info.plist` 应用版本一致的 `vMAJOR.MINOR.PATCH` 标签后，CI 使用两份已校验的 DMG 创建 GitHub Release，并标记为最新版本。 [CI 工作流](.github/workflows/ci.yml)

## 参考项目与上游

- **Clash Party** · 原生界面的双栏布局、卡片导航和主要操作流程参考 Clash Party，也借鉴了其在 macOS 上管理 Mihomo 进程、系统代理和权限的做法。Clash Party 的 Electron 版是内存占用对比的基线。 [GitHub 仓库](https://github.com/mihomo-party-org/clash-party) · [项目官网](https://clashparty.org/)
- **Mihomo** · Clash Mini 内置 MetaCubeX 发布的官方稳定版 Mihomo，用于校验配置、处理代理流量和匹配分流规则。 [GitHub 仓库与发布页](https://github.com/MetaCubeX/mihomo/releases)

## 项目文档

[产品需求](doc/requirements.md) · [界面与交互设计](doc/design.md) · [YAML 覆写语法说明](doc/override-syntax.md) · [资源占用测试](doc/resource-benchmark.md) · [项目开发规则](doc/project-rules.md) · [交互原型](doc/clash-min-prototype.html)
