#!/usr/bin/env bash
# Update the devshell flakes under shell/ and pin their nixpkgs to
# the exact revision the root flake.lock uses, so the shells share the system's
# store paths instead of pulling a second nixpkgs.
#
# --mac-shared selects java, go-node, java/darwin, go-node/darwin and python.
# The selected flakes declare the same `nixpkgs.url` reference as
# the root flake, so the root's locked node can be copied verbatim. Run after
# `up` (or any root nixpkgs bump) and commit the locks.
#
# Usage: shell/update-flakes.sh [--mac-shared] [--check | --sync-only] [--populate]
#   --mac-shared  limit the operation to the five Mac/shared devshells
#   --check      verify the selected locks' nixpkgs node matches the root lock
#                (read-only; no nix calls)
#   --sync-only  copy the root's locked nixpkgs node into the selected locks
#                without refreshing any other input
#   --populate, -p  also realise each devShell for the current system afterwards
#   (default)    refresh other inputs with `nix flake update --flake DIR`, then
#                copy the root's locked nixpkgs node into the selected locks
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_LOCK="$SCRIPT_DIR/../flake.lock"
SHELL_DIRS=()

MODE=update
POPULATE=false
SYSTEM=""
tmp=""
cleanup() { [ -z "$tmp" ] || rm -f -- "$tmp"; }
trap cleanup EXIT

usage() { awk '/^# /{p=1} /^set -euo/{if(p) exit} p' "$0" | sed 's/^# \{0,1\}//'; }
die() { echo "shell/update-flakes: $*" >&2; exit 1; }

while [ $# -gt 0 ]; do
  case "$1" in
    --mac-shared) SHELL_DIRS=(java go-node java/darwin go-node/darwin python) ;;
    --check)
      [ "$MODE" = update ] || die "choose only one of --check and --sync-only"
      MODE=check
      ;;
    --sync-only)
      [ "$MODE" = update ] || die "choose only one of --check and --sync-only"
      MODE=sync-only
      ;;
    --populate|-p) POPULATE=true ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown argument: $1 (try --help)" ;;
  esac
  shift
done
if [ "$MODE" = check ] && [ "$POPULATE" = true ]; then
  die "--populate cannot be used with --check"
fi
if [ "${#SHELL_DIRS[@]}" -eq 0 ]; then
  # Preserve the original unscoped update, including newly added shells.
  while IFS= read -r -d '' flake; do
    dir="${flake%/flake.nix}"
    SHELL_DIRS+=("${dir#"$SCRIPT_DIR"/}")
  done < <(find "$SCRIPT_DIR" -name flake.nix -print0)
  [ "${#SHELL_DIRS[@]}" -gt 0 ] || die "no shell flakes found"
fi

# Resolve the root flake's actual nixpkgs input node and declared reference.
[ -f "$ROOT_LOCK" ] || die "root lock not found: $ROOT_LOCK"
root_key="$(jq -er '.root // "root"' "$ROOT_LOCK")" \
  || die "cannot read root node from $ROOT_LOCK"
root_input_node="$(jq -er --arg r "$root_key" '.nodes[$r].inputs.nixpkgs | select(type == "string" and length > 0)' "$ROOT_LOCK")" \
  || die "root lock has no nixpkgs input"
ROOT_NODE_JSON="$(jq -eSc --arg n "$root_input_node" '.nodes[$n] | select(type == "object" and (.locked.rev | type == "string") and (.locked.narHash | type == "string"))' "$ROOT_LOCK")" \
  || die "root nixpkgs node '$root_input_node' is missing or unlocked"
ROOT_REF="$(jq -er --arg n "$root_input_node" '.nodes[$n].original | select(.type == "github" and .owner != null and .repo != null and .ref != null) | "github:\(.owner)/\(.repo)/\(.ref)"' "$ROOT_LOCK")" \
  || die "cannot determine root nixpkgs flake reference"
ROOT_REV="$(jq -r --arg n "$root_input_node" '.nodes[$n].locked.rev // "?"' "$ROOT_LOCK")"
ROOT_REV_SHORT="${ROOT_REV:0:12}"

lock_input_node() { # <lock> -> prints node key referenced by root.inputs.nixpkgs
  local lock=$1 root
  root="$(jq -er '.root // "root"' "$lock")" || return 1
  jq -er --arg r "$root" '.nodes[$r].inputs.nixpkgs | select(type == "string" and length > 0)' "$lock"
}

