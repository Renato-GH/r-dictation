# R-Dictation

English | [简体中文](README.zh-CN.md)

A macOS dictation app that sends your speech to the transcription provider you choose, using your own API key. It types into its own editor or into whichever app you are working in, and it can also transcribe audio files.

It is for Mac users who already have, or are willing to get, an API key from one of the supported providers and are comfortable building an app in Xcode. There is no prebuilt download.

> The Xcode project, scheme and built app are named `R_ASR-Dictation`.

<p>
  <img src="docs/images/main.png" alt="Main window" width="49%">
  <img src="docs/images/dashboard.png" alt="Dashboard with word counts and an activity heatmap" width="49%">
</p>

## Features

**Dictation**

- Live streaming (text appears as you speak) or whole-segment mode (text appears after each segment)
- Output to the built-in editor, or paste at the cursor in another app
- Global modifier-key control: double-tap to start, single tap to stop, or hold to talk. The default key is Option; Control, Command and Shift are also available, left, right or either side
- Cuts segments at pauses where possible, and does not upload fully silent segments
- Hotword lists of up to 100 words each, to help with names and terms

**Output styles**

- *Verbatim*: the transcript as returned
- *Polished*: cleaned-up text with a general, developer-instruction or notes preset. The general preset can use the built-in clean-up modes of Google and Microsoft; everything else goes through the text model you selected
- When a text model did the polishing, the verbatim version is kept and can be restored or copied
- In the built-in editor, polished text goes where the cursor was when you started, even if you click elsewhere while dictating; verbatim text follows the cursor

**Audio files**

- Choose or drag in one or more files: M4A, MP3, WAV, AAC, FLAC, OGG, Opus, AIFF, CAF, MP4, MPEG, MPGA, WebM
- Files are uploaded as they are, converted, or split at pauses, depending on the selected provider's limits

**Text and history**

- Proofread or rewrite the text, with the changes highlighted before you accept them
- Menu bar controls, recent history and quick stats
- Dashboard with word counts, words per minute, estimated time saved and an activity heatmap

## Providers

Speech and text models are selected separately, so you can combine two providers.

| Provider | Speech model | Text model | Key name |
|---|---|---|---|
| StepFun (default) | `stepaudio-2.5-asr` | `step-5`, `step-3.7-flash` | `STEPFUN_API_KEY` |
| Z.AI | `glm-asr-2512` | `glm-5.3-flash` | `ZAI_API_KEY` |
| Microsoft | `MAI-Transcribe-2.5` | – | `AZURE_FOUNDRY_API_KEY` |
| Google | `gemini-transcribe-1` | `gemini-helium` | `GEMINI_API_KEY` |
| OpenAI | `gpt-transcribe` | `gpt-6-luna` | `OPENAI_API_KEY` |
| DeepSeek | – | `deepseek-flash` | `DEEPSEEK_API_KEY` |
| Inception | – | `mercury-3` | `INCEPTION_API_KEY` |

Inception shut down its Mercury API after December 28, 2026, so the Inception option no longer works.

You can also enter another text model ID by hand and pick which provider it belongs to.

