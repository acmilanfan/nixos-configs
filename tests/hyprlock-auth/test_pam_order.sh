#!/usr/bin/env bash
# Verifies hyprlock authenticates passwords before Howdy, while sudo/login/
# i3lock keep Howdy first. Covers both Howdy-enabled hosts.
#
# Usage: bash tests/hyprlock-auth/test_pam_order.sh
set -uo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
cd "$ROOT"

FAIL=0
check() {
  local label=$1
  shift
  if "$@"; then
    printf 'PASS %s\n' "$label"
  else
    printf 'FAIL %s\n' "$label"
    FAIL=1
  fi
}

for host in yogabook-gen10 t480-home; do
  text=$(nix eval --raw ".#nixosConfigurations.$host.config.security.pam.services.hyprlock.text" 2>/dev/null) || {
    check "$host hyprlock PAM text evaluates" false
    continue
  }
  check "$host hyprlock PAM text evaluates" true

  unix_line=$(printf '%s\n' "$text" | grep -n '^auth sufficient .*pam_unix\.so' | head -1 | cut -d: -f1)
  howdy_line=$(printf '%s\n' "$text" | grep -n '^auth sufficient .*pam_howdy\.so' | head -1 | cut -d: -f1)
  deny_line=$(printf '%s\n' "$text" | grep -n '^auth required .*pam_deny\.so' | head -1 | cut -d: -f1)
  check "$host hyprlock password before face before deny" bash -c '
    [ -n "$1" ] && [ -n "$2" ] && [ -n "$3" ] && [ "$1" -lt "$2" ] && [ "$2" -lt "$3" ]' _ "$unix_line" "$howdy_line" "$deny_line"

  unix_auth=$(printf '%s\n' "$text" | grep '^auth sufficient .*pam_unix\.so' | head -1)
  check "$host hyprlock Unix auth has no nullok" bash -c '[[ "$1" != *nullok* ]]' _ "$unix_auth"

  allow_null=$(nix eval --json ".#nixosConfigurations.$host.config.security.pam.services.hyprlock.allowNullPassword" 2>/dev/null || true)
  check "$host hyprlock allowNullPassword is false" test "$allow_null" = false

  for svc in sudo login i3lock; do
    howdy_first=$(nix eval --raw \
      ".#nixosConfigurations.$host.config.security.pam.services.$svc.rules.auth" \
      --apply 'a: if a.howdy.order == 10 && a.howdy.order < a.unix.order then "yes" else "no"' 2>/dev/null || true)
    check "$host $svc keeps Howdy order 10 before Unix" test "$howdy_first" = yes
  done
done

if [ "$FAIL" -ne 0 ]; then
  echo "hyprlock PAM order tests failed"
  exit 1
fi
echo "hyprlock PAM order tests passed"
