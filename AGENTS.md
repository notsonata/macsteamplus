# Repository guidance

- macSteam+ is a macOS AppKit app in `macsteam-app/Sources/MacsteamApp` plus a C Steam hook library in `src/`.
- The app is a Swift package (`macsteam-app/Package.swift`); build it with `swift build` from `macsteam-app/`. The packaged app uses `macsteam-app/make_app.sh`.
- Build the C library with `make`; run available project tests with `make test` (C probes in `probes/` plus the Swift tests) or `swift test` from `macsteam-app/`.
- The app needs Xcode 26+ (macOS 26 SDK) because it uses Liquid Glass APIs; CI runs on `macos-26`.
- The version and build number live in `src/version.h`. Release notes go in `CHANGELOG.md`. Build, test and release details are in `DEVELOPERS.md`; the README is for end users.
- Keep changes local to the affected UI, importer, or hook code. Use existing import and configuration paths for Lua files.
- Read `README.md` and directly related source before changing behavior. Do not edit generated output in `build/` or `out/`.
- Update the README for user-facing workflow changes. Do not commit or change branches unless explicitly requested.
