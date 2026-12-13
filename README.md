<p align="center">
  <img src="Docs/images/hero.png" alt="FlowType, voice dictation that runs on your Mac" width="100%">
</p>

# FlowType

[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-black?logo=apple)](#requirements)
[![Swift](https://img.shields.io/badge/Swift-SwiftUI-orange?logo=swift)](https://developer.apple.com/swift/)
[![Apple Silicon](https://img.shields.io/badge/Apple%20Silicon-on--device-blue)](#privacy)
[![License: MIT with exceptions](https://img.shields.io/badge/License-MIT%20with%20exceptions-green.svg)](#license)

FlowType is a free, open-source menu bar app that lets you dictate into any app on your Mac. Hold `Fn`, speak, let go, and the text is pasted wherever your cursor is.

See it at work, with sound, on [olchu.github.io/flowType](https://olchu.github.io/flowType/), or [download the app](https://github.com/olchu/flowType/releases/latest/download/FlowType.dmg).

Recognition runs on your Mac, with Whisper, NVIDIA Parakeet or Sber GigaAM. Your audio stays in memory and is never written to disk, and the app needs the network only once, to download the models. If you want a stronger model to clean up the text, you can connect your own, in the cloud or on your Mac.

## How it works

<p align="center">
  <img src="Docs/images/how-it-works.png" alt="Hold Fn, speak, release, and the text is pasted" width="100%">
</p>

1. Hold `Fn` in any app. A short cue plays and the indicator appears above the Dock.
2. Speak. The indicator follows your voice, and the words you've said so far appear next to it.
3. Release `Fn`. FlowType trims the silence, decodes the remaining tail and cleans up the text.
4. The text is pasted into the field that had focus, and your clipboard gets its previous contents back.

If you press `Fn` and say nothing, nothing is pasted: the speech detector drops empty recordings.

To cancel, press `Esc` while recording or while the text is being processed. Nothing is pasted, and the `Esc` doesn't reach the app you're typing in.

To send what you say, press `Return` while recording or while the text is being processed. The recording stops, the text is pasted, and FlowType presses `Return` once the app has taken it, so a chat message or a prompt goes off straight away. Like `Esc`, that `Return` doesn't reach the app. `Return` with `⇧`, `⌥`, `⌘` or `⌃` goes to the app as usual, so `⇧Return` still starts a new line, and the AI key doesn't take `Return` while its answer comes. You can turn this off in *Settings → General*.

For a long dictation, double-press `Fn` and let go: the recording goes on without holding the key, until you press it once more. `Esc` cancels it as usual. A recording you forgot about finishes by itself after 10 minutes and its text is pasted; you can change the limit in *Settings → General*.

If `Fn` doesn't suit you, *Settings → General* offers the right `⌥`, `⌘` or `⌃` instead. Pressing another key or a mouse button along with one of them counts as a shortcut, so right `⌘` + `C` still copies: a recording you're holding is dropped, and a hands-free one just goes on.

If the text went nowhere, say because the cursor wasn't in a text field, put the cursor where it belongs and press `⌃⌥V`. FlowType pastes the last dictation again, whatever is on the clipboard by then. After a restart that's the last one in the history, if you keep it.

While you dictate, point at the indicator and small bubbles fan out around it. Point at one and let go of the key, and FlowType does what it says instead of pasting what you just said: *Paste last* pastes the last dictation again, *Take back last*, offered right after a dictation, removes it as “отмени” does, *History* opens the history, and a bubble for each other model you have downloaded, *Redo with GigaAM* for one, recognises the last dictation again with that model and puts the new text in place of the old. The last dictation's audio is kept in memory for that, never on disk, until the next one replaces it, so those bubbles show from the second dictation after FlowType starts. Move the pointer well away and the bubbles fold back; the dictation goes on as usual.

To take back what you just dictated, hold `Fn` and say “отмени”, “удали последнее” or “undo that”. It works right after the dictation, in the same field, while the cursor is still after it.

Each dictation fits into the text around the cursor. After a word or a comma it goes on with a small letter and a space, at the start of a line or a sentence it takes a capital, and with text after the cursor it leaves out its full stop. Names keep their capital. FlowType reads the text around the cursor through Accessibility; where an app doesn't tell it, as many Electron apps don't, a dictation right after the last one goes on from it.

## Features

### Speech recognition

| Profile | Model | When to use |
|---|---|---|
| Fast | Whisper Tiny | Quick start, lower accuracy |
| Balanced *(default)* | Whisper Large v3 Turbo, 632 MB | Good accuracy at a small size |
| Accurate | Whisper Large v3, 947 MB | Best Whisper accuracy, slower start |
| Parakeet | NVIDIA Parakeet TDT Ultra, 630 MB | Fastest; accurate on Russian, English and 23 more European languages |
| GigaAM | Sber GigaAM v3 (end-to-end CTC), 420 MB | Most accurate on Russian, writes punctuation and numbers itself; Russian only |

The language can be set to auto-detect, Russian or English.

Whisper recognises speech while you're still recording, so there's very little left to wait for once you release `Fn`. You choose how the final text is produced:

- *Stream + tail* keeps the confirmed streaming text and re-decodes only the tail.
- *Full recording* transcribes the whole recording after you release the key. It's the baseline the other modes are compared against.
- *Stream only* uses the streaming text as is. It's the fastest mode, but the last words are less reliable.

Parakeet and GigaAM run on the Neural Engine and decode the whole recording in a fraction of a second. GigaAM takes 25 seconds at a time, so longer dictations are split at the quietest moments.

While you speak, the last words show on a line next to the indicator. Whisper's come from its stream. Parakeet and GigaAM don't stream, so the phrase you're saying is decoded again and again, each pass after the one before and after a pause as long as the pass took, so the model works at most half the time. Parakeet takes about 50 ms on an M5 and updates the line several times a second; GigaAM, which always decodes a 25-second window, and slower Macs update it less often. A pause keeps its words and the next phrase is decoded on its own, and a phrase longer than 8 seconds is decoded from its end, so the load stays the same however long you talk; nothing is decoded while you're silent. The line widens smoothly as the words come and doesn't narrow in pauses; once full, it holds the last whole words that fit, and the oldest leaves before it could be cut off while the rest slide left into its room. With the Aurora there's no capsule: the words hang in the air over a soft shadow, each new word gathers out of a puff of smoke into its place, the oldest word slides on left past the line's start and dissolves in the palette's colours, and at the end the whole line goes the way the bubble does, drawn by a small shader that runs only while they move. The pasted text still comes from the full recording, so it can differ a little from the line. You can turn the line off under Indicator.

Silero VAD checks whether a recording contains speech and trims the silence. Without that check, Whisper tends to hallucinate subtitle lines like "To be continued..." on silent audio.

The model is warmed up in advance and stays in memory, with loading progress shown in the menu and in Settings.

### Text cleanup

The default mode, *Local rules*, is a set of fast built-in rules that remove repeated fragments and typical Whisper artefacts. *Off* leaves only basic cleanup.

*Settings → Text Rules* holds rules applied after recognition in every mode, each with its own switch. *Remove filler words* takes out words from an editable list (“ну”, “типа”, “как бы”, “короче”, “like”, “you know”, “I mean” and others). A word goes only where it stands apart, at the start of a phrase or between commas, so “Ну, короче, давай” becomes “Давай” while “что-то типа этого” stays. Hesitation sounds like “э”, “ммм”, “uh” and “um” always go.

*Write numbers as digits* works in Russian and English. Russian numbers turn into digits in any case: “двадцати пяти” becomes 25, “двадцать первый” becomes 21-й, “двадцать пять процентов” becomes 25%, “пять тысяч рублей” becomes 5000 ₽ and “в девять тридцать” becomes в 9:30. Dates and years are written as in edited text, “25 октября” and “в 2026 году”. In English, “twenty-five” becomes 25, “twenty-first” becomes 21st, “five dollars” becomes $5, “at nine thirty” becomes at 9:30 and “nineteen ninety” becomes 1990. Numbers under ten stay words unless you switch that off, so “у меня два кота” and “two cats” are left alone.

*Write spoken punctuation* turns “точка”, “запятая”, “точка с запятой”, “двоеточие”, “многоточие”, “тире”, “вопросительный знак” or “знак вопроса”, “восклицательный знак”, “открыть кавычки”, “закрыть кавычки”, “открыть скобку”, “закрыть скобку”, “новая строка” and “новый абзац”, or “period”, “comma”, “semicolon”, “colon”, “ellipsis”, “dash”, “question mark”, “exclamation mark”, “open quote”, “close quote”, “open bracket”, “close bracket”, “new line” and “new paragraph”, into marks and line breaks. Commands that are also everyday words, like “точка”, “запятая” or “новая строка”, work only where a phrase ends: before a short pause, another command or the end of the dictation. So “Привет, запятая, как дела, вопросительный знак” becomes “Привет, как дела?” while “точка зрения” stays. Names that mean nothing but a mark, like “тире” or “открыть скобку”, work anywhere: “он сказал открыть кавычки привет закрыть кавычки” becomes “он сказал «привет»”.

*End without a full stop* leaves out the full stop at the end of a dictation, which suits chats and continuing a sentence. Say “точка” or “period” when you want one.

The *Dictionary* holds words and names the recogniser gets wrong, written your way: “флоу тайп” becomes “Flow Type”. Case and “ё” don't matter, and the punctuation around the phrase stays.

The dictionary also learns from your corrections. If you fix a misheard word or two right after a dictation, “клод” into “Claude” or “гитхаб” into “GitHub”, the pair goes into the dictionary, marked *Learned*, and a short note says so where the indicator appears. FlowType reads the field through Accessibility for up to two minutes after the paste and takes your edit once you're done with it: when you send or leave the field, dictate again, or stop typing for a few seconds. Only words that sound alike are learned, so changing “в среду” into “в четверг”, or one correctly spelled word into another, teaches it nothing, while writing a name in Latin letters, “курсор” into “Cursor”, does. You can turn this off under *Text Rules*.

*Settings → Snippets* holds text that a short phrase stands for: say “моя почта” on its own, and your address is pasted exactly as written. A snippet can have several phrases (“моя почта”, “мой имейл”) and can also work inside a longer phrase. Snippets are kept in the Keychain.

*Local LLM* applies the same rules and then runs a small language model on your Mac, built on [MLX](https://github.com/ml-explore/mlx-swift-lm), to fix punctuation and obvious recognition errors. If its edit adds or drops more than a stray word, FlowType throws it out and keeps the rule-based text.

| Model | Size | Notes |
|---|---|---|
| Qwen2.5 1.5B | 0.9 GB | Fastest, best for short phrases |
| Qwen3.5 2B | 1.7 GB | Noticeably better with Russian |
| Qwen3 4B | 2.3 GB | Most careful edits, about twice as slow |
| Gemma 4 E2B | 3.6 GB | Strong multilingual model from Google |

*External LLM* applies the same rules and then sends the text to a model you connect. Besides punctuation and misheard words, it takes out what a small model can't be trusted with: false starts and slips you corrected, so “давай в среду, нет, в четверг” becomes “Давай в четверг”. Its edits go through the same check, which lets it drop more words than the local model, and an edit that rewrites the dictation is thrown out. If the model doesn't answer within 8 seconds, or 30 for a server on your Mac, which may have to load the model first, the rule-based text is pasted. `Esc` cancels the request along with the dictation.

| Provider | Default model | Runs |
|---|---|---|
| OpenAI | `gpt-5.4-mini` | Cloud |
| Anthropic | `claude-haiku-5-5` | Cloud |
| Google Gemini | `gemini-3.1-flash-lite` | Cloud |
| Groq | `openai/gpt-oss-20b` | Cloud |
| OpenRouter | `google/gemini-3.1-flash-lite` | Cloud |
| Ollama, LM Studio | any model you have | On your Mac |
| Custom | any model | Any server with the OpenAI chat completions API |

The API key is kept in the Keychain, separately for each provider. *Check* lists the server's models and cleans up a test phrase, so you see that the connection works and how fast it answers. You can add your own instructions to the built-in prompt, such as “Keep English terms in Latin script”. The words from your dictionary go into the prompt too, so the model keeps their spelling.

With a cloud provider, the text of every dictation goes to that provider, and its privacy terms apply. The audio and your snippets never leave your Mac.

### Asking the AI

A second key, chosen under General as *Hold to ask AI*, turns what you say into a request to a model instead of text to paste. Your ordinary dictation key stays as it is, and the AI key works the same way: hold it while you speak, or double-press it for hands-free.

- With text selected, say what to do with it: “make it shorter”, “сделай вежливее”, “translate into English”, “turn this into a list”. The answer replaces the selection, so `⌘Z` in the app brings the original back.
- With nothing selected, say what to write: “вежливо откажись от встречи в четверг”, “a short thank-you note to the team”. The answer is pasted at the cursor, and up to 1,500 characters before the cursor go along with the request, so a reply fits the conversation.

It uses the External LLM from the settings when one is connected, whatever the cleanup mode, and otherwise the local model chosen for cleanup; the settings row says which one it is now. A local model that isn't loaded yet starts loading on the first request, downloading the first time, and that request asks you to try again in a minute; *Load* under Transcription does it ahead of time. The answer can take up to a minute, or two from a server on your Mac. The whitespace around the selection is kept, so a rewritten paragraph keeps its line break. Apps that don't tell their selection through Accessibility, as many Electron apps don't, get a ⌘C instead, and your clipboard is put back right after, even if the app copies late. In editors that copy the whole line when nothing is selected and don't tell their selection either, that line counts as the selection. `Esc` cancels the request. Saying «отмени» doesn't take back a rewrite, since it couldn't bring the selection back; `⌘Z` in the app does.

With a cloud provider, the request, the selected text and the text before the cursor go to it.

### Pasting

FlowType puts the text on the clipboard, pastes it with `⌘V` into the app where you started dictating, then restores your previous clipboard (you can turn that off). The clipboard is restored once that app has actually read the text, not after a fixed delay, so a slow app never gets your old clipboard pasted instead. If you copy something in the meantime, your copy is kept. The transcript is marked as transient, so clipboard managers like Maccy, Paste and Raycast don't save it to their history. If `⌘V` fails, the text is inserted through the Accessibility API, and if that fails too, it stays on the clipboard.

Parallels Desktop gets its own handling, because it syncs the clipboard with the guest OS asynchronously. With auto-paste off, the text is only copied.

### Recording indicator

<p align="center">
  <img src="Docs/images/indicators.webp" alt="Waves, Dots, Particles and Aurora playing a dictation, and the Bars pill" width="100%">
</p>

Aurora, the default, is a glass bubble with coloured smoke turning inside it: orange, violet and blue, each winding round its own axis and lit from the upper left. Your voice lights the smoke up, brighter, hotter and a little thicker the louder you speak, stirs it faster and swells the bubble, which pulses and wobbles like jelly while you talk. While the text is processed it thinks: it shrinks, breathes evenly and whirls in its palette's thinking colours. There are four palettes: Nebula, Ocean, Ember and Borealis. It appears out of smoke gathering into a small clot that swells into the bubble, and at the end the bubble bursts and the smoke tears apart and dissolves, differently every time. It's drawn by a small Metal renderer, which keeps its memory use to a few megabytes.

Waves is a set of glowing waves that open out of an orb and react to your voice. While the text is being processed, a pulse of light travels along them, and they flash when it's pasted. They come in five colours: blue, red, yellow, green and violet. The waves are drawn with Core Animation instead of SwiftUI's Metal renderer, which keeps their GPU memory use close to zero.

Bars is a compact pill with level bars. It shows a pulsing ellipsis while transcribing and a checkmark after pasting.

Dots is a field of glowing dots in columns, mirrored around a centre row like a spectrum. The columns bounce with your voice and turn white towards the middle, a bump of light sweeps across them while the text is processed, and they flash and fold in when it's pasted. It uses the same five colours as Waves.

Particles is a field of glowing dots seen in perspective, swelling slowly like a small landscape, with a mountain for each frequency band of your voice: the lows on the left, the highs on the right, so a vowel and an "s" raise different peaks. Its colour runs from violet and pink through blue and cyan to nearly white, the peaks turn pale, and fine dust drifts over it. Like the waves, it gathers out of the middle and folds back into it. It's drawn with Metal too, and the spectrum comes from an FFT of the microphone in Accelerate.

Every style appears almost instantly and collapses right after the paste. Microphone sensitivity is adjustable, and at low values the indicator ignores background noise.

### Sounds

Short cues play when recording starts and stops and when the text is pasted, so you know where you are without glancing at the indicator. You can adjust the volume or turn sounds off, and preview each cue with its play button.

The indicator doesn't mistake the start cue for your voice. With sounds off, the waves react to speech straight away.

While you dictate, music, videos and calls get quieter, so they don't play over your voice, and they come back when you stop. They start fading halfway through the start cue, so its first half is heard at full volume, and they're down by the time it ends. If you change the volume yourself during a dictation, yours stays. *Settings → Sounds* lets you lower the sound (the default), mute it or leave it alone. FlowType changes the volume of your output device instead of pausing players: macOS doesn't tell other apps what is playing, and a Play/Pause press sent while nothing plays would start the music.

With the System Audio permission, the volume is left alone when nothing plays. FlowType then listens to the other apps while you dictate, from the moment you press the key, and keeps only how loud they are; nothing is recorded. A pause between tracks doesn't fool it: the sound is lowered as soon as something plays. An output that isn't running at all isn't woken up to check. Without the permission, and on macOS before 14.2, which can't listen, the sound is lowered on every dictation. FlowType asks for the permission once, after your first dictation, and *Settings → Permissions* has it too.

### History

FlowType keeps the last 100 dictations from the past week. *History…* in the menu, or `⌃⌥H` from any app, opens them with a search field, and `⌃⌥H` again closes them; a click pastes one into the app in front. The history is stored on disk encrypted with AES-GCM, with the key in the Keychain, and can be cleared or switched off in *Settings → General*. Audio is never saved.

### Menu and settings

<p align="center">
  <img src="Docs/images/settings.png" alt="The Settings window with the Models and Indicator panes" width="100%">
</p>

The menu shows the current status and model loading progress, switches the indicator style and opens the history. Settings live in one window with a sidebar, the way System Settings does it:

- General: hotkey and double press for hands-free, the AI key, microphone, auto-paste, `Return` to send and clipboard restore, history, open at login, reset settings. The microphone follows the system's unless you choose one; a chosen one that isn't connected gives way to the system's until it's back.
- Permissions: microphone, Accessibility and, optionally, System Audio. Changes you make in System Settings are picked up automatically.
- Models: profile choice, model download and deletion, loading progress of the active model.
- Transcription: language, streaming mode and text cleanup, including the provider, key and model of an external LLM.
- Text Rules: fitting the text around the cursor, the full stop at the end, filler words, numbers as digits, spoken punctuation, the dictionary and the undo command.
- Snippets: phrases that stand for longer text, such as your email or address.
- Indicator: style (Aurora, Bars, Waves, Dots or Particles), colour or palette, the words while speaking, position and sensitivity, with a live preview. *Choose…* under Position shows the indicator so you can drag it anywhere on any screen; it appears there from then on.
- Sounds: on/off, volume, cue previews, and what happens to other sound while you dictate.

On first launch, an onboarding window offers to download the selected model.

## Under the hood

<p align="center">
  <img src="Docs/images/pipeline.png" alt="Record, detect speech, transcribe, clean up, paste" width="100%">
</p>

| Stage | Technology |
|---|---|
| Global hotkey | `CGEvent` tap (listen-only) |
| Recording | `AVAudioEngine`, mono PCM in memory, resampled to 16 kHz |
| Speech detection | Silero VAD via [FluidAudio](https://github.com/FluidInference/FluidAudio) |
| Recognition | [WhisperKit](https://github.com/argmaxinc/argmax-oss-swift) (Core ML), NVIDIA Parakeet TDT via FluidAudio, Sber GigaAM v3 on Core ML |
| Cleanup | Custom rules, LLM via [MLX Swift LM](https://github.com/ml-explore/mlx-swift-lm), or an external one through the OpenAI chat completions or Anthropic Messages API |
| Pasting | `NSPasteboard`, `CGEvent` for `⌘V`, Accessibility API |
| UI | SwiftUI `MenuBarExtra`, `NSPanel` for the indicator, Core Animation |

```text
FlowType/
  App/        AppState, indicator and onboarding controllers
  Models/     settings, profiles, models, statuses
  Services/   hotkey, recording, VAD, transcription, cleanup, pasting, permissions
  UI/         menu, settings, onboarding, indicators
  Utils/      clipboard and text helpers
  Sounds/     feedback sounds
```

## Requirements

- macOS 14.0 or later
- Apple Silicon Mac (recommended)
- Xcode 16 or later to build
- Microphone permission for recording, and Accessibility for the global hotkey and pasting

## Build and run

```bash
git clone git@github.com:olchu/flowType.git
cd flowType
open FlowType.xcodeproj
```

Xcode resolves the Swift packages automatically. Run the `FlowType` scheme, then on first launch:

1. Grant Microphone and Accessibility access (*Settings → Permissions*).
2. Download a model in the onboarding window or in *Settings → Models*.
3. Put the cursor in any text field, hold `Fn` and speak.

> If `Fn` opens the emoji picker or switches the input source, set "Press 🌐 key to" to *Do Nothing* in *System Settings → Keyboard*.

### Building a DMG

```bash
scripts/build_dmg.sh
```

The script builds Release and puts the image at `dist/Flow Type-<version>.dmg`.

> The build is signed with an Apple Development certificate and isn't notarized, so Gatekeeper blocks it the first time it's opened on another Mac. Open the app with right-click → *Open*, or click *Open Anyway* in *System Settings → Privacy & Security*.

### Debugging text cleanup

You can run LLM cleanup from the command line without recording anything:

```bash
# warm up (and download if needed) the cleanup model
"Flow Type.app/Contents/MacOS/Flow Type" --prewarm-cleanup-model --cleanup-model "Qwen3 4B"

# clean up a string and print the result, the decision and the timing
"Flow Type.app/Contents/MacOS/Flow Type" --cleanup-transcript "so um I wanted to to say that" --cleanup-model "Qwen3.5 2B"

# the same through the external LLM from the settings
"Flow Type.app/Contents/MacOS/Flow Type" --cleanup-transcript "давай в среду нет в четверг" --cleanup-mode "External LLM"

# answer a request as the AI key would, about a selection or without one
"Flow Type.app/Contents/MacOS/Flow Type" --ask-ai "сделай вежливее" --ai-selection "пришли отчёт до вечера"
```

### Updating the README images and the website

The indicator animation, the settings picture and the website's clips are made by scripts, so they can be redone after a change to the look:

```bash
# records Waves, Dots, Particles and Aurora off screen and builds Docs/images/indicators.webp
scripts/record_indicators.sh

# screenshots two settings panes of the installed app and builds Docs/images/settings.png
scripts/capture_settings.sh

# builds the website's clips in site/media from the promo recordings
python3 -I scripts/site_media.py
```

`record_indicators.sh` uses `--record-indicator`, which plays a made-up voice through one dictation at fixed steps of time and writes every frame as a PNG; see `FlowType/App/IndicatorRecorder.swift`. Both scripts need Pillow, and the first one also needs `img2webp` from `brew install webp`. `site_media.py` needs ffmpeg and the indicators recorded for the promo films in `promo/build/indicators`.

The website is plain HTML, CSS and JavaScript in `site/`, with no build step: `python3 -m http.server -d site` serves it locally, and every push to `main` that changes it publishes it to GitHub Pages.

### Tuning the waves look

The Wave Tuner is a hidden editor for design work. Open *Settings → Indicator* and press `⌥` three times quickly, and a *Fine-tune…* button appears. In the editor you can switch each layer on or off (halo, glow, lines, orb, additive blending) and adjust its parameters while you watch the result on white, light gray and dark backgrounds. Your values are saved and applied to the real indicator. The defaults live in `FlowType/UI/WaveAppearance.swift`.

## Privacy

Audio is processed in memory and never saved. Recognition and cleanup run locally, with no cloud APIs. The network is used only to download models from Hugging Face, unless you connect a cloud model for text cleanup: then the text of each dictation, never the audio, goes to the provider you chose. A request made with the AI key sends that provider the request, the selected text and some of the text before the cursor.

## Acknowledgements

FlowType is built on these open-source projects:

- [WhisperKit](https://github.com/argmaxinc/argmax-oss-swift) by Argmax (MIT)
- [FluidAudio](https://github.com/FluidInference/FluidAudio) by FluidInference, for Parakeet and Silero VAD on Core ML (Apache 2.0)
- [MLX Swift](https://github.com/ml-explore/mlx-swift) and [MLX Swift LM](https://github.com/ml-explore/mlx-swift-lm) by Apple (MIT)
- [swift-transformers](https://github.com/huggingface/swift-transformers) and [swift-huggingface](https://github.com/huggingface/swift-huggingface) by Hugging Face (Apache 2.0)

Speech and language models aren't bundled with the app. They're downloaded from Hugging Face on demand and are covered by their own licenses: OpenAI Whisper, NVIDIA Parakeet, Sber GigaAM (MIT, [Core ML conversion](https://huggingface.co/inhum/gigaam-v3-coreml) by Ivan Ushakov), Silero VAD, Qwen and Gemma.

## License

FlowType is free. Its source code is released under the [MIT License](LICENSE), with the exceptions below.

The design of the recording indicators is not covered by the MIT License, and all rights to it are reserved. That means the look and motion of the Waves, Dots, Aurora, Particles and Bars styles, with their colours and palettes, and the files that draw them, listed in [LICENSE](LICENSE). You may build and run FlowType from this repository for your own use, but you may not copy the indicators or reuse them in another app or product without written permission.

The FlowType name, the app icon, the menu bar icon and the images in `Docs/images` are not covered by the MIT License either, and all rights to them are reserved. If you publish a fork or a derived app, give it a different name and icon, and remove the indicators or replace them with your own.
