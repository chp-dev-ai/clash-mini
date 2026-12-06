# AGENTS.md

## 技术栈

- `clash-min` 仅支持 macOS，使用 Swift 实现应用逻辑，使用 AppKit 构建原生界面。
- 代理内核仅使用 [MetaCubeX 官方稳定版 Mihomo](doc/project-rules.md#代理内核)。

## 项目目标与范围

- 提供比 Clash Party 内存占用更低的 macOS 客户端，高度还原其保留功能的界面设计。
- [产品需求](doc/requirements.md#必需功能)中的 F01–F17 均为必需，按对应的入口、操作和状态实现。
- [规则 YAML 自定义](doc/requirements.md#规则-yaml-自定义)是必需能力。
- [应用设置](doc/requirements.md#应用设置)只提供已确认的必需功能所依赖、且必须由用户配置的选项。
- 用户可见界面必须同时支持简体中文和英文。新增或修改界面文案时，遵循[本地化规范](doc/project-rules.md#本地化规范)。
- 新页面采用即时状态更新，遵循[页面动效规范](doc/project-rules.md#页面动效规范)。
- 修改菜单栏图标、下拉菜单或主界面网络数据时，遵循[网络信息展示规范](doc/design.md#网络信息展示规范)。
- 设计或修改界面前，阅读[界面与交互设计](doc/design.md)。设计或修改界面、评估内存、引入依赖或移植功能时，遵循[项目开发规则](doc/project-rules.md)。

## 本机交付

- 每次完成 Clash Mini 应用更新后，打包并将新应用安装到 `/Applications/Clash Mini.app`。确认安装包签名有效，且其中的可执行文件与刚生成的版本一致，再报告完成。
