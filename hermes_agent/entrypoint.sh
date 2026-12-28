#!/usr/bin/env bash
###############################################################################
# Container entrypoint:
#   1. ensure $HERMES_HOME exists (idempotent; normally /workspace is the
#      mounted persistent volume, so the directory already exists after the
#      first start)
#   2. install Hermes Agent on first start via the official installer
#      (curl -fsSL https://hermesagent.com/install.sh | bash), unless the
#      install marker + launcher are already present in $HERMES_HOME
#   3. exec `hermes "$@"` (default CMD: `gateway run`)
#
# Install progress (RunPod logs are plain text, no TTY):
#   * the installer runs under a pseudo-terminal (script(1)) with
#     --non-interactive + HERMES_INSTALL_VERBOSE=1 + NO_COLOR=1, so install.sh
#     enables git --progress and its blob prefetch; \r redraws are turned into
#     plain lines (one progress line per update) for the log viewer
#   * the installer output is also appended to $HERMES_HOME/logs/install.log
#   * a heartbeat line (elapsed, disk usage, active tools) is printed every
#     HERMES_PROGRESS_INTERVAL seconds
#   * git aborts stalled transfers (GIT_HTTP_LOW_SPEED_*) and the installer
#     is retried HERMES_INSTALL_RETRIES times with a per-attempt timeout
#
# Env knobs:
#   HERMES_HOME                 install + data root      (default /workspace/hermes)
#   HERMES_INSTALL_URL          official installer URL   (default https://hermesagent.com/install.sh)
#   HERMES_FORCE_INSTALL=1      re-run the installer even if already installed
#                               (updates Hermes in place; data is preserved)
#   HERMES_INSTALL_ARGS         extra args for install.sh, e.g.
#                               "--skip-browser --skip-computer-use"
#   HERMES_SKIP_INSTALL=1       never run the installer (fail if not installed)
#   HERMES_NO_PERSIST_WARN=1    silence the "no volume at /workspace" warning
#   HERMES_INSTALL_RETRIES      install attempts              (default 3; 1 = no retry)
#   HERMES_INSTALL_TIMEOUT      timeout per attempt in secs   (default 1800; 0 = none)
#   HERMES_PROGRESS_INTERVAL    heartbeat interval in secs    (default 30; 0 = off)
###############################################################################
set -euo pipefail

: "${HERMES_HOME:=/workspace/hermes}"
export HERMES_HOME
: "${HOME:=/workspace/hermes}"
export HOME
export PATH="$HOME/.local/bin:$PATH"

INSTALL_URL="${HERMES_INSTALL_URL:-https://hermesagent.com/install.sh}"
INSTALL_DIR="$HERMES_HOME/hermes-agent"
INSTALL_MARKER="$INSTALL_DIR/.hermes-bootstrap-complete"
LAUNCHER="$HOME/.local/bin/hermes"
INSTALL_LOG="$HERMES_HOME/logs/install.log"
INSTALL_RETRIES="${HERMES_INSTALL_RETRIES:-3}"
INSTALL_TIMEOUT="${HERMES_INSTALL_TIMEOUT:-1800}"
PROGRESS_INTERVAL="${HERMES_PROGRESS_INTERVAL:-30}"

# Fail stalled git transfers instead of hanging forever (git's HTTP transport
# honors these); never prompt for credentials in a non-interactive container.
export GIT_HTTP_LOW_SPEED_LIMIT="${GIT_HTTP_LOW_SPEED_LIMIT:-1000}"
export GIT_HTTP_LOW_SPEED_TIME="${GIT_HTTP_LOW_SPEED_TIME:-60}"
export GIT_TERMINAL_PROMPT=0

echo "=================== Hermes Agent container ==================="
echo "-- HERMES_HOME: $HERMES_HOME"
echo "-- HOME:        $HOME"

# --- 0. persistent storage sanity check --------------------------------------
# `mkdir -p` is a no-op when the directory already exists (the normal case on
# every start after the first one): it never touches existing data.
mkdir -p "$HERMES_HOME"
mkdir -p "${INSTALL_LOG%/*}"
if [ "${HERMES_NO_PERSIST_WARN:-0}" != "1" ] \
   && command -v mountpoint >/dev/null 2>&1 \
   && ! mountpoint -q /workspace 2>/dev/null; then
    echo "!! /workspace does not look like a mounted persistent volume."
    echo "!! Hermes install + data will be LOST when this container is replaced."
    echo "!! Mount your persistent volume at /workspace"
    echo "!! (RunPod: Persistent storage mount path = /workspace)."
fi

# --- install progress helpers -------------------------------------------------
HEARTBEAT_PID=""

