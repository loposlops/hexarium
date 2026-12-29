#!/bin/bash
# Hexarium Tools' payload, into out/guest:
#  - ittrust: Chestnut's guest helper that adds a root certificate to iOS's trust store through securityd
#    (GPL-2.0, from the Chestnut v0.0.16 Android release, checked against its SHA256SUMS; source in that release);
#  - tools/: all of Chestnut's guest helpers, which the on-phone preparation bakes into the system;
#  - certs/*.der: today's root certificates, Mozilla's CA list as curl publishes it, so iOS 6 trusts modern sites.
set -euo pipefail
R=$PWD; G=$R/out/guest; T=$R/out/guest-dl; rm -rf "$G" "$T"; mkdir -p "$G/certs" "$T"
REL=https://github.com/blake-lucas/Chestnut/releases/download/v0.0.16
APK=Chestnut-v0.0.16-android-arm64.apk
get(){ curl -fsSL --retry 3 --connect-timeout 20 -o "$2" "$1"; }
get "$REL/SHA256SUMS" "$T/SHA256SUMS"
get "$REL/$APK" "$T/$APK"
want=$(awk -v f="$APK" '$2==f || $2=="*"f {print $1}' "$T/SHA256SUMS")
have=$(shasum -a 256 "$T/$APK" | cut -d' ' -f1)
[ -n "$want" ] && [ "$want" = "$have" ] || { echo "Chestnut APK checksum mismatch ($have vs $want)"; exit 1; }
unzip -q -o "$T/$APK" 'assets/guest-tools/*' assets/licenses/firmwarekit/Chestnut-LICENSE -d "$T/x"
cp "$T/x/assets/guest-tools/ittrust" "$G/ittrust"; cp "$T/x/assets/licenses/firmwarekit/Chestnut-LICENSE" "$G/Chestnut-LICENSE.txt"
# every guest helper, for preparing a firmware on the phone (firmwarekit bakes them into the system it builds)
cp -R "$T/x/assets/guest-tools" "$G/tools"
echo "ittrust from Chestnut v0.0.16 (https://github.com/blake-lucas/Chestnut/releases/tag/v0.0.16), source: qemu-ios contrib/it-proxy/ittrust.c" > "$G/NOTICE.txt"
get https://curl.se/ca/cacert.pem "$T/cacert.pem"
get https://curl.se/ca/cacert.pem.sha256 "$T/cacert.sha256"
[ "$(shasum -a 256 "$T/cacert.pem" | cut -d' ' -f1)" = "$(cut -d' ' -f1 "$T/cacert.sha256")" ] || { echo "cacert.pem checksum mismatch"; exit 1; }
(cd "$T" && awk '/BEGIN CERT/{n++; f=sprintf("c%03d.pem",n); on=1} on{print > f} /END CERT/{close(f); on=0}' cacert.pem)
for p in "$T"/c*.pem; do openssl x509 -in "$p" -outform der -out "$G/certs/$(basename "$p" .pem).der"; done
echo "guest tools: ittrust $(wc -c < "$G/ittrust") bytes, $(ls "$G/certs" | wc -l | tr -d ' ') root certificates"
