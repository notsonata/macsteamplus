#!/bin/bash
# Build, package and Sparkle-sign a macSteam+ release, and add it to appcast.xml.
#
#   scripts/release.sh <version> [--notes FILE] [--publish]
#
#   <version>   e.g. 1.0.1-plus. A new version bumps MACSTEAM_BUILD by one;
#               re-running with the current version rebuilds without bumping.
#   --notes     Markdown release notes. "- " lines become the appcast's bullets.
#   --publish   Commit version.h + appcast.xml, push to $RELEASE_REMOTE (default
#               "fork", or "origin" in CI), and create the GitHub release.
#
# Signing key (EdDSA, Sparkle):
#   SPARKLE_ED_PRIVATE_KEY set  -> used directly (CI; GitHub secret)
#   otherwise                   -> Keychain account $SPARKLE_ACCOUNT (default macsteamplus)
set -euo pipefail

REPO="${RELEASE_REPO:-notsonata/macsteamplus}"
SPARKLE_ACCOUNT="${SPARKLE_ACCOUNT:-macsteamplus}"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

VERSION=""
NOTES_FILE=""
PUBLISH=0
while [ $# -gt 0 ]; do
    case "$1" in
        --notes)   NOTES_FILE="$2"; shift 2 ;;
        --publish) PUBLISH=1; shift ;;
        -h|--help) sed -n '2,16p' "$0"; exit 0 ;;
        -*)        echo "unknown option: $1" >&2; exit 1 ;;
        *)         VERSION="$1"; shift ;;
    esac
done
[ -n "$VERSION" ] || { echo "usage: scripts/release.sh <version> [--notes FILE] [--publish]" >&2; exit 1; }
[ -z "$NOTES_FILE" ] || [ -f "$NOTES_FILE" ] || { echo "notes file not found: $NOTES_FILE" >&2; exit 1; }

if [ "$PUBLISH" = 1 ]; then
    if [ -n "$(git status --porcelain)" ]; then
        echo "error: working tree not clean; commit or stash first" >&2
        exit 1
    fi
    if gh release view "v$VERSION" -R "$REPO" >/dev/null 2>&1; then
        echo "error: release v$VERSION already exists on $REPO" >&2
        exit 1
    fi
fi

# --- version ---------------------------------------------------------------
CUR_VERSION=$(sed -n 's/.*MACSTEAM_VERSION[[:space:]]*"\(.*\)".*/\1/p' src/version.h)
CUR_BUILD=$(sed -n 's/.*MACSTEAM_BUILD[[:space:]]*\([0-9][0-9]*\).*/\1/p' src/version.h)
if [ "$VERSION" != "$CUR_VERSION" ]; then
    BUILD=$((CUR_BUILD + 1))
    sed -i '' -e "s/^#define MACSTEAM_VERSION .*/#define MACSTEAM_VERSION \"$VERSION\"/" \
              -e "s/^#define MACSTEAM_BUILD\([[:space:]]*\)[0-9][0-9]*/#define MACSTEAM_BUILD\1$BUILD/" src/version.h
    echo "[release] version $CUR_VERSION ($CUR_BUILD) -> $VERSION ($BUILD)"
else
    BUILD=$CUR_BUILD
    echo "[release] rebuilding $VERSION ($BUILD)"
fi

# --- build -----------------------------------------------------------------
make rebuild
# Releases stay ad hoc even on a machine with the local signing identity.
(cd macsteam-app && MACSTEAM_ADHOC=1 bash make_app.sh)

APP="macsteam-app/macSteam+.app"
PLIST="$APP/Contents/Info.plist"
[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST")" = "$VERSION" ] || { echo "error: app version mismatch" >&2; exit 1; }
[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$PLIST")" = "$BUILD" ] || { echo "error: app build mismatch" >&2; exit 1; }
codesign --verify --deep "$APP"

# --- package ---------------------------------------------------------------
mkdir -p release
DMG="release/macSteam-$VERSION.dmg"
rm -f "$DMG"
hdiutil create -volname "macSteam+" -srcfolder "$APP" -ov -format UDZO "$DMG" >/dev/null
echo "[release] packaged $DMG"

# --- sign ------------------------------------------------------------------
SIGN_UPDATE="macsteam-app/.build/artifacts/sparkle/Sparkle/bin/sign_update"
[ -x "$SIGN_UPDATE" ] || { echo "error: $SIGN_UPDATE missing (run make_app.sh first)" >&2; exit 1; }

if [ -n "${SPARKLE_ED_PRIVATE_KEY:-}" ]; then
    SIG_ATTRS=$(printf '%s' "$SPARKLE_ED_PRIVATE_KEY" | "$SIGN_UPDATE" --ed-key-file - "$DMG")
else
    SIG_ATTRS=$("$SIGN_UPDATE" --account "$SPARKLE_ACCOUNT" "$DMG")
