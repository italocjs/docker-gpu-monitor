#!/usr/bin/env bash
set -euo pipefail

SERVICE_NAME="jellyfin-gpu-watchdog.service"
SCRIPT_NAME="docker-gpu-monitor.sh"
SYSTEMD_PATH="/etc/systemd/system/${SERVICE_NAME}"
SCRIPT_SOURCE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

usage() {
  cat <<EOF
Usage: sudo ./install.sh <install|uninstall|status|restart>

Always installs service running as root. Keep this folder in a fixed path.
EOF
}

need_root() { [ "${EUID}" -eq 0 ] || { echo "Run as root (use sudo)." >&2; exit 1; }; }

ensure_script() {
  if [ ! -f "${SCRIPT_SOURCE_DIR}/${SCRIPT_NAME}" ]; then
    echo "Script ${SCRIPT_NAME} not found" >&2; exit 1
  fi
}

write_unit() {
  local log_dir="${SCRIPT_SOURCE_DIR}/logs"
  mkdir -p "$log_dir"
  local logfile="${log_dir}/jellyfin-gpu-watchdog.log"
  touch "$logfile"
  cat >"$SYSTEMD_PATH" <<UNIT
[Unit]
Description=Jellyfin GPU Watchdog
After=network.target docker.service
Requires=docker.service

[Service]
Type=simple
User=root
Group=root
WorkingDirectory=${SCRIPT_SOURCE_DIR}
Environment=LOGFILE=${logfile}
ExecStart=${SCRIPT_SOURCE_DIR}/${SCRIPT_NAME}
Restart=always
RestartSec=10
StandardOutput=journal
StandardError=journal

[Install]
WantedBy=multi-user.target
UNIT
}

install_service() {
  need_root
  ensure_script
  if [[ "$SCRIPT_SOURCE_DIR" =~ [[:space:]] ]]; then
    echo "[ERROR] Installation path contains spaces: '$SCRIPT_SOURCE_DIR'" >&2
    echo "Move this directory to a path without spaces (e.g. /root/docker-gpu-monitor or /opt/docker-gpu-monitor) and rerun." >&2
    exit 1
  fi
  systemctl stop "$SERVICE_NAME" 2>/dev/null || true
  systemctl disable "$SERVICE_NAME" 2>/dev/null || true
  write_unit
  systemctl daemon-reload
  systemctl enable --now "$SERVICE_NAME"
  echo "Installed & started. Use ./install.sh status"
}

uninstall_service() {
  need_root
  systemctl stop "$SERVICE_NAME" 2>/dev/null || true
  systemctl disable "$SERVICE_NAME" 2>/dev/null || true
  rm -f "$SYSTEMD_PATH"
  systemctl daemon-reload
  echo "Removed service"
}

status_service() {
  systemctl status "$SERVICE_NAME" --no-pager || true
  echo
  journalctl -u "$SERVICE_NAME" -n 20 --no-pager || true
  echo
  local lf="${SCRIPT_SOURCE_DIR}/logs/jellyfin-gpu-watchdog.log"
  if [ -f "$lf" ]; then
    echo "--- Live log tail (Ctrl+C to stop) ---"
    echo "(File: $lf)"
    tail -n 50 -f "$lf"
  else
    echo "[WARN] Log file not found: $lf"
    echo "Use: journalctl -fu $SERVICE_NAME"
  fi
}

restart_service() { need_root; systemctl restart "$SERVICE_NAME"; status_service; }

cmd=${1:-}
case "$cmd" in
  install)   install_service ;;
  uninstall) uninstall_service ;;
  status)    status_service ;;
  restart)   restart_service ;;
  *) usage; exit 1 ;;
esac
