#!/usr/bin/env bash
# hue-backup.sh - Backup and restore for the configuration of a Philips Hue bridge (API v1).
#
# Author: dbembibre
#
# Usage:
#   hue-backup.sh backup [destination_dir]
#   hue-backup.sh restore <dir/full.json>            dry run: prints what would change, changes nothing
#   hue-backup.sh restore <dir/full.json> --apply    applies the changes (asks for confirmation)
#
# Configuration: environment variables or the file ~/.config/hue-backup.env
#   HUE_HOST=192.168.0.xx
#   HUE_KEY=your_api_key
#
# Notes:
#   - Restore reuses the bridge's existing resource IDs. It works when restoring to the same bridge.
#     Resources that no longer exist on the bridge are not recreated; they are reported as "omitted".
#   - The backup contains the bridge's authorized API keys. Treat it as a secret.

set -euo pipefail

# Load configuration from a file if present (environment variables take precedence over defaults).
CONFIG_FILE="${HUE_CONFIG:-$HOME/.config/hue-backup.env}"
if [[ -f "$CONFIG_FILE" ]]; then
  # shellcheck disable=SC1090
  source "$CONFIG_FILE"
fi
HUE_HOST="${HUE_HOST:-192.168.1.58}"
: "${HUE_KEY:?HUE_KEY is not set (define it in the environment or in $CONFIG_FILE)}"
BASE="http://${HUE_HOST}/api/${HUE_KEY}"

# Check required tools.
for bin in curl jq; do
  command -v "$bin" >/dev/null || { echo "Please install '$bin'." >&2; exit 1; }
done

die() { echo "ERROR: $*" >&2; exit 1; }

# GET a path from the bridge API (path is relative to the user base URL, e.g. "" for the full datastore).
api_get() { curl -fsS --max-time 15 "$BASE/$1"; }

# Verify the response is a full datastore and not an API error (wrong key or IP).
check_bridge() {
  jq -e 'type == "object" and has("config") and has("lights")' >/dev/null <<<"$1" \
    || die "unexpected response from the bridge (check HUE_HOST and HUE_KEY): $1"
}

# Download the full datastore and split it into one JSON file per section.
backup() {
  umask 077  # files readable only by the current user
  local dest="${1:-}"
  [[ -n "$dest" ]] || dest="./hue-backup-$(date +%Y%m%d-%H%M%S)"
  local data
  data="$(api_get "")" || die "cannot connect to $HUE_HOST"
  check_bridge "$data"
  mkdir -p "$dest"
  printf '%s\n' "$data" | jq . > "$dest/full.json"
  local section
  for section in config lights groups scenes rules schedules sensors; do
    jq ".$section" "$dest/full.json" > "$dest/$section.json"
  done
  echo "Backup saved to: $dest"
  echo "WARNING: full.json contains the bridge's authorized API keys. Store it securely."
}

