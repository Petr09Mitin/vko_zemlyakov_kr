#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=lib/common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/common.sh"
# shellcheck source=lib/messages.sh
source "$ROOT_DIR/lib/messages.sh"
# shellcheck source=lib/db.sh
source "$ROOT_DIR/lib/db.sh"

load_config
require_supported_env
ensure_dirs
ensure_single_instance "KP"
db_init

COMPONENT="KP"
components=("RLS1" "RLS2" "RLS3" "SPRO" "ZRDN1" "ZRDN2" "ZRDN3")

declare -A last_pong
declare -A health_state

for c in "${components[@]}"; do
  last_pong[$c]=0
  health_state[$c]="UNKNOWN"
done

main_log_file="$ROOT_DIR/logs/main.log"

write_main_log() {
  local from="$1" text="$2" target_id="$3" x="$4" y="$5"
  printf '%s %s %s id:%s x:%s y:%s\n' "$(time_now)" "$from" "$text" "${target_id:--}" "${x:--}" "${y:--}" >> "$main_log_file"
  rotate_log_if_needed "$main_log_file"
}

kp_on_message() {
  local status="$1" from="$2" nonce="$3" mtype="$4" target_id="$5" x="$6" y="$7" text="$8" _file="$9"
  local now_text now_epoch shot_key

  now_text="$(time_now)"
  now_epoch="$(epoch_now)"

  if [[ "$status" == "BAD_SIG" ]]; then
    log_local "$COMPONENT" "НСД: неверная подпись от ${from} nonce=${nonce}"
    write_main_log "SECURITY" "НСД (подпись) от ${from}" "-" "-" "-"
    insert_event "$now_text" "SECURITY" "NSD_BAD_SIG" "-" "0" "0" "bad signature"
    return
  fi

  if message_nonce_exists "$nonce"; then
    log_local "$COMPONENT" "НСД: повтор nonce=${nonce} от ${from}"
    write_main_log "SECURITY" "НСД (повтор сообщения) от ${from}" "-" "-" "-"
    insert_event "$now_text" "SECURITY" "NSD_REPLAY" "-" "0" "0" "replay detected"
    return
  fi
  store_message_nonce "$nonce" "$from" "$now_text"

  if [[ "$mtype" == "PONG" ]]; then
    last_pong[$from]="$now_epoch"
    if [[ "${health_state[$from]}" != "UP" ]]; then
      health_state[$from]="UP"
      write_main_log "$from" "работоспособность восстановлена" "-" "-" "-"
      insert_health "$now_text" "$from" "UP"
    fi
    return
  fi

  write_main_log "$from" "$text" "$target_id" "$x" "$y"
  log_local "$from" "$mtype $text id:${target_id:--} x:${x:--} y:${y:--}"
  insert_event "$now_text" "$from" "$mtype" "${target_id:--}" "${x:-0}" "${y:-0}" "$text"

  if [[ "$mtype" == "SHOT" || "$mtype" == "MISS" || "$mtype" == "DESTROYED" ]]; then
    shot_key=$(hash256 "${from}|${target_id}|${mtype}|${nonce}")
    insert_shot "$now_text" "$from" "$target_id" "$mtype" "$shot_key"
  fi
}

last_health_check=0

log_local "$COMPONENT" "Запущен"

while true; do
  consume_messages "$COMPONENT" kp_on_message

  now_epoch="$(epoch_now)"
  if (( now_epoch - last_health_check >= HEALTH_INTERVAL )); then
    for c in "${components[@]}"; do
      send_message "$COMPONENT" "$c" "PING" "-" "0" "0" "ping"
    done
    last_health_check="$now_epoch"
  fi

  for c in "${components[@]}"; do
    last="${last_pong[$c]}"
    if (( last == 0 )); then
      continue
    fi
    if (( now_epoch - last > HEALTH_INTERVAL * 2 )); then
      if [[ "${health_state[$c]}" != "DOWN" ]]; then
        health_state[$c]="DOWN"
        write_main_log "$c" "потеря связи" "-" "-" "-"
        insert_health "$(time_now)" "$c" "DOWN"
      fi
    fi
  done

  sleep "$POLL_INTERVAL"
done
