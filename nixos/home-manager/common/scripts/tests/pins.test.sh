#!/usr/bin/env bash
# Tests for ../pins with disposable fixtures: a failed remote lookup must not
# abort the remaining checks, and named/empty update sets must never widen to
# an unscoped flake update.
#
# git ls-remote and nix are stubs; the lock files live in a throwaway git repo.
#
# Usage: bash nixos/home-manager/common/scripts/tests/pins.test.sh
set -uo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SCRIPT="$SCRIPT_DIR/pins"
WORK=$(cd "$(mktemp -d "${TMPDIR:-/tmp}/pins-test.XXXXXX")" && pwd -P)
trap 'rm -rf -- "$WORK"' EXIT
SHIM="$WORK/shim"
REPO="$WORK/repo"
mkdir -p "$SHIM" "$REPO"
REAL_GIT="$(command -v git)"
export REAL_GIT

cat > "$SHIM/git" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = ls-remote ]; then
  printf '%s\n' "$*" >> "$GIT_LOG"
  case "${2:-}" in
    */example/fail)
      if [ "${FAIL_REMOTE:-0}" = 1 ]; then
        exit 128
      fi
      printf '1111111111111111111111111111111111111111\trefs/heads/main\n'
      exit 0
      ;;
    */example/ok)
      printf '%s\trefs/heads/main\n' "${OK_HEAD:-2222222222222222222222222222222222222222}"
      exit 0
      ;;
    *)
      exit 1
      ;;
  esac
fi
exec "$REAL_GIT" "$@"
SH

cat > "$SHIM/nix" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$NIX_LOG"
if [ "${NIX_FAIL:-0}" = 1 ]; then
  exit 1
fi
exit 0
SH
chmod +x "$SHIM/git" "$SHIM/nix"

git init -q "$REPO"
REPO_REAL="$(cd "$REPO" && git rev-parse --show-toplevel)"
NIX_LOG="$WORK/nix.log"
GIT_LOG="$WORK/git.log"
export NIX_LOG GIT_LOG
: > "$NIX_LOG"
: > "$GIT_LOG"

write_full_lock() {
  cat > "$REPO/flake.lock" <<'JSON'
{
  "nodes": {
    "widgets": {
      "flake": false,
      "locked": {
        "lastModified": 1674067093,
        "narHash": "sha256-widgets",
        "owner": "streetturtle",
        "repo": "awesome-wm-widgets",
        "rev": "ef70d16c43c2f566a4fe2955b8d6c08f6c185af8",
        "type": "github"
      },
      "original": {
        "owner": "streetturtle",
        "repo": "awesome-wm-widgets",
        "rev": "ef70d16c43c2f566a4fe2955b8d6c08f6c185af8",
        "type": "github"
      }
    },
    "badremote": {
      "flake": false,
      "locked": {
        "lastModified": 100,
        "narHash": "sha256-bad",
        "owner": "example",
        "repo": "fail",
        "rev": "1111111111111111111111111111111111111111",
        "type": "github"
      },
      "original": {
        "owner": "example",
        "ref": "main",
        "repo": "fail",
        "type": "github"
      }
    },
    "goodremote": {
      "flake": false,
      "locked": {
        "lastModified": 200,
        "narHash": "sha256-good",
        "owner": "example",
        "repo": "ok",
        "rev": "2222222222222222222222222222222222222222",
        "type": "github"
      },
      "original": {
        "owner": "example",
        "repo": "ok",
        "type": "github"
      }
    },
    "nixpkgs": {
      "locked": {
        "lastModified": 300,
        "narHash": "sha256-nixpkgs",
        "owner": "NixOS",
        "repo": "nixpkgs",
        "rev": "3333333333333333333333333333333333333333",
        "type": "github"
      },
      "original": {
        "owner": "NixOS",
        "ref": "nixos-26.11",
        "repo": "nixpkgs",
        "type": "github"
      }
    },
    "root": {
      "inputs": {
        "awesome-wm-widgets": "widgets",
        "badremote": "badremote",
        "goodremote": "goodremote",
        "nixpkgs": "nixpkgs"
      }
    }
  },
  "root": "root",
  "version": 7
}
JSON
}

write_empty_lock() {
  cat > "$REPO/flake.lock" <<'JSON'
{
  "nodes": {
    "nixpkgs": {
      "locked": {
        "lastModified": 300,
        "narHash": "sha256-nixpkgs",
        "owner": "NixOS",
        "repo": "nixpkgs",
        "rev": "3333333333333333333333333333333333333333",
        "type": "github"
      },
      "original": {
        "owner": "NixOS",
        "ref": "nixos-26.11",
        "repo": "nixpkgs",
        "type": "github"
      }
    },
    "root": {
      "inputs": {
        "nixpkgs": "nixpkgs"
      }
    }
  },
  "root": "root",
  "version": 7
}
JSON
}

pass=0
fail=0
check() { # check <name> <condition...>
  local name=$1
  shift
  if "$@"; then
    printf 'PASS  %s\n' "$name"
    pass=$((pass + 1))
  else
    printf 'FAIL  %s\n      exit=%s\n      stdout=%s\n      stderr=%s\n      nix=%s\n' \
      "$name" "$RUN_EXIT" "$OUT" "$ERR" "$(cat "$NIX_LOG" 2>/dev/null)" >&2
    fail=$((fail + 1))
  fi
}

has() { case "$1" in *"$2"*) return 0 ;; *) return 1 ;; esac; }
not_equal() { [ "$1" != "$2" ]; }
nix_log_empty() { [ ! -s "$NIX_LOG" ]; }
nix_log_is() { [ "$(cat "$NIX_LOG")" = "$1" ]; }
nix_log_lines() {
  local lines=()
  mapfile -t lines < "$NIX_LOG"
  printf '%s' "${#lines[@]}"
}
same_lock() { cmp -s "$REPO/flake.lock" "$WORK/before.lock"; }

