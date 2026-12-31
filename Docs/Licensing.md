# MicDock 0.9.6 · LC3plus patent notice / 专利许可说明

## English

**MicDock has not obtained a separate LC3plus patent license.** The app uses Google’s liblc3 to decode 5 ms audio frames at 48 kHz over a direct Bluetooth connection. This feature is included in the source and the signed Mac app.

MicDock’s original code is available under MIT. Google’s liblc3 is available under Apache 2.0. [Section 3 of Apache 2.0](https://www.apache.org/licenses/LICENSE-2.0) covers certain patent claims that contributors can license. It does not guarantee coverage of patents held by others. [Fraunhofer IIS](https://www.iis.fraunhofer.de/en/ff/amm/lizenz/patent.html) offers licenses for its LC3plus patents.

Whether additional rights are needed for use, source distribution, local builds, redistribution of the app or commercial integration depends on the relevant patents, jurisdiction and use. MicDock has not established that free distribution is exempt. Apple notarization does not resolve this question. Check the rights applicable to your intended use before redistributing or integrating the decoder.

If you represent a rights holder, please open a GitHub issue in the MicDock repository identifying the affected version, feature and relevant patent or license. Please keep confidential material out of public issues. We will review the concern and, where appropriate, suspend affected downloads, remove the feature or seek a license.

## 简体中文

**MicDock 目前未单独取得 LC3plus 专利许可。** 蓝牙直连收音时，应用通过 Google 的 liblc3 解码时长为 5 ms、采样率为 48 kHz 的音频帧。源码和已签名的 Mac 应用都包含这项功能。

MicDock 原创代码采用 MIT 许可，Google 的 liblc3 采用 Apache 2.0 许可。[Apache 2.0 第 3 条](https://www.apache.org/licenses/LICENSE-2.0)涵盖贡献者有权许可的特定专利权利要求，无法保证覆盖其他权利人的专利。[Fraunhofer IIS](https://www.iis.fraunhofer.de/en/ff/amm/lizenz/patent.html) 提供其持有的 LC3plus 相关专利许可。

使用软件、公开源码、自行编译、再分发安装包或集成到商业产品是否需要额外许可，取决于相关专利、适用地区和具体用途。我们尚未确认免费分发可获豁免。Apple 公证也不涉及这项授权判断。再分发或集成解码器前，请核实相应用途的许可范围。

权利人或其代表可在 MicDock 仓库提交 GitHub Issue，注明涉及的版本、功能和相关专利或许可依据。请勿在公开讨论中提供保密材料。我们会核实反馈，视情况暂停相关下载、移除有关功能或申请许可。

## 技术与许可依据

以下记录说明本版本采用的代码和技术，供核查使用，不构成法律意见。

| 对象 | 核查结果 | 工程决定 |
| --- | --- | --- |
| MicDock 原创代码 | [MIT](https://opensource.org/license/mit) | 允许修改、商用和再分发。保留版权和许可文本。 |
| 四个项目的原创部分 | 四份根目录均为 MIT，Mic 3 分支沿用上游版权人 | 提交版本和许可原文已列在[来源清单](../THIRD_PARTY_NOTICES.md)。每次移植额外核对文件头与来源，保留实际适用声明。 |
| [Google liblc3 v1.1.3](https://github.com/google/liblc3/tree/96a3af0beb5487aca3b98a4b992a539a1f6d80d1) | Apache-2.0。候选版本与 MicFlow、Misakago 的来源记录一致。MicBridge 使用另一提交 | 已用于主应用、测试窗口和离线测试，保留原始声明与 Apache 2.0 全文，详见 [来源](../Vendor/liblc3/UPSTREAM.md)。发布前另核查最终二进制。 |
| [MicBridge Audio](https://github.com/conradwhitmore/DJI-Mic-Bridge/blob/71d5ab88043ef87fb64f71b503ad8e1de511adeb/THIRD_PARTY_NOTICES.md) | BlackHole 衍生驱动，GPL-3.0 | MicDock 使用自行实现的 Core Audio 输入插件，未引入该驱动。 |
| [Mic 3 的 USB 部分](https://github.com/JosssphZhou/dji-vibe-mic/blob/ebfeffac0e0cba0fa826bd9b9ce6bfdcd571e4b5/NOTICE.md) | mic3-bridge 部分为 MIT，另含 libusb 的 LGPL-2.1-or-later 义务 | 未引入。使用原生 IOKit。未来若分发 libusb，单独审查动态库可替换性、对应源码、许可及签名限制。 |
| 资产、商标和固件 | 根许可不包含第三方商标、产品图或厂商固件 | 采用独立名称、图标、几何模型和贴图。只用机型文字说明兼容性与独立身份，不打包固件、品牌铭牌及未经许可的素材。参阅 [DJI 商标指引](https://www.dji.com/terms?from=footer&site=pro)。 |

应用图标、菜单栏、发射器和背夹均使用 MicDock 自有标志。实时模型由代码生成，见[模型说明](Models.md)。[第三方声明](../THIRD_PARTY_NOTICES.md#appearance-and-branding)说明了模型用途、商标归属和许可范围。独立建模及声明本身不构成第三方外观设计授权。

## 为什么 5 ms 需要单独确认

本版本的[构建配置](../Package.swift)启用短帧并关闭高分辨率模式。[解码器](../Sources/MicDeskAudio/Decoder.swift)以 5,000 微秒和 48,000 Hz 初始化。

1. [Mic 2 的解码参数](https://github.com/conradwhitmore/DJI-Mic-Bridge/blob/71d5ab88043ef87fb64f71b503ad8e1de511adeb/Sources/MicLinkCore/StreamDecoder.swift#L100-L125)和 [Mic Mini 的实测记录](https://github.com/Lucas-learner/MicFlow/blob/75ca29a2a9c84d8db4403dfbefaeff70bc04291f/DEVELOPMENT.md#L19-L23)指向单声道、48 kHz、每帧 5 ms、111 字节。每帧应解出 240 个采样。这里的 48 kHz 是解码输出，不证明原始拾音带宽、无损或与接收器等效。
2. [Google 的头文件](https://github.com/google/liblc3/blob/96a3af0beb5487aca3b98a4b992a539a1f6d80d1/include/lc3.h#L46-L68)和[实现](https://github.com/google/liblc3/blob/96a3af0beb5487aca3b98a4b992a539a1f6d80d1/src/lc3.c#L59-L83)将 5 ms 归入 LC3 Plus。关掉 HR 高分辨率模式仍然需要 LC3_PLUS。不能把普通蓝牙 [LC3 规范](https://www.bluetooth.com/specifications/specs/low-complexity-communication-codec-1-0-1/)直接套用到通过经典蓝牙串口发送的 5 ms 数据。参阅 [ETSI TS 103 634 v1.7.1 §4.1](https://www.etsi.org/deliver/etsi_TS/103600_103699/103634/01.07.01_60/ts_103634v010701p.pdf#page=19)。
3. [Apache 2.0 第 3、4 条](https://www.apache.org/licenses/LICENSE-2.0)对贡献者可授予且其贡献必然涉及的专利权利要求提供有限授权。该条款不能自动覆盖所有外部权利人。[Fraunhofer](https://www.iis.fraunhofer.de/en/ff/amm/lizenz/patent.html)说明 LC3plus 由 IIS 与 Ericsson 共同开发，并提供其自身相关专利许可。联合开发本身也不能证明需要分别付费。
4. [ETSI 知识产权政策](https://www.etsi.org/resources/intellectual-property-rights/)中的 FRAND 承诺及专利声明数据库有助于查找潜在权利人。登记不证明每项权利都必要、有效或在目标地区适用，也不等于获得许可。

## 各类用途仍待确认的事项

| 用法 | 需分别确认 |
| --- | --- |
| 内部实机评估 | 是否需要评估许可，适用人员、期限和设备范围。 |
| 公开源码和用户自编译 | 是否允许提供集成源码、构建脚本，以及用户编译并使用。 |
| 签名包及更新 | 是否覆盖全球免费 macOS 二进制、下载量、下游复制和更新。 |
| MIT 衍生项目 | 现有许可是否覆盖再分发、重新编译和商用衍生版。不能把只覆盖发行方的许可包装成通用授权。 |

书面结论需说明适用范围、主体、期限、地区、费用和再分发边界。存在疑问时交由合资格人士核实。请将涉及个人信息、商业条款或保密义务的材料留在仓库外。

0.9.6（构建 36）已完成发行签名和公证。干净系统上的首次安装测试尚未完成。见[发布指南](Release.md)。