fi
ED_SIG=$(printf '%s' "$SIG_ATTRS" | sed -n 's/.*sparkle:edSignature="\([^"]*\)".*/\1/p')
LENGTH=$(stat -f %z "$DMG")
[ -n "$ED_SIG" ] || { echo "error: signing failed: $SIG_ATTRS" >&2; exit 1; }

# Check the signature, and that the signing key matches the app's SUPublicEDKey
# (otherwise installed copies would reject the update).
PUBKEY=$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$PLIST")
if [ -n "${SPARKLE_ED_PRIVATE_KEY:-}" ]; then
    printf '%s' "$SPARKLE_ED_PRIVATE_KEY" | "$SIGN_UPDATE" --verify --ed-key-file - "$DMG" "$ED_SIG" >/dev/null
    if [ -n "${SPARKLE_ED_PUBLIC_KEY:-}" ] && [ "$SPARKLE_ED_PUBLIC_KEY" != "$PUBKEY" ]; then
        echo "error: SPARKLE_ED_PUBLIC_KEY does not match the app's SUPublicEDKey" >&2; exit 1
    fi
else
    "$SIGN_UPDATE" --verify --account "$SPARKLE_ACCOUNT" "$DMG" "$ED_SIG" >/dev/null
    KEYCHAIN_PUB=$(macsteam-app/.build/artifacts/sparkle/Sparkle/bin/generate_keys --account "$SPARKLE_ACCOUNT" -p)
    if [ "$KEYCHAIN_PUB" != "$PUBKEY" ]; then
        echo "error: Keychain key '$SPARKLE_ACCOUNT' ($KEYCHAIN_PUB) does not match the app's SUPublicEDKey ($PUBKEY)" >&2
        exit 1
    fi
fi
echo "[release] signed ($LENGTH bytes)"

# --- appcast ---------------------------------------------------------------
python3 -I - appcast.xml "$VERSION" "$BUILD" "$ED_SIG" "$LENGTH" "$REPO" "${NOTES_FILE:-}" <<'EOF'
import html, re, sys
from email.utils import formatdate
path, version, build, sig, length, repo, notes_file = sys.argv[1:8]

bullets, text = [], ""
if notes_file:
    for line in open(notes_file, encoding="utf-8"):
        m = re.match(r"\s*[-*]\s+(.*)", line)
        if m:
            item = re.sub(r"\*\*(.+?)\*\*", r"\1", m.group(1)).strip()
            bullets.append(html.escape(item))
    if not bullets:
        text = html.escape(open(notes_file, encoding="utf-8").read().strip())
desc = "<ul>" + "".join(f"<li>{b}</li>" for b in bullets) + "</ul>" if bullets else (text or f"macSteam+ {html.escape(version)}")

item = f"""    <item>
      <title>Version {version}</title>
      <pubDate>{formatdate(usegmt=True)}</pubDate>
      <sparkle:version>{build}</sparkle:version>
      <sparkle:shortVersionString>{version}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>13.0</sparkle:minimumSystemVersion>
      <description><![CDATA[{desc}]]></description>
      <enclosure url="https://github.com/{repo}/releases/download/v{version}/macSteam-{version}.dmg"
                 type="application/octet-stream"
                 sparkle:edSignature="{sig}"
                 length="{length}" />
    </item>
"""
s = open(path, encoding="utf-8").read()
# Replace an existing entry for this version (re-run), else add on top.
s = re.sub(r"    <item>\s*<title>Version " + re.escape(version) + r"</title>.*?</item>\n", "", s, flags=re.S)
anchor = "    <language>en</language>\n"
if anchor not in s:
    sys.exit("appcast.xml: missing <language> anchor")
s = s.replace(anchor, anchor + item, 1)
open(path, "w", encoding="utf-8").write(s)
EOF
xmllint --noout appcast.xml
echo "[release] appcast.xml updated"

# --- publish ---------------------------------------------------------------
if [ "$PUBLISH" = 1 ]; then
    REMOTE="${RELEASE_REMOTE:-fork}"
    git add src/version.h appcast.xml
    git commit -q -m "chore(release): $VERSION"
    git push "$REMOTE" HEAD:main
    NOTES_ARGS=(--notes "macSteam+ $VERSION")
    [ -n "$NOTES_FILE" ] && NOTES_ARGS=(--notes-file "$NOTES_FILE")
    gh release create "v$VERSION" "$DMG" -R "$REPO" --target "$(git rev-parse HEAD)" \
        --title "macSteam+ $VERSION" "${NOTES_ARGS[@]}"
    echo "[release] published v$VERSION"
else
    echo "[release] done. Review, commit src/version.h + appcast.xml, push, then:"
    echo "          gh release create v$VERSION $DMG -R $REPO --title \"macSteam+ $VERSION\""
fi
