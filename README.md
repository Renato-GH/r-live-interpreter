# r-live-interpreter

English | [简体中文](README.zh-CN.md)

A live speech translation and speaking practice app for iPhone, iPad and Mac, built with SwiftUI and the OpenAI Realtime API. It is for people who want to talk across languages or practise speaking one, and who are comfortable building an app in Xcode and using their own API key.

The Xcode project, targets and app keep their original name, RealtimeInterpreter.

![Translation history on Mac and a conversation on iPhone](docs/images/screenshot.png)

## Features

**Interpreter**, with three routes:

| Route | Direction | How it works |
|---|---|---|
| Realtime | Two-way | Detects which of the two languages is spoken and translates into the other. Uses `gpt-realtime-2.1-mini` (default) or `gpt-realtime-2.1` |
| Realtime Translate | One-way | Always translates into the other person's language. Uses `gpt-realtime-translate` |
| Non-Realtime | Two-way | Records first, then transcribes, translates and reads the result aloud |

**Practice**, with three modes. If the Realtime Translate route is selected, practice uses the normal Realtime route instead.

- Free talk: open conversation in the language you are learning
- Roleplay: six scenarios (restaurant, train ticket, hotel, shopping, directions, coffee shop)
- Shadowing: the AI reads a sentence, you repeat it, and you get feedback and a score

**Also included**

- Eight languages: Chinese, English, Italian, Japanese, Korean, Spanish, French and German
- WebRTC (default, lower latency) or WebSocket (AI audio can be saved and replayed)
- Automatic speech detection or hold-to-talk
- Ten voices and adjustable speech speed
- Adjustable message text size on Mac
- Conversation and practice history
- Custom prompts
- Immersive split-screen translation view on iPhone and iPad

## Requirements

- iOS / iPadOS 26.2 or macOS 26.2, or later
- Xcode 26.3 or later. The project was last saved in the Xcode 26.3 format
- An OpenAI API key
- The interface is available in English and Simplified Chinese and follows your system language. Other languages fall back to English

## Build from source

1. Clone the repository and open `R_RealtimeInterpreter.xcodeproj`.
2. Wait for Xcode to download the WebRTC package. This project uses [stasel/WebRTC](https://github.com/stasel/WebRTC) 159.0.0. `Package.resolved` is not committed.
3. Create `Local.xcconfig` next to `Config.xcconfig` with your own team and bundle ID. Git ignores this file. The Mac app adds `Mac` to the bundle ID.

   ```
   DEVELOPMENT_TEAM = YOUR_TEAM_ID
   APP_BUNDLE_ID = com.yourname.R-RealtimeInterpreter
   ```

4. Choose the `R-RealtimeInterpreteriOS` or `R-RealtimeInterpreterMac` scheme and run it.

To check that both apps compile without signing:

```bash
./scripts/verify.sh
```

The script quits a running copy of the Mac app first, then builds for macOS and the iOS Simulator.

To build and install on a paired iPhone from the command line, after setting your team in `Local.xcconfig`:

```bash
IOS_DEVICE_UDID='<your device UDID>' ./scripts/deploy_ios.sh
```

With a free Apple Account, provisioning profiles expire after 7 days, and then you need to build and install again. You can have up to 3 apps on a device. See [Apple's membership comparison](https://developer.apple.com/support/compare-memberships).

## API keys and cost

Enter keys in the app under **Settings**. They are stored in the Keychain. The app also reads the environment variables `OPENAI_API_KEY`, `DEEPSEEK_API_KEY` and `INCEPTION_API_KEY` when no key is saved.

| Provider | Needed for | Get a key |
|---|---|---|
| OpenAI | Required. Live speech, transcription, reading aloud, and default text processing | [platform.openai.com/api-keys](https://platform.openai.com/api-keys) |
| DeepSeek | Optional. Text step of the Non-Realtime route (`deepseek-flash`) | [platform.deepseek.com/api_keys](https://platform.deepseek.com/api_keys) |
| Inception | Optional. Text step of the Non-Realtime route (`mercury-3`) | [platform.inceptionlabs.ai](https://platform.inceptionlabs.ai/dashboard/api-keys) |

Inception shut down its Mercury API after December 28, 2026, so the Inception option no longer works.

**The providers charge you for usage.** Set a spending limit with them before you start. Check [OpenAI's prices](https://developers.openai.com/api/docs/pricing) and [Realtime cost guide](https://developers.openai.com/api/docs/guides/realtime-costs). Some things that affect cost:

- Realtime conversations are billed by token. Each turn sends the earlier conversation again, so long sessions cost more. Start a new session when you change topic.
- Realtime Translate and its live transcript are billed by audio duration. While the microphone is on, the app keeps sending audio, including silence. Turn the microphone off when nobody is speaking, and end the session when you finish.
- `gpt-realtime-2.1` costs more than the default `gpt-realtime-2.1-mini`.
- For speech that does not need a live reply, Non-Realtime uses separate transcription, text and speech steps, which you can use to keep costs down.
- If you leave the interpreter page, or put the app in the background on iPhone or iPad, the app stops the microphone. If you stay away for 3 minutes, it ends the session.

## Where your data goes

Requests go directly from your device to the providers with your own API key. This project has no server of its own.

| Data | Sent to |
|---|---|
| Your speech, in all routes | OpenAI |
| Prompts and language settings for live sessions | OpenAI |
| Text to be read aloud | OpenAI |
| Transcripts and prompts in the Non-Realtime route, plus the earlier messages of the session in practice modes | The text provider you choose. If it fails, the app tries the other providers for which you have a key |
| Network address, when WebRTC connects | Google's public STUN servers (`stun.l.google.com`), used to set up the connection. No audio or text is sent to them |

Stored on your device:

- API keys, in the Keychain
- Conversation and practice history, in a local database
- Saved audio, in the app's cache folder, up to 200 MB. The least recently used files are removed first
- Settings and custom prompts
- Logs, in the app's `Documents/logs` folder. Debug builds, which Xcode runs by default, write conversation text to the logs. Release builds write only its length, although error responses from a provider are logged in full

You can delete history, cached audio and logs in the app. How providers handle what they receive is set by their own terms.

## AI-generated content

Translations, replies, feedback, scores and voices are generated by AI and can be wrong. The interpreter and practice screens show a short notice that says so. Do not rely on them for medical, legal, safety or other important matters. Tell the people you are talking to that an AI is translating.

If you distribute this app or offer it to others, check the rules that apply to you. In the EU, the AI Act's exemption for open source software (Article 2(12)) does not cover the transparency duties in Article 50, such as telling people they are interacting with an AI and marking synthetic content.

## Known limitations

- The app does not reconnect automatically after a dropped connection.
- In WebRTC mode, AI audio cannot be saved or replayed. Use WebSocket if you want replay.
- Realtime Translate is one-way, and you cannot choose its voice.
- Live translation does not continue in the background on iPhone and iPad.
- The built-in prompts sent to the AI models follow the interface language (Chinese or English). The English prompts have been tested with `gpt-realtime-2.1-mini` and `gpt-6-luna`, but not with the other models yet. For the Realtime route, you can replace them in the Prompt Manager.
- The shadowing score is an estimate by the AI model, not a phonetic measurement.
- Model names are written in the code. If a provider retires a model, the code must be updated. The transcription fallback `gpt-4o-mini-transcribe` is [scheduled to shut down on 26 February 2027](https://developers.openai.com/api/docs/deprecations).
- There are no automated tests in this repository.

## Maintenance

This is a personal project, shared as is. I may not reply to issues or keep it updated.

## License

[MIT](LICENSE). Third-party components are listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
