# YAML 覆写语法与实现说明

Clash Mini 的 YAML 覆写（覆盖）用于在**不修改原始订阅或本地配置**的前提下，在生成运行时配置时按规则合入自定义字段、分流规则或模块配置。本文档基于 [Configuration.swift](file:///Volumes/CacheData/code/clash-mini/Sources/ClashMin/Configuration.swift) 中的实际合并与运行时生成逻辑编写。

---

## 1. 基本语法与结构要求

- 覆写内容必须是合法的 YAML 文档，且**顶层必须是一个映射（Mapping，即键值对结构）**。
- 顶层为纯列表、字符串、数字或空文档时无法通过校验，会提示：
  `The YAML document must contain a top-level mapping.`
- 原始订阅／本地配置不会被改写，覆写仅在生成最终运行时配置时生效。

---

## 2. 键名修饰语法与合并规则

合并函数 `Configuration.merge(_:_:)` 会按层级递归处理。对于每一层映射中的键，按以下规则解析并应用：

### 2.1 修饰符一览

| 语法 | 含义 | 值类型要求 | 实际行为 |
| --- | --- | --- | --- |
| `key` | 递归合并或直接替换 | 任意 | 若新值为映射（Mapping），则与原映射中的对应映射递归合并子字段（原值不是映射或不存在时视为空映射 `{}`）；否则直接覆盖原字段。 |
| `+key` | 列表前置 | 列表 | 将新列表拼接在原列表**前面**（`新列表 + 原列表`）。原字段不存在或不是列表时视为空列表 `[]`。 |
| `key+` | 列表追加 | 列表 | 将新列表拼接在原列表**后面**（`原列表 + 新列表`）。原字段不存在或不是列表时视为空列表 `[]`。 |
| `key!` | 强制整体替换 | 任意 | 关闭递归合并。即使新值为映射，也直接整体替换原字段，不保留原映射中的其他子键。 |
| `<key>` | 去除歧义包裹 | 任意 | 在剥离前缀 `+` 和后缀 `+`／`!` 之后，若剩余键名以 `<` 开头、`>` 结尾且长度大于 2，则去掉外层尖括号作为最终键名。 |

### 2.2 解析优先级与边界行为

1. **前缀与后缀剥离顺序**：
   - 先判断前缀：`rawKey` 以 `+` 开头且**不以 `+.` 开头**时，标记为前置（`prefix`）并移除首字符 `+`；
   - 再判断后缀：若剩余键名以 `+` 结尾，标记为追加（`suffix`）并移除末字符 `+`；若以 `!` 结尾，标记为强制替换（`replace`）并移除末字符 `!`；
   - 最后判断尖括号：若此时键名形如 `<...>` 且长度 > 2，去掉首尾尖括号。
2. **`+.` 域名通配符豁免**：
   - Mihomo 在 `nameserver-policy`、`fake-ip-filter` 等字段中使用 `+.example.com` 表示匹配子域名。
   - 因为解析器专门排除了 `+.` 前缀，所以 `"+.example.com": 1.1.1.1` **不会**被误判为 `+key` 列表前置。
3. **非列表值使用 `+key` / `key+` 的退化行为**：
   - 仅当新值本身是**列表**时，才会执行前置或追加拼接。
   - 如果写了 `+key` 或 `key+` 但值是一个映射或标量，会退化为普通 `key` 的行为（映射递归合并，标量直接覆盖）。
4. **同层键的处理顺序（字典序）**：
   - 同一层映射中的所有键会先按**字典序（`sorted()`）**排序后再依次处理。
   - 若同一层里对同一个目标字段同时使用不同修饰符（例如同时写 `rules!` 与 `rules+`，或 `+rules` 与 `rules+`），后处理的键会基于前面已修改的结果继续操作：
     - ASCII 顺序中 `!` (33) < `+` (43) < 字母，因此同一层内：`+rules` 最先执行，其次是 `rules`，然后是 `rules!`，最后是 `rules+`。
     - 建议避免在同一层对同一键混用多个修饰符；如需分步控制，可拆分为两条覆写并调整列表顺序。

---

## 3. 生效范围、排序与去重机制

由 `Settings.effectiveOverrides(tun:systemProxy:)` 控制：

1. **适用接入方式（`accessScope`）**：
   每条覆写可单独指定适用范围：
   - **全部（`both`，默认）**：无论使用系统代理、虚拟网卡，还是两者都关闭时均生效。
   - **仅系统代理（`systemProxy`）**：仅当「系统代理」开启且「虚拟网卡（TUN）」未开启时生效。
   - **仅虚拟网卡（`tun`）**：仅当「虚拟网卡（TUN）」开启时生效。
2. **合并顺序**：
   生成运行时配置时，按以下固定顺序依次合入：
   1. 从当前激活的原始配置（订阅或本地 YAML）开始；
   2. 按**覆写列表顺序**合入所有已开启「全局」且符合当前接入方式的覆写；
   3. 按**当前配置的绑定覆写顺序**合入绑定到该配置且符合当前接入方式的覆写；
   4. **自动去重**：若同一条覆写既开启了全局，又被当前配置绑定，只会在**首次出现的位置**应用一次，不会重复合并。

---

## 4. 与应用设置、内核配置的交互顺序

在 YAML 覆写全部合并完成之后，`Configuration.runtime(...)` 还会继续应用应用层的设置，因此部分字段会受到后续阶段的影响或接管：

### 4.1 后续叠加的模块

按生效先后顺序：
1. **旧版独立规则 / 隧道**：若当前配置存在迁移前的 `ruleYAML` 或配置级 `tunnels`，会覆盖 `rules` 与 `tunnels`。
2. **DNS 覆写（F11）**：当开启应用级 DNS 覆写且未触发订阅 DNS 保护时，会覆盖或合并 `dns`（及可选 `hosts`）。
3. **嗅探覆写（F12）**：当开启应用级嗅探覆写时，会覆盖或合并 `sniffer`。
4. **虚拟网卡（TUN）设置（F03）**：`tun.enable` 始终由应用当前的 TUN 开关状态决定；其余 `tun` 子字段若在「虚拟网卡设置」表单中配置过，也会合入并覆盖 YAML 中的同名子键。
5. **直连模式系统 DNS**：开启「直连模式使用系统默认 DNS」且处于 `direct` 模式时，会关闭运行时的 `dns.enable` 及 TUN DNS 劫持。
6. **外部资源（F07）与内核选项（F10）**：GeoData 配置（`geodata-mode`、`geox-url`、`geo-auto-update`、`geo-update-interval`）、`ipv6`、`lan-allowed-ips`、`lan-disallowed-ips`、`unified-delay`、`tcp-concurrent`、`profile`、`log-level`、`find-process-mode`（未指定时默认补为 `"always"`）等会在相应设置已保存时合入。

### 4.2 由应用强制接管或移除的字段

为保证本机安全监听、控制接口隔离与模式切换一致，以下字段**无法通过 YAML 覆写修改**：

- **强制覆写的字段**：
  - `external-controller`（固定为 `127.0.0.1:<apiPort>`）
  - `secret`（由应用控制接口令牌管理）
  - `tproxy-port`（固定为 `0`）
  - `mixed-port`、`port`、`socks-port`、`redir-port`（由内核监听端口设置管理）
  - `allow-lan` 与 `bind-address`（允许局域网时为 `*`，否则为 `127.0.0.1`）
  - `mode`（由当前选中的 `rule` / `global` / `direct` 模式决定）
  - `tun.enable`（由当前 TUN 运行状态决定）
- **安全移除的字段**（即使写入覆写也会被删除）：
  - `external-controller-unix`
  - `external-controller-pipe`
  - `external-controller-tls`
  - `external-controller-cors`
  - `external-doh-server`
  - `external-ui`
  - `external-ui-url`
  - `external-ui-name`
  - `listeners`

---

## 5. 校验与失败回退

每次保存覆写、调整顺序或切换接入方式时：
1. 应用先合并生成完整的候选运行时 YAML；
2. 调用内置 `mihomo -t` 对候选配置进行完整语义校验；
3. **若校验失败**：立即保留上一次已生效的运行时配置，代理流量不中断；YAML 编辑器中保留用户当前草稿并显示内核报错信息。

---

## 6. 实用示例

### 6.1 在现有规则最前面插入规则（最常见）

```yaml
+rules:
  - DOMAIN-SUFFIX,internal.example.com,DIRECT
  - IP-CIDR,10.0.0.0/8,DIRECT,no-resolve
```

### 6.2 在现有规则末尾追加兜底规则

```yaml
rules+:
  - MATCH,Proxy
```

### 6.3 仅覆盖部分子字段（保留原配置其余字段）

```yaml
dns:
  ipv6: false
  nameserver-policy:
    "+.corp.example.com": 10.10.0.53
```

### 6.4 强制整体替换整个配置块（丢弃原订阅中的同块内容）

```yaml
dns!:
  enable: true
  enhanced-mode: fake-ip
  nameserver:
    - https://1.1.1.1/dns-query
```

### 6.5 为特殊键名消歧义

当目标键名本身以 `+` 或 `!` 开头／结尾，或需要明确边界时，使用 `<...>` 包裹：

```yaml
+<+custom-key>:
  - value-1
```

解析后最终写入的键名为 `+custom-key`，且行为为列表前置。

### 6.6 仅在 TUN 模式下生效的路由排除

在界面将该覆写的「适用接入方式」设为 **仅虚拟网卡**，内容如下：

```yaml
tun:
  route-exclude-address+:
    - 192.168.50.0/24
```

---

## 7. 完整实战示例（脱敏版）

以下示例展示了一条适用于 **全局启用 + 仅虚拟网卡（TUN）** 的完整覆写配置（已对专有域名、私有路径和特定 IP 进行脱敏处理），涵盖内核行为、TUN 私有网段排除、防污染 DNS 策略与高优先级前置规则：

```yaml
# 适用接入方式：仅虚拟网卡（tun）
# 全局启用：开启

log-level: error
tcp-concurrent: true
find-process-mode: strict
unified-delay: true
keep-alive-interval: 15
ipv6: false

# Clash Mini 管理虚拟网卡的启停；若在「虚拟网卡设置」页修改过参数，界面保存的值优先
tun:
  stack: gvisor
  auto-route: true
  auto-detect-interface: true
  strict-route: false
  route-exclude-address:
    - 10.0.0.0/8
    - 172.16.0.0/12
    - 192.168.0.0/16
    - 100.64.0.0/10

# DNS 配置（未开启应用级「DNS 覆写」或触发订阅 DNS 保护时生效）
dns:
  enable: true
  ipv6: false
  enhanced-mode: fake-ip
  fake-ip-range: 198.18.0.1/16
  cache-algorithm: arc
  respect-rules: true
  default-nameserver:
    - 223.5.5.5
    - 119.29.29.29
  nameserver:
    - https://223.5.5.5/dns-query
    - https://119.29.29.29/dns-query
  proxy-server-nameserver:
    - https://1.1.1.1/dns-query
    - https://223.5.5.5/dns-query
  fake-ip-filter:
    - "*.lan"
    - "*.local"
    - "+.internal.example.com"
    - "+.corp.example.com"
    - "+.qq.com"
    - "+.wechat.com"
    - "+.dingtalk.com"
    - "+.apple.com"
    - "+.icloud.com"
  nameserver-policy:
    # 内网域名跟随系统/VPN 动态下发的 DNS，防止公网 DNS 无法解析
    "+.internal.example.com": system
    "+.corp.example.com": system
    # 国内常规服务与 Apple 走国内 DoH
    www.baidu.com:
      - "223.5.5.5#DIRECT"
      - "119.29.29.29#DIRECT"
    "+.qq.com": https://223.5.5.5/dns-query
    "+.wechat.com": https://223.5.5.5/dns-query
    "+.dingtalk.com": https://223.5.5.5/dns-query
    "+.apple.com": https://223.5.5.5/dns-query
    "+.icloud.com": https://223.5.5.5/dns-query
    # 海外服务与 GitHub 强制经由指定代理组解析，防止 DNS 污染（AI-Proxy 需替换为你的策略组名）
    "+.google.com": [https://1.1.1.1/dns-query#AI-Proxy, https://8.8.8.8/dns-query#AI-Proxy]
    "+.gstatic.com": [https://1.1.1.1/dns-query#AI-Proxy, https://8.8.8.8/dns-query#AI-Proxy]
    "+.openai.com": [https://1.1.1.1/dns-query#AI-Proxy, https://8.8.8.8/dns-query#AI-Proxy]
    "+.github.com": [https://1.1.1.1/dns-query#AI-Proxy, https://8.8.8.8/dns-query#AI-Proxy]
    "+.githubusercontent.com": [https://1.1.1.1/dns-query#AI-Proxy, https://8.8.8.8/dns-query#AI-Proxy]
    "geosite:cn":
      - "223.5.5.5#DIRECT"
      - "119.29.29.29#DIRECT"

# 使用 +rules 将自定义规则前置到原订阅规则之前
+rules:
  # 1. 回环、私有网段、特定直连 IP 与 IPv6/QUIC 阻断
  - IP-CIDR,127.0.0.0/8,DIRECT,no-resolve
  - IP-CIDR,10.0.0.0/8,DIRECT,no-resolve
  - IP-CIDR,172.16.0.0/12,DIRECT,no-resolve
  - IP-CIDR,192.168.0.0/16,DIRECT,no-resolve
  - IP-CIDR,100.64.0.0/10,DIRECT,no-resolve
  - IP-CIDR,203.0.113.10/32,DIRECT,no-resolve
  - IP-CIDR6,::/0,REJECT,no-resolve
  - AND,((PROCESS-NAME-REGEX,^(ChatGPT|Antigravity)$),(NETWORK,UDP),(DST-PORT,443)),REJECT

  # 2. 企业内网与 VPN 相关进程直连
  - DOMAIN,wiki.example.com,DIRECT
  - DOMAIN-SUFFIX,internal.example.com,DIRECT
  - DOMAIN-SUFFIX,corp.example.com,DIRECT
  - PROCESS-NAME-REGEX,^(Citrix Workspace.*|CtxEPALaunchAgent|CtxWorkspaceHelperDaemon|ECAgent)$,DIRECT

  # 3. 国内服务、Apple 官方与本地 CLI 工具直连
  - DOMAIN-SUFFIX,qq.com,DIRECT
  - DOMAIN-SUFFIX,wechat.com,DIRECT
  - DOMAIN-SUFFIX,dingtalk.com,DIRECT
  - DOMAIN-SUFFIX,apple.com,DIRECT
  - DOMAIN-SUFFIX,icloud.com,DIRECT
  - DOMAIN-SUFFIX,cdn-apple.com,DIRECT
  - PROCESS-PATH,/Users/<username>/.local/bin/example-cli,DIRECT

  # 4. 海外服务、API 与 GitHub（直达指定策略组）
  - DOMAIN-SUFFIX,google.com,AI-Proxy
  - DOMAIN-SUFFIX,googleapis.com,AI-Proxy
  - DOMAIN-SUFFIX,openai.com,AI-Proxy
  - DOMAIN-SUFFIX,github.com,AI-Proxy
  - DOMAIN-SUFFIX,githubusercontent.com,AI-Proxy

  # 5. 进程级精细路由
  - PROCESS-NAME-REGEX,^(git|git-remote-https|git-remote-http|ssh)$,AI-Proxy
  - PROCESS-PATH,/Applications/Visual Studio Code.app/Contents/MacOS/Electron,DIRECT
  - PROCESS-NAME-REGEX,^Code Helper.*$,DIRECT
  - PROCESS-NAME-REGEX,^(WeChat|DingTalk.*|QQ.*|Mail|maild)$,DIRECT
  - PROCESS-NAME-REGEX,^(App Store|appstoreagent|softwareupdated|storedownloadd|cloudd|apsd|trustd)$,DIRECT
```

