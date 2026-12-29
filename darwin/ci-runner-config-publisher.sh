#!/bin/bash
# Publish the rendered GitLab Runner config as an owned private regular file.
# Runs as the service user; root passes the rendered secret on stdin so no
# privileged process writes through a user-controlled path.
set -u

if [ "$#" -ne 1 ] || [ -z "$1" ]; then
  echo "usage: $0 /path/to/config.toml" >&2
  exit 2
fi

# 12 is reserved for definite rejection *before* attempting publication.
# A generic failure (including sudo's exit 1) cannot establish that.
dest="$1"
dir="$(/usr/bin/dirname "$dest")" || exit 12
base="${dest##*/}"

umask 077
if [ -L "$dir" ]; then
  /bin/rm -f "$dir" || exit 12
fi
if [ -e "$dir" ] && [ ! -d "$dir" ]; then
  echo "refusing to replace non-directory $dir" >&2
  exit 12
fi
/bin/mkdir -p "$dir" || exit 12
/bin/chmod 700 "$dir" || exit 12

stage="$(/usr/bin/mktemp "$dir/.${base}.XXXXXX")" || exit 12
trap '/bin/rm -f "$stage"' EXIT
trap 'exit 12' HUP INT TERM
if ! /bin/cat > "$stage" || [ ! -s "$stage" ]; then
  echo "failed to read a nonempty rendered config" >&2
  exit 12
fi
/bin/chmod 600 "$stage" || exit 12

uid="$(/usr/bin/id -u)" || exit 12
if [ ! -L "$dest" ] && [ -f "$dest" ]; then
  ftype="$(/usr/bin/stat -f '%HT' "$dest" 2>/dev/null || true)"
  owner="$(/usr/bin/stat -f '%u' "$dest" 2>/dev/null || true)"
  mode="$(/usr/bin/stat -f '%Lp' "$dest" 2>/dev/null || true)"
  if [ "$ftype" = "Regular File" ] && [ "$owner" = "$uid" ] && [ "$mode" = "600" ]; then
    if /usr/bin/cmp -s "$stage" "$dest"; then
      exit 0
    fi
  fi
fi

if [ -d "$dest" ] && [ ! -L "$dest" ]; then
  echo "refusing to replace directory $dest" >&2
  exit 12
fi
# 10 = published; 11 = publication or verification uncertain. Bash may
# deliver a trapped signal just after mv has already replaced the file.
trap 'exit 11' HUP INT TERM
# macOS mv -h replaces a symlink even when it points to a directory.
if ! /bin/mv -fh "$stage" "$dest"; then
  exit 11
fi
trap - EXIT

if [ -L "$dest" ] || [ ! -f "$dest" ] || [ ! -r "$dest" ]; then
  echo "published config is not a regular file" >&2
  exit 11
fi
ftype="$(/usr/bin/stat -f '%HT' "$dest" 2>/dev/null || true)"
owner="$(/usr/bin/stat -f '%u' "$dest" 2>/dev/null || true)"
mode="$(/usr/bin/stat -f '%Lp' "$dest" 2>/dev/null || true)"
if [ "$ftype" != "Regular File" ] || [ "$owner" != "$uid" ] || [ "$mode" != "600" ]; then
  echo "published config metadata is invalid" >&2
  exit 11
fi
exit 10
