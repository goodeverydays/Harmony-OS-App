#!/usr/bin/env bash
set -euo pipefail
umask 077
root=$(pwd -P)
ip=$1
conf=$(realpath "$2")
port=19443
[[ "$ip" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]]
[[ -s "$conf" && -s delivery/compose.yaml && -s compose.yaml ]]
s="$root/.secrets/mall-e-staging"
p="$s/public-edge"
rules=mall-public-rules
edge=mall-public-edge
[[ -s "$s/compose-paths.env" && ! -e "$p" ]] || { echo "Missing staging or public setup already exists"; exit 1; }
if ss -lntH | awk '$4 ~ /:19443$/ {found=1} END {exit !found}'; then echo "TCP 19443 is in use"; exit 1; fi
mem=$(awk '/^MemAvailable:/ {print $2}' /proc/meminfo)
[[ "$mem" -ge 524288 ]] || { echo "Need 512 MiB available; no changes made"; exit 1; }
d(){ sudo -n docker "$@"; }
for name in "$rules" "$edge"; do
  if d container inspect "$name" >/dev/null 2>&1; then echo "Container already exists: $name"; exit 1; fi
done
d network inspect mall-e-staging_local mall-e-staging_private >/dev/null
curl --noproxy "*" --cacert "$s/tls/cert.pem" -fsS -o /dev/null https://127.0.0.1:18443/readyz
d pull nginx:stable-alpine
image=$(d image inspect --format "{{.Id}}" nginx:stable-alpine)
mkdir -p "$p/tls"
cp -- "$conf" "$p/nginx.conf"
openssl req -x509 -nodes -newkey rsa:3072 -days 30 -subj "/CN=$ip" \
  -addext "subjectAltName=IP:$ip" -addext "basicConstraints=critical,CA:TRUE" \
  -addext "keyUsage=digitalSignature,keyEncipherment,keyCertSign" -addext "extendedKeyUsage=serverAuth" \
  -keyout "$p/tls/key.pem" -out "$p/tls/cert.pem" 2>"$p/cert-generation.log"
chmod 600 "$p/tls/key.pem"
cleanup(){
  if [[ -n "$edge_created" ]]; then d stop "$edge" >/dev/null 2>&1 || true; fi
  if [[ -n "$rules_created" ]]; then d stop "$rules" >/dev/null 2>&1 || true; fi
}
rules_created= edge_created=
trap cleanup EXIT
d compose -p mall-e-staging --env-file "$s/.env" --env-file "$s/compose-paths.env" \
  -f compose.yaml -f delivery/compose.yaml run -d --no-deps --name "$rules" \
  -e GUIDE_AI_ENABLED=false -e GOMEMLIMIT=72MiB api >/dev/null
rules_created=1
d update --memory 112m --memory-swap 112m "$rules" >/dev/null
# Validate the dedicated edge in a disposable container without published ports.
mounts=(--read-only --tmpfs /tmp:rw,noexec,nosuid,size=16m --security-opt no-new-privileges \
  --memory 64m --memory-swap 64m -v "$p/nginx.conf:/etc/nginx/nginx.conf:ro" -v "$p/tls:/tls:ro" --entrypoint nginx)
d run --rm --network mall-e-staging_private "${mounts[@]}" "$image" -t
d create --name "$edge" --network mall-e-staging_local -p "0.0.0.0:$port:8443" \
  "${mounts[@]}" "$image" -g "daemon off;" >/dev/null
edge_created=1
d network connect mall-e-staging_private "$edge"
d start "$edge" >/dev/null
check(){
  curl --noproxy "*" --cacert "$p/tls/cert.pem" --max-time 8 \
    --connect-to "$ip:$port:127.0.0.1:$port" -sS -o /dev/null -w "%{http_code}" "https://$ip:$port$1"
}
for i in {1..10}; do
  code=$(check /api/v1/products) || true; [[ "$code" == 200 ]] && break; sleep 1
done
[[ "$code" == 200 && $(check /api/v1/admin/orders/3) == 404 && \
   $(check /api/v1/auth/admin/login) == 404 && $(check /) == 404 ]]
d update --restart unless-stopped "$edge" "$rules" >/dev/null
trap - EXIT
echo "HTTPS=$ip:$port; CATALOG_200; ADMIN_404"
openssl x509 -in "$p/tls/cert.pem" -noout -fingerprint -sha256 -enddate
echo "Share only $p/tls/cert.pem with the app build maintainer; never share key.pem."
