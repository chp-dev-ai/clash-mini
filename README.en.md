# Clash Mini

[简体中文](README.md)

Clash Mini is a native macOS proxy client. Its goal is to keep the client's memory footprint and background overhead as low as possible while providing the controls and diagnostics needed for daily use. Swift and AppKit power the window, menu bar, and settings. The bundled official stable release of Mihomo from MetaCubeX handles proxy traffic.

Closing the window (⌘W) releases it and stops polling for page data. Mihomo and the menu bar remain active. Reopening the window restores its position, page, and filters. The menu bar shows current transfer rates and core status and lets you switch modes, nodes, and profiles.

Clash Mini supports macOS 13 and later on Apple silicon and Intel. App settings let you switch between Simplified Chinese and English, choose a light or dark appearance, show or hide the menu bar icon, and launch at login.

## Features

### Proxy controls and subscriptions

- **Proxy modes and system integration** · Switch between rule, global, and direct modes. System proxy supports manual settings, a bypass list, and a custom PAC script. TUN supports custom routes, MTU, and DNS hijacking. System proxy and TUN are mutually exclusive. Disabling the system proxy or quitting normally restores the previous macOS proxy settings. Toggle **Mini Mode** from the title bar for a compact window with mode, system access toggles, active profile, and live traffic rates.
- **Profiles and subscriptions** · Import a local `.yaml` or `.yml` file or a remote subscription URL. Switch profiles, refresh subscriptions manually or automatically, and view quota, usage, and expiry. Mihomo validates candidate configurations before they take effect.
- **Proxy groups and nodes** · Browse groups, search for nodes, locate the current selection, and inspect protocol, UDP support, and latency. Test a single node or an entire group and switch nodes in groups that support manual selection.

### Routing and configuration

- **Rules and YAML overrides** · Inspect rules in match order, see their target policies and match statistics, and toggle individual rules at runtime. Create, import, and edit YAML overrides, set their order, and apply them globally or to specific profiles with list prepend/append and full replacement (see [YAML override syntax](doc/override-syntax.md)). The original subscription content is preserved.
- **Core and network settings** · Configure proxy ports, LAN access and authentication, DNS and domain policies, and HTTP, TLS, and QUIC sniffing. Refresh GeoIP, GeoSite, MMDB, and ASN data manually or on a schedule. View the Mihomo version and memory usage, restart the core, or **manually update Mihomo to the latest official stable release** directly in-app (via direct connection, the active proxy, or GitHub mirrors).
- **macOS menu bar** · Displays live upload/download speeds, core status, and active nodes per group. Switch proxy modes, system proxy, TUN, manual group nodes, and profiles, import local YAML files, reopen the main window, or quit the app.

### Connections and diagnostics

- **Connections and logs** · Monitor live transfer rates and inspect active and recently closed connections by process, destination, proxy, and traffic. Pause updates, filter the list, or disconnect active connections. Filter Mihomo logs by keyword and level.
- **Network information and usage** · Look up your public IP, region, and ASN on demand, with an option to hide the IP. Use the live connection topology to trace traffic through proxy nodes and rules, or test latency to a chosen destination. Usage recording can be toggled and keeps up to 30 days of local totals by device, domain, proxy, or process.

## Screenshots

These screenshots show the native AppKit interface using an isolated demo profile and example domains.

![Proxy groups page showing the demo profile and Mini Mode button](doc/images/proxy-groups.en.png)

![Routing rules showing example domains, policies, and per-rule switches](doc/images/routing-rules.en.png)

![Mini mode window showing proxy mode, system proxy, TUN, active profile, and live traffic rates](doc/images/mini-mode.en.png)

The [interactive design prototype](doc/clash-min-prototype.html) uses sample data to demonstrate the current compact sidebar, pages, and interaction feedback.

![Interactive prototype showing the 220-point sidebar, connection card, and expanded proxy group](doc/clash-mini-compact-sidebar.png)

## Download and install

Download the DMG for your Mac from the [latest GitHub release](https://github.com/chp-dev-ai/clash-mini/releases/latest). You can also download it from **Artifacts** on a successful run under **Actions**.

| Mac | Installer |
| --- | --- |
| Apple silicon | `Clash-Mini-<version>-arm64.dmg` |
| Intel | `Clash-Mini-<version>-x86_64.dmg` |

Open the DMG and drag `Clash Mini.app` into Applications. CI test builds are ad hoc signed and have not been notarized by Apple. Follow the macOS administrator prompt when enabling the system proxy or TUN.

## Build and test from source

Install Xcode 26 or later and run the following from the repository root.

```sh
./scripts/build-app.sh
open "dist/Clash Mini.app"
swift test
./scripts/package-release.sh
```

The build script downloads pinned versions of Mihomo and age for the host architecture, verifies their SHA-256 checksums, and bundles them with the app. The Swift tests use the bundled Mihomo binary. Set `CLASH_MIN_TEST_MIHOMO` to test with a local official stable binary. The packaging script writes a DMG under `dist/`, mounts it, and verifies the app signature and executable contents.

App data lives in `~/Library/Application Support/clash-min`. Set `CLASH_MIN_DATA` to use an isolated data directory. System proxy restoration and administrator-authorized TUN routing require testing on a Mac.

## GitHub Actions

CI runs on pushes, pull requests, and manual dispatches. The Apple silicon and Intel jobs each build the app, run Swift tests, verify the DMG, and upload it. Pushing a `vMAJOR.MINOR.PATCH` tag that matches the app version in `scripts/Info.plist` publishes both verified DMGs in a GitHub release and marks it as latest. [CI workflow](.github/workflows/ci.yml)

## Reference and upstream projects

- **Clash Party** · Its two-column layout, card-based navigation, and main workflows informed the native interface. Its approach to managing the Mihomo process, system proxy, and permissions on macOS also informed the implementation. The Electron version serves as the baseline for memory comparisons. [GitHub repository](https://github.com/mihomo-party-org/clash-party) · [Project website](https://clashparty.org/)
- **Mihomo** · Clash Mini bundles the official stable build from MetaCubeX to validate configurations, proxy traffic, and apply routing rules. [GitHub repository and releases](https://github.com/MetaCubeX/mihomo/releases)

## Project documentation

[Requirements](doc/requirements.md) · [UI and interaction design](doc/design.md) · [YAML override syntax](doc/override-syntax.md) · [Resource benchmark](doc/resource-benchmark.md) · [Development guidelines](doc/project-rules.md) · [Interaction prototype](doc/clash-min-prototype.html)
