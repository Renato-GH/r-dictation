# R-Dictation

[English](README.md) | 简体中文

一款 macOS 听写 App，用你自己的 API key，把语音发给你选择的服务商转写。文字可以写入 App 自带的编辑器，也可以直接输入到你正在用的其他应用。它还能转写音频文件。

适合已有或愿意申请服务商 API key，并且会用 Xcode 编译 App 的 Mac 用户。目前不提供编译好的安装包。

> Xcode 工程、scheme 和编译出的 App 名称都是 `R_ASR-Dictation`。

<p>
  <img src="docs/images/main.zh-CN.png" alt="主窗口" width="49%">
  <img src="docs/images/dashboard.zh-CN.png" alt="仪表盘：字数统计和活跃热力图" width="49%">
</p>

## 功能

**听写**

- 实时流式（边说边出字）或整句生成（说完一段再出字）
- 写入内置编辑器，或粘贴到其他应用的光标处
- 全局修饰键控制：双击开始，单击结束，长按则按住说话。默认是 Option，也可以换成 Control、Command 或 Shift，并可限定左侧或右侧
- 尽量在停顿处切分录音，完全静音的段不会上传
- 热词表，每组最多 100 个词，帮助识别人名和术语

**输出风格**

- **原话**：保留服务商返回的转写结果
- **即用**：输出整理过的文字，可选通用整理、开发指令、笔记要点。通用整理可以直接用 Google 和 Microsoft 自带的精简模式，其余情况由你选定的文本模型处理
- 由文本模型整理时会保留原话，可以恢复或复制
- 在内置编辑器里，「即用」的文字写在开始听写时的光标处，中途点到别处也不影响；「原话」跟随光标

**音频文件**

- 选择或拖入一个或多个文件：M4A、MP3、WAV、AAC、FLAC、OGG、Opus、AIFF、CAF、MP4、MPEG、MPGA、WebM
- 按当前服务商的限制，自动选择直接上传、转换格式或在停顿处切段

**文本和历史**

- 校对或改写文字，采纳前会高亮显示改动
- 菜单栏控制、最近历史和快速统计
- 仪表盘：字数、每分钟字数、估算节省的时间和活跃热力图

## 服务商

语音模型和文本模型分开选择，可以搭配两家使用。

| 服务商 | 语音模型 | 文本模型 | Key 名称 |
|---|---|---|---|
| StepFun 阶跃星辰（默认） | `stepaudio-2.5-asr` | `step-5`、`step-3.7-flash` | `STEPFUN_API_KEY` |
| Z.AI 智谱 | `glm-asr-2512` | `glm-5.3-flash` | `ZAI_API_KEY` |
| Microsoft | `MAI-Transcribe-2.5` | – | `AZURE_FOUNDRY_API_KEY` |
| Google | `gemini-transcribe-1` | `gemini-helium` | `GEMINI_API_KEY` |
| OpenAI | `gpt-transcribe` | `gpt-6-luna` | `OPENAI_API_KEY` |
| DeepSeek | – | `deepseek-flash` | `DEEPSEEK_API_KEY` |
| Inception | – | `mercury-3` | `INCEPTION_API_KEY` |

Inception 的 Mercury API 只开放到 2026 年 12 月 28 日，Inception 选项现已无法使用。

也可以手动输入其他文本模型的 ID，并指定它属于哪家服务商。

