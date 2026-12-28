# vLLM OpenAI-compatible server — Ministral 3 14B Instruct

Self-contained image that serves
[`mistralai/Ministral-3-14B-Instruct-2512`](https://huggingface.co/mistralai/Ministral-3-14B-Instruct-2512)
through [vLLM](https://github.com/vllm-project/vllm)'s OpenAI-compatible API,
with tool calling enabled. Built for a **local-code / remote-GPU** coding-agent
setup: the coding agent (e.g. [OpenCode](https://opencode.ai)) runs entirely on
your own machine — repo, files, and every tool it uses (read/write/edit/bash/
grep/git/tests) stay local — while only the LLM itself runs on a RunPod GPU pod
behind this server. See [Architecture & security model](#architecture--security-model)
below.

Ministral 3 14B is a 13.5B language model + 0.4B vision encoder, 256K context,
multilingual, with native function calling. The default `MODEL_ID` is Mistral's
official **FP8** Instruct checkpoint ("no-loss FP8"); a BF16 repo
(`Ministral-3-14B-Instruct-2512-BF16`) exists for GPUs without native FP8
support — see [FP8 vs BF16](#fp8-vs-bf16).

## Contents

```
vllm_ministral3/
├── Dockerfile              image definition (pinned vllm/vllm-openai base)
├── docker-compose.yml      local convenience runner (GPU, port, optional HF cache volume)
├── entrypoint.sh           builds and execs the `vllm serve` command
├── .dockerignore
├── config/
│   └── vllm_args.txt       extra vLLM CLI flags, baked in
└── opencode.example.json   copy-paste OpenCode provider config
```

## Build

```bash
cd vllm_ministral3
docker build -t vllm-ministral3:latest .
```

Pinned by build arg (override with `--build-arg`):

| arg | default | meaning |
|-----|---------|---------|
| `VLLM_IMAGE` | `vllm/vllm-openai:v0.29.0-cu129` | prebuilt vLLM base image (vLLM + torch + CUDA 12.9 baked in; Ministral 3 needs vLLM ≥ 0.12.0) |

The model itself is **not** baked into the image — it's downloaded from
Hugging Face on first start (`MODEL_ID`). No custom weight manifest is needed
here: vLLM's own `huggingface_hub` downloader handles it. Both Ministral 3
repos contain a Mistral-format `consolidated.safetensors` **and** HF-format
shards; vLLM downloads only the format it loads — ~16 GB for the FP8 default,
~28 GB for BF16 — not the full repo.

## Run locally

```bash
docker compose up --build
```

or plain docker:

```bash
docker run --gpus all -p 8000:8000 \
  -e VLLM_API_KEY=changeme \
  -v hf_cache:/root/.cache/huggingface \
  vllm-ministral3:latest
```

### FP8 vs BF16

The default `MODEL_ID` (`mistralai/Ministral-3-14B-Instruct-2512`) is the
official FP8 checkpoint and the right choice on **Hopper/Ada/Blackwell** GPUs
(H100/H200, L40S, RTX 4090, RTX 4000/6000 Ada, B200): ~15 GB of weights,
native FP8 matmuls, no measurable quality loss per Mistral. **Do not set
`QUANTIZATION=fp8` with it** — it is already quantized.

Use the BF16 repo (`mistralai/Ministral-3-14B-Instruct-2512-BF16`, ~29 GB
weights) only on **Ampere** GPUs (A100, A6000, A10G, RTX 3090), which have no
native FP8 tensor cores. For BF16 on a ~48 GB GPU you can optionally set
`QUANTIZATION=fp8` + `KV_CACHE_DTYPE=fp8` for on-the-fly quantization.

**GPU sizing.** KV cache costs ~160 KiB/token (40 layers, 8 KV heads,
head_dim 128, BF16 cache):

| GPU | VRAM | Precision | Suggested `MAX_MODEL_LEN` |
|-----|------|-----------|---------------------------|
| RTX 4090 / L4 | 24 GB | FP8 | `32768` (~5 GiB KV) |
| L40S / RTX 6000 Ada | 48 GB | FP8 | `131072` (~20 GiB KV) |
| H100 / H200 | 80 GB+ | FP8 | `262144` (~40 GiB KV, model default) |
| A6000 | 48 GB | BF16 | `32768` |
| A100 80GB | 80 GB | BF16 | `131072` |

Without `MAX_MODEL_LEN`, vLLM tries the full 262144-token context and will OOM
on anything below ~80 GB. Always set it on smaller GPUs.

First start downloads the model (progress in the container log), then the API
server boots. Mounting a volume at `/root/.cache/huggingface` caches it so
later starts are instant. **No volume is required** — without one, the model is
re-downloaded each start.

### Runtime env vars

| var | default | effect |
|---|---|---|
| `MODEL_ID` | `mistralai/Ministral-3-14B-Instruct-2512` | HF repo to serve (FP8 default; use `...-BF16` for BF16) |
| `VLLM_HOST` / `VLLM_PORT` | `0.0.0.0` / `8000` | bind address / port |
| `GPU_MEMORY_UTILIZATION` | `0.90` | vLLM weight+KV-cache budget |
| `MAX_MODEL_LEN` | – (model default, 262144) | context cap; **set this on <80 GB GPUs** |
| `QUANTIZATION` | – (none) | leave empty for the FP8 checkpoint; e.g. `fp8` only with the BF16 repo |
| `KV_CACHE_DTYPE` | – | e.g. `fp8` (pair with `QUANTIZATION=fp8`) |
| `TENSOR_PARALLEL_SIZE` | `1` | GPU shard count for multi-GPU pods |
| `VLLM_API_KEY` | – | bearer key required by clients — **you must set this yourself**, see below |
| `HF_TOKEN` | – | bearer token for gated Hugging Face repos |
| `VLLM_EXTRA_ARGS` | – | extra args appended at runtime, no rebuild needed |
| `SKIP_TOOL_CALLING` | `0` | `1` → drop `--enable-auto-tool-choice --tool-call-parser mistral` |
| `SKIP_MISTRAL_FORMAT` | `0` | `1` → drop `--tokenizer_mode/--config_format/--load_format mistral` (escape hatch) |

`VLLM_API_KEY` is not just a convenience: once deployed on RunPod the
endpoint is reachable over the public proxy URL, so this is the only thing
stopping a stranger from using your GPU or seeing your prompts. The
entrypoint prints a loud warning on boot if it's unset.

**This value is chosen by you, not issued by RunPod, vLLM, or Hugging
Face.** There is no external account or dashboard to fetch it from — pick
any string (e.g. `openssl rand -hex 32`). On RunPod it is set once, in the
**Template's** environment variables (see [Create a template](#create-a-template)
below), not per-pod. You then export the same value locally so OpenCode can
send it (see [Configure OpenCode](#configure-opencode-local-machine)). The two
values just need to match; nothing generates or validates it for you.

## Deploy on RunPod

RunPod runs a **prebuilt image** pulled from a registry — it does not build
the Dockerfile for you. Flow: **build → push → template → pod**. (Same GHCR
flow as `comfyui_ip_adapter`; see that folder's README for the full
`docker login ghcr.io` / PAT walkthrough if you need it.)

```bash
cd vllm_ministral3
docker build -t ghcr.io/YOUR_GITHUB_USERNAME/vllm-ministral3:latest .
docker push ghcr.io/YOUR_GITHUB_USERNAME/vllm-ministral3:latest
```

Or just push to `main` — `.github/workflows/push_vllm_ministral3.yml` builds and
pushes `ghcr.io/speedcy/vllm-ministral3:latest` automatically on any change
under `vllm_ministral3/**`.

### Create a template

A RunPod **Template** is a reusable pod blueprint — image, disk size,
exposed ports, and environment variables — saved once so any pod you deploy
from it inherits that configuration. It does not run anything by itself;
it's config storage. Env vars set here become the container's environment
on every pod started from the template (RunPod also lets you override or
add env vars at pod-deploy time, but the simplest flow is to set them once
in the template).

**`VLLM_API_KEY` is one of those env vars, and RunPod will not fill it in
for you** — the Environment Variables list in the template form is just
key/value text fields; it has no key-generation or secrets feature. You
must type in the string you [chose above](#runtime-env-vars) yourself, the
same way you'd fill in `MAX_MODEL_LEN` or any other var.

Console → **Templates → New Template**. Fields as they appear in the
RunPod form, top to bottom:

| Field | Value | Notes |
|-------|-------|-------|
| Template name | e.g. `ministral3-vllm` | any identifier you'll recognize later; if you keep several versions, put the vLLM/model version in the name |
| Template type | **Pod** | this image runs as a long-lived Pod, not a Serverless endpoint — don't pick the Serverless type |
| Compute type | **GPU** | this image needs an NVIDIA GPU; there's no CPU-only path |
| Public template | **off** (leave unchecked) | this template will carry your `VLLM_API_KEY` as a plain-text env var — a public template exposes that value's *name* and any *other* vars you filled in to anyone browsing public templates. Keep it private unless you strip secrets out first |
| Container Image | `ghcr.io/speedcy/vllm-ministral3:latest` | the console warns against `:latest` for production — for anything you'll rely on, pin the immutable tag instead: `ghcr.io/speedcy/vllm-ministral3:<git-sha>` (each push to `main` publishes both, see `.github/workflows/push_vllm_ministral3.yml`) so a later push can't silently change what's already deployed |
| Container disk | **`50`+ GB** for FP8 (image ~15 GB + ~16 GB weights); **`60`+ GB** for BF16 (~28 GB weights) | temporary — wiped whenever the pod stops; this is *not* where you'd cache the model across restarts |
| Persistent storage | optional, e.g. `40` GB, only if you want the downloaded model to survive a pod stop/restart | leave at `0` if you're fine re-downloading the model from Hugging Face on every start |
| Persistent storage mount path | change the default `/workspace` to **`/root/.cache/huggingface`** | vLLM's `huggingface_hub` downloader caches under `/root/.cache/huggingface` (same path as `docker-compose.yml`'s volume) — if you leave the mount at `/workspace` instead, persistent storage buys you nothing, the model still re-downloads every start |
| Expose ports | `8000` as **HTTP** (not just TCP) | this is what gives you the `https://<podid>-8000.proxy.runpod.net` URL — see the warning below if you get this wrong |
| Enable UDP port support | **off** | the API is plain HTTP/TCP; vLLM has no UDP traffic |
| Docker Command | *leave empty* | uses the image's baked-in `ENTRYPOINT` (`entrypoint.sh`) |

Environment variables:

| var | value | why |
|-----|-------|-----|
| `VLLM_API_KEY` | *your choice, typed in by you* | required — see above, RunPod does not generate this |
| `MAX_MODEL_LEN` | `32768` (24 GB) / `131072` (48 GB) / `262144` (80 GB) | **required on <80 GB GPUs** or vLLM OOMs trying 256K context |
| `QUANTIZATION` | `fp8` (only for BF16 on ~48 GB GPUs) | leave unset with the default FP8 checkpoint |
| `KV_CACHE_DTYPE` | `fp8` (pair with the above) | frees more VRAM for KV cache |
| `HF_TOKEN` | *only if the repo is gated* | |

If `8000` isn't exposed as an **HTTP** port, RunPod never opens an HTTP
proxy for it and the "Connect" panel will show the service stuck on
"Initializing" even though it's running fine inside the container.

Every pod you deploy from this template gets the same `VLLM_API_KEY` — if
you ever want to rotate it, edit the template's env var (or override it per
pod at deploy time) and restart/redeploy the pod, then update your local
`export VLLM_API_KEY=...` to match.

### Deploy a pod

**Pods → Deploy** → pick a GPU: **24 GB** (RTX 4090 / L4) with
`MAX_MODEL_LEN=32768`, **48 GB** (L40S / RTX 6000 Ada) with
`MAX_MODEL_LEN=131072` — both Ada, FP8 — or **80 GB** (H100) for the full
256K context. On Ampere (A100) override `MODEL_ID` to the `-BF16` repo.
→ select your template → deploy On-Demand or Spot.

### Connect

Pod → **Connect → HTTP Service [Port 8000]** →
`https://<podid>-8000.proxy.runpod.net` is your OpenAI-compatible base URL
(append `/v1`). Verify it's up:

```bash
curl https://<podid>-8000.proxy.runpod.net/v1/models \
  -H "Authorization: Bearer $VLLM_API_KEY"
```

**Stopping** the pod wipes the container disk (image, downloaded weights)
unless you attached a persistent volume at `/root/.cache/huggingface` — a
fresh pod re-downloads the model.

## Architecture & security model

```
┌─────────────────────── your Ubuntu machine ───────────────────────┐
│  OpenCode (local process)                                         │
│    - repo / files                     ← never leave this machine  │
│    - tools: read, write, edit, bash,                              │
│      grep, git, tests, python, ...    ← executed locally          │
│    - sends only chat-completion /                                 │
│      tool-calling JSON over HTTPS ──┐                              │
└──────────────────────────────────────┼─────────────────────────────┘
                                        │  /v1/chat/completions
                                        ▼
┌───────────────────────── RunPod GPU pod ───────────────────────────┐
│  this image: vLLM serving Ministral-3-14B-Instruct                 │
│    - no volume/mount of your repo or filesystem                    │
│    - never executes any OpenCode tool                              │
│    - only ever sees/returns prompt + completion JSON               │
└──────────────────────────────────────────────────────────────────┘
```

The remote pod is deliberately dumb: it has no code, no bash access to your
project, and no way to touch anything outside its own container. It answers
one thing — OpenAI-compatible chat/completions with tool-call output (and
vision, if you send `image_url` content) — and nothing else. All tool
*execution* (the actual `read`/`write`/`bash`/`git` calls the model asks for)
happens inside OpenCode, locally.

## Configure OpenCode (local machine)

1. Copy [`opencode.example.json`](opencode.example.json) to
   `~/.config/opencode/opencode.json` (global) or `opencode.json` in your
   project root (project-local), and edit `baseURL` to your pod's actual
   proxy hostname:

   ```json
   {
     "$schema": "https://opencode.ai/config.json",
     "provider": {
       "runpod-ministral3": {
         "npm": "@ai-sdk/openai-compatible",
         "name": "RunPod Ministral-3-14B (vLLM)",
         "options": {
           "baseURL": "https://<POD_ID>-8000.proxy.runpod.net/v1",
           "apiKey": "{env:VLLM_API_KEY}"
         },
         "models": {
           "ministral-3-14b": {
             "id": "mistralai/Ministral-3-14B-Instruct-2512",
             "name": "Ministral-3-14B (RunPod vLLM)",
             "limit": { "context": 262144, "output": 32768 },
             "modalities": { "input": ["text", "image"], "output": ["text"] },
             "attachment": true
           }
         }
       }
     }
   }
   ```

   `id` must match what vLLM reports as the model name — i.e. the pod's
   `MODEL_ID` (`mistralai/Ministral-3-14B-Instruct-2512`). Set `limit.context`
   to the `MAX_MODEL_LEN` you actually configured on the pod (e.g. `16384` on
   an L4, `131072` on a 48 GB GPU) — claiming more than the server allows
   makes long conversations fail once they pass the real cap.

2. Export the same key locally that you set on the pod:
   ```bash
   export VLLM_API_KEY=changeme
   ```
3. In OpenCode, run `/models` to confirm `runpod-ministral3 / ministral-3-14b`
   shows up, then select it as the active model.

Tool-calling correctness is handled server-side by the
`--enable-auto-tool-choice --tool-call-parser mistral` flags and Mistral-format
loading (`--tokenizer_mode mistral --config_format mistral --load_format mistral`)
baked into `entrypoint.sh` — nothing extra is needed on the OpenCode side
beyond pointing it at this provider.

## Notes / caveats

* **Sampling.** Mistral recommends `temperature < 0.1` for Instruct daily-driver
  use — keep that in mind when configuring OpenCode's model parameters.
* **Vision.** The image serves the full Mistral3 multimodal model
  (`Mistral3ForConditionalGeneration`); OpenAI-style `image_url` content parts
  work in `/v1/chat/completions`.
* **No reasoning parser.** This is the Instruct checkpoint; the separate
  `Ministral-3-14B-Reasoning-2512` repo is a different (BF16) model.
* **GPU required** at runtime (`--gpus all` / NVIDIA Container Toolkit). The
  build does not need a GPU.
* Not verified end-to-end against a live RunPod pod from this environment
  (no GPU available here) — the image is built by GitHub Actions on push, but
  actually loading the model and confirming a tool-calling round-trip from
  OpenCode is on you to check on a real pod.
* If the model repo changes hands or is renamed upstream, update `MODEL_ID`
  — no rebuild needed, it's an env var.