run_pins() { # run_pins [VAR=value...] <pins args...>
  local envs=()
  while [ $# -gt 0 ] && [[ $1 == *=* ]]; do
    envs+=("$1")
    shift
  done
  : > "$NIX_LOG"
  : > "$GIT_LOG"
  if (cd "$REPO" && env PATH="$SHIM:$PATH" PINS_FLAKE="$WORK/not-a-repo" "${envs[@]}" \
    bash "$SCRIPT" "$@") >"$WORK/out" 2>"$WORK/err"; then
    RUN_EXIT=0
  else
    RUN_EXIT=$?
  fi
  OUT="$(cat "$WORK/out")"
  ERR="$(cat "$WORK/err")"
}

# A revision in the source URL is fixed; a locked revision alone is normal.
write_full_lock
run_pins list
check "list identifies the fixed revision" grep -Eq '^awesome-wm-widgets .*ef70d16.*fixed' "$WORK/out"
check "list still labels the branch" grep -Eq '^badremote .*\(main\)' "$WORK/out"

# --- outdated: a failing lookup is reported, later inputs still run, summary is nonzero ---
run_pins FAIL_REMOTE=1 OK_HEAD=4444444444444444444444444444444444444444 outdated
check "outdated exits nonzero when a lookup fails" [ "$RUN_EXIT" -ne 0 ]
check "failed lookup is reported" has "$OUT" "badremote"
check "failed lookup has a diagnostic" has "$OUT" "ls-remote failed"
check "later input is still checked" has "$OUT" "goodremote"
check "later input reports compare link" has "$OUT" "compare/222222222222...444444444444"
check "failure summary is printed" has "$ERR" "remote lookup(s) failed: badremote"
check "outdated identifies the fixed revision" grep -Eq '^awesome-wm-widgets .*fixed.*ef70d16' "$WORK/out"
check "only the branch and HEAD are queried" [ "$(cat "$GIT_LOG")" = \
  $'ls-remote https://github.com/example/fail main\nls-remote https://github.com/example/ok HEAD' ]

run_pins FAIL_REMOTE=0 OK_HEAD=2222222222222222222222222222222222222222 outdated
check "outdated succeeds when all lookups succeed" [ "$RUN_EXIT" -eq 0 ]
check "up-to-date inputs are reported" has "$OUT" "up to date"
check "successful outdated has no failure summary" [ -z "$ERR" ]

# --- update: reject invalid/non-plain/empty sets before invoking nix ---
write_full_lock
cp "$REPO/flake.lock" "$WORK/before.lock"
run_pins update bogus
check "unknown named update is refused" [ "$RUN_EXIT" -ne 0 ]
check "unknown name is reported" has "$ERR" "bogus"
check "unknown named update does not invoke nix" nix_log_empty
check "unknown named update leaves the lock unchanged" same_lock

run_pins update nixpkgs
check "non-plain input is refused" [ "$RUN_EXIT" -ne 0 ]
check "non-plain input is reported" has "$ERR" "nixpkgs"
check "non-plain input does not invoke nix" nix_log_empty
check "non-plain input leaves the lock unchanged" same_lock

run_pins update goodremote bogus
check "mixed valid/invalid update is refused" [ "$RUN_EXIT" -ne 0 ]
check "mixed update does not invoke nix" nix_log_empty
check "mixed update leaves the lock unchanged" same_lock

run_pins update ""
check "empty named update is refused" [ "$RUN_EXIT" -ne 0 ]
check "empty named update does not invoke nix" nix_log_empty
check "empty named update leaves the lock unchanged" same_lock

write_empty_lock
cp "$REPO/flake.lock" "$WORK/before.lock"
run_pins update
check "empty plain-input set is refused" [ "$RUN_EXIT" -ne 0 ]
check "empty set reports no plain inputs" has "$ERR" "no plain inputs"
check "empty set does not invoke nix" nix_log_empty
check "empty set leaves the lock unchanged" same_lock

# --- update: valid named and bare updates stay scoped ---
write_full_lock
cp "$REPO/flake.lock" "$WORK/before.lock"
run_pins update goodremote
check "valid named update succeeds" [ "$RUN_EXIT" -eq 0 ]
check "valid named update passes only that input" \
  nix_log_is "flake update --flake $REPO_REAL goodremote"
check "valid named update invokes nix once" [ "$(nix_log_lines)" -eq 1 ]

run_pins update
check "bare update succeeds" [ "$RUN_EXIT" -eq 0 ]
check "bare update invokes nix once" [ "$(nix_log_lines)" -eq 1 ]
check "bare update skips the fixed revision and names both tracking inputs" \
  nix_log_is "flake update --flake $REPO_REAL badremote goodremote"
check "bare update does not fall back to no input names" \
  not_equal "$(cat "$NIX_LOG")" "flake update --flake $REPO_REAL"

run_pins NIX_FAIL=1 update goodremote
check "failed named update exits nonzero" [ "$RUN_EXIT" -ne 0 ]
check "failed named update invokes nix once" [ "$(nix_log_lines)" -eq 1 ]
check "failed named update keeps its scope" \
  nix_log_is "flake update --flake $REPO_REAL goodremote"

# Filtering out the last fixed input must never yield a whole-flake update.
jq 'del(.nodes.root.inputs.badremote, .nodes.root.inputs.goodremote)' \
  "$WORK/before.lock" > "$REPO/flake.lock"
run_pins update
check "fixed-only bare update is refused" [ "$RUN_EXIT" -ne 0 ]
check "fixed-only bare update does not invoke nix" nix_log_empty

printf '%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