官方文档：[StepFun](https://platform.stepfun.ai/docs/en/api-reference/audio/asr-sse) · [Z.AI](https://docs.z.ai/guides/audio/glm-asr-2512) · [Microsoft](https://learn.microsoft.com/en-us/azure/ai-services/speech-service/mai-transcribe) · [Google](https://aistudio.google.com/docs/models/gemini-transcribe-1) · [OpenAI](https://developers.openai.com/api/docs/guides/speech-to-text) · [DeepSeek](https://api-docs.deepseek.com/api/create-chat-completion) · [Inception](https://docs.inceptionlabs.ai/get-started/models)

## 系统要求

- macOS 27.0 或更高版本
- Xcode 27 或更高版本（工程使用 macOS 27 SDK 和 Swift 6 语言模式）
- 至少一家语音服务商的 API key，并且需要联网
- 界面有英文和简体中文，跟随系统语言；系统是其他语言时显示英文
- 发给文本模型的提示词，以及发给 StepFun 的识别语言，都跟随界面语言。系统是中文、想用 StepFun 听写英文时，可以在**系统设置 → 通用 → 语言与地区**里把本 App 的语言单独设为英文。英文提示词用 StepFun（`step-5` 和 `stepaudio-2.5-asr`）测试过，其他服务商还没有测试

## 从源码构建

1. 克隆本仓库，用 Xcode 打开 `R_ASR-Dictation.xcodeproj`。
2. 在 `Config.xcconfig` 旁边新建 `Local.xcconfig`，写上你自己的 Team 和 bundle ID（Git 会忽略这个文件）。

   ```
   DEVELOPMENT_TEAM = 你的 Team ID
   APP_BUNDLE_ID = com.yourname.R-ASR-Dictation
   ```

3. 选择 scheme `R_ASR-Dictation` 和 **My Mac**，然后运行。

免费 Apple 账号就能在自己的 Mac 上运行，Xcode 会为它创建「Personal Team」。Apple 对免费账号有限制，例如[描述文件 7 天后过期](https://developer.apple.com/support/compare-memberships)，也不能用来分发 App。

不设置 Team 时，可以用命令行构建，并签名为仅在本机运行：

```bash
xcodebuild -project R_ASR-Dictation.xcodeproj -scheme R_ASR-Dictation \
  -destination 'platform=macOS' CODE_SIGN_IDENTITY=- build
```

macOS 的授权和 App 签名绑定。如果重新编译后权限失效，请在系统设置的列表里移除这个 App，再重新添加。

### 权限

两项都在 **系统设置 → 隐私与安全**，App 的设置窗口里有快捷入口。

- **麦克风**：听写必需
- **设备控制和数据访问**（旧版 macOS 叫「辅助功能」）：全局按键和粘贴到其他应用时必需

## API key 和费用

在 App 的 **设置 → 账户 → API Key 管理** 里填写，key 保存在 macOS 钥匙串。也可以用上表中的同名环境变量，钥匙串优先。

- **费用由各服务商定价，你直接付给他们。** 听写、文件转写、整理、校对和改写都会调用 API，遇到网络错误、限流或服务器错误时，每段最多可能自动尝试 30 次
- **StepFun** 使用 Step Plan 端点，需要[订阅 Step Plan](https://platform.stepfun.ai/docs/en/step-plan/overview)。两类模型默认都是 StepFun，没有订阅的话，请先改选其他模型
- **Microsoft** 默认使用 Sweden Central 区域端点。要用自己的 Azure Speech 资源，请在同一页面填写它的 HTTPS 根地址，或设置 `AZURE_FOUNDRY_ENDPOINT` 或 `AZURE_FOUNDRY_REGION`

## 数据去向

请求用你自己的 API key，从你的 Mac 直接发给你选择的服务商。本项目没有自己的服务器，App 里也没有统计分析代码。

**发给语音服务商：** 录音或音频文件；启用热词时还包括热词。用 StepFun、Z.AI 或 OpenAI 听写时，编辑器里已有文字的末尾部分也会作为上下文发送（实时流式最多 600 字符，整句生成最多 2,000 字符）。

**发给文本服务商：** 你要校对、改写或整理的文字，以及你输入的改写要求；启用热词时还包括热词。

**超过 15 MB 的文件用 Google 转写时**，会通过 Google Files API 上传。App 会在用完后请求删除；如果删除失败，Google 会在 [48 小时后自动删除](https://aistudio.google.com/docs/files)。

服务商如何保存和使用数据，以各家条款为准。

**存在本机：**

- 转写历史（最多 2,000 条，未加密的 JSON）和热词，位于 App 的沙盒容器
- API key，位于钥匙串
- 临时音频分段，处理后删除；另有一份体积很小的录音技术日志，不含转写文字

粘贴到其他应用时会使用剪贴板，并覆盖原来的内容。

## AI 生成内容

转写结果，以及整理、校对、改写后的文字都由 AI 模型生成，可能出错，使用前请自行核对。主窗口和校对、改写的结果窗口里都有一行提示。

如果你在欧盟分发或部署这个 App：欧盟 AI Act 对免费开源软件的豁免（[第 2 条第 12 款](https://artificialintelligenceact.eu/article/2/)）不包括[第 50 条](https://artificialintelligenceact.eu/article/50/)的透明度义务，例如告知用户正在和 AI 互动、标记生成的内容。

## 已知限制

- 不支持离线或本机识别
- 粘贴到其他应用时，文字按段追加，之后不会回头修改
- 由 Google 或 Microsoft 直接精简时只返回整理后的文字，没有原话可以恢复
- 模型名称写在代码里，服务商下线语音模型后需要改代码
- 没有自动化测试

## 开发

- `scripts/generate-sounds.py`：重新生成开始和结束提示音
- `scripts/sync-version.sh`：更新 Xcode 工程里的版本号
- 版本历史：[docs/CHANGELOG.md](docs/CHANGELOG.md)

## 维护说明

这是个人项目，按现状提供，不保证回复 issue，也不保证持续更新。

## 许可证

[MIT](LICENSE) © 2026 Renato。App 没有第三方代码依赖，详见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

本项目与上述服务商没有关联，也未获其认可。产品名称归各自所有者。
