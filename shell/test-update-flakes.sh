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
for f in java go-node java/darwin go-node/darwin python extra; do
  mkdir -p "shell/$f"
  echo '  inputs.nixpkgs.url = "github:NixOS/nixpkgs/test";' > "shell/$f/flake.nix"
  sed 's/pkgs2/other/g; s/current/old/g' flake.lock > "shell/$f/flake.lock"
done
check() { bash shell/update-flakes.sh --mac-shared "$@" >/dev/null 2>&1; }
if check --check; then echo "missed drift"; exit 1; fi
grep -q old shell/python/flake.lock
check --sync-only
check --check
grep -q old shell/extra/flake.lock
sed 's/^/#/' shell/java/flake.nix > shell/python/flake.nix
cp shell/extra/flake.lock shell/python/flake.lock
if check --sync-only; then echo "accepted a commented-out input"; exit 1; fi
cmp shell/extra/flake.lock shell/python/flake.lock
test ! -e nix-called
echo "Scoped lock checks and sync passed"
