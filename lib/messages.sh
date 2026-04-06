#!/usr/bin/env bash

# shellcheck source=lib/common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

MSG_BUS_DIR="$ROOT_DIR/messages/bus"
MSG_ARCHIVE_DIR="$ROOT_DIR/messages/archive"
MSG_SEQ=0

send_message() {
  local from="$1" to="$2" type="$3" target_id="$4" x="$5" y="$6" text="$7"
  local ts nonce payload sig raw tmp_file out_file

  ts="$(date +%s%N 2>/dev/null || true)"
  if [[ -z "$ts" || "$ts" == *N* ]]; then
    ts="$(epoch_now)000000000"
  fi
  MSG_SEQ=$(( MSG_SEQ + 1 ))
  nonce="${ts}_$$_${MSG_SEQ}_${RANDOM}"
  raw="${type}"$'\t'"${target_id}"$'\t'"${x}"$'\t'"${y}"$'\t'"${text}"
  payload=$(printf '%s' "$raw" | base64 | tr -d '\n')
  sig=$(hash256 "${from}|${to}|${nonce}|${payload}|${MSG_SECRET}")

  tmp_file="$MSG_BUS_DIR/.tmp_${ts}_${from}_${to}_$$_${MSG_SEQ}.msg"
  out_file="$MSG_BUS_DIR/${ts}_${from}_${to}_$$_${MSG_SEQ}.msg"

  {
    printf 'from=%s\n' "$from"
    printf 'to=%s\n' "$to"
    printf 'nonce=%s\n' "$nonce"
    printf 'payload=%s\n' "$payload"
    printf 'sig=%s\n' "$sig"
  } > "$tmp_file"

  mv "$tmp_file" "$out_file"
}

parse_message_file() {
  local file="$1"
  local line key value
  [[ -f "$file" ]] || return 1
  MSG_FROM="" MSG_TO="" MSG_NONCE="" MSG_PAYLOAD="" MSG_SIG=""

  while IFS= read -r line || [[ -n "$line" ]]; do
    key="${line%%=*}"
    value="${line#*=}"
    case "$key" in
      from) MSG_FROM="$value" ;;
      to) MSG_TO="$value" ;;
      nonce) MSG_NONCE="$value" ;;
      payload) MSG_PAYLOAD="$value" ;;
      sig) MSG_SIG="$value" ;;
    esac
  done < "$file" || return 1
  return 0
}

consume_messages() {
  local receiver="$1"
  local callback_fn="$2"
  local file expected decoded mtype target x y text base

  shopt -s nullglob
  # Формат имени: ts_from_to_rand.msg, поэтому выбираем только сообщения "to=<receiver>".
  for file in "$MSG_BUS_DIR"/*_*_"$receiver"_*.msg; do
    [[ -f "$file" ]] || continue
    base="$(basename "$file")"
    if ! parse_message_file "$file"; then
      continue
    fi

    # Защита от ложных совпадений по шаблону имени.
    if [[ "$MSG_TO" != "$receiver" ]]; then
      continue
    fi

    expected=$(hash256 "${MSG_FROM}|${MSG_TO}|${MSG_NONCE}|${MSG_PAYLOAD}|${MSG_SECRET}")
    if [[ "$expected" != "$MSG_SIG" ]]; then
      "$callback_fn" "BAD_SIG" "$MSG_FROM" "$MSG_NONCE" "" "" "" "" "" "$file"
      mv "$file" "$MSG_ARCHIVE_DIR/${base}.bad" 2>/dev/null || true
      continue
    fi

    decoded=$(printf '%s' "$MSG_PAYLOAD" | base64 -d 2>/dev/null)
    IFS=$'\t' read -r mtype target x y text <<< "$decoded"
    "$callback_fn" "OK" "$MSG_FROM" "$MSG_NONCE" "$mtype" "$target" "$x" "$y" "$text" "$file"

    mv "$file" "$MSG_ARCHIVE_DIR/${base}.done" 2>/dev/null || true
  done
  shopt -u nullglob
}
