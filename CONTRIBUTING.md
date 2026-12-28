# 参与贡献 · Contributing

谢谢你对「手风琴 / Lid Accordion」感兴趣！这是一个小而完整的 macOS 原生项目，欢迎提交 Issue 和 Pull Request。

## 开发环境

- macOS 14 及以上，Xcode 或 Command Line Tools（Swift 5.9+）。
- 项目没有第三方 Swift 依赖，也**不希望引入**运行时依赖或网络请求。
- 只有重新生成图标时才需要 Python 3 + Pillow + numpy + `iconutil`（仓库已带 `Resources/AppIcon.icns`）。

```bash
git clone https://github.com/Zijian-Qin/lid-accordion.git
cd lid-accordion

swift test                         # 31 项核心单元测试（约 5 秒）
./Scripts/run.sh                   # release 构建并打开应用
swift build --product accordion-probe
.build/debug/accordion-probe --lid # 读取真实铰链角度 4 秒
```

更多命令（离线渲染、图标生成、安装、音频分析）见 [README.md](README.md) 的「构建与开发」。

## 可以贡献什么

- **硬件兼容性反馈**：在更多 MacBook 机型 / macOS 版本上测试真实铰链读数；Issue 中请附上机型标识（`sysctl -n hw.model`）、macOS 版本，以及
  `hidutil list --matching '{"VendorID":0x5ac,"PrimaryUsagePage":32,"PrimaryUsage":138}'` 的输出。
- **音色与表现力**：合成器参数、风箱模型、音栓平衡的改进；请优先附上可复现的测量数据。
- **界面与可访问性**：黑白极简风格下的细节优化；请保持「黑白灰、少文字、不堆装饰」的方向。
- **文档、测试与兼容性修复**。

## 提交前检查

```bash
swift test
./Scripts/build_app.sh
```

- **UI 改动**：请在真实应用中检查待机、按下白键 / 黑键、自动演示、模拟风箱、静音（`Esc`）等状态，并更新 `docs/shot-*.png` 与 README 中对应的角度 / 按键描述。
- **音频改动**：请额外运行
  `swift build --product accordion-probe && .build/debug/accordion-probe --render-demo /tmp/demo.wav` 与
  `python3 Scripts/analyze_audio.py`，确认无削波、无 NaN、响度合理；如声音相关源码有变更，请更新或说明 `docs/audio-qa.md` 中对应指标的适用范围。
- **传感器 / 风箱控制**：请确保静止抖动不会误触发，反向运动能正确得到负方向；`HingeEngineTests` 覆盖了这些行为。
- **纯合成与原创性**：不要引入采样、SoundFont、第三方音乐作品、第三方代码或素材；UI 图标与插画均由代码绘制。
- **隐私**：不要加入网络请求、遥测、录音、用户数据存储或新的系统权限。

## 代码风格

- 尽量沿用现有文件的组织方式与命名习惯；核心逻辑放在 `Sources/AccordionCore`，界面放在 `Sources/LidAccordion`。
- 实时音频回调内不要分配内存或做 I/O；控制命令通过现有队列传递。
- 注释解释「为什么」，保持简洁；用户可见文案保持克制，避免在界面里堆叠说明文字。
- 不要重排无关代码或提交格式化产生的噪声 diff。

## Pull Request

- 一个 PR 聚焦一件事，说明动机、实现方式与验证结果。
- UI 改动请附前后截图；音频改动请附测量数据；硬件相关改动请写明测试机型与系统版本。
- 提交即表示你同意以本项目的 [MIT License](LICENSE) 发布你的贡献。

## 行为准则

请保持友善、尊重与建设性；针对问题本身讨论，不攻击个人。维护者可以关闭不符合项目方向或无法复现的 Issue / PR。

## 安全与私密信息

请勿在 Issue、日志或截图中公开序列号、Apple ID、个人路径、访问令牌等私密信息；上传 `hidutil` / 系统信息前请先自行检查。
