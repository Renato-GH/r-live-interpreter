# r-live-interpreter

[English](README.md) | 简体中文

一个用于实时语音翻译和口语练习的 App，支持 iPhone、iPad 和 Mac，用 SwiftUI 和 OpenAI Realtime API 编写。适合需要跨语言交谈或练口语，并且会用 Xcode 构建 App、愿意使用自己 API key 的人。

Xcode 工程、target 和 App 仍沿用原名 RealtimeInterpreter。

![Mac 上的翻译历史，iPhone 上的对话详情](docs/images/screenshot.zh-CN.png)

## 功能

**翻译官**，有三条线路：

| 线路 | 方向 | 工作方式 |
|---|---|---|
| Realtime | 双向 | 识别说的是两种语言中的哪一种，翻译成另一种。使用 `gpt-realtime-2.1-mini`（默认）或 `gpt-realtime-2.1` |
| Realtime Translate | 单向 | 译文固定为对方语言。使用 `gpt-realtime-translate` |
| Non-Realtime | 双向 | 先录音，再转写、翻译并朗读结果 |

**陪练员**，有三种模式。选了 Realtime Translate 线路时，陪练改用普通 Realtime 线路。

- 自由对话：用正在学的语言随意聊天
- 角色扮演：六个场景（餐厅点餐、购买火车票、酒店入住、购物、问路、咖啡店）
- 影子跟读：AI 朗读一句，你跟读，然后得到反馈和评分

**其他**

- 八种语言：中文、英语、意大利语、日语、韩语、西班牙语、法语、德语
- WebRTC（默认，延迟更低）或 WebSocket（可以保存和回放 AI 语音）
- 自动检测语音，或按住说话
- 十种音色，可调语速
- Mac 版可调消息字号
- 翻译和练习的历史记录
- 自定义提示词
- iPhone 和 iPad 上有分屏的沉浸翻译界面

## 系统要求

- iOS / iPadOS 26.2 或 macOS 26.2 及以上
- Xcode 26.3 及以上。工程最后以 Xcode 26.3 的格式保存
- 一个 OpenAI API key
- 界面有英文和简体中文，跟随系统语言；系统是其他语言时显示英文

## 从源码构建

