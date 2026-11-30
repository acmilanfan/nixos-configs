# Override tmux-resurrect's inline strategy selection.
#
# Upstream's `_get_inline_strategy` echoes every matching mapping, and
# `restore_pane_process` captures that as one send-keys argument. A newline
# in the captured output is executed as a second command, so an nvim pane on
# `opencode.nix` would send both `nvim ...` and `agent-resume ...`. Upstream
# also extracts arguments with a greedy sed through the *last* occurrence of
# the match, which loses arguments containing the tool name
# (`nvim dotfiles/nvim/init.lua`).
#
# Match only the executable (the first token), require the mapping to end at
# the end of that token (so `nvim` does not match `nvimdiff`), and take the
# arguments after the first token. Multiple mappings can no longer fire, and
# arguments cannot select a different mapping.

_proc_starts_with_tildae() {
  [[ "$1" =~ (^~) ]]
}

_get_command_arguments() {
  local pane_full_command="$1"
  local _exe rest
  read -r _exe rest <<< "$pane_full_command"
  printf '%s' "$rest"
}

_get_proc_restore_command() {
  local pane_full_command="$1"
  local proc="$2"
  local match="$3"
  local restore_element command_arguments
  restore_element="$(_get_proc_restore_element "$proc")"
  if [[ "$restore_element" == *"$inline_strategy_arguments_token"* ]]; then
    command_arguments="$(_get_command_arguments "$pane_full_command" "$match")"
    printf '%s' "${restore_element//"$inline_strategy_arguments_token"/$command_arguments}"
  else
    printf '%s' "$restore_element"
  fi
}

_get_inline_strategy() {
  local pane_full_command="$1"
  local token="${pane_full_command%%[[:space:]]*}"
  eval set $(_restore_list)
  local proc match
  for proc in "$@"; do
    [[ "$proc" =~ "$inline_strategy_token" ]] || continue
    match="$(_get_proc_match_element "$proc")"
    if _proc_starts_with_tildae "$match"; then
      match="${match#\~}"
      if [[ "$token" =~ ($match)$ ]]; then
        _get_proc_restore_command "$pane_full_command" "$proc" "~$match"
        return 0
      fi
    fi
  done
  return 1
}
