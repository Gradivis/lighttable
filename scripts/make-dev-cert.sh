#!/bin/bash
# NO LONGER USED FOR BUILDS: builds are signed with the Team-ID identity
# "Apple Development: info@gradivis.com", because a self-signed certificate has no Team ID and the Keychain
# then partitions items by cdhash. Kept as history only.
#
# Combined pass B: makes the one self-signed code-signing certificate every LightTable
# build is signed with, "LightTable Local Signing", in the login keychain. Run it once, by hand, before the next build:
#
#   scripts/make-dev-cert.sh
#
# Why: an ad-hoc signed app ("-") is a different app to the Keychain after every rebuild (its access list names the
# exact build), so macOS asks for the Keychain password on every launch of a new build. Signed with one certificate,
# the app's designated requirement names the certificate instead, and stays the same across rebuilds.
#
# It asks macOS for your login password once (to trust the certificate for code signing, in your own trust settings
# only; nothing system-wide, no administrator rights). Afterwards, at the first launch of the newly signed LightTable,
# the Keychain asks once more for the gallery-credentials item: choose Always Allow. If a build asks "codesign wants to
# sign using key", also Always Allow.
#
# Run again: when the certificate is already in a keychain and trusted, it changes nothing; when it is there but not
# trusted for code signing (the trust step was cancelled), it asks for the trust again. It never removes or replaces
# anything in the keychain. Its working files are in a fresh private temporary folder, removed at the end.
#
# The .p12's password is random, single-use and protects only a file in that folder: openssl reads it from the
# environment; `security import` can only take it as an argument (-P), so for that one command it is visible to `ps`
# on this Mac. Nothing else secret is ever on a command line.
set -euo pipefail

NAME="LightTable Local Signing"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"
OPENSSL=/usr/bin/openssl

work="$(mktemp -d -t lighttable-cert)"
chmod 700 "$work"
cleanup() { rm -f "$work/key.pem" "$work/cert.pem" "$work/identity.p12" "$work/openssl.cnf"; rmdir "$work" 2>/dev/null || true; }
trap cleanup EXIT

# Valid (trusted) code-signing identities only, in every keychain of the search list.
trusted() { security find-identity -v -p codesigning | grep -q "$NAME"; }

trust() {
    echo "Trusting it for code signing (macOS asks for your login password)..."
    security add-trusted-cert -r trustRoot -p codeSign -k "$KEYCHAIN" "$work/cert.pem"
}

# Any keychain in the search list, as install-mac.sh and release-install.sh look.
if security find-certificate -c "$NAME" >/dev/null 2>&1; then
    if trusted; then
        echo "\"$NAME\" is already there and trusted for code signing; nothing to do."
        exit 0
    fi
    echo "\"$NAME\" is there but not trusted for code signing yet."
    security find-certificate -c "$NAME" -p > "$work/cert.pem"
    trust
    trusted || { echo "error: \"$NAME\" is still not a valid code-signing identity" >&2; exit 1; }
    echo "Done."
    exit 0
fi

cat > "$work/openssl.cnf" <<EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
subjectKeyIdentifier = hash
EOF

echo "Making the certificate (RSA 2048, ten years)..."
"$OPENSSL" req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$work/openssl.cnf" -keyout "$work/key.pem" -out "$work/cert.pem" 2>/dev/null
chmod 600 "$work/key.pem"
LT_P12_PASS="$("$OPENSSL" rand -hex 16)"
export LT_P12_PASS
"$OPENSSL" pkcs12 -export -inkey "$work/key.pem" -in "$work/cert.pem" -name "$NAME" -out "$work/identity.p12" -passout env:LT_P12_PASS
chmod 600 "$work/identity.p12"

echo "Adding it to the login keychain (codesign may use the key)..."
security import "$work/identity.p12" -k "$KEYCHAIN" -P "$LT_P12_PASS" -T /usr/bin/codesign -f pkcs12
unset LT_P12_PASS

trust

echo
trusted || { echo "error: \"$NAME\" is not listed as a valid code-signing identity" >&2; exit 1; }
security find-identity -v -p codesigning | grep "$NAME"
echo
echo "Done. Build LightTable as usual; at the first launch of the new build, choose Always Allow when the Keychain asks."
