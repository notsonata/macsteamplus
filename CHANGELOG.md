# Changelog

Release notes for each macSteam+ version. Lines starting with "- " become the bullets in the Sparkle update window.

## 1.1.2-plus

- Cleaner app icon on macOS 26 and later: it now fills its rounded square like other apps, without a light border around it, and follows the Dock's dark, clear and tinted icon styles.

## 1.1.1-plus

- Third-party DRM indicators: games whose Steam store page lists Denuvo, other third-party DRM (such as the EA app or The Enigma Protector), or required external accounts now show badges and notices in game details, above Fetch, and in the Import review list.

## 1.1.0-plus

- Find and add games inside the app: search Steam or browse Trending (Top Sellers, Most Played, New Releases, Specials), with a page for every game showing artwork, details, tags, price, Metacritic score and screenshots.
- LuaTools built in: fetch from its free sources, or sign in with Discord or a /login code for more. You stay signed in.
- "In Library" and "In Review" badges, so you don't add a game twice.
- After an import, a banner offers to restart Steam so your new games show up.
- New Apps page: a grid of your games with install status (external drives included), Play and Install buttons, and DLC management.
- Steam Setup: installing, updating and repairing on one page, with status at a glance.
- Games you've added stay unlocked if Steam reconnects while it's running.
- Works with NotProton (see the README).
- Fresh look: Liquid Glass buttons, softer cards, a larger window and a redesigned Settings page.

## 1.0.0-plus

- First macSteam+ release, forked from macSteam 0.8.3.
- No 256-game limit on depot keys.
- Manifest request codes no longer freeze Steam (5-second timeout, failures skipped for 60 seconds).
- Parallel manifest prefetch for games with many DLC depots.
- Correct supported-build check, and this fork's own update feed.
