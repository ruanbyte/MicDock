# MicDock release preparation

[English README](../README.md) · [中文说明](../README.zh-CN.md) · [0.9.6 changes](../CHANGELOG.md)

Build 36 of the Apple silicon DMG and its driver passed Apple notarization. A new build requires its own submission. These commands prepare local files. They do not create a GitHub repository, commit, push, submit to Apple or install a driver. Run them from the source root. Use an Apple silicon Mac, macOS 26+, an Xcode toolchain with Swift 6.2+ and the macOS 26+ SDK. Run the checks as a regular user.

## 1. Prepare the source snapshot

```sh
python3 script/prepare_github.py
python3 script/prepare_github.py --export dist/GitHub-0.9.6
(cd dist/GitHub-0.9.6 && shasum -a 256 -c SHA256SUMS)
```

Use a fresh output directory each time. `MicDock/` contains the candidate repository tree, including uncommitted work from the approved source directories. `MicDock-0.9.6-source.zip` contains the same files and executable modes. The exporter checks local Markdown links, synthetic device names in tests and a limited set of private-data patterns. It excludes local signing files, development notes, correspondence drafts, editor settings, Git history and binary releases. Inspect the actual files and images manually too. Verify the public commit author and committer addresses before any future commit.

For a clean build, unzip the archive into a new temporary directory and run the remaining commands from the extracted `MicDock` directory. Keep that build separate from the pristine export.

## 2. Build and test

```sh
MICDESK_SOAK=1 swift test -c release -j 4
./Driver/check.sh
./script/build_and_run.sh --installer
bash Tests/Packaging/AppPackages.sh
bash Tests/Packaging/DriverPackages.sh
```

The offline driver host and package tests use scratch locations. No microphones or administrator access are required. To regenerate the README images from the app with a synthetic radio and in-memory sink, use the following command, then inspect `desktop-en.png` and `desktop-zh.png` before copying them to `Docs/assets/`.

```sh
mkdir -p .build/screens
MICDESK_STAGE_BITMAP=1 MICDESK_DESKTOP_RENDER="$PWD/.build/screens" \
    swift test -c release -j 4 --filter renderDesktop
```

## 3. Make a local DMG

The packaging tools require Python 3.11 or newer. The pinned [dmgbuild](https://pypi.org/project/dmgbuild/) tools are isolated from the app and are not shipped in it. Only the dependency installation requires a download.

```sh
python3.12 -m venv .build/dmg-venv
.build/dmg-venv/bin/python3 -m pip install --require-hashes --only-binary :all: -r script/dmg/requirements.txt
unset MICDOCK_APPLICATION_IDENTITY MICDOCK_INSTALLER_IDENTITY MICDOCK_FEED_URL MICDOCK_PUBLIC_ED_KEY
./script/build_and_run.sh --dmg
(cd dist/DMG-0.9.6 && shasum -a 256 -c MicDock-0.9.6-arm64-local.dmg.sha256)
```

For an existing packaging environment, set `MICDOCK_DMG_PYTHON` to its absolute Python executable. The local mode deliberately skips the desktop development identity. It uses ad hoc signatures for code, leaves installer archives unsigned and writes a `-local.dmg` and SHA-256 file. It never replaces the installed app. The image contains the app, an Applications shortcut and hidden Finder artwork. The driver installers live inside the app.

The builder runs [the disk image checks](../Tests/Packaging/DiskImage.sh) before moving the result to `dist/`. They check the hash, filesystem, read-only mount, Finder metadata, both artwork resolutions, application copy, code signatures, expanded driver packages and notices. To repeat them, run `bash Tests/Packaging/DiskImage.sh dist/DMG-0.9.6/MicDock-0.9.6-arm64-local.dmg`. Open the DMG in Finder to confirm that icons and text align. Avoid running directly from the image.

## 4. Before any public release

- Include the [LC3plus disclosure](Licensing.md) in the release notes alongside the DMG and source links. Keep the [third-party notices](../THIRD_PARTY_NOTICES.md) intact. Record any unresolved patent questions for source and binary distribution separately. Disclosure does not grant rights.
- If a rights holder raises a concern, identify the affected versions and distribution channels. Review the claim and suspend affected downloads or remove the feature as appropriate. If licensing is needed, confirm coverage before resuming distribution of that feature.
- Review version numbers, public changelog, signing identities and what certificate details would be visible. A candidate build uses explicit `MICDOCK_APPLICATION_IDENTITY` and `MICDOCK_INSTALLER_IDENTITY` values. It requests Apple timestamps, verifies Developer ID signatures and produces a `-candidate.dmg`. Keep credentials outside the repository.
- Follow Apple’s [packaging](https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution) and [notarization](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution) guidance. Validate the final notarization ticket with `xcrun stapler validate`. Recompute checksums after any signing or stapling and recheck the exact final image. Developer ID builds always embed the [signed update channel](Updates.md). Stage the stapled image and its checksum in the release folder. Run `./script/prepare_update.sh` to verify the image and sign the feed before publication.
- On a clean Mac, test a quarantined download, drag installation, optional driver installation, initial permissions, local recording, virtual input in a second app, removal and upgrade from an older driver. Check default audio routes before and after. Open Settings and the main window, minimize, close in both orders and reopen from the menu bar. Test shortcut cancellation with non-sensitive drafts. Report only hardware and firmware combinations actually tested.
- Publish only explicitly approved artifacts. Keep local previews and all of `dist/` out of source control.

### Checking a notarized disk image

The public-facing artifact is a DMG. **Developer ID Application** signs the app, driver, maintenance helper and DMG. **Developer ID Installer** signs the installer packages inside the app. Only driver maintenance uses the packages. The certificate holder and team are visible in signed artifacts.

For this build, the maintenance executable embeds the driver as data. When signing a new build, set `MICDOCK_NOTARY_DIR` to a fresh absolute directory outside the repository for that invocation of `--dmg`. The build saves a ZIP of the exact signed driver there. An existing directory is refused to avoid mixing builds. Submit that ZIP as well as the outer DMG to Apple's notary service, and check both acceptance logs against the submitted hashes. Never install the driver to prepare a release. Staple the accepted DMG and verify the final bytes before publishing. Renaming the image alone does not sign or notarize it.

With the packaging tools from step 3, check the final image and its adjacent `.sha256` file from the repository root.

```sh
bash Tests/Packaging/DiskImage.sh dist/Release-0.9.6/MicDock-0.9.6-arm64.dmg
```

The final name enables additional ticket validation and Gatekeeper checks on the image, the copied application and the three driver packages. Keep Apple submission identifiers, credentials, signing material and service logs outside the source snapshot.

## 中文速查

1. 用第 1 节导出干净的源码目录和校验文件。公开前检查导出内容、截图、提交者姓名和邮箱，避免直接推送开发仓库的历史。
2. 将源码 ZIP 解压到新的临时目录，在其中执行第 2 节测试。普通源码构建不需要 Python 打包工具。
3. 第 3 节只制作本地 DMG。首次需要 Python 3.11 或更高版本，示例使用 3.12。脚本会只读挂载并检查镜像，手动验收时仍需在访达里看一次排版。
4. 每次发布都要在源码和 DMG 下载链接旁附上 [LC3plus 声明](Licensing.md)，分别记录两者的许可范围和未确认事项。完成 Developer ID 签名、公证、票据验证并更新校验值。对外分发的是 DMG，内置 PKG 只用于维护虚拟麦克风驱动。签名会显示证书持有者和开发者团队。在干净的 Mac 上验证下载、安装、授权、升级、卸载和真机收音。所有 `-local.dmg` 和本地测试 PKG 均不作为公开安装包。