Provider documentation: [StepFun](https://platform.stepfun.ai/docs/en/api-reference/audio/asr-sse) · [Z.AI](https://docs.z.ai/guides/audio/glm-asr-2512) · [Microsoft](https://learn.microsoft.com/en-us/azure/ai-services/speech-service/mai-transcribe) · [Google](https://aistudio.google.com/docs/models/gemini-transcribe-1) · [OpenAI](https://developers.openai.com/api/docs/guides/speech-to-text) · [DeepSeek](https://api-docs.deepseek.com/api/create-chat-completion) · [Inception](https://docs.inceptionlabs.ai/get-started/models)

## Requirements

- macOS 27.0 or later
- Xcode 27 or later (the project targets the macOS 27 SDK and uses Swift 6 language mode)
- An API key for at least one speech provider, and an internet connection
- The interface is available in English and Simplified Chinese and follows your system language. Other languages fall back to English
- The prompts sent to text models, and the recognition language sent to StepFun, follow the interface language. To dictate in Chinese with StepFun on an English system, set this app's language to Simplified Chinese in **System Settings → General → Language & Region**. The English prompts have been tested with StepFun (`step-5` and `stepaudio-2.5-asr`), but not with the other providers yet

## Build from source

1. Clone this repository and open `R_ASR-Dictation.xcodeproj` in Xcode.
2. Create `Local.xcconfig` next to `Config.xcconfig` with your own team and bundle ID. Git ignores this file.

   ```
   DEVELOPMENT_TEAM = YOUR_TEAM_ID
   APP_BUNDLE_ID = com.yourname.R-ASR-Dictation
   ```

3. Choose the `R_ASR-Dictation` scheme and **My Mac**, then run.

A free Apple Account is enough to run the app on your own Mac: Xcode creates a "Personal Team" for it. Apple limits free accounts, for example [provisioning profiles expire after 7 days](https://developer.apple.com/support/compare-memberships), and they cannot be used to distribute the app.

To build from the command line without a team, sign the app to run locally:

```bash
xcodebuild -project R_ASR-Dictation.xcodeproj -scheme R_ASR-Dictation \
  -destination 'platform=macOS' CODE_SIGN_IDENTITY=- build
```

macOS ties permissions to the app's signature. If permissions stop working after a rebuild, remove the app from the list in System Settings and add it again.

### Permissions

Both are under **System Settings → Privacy & Security**. The app's settings window has shortcuts to them.

- **Microphone**: required for dictation
- **Device Control and Data Access** (called Accessibility in earlier macOS versions): required for the global key and for pasting into other apps

## API keys and cost

Enter keys in the app under **Settings → Account → API Keys**. They are stored in your macOS Keychain. An environment variable with the key name from the table above also works; the Keychain takes priority.

- **Every provider sets its own prices, and you pay them directly.** Dictation, file transcription, polishing, proofreading and rewriting all make API requests. After network errors, rate limiting or server errors, a segment can be attempted automatically up to 30 times
- **StepFun** requests go to the Step Plan endpoint, which needs a [Step Plan subscription](https://platform.stepfun.ai/docs/en/step-plan/overview). StepFun is the default for both models, so choose other models first if you do not have a plan
- **Microsoft** uses the Sweden Central endpoint by default. To use your own Azure Speech resource, enter its HTTPS root address on the same page, or set `AZURE_FOUNDRY_ENDPOINT` or `AZURE_FOUNDRY_REGION`

## Where your data goes

Requests go straight from your Mac to the providers you selected, with your own API key. The project has no server of its own, and the app contains no analytics.

**Sent to the speech provider:** the recorded audio or the audio file, and your hotwords if they are enabled. When dictating with StepFun, Z.AI or OpenAI, the end of the text already in the editor is also sent as context (up to 600 characters in live mode, 2,000 in whole-segment mode).

**Sent to the text provider:** the text you proofread, rewrite or polish, any instruction you type, and your hotwords if they are enabled.

**Google files over 15 MB** are uploaded through Google's Files API. The app asks Google to delete the file afterwards; if that request fails, Google [deletes it after 48 hours](https://aistudio.google.com/docs/files).

How a provider stores or uses your data is up to its own terms.

**Stored on your Mac:**

- Transcription history (up to 2,000 entries, as plain JSON) and hotwords, in the app's sandbox container
- API keys, in the Keychain
- Temporary audio segments, which are deleted after processing, and a small technical recorder log without transcript text

Pasting into another app uses the clipboard and replaces what was on it.

## AI-generated content

Transcripts and polished, proofread or rewritten text are produced by AI models and can be wrong. Check them before you rely on them. The main window and the proofread/rewrite result window each show a short reminder.

If you distribute or deploy this app in the EU: the AI Act's exemption for free and open-source software ([Article 2(12)](https://artificialintelligenceact.eu/article/2/)) does not cover the transparency obligations in [Article 50](https://artificialintelligenceact.eu/article/50/), such as telling people they are interacting with AI and marking generated content.

## Known limitations

- No offline or on-device recognition
- When pasting into another app, text is added segment by segment and is not revised afterwards
- When Google or Microsoft does the clean-up itself, only the cleaned text is returned, so there is no verbatim version to restore
- Model names are built into the app and need a code change when a provider retires a speech model
- There is no automated test suite

## Development

- `scripts/generate-sounds.py` regenerates the start and stop sounds
- `scripts/sync-version.sh` updates the version number in the Xcode project
- Version history: [docs/CHANGELOG.md](docs/CHANGELOG.md) (in Chinese)

## Maintenance

This is a personal project, provided as is. Issues may not get a reply, and continued updates are not guaranteed.

## License

[MIT](LICENSE) © 2026 Renato. The app has no third-party code dependencies; see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

This project is not affiliated with or endorsed by any of the providers above. Product names belong to their owners.
