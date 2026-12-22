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
- Audiobooks use Apple's voices on the device. Rendering is behind `PartRendering`, so another engine can be added.
- A generated chapter is a list of parts, each an M4A plus word times. Finished parts survive pausing and relaunching. Parts are planned again if pronunciation or language moved their boundaries.
- Background generation: `BGContinuedProcessingTask` on iOS 26+; earlier versions get a short grace period and continue when the app is opened.
- Deleting a book keeps its audiobooks; finished chapters stay playable.

## Status
Done: import, library, collections, all reading modes, bookmarks, highlights, notes, search, speed reading, audiobook import, player, generation, read-along, pronunciation, export, English and German.

Not verified yet (needs a real iPhone): lock screen controls, playback and generation in the background, enhanced and premium voices, interruptions by calls.

Known limits
- DRM-protected files cannot be opened.
- MP3 chapters inside a single file are untested; separate MP3 files become one chapter each.
- Fixed-layout EPUBs are shown as reflowable text.
- Read-along works for generated audiobooks only.
- Speed reading does not segment Chinese, Japanese, or Thai.
