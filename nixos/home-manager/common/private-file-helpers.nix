# Shared shell helpers for private, atomic writes and backups of writable
# agent settings and tracking files. Import with
# `import ./private-file-helpers.nix { inherit pkgs; }`.
{ pkgs }:
''
  # GNU mv -fT replaces a symlink itself, even a symlink to a directory,
  # instead of moving the temporary file into the target directory.
  write_private_file() {
    local dest="$1" content="$2" dir tmp
    if [ -d "$dest" ] && [ ! -L "$dest" ]; then
      return 1
    fi
    dir=$(dirname "$dest")
    tmp=$(mktemp "$dir/.$(basename "$dest").tmp.XXXXXX") || return 1
    if (umask 077; printf '%s' "$content" > "$tmp") \
      && chmod 600 "$tmp" \
      && ${pkgs.coreutils}/bin/mv -fT -- "$tmp" "$dest"; then
      return 0
    fi
    rm -f "$tmp"
    return 1
  }
  copy_private_file() {
    local src="$1" dest="$2" dir tmp
    if [ -d "$dest" ] && [ ! -L "$dest" ]; then
      return 1
    fi
    if [ ! -f "$src" ] || [ -L "$src" ]; then
      return 1
    fi
    dir=$(dirname "$dest")
    tmp=$(mktemp "$dir/.$(basename "$dest").tmp.XXXXXX") || return 1
    if (umask 077; cat "$src" > "$tmp") \
      && chmod 600 "$tmp" \
      && ${pkgs.coreutils}/bin/mv -fT -- "$tmp" "$dest"; then
      return 0
    fi
    rm -f "$tmp"
    return 1
  }
''
