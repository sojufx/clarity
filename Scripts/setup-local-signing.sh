#!/bin/zsh
# One-time, per-developer identity. Keychain UI may ask you to authorize import/trust.
set -euo pipefail
IDENTITY="Clarity Local Signing"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"
EXISTING="$(security find-identity -v -p codesigning "$KEYCHAIN" | awk '/"Clarity Local Signing"$/ {print $2; exit}')"
if [[ -n "$EXISTING" ]]; then
  echo "$IDENTITY already available ($EXISTING). No changes made."
  exit 0
fi
if security find-certificate -c "$IDENTITY" "$KEYCHAIN" >/dev/null 2>&1; then
  echo "$IDENTITY already has a certificate but no valid identity. Restore its private key or check its code-signing trust in Keychain Access; refusing to replace it." >&2
  exit 1
fi
umask 077
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/clarity-signing.XXXXXX")"
trap 'rm -rf "$WORK_DIR"' EXIT
cat > "$WORK_DIR/certificate.cnf" <<'CONFIG'
[req]
distinguished_name = name
x509_extensions = signing
prompt = no
[name]
CN = Clarity Local Signing
[signing]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
subjectKeyIdentifier = hash
CONFIG
/usr/bin/openssl req -new -newkey rsa:3072 -nodes -x509 -sha256 -days 3650 \
  -config "$WORK_DIR/certificate.cnf" -keyout "$WORK_DIR/key.pem" -out "$WORK_DIR/certificate.pem" 2>/dev/null
# A random transport password avoids empty-password PKCS#12 import incompatibilities.
TRANSPORT_PASSWORD="$(/usr/bin/openssl rand -hex 24)"
printf '%s' "$TRANSPORT_PASSWORD" > "$WORK_DIR/password"
/usr/bin/openssl pkcs12 -export -name "$IDENTITY" -inkey "$WORK_DIR/key.pem" \
  -in "$WORK_DIR/certificate.pem" -out "$WORK_DIR/identity.p12" -passout "file:$WORK_DIR/password" \
  -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1
security import "$WORK_DIR/identity.p12" -k "$KEYCHAIN" -P "$TRANSPORT_PASSWORD" -T /usr/bin/codesign
unset TRANSPORT_PASSWORD
# Trust only for code signing, in this user's trust settings (no sudo/system trust).
security add-trusted-cert -r trustRoot -p codeSign -k "$KEYCHAIN" "$WORK_DIR/certificate.pem"
if ! security find-identity -v -p codesigning "$KEYCHAIN" | /usr/bin/grep -q '"Clarity Local Signing"$'; then
  echo "Import completed but identity is not usable. Check code-signing trust in Keychain Access; do not generate a replacement." >&2
  exit 1
fi
echo "Created $IDENTITY. Back up the certificate AND private key as an encrypted .p12 in Keychain Access before distributing builds."
