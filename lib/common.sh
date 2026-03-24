#!/usr/bin/env bash

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG_FILE="$ROOT_DIR/config/systems.conf"
DB_FILE="$ROOT_DIR/db/vko.db"

load_config() {
  if [[ ! -f "$CONFIG_FILE" ]]; then
    echo "Config not found: $CONFIG_FILE" >&2
    exit 1
  fi
  # shellcheck disable=SC1090
  source "$CONFIG_FILE"
}

require_supported_env() {
  if [[ -z "${BASH_VERSION:-}" ]]; then
    echo "Only bash is supported" >&2
    exit 1
  fi
  if [[ "${EUID:-$(id -u)}" -eq 0 ]]; then
    echo "Run as non-root user" >&2
    exit 1
  fi
  if [[ "$OSTYPE" != linux* ]]; then
    echo "Only Linux is supported" >&2
    exit 1
  fi
}

ensure_dirs() {
  mkdir -p "$ROOT_DIR/logs" "$ROOT_DIR/db" "$ROOT_DIR/runtime/pids" "$ROOT_DIR/runtime/state" \
    "$ROOT_DIR/messages/bus" "$ROOT_DIR/messages/archive" "$ROOT_DIR/temp"
}

time_now() {
  date '+%d.%m %H:%M:%S'
}

epoch_now() {
  date +%s
}

rotate_log_if_needed() {
  local file="$1"
  local max_lines="${LOG_MAX_LINES:-6000}"
  local keep_lines="${LOG_KEEP_LINES:-4000}"
  [[ -f "$file" ]] || return 0
  local line_count
  line_count=$(wc -l < "$file" 2>/dev/null || echo 0)
  if (( line_count > max_lines )); then
    tail -n "$keep_lines" "$file" > "$file.tmp" && mv "$file.tmp" "$file"
  fi
}

log_local() {
  local component="$1"
  local text="$2"
  local file="$ROOT_DIR/logs/${component}.log"
  printf '%s %s %s\n' "$(time_now)" "$component" "$text" >> "$file"
  rotate_log_if_needed "$file"
}

pid_file_for() {
  local component="$1"
  echo "$ROOT_DIR/runtime/pids/${component}.pid"
}

ensure_single_instance() {
  local component="$1"
  local pid_file
  pid_file="$(pid_file_for "$component")"
  if [[ -f "$pid_file" ]]; then
    local old_pid
    old_pid=$(cat "$pid_file" 2>/dev/null || true)
    if [[ -n "$old_pid" ]] && kill -0 "$old_pid" 2>/dev/null; then
      echo "$component is already running (pid=$old_pid)" >&2
      exit 0
    fi
  fi
  echo "$$" > "$pid_file"
  trap "rm -f '$pid_file'" EXIT INT TERM
}

hash256() {
  local input="$1"
  if command -v sha256sum >/dev/null 2>&1; then
    printf '%s' "$input" | sha256sum | awk '{print $1}'
  else
    printf '%s' "$input" | shasum -a 256 | awk '{print $1}'
  fi
}

sql_escape() {
  local s="$1"
  s="${s//\'/\'\'}"
  printf '%s' "$s"
}

parse_target_xy() {
  local file="$1"
  local x y
  x=$(grep -Eo 'X:[[:space:]]*-?[0-9]+' "$file" 2>/dev/null | head -n1 | sed -E 's/X:[[:space:]]*//')
  y=$(grep -Eo 'Y:[[:space:]]*-?[0-9]+' "$file" 2>/dev/null | head -n1 | sed -E 's/Y:[[:space:]]*//')
  if [[ -z "$x" || -z "$y" ]]; then
    return 1
  fi
  printf '%s %s\n' "$x" "$y"
}

extract_target_id() {
  local file="$1"
  local name
  name="$(basename "$file")"

  if [[ "$name" =~ ^[A-Za-z0-9]{7}$ ]]; then
    echo "$name"
    return 0
  fi

  # Поддержка формата, где ID зашит в hex-имя с чередованием байтов.
  if [[ "$name" =~ ^[0-9a-fA-F]{30,}$ ]]; then
    local core="${name%??}"
    local i hex_id=""
    for ((i=2; i<=14; i+=2)); do
      hex_id+="${core:$((i*2-2)):2}"
    done
    local decoded
    decoded=$(printf '%s' "$hex_id" | xxd -r -p 2>/dev/null | tr -cd '[:alnum:]')
    if [[ "$decoded" =~ ^[A-Za-z0-9]{7}$ ]]; then
      echo "$decoded"
      return 0
    fi
  fi

  # Универсальный fallback.
  echo "${name:0:7}"
}

distance_m() {
  local x1="$1" y1="$2" x2="$3" y2="$4"
  awk -v x1="$x1" -v y1="$y1" -v x2="$x2" -v y2="$y2" \
    'BEGIN{dx=x2-x1; dy=y2-y1; printf "%.0f", sqrt(dx*dx + dy*dy)}'
}

angle_tenths() {
  local x1="$1" y1="$2" x2="$3" y2="$4"
  awk -v x1="$x1" -v y1="$y1" -v x2="$x2" -v y2="$y2" \
    'BEGIN{dx=x2-x1; dy=y2-y1; a=atan2(dy,dx)*180/3.1415926535; if(a<0)a+=360; printf "%.0f", a*10}'
}

in_sector() {
  local angle="$1" center="$2" width="$3"
  if (( width >= 3600 )); then
    return 0
  fi
  local half=$(( width / 2 ))
  local start=$(( (center - half + 3600) % 3600 ))
  local end=$(( (center + half) % 3600 ))
  if (( start <= end )); then
    (( angle >= start && angle <= end ))
  else
    (( angle >= start || angle <= end ))
  fi
}

classify_target_by_speed() {
  local speed="$1"
  if (( speed >= 8000 && speed <= 10000 )); then
    echo "BR"
  elif (( speed >= 250 && speed <= 1000 )); then
    echo "CRUISE"
  elif (( speed >= 50 && speed <= 249 )); then
    echo "PLANE"
  else
    echo "UNKNOWN"
  fi
}

moving_to_point() {
  local x1="$1" y1="$2" x2="$3" y2="$4" px="$5" py="$6"
  local d1 d2
  d1=$(distance_m "$x1" "$y1" "$px" "$py")
  d2=$(distance_m "$x2" "$y2" "$px" "$py")
  (( d2 < d1 ))
}

list_latest_targets() {
  local targets_dir="${GEN_TARGETS_DIR:-/tmp/GenTargets/Targets}"
  shopt -s nullglob
  declare -A best_file
  declare -A best_mtime
  local f id m x y

  for f in "$targets_dir"/*; do
    [[ -f "$f" ]] || continue
    id=$(extract_target_id "$f")
    m=$(stat -c %Y "$f" 2>/dev/null || echo 0)
    if [[ -z "${best_mtime[$id]:-}" || "$m" -ge "${best_mtime[$id]}" ]]; then
      best_mtime[$id]="$m"
      best_file[$id]="$f"
    fi
  done

  for id in "${!best_file[@]}"; do
    if read -r x y < <(parse_target_xy "${best_file[$id]}"); then
      printf '%s|%s|%s|%s\n' "$id" "$x" "$y" "${best_file[$id]}"
    fi
  done
  shopt -u nullglob
}
