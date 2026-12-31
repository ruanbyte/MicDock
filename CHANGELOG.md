# MicDock 0.9.6

[Download for Mac](https://github.com/ruanbyte/MicDock/releases/download/v0.9.6/MicDock-0.9.6-arm64.dmg) · [简体中文](#简体中文) · [LC3plus patent notice](Docs/Licensing.md)

- Check Bluetooth, Microphone and Accessibility access during setup. Returning users see a reminder when a feature needs permission.
- If the Mac sends sound to a Bluetooth mic, MicDock points you to Sound settings. Each app can choose its own input. Apps using the physical mic bypass MicDock’s mute control.
- On 0.9.5, finish capture and click **Update** or use **Settings → App & Driver → Check for Updates**.

## 简体中文

- 首次引导列出蓝牙、麦克风、辅助功能的用途与授权状态。老用户缺少当前功能所需的权限时，主窗口和菜单栏会提醒。
- Mac 将声音输出到蓝牙麦克风时，可直接打开声音设置改用耳机或扬声器。每个 App 都可单独选输入，直接使用实体麦克风的 App 不受 MicDock 静音控制。
- 0.9.5 用户请先结束收音，再点「更新」，或前往「设置 → 应用与驱动 → 检查更新」。

## MicDock 0.9.5

[Download for Mac](https://github.com/ruanbyte/MicDock/releases/download/v0.9.5/MicDock-0.9.5-arm64.dmg) · [简体中文](#简体中文) · [LC3plus patent notice](Docs/Licensing.md)

- If you use 0.9.4, quit MicDock and replace it in Applications once. Your existing virtual microphone driver stays in place.
- MicDock checks GitHub at launch and every four hours. Choose **Update** in the main window or menu bar to review a new version. Downloads and installation require your approval.
- Finish recording or dictation before installing. Change automatic checks or check manually in **Settings → App & Driver**.

### 0.9.5 简体中文

- 0.9.4 用户请退出 MicDock，[下载新版](https://github.com/ruanbyte/MicDock/releases/download/v0.9.5/MicDock-0.9.5-arm64.dmg)并替换「应用程序」中的旧版。这次无需重装虚拟麦克风驱动。
- 启动时及每 4 小时自动向 GitHub 检查更新。主窗口和菜单栏出现「更新」按钮后，点击查看新版，确认后才会下载和安装。
- 请先结束录音或听写再安装。可在「设置 → 应用与驱动」手动检查或关闭自动检查。

## MicDock 0.9.4 · Preview

[简体中文](#简体中文) · MicDock by [@ruanbyte](https://github.com/ruanbyte)

Apple accepted the signed Apple silicon DMG and the virtual microphone driver for notarization. [Download the Apple silicon DMG](https://github.com/ruanbyte/MicDock/releases/download/v0.9.4/MicDock-0.9.4-arm64.dmg). Updates are manual in this preview.

> **LC3plus patent notice.** Direct Bluetooth audio uses the 5 ms mode of LC3plus. MicDock has not obtained a separate LC3plus patent license. [What this means for use and distribution](Docs/Licensing.md).

- Click the model name in the window or menu bar to switch microphones. Active sessions ask for confirmation before switching. Turn the new mic on manually.
- The Dock icon stays while the main window or Settings is open, including when minimized. Close both windows to keep just the menu bar controls and any ongoing audio.
- Move the pointer over the model to reveal the grouped angle, zoom and reset controls. They remain accessible by keyboard.
- The optional virtual input driver now appears as **MicDock**. It keeps the device ID of **MicDesk**. Updating just the app leaves the installed driver unchanged.
- Manage the virtual input in **Settings → App & Driver**. The DMG copies only the app. Installing, repairing, restoring or removing the driver is a separate, confirmed step.

[Setup and compatibility](README.md) · [Local build and distribution checks](Docs/Release.md)

### 0.9.4 简体中文

Apple 芯片版 DMG 和虚拟麦克风驱动都已通过 Apple 公证。[下载 Apple 芯片版 DMG](https://github.com/ruanbyte/MicDock/releases/download/v0.9.4/MicDock-0.9.4-arm64.dmg)。此预览版需手动更新。

> **LC3plus 专利许可说明**　蓝牙直连收音使用 LC3plus 的 5 ms 模式。MicDock 目前未单独取得 LC3plus 专利许可。[查看使用与分发说明](Docs/Licensing.md)。

- 在主窗口或菜单栏点击型号即可切换麦克风。收音中切换需要确认，切换后手动开启新设备。
- 主窗口或设置窗口打开时，Dock 保留应用图标，最小化也一样。全部关闭后仍可从菜单栏操作，正在进行的收音不受影响。
- 鼠标移入模型区域后，视角、缩放、重置三个图标集中显示，也可以用键盘访问。
- 新版虚拟输入在系统中显示为 **MicDock**，沿用原来 **MicDesk** 的设备标识。仅替换应用不会更新驱动。
- 通过「设置 → 应用与驱动」管理虚拟输入。DMG 拖拽只复制应用，安装、修复、恢复或移除驱动都需要另行确认。

[使用和兼容性](README.zh-CN.md) · [安装与卸载](Docs/Installation.md)
