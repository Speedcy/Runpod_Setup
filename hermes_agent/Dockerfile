# syntax=docker/dockerfile:1.7
###############################################################################
# Hermes Agent — installed at container start into persistent storage
#
#   * Hermes Agent is NOT baked into the image. /opt/entrypoint.sh runs the
#     official installer on first start, with HERMES_HOME=/workspace/hermes.
#     Everything Hermes needs (source checkout hermes-agent/, Python/uv tool
#     store, config.yaml, .env, sessions, memories, skills, logs, launcher)
#     lives under /workspace/hermes, so mounting a persistent volume at
#     /workspace keeps it across restarts while the container disk is
#     disposable.
#   * HOME=/workspace/hermes: the installer puts the `hermes` launcher in
#     ~/.local/bin and tool subprocesses (git, gh, ssh, skill CLIs) keep their
#     credentials/config under $HOME — keeping it on the volume persists them
#     too (same layout as the official image, where HOME=/opt/data).
#   * The image only holds the OS + system libraries (Chromium included for
#     the default browser/computer-use tools). Rebuild only for OS changes.
#
# Build:  docker build -t hermes-agent:latest .
# Run:    docker run -p 8642:8642 -v hermes_data:/workspace hermes-agent:latest
###############################################################################

ARG BASE_IMAGE=ubuntu:24.04
FROM ${BASE_IMAGE}

ENV DEBIAN_FRONTEND=noninteractive \
    HERMES_HOME=/workspace/hermes \
    HOME=/workspace/hermes \
    PATH=/workspace/hermes/.local/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

# --- OS packages -------------------------------------------------------------
# install.sh prerequisites (git, curl, tar, sha256sum), build tools for
# native Python deps, and the shared libraries Chromium needs (browser +
# computer-use are installed by default at first start).
RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates curl git tar xz-utils unzip \
        build-essential cmake libffi-dev \
        python3 python3-dev python3-venv python-is-python3 \
        libatomic1 procps openssh-client tmux iputils-ping \
        libolm-dev libportaudio2 \
        libasound2t64 libatk-bridge2.0-0t64 libatk1.0-0t64 libatspi2.0-0t64 \
        libcairo2 libcups2t64 libdbus-1-3 libgbm1 libglib2.0-0t64 \
        libnspr4 libnss3 libpango-1.0-0 libx11-6 libxcb1 \
        libxcomposite1 libxdamage1 libxext6 libxfixes3 libxkbcommon0 libxrandr2 \
    && rm -rf /var/lib/apt/lists/*

# --- app files ---------------------------------------------------------------
COPY entrypoint.sh /opt/entrypoint.sh
RUN chmod +x /opt/entrypoint.sh

WORKDIR /workspace/hermes
EXPOSE 8642 9119 9120

# No VOLUME is declared on purpose: by default the container is stateless and
# re-runs the installer on every fresh start. Mount your persistent volume at
# /workspace (RunPod network volume / named Docker volume) to keep the install
# and all Hermes data.

ENTRYPOINT ["/opt/entrypoint.sh"]
CMD ["gateway", "run"]
