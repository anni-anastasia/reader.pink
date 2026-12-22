# reader.pink — architecture and status

## Structure
| Module | Responsibility |
|---|---|
| `ReaderModels` | Shared types. `Locator` (spine item, block, UTF-16 offset) is the one position used by all modes and audio. |
| `ReaderEPUB` | Import (ZIP, DRM check), package/TOC parsing, `ChapterParser`: one pass produces both sanitized XHTML and plain text blocks. |
| `ReaderText` | Sentences, speakable text, language detection, forgiving search, RSVP frames. |
| `ReaderAudio` | Voices, speech planning and rendering with word times, audiobook import, M4A composition and export. |
| `ReaderStore` | GRDB database, migrations, repositories. |
| `App` | SwiftUI screens, `BookWebController` + `reader.js`, `PlayerController`, `GenerationController`. |

## Decisions
- One `WKWebView` shows one chapter. Paged = CSS columns with native paging; scroll and focus = vertical scrolling. Highlights use the CSS Custom Highlight API, so the DOM never changes.
- Publisher styles are kept. Absolute font sizes become `rem`, and the body text is scaled to the chosen size.
- Speech engines sit behind `PartRendering`; `SpeechRenderer` picks one by voice id. Apple's voices need a running main loop, Supertonic runs on Core ML.
- Supertonic 3 ships inside the app (119 MB, `scripts/fetch_voices.sh`), so it works offline. It is the default for German and English; other languages prefer Apple's voices because the neural ones were not compared there.
- `SpokenForm` writes out German numbers, dates, abbreviations, and pre-1996 "ß" for the neural voices, which misread them.
- Supertonic reports no word times. `WordEstimate` derives them from word lengths and pauses: median error 0.06 s, 90 % under 0.16 s, up to 0.6 s.
- Its speed is limited to 1.3×: beyond that words get lost.

### Voice comparison (2026-12-22, on a Mac)
60 sentences each, transcribed with Parakeet v3 and compared with the text. Spelling variants count as errors, so only the differences between voices matter.

| Voice | Kafka | Nietzsche |
|---|---|---|
| Supertonic F1 / F3 / M1 / M4 | 1.9 / 1.7 / 1.9 / 1.9 % | 8.1 / 7.6 / 7.9 / 7.3 % |
| Apple Anna (compact) | 2.4 % | 8.6 % |

### Speech server (2026-12-22, Qwen3-TTS 1.7B CustomVoice on qwentts.cpp, behind the user's own gateway)
- API: `POST /v1/audio/speech` (WAV), `GET /v1/audio/voices` (used to check address and key), `POST /v1/audio/release` (after the last book in the queue). The gateway loads and unloads models by itself; chats on the same machine fail while a book is generated.
- `ServerRenderer` sends all blocks of a part at once (up to 700 characters each), and `GenerationController` renders six parts at a time (`partsAtOnce`). The gateway speaks eight blocks at once and queues the rest. `URLSession` allows only four connections per server on iOS by default, so the limit is raised.
- The gateway finishes requests even after the app has cancelled them. After pausing, it stays busy for up to about half a minute.
- 503 and lost connections are tried again, first per block, then for the whole job. 4xx is not. Audio whose length can't fit the text is generated again with another seed, three attempts at most. Dropped or wrong words inside a block of normal length are not noticed.
- The server ignores the speed, so it is fixed at 1×; the player can change it.
- Plain http is accepted for local addresses only, redirects are refused: both could expose the API key. Away from home, a VPN into the home network is needed.
- Voice identifiers keep the prefix `unsloth.` from the first version, because audiobooks and settings store it.

Speed: 26.7× real time with the app's own code on a Mac in the same network (`realServer`: 21,492 characters, 25 minutes of audio in 56 s), so a 10 hour book takes about 23 minutes. With one request at a time it was 3.5–6.2×.

Word errors on 835 words of Kafka, transcribed with Apple's `SpeechTranscriber`. The text is short, a difference of a point means little. No block had missing or repeated passages.

| Voice | Word errors |
|---|---|
| Vivian | 1.2 % |
| Sohee, Uncle Fu, Dylan | 1.7 / 1.7 / 1.8 % |
| Ono Anna, Eric, Serena, Ryan | 2.3 / 2.3 / 2.5 / 2.6 % |
| Aiden | 3.7 % |

Dylan and especially Sohee make pauses of 1.5 s and more. "Kapitel 1." was understood in 1 of 4 attempts, "Kapitel eins." in 4 of 4, so numbers are written out. Read-along was measured with the previous engine only: median 0.09 s off, 1.5 s in the worst percent.

To repeat the speed test: `SPEECH_SERVER=http://… SPEECH_SERVER_KEY=… SPEECH_TEXT=/file.txt swift test --package-path Packages/ReaderCore --filter realServer`.