sync_lock() { # <dir> <lock> <node>
  local dir=$1 lock=$2 node=$3 current
  current="$(jq -Sc --arg n "$node" '.nodes[$n]' "$lock")" || return 1
  if [ "$current" = "$ROOT_NODE_JSON" ]; then
    echo "    nixpkgs -> $(jq -r --arg n "$node" '.nodes[$n].locked.rev[0:12]' "$lock") (unchanged)"
    return 0
  fi
  tmp="$(mktemp "$dir/flake.lock.XXXXXX")" || return 1
  if ! jq --arg n "$node" --argjson np "$ROOT_NODE_JSON" '.nodes[$n] = $np' "$lock" >"$tmp"; then
    rm -f -- "$tmp"
    tmp=""
    return 1
  fi
  if ! chmod 644 "$tmp" || ! mv -- "$tmp" "$lock"; then
    rm -f -- "$tmp"
    tmp=""
    return 1
  fi
  tmp=""
  echo "    nixpkgs -> $(jq -r --arg n "$node" '.nodes[$n].locked.rev[0:12]' "$lock")"
}

failures=0
for rel in "${SHELL_DIRS[@]}"; do
  dir="$SCRIPT_DIR/$rel"
  flake="$dir/flake.nix"
  lock="$dir/flake.lock"
  echo "==> $dir"

  if [ ! -f "$flake" ] || { [ "$MODE" != update ] && [ ! -f "$lock" ]; }; then
    echo "    ERROR: missing flake.nix or flake.lock" >&2
    failures=$((failures + 1))
    continue
  fi
  if ! awk -v ref="\"$ROOT_REF\";" '
    $1 ~ /^(inputs\.)?nixpkgs\.url$/ && $2 == "=" && $3 == ref { found = 1 }
    END { exit !found }
  ' "$flake"; then
    echo "    ERROR: nixpkgs input is not $ROOT_REF" >&2
    failures=$((failures + 1))
    continue
  fi

  if [ "$MODE" = update ]; then
    if ! nix flake update --flake "$dir"; then
      echo "    ERROR: nix flake update failed" >&2
      failures=$((failures + 1))
      continue
    fi
  fi

  if ! node="$(lock_input_node "$lock")"; then
    echo "    ERROR: cannot resolve nixpkgs input node in flake.lock" >&2
    failures=$((failures + 1))
    continue
  fi
  if ! jq -e --arg n "$node" '.nodes[$n] | type == "object"' "$lock" >/dev/null; then
    echo "    ERROR: nixpkgs node '$node' is missing in flake.lock" >&2
    failures=$((failures + 1))
    continue
  fi

  if [ "$MODE" = check ]; then
    current="$(jq -Sc --arg n "$node" '.nodes[$n]' "$lock")"
    if [ "$current" = "$ROOT_NODE_JSON" ]; then
      echo "    OK nixpkgs -> $(jq -r --arg n "$node" '.nodes[$n].locked.rev[0:12]' "$lock")"
    else
      current_rev="$(jq -r --arg n "$node" '.nodes[$n].locked.rev // "?"' "$lock")"
      echo "    DRIFT: nixpkgs ${current_rev:0:12} != root $ROOT_REV_SHORT" >&2
      failures=$((failures + 1))
    fi
    continue
  fi

  if ! sync_lock "$dir" "$lock" "$node"; then
    echo "    ERROR: failed to write flake.lock" >&2
    failures=$((failures + 1))
    continue
  fi

  if [ "$POPULATE" = true ]; then
    if [ -z "$SYSTEM" ]; then
      if ! SYSTEM="$(nix eval --raw --impure --expr 'builtins.currentSystem')"; then
        echo "    ERROR: cannot determine current system" >&2
        failures=$((failures + 1))
        continue
      fi
    fi
    echo -n "    Pre-building devShell... "
    # Enumerate platforms without forcing their shells. Only an absent platform
    # is optional; a broken output or missing default on a listed system fails.
    if ! supported="$(nix eval "$dir#devShells" --json --apply builtins.attrNames |
        jq -r --arg system "$SYSTEM" 'index($system) != null')"; then
      echo "ERROR: could not evaluate devShells" >&2
      failures=$((failures + 1))
    elif [ "$supported" = false ]; then
      echo "SKIP (no devShell for $SYSTEM)"
    elif nix develop "$dir#devShells.$SYSTEM.default" --command bash -c 'exit 0'; then
      echo "done."
    else
      echo "FAILED" >&2
      failures=$((failures + 1))
    fi
  fi
  echo
done

if [ "$failures" -gt 0 ]; then
  echo "shell/update-flakes: $failures flake(s) failed" >&2
  exit 1
fi
