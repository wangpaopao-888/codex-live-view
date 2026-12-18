# Codex Live View

**Codex 编程过程的实时可视化浮窗** · macOS + Windows · MIT 开源协议

[English](README.md) | [下载最新版本](https://github.com/wangtao3958-lgtm/codex-live-view/releases/latest) | [MIT 许可证](LICENSE)

![多个真实任务浮窗的桌面效果](docs/showcase/desktop-overview.png)

## 为什么做它

使用 Codex 或其他编程 Agent 开发时，很多实际操作发生在 Agent 自己的工具调用中。你能读到对话里的说明和执行结果，却很难在桌面上一眼看清它此刻正在编辑哪个文件、运行什么命令、哪些工作已经完成。Codex Live View 的目标是把这些真实操作带到桌面上，以轻量、具有代码编辑器与终端质感的独立窗口实时呈现。

它适合长期使用 Codex 进行程序开发的人，也适合现场演示、同事协作观察、教学录屏和多任务监控。你可以继续使用原有的 Codex 工作流，同时看到并发执行的代码修改和命令进展。

## 实际功能

- **真实活动映射**。读取本机 Codex 会话日志，识别代码补丁、文件变更、终端命令、命令输出与任务结果。代码显示语法颜色、行号、缩进和逐步揭示的实际文字。
- **常驻可复用窗口**。单项任务结束后可以保留窗口，新的任务直接使用已有槽位。完整对话轮次结束后，窗口停留约 0.8 秒，然后缩小退出。
- **并发与自动布局**。默认最多六个窗口，可调整为 1–6 个。优先主屏靠边，自适应内容和屏幕；每个浮窗的宽高均限制在所在屏幕可用区域的 48% 内，绝对上限为 680 × 420。正在扩展的任务必要时可以释放已完成窗口的空间。
- **任务识别与状态**。标题显示对话名称、任务类型和实际状态，例如 SSH、代码、编译、测试、Git、网络，运行中、等待反馈、运行结束与失败。悬停可查看详细信息。
- **默认隐私遮挡**。可识别的密码、令牌、API Key、私钥及认证参数用星号显示，同时体现在历史、详情、无障碍信息与复制内容中。
- **原生轻量实现**。macOS 使用 Swift/AppKit，Windows 使用 C#/.NET Framework/WinForms，两者均为原生桌面程序。程序只在本机监控日志，不调用云端推理接口。

![代码与终端任务](docs/showcase/code-and-terminal.png)

## 使用场景

| 场景 | 能看到什么 |
|---|---|
| 开发过程中 | 当前代码、命令、真实输出、并发状态和完成结果 |
| 多 Agent 协作 | 不同对话名称对应的工作窗口，以及等待中的任务 |
| 现场展示或录屏 | 可见的编辑过程、任务类型和脱敏的认证参数 |
| 排查问题 | 执行失败的命令、错误输出、耗时与最近任务详情 |
| 日常后台运行 | 菜单栏或系统托盘入口、暂停和恢复显示、数量控制 |

![敏感内容脱敏与任务状态](docs/showcase/privacy-and-status.png)

以上展示图由 Windows 版本的实际任务绘制器使用虚拟示例数据生成。

## 安装与运行

从 [Releases](https://github.com/wangtao3958-lgtm/codex-live-view/releases/latest) 下载对应系统版本。

- **macOS 13 或更新版本（Apple Silicon 与 Intel）**。解压通用版后打开 `Codex Live View.app`，点击菜单栏图标调整窗口数量、暂停或查看近期任务。
- **Windows 10 / Windows 11**。需要 .NET Framework 4.8 或更新版本，解压并运行 `CodexLiveView.Windows.exe`，在系统托盘打开控制面板。Windows 版为便携程序。

默认监听用户目录下的 `.codex/sessions`，也支持通过 `CODEX_HOME` 指定不同的 Codex 数据目录。本应用需要有正在使用的 Codex 会话才能显示任务。

首发 Windows 程序未签名，macOS 使用临时本地签名，发布页附带 SHA-256 校验文件。

## 从源码构建

macOS 安装 Xcode Command Line Tools 后执行：

```sh
swift test
./scripts/build.sh
open 'build/Codex Live View.app'
```

执行 `./scripts/build.sh --universal` 可将 Apple Silicon 与 Intel 版本合并为通用应用。

Windows 需要 .NET SDK 和 .NET Framework 4.8 Developer Pack，在 PowerShell 中执行：

```powershell
.\scripts\build-windows.ps1 -Test
```

构建输出位于 `dist/CodexLiveView.Windows.exe`。使用 `-Capture` 生成示例展示图。

## 数据与边界

Codex 会话日志只在工具调用、增量输出与完成事件写入后才能被读取。打字效果逐步显示已经收到的真实源代码，不能观测模型内部尚未生成到日志的内容。部分动态构造的命令只能在结构化执行记录出现后得到识别。隐私遮挡基于常见字段名称、认证格式和已知敏感值，仅用于本地展示，并不等同于对任意无标识字符串的完全识别。Windows 版是原生跨平台实现的初版，后续可能继续扩展事件兼容与交互细节。

## 开源与后续更新

本项目采用 [MIT 许可证](LICENSE)，免费使用，允许二次开发、再分发与商业使用，保留许可证与版权声明即可。欢迎提出问题、建议和改进代码。后续可能会持续更新，包括 Windows 与 macOS 的功能一致性、更多 Agent 事件兼容、日志降噪和桌面避让等。

本项目是独立开源工具，与 OpenAI 或 Codex 的官方产品无关联或背书关系。
