#!/bin/bash
# Make the throwaway certificates of a reliability run in DIR: one good, one untrusted, one expired, one for another host.
set -euo pipefail
umask 077
dir="$1"
mkdir -- "$dir"
cd -- "$dir"
ec=(-newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -pkeyopt ec_param_enc:named_curve -nodes)
for ca in ca stranger; do
  openssl req -x509 "${ec[@]}" -days 30 -subj "/CN=MEMO reliability $ca" -keyout "$ca.key" -out "$ca.pem" 2> /dev/null
done
leaf() { # NAME CA HOST START END SERIAL
  openssl req "${ec[@]}" -subj "/CN=$3" -keyout "$1.key" -out "$1.csr" 2> /dev/null
  mkdir "db-$1"
  touch "db-$1/index"
  printf '%02d\n' "$6" > "db-$1/serial"
  printf '[ca]\ndefault_ca=c\n[c]\ndatabase=db-%s/index\nserial=db-%s/serial\nnew_certs_dir=db-%s\ndefault_md=sha256\npolicy=p\nx509_extensions=x\n[p]\ncommonName=supplied\n[x]\nsubjectAltName=DNS:%s\n' "$1" "$1" "$1" "$3" > "db-$1/conf"
  openssl ca -batch -notext -config "db-$1/conf" -cert "$2.pem" -keyfile "$2.key" -startdate "$4" -enddate "$5" -in "$1.csr" -out "$1.pem" 2> /dev/null
}
now=$(date -u +%y%m%d%H%M%SZ) && year=$(date -u +%y)
leaf good ca '*.memo.localhost' "$now" "$((year + 2))0101000000Z" 1
leaf cert-untrusted stranger '*.memo.localhost' "$now" "$((year + 2))0101000000Z" 2
leaf cert-expired ca '*.memo.localhost' "$((year - 2))0101000000Z" "$((year - 1))0101000000Z" 3
leaf cert-wrong-host ca 'elsewhere.example' "$now" "$((year + 2))0101000000Z" 4
