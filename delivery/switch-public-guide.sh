#!/usr/bin/env bash
# Switch only the existing HTTPS pilot's guide upstream; leave ports and secrets alone.
set -euo pipefail
umask 077
mode=${1:-enable}
[[ "$mode" == enable || "$mode" == disable ]] || { echo 'Usage: bash switch-public-guide.sh [enable|disable]' >&2; exit 2; }
ip=47.115.223.178
p="$(pwd -P)/.secrets/mall-e-staging/public-edge"
conf="$p/nginx.conf"
[[ -s "$conf" && -s "$p/tls/cert.pem" ]] || { echo 'Run from the deployed HarmonyOS-App directory.' >&2; exit 1; }
d(){ sudo -n docker "$@"; }
exec 9>"$p/guide-switch.lock"
flock -n 9 || { echo 'Another guide switch is in progress.' >&2; exit 1; }
[[ "$(d inspect -f '{{.State.Running}}' mall-public-edge)" == true ]]
if [[ "$mode" == enable ]]; then
  [[ "$(d inspect -f '{{.State.Health.Status}}' mall-e-staging-api-1)" == healthy ]]
  # Check the selected mode using the deployed binary's real validators.
  # This is read-only and neither prints keys nor calls the provider.
  if ! d exec mall-e-staging-api-1 /api guide-config-check; then
    echo 'Deploy an API with a valid guide model configuration before switching the guide route; no changes made.' >&2
    exit 1
  fi
else
  [[ "$(d inspect -f '{{.State.Running}}' mall-public-rules)" == true ]]
fi
backup=$(mktemp -d "$p/guide-switch.XXXXXX")
cp -- "$conf" "$backup/nginx.conf"
awk '/BEGIN CERTIFICATE/{buf=""} {buf=buf $0 ORS} /END CERTIFICATE/{last=buf} END{printf "%s",last}' \
  "$p/tls/cert.pem" > "$backup/ca.pem"
[[ $(openssl x509 -in "$backup/ca.pem" -noout -fingerprint -sha256 | cut -d= -f2 | tr -d :) == 66342DFD229A1AE1412B8ABDADBDEA7FBBFA128EFCA65A82F6EFF0F51E8D9CC9 ]]
python3 - "$backup" "$mode" <<'PY'
from pathlib import Path
import re, sys
p = Path(sys.argv[1])
s = (p / 'nginx.conf').read_text(encoding='utf-8')
rule = re.compile(r'(?m)(^[ \t]*location ~ \^/api/v1/buyer/guide/\?\$ \{[^{}]*)(\})')
blocks = list(rule.finditer(s))
if len(blocks) != 1:
    sys.exit('Unexpected guide location; no changes made')
block = blocks[0]
b = block.group(1)
required = (
    'limit_req zone=guide burst=2 nodelay;',
    'limit_req zone=guide_total burst=4 nodelay;',
)
zones = (
    'limit_req_zone $binary_remote_addr zone=guide:1m rate=4r/m;',
    'limit_req_zone $server_name zone=guide_total:1m rate=20r/m;',
)
if not all(x in b for x in required) or not all(x in s for x in zones):
    sys.exit('Guide rate limits differ; no changes made')
target = 'mall_backend' if sys.argv[2] == 'enable' else 'mall_public_rules'
source = re.compile(r'(?m)(^[ \t]*proxy_pass http://)mall_(?:backend|public_rules)(;[ \t]*$)')
updated, n = source.subn(lambda m: m.group(1) + target + m.group(2), b)
if n != 1:
    sys.exit('Unexpected guide upstream; no changes made')
updated = updated.replace(
    '# Replace client request with the same query on a dedicated rules-only API instance.',
    '# Buyer authentication and semantic fallback are enforced by the selected API.'
)
(p / 'next.conf').write_text(s[:block.start(1)] + updated + s[block.end(1):], encoding='utf-8')
PY
rollback(){
  trap - EXIT
  cat -- "$backup/nginx.conf" > "$conf"
  if d exec mall-public-edge nginx -t && d exec mall-public-edge nginx -s reload; then
    echo 'PUBLIC_GUIDE_SWITCH_FAILED; PRIOR_CONFIG_RESTORED' >&2
  else
    echo 'PUBLIC_GUIDE_SWITCH_FAILED; CHECK_NGINX_RELOAD' >&2
  fi
}
trap rollback EXIT
cat -- "$backup/next.conf" > "$conf"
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
[[ $(check /api/v1/buyer/guide -H 'Content-Type: application/json' -d '{"semantic":true,"query":"mouse"}') == 401 ]]
[[ $(check /api/v1/admin/me) == 401 ]]
[[ $(check /api/v1/auth/admin/register -H 'Content-Type: application/json' -d '{}') == 404 ]]
trap - EXIT
if [[ "$mode" == enable ]]; then
  echo 'PUBLIC_AI_ROUTE_READY; CATALOG_200; BUYER_LOGIN_REQUIRED_401; ADMIN_SIGNUP_PRIVATE_404'
else
  echo 'PUBLIC_RULES_ROUTE_READY; CATALOG_200; BUYER_LOGIN_REQUIRED_401; ADMIN_SIGNUP_PRIVATE_404'
fi