# Build the list of restore operations from a full.json backup.
# Each output line is a JSON array: ["section", "id", "METHOD", "path", body]
build_ops() {
  jq -c '
    # Remove null values from an object.
    def clean: with_entries(select(.value != null));
    # Build one operation.
    def op($cat; $id; $m; $p; $b): [$cat, $id, $m, $p, ($b | clean)];
    # Keep only the writable light state fields.
    def pick: . as $o
      | reduce ("on","bri","hue","sat","ct","effect","xy") as $k ({}; if $o[$k] != null then .[$k] = $o[$k] else . end);

    # Bridge name and timezone.
    ( .config | op("config"; ""; "PUT"; "config"; {name: .name, timezone: .timezone}) ),

    # Light names and states.
    ( .lights | to_entries[]
      | op("lights"; .key; "PUT"; "lights/\(.key)"; {name: .value.name}),
        op("lights"; .key; "PUT"; "lights/\(.key)/state"; (.value.state | pick)) ),

    # Groups (group 0 is the built-in "all lights" group and cannot be changed).
    ( .groups | to_entries[] | select(.key != "0")
      | op("groups"; .key; "PUT"; "groups/\(.key)"; {name: .value.name, lights: .value.lights}) ),

    # Scenes: name, and the stored state of each light in the scene.
    ( .scenes | to_entries[] | . as $s
      | op("scenes"; $s.key; "PUT"; "scenes/\($s.key)"; {name: $s.value.name}),
        ( ($s.value.lightstates // {}) | to_entries[]
          | op("scenes"; $s.key; "PUT"; "scenes/\($s.key)/lightstate/\(.key)"; (.value | pick)) ) ),

    # Rules: name, conditions and actions.
    ( .rules | to_entries[]
      | op("rules"; .key; "PUT"; "rules/\(.key)";
           {name: .value.name, conditions: .value.conditions, actions: .value.actions}) ),

    # Schedules: name, description, command and local time.
    ( .schedules | to_entries[]
      | op("schedules"; .key; "PUT"; "schedules/\(.key)";
           {name: .value.name, description: .value.description, command: .value.command, localtime: .value.localtime}) ),

    # Sensors: name only.
    ( .sensors | to_entries[]
      | op("sensors"; .key; "PUT"; "sensors/\(.key)"; {name: .value.name}) )
  ' "$1"
}

# Restore a backup. Dry run unless "--apply" is given.
restore() {
  local file="${1:-}" mode="${2:-}"
  [[ -n "$file" && -f "$file" ]] || die "file not found: $file"
  jq -e 'has("config") and has("lights")' "$file" >/dev/null \
    || die "$file does not look like a full.json backup"

  # Read the current state of the bridge; needed to know which IDs still exist.
  local current
  current="$(api_get "")" || die "cannot connect to $HUE_HOST"
  check_bridge "$current"

  # Refuse to restore a backup taken from a different bridge.
  local backup_bridge current_bridge
  backup_bridge="$(jq -r '.config.bridgeid // empty' "$file")"
  current_bridge="$(jq -r '.config.bridgeid // empty' <<<"$current")"
  if [[ -n "$backup_bridge" && "$backup_bridge" != "$current_bridge" ]]; then
    die "the backup is from another bridge ($backup_bridge); the current one is $current_bridge"
  fi

  # Require explicit confirmation before writing anything.
  local apply=false
  if [[ "$mode" == "--apply" ]]; then
    apply=true
    echo "You are about to modify the bridge at $HUE_HOST."
    local answer
    read -r -p "Type YES to continue: " answer
    [[ "$answer" == "YES" ]] || die "cancelled"
  fi
  echo "Mode: $($apply && echo APPLY || echo DRY-RUN)"

  local ok=0 fail=0 skip=0 line cat id m p body exists resp
  while IFS= read -r line; do
    cat="$(jq -r '.[0]' <<<"$line")"
    id="$(jq -r '.[1]' <<<"$line")"
    m="$(jq -r '.[2]' <<<"$line")"
    p="$(jq -r '.[3]' <<<"$line")"
    body="$(jq -c '.[4]' <<<"$line")"

    # Check whether the target resource still exists on the bridge.
    if [[ "$cat" == "config" ]]; then
      exists=true
    else
      exists="$(jq -r --arg c "$cat" --arg i "$id" '(.[$c] // {}) | has($i)' <<<"$current")"
    fi
    if [[ "$exists" != "true" ]]; then
      echo "  omitted  $cat/$id: no longer exists on the bridge"
      skip=$((skip + 1))
      continue
    fi
    if [[ "$apply" != "true" ]]; then
      echo "  [dry]    $m $p $body"
      continue
    fi

    # Send the request. The Hue API may return HTTP 200 with an "error" entry, so check the body too.
    if resp="$(curl -sS --max-time 15 -X "$m" -H 'Content-Type: application/json' -d "$body" "$BASE/$p")" \
       && ! grep -q '"error"' <<<"$resp"; then
      ok=$((ok + 1))
    else
      fail=$((fail + 1))
      echo "  ERROR    $m $p: $resp"
    fi
  done < <(build_ops "$file")

  if [[ "$apply" == "true" ]]; then
    echo "Applied: $ok   Errors: $fail   Omitted: $skip"
  else
    echo "Dry run finished. Omitted (not on the bridge): $skip"
    echo "To apply the changes: $0 restore $file --apply"
  fi
}

# Command dispatch.
case "${1:-}" in
  backup)  backup "${2:-}" ;;
  restore) restore "${2:-}" "${3:-}" ;;
  *)
    sed -n '2,12p' "$0"
    exit 1
    ;;
esac
