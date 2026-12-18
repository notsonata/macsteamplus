# macSteam+ for developers

How macSteam+ works, how to build it and how to release it. For installing and using the app, see the [README](README.md).

## Full feature list

- **Game ownership spoofing**: Steam treats unlocked games and DLC as owned.
- **Lua manifest import**: drag in a `.lua` (or a zip of them) and macSteam+ adds the app IDs, DLC and depot decryption keys.
- **Import Apps**: one page to find, browse and import games. The top row has a search box ("Game name or Steam app ID") with **Search**, and **Choose Files…** on the right. Below it, the dashed strip takes dropped `.zip`, `.lua` or folders (you can drop anywhere on the page); once files are loaded, the review list takes its place and the **Import** button stays pinned at the bottom. When you import, the "Imported N games" confirmation clears itself after about four seconds and returns to the normal page (**Import More** brings it back at once; Reduce Motion skips the fade). If Steam is running, a **Restart Steam to see your new games** banner stays at the top of the page until you dismiss it: **Restart Steam** quits Steam the normal way (it never force-kills it, so downloads and cloud saves aren't cut off), waits up to 30 seconds, then reopens it. If Steam doesn't quit in time, the banner asks you to quit it yourself. If Steam isn't running, there's no banner and its next launch picks up the games.
  - **Trending** (no search active): Steam's Top Sellers, Most Played, New Releases and Specials as a grid of capsule-art cards, refreshed every few minutes or with the refresh button. **Load More** adds the next page.
  - **Search**: results show in the same card grid, with the name and app ID, under "Results for …". Click the **×** (or empty the search box) to return to Trending.
  - **Game detail**: click any card to open it in place. A preview shows its header art, developer and publisher, release date, price, Metacritic and third-party DRM badges, a DRM / external-account notice when declared on the store page, genres and Steam user tags, a short description (**Read More** expands the full About text) and a screenshot grid (**Show More** adds more). Click the header art or any screenshot to view it large, and use the arrow keys to move between images. **View on Steam** opens the store page. **Back to Trending** (or **Back to Results**) returns to the grid where you left it.
  - **Library indicators**: a game already in your macSteam+ library shows an **In Library** badge on its card (a DLC entry doesn't count for its base game), and one waiting in the review list shows **In Review**. The detail repeats this with a **Show in Apps** button; fetching again is still allowed (it updates the keys), so the fetch buttons read **Fetch Again**. Badges refresh after an import or a removal on the Apps page.
  - **Get This Game** (below the preview): check its sources and fetch a manifest ZIP directly from the public Ryuu or Sushi sources listed by [LuaTools](https://github.com/madoiscool/lt_api_links/blob/main/load_free_manifest_apis). The LuaTools download API is also available as a recommended alternative: sign in under the fetch buttons with **Sign in with Discord** (your browser opens and returns to the app) or with a **/login** code from the LuaTools Discord, then use **Fetch via LuaTools API**. The session is kept in the macOS Keychain and renewed automatically; after an app update macOS may ask for Keychain access, so choose Always Allow. You can sign out here or under Settings → LuaTools Account. A fetched ZIP goes straight into the review list on the same page, the same as files you drop. The fetch button that applies to the selected source is highlighted.
- **Apps page**: the games macSteam+ unlocks, in the same grid of capsule-art cards as the Import Apps page. Each card shows the game's name and a second line such as "3 DLC · Installed". Type in the **Filter games** field to narrow a long list by name or app ID. Click a card to open its page in place: the store preview, a **Play** (or **Install**) row, the unlocked DLC, and **Remove from macSteam+** for a single DLC, all of a game's DLC, or the game with its DLC. **Back** returns to the grid where you left it. On the grid, Command-click or Shift-click selects cards, the arrow keys move the selection, Return opens a game, and Delete or the right-click menu removes the selection (a game takes its DLC with it; a DLC whose game isn't listed stays on its own). Removal always asks first.
- **Play and Install**: hover a card (or select it) to show its round **Play** button, or use the card's right-click menu, Command-Return, or the button in the game's page. Play opens `steam://run/<appid>`, which starts Steam if it isn't running and then launches the game. If macSteam+ isn't installed in Steam, an alert explains that unlocked games only launch while it is, and offers **Open Steam Setup** or **Launch Anyway**. A game that isn't installed shows **Install** instead, which opens Steam's install dialog. Install state comes from Steam's own library files (`libraryfolders.vdf` and each library's `appmanifest_<appid>.acf`, so games on an external drive count); a game on a drive that isn't connected shows "Drive not connected". macSteam+ only reads these files and never changes Steam's files or processes.
- **NotProton coexistence**: install [NotProton](https://github.com/NotProtonNot/NotProton) into Steam first, then install macSteam+. The macSteam+ installer keeps NotProton's injected library in Steam's launch setting, and its relaunch hook preserves other libraries needed by child processes. Windows game support still requires NotProton and its supported CrossOver runner.
- **License injection and downloading**: games install and update through the normal Steam download queue.
- **Manifest request codes**: fetched automatically from the OpenSteamTool endpoint.
- **Achievement schema fetching**: based on the approach from [SLSsteam](https://github.com/AceSLS/SLSsteam).
- **macSteam+ app**: install or remove the dylib, import games, toggle features, and pin Steam to a supported build. The **Steam Setup** page shows Steam, macSteam+'s dylib, and NotProton's installation status with one main action (Install, Update or Reinstall), an activity log, and maintenance actions to block or allow Steam updates, repair Steam, or uninstall macSteam+.
- **Signature-based hooking**: function lookups survive most Steam client updates.

## How it works

1. The config app copies `macsteam.dylib` into the Steam app bundle and adds it to Steam's `DYLD_INSERT_LIBRARIES`.
2. When Steam starts, the dylib finds the Steam functions it needs by signature and hooks them (ownership checks, licenses, depot decryption keys, manifest request codes and more).

The Import Apps page (search and Trending) contacts Steam for game search, store previews (`store.steampowered.com/api/appdetails`) and charts (`api/featuredcategories`, `ISteamChartsService/GetMostPlayedGames`), the LuaTools manifest backend for source availability, and the chosen source or lua.tools for downloads. Steam downloads and manifest request code lookups continue to use their existing endpoints.

## Supported Steam version

| macSteam+ | Steam client build | Architecture |
|-----------|--------------------|--------------|
| 1.1.1-plus | 1794536281 | arm64 (Apple Silicon) |
| 1.1.0-plus | 1794536281 | arm64 (Apple Silicon) |
| 1.0.0-plus | 1794536281 | arm64 (Apple Silicon) |

If Steam updates to a newer build, the config app offers to pin Steam back to the supported build.

## Changes from upstream macSteam 0.8.3

- **No 256-game limit on depot keys.** Upstream silently dropped depot keys after the 256th game, which caused *"Content still encrypted"* / *"Missing decryption key"* errors on large libraries. macSteam+ loads all of them and logs anything it can't load.
- **Steam no longer freezes when downloading.** Manifest request codes used to be fetched on Steam's main engine thread with no timeout, so a slow or unreachable server hung the whole client. Lookups now time out after 5 seconds, and repeated failures are skipped for 60 seconds instead of stalling on every depot.
- **Parallel manifest prefetch.** When you download a game, macSteam+ reads the game's and all its DLC's depots from Steam's `appinfo.vdf` and fetches every manifest request code in parallel. A game with 450 DLC depots goes from about 8 minutes of frozen Steam to about 30 seconds.
- **Correct supported-build check.** The config app no longer warns that Steam is "newer than the supported version" on the build it actually supports.
- **Own update feed.** The config app updates from this fork's releases.

## Building from source

The dylib:

```bash
make rebuild
```

The config app:

```bash
cd macsteam-app
bash make_app.sh
```

The version and build number live in `src/version.h`.

Building the app needs Xcode 26 or later (the macOS 26 SDK), because it uses the Liquid Glass APIs. With an older SDK it doesn't compile. `make test` runs the C probes in `probes/` and the app's Swift tests.

The app icon's source is `macsteam-app/AppIcon.icon`, an Icon Composer file. `make_app.sh` and the Xcode project compile it with `actool` into `Assets.car`, which macOS 26 and later show, plus an `.icns` for older macOS. Don't go back to a hand-drawn `.icns`: macOS 26 shrank the old one onto a light plate, because its rounded square didn't match Apple's shape. `AppIcon.svg` is the same art, used by the README. Change both together.

`Macsteam.xcodeproj` is generated from `project.yml` by [XcodeGen](https://github.com/yonaskolb/XcodeGen) 2.45.1 or later (older versions add the icon's files one by one instead of as an icon). Edit `project.yml`, then run `xcodegen generate` from the repo root. Don't edit the project in Xcode. `project.yml` repeats the version and build number from `src/version.h`, but `scripts/release.sh` only updates `version.h`. Update `project.yml` to match when you release.

If you rebuild often, run `scripts/setup-local-signing.sh` once. It creates a self-signed signing identity in its own keychain under `~/Library/Application Support/macSteam-dev/`, and `make_app.sh` then signs local builds with it. macOS keeps the Keychain and external-drive permissions across rebuilds instead of asking again after each one. Releases are always signed ad hoc. Delete that folder to undo it.

## Releasing

`scripts/release.sh` builds the dylib and the app, packages the DMG, signs it for Sparkle and adds it to `appcast.xml`:

```bash
scripts/release.sh 1.1.1-plus --notes notes.md            # build + sign, review locally
scripts/release.sh 1.1.1-plus --notes notes.md --publish  # also commit, push and create the GitHub release
```

Locally it signs with the Keychain key `macsteamplus` and checks that the key matches the app's `SUPublicEDKey`.

Release notes for each version are in [CHANGELOG.md](CHANGELOG.md). Pass that version's section as the notes.

From GitHub Actions, run the **Release** workflow; it builds on the `macos-26` runner. It needs the repository secret `SPARKLE_ED_PRIVATE_KEY` (export it with `generate_keys --account macsteamplus -x key.txt`). Set the repository variable `SPARKLE_ED_PUBLIC_KEY` too if you want the key checked against the app.

The repo also has an experimental launcher that doesn't modify the Steam app bundle. It's not meant for normal use.
