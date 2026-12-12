#!/bin/sh
# Regenerates the RFC 3161 test fixtures with OpenSSL 3 or later.
#
# The keys made here are throwaway TEST keys for a pretend timestamp authority. They sign
# nothing real and are committed on purpose, so the tests can make replies of their own.
# The root's key is not kept: only the TSA key is needed to answer queries.
set -eu
cd "$(dirname "$0")"
OPENSSL=${OPENSSL:-openssl}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# A pretend root, and the timestamping certificate it issues.
"$OPENSSL" req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 36500 \
  -subj "/CN=Jackdaw Test TSA Root (TEST ONLY)/O=Jackdaw Tests" \
  -addext "basicConstraints=critical,CA:TRUE" -addext "keyUsage=critical,keyCertSign,cRLSign" \
  -keyout "$work/ca.key" -out test-tsa-ca-ONLY-FOR-TESTS.pem 2>/dev/null
"$OPENSSL" req -new -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes \
  -subj "/CN=Jackdaw Test TSA (TEST ONLY)/O=Jackdaw Tests" \
  -keyout test-tsa-ONLY-FOR-TESTS.key -out "$work/tsa.csr" 2>/dev/null
printf 'basicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=critical,timeStamping\n' > "$work/ext"
"$OPENSSL" x509 -req -in "$work/tsa.csr" -CA test-tsa-ca-ONLY-FOR-TESTS.pem -CAkey "$work/ca.key" \
  -CAcreateserial -CAserial "$work/ca.srl" -days 36500 -extfile "$work/ext" -out test-tsa-ONLY-FOR-TESTS.pem 2>/dev/null

printf 'Jackdaw RFC 3161 fixture: stands in for a signed capture.\n' > data.bin
TSA_SERIAL="$work/serial"
export TSA_SERIAL
echo 01 > "$TSA_SERIAL"

# A granted reply to a query with a nonce and certReq.
"$OPENSSL" ts -query -data data.bin -sha256 -cert -out query.tsq
"$OPENSSL" ts -reply -config tsa.cnf -queryfile query.tsq -out reply.tsr 2>/dev/null
# A query in a digest the authority refuses: the reply is a rejection with no token.
"$OPENSSL" ts -query -data data.bin -sha512 -cert -out "$work/query-sha512.tsq"
"$OPENSSL" ts -reply -config tsa.cnf -queryfile "$work/query-sha512.tsq" -out reply-rejected.tsr 2>/dev/null

"$OPENSSL" ts -verify -in reply.tsr -queryfile query.tsq -CAfile test-tsa-ca-ONLY-FOR-TESTS.pem \
  -untrusted test-tsa-ONLY-FOR-TESTS.pem
