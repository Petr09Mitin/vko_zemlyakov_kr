#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=lib/common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib/common.sh"

ensure_dirs

declare -A pids_to_kill=()

collect_pid() {
  local pid="$1"
  [[ "$pid" =~ ^[0-9]+$ ]] || return
  (( pid == $$ )) && return
  if pid_alive "$pid"; then
    pids_to_kill["$pid"]=1
  fi
}

# 1) Собираем PID из pid-файлов.
shopt -s nullglob
for pid_file in "$ROOT_DIR"/runtime/pids/*.pid; do
  [[ -f "$pid_file" ]] || continue
  pid=$(cat "$pid_file" 2>/dev/null || true)
  collect_pid "$pid"
  rm -f "$pid_file"
done
shopt -u nullglob

# 2) Добираем "осиротевшие" процессы, которые были запущены start.sh.
while read -r pid cmd; do
  case "$cmd" in
    *"$ROOT_DIR/components/kp.sh"*|*"$ROOT_DIR/components/rls.sh"*|*"$ROOT_DIR/components/spro.sh"*|*"$ROOT_DIR/components/zrdn.sh"*)
      collect_pid "$pid"
      ;;
  esac
done < <(ps -eo pid=,args= 2>/dev/null || true)

# 3) Мягкая остановка.
for pid in "${!pids_to_kill[@]}"; do
  kill "$pid" 2>/dev/null || true
done

sleep 1

# 4) Принудительная остановка оставшихся.
for pid in "${!pids_to_kill[@]}"; do
  if pid_alive "$pid"; then
    kill -9 "$pid" 2>/dev/null || true
  fi
done

echo "Stopped"
