#!/bin/bash

# Resolve script directory (handles symlinks)
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Load .env if present; but don't override pre-set LOGFILE from environment (e.g., systemd)
if [ -f "$SCRIPT_DIR/.env" ]; then
    if [ -n "${LOGFILE+x}" ]; then
        __PRESET_LOGFILE="$LOGFILE"
    fi
    # shellcheck disable=SC1091
    . "$SCRIPT_DIR/.env"
    if [ -n "${__PRESET_LOGFILE:-}" ]; then
        LOGFILE="$__PRESET_LOGFILE"
        unset __PRESET_LOGFILE
    fi
fi

# Defaults (used if not set by .env)
CONTAINER_NAME=${CONTAINER_NAME:-jellyfin}
FFMPEG_PATH=${FFMPEG_PATH:-/usr/lib/jellyfin-ffmpeg/ffmpeg}
LOGFILE=${LOGFILE:-./logs/logfile}
# If LOGFILE is relative, anchor it to the script directory
case "$LOGFILE" in
    /*) ;; # absolute, leave
    *) LOGFILE="$SCRIPT_DIR/${LOGFILE#./}" ;;
esac
CHECK_INTERVAL_MINUTES=${CHECK_INTERVAL_MINUTES:-30}
INITIAL_WAIT_MINUTES=${INITIAL_WAIT_MINUTES:-2}
VERSION="1.3.1"

# Ensure log directory exists (after normalization)
mkdir -p "$(dirname "$LOGFILE")"

# ----------------------
# Optional Telegram notify
# Env vars (in .env):
#   TELEGRAM_BOT_TOKEN=xxxxxxxx
#   TELEGRAM_CHAT_ID=123456
#   TELEGRAM_TOPIC_ID=optionalThread
#   TELEGRAM_DISABLE=true  (to disable without editing script)
# ----------------------
# Backward compatibility: if legacy ENABLE_TELEGRAM_NOTIFICATION is provided
# and TELEGRAM_DISABLE is unset, map ENABLE=true -> disable=false, ENABLE=false -> disable=true
if [ -z "${TELEGRAM_DISABLE+x}" ] && [ -n "${ENABLE_TELEGRAM_NOTIFICATION:-}" ]; then
    case "${ENABLE_TELEGRAM_NOTIFICATION}" in
        [Tt][Rr][Uu][Ee]|1|yes|YES) TELEGRAM_DISABLE=false ;;
        [Ff][Aa][Ll][Ss][Ee]|0|no|NO) TELEGRAM_DISABLE=true ;;
    esac
fi
TELEGRAM_DISABLE=${TELEGRAM_DISABLE:-false}
# Backward compatibility: OPTIONAL_TOPIC_ID -> TELEGRAM_TOPIC_ID
if [ -z "${TELEGRAM_TOPIC_ID:-}" ] && [ -n "${OPTIONAL_TOPIC_ID:-}" ]; then
    TELEGRAM_TOPIC_ID="$OPTIONAL_TOPIC_ID"
fi
telegram_send() {
    local msg="$1"
    [ -z "$msg" ] && return 0
    # Disabled: silent return
    if [ "$TELEGRAM_DISABLE" = true ]; then
        return 0
    fi
    # Missing credentials: log an error (once per runtime)
    if [ -z "${TELEGRAM_BOT_TOKEN:-}" ] || [ -z "${TELEGRAM_CHAT_ID:-}" ]; then
        if [ -z "${__TELEGRAM_MISSING_NOTIFIED:-}" ]; then
            log "❌ Telegram notification skipped: missing TELEGRAM_BOT_TOKEN or TELEGRAM_CHAT_ID"
            __TELEGRAM_MISSING_NOTIFIED=1
        fi
        return 1
    fi
    local url="https://api.telegram.org/bot${TELEGRAM_BOT_TOKEN}/sendMessage"
    local -a args=(--silent --show-error -X POST "$url" \
        --data-urlencode "chat_id=${TELEGRAM_CHAT_ID}" \
        --data-urlencode "text=${msg}")
    if [ -n "${TELEGRAM_TOPIC_ID:-}" ]; then
        args+=(--data-urlencode "message_thread_id=${TELEGRAM_TOPIC_ID}")
    fi
    curl "${args[@]}" >/dev/null 2>&1 || true
}

log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') | $1" | tee -a "$LOGFILE"
}

check_gpu_with_output() {
    docker exec "$CONTAINER_NAME" "$FFMPEG_PATH" -init_hw_device cuda=cu:0 \
        -hide_banner -loglevel error -f lavfi -i nullsrc -c:v h264_nvenc -t 2 -f null - 2>&1
    return $?
}

runFirstCheck() {
    log "🔍 Running first NVENC check..."

    OUTPUT=$(check_gpu_with_output)
    RESULT=$?

    if [ $RESULT -eq 0 ]; then
        log "✅ GPU NVENC is working."
    telegram_send "✅ Jellyfin NVENC OK (initial) – monitoring every ${CHECK_INTERVAL_MINUTES}m"
        LAST_STATE="working"
    else
        log "❌ GPU NVENC FAILED on first check! Exit code: $RESULT"
        log "🔍 FFmpeg output:"
        echo "$OUTPUT" | tee -a "$LOGFILE"

        FAILURE_MSG="❌ Jellyfin GPU NVENC FAILED on startup!

🔍 Error Details:
Exit Code: $RESULT
Output: ${OUTPUT:0:500}$([ ${#OUTPUT} -gt 500 ] && echo "...")

🔄 Attempting container restart..."
    telegram_send "$FAILURE_MSG"
        LAST_STATE="failed"

        log "🔁 Restarting container '$CONTAINER_NAME'..."
        docker restart "$CONTAINER_NAME" | tee -a "$LOGFILE"

        log "⏳ Waiting $INITIAL_WAIT_MINUTES minutes before re-check..."
        sleep $((INITIAL_WAIT_MINUTES * 60))

        log "🔄 Rechecking GPU NVENC after restart..."
        OUTPUT_AFTER_RESTART=$(check_gpu_with_output)
        RESULT_AFTER_RESTART=$?

        if [ $RESULT_AFTER_RESTART -eq 0 ]; then
            log "✅ GPU NVENC is now working after container restart."
            telegram_send "✅ Jellyfin NVENC restored after automatic restart"
            LAST_STATE="working"
        else
            log "❌ GPU NVENC STILL NOT WORKING after restart. Exit code: $RESULT_AFTER_RESTART"
            log "🔍 FFmpeg output after restart:"
            echo "$OUTPUT_AFTER_RESTART" | tee -a "$LOGFILE"

            CRITICAL_MSG="🚨 CRITICAL: Jellyfin GPU NVENC STILL FAILED after restart!

🔍 Post-restart Details:
Exit Code: $RESULT_AFTER_RESTART
Output: ${OUTPUT_AFTER_RESTART:0:500}$([ ${#OUTPUT_AFTER_RESTART} -gt 500 ] && echo "...")

⚠️ Manual intervention may be required!"
            telegram_send "$CRITICAL_MSG"
            LAST_STATE="critical"
        fi
    fi
}

runCheck() {
    log "Running NVENC check inside container '$CONTAINER_NAME'..."

    OUTPUT=$(check_gpu_with_output)
    RESULT=$?

    if [ $RESULT -eq 0 ]; then
        log "✅ GPU NVENC is working."

        # Only notify if recovering from failure
        if [ "$LAST_STATE" = "failed" ] || [ "$LAST_STATE" = "critical" ]; then
            telegram_send "✅ Jellyfin NVENC recovered"
            LAST_STATE="working"
        fi
        # Silent monitoring if already working

    else
        log "❌ GPU NVENC FAILED! Exit code: $RESULT"
        log "🔍 FFmpeg output:"
        echo "$OUTPUT" | tee -a "$LOGFILE"

        # Only notify if this is a new failure (state change)
        if [ "$LAST_STATE" != "failed" ] && [ "$LAST_STATE" != "critical" ]; then
            FAILURE_MSG="❌ Jellyfin GPU NVENC FAILED!

🔍 Error Details:
Exit Code: $RESULT
Output: ${OUTPUT:0:500}$([ ${#OUTPUT} -gt 500 ] && echo "...")

🔄 Attempting container restart..."
            telegram_send "$FAILURE_MSG"
        fi

        LAST_STATE="failed"

        log "🔁 Restarting container '$CONTAINER_NAME'..."
        docker restart "$CONTAINER_NAME" | tee -a "$LOGFILE"

        log "⏳ Waiting $INITIAL_WAIT_MINUTES minutes before re-check..."
        sleep $((INITIAL_WAIT_MINUTES * 60))

        log "🔄 Rechecking GPU NVENC after restart..."
        OUTPUT_AFTER_RESTART=$(check_gpu_with_output)
        RESULT_AFTER_RESTART=$?

        if [ $RESULT_AFTER_RESTART -eq 0 ]; then
            log "✅ GPU NVENC is now working after container restart."
            telegram_send "✅ Jellyfin NVENC restored after container restart"
            LAST_STATE="working"
        else
            log "❌ GPU NVENC STILL NOT WORKING after restart. Exit code: $RESULT_AFTER_RESTART"
            log "🔍 FFmpeg output after restart:"
            echo "$OUTPUT_AFTER_RESTART" | tee -a "$LOGFILE"

            # Only send critical notification if not already in critical state
            if [ "$LAST_STATE" != "critical" ]; then
                CRITICAL_MSG="🚨 CRITICAL: Jellyfin GPU NVENC STILL FAILED after restart!

🔍 Post-restart Details:
Exit Code: $RESULT_AFTER_RESTART
Output: ${OUTPUT_AFTER_RESTART:0:500}$([ ${#OUTPUT_AFTER_RESTART} -gt 500 ] && echo "...")

⚠️ Manual intervention may be required!"
                telegram_send "$CRITICAL_MSG"
            fi
            LAST_STATE="critical"
        fi
    fi
}

log "⏳ Starting Jellyfin GPU Watchdog v$VERSION: waiting $INITIAL_WAIT_MINUTES minutes before first GPU check to allow system initialization..."
telegram_send "🚀 Jellyfin GPU Watchdog v$VERSION started
Container: $CONTAINER_NAME
Interval: ${CHECK_INTERVAL_MINUTES}m
Initial wait: ${INITIAL_WAIT_MINUTES}m"
sleep $((INITIAL_WAIT_MINUTES * 60))

# Initialize state tracking
LAST_STATE="unknown"

# Run first check outside the loop
runFirstCheck

# Main monitoring loop
while true; do
    log "💤 Sleeping for $CHECK_INTERVAL_MINUTES minutes..."
    sleep $((CHECK_INTERVAL_MINUTES * 60))

    runCheck
done
