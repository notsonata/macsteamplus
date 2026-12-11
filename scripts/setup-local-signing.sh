#!/bin/bash
# One-time setup for local builds: a self-signed code-signing identity in its own
# keychain file, which macsteam-app/make_app.sh uses when it exists.
#
# Why: an ad-hoc signature changes with every build, so macOS treats each rebuild
# as a new app and asks again for Keychain access (the LuaTools session) and for
# access to removable volumes (a Steam library on an external drive). A stable
# identity keeps those answers across rebuilds.
#
# It creates ~/Library/Application Support/macSteam-dev/ and touches nothing in
# the login keychain or your trust settings. Releases stay ad hoc (release.sh
# sets MACSTEAM_ADHOC=1). To undo: delete that folder.
set -euo pipefail

DIR="$HOME/Library/Application Support/macSteam-dev"
KEYCHAIN="$DIR/signing.keychain-db"
PASSFILE="$DIR/signing.pass"
NAME="macSteam+ Local Signing"

if [ -f "$KEYCHAIN" ] && [ -f "$PASSFILE" ]; then
    echo "Already set up: $KEYCHAIN"
    exit 0
fi

mkdir -p "$DIR"
chmod 700 "$DIR"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
umask 077

KC_PASS=$(/usr/bin/openssl rand -hex 24)
P12_PASS=$(/usr/bin/openssl rand -hex 16)
printf '%s' "$KC_PASS" > "$PASSFILE"

cat > "$TMP/cert.cnf" <<EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
EOF

/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
    -keyout "$TMP/key.pem" -out "$TMP/cert.pem" -config "$TMP/cert.cnf" 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
    -out "$TMP/id.p12" -passout "pass:$P12_PASS" -name "$NAME"

# create-keychain can add the new keychain to the search list; put the list back.
SEARCH_LIST=()
while IFS= read -r line; do
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%\"}"; line="${line#\"}"
    [ -n "$line" ] && SEARCH_LIST+=("$line")
done < <(security list-keychains -d user)

security create-keychain -p "$KC_PASS" "$KEYCHAIN"
security list-keychains -d user -s "${SEARCH_LIST[@]}"
security set-keychain-settings "$KEYCHAIN"          # no auto-lock timeout
security unlock-keychain -p "$KC_PASS" "$KEYCHAIN"
security import "$TMP/id.p12" -k "$KEYCHAIN" -P "$P12_PASS" -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple: -s -k "$KC_PASS" "$KEYCHAIN" >/dev/null

echo "Created \"$NAME\" in $KEYCHAIN"
echo "make_app.sh will now sign local builds with it."
