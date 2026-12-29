#!/usr/bin/env bash
# Exercise lock selection and failure paths without network or Nix access.
set -euo pipefail
root="$(mktemp -d)"
trap 'rm -rf "$root"' EXIT
mkdir -p "$root/shell" "$root/bin"
cp "$(dirname "$0")/update-flakes.sh" "$root/shell/"
cd "$root"
export PATH="$root/bin:$PATH"
printf '#!/usr/bin/env bash\necho unexpected >> "%s/nix-called"\nexit 1\n' "$root" > bin/nix
chmod +x bin/nix
cat >flake.lock <<'JSON'
{"root":"project","nodes":{"project":{"inputs":{"nixpkgs":"pkgs2"}},
"pkgs2":{"locked":{"rev":"current","narHash":"fixture"},
"original":{"type":"github","owner":"NixOS","repo":"nixpkgs","ref":"test"}}}}
JSON
for f in java go-node java/darwin go-node/darwin python java/pure; do
  mkdir -p "shell/$f"
  echo '  inputs.nixpkgs.url = "github:NixOS/nixpkgs/test";' > "shell/$f/flake.nix"
  sed 's/pkgs2/other/g; s/current/old/g' flake.lock > "shell/$f/flake.lock"
done
check() { bash shell/update-flakes.sh --mac-shared "$@" >/dev/null 2>&1; }
if check --check; then echo "missed drift"; exit 1; fi
grep -q old shell/python/flake.lock
check --sync-only
check --check
grep -q old shell/java/pure/flake.lock
if bash shell/update-flakes.sh --check >all.log 2>&1; then
  echo "missed drift in java/pure alone"; exit 1
fi
grep -q 'DRIFT: nixpkgs old' all.log
test ! -e nix-called

# Only a missing system is a skip. Broken outputs must fail the run and
# preserve the diagnostic, while later supported shells still populate.
cat >bin/nix <<'SH'
#!/usr/bin/env bash
case "$*" in
  'eval --raw --impure --expr builtins.currentSystem') echo aarch64-darwin ;;
  'eval '*'#devShells --json --apply builtins.attrNames')
    if [[ $2 = */java#devShells ]]; then
      echo '["x86_64-linux"]'
    elif [[ ${BROKEN:-} = eval && $2 = */go-node#devShells ]]; then
      echo "fixture evaluation error" >&2
      exit 1
    else
      echo '["x86_64-linux","aarch64-darwin"]'
    fi
    ;;
  'develop '*'#devShells.aarch64-darwin.default --command bash -c exit 0')
    echo "$2" >>develop.log
    if [[ ${BROKEN:-} = default && ${2%#*} = */go-node ]]; then
      echo "fixture default error" >&2
      exit 1
    fi
    ;;
  *) echo "unexpected nix $*" >>nix-called; exit 1 ;;
esac
SH
populate() {
  : >develop.log
  BROKEN="$1" bash shell/update-flakes.sh --mac-shared --sync-only --populate >populate.log 2>&1
}
for failure in eval default; do
  if populate "$failure"; then
    echo "ignored $failure failure"; cat populate.log; exit 1
  fi
  grep -q '1 flake(s) failed' populate.log
  grep -q '/python#' develop.log
  if [ "$failure" = eval ]; then
    grep -q 'fixture evaluation error' populate.log
    if grep -q '/go-node#' develop.log; then echo "developed broken output"; exit 1; fi
  else
    grep -q 'fixture default error' populate.log
  fi
done
populate healthy
grep -q 'SKIP .*aarch64-darwin' populate.log
test "$(grep -c . develop.log)" -eq 4
if grep -q '/java#' develop.log; then echo "developed unsupported platform"; exit 1; fi

sed 's/^/#/' shell/java/flake.nix > shell/python/flake.nix
cp shell/java/pure/flake.lock shell/python/flake.lock
if check --sync-only; then echo "accepted a commented-out input"; exit 1; fi
cmp shell/java/pure/flake.lock shell/python/flake.lock
test ! -e nix-called
echo "Scoped lock checks, sync and population passed"
