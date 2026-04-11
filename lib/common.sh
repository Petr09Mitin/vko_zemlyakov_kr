#!/usr/bin/env bash

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG_FILE="$ROOT_DIR/config/systems.conf"
DB_FILE="$ROOT_DIR/db/vko.db"
declare -Ag TARGET_ID_CACHE=()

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

require_commands() {
  local cmd
  local missing=()
  for cmd in "$@"; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
      missing+=("$cmd")
    fi
  done
  if (( ${#missing[@]} > 0 )); then
    echo "Missing required command(s): ${missing[*]}" >&2
    exit 1
  fi
}

require_common_tools() {
  require_commands awk base64 date find mv sha256sum stat tail xxd
}

require_kp_tools() {
  require_common_tools
  require_commands sqlite3
}

pid_alive() {
  local pid="$1"
  [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null
}

ensure_dirs() {
  mkdir -p "$ROOT_DIR/logs" "$ROOT_DIR/db" "$ROOT_DIR/runtime/pids" "$ROOT_DIR/runtime/state" \
    "$ROOT_DIR/messages/bus" "$ROOT_DIR/messages/archive" "$ROOT_DIR/temp"
}

time_now() {
  local human ns
  human="$(date '+%d.%m %H:%M:%S')"
  ns="$(epoch_nano_now)"
  printf '%s:%s\n' "$human" "$ns"
}

epoch_now() {
  date +%s
}

epoch_nano_now() {
  local ts
  ts="$(date +%s%N 2>/dev/null || true)"
  if [[ -z "$ts" || "$ts" == *N* ]]; then
    ts="$(epoch_now)000000000"
  fi
  printf '%s\n' "$ts"
}

file_mtime_epoch() {
  local file="$1" m
  m=$(stat -c %Y "$file" 2>/dev/null || true)
  if [[ -z "$m" ]]; then
    m=$(stat -f %m "$file" 2>/dev/null || true)
  fi
  [[ -n "$m" ]] || m=0
  printf '%s\n' "$m"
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
  local pid_file old_pid
  pid_file="$(pid_file_for "$component")"
  if [[ -f "$pid_file" ]]; then
    old_pid=$(cat "$pid_file" 2>/dev/null || true)
    if pid_alive "$old_pid"; then
      echo "$component is already running (pid=$old_pid)" >&2
      exit 0
    fi
  fi
  echo "$$" > "$pid_file"
  trap "rm -f '$pid_file'" EXIT INT TERM
}

hash256() {
  printf '%s' "$1" | sha256sum | cut -d' ' -f1
}

sql_escape() {
  local s="$1"
  s="${s//\'/\'\'}"
  printf '%s' "$s"
}

parse_target_xy() {
  local file="$1"
  local line x y
  [[ -f "$file" ]] || return 1
  line=$(<"$file")
  [[ "$line" =~ X:[[:space:]]*(-?[0-9]+) ]] || return 1
  x="${BASH_REMATCH[1]}"
  [[ "$line" =~ Y:[[:space:]]*(-?[0-9]+) ]] || return 1
  y="${BASH_REMATCH[1]}"
  if [[ -z "$x" || -z "$y" ]]; then
    return 1
  fi
  printf '%s %s\n' "$x" "$y"
}

extract_target_id() {
  local file="$1"
  local name
  name="$(basename "$file")"

  if [[ "$name" =~ ^[0-9a-f]{6}[bsr]$ ]]; then
    echo "$name"
    return 0
  fi

  # Поддержка формата, где имя файла - hex, а ID зашит в нечетных байтах.
  if [[ "$name" =~ ^[0-9a-fA-F]{28,}$ ]] && (( ${#name} % 2 == 0 )); then
    local i id="" pair ch
    for ((i=2; i<=26; i+=4)); do
      (( i + 2 <= ${#name} )) || return 1
      pair="${name:$i:2}"
      printf -v ch '%b' "\\x${pair}"
      id+="${ch,,}"
    done
    if [[ "$id" =~ ^[0-9a-f]{6}[bsr]$ ]]; then
      echo "$id"
      return 0
    fi
  fi

  return 1
}

target_id_from_name_cached() {
  local name="$1"
  local id
  if [[ -v TARGET_ID_CACHE["$name"] ]]; then
    id="${TARGET_ID_CACHE[$name]}"
    [[ -n "$id" ]] || return 1
    printf '%s\n' "$id"
    return 0
  fi

  if id=$(extract_target_id "$name"); then
    TARGET_ID_CACHE["$name"]="$id"
    printf '%s\n' "$id"
    return 0
  fi

  TARGET_ID_CACHE["$name"]=""
  return 1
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

trajectory_intersects_circle_forward_ray() {
  local x1="$1" y1="$2" x2="$3" y2="$4" cx="$5" cy="$6" radius="$7"
  local hit

  hit="$(awk -v x1="$x1" -v y1="$y1" -v x2="$x2" -v y2="$y2" -v cx="$cx" -v cy="$cy" -v r="$radius" '
    BEGIN{
      vx=x2-x1; vy=y2-y1;
      ox=x2-cx; oy=y2-cy;
      a=vx*vx + vy*vy;
      if (a == 0) { print 0; exit }
      b=2*(ox*vx + oy*vy);
      c=ox*ox + oy*oy - r*r;
      d=b*b - 4*a*c;
      if (d < 0) { print 0; exit }
      s=sqrt(d);
      t1=(-b-s)/(2*a);
      t2=(-b+s)/(2*a);
      if (t1 >= 0 || t2 >= 0) { print 1; exit }
      print 0;
    }'
  )"

  [[ "$hit" == "1" ]]
}

list_latest_targets() {
  local targets_dir="${GEN_TARGETS_DIR:-/tmp/GenTargets/Targets}"
  local now stale_sec scan_margin scan_from
  shopt -s nullglob
  declare -A best_file
  declare -A best_mtime
  local f id m m_int x y

  now="$(epoch_now)"
  stale_sec="${TARGET_STALE_SEC:-3}"
  scan_margin="${TARGET_SCAN_MARGIN_SEC:-2}"
  scan_from=$(( now - stale_sec - scan_margin ))
  (( scan_from < 0 )) && scan_from=0

  if find "$targets_dir" -maxdepth 1 -type f -printf '' >/dev/null 2>&1; then
    while IFS='|' read -r m f; do
      [[ -n "$f" ]] || continue
      m_int="${m%.*}"
      [[ -n "$m_int" ]] || continue
      (( m_int >= scan_from )) || continue
      if ! id=$(target_id_from_name_cached "$(basename "$f")"); then
        continue
      fi
      if [[ -z "${best_mtime[$id]:-}" || "$m_int" -ge "${best_mtime[$id]}" ]]; then
        best_mtime[$id]="$m_int"
        best_file[$id]="$f"
      fi
    done < <(find "$targets_dir" -maxdepth 1 -type f -newermt "@$scan_from" -printf '%T@|%p\n' 2>/dev/null)
  elif find "$targets_dir" -maxdepth 1 -type f -newermt "@$scan_from" >/dev/null 2>&1; then
    while IFS= read -r f; do
      [[ -n "$f" && -f "$f" ]] || continue
      if ! id=$(target_id_from_name_cached "$(basename "$f")"); then
        continue
      fi
      m=$(file_mtime_epoch "$f")
      (( m >= scan_from )) || continue
      if [[ -z "${best_mtime[$id]:-}" || "$m" -ge "${best_mtime[$id]}" ]]; then
        best_mtime[$id]="$m"
        best_file[$id]="$f"
      fi
    done < <(find "$targets_dir" -maxdepth 1 -type f -newermt "@$scan_from" 2>/dev/null)
  else
    for f in "$targets_dir"/*; do
      [[ -f "$f" ]] || continue
      if ! id=$(target_id_from_name_cached "$(basename "$f")"); then
        continue
      fi
      m=$(file_mtime_epoch "$f")
      (( m >= scan_from )) || continue
      if [[ -z "${best_mtime[$id]:-}" || "$m" -ge "${best_mtime[$id]}" ]]; then
        best_mtime[$id]="$m"
        best_file[$id]="$f"
      fi
    done
  fi

  for id in "${!best_file[@]}"; do
    if (( now - best_mtime[$id] > stale_sec )); then
      continue
    fi
    if read -r x y < <(parse_target_xy "${best_file[$id]}"); then
      printf '%s|%s|%s|%s\n' "$id" "$x" "$y" "${best_file[$id]}"
    fi
  done
  shopt -u nullglob
}
