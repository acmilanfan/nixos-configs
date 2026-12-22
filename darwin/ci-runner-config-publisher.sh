#!/bin/bash
# Publish the rendered GitLab Runner config as an owned private regular file.
# Runs as the service user; root passes the rendered secret on stdin so no
# privileged process writes through a user-controlled path.
set -u

if [ "$#" -ne 1 ] || [ -z "$1" ]; then
  echo "usage: $0 /path/to/config.toml" >&2
  exit 2
fi

dest="$1"
dir="$(/usr/bin/dirname "$dest")"
base="$(/bin/basename "$dest")"

umask 077
tmpdir="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/ci-runner-config.XXXXXX")" || exit 1
stage=""
cleanup() {
  if [ -n "$stage" ]; then
    /bin/rm -f "$stage" 2>/dev/null || true
  fi
  /bin/rm -rf "$tmpdir" 2>/dev/null || true
}
trap cleanup EXIT HUP INT TERM

source="$tmpdir/content"
if ! /bin/cat > "$source"; then
  echo "failed to read rendered config" >&2
  exit 1
fi
if [ ! -s "$source" ]; then
  echo "rendered config is empty" >&2
  exit 1
fi
/bin/chmod 600 "$source" || exit 1

if [ -L "$dir" ]; then
  /bin/rm -f "$dir" || exit 1
fi
if [ -e "$dir" ] && [ ! -d "$dir" ]; then
  /bin/rm -rf "$dir" || exit 1
fi
/bin/mkdir -p "$dir" || exit 1
/bin/chmod 700 "$dir" || exit 1

uid="$(/usr/bin/id -u)" || exit 1
if [ ! -L "$dest" ] && [ -f "$dest" ]; then
  ftype="$(/usr/bin/stat -f '%HT' "$dest" 2>/dev/null || true)"
  owner="$(/usr/bin/stat -f '%u' "$dest" 2>/dev/null || true)"
  mode="$(/usr/bin/stat -f '%Lp' "$dest" 2>/dev/null || true)"
  if [ "$ftype" = "Regular File" ] && [ "$owner" = "$uid" ] && [ "$mode" = "600" ]; then
    if /usr/bin/cmp -s "$source" "$dest"; then
      exit 0
    fi
  fi
fi

stage="$(/usr/bin/mktemp "$dir/.${base}.XXXXXX")" || exit 1
if ! /bin/cat "$source" > "$stage"; then
  exit 1
fi
if ! /bin/chmod 600 "$stage"; then
  exit 1
fi
if [ -d "$dest" ] && [ ! -L "$dest" ]; then
  /bin/rm -rf "$dest" || exit 1
fi
if ! /bin/mv -f "$stage" "$dest"; then
  exit 1
fi
stage=""

if [ -L "$dest" ] || [ ! -f "$dest" ]; then
  echo "published config is not a regular file" >&2
  exit 1
fi
ftype="$(/usr/bin/stat -f '%HT' "$dest" 2>/dev/null || true)"
owner="$(/usr/bin/stat -f '%u' "$dest" 2>/dev/null || true)"
mode="$(/usr/bin/stat -f '%Lp' "$dest" 2>/dev/null || true)"
if [ "$ftype" != "Regular File" ] || [ "$owner" != "$uid" ] || [ "$mode" != "600" ]; then
  echo "published config metadata is invalid" >&2
  exit 1
fi
if ! /usr/bin/cmp -s "$source" "$dest"; then
  echo "published config is not readable as expected" >&2
  exit 1
fi
exit 10
