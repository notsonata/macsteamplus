# macSteam+ — Steam unlocker for macOS (Apple Silicon)

**macSteam+** (`macsteamplus`) is a Steam unlock client for **every Apple Silicon Mac**: any M-series chip (M1 and later, including Pro, Max and Ultra). Think SteamTools / OpenSteamTool / SLSsteam, but native to macOS. It unlocks games in the real Steam client, imports `.lua` manifests with depot keys, and downloads games through Steam itself.

It's a fork of [crghofficial/macsteam](https://github.com/crghofficial/macsteam) with extra fixes and speed improvements for large libraries. **Intel Macs are not supported.**

[Download the latest release](https://github.com/notsonata/macsteamplus/releases/latest)

## Features

- **Game ownership spoofing**: Steam treats unlocked games and DLC as owned.
- **Lua manifest import**: drag in a `.lua` (or a zip of them) and macSteam+ adds the app IDs, DLC and depot decryption keys.
- **LuaTools search and fetch**: search for a Steam game from the Import tab, check sources, and fetch a manifest ZIP directly from the public Ryuu or Sushi sources listed by [LuaTools](https://github.com/madoiscool/lt_api_links/blob/main/load_free_manifest_apis). The LuaTools download API is also available as a recommended alternative: connect your Discord account to lua.tools and paste an access token in the search window. Fetched ZIPs go through the normal import review.
- **Steamless for NotProton games**: from Windows Tools, choose a Windows `.exe` installed through [NotProton](https://github.com/NotProtonNot/NotProton). macSteam+ downloads [Steamless](https://github.com/atom0s/Steamless) v3.1.0.5 from GitHub, checks it against a pinned SHA-256, runs it with Mono, and keeps the original as `.steamless.bak`. Install Mono first with `brew install mono`. SteamAutoCrack is not integrated: its published Windows Desktop GUI requires a separate .NET runtime inside CrossOver.
- **License injection and downloading**: games install and update through the normal Steam download queue.
- **Manifest request codes**: fetched automatically from the OpenSteamTool endpoint.
- **Achievement schema fetching**: based on the approach from [SLSsteam](https://github.com/AceSLS/SLSsteam).
- **macSteam+ app**: install or remove the dylib, import games, toggle features, and pin Steam to a supported build.
- **Signature-based hooking**: function lookups survive most Steam client updates.

## What's new in macSteam+

Compared with upstream macSteam 0.8.3:

- **No 256-game limit on depot keys.** Upstream silently dropped depot keys after the 256th game, which caused *"Content still encrypted"* / *"Missing decryption key"* errors on large libraries. macSteam+ loads all of them and logs anything it can't load.
- **Steam no longer freezes when downloading.** Manifest request codes used to be fetched on Steam's main engine thread with no timeout, so a slow or unreachable server hung the whole client. Lookups now time out after 5 seconds, and repeated failures are skipped for 60 seconds instead of stalling on every depot.
- **Parallel manifest prefetch.** When you download a game, macSteam+ reads the game's and all its DLC's depots from Steam's `appinfo.vdf` and fetches every manifest request code in parallel. A game with 450 DLC depots goes from about 8 minutes of frozen Steam to about 30 seconds.
- **Correct supported-build check.** The config app no longer warns that Steam is "newer than the supported version" on the build it actually supports.
- **Own update feed.** The config app updates from this fork's releases.

## Supported Steam version

| macSteam+ | Steam client build | Architecture |
|-----------|--------------------|--------------|
| 1.0.0-plus | 1794536281 | arm64 (Apple Silicon) |

If Steam updates to a newer build, the config app offers to pin Steam back to the supported build.

## Install

1. Download `macSteam-<version>.dmg` from [Releases](https://github.com/notsonata/macsteamplus/releases/latest).
2. Open it and drag **macSteam+** to Applications.
3. Open macSteam+, go to **Install**, and click **Install**.
4. When macOS asks whether macSteam+ may modify other apps, allow it.
5. Import your `.lua` files on the **Import** tab, then launch Steam.

Your config lives in `~/Library/Application Support/macSteam/config.yaml` and the log is `macsteam.log` in the same folder.

## How it works

1. The config app copies `macsteam.dylib` into the Steam app bundle and adds it to Steam's `DYLD_INSERT_LIBRARIES`.
2. When Steam starts, the dylib finds the Steam functions it needs by signature and hooks them (ownership checks, licenses, depot decryption keys, manifest request codes and more).

The LuaTools search flow contacts Steam for game search, the LuaTools manifest backend for source availability, and the chosen source or lua.tools for downloads. Steam downloads and manifest request code lookups continue to use their existing endpoints.

## Troubleshooting / FAQ

**Download stuck on "Starting download"**
Steam can't get manifest request codes. Check `macsteam.log` for `opensteamtool FAILED` or `TIMEOUT`. A common cause is DNS returning only IPv6 addresses on a network without IPv6. Switching your DNS to `1.1.1.1` usually fixes it.

**"Content still encrypted" or "Missing decryption key"**
The depot key isn't in your config. Re-import the game's `.lua`. On upstream macSteam this also happened to every game after the 256th; macSteam+ fixes that.

**Steam shows "Not Responding" while a download starts**
Upstream macSteam fetched manifest codes one at a time on Steam's main thread. macSteam+ fetches them in parallel and with a timeout, so update to the latest release.

**Download is slow at "Preallocating" / "Reclaiming disk space"**
That's Steam reserving space for every file before downloading, one file at a time. Games with many small files (asset-pack DLC, for example) are slow at this step, especially on external drives. Removing DLC you don't need speeds it up a lot.

**Does it work on Intel Macs?**
No. Only Apple Silicon (arm64).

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

## Releasing

`scripts/release.sh` builds the dylib and the app, packages the DMG, signs it for Sparkle and adds it to `appcast.xml`:

```bash
scripts/release.sh 1.0.1-plus --notes notes.md            # build + sign, review locally
scripts/release.sh 1.0.1-plus --notes notes.md --publish  # also commit, push and create the GitHub release
```

Locally it signs with the Keychain key `macsteamplus` and checks that the key matches the app's `SUPublicEDKey`.

From GitHub Actions, run the **Release** workflow. It needs the repository secret `SPARKLE_ED_PRIVATE_KEY` (export it with `generate_keys --account macsteamplus -x key.txt`). Set the repository variable `SPARKLE_ED_PUBLIC_KEY` too if you want the key checked against the app.

The repo also has an experimental launcher that doesn't modify the Steam app bundle. It's not meant for normal use.

## Credits

- [crghofficial/macsteam](https://github.com/crghofficial/macsteam): the original macSteam, which this fork builds on.
- [SLSsteam](https://github.com/AceSLS/SLSsteam) by AceSLS: the approach behind the achievement schema fetcher.
- OpenSteamTool: the manifest request code endpoint.
- [LuaTools](https://github.com/madoiscool/LuaTools): the search and fetch flow, used under the MIT License. See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## Contributing

Issues and PRs are welcome.

## License

[AGPL-3.0](LICENSE), same as upstream.
