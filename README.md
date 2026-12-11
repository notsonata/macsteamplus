<p align="center"><img src="macsteam-app/AppIcon.svg" alt="macSteam+ icon" width="128"></p>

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

## Using macSteam+ with NotProton

Want to play a Windows game on your Mac? [NotProton](https://github.com/NotProtonNot/NotProton) lets Steam run it through CrossOver. macSteam+ adds the game to your library; NotProton handles launching it.

1. Set up NotProton and its supported CrossOver runner first. Follow NotProton's instructions to choose its compatibility tool in Steam.
2. In macSteam+, open **Steam Setup** and click **Install** (or **Reinstall**).
3. Check that the **NotProton compatibility** row shows it as installed. Add the game in **Import Apps**, then install and play it in Steam.

Already installed macSteam+ first? In **Steam Setup**, click **Uninstall**. Set up NotProton, then install macSteam+ again. **Repair** and **Uninstall** also remove NotProton from Steam, so repeat that order afterward.

If the row says **Needs repair**, use NotProton's repair or reinstall option. The row checks the setup; launch a Windows game to confirm it works. Both tools need to support your Steam version.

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

## Good to know

- **LuaTools sign-in (optional):** some games are only available through LuaTools. Click **Sign in with Discord** under **Get This Game**, or use a `/login` code from the LuaTools Discord. You stay signed in; sign out any time in **Settings**.
- **"macSteam+ wants to use your confidential information":** after an update, macOS may ask this about your sign-in. Click **Always Allow**.
- **Steam updates:** macSteam+ stops Steam from updating itself, because a Steam update can break it until macSteam+ catches up. You can change this in **Steam Setup**.
- **DRM warnings:** macSteam+ flags games whose Steam store page lists third-party DRM, such as Denuvo or an external launcher like the EA app. You'll see a note on the game's page and a badge in the review list, so you know before you fetch or import. Importing is never blocked, but these games may not run from a Steam unlock alone.
- **Something broke after a Steam update?** Open **Steam Setup**. It shows what's wrong and offers a fix (**Update**, **Reinstall** or **Repair**).
- **Reporting a problem?** Open **Settings → Troubleshooting → Export Logs…**. It saves macSteam+, Steam and NotProton logs into one `.zip` you can attach to a bug report. Your game list and keys aren't included, but Steam's logs can contain your account name, so check before posting it publicly.
- **Your settings** live in `~/Library/Application Support/macSteam/`, along with a log file (`macsteam.log`).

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

- **Find and add games without leaving the app.** Search Steam by name or app ID, or browse Trending: Top Sellers, Most Played, New Releases and Specials. Every game has its own page with artwork, details, tags, price, Metacritic score, the full description and screenshots. Add it with **Fetch** under **Get This Game**.
- **LuaTools built in.** Fetch from LuaTools' free sources, or sign in with Discord (or a `/login` code) for more. You stay signed in between launches.
- **No accidental duplicates.** Games already in your library show **In Library**, and games waiting to be imported show **In Review**.
- **Restart Steam in one click.** After you import, a banner offers to restart Steam so your new games show up.
- **A new Apps page.** Your games in a grid with their artwork and whether they're installed, including games on external drives. Press **Play** to launch a game or **Install** to download it, and open a game to manage its DLC.
- **Steam Setup.** Installing, updating and repairing now live on one page that shows at a glance whether everything is working.
- **More reliable unlocks.** Games you've added stay unlocked if Steam reconnects while it's running.
- **Works with NotProton.** See "Using macSteam+ with NotProton" above.
- **A fresh look.** Liquid Glass buttons, softer cards, a larger window and a redesigned Settings page.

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
