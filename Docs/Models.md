# MicDock 发射器模型与灯效

应用使用 Swift 生成几何体并由 Metal 实时着色。用于校准材质的 Blender 工程不随源码分发，构建和使用应用都不需要 Blender。

实时顶点为 32 字节，位置使用全精度浮点数。模型上传后，拾取和取景直接读取共享缓冲区。Apple GPU 上的多重采样及临时深度附件使用片上存储，离开预览时释放可复用的屏幕纹理。运行 `mkdir -p .build/profile && MICDESK_PROFILE="$PWD/.build/profile" swift test -c release -j 2 --no-parallel --filter studioMemoryProfile` 可串行测量三轮切换。输出依次为轮次、机型、测试进程物理占用、Metal 分配、顶点和索引总字节数。后两项存在重叠，不能相加。

主窗口里拖动可旋转。移入模型时右下角显示一组图标，依次是视角、缩放、重置。鼠标离开后隐藏，键盘聚焦或启用旁白时保留。第一个图标可直接查看正面和背面。左右两侧、拾音网和充电触点收在「更多视角」里。用「查看按键」定位单个按键。按住露出的按键时键帽下沉，松开时回弹。仅用接触阴影表现凹陷，不改变按键颜色或状态灯。拖动旋转会取消点击，在「听写遥控」里还可离线试按。按键选择与实际渲染共用三角网格，遮挡时不触发。Mic 3、Mini 2 和 Mini 2S 可从「视角」卸下或装上磁吸背夹。Mini 2 也可切换黑色前盖与浅色裸机。

