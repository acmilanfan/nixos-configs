#!/usr/bin/env bash
set -euo pipefail
script="$(cd "$(dirname "$0")/.." && pwd)/ai-workspace"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home"
mkdir -p "$HOME"
cd "$HOME"
mkdir -p ai/{docs/repo,artifacts/repo,scratch/repo/{old,recent,keep,checkout},models} \
  .config/opencode/memory 'Projects/example repo/.opencode/memory' org/life/.opencode/memory Projects/.hidden/.opencode/memory
echo hidden > Projects/.hidden/.opencode/memory/project.md
touch -t 202001010000 ai/scratch/repo/checkout/.git ai/scratch/repo/checkout
echo note > ai/docs/repo/README.md
echo global > .config/opencode/memory/human.md
echo project > 'Projects/example repo/.opencode/memory/project.md'
echo life > org/life/.opencode/memory/project.md
touch ai/scratch/repo/{recent/input,keep/.keep} ai/artifacts/repo/log ai/models/weights
touch -t 202001010000 ai/scratch/repo/keep/.keep ai/scratch/repo/{old,recent,keep}
ln -s "$HOME/ai/models" ai/scratch/repo/link
ln -s "$HOME/ai/models" ai/artifacts/legacy
ln -s "$HOME/ai/models" ai/docs/repo/link
report="$(bash "$script" report)"
grep -q 'scratch/repo/old' <<<"$report"
if grep -Eq 'recent|keep|checkout|link|legacy|models' <<<"$report"; then exit 1; fi
[[ -d ai/scratch/repo/old && ! -e ai-backups ]]
(
  mkdir ai-backups unrelated
  chmod 755 unrelated
  chmod() {
    mv "$HOME/ai-backups" "$HOME/moved"
    ln -s "$HOME/unrelated" "$HOME/ai-backups"
    command chmod "$@"
  }
  export -f chmod
  bash "$script" backup >/dev/null || true
  [[ -d moved && -L ai-backups ]]
  [[ -n "$(find unrelated -type d -perm 0755 -print)" && -z "$(find unrelated -mindepth 1 -print)" ]]
  unlink ai-backups
)
snapshot="$(bash "$script" backup)"
[[ "${snapshot%/*}" -ef "$HOME/ai-backups" ]]
[[ "$(bash "$script" backup)" != "$snapshot" ]]
(cd "$snapshot" && sha256sum -c SHA256SUMS)
mkdir restored
tar -xzf "$snapshot/docs.tar.gz" -C restored
tar -xzf "$snapshot/memory.tar.gz" -C restored
cmp ai/docs/repo/README.md restored/ai/docs/repo/README.md
cmp .config/opencode/memory/human.md restored/.config/opencode/memory/human.md
cmp 'Projects/example repo/.opencode/memory/project.md' 'restored/Projects/example repo/.opencode/memory/project.md'
cmp org/life/.opencode/memory/project.md restored/org/life/.opencode/memory/project.md
cmp Projects/.hidden/.opencode/memory/project.md restored/Projects/.hidden/.opencode/memory/project.md
[[ -L restored/ai/docs/repo/link && ! -e restored/ai/models && ! -e restored/ai/artifacts && ! -e restored/ai/scratch ]]
[[ -z "$(find ai-backups \( -type f ! -perm 0600 -o -type d ! -perm 0700 \) -print)" ]]
mv ai-backups saved
ln -s "$tmp" ai-backups
if bash "$script" backup; then exit 1; fi
if bash "$script" --apply; then exit 1; fi
[[ -d ai/scratch/repo/old ]]
echo "workspace checks passed"
