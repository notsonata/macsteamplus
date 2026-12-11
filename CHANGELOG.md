# Changelog

Release notes for each macSteam+ version. Lines starting with "- " become the bullets in the Sparkle update window.

## 1.1.0-plus

- Import Apps redesigned: search, Trending (Top Sellers, Most Played, New Releases, Specials) and file drop on one page, with an in-place game preview (art, tags, price, Metacritic, full description, screenshot viewer).
- LuaTools sign-in with Discord or a /login code, stored in the Keychain and renewed automatically. Fetches that return a bare .lua now import too.
- "In Library" and "In Review" badges, so you don't fetch a game twice by accident.
- After an import, a banner offers to restart Steam cleanly so the new games show up.
- Apps page: a card grid with install state (external drives included) and a Play button that launches the game through Steam.
- Steam Setup: Install and Repair combined into one page with a status card, an activity log and maintenance actions.
- Imported games stay owned when Steam reconnects mid-session.
- NotProton coexistence (see the README).
- Liquid Glass buttons, soft cards, a larger default window and a cleaner Settings page.

## 1.0.0-plus

- First macSteam+ release, forked from macSteam 0.8.3.
- No 256-game limit on depot keys.
- Manifest request codes no longer freeze Steam (5-second timeout, failures skipped for 60 seconds).
- Parallel manifest prefetch for games with many DLC depots.
- Correct supported-build check, and this fork's own update feed.
