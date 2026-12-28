#!/usr/bin/env bash
#
#   ./test/fleet-guide.sh
#
#   Starts a throwaway Fleet server, applies the YAML from docs/fleet.md with
#   fleetctl gitops, and checks that Fleet ends up with what the guide says.
#   Needs Docker, npm, and jq. The server uses Fleet's development license,
#   which is only for testing, and is gone when the script ends.
#
set -euo pipefail
cd "$(dirname "$0")/.."

FLEET_VERSION="${FLEET_VERSION:-v5.0.1}"
TOOL="mac-stack-check"
TITLE="Acme Apps & Tools"

WORK=$(mktemp -d)
export HOME="$WORK"                      # keeps fleetctl away from your own login
export npm_config_cache="$WORK/npm"
API=http://localhost:8080/api/latest/fleet
trap 'docker rm -f guide-fleet guide-mysql guide-redis >/dev/null 2>&1 || true; docker network rm guide >/dev/null 2>&1 || true; rm -rf "$WORK"' EXIT

retry() {        # retry <times> <seconds> <command...>
  local n=$1 s=$2; shift 2
  for _ in $(seq "$n"); do "$@" >/dev/null 2>&1 && return 0; sleep "$s"; done
  echo "Gave up on: $*"; return 1
}
fleetctl() { npx -y "fleetctl@${FLEET_VERSION#v}" "$@"; }
get() { curl -fsS -H "Authorization: Bearer $token" "$API/$1"; }
failed=0
check() { if [[ "$2" == "$3" ]]; then echo "  pass  $1"; else echo "  FAIL  $1: expected '$3', got '$2'"; failed=1; fi; }

# ------------------------------------------------------------- a Fleet server
docker network create guide >/dev/null
docker run -d -q --name guide-mysql --network guide -e MYSQL_ROOT_PASSWORD=root \
  -e MYSQL_DATABASE=fleet -e MYSQL_USER=fleet -e MYSQL_PASSWORD=fleet mysql:8.4 >/dev/null
docker run -d -q --name guide-redis --network guide redis:7 >/dev/null
retry 60 2 docker exec guide-mysql mysql -h127.0.0.1 -ufleet -pfleet -e "select 1" fleet
cat > "$WORK/env" <<EOF
FLEET_MYSQL_ADDRESS=guide-mysql:3306
FLEET_MYSQL_DATABASE=fleet
FLEET_MYSQL_USERNAME=fleet
FLEET_MYSQL_PASSWORD=fleet
FLEET_REDIS_ADDRESS=guide-redis:6379
FLEET_SERVER_ADDRESS=0.0.0.0:8080
FLEET_SERVER_TLS=false
FLEET_SERVER_PRIVATE_KEY=$(openssl rand -base64 32)
FLEET_SOFTWARE_INSTALLER_STORE_DIR=/tmp/installers
EOF
docker run --rm -q --network guide --env-file "$WORK/env" "fleetdm/fleet:$FLEET_VERSION" fleet prepare db --no-prompt >/dev/null 2>&1
docker run -d -q --name guide-fleet --network guide -p 8080:8080 --env-file "$WORK/env" \
  "fleetdm/fleet:$FLEET_VERSION" fleet serve --dev_license >/dev/null
retry 60 2 curl -fsS http://localhost:8080/healthz

fleetctl config set --address http://localhost:8080 >/dev/null
fleetctl setup --email admin@example.com --name Admin --password "$(openssl rand -hex 16)Aa1!" --org-name Acme >/dev/null
token=$(awk '/token:/{print $2; exit}' "$HOME/.fleet/config")

# A new server hasn't downloaded the list of Fleet-maintained apps yet.
fleetctl trigger --name maintained_apps >/dev/null 2>&1 || true
has_swiftdialog() { get "software/fleet_maintained_apps?query=swiftdialog&per_page=5" | grep -q swiftDialog; }
retry 60 3 has_swiftdialog

# ------------------------------------- the guide's YAML, in a new GitOps repo
repo="$WORK/gitops"
mkdir -p "$repo/fleets" "$repo/platforms/macos/scripts" "$repo/platforms/all/icons"
cp "$TOOL.sh" "$repo/platforms/macos/scripts/"
cp assets/icon.png "$repo/platforms/all/icons/$TOOL.png"
block() { awk -v lang="$1" '$0 == "```" lang {p=1; next} /^```/ {p=0} p' docs/fleet.md; }
cat > "$repo/default.yml" <<EOF
org_settings:
  org_info:
    org_name: Acme
  server_settings:
    server_url: http://localhost:8080
controls:
labels:
EOF
{ printf 'name: Workstations\ncontrols:\n\n'; block yaml; } > "$repo/fleets/workstations.yml"

echo "Applying docs/fleet.md to Fleet $FLEET_VERSION"
if ! fleetctl gitops -f "$repo/default.yml" -f "$repo/fleets/workstations.yml" > "$WORK/gitops.log" 2>&1; then
  tail -5 "$WORK/gitops.log"
  echo "  FAIL  Fleet didn't accept the guide's YAML"
  exit 1
fi
echo "  pass  Fleet accepts the guide's YAML"

# ----------------------------------------------------- what Fleet ended up with
fleet=$(get fleets | jq '.fleets[] | select(.name == "Workstations") | .id')
title() {        # title <file name part>   prints that item's details
  local id
  for id in $(get "software/titles?fleet_id=$fleet&available_for_install=true" | jq '.software_titles[].id'); do
    get "software/titles/$id?fleet_id=$fleet" | jq -c --arg f "$1" '.software_title | select(.packages[0].name | startswith($f))'
  done
}
item=$(title "$TOOL")
check "the item has the guide's name" "$(jq -r '.display_name' <<<"$item")" "$TITLE"
check "it's in self-service" "$(jq -r '.packages[0].self_service' <<<"$item")" true
check "it has the guide's category" "$(jq -r '.packages[0].categories | join(",")' <<<"$item")" "🛟 Support"
check "it has its own icon" "$(jq -r '.icon_url != null' <<<"$item")" true
check "swiftDialog is there too" "$(title dialog- | jq -r '.packages[0].name | startswith("dialog-3")')" true
policy=$(get "policies?fleet_id=$fleet" | jq -c '.policies[] | select(.name == "macOS - swiftDialog installed")')
check "the policy installs swiftDialog" "$(jq -r '.install_software.name' <<<"$policy")" swiftDialog
check "the query in step 2 matches the one in the YAML" "$(block sql | head -1)" "$(jq -r '.query' <<<"$policy")"
exit $failed
