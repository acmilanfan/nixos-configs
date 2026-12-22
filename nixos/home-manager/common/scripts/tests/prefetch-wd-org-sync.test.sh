#!/usr/bin/env bash
set -euo pipefail

script="$(dirname "$0")/../prefetch-wd-org-sync"
temp=$(mktemp -d "${TMPDIR:-/tmp}/prefetch-wd-org-sync-test.XXXXXX")
trap 'rm -rf -- "$temp"' EXIT
shim="$temp/shim"
mkdir -p "$shim"
export PATH="$shim:$PATH"
export NIX_LOG="$temp/nix.log"

cat > "$shim/nix" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$NIX_LOG"
if [[ ${NIX_FAIL:-0} == 1 ]]; then
  exit 1
fi
printf '{"hash":"%s","storePath":"/nix/store/fake-source"}\n' "${NIX_HASH:-}"
SH
chmod +x "$shim/nix"

rev=0123456789abcdef0123456789abcdef01234567
write_lock() { # write_lock <path> <node-json>
  printf '{"nodes":{"wd-org-sync":%s}}\n' "$2" > "$1"
}
valid_node='{"locked":{"type":"github","owner":"acmilanfan","repo":"wd-org-sync","rev":"'"$rev"'","narHash":"sha256-expected"}}'

check() { # check <name> <condition...>
  local name=$1
  shift
  if "$@"; then
    printf 'PASS  %s\n' "$name"
  else
    printf 'FAIL  %s\n' "$name" >&2
    exit 1
  fi
}

# Success: uses the locked owner/repo/rev and checks the returned hash.
: > "$NIX_LOG"
write_lock "$temp/success.json" "$valid_node"
NIX_HASH=sha256-expected bash "$script" "$temp/success.json"
check "success invokes prefetch for locked rev" \
  grep -qxF "flake prefetch --json github:acmilanfan/wd-org-sync/$rev" "$NIX_LOG"

# Hash mismatch fails closed.
: > "$NIX_LOG"
NIX_HASH=sha256-wrong bash "$script" "$temp/success.json" >"$temp/out" 2>"$temp/err" && exit 1
check "narHash mismatch is reported" grep -qF 'narHash mismatch' "$temp/err"

# Prefetch failure is reported.
: > "$NIX_LOG"
NIX_HASH=sha256-expected NIX_FAIL=1 bash "$script" "$temp/success.json" >"$temp/out" 2>"$temp/err" && exit 1
check "download failure is reported" grep -qF 'failed to download' "$temp/err"

# Missing lock entry/unsupported input fails before invoking nix.
: > "$NIX_LOG"
write_lock "$temp/missing.json" '{"locked":{"type":"path","path":"/tmp/private"}}'
bash "$script" "$temp/missing.json" >"$temp/out" 2>"$temp/err" && exit 1
check "unsupported input type is rejected" grep -qF 'not a pinned github input' "$temp/err"
check "rejected input does not invoke nix" test ! -s "$NIX_LOG"

# Missing lock file fails clearly.
bash "$script" "$temp/no-such-lock.json" >"$temp/out" 2>"$temp/err" && exit 1
check "missing lock file is reported" grep -qF 'lock file not found' "$temp/err"

echo 'wd-org-sync prefetch checks passed'
