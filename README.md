# macSteam+

**Unlock and download Steam games on any Apple Silicon Mac.**

macSteam+ works with the real Steam app on your Mac. You find a game, add it with one click, and Steam downloads and runs it like any other game in your library.

**[⬇ Download the latest version](https://github.com/notsonata/macsteamplus/releases/latest)**

Works on every Apple Silicon Mac (M1 and later). Intel Macs aren't supported.

Think SteamTools, OpenSteamTool or SLSsteam, but made for macOS. macSteam+ (`macsteamplus`) is a fork of [macSteam](https://github.com/crghofficial/macsteam) with extra fixes, speed improvements for large libraries and a redesigned app.

## What it does

- **Find games in seconds.** Search by name, or browse what's trending on Steam right now, all inside the app.
- **Add a game with one click.** macSteam+ fetches what the game needs and adds it to your Steam library. Already have a `.lua` or `.zip` file? Drag it in.
- **Play from one place.** Your games appear in a grid with their artwork. Press **Play** and Steam opens and launches the game.
- **Stays out of your way.** Steam keeps working the way it always has. Downloads, updates and your library all happen in Steam.

## Screenshots

<p align="center">
  <img src="docs/screenshots/import.png" alt="Import Apps: search, drop files, and browse Trending games" width="49%">
  <img src="docs/screenshots/game.png" alt="A game's page with artwork, details, tags and screenshots" width="49%">
</p>
<p align="center">
  <img src="docs/screenshots/apps.png" alt="Apps: your unlocked games with install status" width="49%">
  <img src="docs/screenshots/setup.png" alt="Steam Setup: status, install and maintenance" width="49%">
</p>

## What you need

- A Mac with Apple Silicon (M1 or later)
- macOS 13 Ventura or later
- [Steam](https://store.steampowered.com/about/) installed in your Applications folder

## Get started

1. **Download** `macSteam-<version>.dmg` from the [latest release](https://github.com/notsonata/macsteamplus/releases/latest).
2. **Install:** open the downloaded file and drag **macSteam+** into **Applications**.
3. **Open it:** the first time, macOS may say it can't check the app. Open **System Settings → Privacy & Security**, scroll down and click **Open Anyway**.
4. **Set up Steam:** in macSteam+, click **Steam Setup** in the sidebar, then **Install**. If macOS asks whether macSteam+ may change other apps, click **Allow**.

That's it. You only do this once.

## Add a game

1. Click **Import Apps**.
2. Type the game's name and press **Search**, or pick something from **Trending**.
3. Click the game. Under **Get This Game**, click **Fetch**. If the game is only available through LuaTools, sign in first (see Good to know below).
   - Already have a `.lua` or `.zip` file? Just drag it onto the window.
4. Click **Import**.
5. If Steam is open, click **Restart Steam** in the banner at the top. The game then shows up in your Steam library, ready to download.

Games you already have are marked **In Library**, so you won't add them twice by accident.

## Play

Open **Apps** in the sidebar. Hover over a game and press **▶ Play**. If Steam isn't running, it opens first. A game that isn't downloaded yet shows **Install** instead.

## Using macSteam+ with NotProton

1. Install [NotProton](https://github.com/NotProtonNot/NotProton) into Steam and set up its supported CrossOver runner. Both tools must support the same Steam client build.
2. In macSteam+, open **Steam Setup** and click **Install** (or **Reinstall**). macSteam+ keeps NotProton's dylib in Steam's launch setting.
3. Check the **NotProton compatibility** row. **Installed** means Steam is set to load `notproton.dylib` and the compatibility tool and runner are present. **Needs repair** names a missing piece; use NotProton's repair or reinstall flow, then reinstall macSteam+ if necessary. This is an installation check, so confirm a Windows game launches in Steam too.

If macSteam+ was installed first, use **Steam Setup → Uninstall**, install NotProton, then install macSteam+ again. NotProton's installer may reject a Steam bundle modified by another injector. Avoid pinning or downgrading Steam without checking NotProton's supported versions. Steam's `LSEnvironment` → `DYLD_INSERT_LIBRARIES` setting should list both `notproton.dylib` and `macsteam.dylib`.

**Steam Setup → Repair** and **Uninstall** replace the Steam app bundle with a clean copy. That also removes NotProton's injected library from Steam; reinstall NotProton before reinstalling macSteam+ afterward.

## Good to know

- **LuaTools sign-in (optional):** some games are only available through LuaTools. Click **Sign in with Discord** under **Get This Game**, or use a `/login` code from the LuaTools Discord. You stay signed in; sign out any time in **Settings**.
- **"macSteam+ wants to use your confidential information":** after an update, macOS may ask this about your sign-in. Click **Always Allow**.
- **Steam updates:** macSteam+ stops Steam from updating itself, because a Steam update can break it until macSteam+ catches up. You can change this in **Steam Setup**.
- **Something broke after a Steam update?** Open **Steam Setup**. It shows what's wrong and offers a fix (**Update**, **Reinstall** or **Repair**).
- **Your settings** live in `~/Library/Application Support/macSteam/`, along with a log file (`macsteam.log`) that helps when reporting problems.

## Troubleshooting

<details>
<summary>Steam says “No Internet Connection” or stays on “Starting download” for an imported game</summary>

Steam may still be online while its manifest request code lookup fails. Check `~/Library/Application Support/macsteam/macsteam.log` for `opensteamtool FAILED` or `TIMEOUT`. If the rest of Steam works, try **System Settings → Wi-Fi → your network → Details → DNS**, add `1.1.1.1` and `1.0.0.1`, click **OK**, and retry the download. On one affected network, the original DNS servers could not resolve the lookup host to a usable IPv4 address; changing DNS restored downloads. If this does not help, restore your original DNS settings and check the network or service again.

</details>

<details>
<summary>"Content still encrypted" or "Missing decryption key"</summary>

The depot key isn't in your config. Re-import the game's `.lua`. On upstream macSteam this also happened to every game after the 256th; macSteam+ fixes that.

</details>

<details>
<summary>Steam shows "Not Responding" while a download starts</summary>

Upstream macSteam fetched manifest codes one at a time on Steam's main thread. macSteam+ fetches them in parallel and with a timeout, so update to the latest release.

</details>

<details>
<summary>Download is slow at "Preallocating" / "Reclaiming disk space"</summary>

That's Steam reserving space for every file before downloading, one file at a time. Games with many small files (asset-pack DLC, for example) are slow at this step, especially on external drives. Removing DLC you don't need speeds it up a lot.

</details>

<details>
<summary>Does it work on Intel Macs?</summary>

No. Only Apple Silicon (arm64).

</details>

## What's new in 1.1.0-plus

- **Import Apps, redesigned.** One page for searching, browsing Trending (Top Sellers, Most Played, New Releases, Specials) and dropping `.lua` or `.zip` files. Each game opens in place with store art, tags, price and Metacritic badges, the full description and a screenshot viewer.
- **LuaTools sign-in.** Sign in with Discord or a `/login` code instead of pasting a token. The session is stored in the Keychain and renewed automatically. A fetch that returns a bare `.lua` instead of a ZIP now imports too.
- **In Library badges.** Games you already have, or have waiting in the review list, are marked, so you don't fetch them twice by accident.
- **Restart Steam banner.** After an import, macSteam+ offers to restart Steam cleanly so the new games appear.
- **Apps page with Play.** Your unlocked games in a card grid with install state, including games on external drives. **Play** launches a game through Steam, starting Steam if needed.
- **Steam Setup.** Install and Repair are one page with a status card, an activity log and maintenance actions.
- **Licences survive reconnects.** Imported games stay owned when Steam reconnects mid-session. The injection package (20200) is always kept in the config.
- **NotProton coexistence.** See the Features list above.
- **Look and feel.** Liquid Glass buttons, soft cards, a larger default window, and Settings laid out like Steam Setup.

See [CHANGELOG.md](CHANGELOG.md) for every release.


## For developers

Building from source, how it works, the full feature list and releasing are in [DEVELOPERS.md](DEVELOPERS.md).

## Credits

- [crghofficial/macsteam](https://github.com/crghofficial/macsteam): the original macSteam, which this fork builds on.
- [SLSsteam](https://github.com/AceSLS/SLSsteam) by AceSLS: the approach behind the achievement schema fetcher.
- OpenSteamTool: the manifest request code endpoint.
- [LuaTools](https://github.com/madoiscool/LuaTools): the search and fetch flow, used under the MIT License. See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## Contributing

Issues and PRs are welcome.

## License

[AGPL-3.0](LICENSE), same as upstream.
