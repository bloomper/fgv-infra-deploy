#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
set -a
. ./.env
set +a

kcadm() { docker compose exec -T keycloak-server /opt/keycloak/bin/kcadm.sh "$@"; }
client_uuid() { kcadm get clients -r "$KEYCLOAK_REALM" -q clientId="$1" --fields id --format csv --noquotes | tr -d '\r'; }

kcadm config credentials \
  --server http://localhost:8080/auth \
  --realm master \
  --user "$KEYCLOAK_ADMIN" \
  --password "$(cat secrets/KEYCLOAK_ADMIN_PASSWORD)"

for secret in secrets/clients/*; do
  client=$(basename "$secret")
  uuid=$(client_uuid "$client")
  if [[ -z "$uuid" ]]; then
    echo "skipped $client secret: the realm has no such client, so KEYCLOAK_IMAGE is older than the realm needs"
    continue
  fi
  kcadm update "clients/$uuid" -r "$KEYCLOAK_REALM" -s "secret=$(cat "$secret")"
  echo "updated $client secret"
done

admin_uuid=$(client_uuid fgv-admin)
realm_management_uuid=$(client_uuid realm-management)
for role in query-users manage-users view-users view-clients manage-events; do
  kcadm add-roles -r "$KEYCLOAK_REALM" --uusername service-account-fgv-admin --cclientid realm-management --rolename "$role"
  kcadm get "clients/$realm_management_uuid/roles/$role" -r "$KEYCLOAK_REALM" \
    | sed '1s/^/[/; $s/$/]/' \
    | kcadm create "clients/$admin_uuid/scope-mappings/clients/$realm_management_uuid" -r "$KEYCLOAK_REALM" -f -
done
echo "updated fgv-admin realm-management roles"

admin_api_scope_uuid=$(kcadm get client-scopes -r "$KEYCLOAK_REALM" --fields id,name --format csv --noquotes | tr -d '\r' | awk -F, '$2=="kc-admin-api"{print $1}')
if [[ -z "$admin_api_scope_uuid" ]]; then
  echo "skipped the kc-admin-api client scope: the realm has no such scope, so KEYCLOAK_IMAGE is older than 26.8.2"
else
  for client in fgv-admin fgv-spexify-service fgv-spexgram-service fgv-archive-service; do
    uuid=$(client_uuid "$client")
    if [[ -z "$uuid" ]]; then
      echo "skipped $client kc-admin-api client scope: the realm has no such client"
      continue
    fi
    kcadm update "clients/$uuid/default-client-scopes/$admin_api_scope_uuid" -r "$KEYCLOAK_REALM" -n
    echo "updated $client with the kc-admin-api client scope"
  done
fi

# MEDIA on fgv-spexregister came after the first realm import: Spexgram's and Spexflix's servers ask Spexregister which
# spex a user's spexare was active in, and Spexflix's and Spexify's read published spexare to credit them
register_uuid=$(client_uuid fgv-spexregister)
if [[ -z "$register_uuid" ]]; then
  echo "skipped the MEDIA role: the realm has no client fgv-spexregister"
else
  if ! kcadm get "clients/$register_uuid/roles/MEDIA" -r "$KEYCLOAK_REALM" >/dev/null 2>&1; then
    kcadm create "clients/$register_uuid/roles" -r "$KEYCLOAK_REALM" -s name=MEDIA \
      -s "description=Spexgram's, Spexflix's and Spexify's service accounts: the spex a user's spexare was active in, published spexare for credits"
  fi
  for client in fgv-spexgram-service fgv-spexflix-service fgv-spexify-service; do
    uuid=$(client_uuid "$client")
    if [[ -z "$uuid" ]]; then
      echo "skipped $client MEDIA role: the realm has no such client"
      continue
    fi
    kcadm add-roles -r "$KEYCLOAK_REALM" --uusername "service-account-$client" --cclientid fgv-spexregister --rolename MEDIA
    kcadm get "clients/$register_uuid/roles/MEDIA" -r "$KEYCLOAK_REALM" \
      | sed '1s/^/[/; $s/$/]/' \
      | kcadm create "clients/$uuid/scope-mappings/clients/$register_uuid" -r "$KEYCLOAK_REALM" -f -
    echo "updated $client with fgv-spexregister: MEDIA"
  done
fi

# ARCHIVE on fgv-spexify came after the first realm import: Spexarkiv's server asks Spexify which published tracks are
# recordings of its arrangements' numbers (Listen in Spexify)
spexify_uuid=$(client_uuid fgv-spexify)
archive_service_uuid=$(client_uuid fgv-archive-service)
if [[ -z "$spexify_uuid" || -z "$archive_service_uuid" ]]; then
  echo "skipped the ARCHIVE role: the realm lacks fgv-spexify or fgv-archive-service"
else
  if ! kcadm get "clients/$spexify_uuid/roles/ARCHIVE" -r "$KEYCLOAK_REALM" >/dev/null 2>&1; then
    kcadm create "clients/$spexify_uuid/roles" -r "$KEYCLOAK_REALM" -s name=ARCHIVE \
      -s "description=Spexarkiv's service account: which published tracks are recordings of given numbers"
  fi
  kcadm add-roles -r "$KEYCLOAK_REALM" --uusername service-account-fgv-archive-service --cclientid fgv-spexify --rolename ARCHIVE
  kcadm get "clients/$spexify_uuid/roles/ARCHIVE" -r "$KEYCLOAK_REALM" \
    | sed '1s/^/[/; $s/$/]/' \
    | kcadm create "clients/$archive_service_uuid/scope-mappings/clients/$spexify_uuid" -r "$KEYCLOAK_REALM" -f -
  echo "updated fgv-archive-service with fgv-spexify: ARCHIVE"
fi

web_clients=(fgv-spexregister fgv-revival fgv-spexify fgv-spexflix fgv-spexgram fgv-archive fgv-spexipedia fgv-membership)
for client in "${web_clients[@]}"; do
  client_id=$(client_uuid "$client")
  for other in "${web_clients[@]}"; do
    [[ "$other" == "$client" ]] && continue
    other_id=$(client_uuid "$other")
    if [[ -z "$client_id" || -z "$other_id" ]]; then
      echo "skipped $client scope mapping to $other: the realm has no such client"
      continue
    fi
    kcadm get "clients/$other_id/roles/USER" -r "$KEYCLOAK_REALM" \
      | sed '1s/^/[/; $s/$/]/' \
      | kcadm create "clients/$client_id/scope-mappings/clients/$other_id" -r "$KEYCLOAK_REALM" -f -
  done
done
echo "updated the web clients' scope mappings to each other's USER role"

if [[ -n "${KEYCLOAK_THEME:-}" ]]; then
  kcadm update "realms/$KEYCLOAK_REALM" -s "loginTheme=$KEYCLOAK_THEME" -s "accountTheme=$KEYCLOAK_THEME" -s "emailTheme=$KEYCLOAK_THEME"
  echo "updated login, account and email theme to $KEYCLOAK_THEME"
fi

smtp=(
  -s "smtpServer.host=$SMTP_HOST"
  -s "smtpServer.port=$SMTP_PORT"
  -s "smtpServer.from=$MAIL_FROM"
  -s "smtpServer.auth=${SMTP_AUTH:-false}"
  -s "smtpServer.user=${SMTP_USER:-}"
  -s "smtpServer.starttls=${SMTP_STARTTLS:-false}"
  -s "smtpServer.ssl=${SMTP_SSL:-false}"
)
if [[ -s secrets/SMTP_PASSWORD ]]; then
  smtp+=(-s "smtpServer.password=$(cat secrets/SMTP_PASSWORD)")
fi
kcadm update "realms/$KEYCLOAK_REALM" "${smtp[@]}"
echo "updated mail settings ($SMTP_HOST:$SMTP_PORT)"

# The blacklist is a file in the image, and Keycloak refuses a policy whose file is missing. It is therefore set here and
# not in fgv.json, which the servers' integration tests import into the stock Keycloak image.
blacklist=common-passwords.txt
policy=$(kcadm get "realms/$KEYCLOAK_REALM" --fields passwordPolicy --format csv --noquotes | tr -d '\r')
if ! docker compose exec -T keycloak-server test -f "/opt/keycloak/data/password-blacklists/$blacklist"; then
  echo "skipped the password blacklist: KEYCLOAK_IMAGE is older than it"
elif [[ "$policy" == *passwordBlacklist* ]]; then
  echo "the password policy already has a blacklist"
else
  kcadm update "realms/$KEYCLOAK_REALM" -s "passwordPolicy=${policy:+$policy and }passwordBlacklist($blacklist)"
  echo "added the blacklist to the password policy"
fi

# Realms made by an older image have 2048-bit RSA keys; Keycloak makes a new key when the size changes, and does nothing
# when it is the same. Last, and the master realm after the other, because it ends this script's own login.
for realm in "$KEYCLOAK_REALM" master; do
  providers=$(kcadm get components -r "$realm" -q type=org.keycloak.keys.KeyProvider --fields id,providerId --format csv --noquotes | tr -d '\r')
  ids=$(awk -F, '$2=="rsa-generated"{sig=$1} $2=="rsa-enc-generated"{print $1} END{if (sig) print sig}' <<<"$providers")
  for id in $ids; do
    kcadm update "components/$id" -r "$realm" -s 'config.keySize=["3072"]'
  done
  echo "updated $realm's RSA keys to 3072 bits"
done
