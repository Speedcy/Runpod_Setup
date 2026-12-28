# Hermes Agent — install at start into persistent storage

Docker image for running [Hermes Agent](https://github.com/NousResearch/hermes-agent)
on a disposable VM/pod while keeping the installation and all Hermes data on a
persistent volume.

The image contains only Ubuntu + system libraries (including Chromium shared
libs for the default browser / computer-use tools). **Hermes Agent itself is not
baked in**: on start, [`entrypoint.sh`](entrypoint.sh) runs the official
installer

```bash
curl -fsSL https://hermesagent.com/install.sh | bash
```

with `HERMES_HOME=/workspace/hermes` (and `HOME=/workspace/hermes`). Everything
the installer and Hermes write — source checkout, Python/uv tool store,
`config.yaml`, `.env`, sessions, memories, skills, logs, `~/.local/bin/hermes`
— lands under `/workspace/hermes`. Mount a persistent volume at `/workspace`
(RunPod network volume, named Docker volume, host bind mount): the container
disk can be wiped and recreated without losing anything.

## Contents

```
hermes_agent/
├── Dockerfile              Ubuntu 24.04 + system deps (Chromium libs, git, curl, build tools)
├── entrypoint.sh           install on first start (marker check) → exec `hermes "$@"`
├── docker-compose.yml      local convenience runner (named volume at /workspace)
├── .dockerignore
└── README.md
```

## Build

```bash
cd hermes_agent
docker build -t hermes-agent:latest .
```

Pinned by build arg (override with `--build-arg`):

| arg | default | meaning |
|-----|---------|---------|
| `BASE_IMAGE` | `ubuntu:24.04` | base image |

The image is small (OS + system packages only, no Hermes, no Chromium binary).
The Hermes install (~hundreds of MB including Chromium/Python/Node tooling)
happens at first start inside the persistent volume.

## Run locally

```bash
docker compose up --build
```

or plain docker:

```bash
docker run -d --name hermes \
  -p 8642:8642 \
  -v hermes_data:/workspace \
  hermes-agent:latest
```

Then open a shell and configure Hermes once:

```bash
docker exec -it hermes hermes setup
docker restart hermes
```

## What happens on start

1. `mkdir -p /workspace/hermes` — idempotent no-op when the directory already
   exists (normal case on every start after the first). If `/workspace` does
   not look like a mount point, the entrypoint logs a warning that data will
   not survive container replacement.
2. **Install check**: if the installer completion marker
   `/workspace/hermes/hermes-agent/.hermes-bootstrap-complete` or the launcher
   `/workspace/hermes/.local/bin/hermes` is missing, it runs the official
   installer (latest stable, browser + computer-use included by default).
   Otherwise the installer is skipped — startup is fast and works offline for
   the install step.
3. It prints a reminder to run `hermes setup` if `config.yaml` is missing, then
   runs `hermes "$@"` — by default `hermes gateway run` (`CMD ["gateway", "run"]`).
   A first arg that is an executable on `PATH` (e.g. `bash`, `sleep`) is exec'd
   directly, like the official image wrapper.

> `hermes setup` only needs to be run **once**: its config is written to
> `/workspace/hermes` and reused on every later start as long as the same
> persistent volume is mounted at `/workspace`. Restart the container after
> setup so the gateway loads the new config.
>
> If the installer is run with a TTY (`docker run -it ...`), `install.sh` may
> launch the interactive setup itself. Under RunPod / normal `docker run -d`
> there is no TTY, so the installer skips interactive stages and you run
> `hermes setup` manually from a shell.

## Persistence layout

`/workspace/hermes` (persistent):

| Path | Contents |
|------|----------|
| `hermes-agent/` | Hermes git checkout + `.hermes-bootstrap-complete` marker |
| `tools/`, `installs/`, `cache/` | uv, Python, Node, Chromium, PM tool store |
| `.local/bin/hermes` | CLI launcher (`HOME=/workspace/hermes`) |
| `config.yaml`, `.env`, `SOUL.md` | Hermes configuration and secrets |
| `sessions/`, `memories/`, `skills/`, `cron/`, `hooks/`, `logs/` | Hermes state |
| `home/` | `HOME` for Hermes tool subprocesses (git, gh, ssh, skill CLIs) |

Everything outside `/workspace` (OS packages, `/opt/entrypoint.sh`) is on the
ephemeral container disk.

**No volume mounted at `/workspace`** → the install and all data are lost when
the container is replaced, and the installer runs again on every start.

## Runtime env vars

| var | default | effect |
|-----|---------|--------|
| `HERMES_HOME` | `/workspace/hermes` | install + data root (keep it under `/workspace` for persistence) |
| `HOME` | `/workspace/hermes` | launcher `~/.local/bin/hermes` and tool configs also persist |
| `HERMES_INSTALL_URL` | `https://hermesagent.com/install.sh` | official installer URL (tracks latest stable) |
| `HERMES_FORCE_INSTALL` | `0` | `1` → re-run the installer on start (updates Hermes in place, keeps data) |
| `HERMES_INSTALL_ARGS` | – | extra args for `install.sh`, e.g. `--skip-browser --skip-computer-use` (faster first start, no browser tools) |
| `HERMES_SKIP_INSTALL` | `0` | `1` → never run the installer (fails at `exec hermes` if not installed) |
| `HERMES_NO_PERSIST_WARN` | `0` | `1` → silence the "no volume at /workspace" warning |

Hermes' own runtime settings (API keys, `API_SERVER_*`, `HERMES_DASHBOARD`,
platform tokens, …) work the same as the official image: put them in
`/workspace/hermes/.env` via `hermes setup`, or pass them as environment
variables on the pod/template.

