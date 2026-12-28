# NOTICE · 第三方参考与归属说明

「手风琴」（Lid Accordion，下称“本项目”）是一个独立的开源项目。本文档说明本项目在研发过程中参考的公开资料、协议研究与概念来源，以及相关商标与归属。

## 1. 本项目原创内容

除本文列出的参考思想外，以下内容均为本项目自写或自制，并以 MIT 许可发布（全文见 [LICENSE](LICENSE)）：

- 全部 Swift 源代码与测试：`Sources/AccordionCore`（铰链读取封装、风箱建模、复音合成器、混响、音频引擎包装）、`Sources/LidAccordion`（SwiftUI / AppKit 应用）、`Sources/AccordionProbe`（命令行探针）、`Tests/AccordionCoreTests`；
- SwiftUI / AppKit 黑白极简界面、布局、`Canvas` 几何手风琴与黑白键盘绘制，以及黑白几何图标的设计与生成脚本 `Scripts/make_icon.py`；
- 四组音栓的音色设计（簧片组合、失谐量、音量、滤波器与混响参数）；
- 原创 12 小节缪塞特圆舞曲《风箱圆舞曲》的乐谱与自动演示风箱曲线；
- 文档、界面截图、`preview/valse-du-lid.wav`（由本项目 DSP 离线渲染）以及构建、安装脚本。

本项目没有复制或内嵌任何第三方项目的源代码、界面、图片、音色采样或旋律，也没有包含任何音频采样文件；所有声音均由 `Sources/AccordionCore/AccordionDSP.swift` 实时合成。

## 2. 第三方参考项目

以下项目对本项目有直接或间接的启发。本项目只参考其公开的协议研究、技术资料或创意方向，**未拷贝其代码或素材**。

| 项目 | 作者 / 维护者 | 仓库标注的许可 | 本项目参考的内容 |
| --- | --- | --- | --- |
| [samhenrigold/LidAngleSensor](https://github.com/samhenrigold/LidAngleSensor) | Sam Gold | Apache-2.0 | 被广泛引用的 MacBook 铰链角度传感器逆向项目：公开了 HID 设备标识（vendor `0x05AC`、sensor usage page `0x0020`、usage `0x008A`）与特征报告布局（report 7 的 0.01° 读数、report 1 的整度读数）。`Sources/AccordionCore/LidSensor.swift` 据此用 Swift 与 IOKit HID 重新实现读取逻辑。 |
| [ufoym/mac-angle](https://github.com/ufoym/mac-angle) | ufoym | MIT | 用 C++ 读取 MacBook 铰链角度传感器的公开实现，作为协议理解与兼容性信息的交叉参考。 |
| [LinCifeng/lid-accordion](https://github.com/LinCifeng/lid-accordion) | LinCifeng（版权 2026 Felix Lin） | PolyForm Noncommercial License 1.0.0（非商业许可） | 同一创意方向的先行项目：把 MacBook 铰链做成一件实时乐器。仅作为概念与交互方向的灵感参考，未复用代码、界面或素材。 |
| [momenbuilds/squeezebox](https://github.com/momenbuilds/squeezebox) | momenbuilds | MIT | 同一创意方向的先行项目：把 MacBook 的铰链变成可演奏的手风琴。仅作为概念与交互方向的灵感参考，未复用代码、界面或素材。 |

> 许可信息核对自各项目的 `LICENSE` / `LICENSE.md`（2026-12-28）：LidAngleSensor 为 Apache-2.0，mac-angle 为 MIT，squeezebox 为 MIT，LinCifeng/lid-accordion 的 `LICENSE.md` 为 PolyForm Noncommercial License 1.0.0。项目名称、描述与许可可能随时间变化，请以各仓库最新内容为准。各项目的版权与许可归其各自作者所有，使用或再分发其代码、素材时请遵循对应仓库的许可条款。

本项目与上述项目及其维护者没有隶属、合作、赞助或背书关系；提及这些项目不代表它们对本项目的认可。

## 3. 传感器协议与 Apple 商标

- 铰链角度传感器通过 Apple 私有的 IOKit HID 设备与特征报告读取，Apple 没有提供公开文档或稳定的公开 API。本项目使用的 HID 标识与报告格式来自社区公开的逆向研究（见上表）；代码仅调用公开的 IOKit HID API（如 `IOHIDManagerCreate`、`IOHIDDeviceGetReport`），不包含 Apple 的私有框架头文件、示例代码或非公开 SDK。
- 该私有协议未来可能随 macOS 更新而改变或失效；本项目不保证在任何机型或系统版本上都能读取到真实角度，读取失败时会自动回落到模拟风箱（见 README）。
- MacBook、MacBook Air、MacBook Pro、Mac、macOS、Apple 是 Apple Inc. 的商标。本项目与 Apple Inc. 没有关联，未获得 Apple 的赞助或背书；提及这些名称仅用于说明兼容机型与系统环境。
- 本项目不是 App Store 应用，未使用 Apple 的 App Store 分发或签名服务。

## 4. 音频与算法参考

- **Freeverb（Jezar at Dreampoint）**：`AccordionDSP.swift` 中的混响采用了公开的 Freeverb 风格结构——每个声道 8 个带阻尼的梳状滤波器、4 个全通滤波器，左右声道使用略有差异的延迟长度。这是本项目独立编写的 Swift 实现，不包含 Freeverb 的原始代码或音频素材。
- **通用 DSP 技术**：带限振荡器（polyBLEP）、双二阶（biquad）滤波器、音量包络、噪声整形与立体声混响等均为通用的数字音频技术；本项目的具体实现为自写。
- 音色与演示曲没有使用任何第三方采样库、SoundFont、商业音源或第三方音乐作品；《风箱圆舞曲》是为本项目原创的旋律与和声进行。

## 5. 界面字体与开发工具

- 界面全部使用 macOS 系统字体（SwiftUI 系统无衬线 / 等宽字体）；图标脚本使用 macOS 自带的 Avenir Next、Hiragino Sans GB 等系统字体绘制预览排版。本项目不随附或重新分发任何字体文件。
- Swift、SwiftUI、AppKit、AVFoundation（AVAudioEngine）、IOKit HID、Foundation 均为 Apple 随 macOS 与 Xcode 提供的框架。
- Python 3、Pillow、numpy 与 `iconutil` 仅在生成应用图标时作为构建工具使用（见 `Scripts/make_icon.py`），不随本项目分发；它们各自遵循其作者的许可。
- `Scripts/analyze_audio.py` 是独立的音频质检工具，使用 Python 3 与 numpy（生成频谱图时可选 matplotlib）；它不参与应用构建，相关依赖同样不随本项目分发。
- `Package.swift` 没有声明任何第三方 Swift Package 依赖。

## 6. 致谢

感谢上述项目的作者与贡献者公开分享协议研究与创意实践，让“把铰链变成乐器”这件事变得可行；也感谢 Apple 提供 Swift、SwiftUI 与 AVAudioEngine 等工具（本项目与 Apple 无关联）。如发现署名或归属有遗漏，欢迎指正。

## 7. 许可

本项目以 MIT License 发布，版权人为 “Lid Accordion contributors”，全文见 [LICENSE](LICENSE)。本文档不改变任何第三方项目的许可条款。