1. 克隆仓库，打开 `R_RealtimeInterpreter.xcodeproj`。
2. 等 Xcode 下载 WebRTC 包。本项目使用 [stasel/WebRTC](https://github.com/stasel/WebRTC) 159.0.0。`Package.resolved` 没有入库。
3. 在 `Config.xcconfig` 旁边新建 `Local.xcconfig`，写上你自己的 Team 和 bundle ID（Git 会忽略这个文件）。Mac 版会在 bundle ID 后面加上 `Mac`。

   ```
   DEVELOPMENT_TEAM = 你的 Team ID
   APP_BUNDLE_ID = com.yourname.R-RealtimeInterpreter
   ```

4. 选择 `R-RealtimeInterpreteriOS` 或 `R-RealtimeInterpreterMac` scheme，然后运行。

不签名，只检查两端能否编译：

```bash
./scripts/verify.sh
```

脚本会先退出正在运行的 Mac 版 App，再构建 macOS 版和 iOS 模拟器版。

在 `Local.xcconfig` 里设好 Team 后，可以用命令行构建并安装到已配对的 iPhone：

```bash
IOS_DEVICE_UDID='<你的设备 UDID>' ./scripts/deploy_ios.sh
```

使用免费 Apple 账号时，描述文件 7 天后过期，之后要重新构建和安装；每台设备最多装 3 个这样的 App。详见 [Apple 的会员资格对比](https://developer.apple.com/support/compare-memberships)。

## API key 和费用

在 App 的「设置」里填写 key，保存在钥匙串中。没有保存 key 时，App 会读取环境变量 `OPENAI_API_KEY`、`DEEPSEEK_API_KEY` 和 `INCEPTION_API_KEY`。

| 服务商 | 用途 | 获取 key |
|---|---|---|
| OpenAI | 必需。实时语音、转写、朗读，以及默认的文本处理 | [platform.openai.com/api-keys](https://platform.openai.com/api-keys) |
| DeepSeek | 可选。Non-Realtime 线路的文本处理（`deepseek-flash`） | [platform.deepseek.com/api_keys](https://platform.deepseek.com/api_keys) |
| Inception | 可选。Non-Realtime 线路的文本处理（`mercury-3`） | [platform.inceptionlabs.ai](https://platform.inceptionlabs.ai/dashboard/api-keys) |

Inception 的 Mercury API 只开放到 2026 年 12 月 28 日，Inception 选项现已无法使用。

**服务商会按用量向你收费。** 开始使用前，先在服务商那里设好消费上限，并查看 [OpenAI 价格](https://developers.openai.com/api/docs/pricing)和 [Realtime 费用说明](https://developers.openai.com/api/docs/guides/realtime-costs)。影响费用的几点：

- Realtime 对话按 token 计费。每一轮都会重新发送之前的对话，会话越长越贵。换话题时建议新开会话。
- Realtime Translate 和它的实时原文按音频时长计费。麦克风开着时，App 会持续发送音频，包括静音。没人说话时请关麦，用完请结束会话。
- `gpt-realtime-2.1` 比默认的 `gpt-realtime-2.1-mini` 贵。
- 不需要实时回应的内容可以用 Non-Realtime，它把转写、文本和朗读分成单独的步骤，便于控制费用。
- 离开翻译官页面，或在 iPhone、iPad 上把 App 切到后台，App 会停用麦克风。离开满 3 分钟会结束会话。

## 数据去向

请求用你自己的 API key，从你的设备直接发给服务商。本项目没有自己的服务器。

| 数据 | 发给谁 |
|---|---|
| 你的语音（所有线路） | OpenAI |
| 实时会话的提示词和语言设置 | OpenAI |
| 需要朗读的文字 | OpenAI |
| Non-Realtime 线路的转写文字和提示词；陪练时还有本次会话之前的消息 | 你选择的文本服务商。它失败时，App 会尝试其他已填 key 的服务商 |
| WebRTC 连接时的网络地址 | Google 的公共 STUN 服务器（`stun.l.google.com`），用来建立连接。不会向它发送语音或文字 |

存在你设备上的内容：

- API key，在钥匙串里
- 翻译和练习记录，在本机数据库里
- 保存的音频，在 App 的缓存文件夹里，最多 200 MB，优先删除最久没用的
- 设置和自定义提示词
- 日志，在 App 的 `Documents/logs` 文件夹里。Debug 版（Xcode 默认运行的版本）会把对话文字写进日志。Release 版只写文字长度，但服务商返回的错误内容会完整写入

历史记录、音频缓存和日志都可以在 App 里删除。服务商怎样处理收到的数据，以它们自己的条款为准。

## AI 生成内容

译文、回复、反馈、评分和语音都由 AI 生成，可能出错，翻译官和陪练页面上也有一行提示。医疗、法律、安全等重要事项不要依赖它。请告诉和你交谈的人，翻译由 AI 完成。

如果你要分发这个 App 或提供给别人使用，请自行确认适用的规定。在欧盟，AI Act 对开源软件的豁免（第 2 条第 12 款）不包括第 50 条的透明度义务，例如告知用户正在和 AI 互动、标记合成内容。

## 已知限制

- 断线后不会自动重连。
- WebRTC 模式下不能保存或回放 AI 语音。需要回放请用 WebSocket。
- Realtime Translate 是单向翻译，也不能选择音色。
- iPhone 和 iPad 上，App 在后台时不会继续实时翻译。
- 发给 AI 模型的内置提示词跟随界面语言（中文或英文）。英文提示词用 `gpt-realtime-2.1-mini` 和 `gpt-6-luna` 测试过，其他模型还没有测试。Realtime 线路的提示词可以在「Prompt 管理器」里换成自己的。
- 影子跟读的评分是 AI 模型的估计，不是语音学测量。
- 模型名写在代码里。服务商停用某个模型后需要改代码。备用转写模型 `gpt-4o-mini-transcribe` [计划于 2027 年 2 月 26 日停用](https://developers.openai.com/api/docs/deprecations)。
- 仓库里没有自动化测试。

## 维护说明

这是个人项目，按现状提供。我不保证回复 issue 或持续更新。

## 许可证

[MIT](LICENSE)。第三方组件见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