停止收音时，「灯效预览」提供熄灭、连接、录音和暂停。开始模拟或收音后，由应用状态驱动。原代连接灯为绿，其余示意蓝牙连接用蓝色。有独立录音灯的机型录音时常亮红色，暂停时红灯呼吸。开启减少动态效果后，暂停改为固定暗红色。Mini 一代和 Mini 2 没有独立录音灯，面板以文字表示录音状态。[官方灯态说明](https://support.dji.com/help/content?customId=01700007342&lang=en&paperDocType=ARTICLE&re=SG&spaceId=17)中，部分型号红灯闪烁表示静音。这里的暂停呼吸灯是应用交互设计。灯效只反映应用本地状态或预览，不表示已读到发射器独立录音、静音或电量数据。不会向发射器写命令。

## 实物依据

外形尺寸以毫米计。不同产品的标称厚度可能计入背夹或磁铁。建模时单独制作了背夹、磁铁、外壳和突出件。图中各机型独立取景，不能直接比较大小。按键位置根据说明书正投影和照片估算。芯片和布线是视觉示意，没有用拆机图还原电路或校准尺寸。

| 机型 | 标称长 × 宽 × 厚 | 参考与外观区别 |
| --- | --- | --- |
| [Mic](https://www.dji.com/mic/specs) | 47.32 × 30.43 × 20.01 | [说明书](https://dl.djicdn.com/downloads/DJI_Mic/DJI_Mic_User_Manual_v1.2_en.pdf#page=4)，斜纹外壳、右侧独立录音键 |
| [Mic 2](https://www.dji.com/mic-2/specs) | 46.06 × 30.96 × 21.83 | [说明书](https://dl.djicdn.com/downloads/DJI_Mic_2/20240426/UM/DJI_Mic_2_User_Manual_V1.2_EN.pdf#page=5)，[烟色透窗和按键](https://dji-retail.co.uk/products/dji-mic-2-1-tx-shadow-black) |
| [Mic 3](https://www.dji.com/mic-3/specs) | 28.77 × 28.34 × 16.35 | [说明书](https://dl.djicdn.com/downloads/DJI%20Mic%203/20250828/UM/DJI_Mic_3_User_Manual_EN.pdf#page=5)，雾面半透、右上橙色电源键 |
| [Mini](https://www.dji.com/mic-mini/specs) | 26.55 × 26.06 × 15.96 | [说明书](https://dl.djicdn.com/downloads/DJI_Mic_Mini/20241128/DJI_Mic_Mini_User_Manual1_v1.0_EN.pdf#page=5)，左侧双键、折面反光 |
| [Mini 2](https://www.cliftoncameras.co.uk/uploads/specifications/cliftoncameras-dji-mic-mini-2-specs.pdf#page=1) | 28.58 × 28.04 × 13.52 | [说明书](https://dl.djicdn.com/downloads/MIC_MINI_2/20260421/UM/MINI2_um_en2.pdf#page=5)，[浅灰机身配黑面板](https://photogear.co.nz/dji-mic/dji-mic-mini-2-transmitter/) |
| [Mini 2S](https://drdrone.com/pages/dji-mic-mini-2s-technical-specifications) | 28.58 × 28.04 × 13.52 | [产品图](https://store.dji.com/sg/product/dji-mic-mini-2s-transmitter?vid=241791)，雾白透壳、对角磁吸件 |

借鉴了 [MicBridge](https://github.com/conradwhitmore/DJI-Mic-Bridge)、[MicFlow](https://github.com/Lucas-learner/MicFlow)、[按键练习](https://github.com/Misakago/dji-vibe-mic/blob/main/Docs/Screenshots/Practice-dark.png)及[设置窗口](https://github.com/JosssphZhou/dji-vibe-mic/blob/main/docs/images/settings-zh.png)的设备交互思路。模型、材质和光照独立编写。未打包它们的贴图、模型、照片或截图。

## 材料证据和渲染假设

用 DJI 官方产品页、配件单品、套装和支持教程逐角度核对。在本机的 41 组 DJI 对照里，部分图片只展示配件、组合或操作中的局部，不能作为每个角度均有独立官图的证明。投影与商品摄影的焦距、布光不同。另外使用拆解实拍交叉核对下文列出的局部。Mini 2 黑色面板用单品图与不同颜色的装机照片交叉比对。Mini 2S 的按键、顶底和背面另有独立的拆解实拍。内部构造和具体材料牌号仍为近似。

| 机型 | 参考证据 | 已建模的区别 |
| --- | --- | --- |
| Mic | [单发套装](https://store.dji.com/ca/product/dji-mic-1tx?set_region=CA&vid=129621) 和 [官网](https://www.dji.com/mic) | 细斜纹、正面弧形角灯、侧边印字。未确认树脂型号 |
| Mic 2 | [官方黑色款](https://store.dji.com/sg/product/dji-mic-2-tx-black?set_region=SG) 和 [官方产品页](https://www.dji.com/mic-2) | 透灰面窗、雾面顶盖、斜纹下区、黑色背夹。USB 口偏向前窗，四个充电触点偏向底面一端 |
| Mic 3 | [官方单品](https://store.dji.com/sg/product/dji-mic-3-transmitter?set_region=SG)、[官方套装](https://store.dji.com/sg/product/dji-mic-3-tx-rx?set_region=SG) 和 [我爱音频网拆解](https://www.52audio.com/archives/253626.html) | 拆解支持透明面板和金属拾音盖，按照片调成低透的烟色雾面。五排交错 47 孔，橙色窄键 |
| Mini | [官方黑色款](https://store.dji.com/sg/product/dji-mic-mini-tx-black?set_region=SG&vid=177921)、[背面照片](https://excellentphoto.ca/products/dji-mic-mini-transmitter-infinity-black) 和 [B&H 外壳规格](https://www.bhphotovideo.com/c/product/1858478-REG/dji_cp_rn_00000431_01_mic_mini_transmitter_infinity.html/specs) | 塑料外壳，折面反光、偏右的标志、金属灰背夹和单排四触点 |
| Mini 2 | [官方产品页](https://www.dji.com/sg/mic-mini-2?set_region=SG) 和 [我爱音频网评测](https://www.52audio.com/archives/273691.html) | 白色半透主体、可换雾黑面板、两块磁铁、双排六触点 |
| Mini 2S | [单品图](https://store.dji.com/sg/product/dji-mic-mini-2s-transmitter?set_region=SG&vid=241791) 和 [DJI 使用教程](https://support.dji.com/help/content?customId=01700043679&spaceId=17) | 按图模拟白色透壳和窄橙条。取下不同颜色的磁吸盖、光线和拍摄角度会改变外观 |

侧背面和端面还对照了我爱音频网的 [Mic](https://www.52audio.com/archives/105486.html)、[Mic 2](https://www.52audio.com/archives/194243.html)、[Mic 3](https://www.52audio.com/archives/253626.html)、[Mini](https://www.52audio.com/archives/222248.html)、[Mini 2](https://www.52audio.com/archives/275627.html) 和 [Mini 2S](https://www.52audio.com/archives/282009.html) 实拍。核对重点包括初代背面斜纹与拾音网、Mic 2 两侧长槽和偏置触点、Mic 3 拆夹后的圆形定位结构、Mini 单排触点和 Mini 2 的半透机身。[DJI 配件通用性表](https://repair.dji.com/help/content?customId=01700009935&documentType=&lang=zh-CN&paperDocType=ARTICLE&re=CN&spaceId=17) 区分了 Mic 3 与 Mini 2 系的磁吸背夹。两者在模型中分别设定尺寸、转轴和磁座。Mini 2S 的夹片沿用 Mini 2 的近似形状，磁座和触点底板分别按实拍调浅。省略序列号、二维码和认证标记。图中的附加背夹磁铁与模型默认的裸夹不同。

没有找到六款发射器逐个零部件的塑料牌号、金属合金、实际折射率、透射谱、粗糙度或壁厚清单。充电盒的金属说明没有套用到发射器。Mic 2 的背夹按实物反馈校为黑色，亮边随光线变化。Mini 的背夹为金属灰，Mic 3、Mini 2 和 Mini 2S 保留深色夹片与同色系压印。颜色和反射只描述外观。机板走线、芯片和内部件是示意。

Metal 先绘制包含外壳的深度图，在弹簧、轴耳和凹槽处加入接触阴影。深色夹片保留强光下的纹理，乳白机身用柔化的漫反射近似散射。渲染透窗下面的结构后，按表面法线和视角计算折射方向、菲涅耳反射与光程衰减，并按各面板的雾化程度采样邻近颜色。使用单层折射近似，屏幕以外的光线和多次内反射没有模拟。折射率 1.49 至 1.51、等效厚度 0.74 至 0.89 mm 是视觉参数。标志和印字在光学层外单独绘制，金属、橡胶、颗粒树脂与灯罩分别调光。静态 USDZ 仅提供基础材质。

六款机身和背夹共用 [MicDock 菜单栏标志](../Resources/Brand/MicDock-Menu.svg) 的四条笔画。模型按矢量图的 16 × 16 坐标生成几何体，正面宽度约为机身的三成，背面约为夹片的四成。背面标志与夹片一起倾斜和拆装。应用、测试和静态导出均使用同一套网格，不读取用户目录或应用旁的外部标志。

## 轮廓核对

开发时曾并排对照侧面参考、上一版、当前版和叠图。这些外部参考图不随源码分发。按机身高度对齐，排除背夹、按键等突出物，分别看从正面过渡到顶端、底端的曲线。初代看前缘的收口，Mic 2 分开比对顶拱和较平的底缘，Mic 3 检查上下端的过渡。Mini 初代看前壳弧度和背边，Mini 2 与 2S 另核对拆夹后的边角、卡口和触点。照片有透视和遮挡，曲线参数是目测与轮廓拟合的近似值，不是实测公差。

## 验证与导出

- `swift test --filter MicDeskStudioTests` 检查品牌标志的笔画轮廓、正反面朝向、透窗贴合、Mic 2 背夹底色和六款机型的壳体截面、顶底弧度、卡槽边界、印字贴合、法线、三角形绕序、灯座与外壳贴合、侧边中心线、按键遮挡、灯光状态和遥控逻辑。
- `MICDESK_MODELS="$PWD/dist/Preview" swift test -c release --filter renderedCollection` 用与窗口相同的 Metal 渲染器检查六个方向的取景、LED 像素和背面漏光，输出预览图和六款正反面对照图 `models.png`。实际窗口另用 SwiftUI 添加光晕和投影。
- `MICDESK_ORBIT="$PWD/dist/Inspection/current" swift test -c release --filter orbitInspection` 导出每款 86 个角度。平视、俯视 40°、仰视 40° 各按 15° 一帧，正负 72° 各按 60° 一帧，另有正顶与正底。保存上一轮结果为同级的 `previous` 文件夹，将 `script/inspect_models.html` 复制为 `dist/Inspection/index.html` 可同步拖动两版。页面离线读取相邻文件，可选的实拍对照页在 `dist/Compare.html`。
- 自动检查覆盖了每帧有效像素和边缘裁切、缩放时的斜角取景、顶盖与透窗拼接边、接口内凹深度、网孔与触点是否被壳体遮挡。自动检查不能证明外观与真机相同，仍需看多角度图。
- `./script/export_models.sh` 输出六份静态 USDZ 至 `dist/Models`。单位为毫米。Apple 的严格 ARKit 校验逐份执行。保留独立部件和基础材质，动态灯效、程序纹理和高光随预览器而异。
- 如需单独存放本机导出结果，`./script/export_models.sh --local` 仅将输出目录换为 `dist/LocalModels`。
- [轮廓来源与商标说明](../THIRD_PARTY_NOTICES.md)。公开前仍须核查[许可与产品外观](Licensing.md)。
