# Contributing to Héon

Thanks for your interest! Héon is a small, native macOS browser (Swift + WebKit). Bug reports and focused pull requests are welcome.

## Before you start

- **Bugs and ideas** go to the issues of [heon-versions](https://github.com/Andre27aj/heon-versions/issues), where users download the app.
- For a larger change, open an issue first so we can agree on the approach.
- Héon favors stability and speed over new features. Experimental features go behind **Settings › Labs**, off by default.

## Build and test

Requirements: macOS 14+, Apple Silicon, Xcode or the Xcode command line tools. No Node runtime and no `npm install` needed.

```bash
swift test                  # unit tests (Sources/HeonCore)
npm start                   # build and open the app
scripts/selftest.sh <name>  # one UI self-test scenario (see Sources/Heon/SelfTest.swift)
scripts/selftest.sh         # every UI self-test (about 4 minutes)
```

Without André's signing certificate, build with an ad-hoc signature: `HEON_IDENTITY=- npm start` (or `HEON_IDENTITY=- npm run dist`).

Use `HEON_DATA_DIR=/some/folder` to run on a copy of your data. Never test on your real profile.

## Guidelines

- Read the code you change; fix root causes.
- Pure logic belongs in `Sources/HeonCore` with a unit test. A bug fix in the app gets a scenario in `SelfTest.swift` when possible.
- Every visible string goes through `T("…")` (French source text) and gets its English translation in `Resources/en.json`.
- `Resources/page.js` runs in every page, in an isolated WebKit world. New modules get the next number and a short header comment.
- Anything a web page can call through the bridge must be checked: who can call it, and with what.
- Existing data (`state.json`, `addons.json`…) must keep loading after your change.
- Keep commits small. Commit messages can be in English or French.

## License

By contributing, you agree that your contributions are licensed under the [MIT License](LICENSE).