### On an iPhone 15 Pro Max (2026-12-22, iOS 27.2.1, German)
Measured with the voice test in Settings: 8 passages, 154 words, heard by Apple's on-device recognizer. That recognizer is weaker than Parakeet and the text is short, so a difference of one or two points means nothing.

| Voice | Speed (× real time) | Word errors | Peak memory of the app |
|---|---|---|---|
| Supertonic, 10 voices | 21–26 | 3.2–6.5 % (F1 and F5 lowest) | 159–172 MB |
| Apple Anna / Helena / Martin (compact) | 3.7 / 3.3 / 2.7 | 8.4 / 7.1 / 5.2 % | not separable |
| Apple Eloquence (Eddy, Flo, Grandma, Grandpa) | 37 | 33–46 % | not separable |

An earlier run gave 12–22× for the same Supertonic voices. The first sentence after installing takes 10 s, later ones 0.3 s. The phone stayed cool, but the longest run took only a few minutes.

The test (`VoiceTest`, `Transcriber`, `SpeechQuality`) stops when the app leaves the foreground, because suspended time would count as rendering time. `scripts/device_voicetest.sh` runs it from the Mac and fetches report and recordings.

Rejected: Kyutai Pocket TTS with FluidAudio's German model (19 % errors on 18 test sentences, repeated and dropped words), Piper and everything else needing espeak-ng (GPL), Kokoro (no official German), XTTS, F5, and Phonon 40m (non-commercial). Not tested: Chatterbox.
- A generated chapter is a list of parts, each an M4A plus word times. Finished parts survive pausing and relaunching. Parts are planned again if pronunciation or language moved their boundaries.
- Background generation: `BGContinuedProcessingTask` on iOS 26+; earlier versions get a short grace period and continue when the app is opened. iOS may end the task at any time and also when progress looks stuck, so progress is reported per block (`RenderProgress`) and every return to the app asks for a new task. `generation.log` in the app's data records starts, stops, and reasons.
- Exports are encoded again with the settings of the parts (`PartWriter.settings`). Passing the parts through fails with error -11838, and Apple's M4A preset gave 32 kbps at 24 kHz but 256 kbps at 48 kHz. The copies are deleted when the share sheet closes and at launch.
- Core ML keeps compiled voices in `Library/Caches/<bundle id>/com.apple.e5rt.e5bundlecache`, 56 MB per set. It seems to find them by the app's path, which changes with every installation: a phone had five sets (282 MB) after a day of development. `ModelCache` deletes them at launch if the path has changed.
- Deleting a book keeps its audiobooks; finished chapters stay playable.

### Audio format (2026-12-22, 164 s from the speech server, 24 kHz, Apple's encoders on a Mac)
Decision: AAC-LC, mono, 64 kbps, 0.6 GB for 20 hours. The error is the mean difference of the spectrum from the original, nobody has compared them by ear.

| Format | Real bitrate | 20 hours | Error 0–4 / 4–8 / 8–12 kHz |
|---|---|---|---|
| AAC 64 | 66 kbps | 0.59 GB | 1.0 / 1.8 / 2.1 dB |
| AAC 48 | 50 kbps | 0.45 GB | 1.8 / 3.1 / 3.4 dB |
| AAC 32 | 34 kbps | 0.31 GB | 3.0 / 4.5 / 10.7 dB |
| HE-AAC 32 | 33 kbps | 0.30 GB | 2.1 / 5.6 / 5.5 dB |
| Opus "48" / "24" | 55 / 33 kbps | 0.49 / 0.30 GB | 1.6 / 3.0 / 2.5 and 3.1 / 4.8 / 4.4 dB |

If books ever have to be smaller, HE-AAC 32 is the candidate: same length, no shift in time, still .m4a. Apple's Opus encoder misses the requested bitrate by up to 63 % and only wrote .caf; for xHE-AAC there is no encoder.

## Status
Done: import, library, collections, all reading modes, bookmarks, highlights, notes, search, speed reading, audiobook import, player, generation, read-along, pronunciation, export, English and German.

Not verified yet (needs a real iPhone): generating with the speech server in the background and after losing Wi-Fi, speed over hours of generation, lock screen controls, playback and generation in the background, enhanced and premium voices, interruptions by calls.

Known limits
- Neural voices now and then drop or blur a word, and stress names and foreign words wrongly; the pronunciation list helps.
- With speech server voices, read-along can be off by one or two seconds for a sentence.
- Numbers and abbreviations are written out for German only.
- DRM-protected files cannot be opened.
- MP3 chapters inside a single file are untested; separate MP3 files become one chapter each.
- Fixed-layout EPUBs are shown as reflowable text.
- Read-along works for generated audiobooks only.
- Speed reading does not segment Chinese, Japanese, or Thai.
