#!/usr/bin/env bash
set -euo pipefail

input="$(cat)"
root="${HOME}/.ccmanager/claude-statusline"
latest="${root}/latest.json"
tmp="${latest}.$$"

mkdir -p "$root"
umask 077
printf '%s' "$input" > "$tmp"
mv "$tmp" "$latest"

# Attribute the reading to the account logged in to the emitting config dir
# now, so a later /login switch can never relabel it. Needs no credentials:
# only the identity in .claude.json. Any failure leaves latest.json alone.
{
  transcript="$(printf '%s' "$input" | plutil -extract transcript_path raw -o - -- - 2>/dev/null || true)"
  config_dir="${transcript%%/projects/*}"
  if [ -z "$transcript" ] || [ "$config_dir" = "$transcript" ]; then
    config_dir="${CLAUDE_CONFIG_DIR:-${HOME}/.claude}"
  fi
  if [ "$config_dir" = "${HOME}/.claude" ] && [ -z "${CLAUDE_CONFIG_DIR:-}" ]; then
    identity="${HOME}/.claude.json"
  else
    identity="${config_dir}/.claude.json"
  fi
  account="$(plutil -extract oauthAccount.accountUuid raw -o - "$identity" 2>/dev/null || true)"
  if [[ "$account" =~ ^[A-Za-z0-9-]+$ ]]; then
    by_account="${root}/by-account"
    mkdir -p "$by_account"

    # Guard against cross-account contamination when multiple Claude Code
    # sessions stay open across a /login switch: if this session_id already
    # reported under another account AND its seven_day.resets_at still matches
    # that account's window (while differing from the newly active account's),
    # route the reading back to the original account instead of overwriting
    # the newly active account's file.
    session_id="$(printf '%s' "$input" | plutil -extract session_id raw -o - -- - 2>/dev/null || true)"
    in_reset="$(printf '%s' "$input" | plutil -extract rate_limits.seven_day.resets_at raw -o - -- - 2>/dev/null || true)"
    session_dir="${root}/by-session"
    if [[ "$session_id" =~ ^[A-Za-z0-9-]+$ ]]; then
      mkdir -p "$session_dir"
      session_file="${session_dir}/${session_id}"
      if [ -f "$session_file" ]; then
        pinned="$(cat "$session_file" 2>/dev/null || true)"
        if [[ "$pinned" =~ ^[A-Za-z0-9-]+$ ]] && [ "$pinned" != "$account" ] && [ -n "$in_reset" ]; then
          pinned_reset="$(plutil -extract rate_limits.seven_day.resets_at raw -o - "${by_account}/${pinned}.json" 2>/dev/null || true)"
          target_reset="$(plutil -extract rate_limits.seven_day.resets_at raw -o - "${by_account}/${account}.json" 2>/dev/null || true)"
          if [ -n "$pinned_reset" ] && [ "$in_reset" = "$pinned_reset" ] && [ "$in_reset" != "$target_reset" ]; then
            account="$pinned"
          else
            printf '%s' "$account" > "${session_file}.$$"
            mv "${session_file}.$$" "$session_file"
          fi
        fi
      else
        printf '%s' "$account" > "${session_file}.$$"
        mv "${session_file}.$$" "$session_file"
      fi
    fi

    printf '%s' "$input" > "${by_account}/${account}.json.$$"
    mv "${by_account}/${account}.json.$$" "${by_account}/${account}.json"
  fi
} || true

# Keep the terminal status line quiet. AI Meter only needs the JSON side effect.
exit 0
