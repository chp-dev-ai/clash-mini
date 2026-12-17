# Clash Mini 资源占用测试报告

本文档记录 Clash Mini 在 macOS 上的实际 CPU 与内存占用测试方法与实测结果，测试脚本位于 [benchmark-resources.sh](file:///Volumes/CacheData/code/clash-mini/scripts/benchmark-resources.sh)。

## 测试方法

- **运行环境**：使用隔离的 `CLASH_MIN_DATA` 临时目录与统一演示配置（`mixed-port: 0`、`mode: rule`、2 个示例节点、1 个策略组与 2 条规则），不读取用户真实订阅与个人数据。
- **采集指标**：
  - **物理内存（Physical Footprint）**：通过 macOS 原生 `footprint -p <pid>` 命令采集，反映系统实际计费的进程物理内存占用。
  - **常驻内存（RSS）与稳态 CPU 占比**：通过 `ps -p <pid> -o rss=` 采集内存，并在进程启动稳定 5 秒后，通过 `ps -p <pid> -o time=` 计算连续 4 秒的 CPU 时间增量，避免启动瞬时开销或历史滑动均值造成的偏差。
  - **单列进程**：分别统计 `clash-min` 主进程、`mihomo` 内核进程与普通守护进程，符合[项目开发规则](project-rules.md#界面与内存验证)的评估要求。
- **后台静默模式**：通过 `-clashMinSilentLaunch YES` 以与登录自启动／关闭主窗口相同的 `.accessory` 无窗口后台状态启动，仅保留菜单栏图标与 Mihomo 内核运行。

## 实测结果

- **测试设备**：`Mac17,2`（Apple M5 · 24 GB RAM · `arm64`）
- **系统版本**：macOS 27.3 (`26C62`)
- **内置内核**：`Mihomo Meta v1.19.35 darwin arm64 with go1.26.12`

| 场景 | Clash Mini 主进程 | Mihomo 内核（单列） | 守护进程 | 合计物理内存（RSS） | 稳态 CPU |
| --- | --- | --- | --- | --- | --- |
| 主窗口（标准模式） | 30.0 MB (`99.3 MB` RSS) | 15.0 MB (`32.2 MB` RSS) | 2.5 MB | 47.5 MB (`135.1 MB` RSS) | 0.7% |
| Mini 模式窗口 | 28.0 MB (`94.7 MB` RSS) | 15.0 MB (`31.8 MB` RSS) | 2.5 MB | 45.5 MB (`130.0 MB` RSS) | 0.5% |
| 后台静默（无窗口） | 15.0 MB (`71.7 MB` RSS) | 15.0 MB (`32.5 MB` RSS) | 2.5 MB | 32.5 MB (`107.8 MB` RSS) | 0.0% |

> [!NOTE]
> 以上数据为在空闲代理状态（无大流量吞吐与高频日志刷新）下的实测基线；在后台静默模式下，主进程不创建主窗口与页面轮询任务，物理内存降至 `15.0 MB`，CPU 占用为 `0.0%`。

## 复现测试

在仓库根目录构建应用后运行：

```sh
./scripts/build-app.sh
./scripts/benchmark-resources.sh
```
