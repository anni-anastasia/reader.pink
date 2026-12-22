<div align="center">

<img src="docs/images/icon.svg" width="112" alt="reader.pink icon: an open white book on pink">

# reader.pink

**Read your EPUBs. Or let your iPhone read them to you.**

An EPUB reader and audiobook player for iPhone and iPad that can turn books into audiobooks, right on the device.

![iOS 18+](https://img.shields.io/badge/iOS-18%2B-FF388F)
![Swift 6](https://img.shields.io/badge/Swift-6-FF388F)
[![MIT license](https://img.shields.io/badge/license-MIT-FF388F)](LICENSE)

| Read your way | Speed read | Pick a voice | Read along |
|:---:|:---:|:---:|:---:|
| <img src="docs/images/style.png" width="190" alt="Focus mode with the theme, font, and layout settings"> | <img src="docs/images/speed-reading.png" width="190" alt="Speed reading, one word at a time"> | <img src="docs/images/voices.png" width="190" alt="Choosing an offline voice for an audiobook"> | <img src="docs/images/read-along.png" width="190" alt="Read-along: the spoken word is highlighted in the book"> |

</div>

## Features

**Reading**
- Paged, scroll, and focus modes, with themes, fonts, spacing, and hyphenation to your taste
- Speed reading that shows a word or a few at a time and pauses at punctuation
- Bookmarks, highlights, notes, collections, and forgiving search ("strassenbahn" finds "Straßenbahn")

**Listening**
- Generate an audiobook from an EPUB, and listen to finished chapters while the rest is being made
- Ten neural voices that work offline, plus the voices installed in iOS
- Read-along: the book highlights what is being spoken
- Import M4B, M4A, and MP3 audiobooks, or export generated ones as M4A
- Sleep timer, playback speed, chapters, and a pronunciation list for stubborn names

**Private by design**
- No account, no tracking, no ads
- Books, audio, and notes stay on your device. The only connection the app makes is to a [speech server](#optional-your-own-speech-server) you enter yourself.
- Books can't run scripts or load anything from the internet

The app speaks English and German.

## Status

Version 0.1.0, in development, and not on the App Store. Background generation and lock screen controls, among other things, still need testing on a real iPhone. DRM-protected books can't be opened. [docs/PLAN.md](docs/PLAN.md) lists what is unverified and the known limits.

## Build it

You need a Mac with Apple silicon, Xcode 26 or later, and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
brew install xcodegen
git clone https://github.com/anni-anastasia/reader.pink.git
cd reader.pink
scripts/fetch_voices.sh   # neural voices, about 120 MB
xcodegen generate
open ReaderPink.xcodeproj
```

Choose an iPhone simulator and run. The neural voices need a real device; in the simulator, use one of Apple's voices.

<details>
<summary><b>Run it on your own iPhone</b></summary>

1. Create `Config/Local.xcconfig` with your Apple developer team. Git ignores this file.
   ```
   DEVELOPMENT_TEAM = ABCDE12345
   ```
2. Replace the app identifier `pink.reader.app` with your own in `project.yml` and `App/Sources`, because an identifier belongs to one team.
3. Run `xcodegen generate` again, then build for your iPhone.

With a free Apple account, the app has to be installed again after seven days.

</details>

## Optional: your own speech server

The app can also generate audiobooks with Qwen3-TTS voices on a computer of yours. Enter its address and API key in Settings. The key stays in the keychain, and unencrypted connections are accepted only for local addresses.

The server is not part of this repository. It has to offer this API, with the key sent as a bearer token:

| Request | Purpose |
|---|---|
| `GET /v1/audio/voices` | Checks address and key; answers `{"voices": ["…"]}` |
| `POST /v1/audio/speech` | Gets `input`, `voice`, `language`, `seed`, and `response_format`; answers with a WAV file |
| `POST /v1/audio/release` | Frees the server's memory after the last book |

The app requests Qwen3-TTS's nine built-in voices by name, such as `vivian` or `uncle_fu`.

## Development

| Where | What |
|---|---|
| `App/` | SwiftUI screens, the web view that shows books, the player |
| `Packages/ReaderCore/` | EPUB parsing, text, speech, and database, without any UI |
| `docs/PLAN.md` | Architecture, decisions, and measurements |
| `AGENTS.md` | Rules for changing the code, for people and coding agents |

```sh
swift test --package-path Packages/ReaderCore   # fast, no simulator
scripts/verify.sh --no-sim                      # everything except the simulator tests
scripts/verify.sh                               # everything, needs the iPhone 17 simulator
```

The speech tests need the macOS voices Anna, Samantha, and Eddy (German).

## License

The code is available under the [MIT license](LICENSE).

The **neural voices are not**. They are Supertone's Supertonic 3, converted to Core ML by FluidInference, and are downloaded separately under the [BigScience Open RAIL-M license](App/Resources/Acknowledgements/Supertonic.txt). It allows commercial use, but restricts some purposes. If you share the built app, you have to pass these restrictions on. If you share audio made with the voices, say that it is machine-generated.

reader.pink also uses [GRDB](https://github.com/groue/GRDB.swift) and [ZIPFoundation](https://github.com/weichsel/ZIPFoundation), both MIT. Details are in [docs/LICENSES.md](docs/LICENSES.md).
