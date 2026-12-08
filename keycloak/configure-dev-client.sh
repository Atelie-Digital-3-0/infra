#!/usr/bin/env bash
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
env_value() {
  local key="$1"
  awk -v key="${key}" 'index($0, key "=") == 1 { print substr($0, length(key) + 2); exit }' \
    "${repository_root}/.env" 2>/dev/null || true
}

keycloak_url="${KEYCLOAK_ADMIN_URL:-http://localhost:8180}"
realm="${KEYCLOAK_REALM:-atelie}"
admin_user="${KEYCLOAK_ADMIN:-$(env_value KEYCLOAK_ADMIN)}"
admin_password="${KEYCLOAK_ADMIN_PASSWORD:-$(env_value KEYCLOAK_ADMIN_PASSWORD)}"
admin_user="${admin_user:-admin}"
admin_password="${admin_password:-admin}"

token="$(curl --fail --silent --show-error \
  --request POST "${keycloak_url}/realms/master/protocol/openid-connect/token" \
  --header 'Content-Type: application/x-www-form-urlencoded' \
  --data-urlencode 'grant_type=password' \
  --data-urlencode 'client_id=admin-cli' \
  --data-urlencode "username=${admin_user}" \
  --data-urlencode "password=${admin_password}" | jq -er '.access_token')"

client="$(curl --fail --silent --show-error \
  --header "Authorization: Bearer ${token}" \
  "${keycloak_url}/admin/realms/${realm}/clients?clientId=atelie-web" | jq -e '.[0]')"

client_id="$(jq -r '.id' <<<"${client}")"
updated="$(jq '
  .redirectUris = ((.redirectUris + ["http://localhost/*", "http://localhost:5173/*"]) | unique) |
  .webOrigins = ((.webOrigins + ["http://localhost", "http://localhost:5173"]) | unique) |
  .attributes["post.logout.redirect.uris"] = "http://localhost/*##http://localhost:5173/*"
' <<<"${client}")"

curl --fail --silent --show-error \
  --request PUT "${keycloak_url}/admin/realms/${realm}/clients/${client_id}" \
  --header "Authorization: Bearer ${token}" \
  --header 'Content-Type: application/json' \
  --data-binary "${updated}"

echo "Cliente atelie-web configurado para acesso pelo Nginx em http://localhost."
