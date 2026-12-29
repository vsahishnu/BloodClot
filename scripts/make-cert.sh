#!/usr/bin/env bash
# Makes the self-signed certificate "BloodStain" in your login keychain, once. macOS ties the screen
# recording permission to the signature, so with it the permission outlives a rebuild.
# To undo: delete "BloodStain" in Keychain Access.
set -euo pipefail
name=BloodStain
if security find-identity -p codesigning | grep -q "\"$name\""; then
  echo "The certificate $name is already there."
  exit 0
fi
dir="$(mktemp -d)"
trap 'rm -rf "$dir"' EXIT
pass="$(/usr/bin/openssl rand -hex 16)"
cat > "$dir/req.cnf" <<CNF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $name
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CNF
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$dir/req.cnf" -keyout "$dir/key.pem" -out "$dir/cert.pem" 2>/dev/null
/usr/bin/openssl pkcs12 -export -name "$name" -inkey "$dir/key.pem" -in "$dir/cert.pem" -out "$dir/id.p12" -passout "pass:$pass"
security import "$dir/id.p12" -k "$HOME/Library/Keychains/login.keychain-db" -P "$pass" -T /usr/bin/codesign
echo "Made the certificate $name."