start_heartbeat() {
    [ "${PROGRESS_INTERVAL}" -gt 0 ] 2>/dev/null || return 0
    (
        start=$(date +%s)
        last_size=$(du -sm "$HERMES_HOME" 2>/dev/null | awk '{print $1}' || true)
        last_size="${last_size:-0}"
        while sleep "$PROGRESS_INTERVAL"; do
            now=$(date +%s)
            elapsed=$((now - start))
            size=$(du -sm "$HERMES_HOME" 2>/dev/null | awk '{print $1}' || true)
            size="${size:-$last_size}"
            delta=$((size - last_size))
            last_size=$size
            staging=$(du -sm "$HERMES_HOME"/.hermes-clone-* 2>/dev/null \
                | awk '{s+=$1} END {print s+0}' || true)
            active=$(ps -eo comm= 2>/dev/null \
                | grep -E '^(git|curl|uv|python|python3|node|npm|pnpm)$' \
                | sort | uniq -c | awk '{printf "%s×%s ", $1, $2}' || true)
            printf '[install] %02dm%02ds elapsed | %s: %s MB (%+d MB) | clone staging: %s MB | active: %s\n' \
                $((elapsed / 60)) $((elapsed % 60)) "$HERMES_HOME" "$size" "$delta" "${staging:-0}" "${active:-none}"
        done
    ) &
    HEARTBEAT_PID=$!
}

stop_heartbeat() {
    [ -n "${HEARTBEAT_PID:-}" ] || return 0
    if command -v pkill >/dev/null 2>&1; then
        pkill -TERM -P "$HEARTBEAT_PID" 2>/dev/null || true
    fi
    kill -TERM "$HEARTBEAT_PID" 2>/dev/null || true
    wait "$HEARTBEAT_PID" 2>/dev/null || true
    HEARTBEAT_PID=""
}
trap 'stop_heartbeat' EXIT

# Run one installer attempt. $1 = attempt number.
install_once() {
    local attempt="$1"
    local installer runner rc=0
    local -a cmd timeout_cmd

    installer="$(mktemp "${TMPDIR:-/tmp}/hermes-installer.XXXXXX")"
    runner="$(mktemp "${TMPDIR:-/tmp}/hermes-installer-run.XXXXXX")"

    echo "-- downloading installer ($INSTALL_URL)"
    if ! curl -fsSL --connect-timeout 15 --retry 3 --retry-delay 5 "$INSTALL_URL" -o "$installer"; then
        rm -f "$installer" "$runner"
        echo "!! could not download the installer from $INSTALL_URL"
        return 1
    fi

    # The runner is a bash script so arbitrary HERMES_INSTALL_ARGS are passed
    # safely (printf %q quoting) to the official installer. --non-interactive
    # keeps setup/gateway skipped even though script(1) gives it a terminal.
    cmd=(bash "$installer" --non-interactive)
    if [ -n "${HERMES_INSTALL_ARGS:-}" ]; then
        # shellcheck disable=SC2206
        cmd+=($HERMES_INSTALL_ARGS)
    fi
    {
        printf '#!/usr/bin/env bash\nexec'
        printf ' %q' "${cmd[@]}"
        printf '\n'
    } > "$runner"
    chmod +x "$runner"

    timeout_cmd=()
    if [ "$INSTALL_TIMEOUT" != "0" ] && command -v timeout >/dev/null 2>&1; then
        timeout_cmd=(timeout --signal=TERM --kill-after=30 "$INSTALL_TIMEOUT")
    fi

    echo "-- running the official installer (attempt $attempt/$INSTALL_RETRIES)"
    echo "--   curl -fsSL $INSTALL_URL | bash ${HERMES_INSTALL_ARGS:-}"

    if command -v script >/dev/null 2>&1 \
       && script -qec true /dev/null >/dev/null 2>&1; then
        # pty: install.sh detects a terminal, passes --progress to git and
        # runs its blob prefetch with progress (otherwise the checkout does a
        # silent lazy fetch). \r redraws -> one plain log line per update.
        set +e
        NO_COLOR=1 HERMES_INSTALL_VERBOSE=1 \
            "${timeout_cmd[@]}" script -qefc "bash $runner" /dev/null 2>&1 \
            | stdbuf -o0 tr '\r' '\n' \
            | sed -u 's/\x1b\[[0-9;?]*[A-Za-z]//g' \
            | grep --line-buffered -v '^[[:space:]]*$' \
            | tee -a "$INSTALL_LOG"
        rc=${PIPESTATUS[0]}
        set -e
    else
        echo "-- script(1) unavailable — running the installer without git progress"
        set +e
        NO_COLOR=1 HERMES_INSTALL_VERBOSE=1 \
            "${timeout_cmd[@]}" bash "$runner" 2>&1 \
            | tee -a "$INSTALL_LOG"
        rc=${PIPESTATUS[0]}
        set -e
    fi

    rm -f "$installer" "$runner"
    return "$rc"
}

