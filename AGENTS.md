# AGENTS.md — reader.pink

iOS 18+ SwiftUI app for reading EPUBs (paged, scroll, focus, speed reading) and listening to audiobooks (imported, or generated from an EPUB on the device or on the user's own speech server). Read `docs/PLAN.md` for architecture and status.

## Hard rules
- Names: display `reader.pink`, target `ReaderPink`, bundle `pink.reader.app`, package `Packages/ReaderCore`.
- Never edit the `.xcodeproj`: edit `project.yml`, then run `xcodegen generate`. The signing team belongs in `Config/Local.xcconfig` (not in git).
- No SwiftUI/UIKit imports in `Packages/`. Views, view models, and WebKit/AVPlayer adapters live in `App/`.
- **Text offsets are UTF-16 and must match between `TextBlock.text` and the DOM.** Any change to `ChapterParser` or `reader.js` must keep `domTextMatchesParsedText` green; positions, highlights, search, and read-along all depend on it.
- Book content is untrusted: page JavaScript stays disabled, remote loads stay blocked, app scripts run in the isolated `reader` content world.
- No telemetry. The only network access is `SpeechServerClient`, to the speech server the user enters. It is off by default, its voices are never chosen automatically, and the API key stays in the keychain (never in logs, settings, or git).
- Dependencies need a row in `docs/LICENSES.md` first and their license text in `App/Resources/Acknowledgements`. No GPL/LGPL/AGPL.
- Neural voice files are not in git: run `scripts/fetch_voices.sh` (part of `verify.sh`). Never change the pinned revision without repeating the comparison in `docs/PLAN.md`.
- Never edit a shipped migration; add a new one plus a test migrating from the previous version.
- Strings: edit `scripts/strings.tsv` (key, English, German), then run `scripts/strings.py`. Never edit `Localizable.xcstrings` by hand.
- After every change: 0 errors, 0 warnings, tests green. Report red results honestly.

## Simulator safety (heavy simulator use can crash the Mac)
- Prefer package tests on the macOS host. Run `xcrun simctl shutdown all` before and after simulator runs and use only `iPhone 17`. `xcodebuild build` is always safe.

## Commands
```sh
scripts/verify.sh            # strings → lint → package build+tests → xcodegen → app build, tests, UI tests (iPhone 17)
scripts/verify.sh --no-sim   # same, but only builds the app
swift test --package-path Packages/ReaderCore [--filter ReaderEPUBTests]
READER_BOOKS=/folder/with/epubs swift test --package-path Packages/ReaderCore --filter realBooks   # check real books
scripts/device_voicetest.sh <udid> <out folder> [de|en] [all]   # voice speed and quality on a connected iPhone
scripts/make_sample.py       # rebuilds the sample EPUB used by the app tests
```
- `ReaderAudioTests` render real speech and need the macOS voices Anna, Samantha, and Eddy (German).
- `App/UITests` taps through the German interface and attaches screenshots to the result bundle.
