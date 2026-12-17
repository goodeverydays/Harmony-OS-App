#!/usr/bin/env bash
set -euo pipefail
umask 077
config=$(realpath "$1")
ip=$2
[[ "$ip" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]]
p="$(pwd -P)/.secrets/mall-e-staging/public-edge"
[[ -s "$config" && -s "$p/nginx.conf" && -s "$p/tls/cert.pem" ]]
d(){ sudo -n docker "$@"; }
[[ "$(d inspect -f '{{.State.Running}}' mall-public-edge)" == true ]]
backup=$(mktemp -d "$p/admin-reload.XXXXXX")
cp "$p/nginx.conf" "$backup/nginx.conf"
# Use the CA already served by this existing, independently verified pilot.
awk '/BEGIN CERTIFICATE/{buf=""} {buf=buf $0 ORS} /END CERTIFICATE/{last=buf} END{printf "%s",last}' \
  "$p/tls/cert.pem" > "$backup/ca.pem"
openssl x509 -in "$backup/ca.pem" -noout >/dev/null
rollback(){
  cat "$backup/nginx.conf" > "$p/nginx.conf"
  d exec mall-public-edge nginx -s reload >/dev/null 2>&1 || true
  echo "Update failed; restored prior nginx configuration" >&2
}
trap rollback EXIT
# nginx.conf is an individual bind mount: keep the existing inode.
cat "$config" > "$p/nginx.conf"
d exec mall-public-edge nginx -t
d exec mall-public-edge nginx -s reload
sleep 1
check(){
  local path=$1; shift
  curl --noproxy '*' --cacert "$backup/ca.pem" --max-time 8 \
    --connect-to "$ip:19443:127.0.0.1:19443" -sS -o /dev/null -w '%{http_code}' \
    "$@" "https://$ip:19443$path"
}
[[ $(check /api/v1/products) == 200 ]]
[[ $(check /api/v1/admin/me) == 401 ]]
[[ $(check /api/v1/admin/orders/3) == 401 ]]
[[ $(check /api/v1/auth/admin/login -H 'Content-Type: application/json' -d '{}') == 400 ]]
[[ $(check /api/v1/auth/admin/register -H 'Content-Type: application/json' -d '{}') == 404 ]]
trap - EXIT
echo 'CATALOG_200; ADMIN_API_REQUIRES_LOGIN_401; ADMIN_LOGIN_ROUTE_OK; ADMIN_SIGNUP_PRIVATE_404'