install_hermes() {
    local attempt=1 rc=1

    # Remove staging directories left by an interrupted previous attempt.
    rm -rf "$HERMES_HOME"/.hermes-clone-* 2>/dev/null || true

    start_heartbeat
    while [ "$attempt" -le "$INSTALL_RETRIES" ]; do
        printf '\n===== install attempt %s/%s — %s =====\n' \
            "$attempt" "$INSTALL_RETRIES" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
            | tee -a "$INSTALL_LOG"
        if install_once "$attempt"; then
            stop_heartbeat
            if [ ! -f "$INSTALL_MARKER" ] || [ ! -x "$LAUNCHER" ]; then
                echo "!! Installer finished but $LAUNCHER or $INSTALL_MARKER is missing."
                return 1
            fi
            echo "-- Hermes Agent installed in $HERMES_HOME"
            echo "-- First start: open a shell in this container and run 'hermes setup'"
            echo "   to configure providers/platforms, then restart the container so"
            echo "   'hermes gateway run' picks up the config. Config persists in $HERMES_HOME."
            return 0
        else
            rc=$?
            echo "!! Install attempt $attempt/$INSTALL_RETRIES failed (exit $rc)."
            rm -rf "$HERMES_HOME"/.hermes-clone-* 2>/dev/null || true
            attempt=$((attempt + 1))
            if [ "$attempt" -le "$INSTALL_RETRIES" ]; then
                echo "-- retrying in 10s..."
                sleep 10
            fi
        fi
    done
    stop_heartbeat
    echo "!! Hermes Agent installation failed after $INSTALL_RETRIES attempt(s) — see $INSTALL_LOG"
    echo "!! It will be retried on next start (marker $INSTALL_MARKER missing)."
    return 1
}

# --- 1. install / repair Hermes Agent ----------------------------------------
if [ "${HERMES_SKIP_INSTALL:-0}" = "1" ]; then
    echo "-- HERMES_SKIP_INSTALL=1 — not running the installer"
elif [ "${HERMES_FORCE_INSTALL:-0}" = "1" ] \
     || [ ! -f "$INSTALL_MARKER" ] \
     || [ ! -x "$LAUNCHER" ]; then
    if [ -f "$INSTALL_MARKER" ] && [ -x "$LAUNCHER" ]; then
        echo "-- HERMES_FORCE_INSTALL=1 — re-running the official installer (update)"
    else
        echo "-- Hermes Agent not installed in $HERMES_HOME"
        echo "-- running the official installer (first start: several minutes, network required)"
    fi
    if ! install_hermes; then
        exit 1
    fi
else
    echo "-- Hermes Agent already installed in $HERMES_HOME — skipping installer"
fi

# --- 2. first-run hint --------------------------------------------------------
if [ ! -f "$HERMES_HOME/config.yaml" ]; then
    echo "-- No Hermes configuration yet: open a shell in this container and run:"
    echo "     hermes setup"
    echo "   Configuration is written to $HERMES_HOME and persists across restarts."
    echo "   Restart the container after setup so the gateway picks up the config."
fi
if [ "${API_SERVER_ENABLED:-}" = "true" ] \
   && [ -z "${API_SERVER_KEY:-}" ] \
   && ! grep -q '^API_SERVER_KEY=..*' "$HERMES_HOME/.env" 2>/dev/null; then
    echo "!! API_SERVER_ENABLED=true but API_SERVER_KEY is empty — the API server"
    echo "!! requires a key (min 8 chars) before binding beyond localhost."
fi

# --- 3. run Hermes ------------------------------------------------------------
# Mirror the official wrapper: a first arg that is an executable on PATH
# (bash, sh, sleep, ...) is exec'd directly; otherwise pass through to hermes.
if [ "$#" -eq 0 ]; then
    echo "-- exec: hermes"
    echo "=============================================================="
    exec hermes
fi
case "$1" in
    -*)
        echo "-- exec: hermes $*"
        echo "=============================================================="
        exec hermes "$@"
        ;;
    *)
        if command -v "$1" >/dev/null 2>&1; then
            echo "-- exec: $*"
            echo "=============================================================="
            exec "$@"
        fi
        echo "-- exec: hermes $*"
        echo "=============================================================="
        exec hermes "$@"
        ;;
esac
