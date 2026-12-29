#!/usr/bin/env bash
# Run the actual shell bodies with disposable save files, HOME and executables.
set -euo pipefail
module=$(cd "$(dirname "$0")/../.." && pwd)/tmux.nix
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export HOME="$work" PATH="$work:$PATH" TMUX_PANE=%1
for script in agent-pin-sessions agent-resume; do
  # shellcheck disable=SC2016 # Substitute literal Nix expressions.
  sed -n "/writeShellScriptBin \"$script\" ''$/,/^  '';/p" "$module" |
    sed -e '1d;$d' -e "s/''\\\${/\${/g" -e 's|${pkgs.jq}/bin/jq|jq|' \
      -e 's|${pkgs.lsof}/bin/lsof|lsof|' > "$work/$script"
  test -s "$work/$script"
done
cat > "$work/tmux" <<'SH'
#!/usr/bin/env bash
case "$1" in
  list-panes)
    for i in {1..9}; do
      cmd=.opencode2-wrap
      id=ses_B
      case $i in
        5) id='ses_BAD;echo' ;;
        6) cmd=zsh ;;
        7) id='' ;;
      esac
      fmt=${!#}
      fmt=${fmt//'#{session_name}'/demo}
      fmt=${fmt//'#{window_index}'/1}
      fmt=${fmt//'#{pane_index}'/$i}
      fmt=${fmt//'#{pane_id}'/%$i}
      fmt=${fmt//'#{pane_pid}'/123}
      fmt=${fmt//'#{pane_current_command}'/$cmd}
      echo "${fmt//'#{@opencode-session}'/$id}"
    done ;;
  display-message) echo "OC | duplicate" ;;
  set) ;;
  *) exit 1 ;;
esac
SH
cat > "$work/opencode" <<'SH'
#!/usr/bin/env bash
if [[ $1 == session ]]; then
  echo '[{"title":"duplicate","id":"ses_A"},{"title":"duplicate","id":"ses_B"}]'
else
  echo "opencode $*"
fi
SH
for command in pgrep lsof ps; do printf '#!/usr/bin/env bash\nexit 1\n' > "$work/$command"; done
chmod +x "$work"/{tmux,opencode,pgrep,lsof,ps}
row() { printf 'pane\tdemo\t1\tname\t1\t%s\tOC | duplicate\t:/repo\t0\topencode2\t:%s\n' "$1" "$2"; }
{
  row 1 'opencode -s ses_A --model foo'
  row 2 '/bin/opencode2 --session ses_A --continue'
  row 3 'opencode --session=ses_A -c --agent build'
  row 4 'opencode'
  row 5 'opencode'
  row 6 'opencode'
  row 7 'opencode -s ses_A'
  row 8 'nvim opencode.nix'
  row 9 '/bin/.opencode2-wrapped --session=ses_A'
  echo window
} > "$work/save"
bash "$work/agent-pin-sessions" "$work/save"
{
  row 1 'opencode --model foo -s ses_B'
  row 2 '/bin/opencode2 -s ses_B'
  row 3 'opencode --agent build -s ses_B'
  row 4 'opencode -s ses_B'
  row 5 'opencode'
  row 6 'opencode'
  row 7 'opencode -s ses_A'
  row 8 'nvim opencode.nix'
  row 9 'opencode -s ses_B'
  echo window
} > "$work/expected"
failed=0
diff -u "$work/expected" "$work/save" || failed=1
read -ra args <<< "$(awk -F'\t' 'NR==4 {print substr($11,2)}' "$work/save")"
if [[ $(bash "$work/agent-resume" "${args[@]}") != 'opencode -s ses_B' ]]; then
  echo 'FAIL: restore ignored current OpenCode session with duplicate titles'; failed=1
fi
if [[ $(bash "$work/agent-resume" opencode --continue --model foo) != 'opencode --model foo' ]]; then
  echo 'FAIL: legacy save guessed between duplicate titles'; failed=1
fi
exit "$failed"
