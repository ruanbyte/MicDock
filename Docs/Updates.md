# MicDock 桌面更新

普通本机构建不下载、不链接 Sparkle，也不请求更新服务器。尚未配置正式更新源时，已安装的本地版本需要手动替换一次，才能进入签名更新渠道。

启用更新的版本默认只手动检查。用户可允许定期检查，发现新版本时仅在 MicDock 内提示，点击后由 Sparkle 显示安装确认。收音、录音、听写、诊断和驱动维护等工作进行中会阻止检查。取得更新和准备重启时会再次检查工作状态。更新只接受应用归档，虚拟音频驱动单独维护。

## 构建

[官方 SwiftPM 清单](https://github.com/sparkle-project/Sparkle/blob/2.11.2/Package.swift)固定 Sparkle 2.11.2 和 SHA-256。SwiftPM 校验官方归档，打包脚本嵌入框架与许可证，逐层签名并检查运行路径和签名。

- 一起设置 `MICDOCK_FEED_URL` 和 `MICDOCK_PUBLIC_ED_KEY`。前者为正式 HTTPS appcast 地址，后者为对应的 Base64 编码 Ed25519 公钥。缺任何一项都会拒绝配置。私钥留在发布环境，禁止写入仓库、应用或命令行参数。
- 发行环境还要设置 `MICDOCK_APPLICATION_IDENTITY` 和 `MICDOCK_INSTALLER_IDENTITY`，分别使用有效的 Developer ID Application 与 Developer ID Installer 证书。递增 `CFBundleVersion`，保持应用标识和签名团队稳定。运行 `script/build_and_run.sh --package`。本地暂存测试可省略这两个证书变量并使用本地签名，本地签名产物不对外分发。
- 对主应用检查 `codesign --verify --deep --strict`、公证并装订票据，然后用 `xcrun stapler validate` 验证。核对包中的 `SURequireSignedFeed` 和 `SUVerifyUpdateBeforeExtraction` 均为真，`SUAllowsAutomaticUpdates` 与 `SUEnableAutomaticChecks` 均为假。检查可执行文件的 `@rpath` 和 `Contents/Resources/Sparkle-LICENSE.txt`。

## 生成并验证更新清单

使用同一官方归档中的工具。以下命令只在发布环境生成文件，不上传。将 `APP` 指向已公证并装订票据的 MicDock.app，`ARCHIVES` 指向专用发布目录，`DOWNLOAD_PREFIX` 设为以斜杠结尾的 HTTPS 下载目录，`KEY_FILE` 指向仓库外受保护的 Sparkle 私钥文件。首次发布时使用空目录，后续发布保留之前的 appcast 和归档。此例约定清单文件名为 `appcast.xml`。

```bash
set -euo pipefail
TOOLS=(.build/artifacts/*/Sparkle/bin)
[[ ${#TOOLS[@]} -eq 1 && -x "${TOOLS[0]}/generate_appcast" ]]
[[ "$DOWNLOAD_PREFIX" == https://*/ && "$MICDOCK_FEED_URL" == https://*/appcast.xml ]]
plist="$APP/Contents/Info.plist"
[[ "$(plutil -extract SUFeedURL raw "$plist")" == "$MICDOCK_FEED_URL" ]]
[[ "$(plutil -extract SUPublicEDKey raw "$plist")" == "$MICDOCK_PUBLIC_ED_KEY" ]]
codesign --verify --deep --strict "$APP"
xcrun stapler validate "$APP"
build="$(plutil -extract CFBundleVersion raw "$plist")"
name="MicDock-$build.zip"
[[ ! -e "$ARCHIVES/$name" ]]
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ARCHIVES/$name"
"${TOOLS[0]}/generate_appcast" --ed-key-file - --maximum-deltas 0 \
  --download-url-prefix "$DOWNLOAD_PREFIX" "$ARCHIVES" < "$KEY_FILE"
feed="$ARCHIVES/appcast.xml"
"${TOOLS[0]}/sign_update" --verify --ed-key-file - "$feed" < "$KEY_FILE"
signature="$(xmllint --nonet --xpath \
  "string(//enclosure[@url='$DOWNLOAD_PREFIX$name']/@*[local-name()='edSignature'])" "$feed")"
[[ -n "$signature" ]]
"${TOOLS[0]}/sign_update" --verify --ed-key-file - "$ARCHIVES/$name" "$signature" < "$KEY_FILE"
```

对照 [Sparkle 发布流程](https://sparkle-project.org/documentation/) 和 [签名选项](https://sparkle-project.org/documentation/customization/)。发布前用相同公钥的旧版在隔离机器验收升级、取消、忙碌拦截与错误签名拒绝。先发布已验证的归档，再发布签名清单。签名后不再修改清单或发布说明，服务器也应禁用自动改写。更新源或签名配置未就绪时，保留手动分发。
