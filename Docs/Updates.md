# MicDock 应用内更新

**0.9.4 及更早版本**没有更新组件。请退出应用，下载一次[正式版](https://github.com/ruanbyte/MicDock/releases/latest)，将 MicDock 拖入「应用程序」替换旧版，推出磁盘映像后再打开。无需重新安装驱动。

**从 0.9.5 正式版开始**，MicDock 默认在启动时及每 4 小时向 GitHub 检查更新。发现新版后主窗口和菜单栏面板会显示「更新」。点开后由 Sparkle 提供下载、安装与重启确认。收音、录音、播放、听写或驱动维护时仍能看到提示，请结束当前操作再更新。虚拟麦克风驱动始终单独维护。

「设置 → 应用与驱动」可关闭自动检查或手动检查。关闭后重新启动仍会保留选择。普通源码构建不连接更新服务。若 GitHub 无法访问，可稍后从设置重试。

## 发布工具

- 正式渠道使用 [GitHub Latest 的固定附件地址](https://github.com/ruanbyte/MicDock/releases/latest/download/appcast.xml)。每次发布使用唯一的版本标签和 DMG 文件名。清单里的下载地址固定到该版本，避免切换 Latest 时混用不同版本。
- Developer ID 构建自动加载 [更新地址与公钥](../script/update_channel.sh)。[Sparkle 2.11.2](https://github.com/sparkle-project/Sparkle/releases/tag/2.11.2) 由 SwiftPM 校验 SHA-256。更新时验证清单签名、应用标识、HTTPS 来源、包大小、磁盘空间、归档签名和代码签名。禁用自动安装、PKG 更新和网页型更新。
- 更新签名私钥保存在发布 Mac 的钥匙串中，账户为 `local.micdesk.desktop`。请安全备份。迁移发布环境时恢复原密钥并核对公钥，切勿直接换一把密钥或上传私钥。Apple 签名和公证凭证独立管理。

## 每次发布

1. 递增 `Resources/Desk-Info.plist` 的短版本号和整数构建号。更新双语说明、版本记录和许可声明。保持应用标识、签名团队和更新公钥不变。
2. 依照[发布指南](Release.md)签名、分别公证驱动和 DMG，并给 DMG 装订票据。将最终文件放到 `dist/Release-版本号/MicDock-版本号-arm64.dmg`，在同目录按文件名生成 `.dmg.sha256`。签名清单必须基于装订后的最终文件生成。
3. 运行下列命令。第一条只做本地校验并生成签名清单。第二条包含第一条的工作，还会上传 DMG、校验值、许可声明及清单到同一份 GitHub 草稿。使用已推送且审核过的完整提交 SHA 和公开发布说明文件路径。

```sh
./script/prepare_update.sh
./script/prepare_update.sh --draft "$COMMIT_SHA" "$NOTES_FILE"
```

4. 核对草稿附件再发布为正式版，设为 **Latest**。仅传 DMG、改名、手工编辑清单或勾选 Pre-release 都无法完成更新。发布后从固定地址重新下载清单，核对版本、签名及实际下载的 DMG 校验值。旧版安装包保留在原标签下。需要回退时可暂时将 Latest 指回上一份完整正式版，已安装新版的用户需要更高构建号的修复包。

## 隔离验收

```sh
source script/update_channel.sh
MICDESK_SOAK=1 swift test -c release -j 4
bash Tests/Packaging/UpdateRehearsal.sh
```

在有图形会话的 Mac 上运行。演练使用临时应用标识和一次性密钥，只在临时副本中用本机回环 HTTP 测试。它验证篡改清单被拒、后台发现新版、忙碌保护、稍后提醒、手动检查、安装 DMG 和重启。正式应用只接受 HTTPS。界面验收需模拟发现新版，检查 852 点最小窗口的中英文标题、更新和录音库按钮，以及菜单栏面板。
