#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=lib/common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/common.sh"
# shellcheck source=lib/messages.sh
source "$ROOT_DIR/lib/messages.sh"

if [[ $# -ne 1 ]]; then
  echo "Usage: $0 <ZRDN1|ZRDN2|ZRDN3>" >&2
  exit 1
fi

COMPONENT="$1"

load_config
require_supported_env
require_common_tools
ensure_dirs
ensure_single_instance "$COMPONENT"

cfg() {
  local name="$1"
  local var="${COMPONENT}_${name}"
  echo "${!var}"
}

ZRDN_X="$(cfg X)"
ZRDN_Y="$(cfg Y)"
RADIUS_M="$(( $(cfg RADIUS_KM) * 1000 ))"
ammo="$ZRDN_AMMO_MAX"
last_reload="$(epoch_now)"
ammo_empty_reported=0

declare -A first_x
declare -A first_y
declare -A target_type
declare -A detected_sent
declare -A ignore_target
declare -A shot_pending
declare -A shot_no
declare -A shot_x
declare -A shot_y
declare -A shot_seen_after
declare -A shot_seen_x
declare -A shot_seen_y

auto_reload_if_needed() {
  local now="$1"
  if (( now - last_reload >= RELOAD_INTERVAL_SEC )); then
    if (( ammo < ZRDN_AMMO_MAX )); then
      ammo="$ZRDN_AMMO_MAX"
      ammo_empty_reported=0
      send_message "$COMPONENT" "KP" "AMMO_RELOADED" "-" "0" "0" "Боекомплект пополнен"
      log_local "$COMPONENT" "Боекомплект пополнен до $ammo"
    fi
    last_reload="$now"
  fi
}

send_event() {
  local event_type="$1" target_id="$2" x="$3" y="$4" text="$5"
  send_message "$COMPONENT" "KP" "$event_type" "$target_id" "$x" "$y" "$text"
  log_local "$COMPONENT" "$text id:$target_id x:$x y:$y"
}

on_message() {
  local status="$1" _from="$2" _nonce="$3" mtype="$4" _target_id="$5" _x="$6" _y="$7" _text="$8" _file="$9"
  if [[ "$status" == "BAD_SIG" ]]; then
    log_local "$COMPONENT" "НСД: получено сообщение с неверной подписью"
    return
  fi
  if [[ "$mtype" == "PING" ]]; then
    send_message "$COMPONENT" "KP" "PONG" "-" "0" "0" "pong"
  elif [[ "$mtype" == "RELOAD" ]]; then
    ammo="$ZRDN_AMMO_MAX"
    ammo_empty_reported=0
    send_message "$COMPONENT" "KP" "AMMO_RELOADED" "-" "0" "0" "Боекомплект пополнен по команде КП"
  fi
}

log_local "$COMPONENT" "Запущен"

while true; do
  consume_messages "$COMPONENT" on_message
  now="$(epoch_now)"
  auto_reload_if_needed "$now"

  declare -A present_now=()

  while IFS='|' read -r target_id tx ty _file; do
    [[ -n "$target_id" ]] || continue
    present_now[$target_id]=1

    if [[ "${shot_pending[$target_id]:-0}" -eq 1 ]]; then
      if [[ "$tx" != "${shot_x[$target_id]:-}" || "$ty" != "${shot_y[$target_id]:-}" ]]; then
        if [[ "${shot_seen_after[$target_id]:-0}" -eq 0 ]]; then
          shot_seen_after[$target_id]=1
          shot_seen_x[$target_id]="$tx"
          shot_seen_y[$target_id]="$ty"
        elif [[ "$tx" != "${shot_seen_x[$target_id]:-}" || "$ty" != "${shot_seen_y[$target_id]:-}" ]]; then
          send_event "MISS" "$target_id" "0" "0" "Промах после пуска №${shot_no[$target_id]:-1}"
          shot_pending[$target_id]=0
          shot_seen_after[$target_id]=0
        fi
      fi
      continue
    fi

    [[ "${ignore_target[$target_id]:-0}" -eq 1 ]] && continue

    dist=$(distance_m "$ZRDN_X" "$ZRDN_Y" "$tx" "$ty")
    if (( dist > RADIUS_M )); then
      continue
    fi

    if [[ "${detected_sent[$target_id]:-0}" -eq 0 ]]; then
      send_event "DETECTED" "$target_id" "$tx" "$ty" "${COMPONENT} обнаружил цель"
      detected_sent[$target_id]=1
    fi

    if [[ -z "${first_x[$target_id]:-}" ]]; then
      first_x[$target_id]="$tx"
      first_y[$target_id]="$ty"
      continue
    fi

    if [[ -z "${target_type[$target_id]:-}" ]]; then
      speed=$(distance_m "${first_x[$target_id]}" "${first_y[$target_id]}" "$tx" "$ty")
      if (( speed == 0 )); then
        continue
      fi
      target_type[$target_id]="$(classify_target_by_speed "$speed")"
      if [[ "${target_type[$target_id]}" == "UNKNOWN" ]]; then
        continue
      fi
      if [[ "${target_type[$target_id]}" != "PLANE" && "${target_type[$target_id]}" != "CRUISE" ]]; then
        ignore_target[$target_id]=1
        continue
      fi
    fi

    if (( ammo <= 0 )); then
      if (( ammo_empty_reported == 0 )); then
        send_event "AMMO_EMPTY" "-" "0" "0" "Боекомплект закончился, только обнаружение"
        ammo_empty_reported=1
      fi
      continue
    fi

    mkdir -p "$GEN_DESTROY_DIR"
    printf '%s\n' "$COMPONENT" > "$GEN_DESTROY_DIR/$target_id"

    shot_no[$target_id]="$(( ${shot_no[$target_id]:-0} + 1 ))"
    send_event "SHOT" "$target_id" "$tx" "$ty" "Пуск ракеты №${shot_no[$target_id]}"
    ammo=$(( ammo - 1 ))
    shot_pending[$target_id]=1
    shot_x[$target_id]="$tx"
    shot_y[$target_id]="$ty"
    shot_seen_after[$target_id]=0
    shot_seen_x[$target_id]="$tx"
    shot_seen_y[$target_id]="$ty"
  done < <(list_latest_targets)

  for target_id in "${!shot_pending[@]}"; do
    [[ "${shot_pending[$target_id]}" -eq 1 ]] || continue

    if [[ -z "${present_now[$target_id]:-}" ]]; then
      send_event "DESTROYED" "$target_id" "0" "0" "Цель поражена после пуска №${shot_no[$target_id]:-1}"
      shot_pending[$target_id]=0
      shot_seen_after[$target_id]=0
      ignore_target[$target_id]=1
      continue
    fi

  done

  sleep "$POLL_INTERVAL"
done
