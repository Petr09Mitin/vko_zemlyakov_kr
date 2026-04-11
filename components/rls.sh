#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=lib/common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/common.sh"
# shellcheck source=lib/messages.sh
source "$ROOT_DIR/lib/messages.sh"

if [[ $# -ne 1 ]]; then
  echo "Usage: $0 <RLS1|RLS2|RLS3>" >&2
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

RLS_X="$(cfg X)"
RLS_Y="$(cfg Y)"
RLS_RANGE_M="$(( $(cfg RANGE_KM) * 1000 ))"
RLS_AZIMUTH="$(cfg AZIMUTH_TENTHS)"
RLS_SECTOR="$(cfg SECTOR_TENTHS)"
SPRO_RADIUS_M="$(( SPRO_RADIUS_KM * 1000 ))"

declare -A first_x
declare -A first_y
declare -A detected_sent
declare -A closed
declare -A last_seen_epoch
state_ttl_sec="${TARGET_STATE_TTL_SEC:-12}"

cleanup_stale_targets() {
  local now_epoch="$1" target_id last
  for target_id in "${!last_seen_epoch[@]}"; do
    last="${last_seen_epoch[$target_id]}"
    if (( now_epoch - last > state_ttl_sec )); then
      unset "last_seen_epoch[$target_id]"
      unset "first_x[$target_id]"
      unset "first_y[$target_id]"
      unset "detected_sent[$target_id]"
      unset "closed[$target_id]"
    fi
  done
}

send_event() {
  local event_type="$1" target_id="$2" x="$3" y="$4" text="$5"
  send_message "$COMPONENT" "KP" "$event_type" "$target_id" "$x" "$y" "$text"
}

on_message() {
  local status="$1" _from="$2" _nonce="$3" mtype="$4" _target_id="$5" _x="$6" _y="$7" _text="$8" _file="$9"

  if [[ "$status" == "BAD_SIG" ]]; then
    log_local "$COMPONENT" "НСД: получено сообщение с неверной подписью"
    return
  fi

  if [[ "$mtype" == "PING" ]]; then
    send_message "$COMPONENT" "KP" "PONG" "-" "0" "0" "pong"
  fi
}

log_local "$COMPONENT" "Запущен"

while true; do
  now_epoch="$(epoch_now)"
  consume_messages "$COMPONENT" on_message

  while IFS='|' read -r target_id tx ty _file; do
    [[ -n "$target_id" ]] || continue
    last_seen_epoch[$target_id]="$now_epoch"
    [[ "${closed[$target_id]:-0}" -eq 1 ]] && continue

    dist=$(distance_m "$RLS_X" "$RLS_Y" "$tx" "$ty")
    if (( dist > RLS_RANGE_M )); then
      continue
    fi

    bearing=$(angle_tenths "$RLS_X" "$RLS_Y" "$tx" "$ty")
    if ! in_sector "$bearing" "$RLS_AZIMUTH" "$RLS_SECTOR"; then
      continue
    fi

    if [[ "${detected_sent[$target_id]:-0}" -eq 0 ]]; then
      send_event "DETECTED" "$target_id" "$tx" "$ty" "Обнаружена цель"
      detected_sent[$target_id]=1
    fi

    if [[ -z "${first_x[$target_id]:-}" ]]; then
      first_x[$target_id]="$tx"
      first_y[$target_id]="$ty"
      continue
    fi

    speed=$(distance_m "${first_x[$target_id]}" "${first_y[$target_id]}" "$tx" "$ty")
    if (( speed == 0 )); then
      continue
    fi
    target_type=$(classify_target_by_speed "$speed")
    if [[ "$target_type" == "UNKNOWN" ]]; then
      continue
    fi
    if [[ "$target_type" == "BR" ]]; then
      if trajectory_intersects_circle_forward_ray \
        "${first_x[$target_id]}" "${first_y[$target_id]}" "$tx" "$ty" "$SPRO_X" "$SPRO_Y" "$SPRO_RADIUS_M"; then
        send_event "DIRECTION_TO_SPRO" "$target_id" "$tx" "$ty" "Цель движется в направлении СПРО"
      fi
    fi
    closed[$target_id]=1
  done < <(list_latest_targets)

  cleanup_stale_targets "$now_epoch"
  sleep "$POLL_INTERVAL"
done
