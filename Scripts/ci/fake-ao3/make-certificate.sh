#!/bin/sh
# Makes a certificate authority that lives for this run only, and AO3's names signed by it.
#
#   make-certificate.sh <empty directory>
#
# The authority is trusted by the run's own simulator and by nothing else (simctl keychain add-root-cert).
set -eu
cd "$1"
# A config file and not -addext, which the Mac's own openssl (LibreSSL) may not know.
cat > ca.cnf <<'X'
[req]
distinguished_name=name
x509_extensions=authority
prompt=no
[name]
CN=Kudos CI made-up authority
[authority]
basicConstraints=critical,CA:TRUE
keyUsage=critical,keyCertSign,cRLSign
subjectKeyIdentifier=hash
X
openssl req -x509 -newkey rsa:2048 -nodes -sha256 -days 2 -keyout ca.key -out ca.pem -config ca.cnf 2> /dev/null
openssl req -newkey rsa:2048 -nodes -sha256 -keyout leaf.key -out leaf.csr -subj "/CN=archiveofourown.org" 2> /dev/null
cat > leaf.ext <<'X'
basicConstraints=CA:FALSE
keyUsage=digitalSignature,keyEncipherment
extendedKeyUsage=serverAuth
subjectAltName=DNS:archiveofourown.org,DNS:*.archiveofourown.org,DNS:ao3.org
X
openssl x509 -req -sha256 -days 2 -in leaf.csr -CA ca.pem -CAkey ca.key -CAcreateserial -extfile leaf.ext \
  -out leaf.pem 2> /dev/null
rm -f ca.key ca.cnf ca.srl leaf.csr leaf.ext