## Updating Hermes

The install follows the latest stable release from the official URL. To update
later, either:

- set `HERMES_FORCE_INSTALL=1` and restart the container/pod (re-runs the
  official installer in place; config/data are preserved), or
- run `hermes update` in a shell inside the container.

No image rebuild is needed for Hermes updates — rebuild only for OS/library
changes.

## Deploy on RunPod

The workflow [`.github/workflows/push_hermes_agent.yml`](../.github/workflows/push_hermes_agent.yml)
builds and pushes `ghcr.io/speedcy/hermes-agent:latest` and `:<git-sha>` on
every push touching `hermes_agent/**`.

Console → **Templates → New Template**:

| Field | Value |
|-------|-------|
| Template type | **Pod** |
| Compute type | **CPU** (no GPU needed) |
| Container Image | `ghcr.io/speedcy/hermes-agent:latest` |
| Container disk | `20 GB` (image + OS only; Hermes lives on the volume) |
| Persistent storage | e.g. `20 GB`+ (grows with sessions/skills/tools) |
| Persistent storage mount path | **`/workspace`** (default) |
| Expose HTTP Ports | optional: `8642` (gateway API, if `API_SERVER_ENABLED=true`), `9119` (legacy dashboard, if `HERMES_DASHBOARD=1`), `9120` (webapp, if `webapp.enabled: true`) |
| Docker Command | *leave empty* — uses the image default `CMD ["gateway", "run"]` |

Recommended resources: **2 vCPU / 8 GB RAM** is comfortable (Chromium needs
~2 GB when active). **2 vCPU / 4 GB** works without heavy browser use.

Environment variables (optional):

| var | value | why |
|-----|-------|-----|
| `HERMES_FORCE_INSTALL` | `1` | only to update Hermes on restart |
| `HERMES_INSTALL_ARGS` | `--skip-browser --skip-computer-use` | lighter/faster first install, no browser tools |
| `HERMES_DASHBOARD` | `1` | enable legacy dashboard on `:9119` (requires an auth provider — see Hermes docs) |
| `API_SERVER_ENABLED` | `true` | gateway OpenAI-compatible API on `:8642` |
| `API_SERVER_HOST` | `0.0.0.0` | required inside the container to be reachable via the proxy |
| `API_SERVER_KEY` | *your choice* (min 8 chars) | mandatory auth for the API server |

### First start on RunPod

1. Deploy the pod with the persistent volume mounted at `/workspace`.
2. Watch the pod log: the official installer runs (several minutes on first
   start; network required). Later starts skip it.
3. Open **Connect → Start Web Terminal** (you are already inside the
   container):
   ```bash
   hermes setup          # provider, API keys, messaging platforms, ...
   ```
   Config is written to `/workspace/hermes` and persists.
4. Restart the pod (Stop → Start, or Restart) so `hermes gateway run` starts
   with the new config. On the next start the installer is skipped and the
   gateway boots directly.

### Security notes

- Exposing `8642` (API server) requires `API_SERVER_KEY` — without it anyone
  reaching the proxy URL can use the agent. The entrypoint warns if
  `API_SERVER_ENABLED=true` is set without a key, and Hermes itself refuses a
  non-loopback API bind without a key.
- The dashboard (`:9119`) / webapp (`:9120`) fail closed without an auth
  provider; configure basic auth / OAuth / OIDC as described in the Hermes
  docs, and prefer a tunnel or reverse proxy with TLS.
- Never run two Hermes gateways against the same `/workspace/hermes`
  simultaneously.

## Notes / caveats

- **First boot needs Internet** and downloads the Hermes source, Python/uv
  toolchain, dependencies and Chromium (browser + computer-use are included by
  default). Subsequent boots reuse `/workspace/hermes` and start in seconds.
- **Version pinning**: the installer URL is used as-is (latest stable release
  at install/update time). To pin a specific release, override
  `HERMES_INSTALL_URL` (e.g. a tagged `scripts/install.sh` URL) or set
  `HERMES_INSTALL_ARGS` with `--commit <sha>`.
- **No GPU required**; Hermes calls remote LLM providers (or a remote
  vLLM endpoint such as [`vllm_ministral3`](../vllm_ministral3)).
- `hermes setup` writes the config; a running gateway picks it up after a
  container/pod restart.
- Not verified end-to-end against a live RunPod pod from this environment (no
  Docker build/run performed locally) — the image is built by GitHub Actions
  on push; first-boot install + `hermes setup` are to check on a real pod.
