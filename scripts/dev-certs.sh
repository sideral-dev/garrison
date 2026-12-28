#!/bin/sh
# Generates local-only certificates and secrets for the compose stack.
# Output: deploy/compose/.generated/ (git-ignored). Safe to re-run; FORCE=1 regenerates.
set -eu

out="$(cd "$(dirname "$0")/.." && pwd)/deploy/compose/.generated"

if [ "${FORCE:-0}" = "1" ]; then
  rm -rf "$out"
fi

# GlitchTip's own secrets. Written on their own, so a folder generated before GlitchTip
# joined the stack gets them without everything else changing.
glitchtip_secrets() {
  [ -f "$out/glitchtip.env" ] && [ -f "$out/glitchtip-password" ] && [ -f "$out/glitchtip-api-token" ] && return 0
  printf 'SECRET_KEY=%s\n' "$(openssl rand -hex 32)" > "$out/glitchtip.env"
  openssl rand -hex 16 > "$out/glitchtip-password"
  openssl rand -hex 32 > "$out/glitchtip-api-token"
  chmod 600 "$out/glitchtip.env"
  chmod 644 "$out/glitchtip-password" "$out/glitchtip-api-token"
}

if [ -f "$out/.complete" ]; then
  glitchtip_secrets
  exit 0
fi

command -v openssl >/dev/null 2>&1 || { echo "openssl is required" >&2; exit 1; }

rm -rf "$out"
mkdir -p "$out"
umask 077

# Local certificate authority (P-384, matching Chrome's post-2027 CA policy and Go
# no256ecc). Clients trust ca.crt, never the system store.
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-384 -nodes \
  -keyout "$out/ca.key" -out "$out/ca.crt" -days 825 \
  -subj "/CN=garrison local dev CA" \
  -addext "basicConstraints=critical,CA:TRUE,pathlen:0" \
  -addext "keyUsage=critical,keyCertSign,cRLSign" 2>/dev/null

# Authelia server certificate.
openssl req -newkey ec -pkeyopt ec_paramgen_curve:P-384 -nodes \
  -keyout "$out/authelia.key" -out "$out/authelia.csr" \
  -subj "/CN=authelia.localhost" 2>/dev/null
cat > "$out/authelia.ext" <<EXT
basicConstraints=critical,CA:FALSE
keyUsage=critical,digitalSignature
extendedKeyUsage=serverAuth
subjectAltName=DNS:authelia.localhost,DNS:localhost,IP:127.0.0.1
EXT
openssl x509 -req -in "$out/authelia.csr" -CA "$out/ca.crt" -CAkey "$out/ca.key" \
  -CAcreateserial -out "$out/authelia.crt" -days 397 -extfile "$out/authelia.ext" 2>/dev/null
rm -f "$out/authelia.csr" "$out/authelia.ext" "$out/ca.srl"

# Authelia secrets.
for name in session-secret storage-encryption-key reset-password-jwt-secret oidc-hmac-secret; do
  openssl rand -hex 48 > "$out/authelia-$name"
done
openssl genrsa -out "$out/authelia-oidc-jwks.pem" 2048 2>/dev/null

glitchtip_secrets

# The containers run as other users; keep ca.key and glitchtip.env owner-only (0600)
# and expose only the specific files mounted into containers.
chmod 644 "$out/ca.crt" "$out/authelia.crt" "$out/authelia.key" "$out"/authelia-*
chmod 600 "$out/ca.key" "$out/glitchtip.env"
chmod 755 "$out"
touch "$out/.complete"
echo "generated local certificates and secrets in deploy/compose/.generated/"
