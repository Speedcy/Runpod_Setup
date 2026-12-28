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
# Env knobs:
#   HERMES_HOME                 install + data root      (default /workspace/hermes)
#   HERMES_INSTALL_URL          official installer URL   (default https://hermesagent.com/install.sh)
#   HERMES_FORCE_INSTALL=1      re-run the installer even if already installed
#                               (updates Hermes in place; data is preserved)
#   HERMES_INSTALL_ARGS         extra args for install.sh, e.g.
#                               "--skip-browser --skip-computer-use"
#   HERMES_SKIP_INSTALL=1       never run the installer (fail if not installed)
#   HERMES_NO_PERSIST_WARN=1    silence the "no volume at /workspace" warning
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

echo "=================== Hermes Agent container ==================="
echo "-- HERMES_HOME: $HERMES_HOME"
echo "-- HOME:        $HOME"

# --- 0. persistent storage sanity check --------------------------------------
# `mkdir -p` is a no-op when the directory already exists (the normal case on
# every start after the first one): it never touches existing data.
mkdir -p "$HERMES_HOME"
if [ "${HERMES_NO_PERSIST_WARN:-0}" != "1" ] \
   && command -v mountpoint >/dev/null 2>&1 \
   && ! mountpoint -q /workspace 2>/dev/null; then
    echo "!! /workspace does not look like a mounted persistent volume."
    echo "!! Hermes install + data will be LOST when this container is replaced."
    echo "!! Mount your persistent volume at /workspace"
    echo "!! (RunPod: Persistent storage mount path = /workspace)."
fi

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
    echo "--   curl -fsSL $INSTALL_URL | bash ${HERMES_INSTALL_ARGS:-}"
    # stdin is the installer script itself; with no TTY (normal container
    # start) install.sh skips the interactive `hermes setup` / service stages.
    # Run `hermes setup` once from a shell later — config lands in $HERMES_HOME.
    if [ -n "${HERMES_INSTALL_ARGS:-}" ]; then
        # shellcheck disable=SC2086
        if ! curl -fsSL "$INSTALL_URL" | bash -s -- $HERMES_INSTALL_ARGS; then
            echo "!! Hermes Agent installation failed — see the log above."
            echo "!! It will be retried on next start (marker $INSTALL_MARKER missing)."
            exit 1
        fi
    else
        if ! curl -fsSL "$INSTALL_URL" | bash; then
            echo "!! Hermes Agent installation failed — see the log above."
            echo "!! It will be retried on next start (marker $INSTALL_MARKER missing)."
            exit 1
        fi
    fi
    if [ ! -f "$INSTALL_MARKER" ] || [ ! -x "$LAUNCHER" ]; then
        echo "!! Installer finished but $LAUNCHER or $INSTALL_MARKER is missing."
        exit 1
    fi
    echo "-- Hermes Agent installed in $HERMES_HOME"
    echo "-- First start: open a shell in this container and run 'hermes setup'"
    echo "   to configure providers/platforms, then restart the container so"
    echo "   'hermes gateway run' picks up the config. Config persists in $HERMES_HOME."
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
