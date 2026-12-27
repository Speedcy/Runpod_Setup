#!/usr/bin/env bash
###############################################################################
# Container entrypoint: exec `vllm serve` with Mistral-format loading and
# tool-calling enabled for Ministral 3 14B Instruct, exposing an
# OpenAI-compatible API.
#
# Env knobs:
#   MODEL_ID                     HF repo to serve
#                                (default mistralai/Ministral-3-14B-Instruct-2512,
#                                the official FP8 checkpoint; use the
#                                ...-Instruct-2512-BF16 repo for BF16)
#   VLLM_HOST / VLLM_PORT        bind address / port          (default 0.0.0.0 / 8000)
#   GPU_MEMORY_UTILIZATION       vLLM weight+KV-cache budget  (default 0.90)
#   MAX_MODEL_LEN                context cap; empty = model default (262144).
#                                 Lower this on VRAM-constrained GPUs: KV cache
#                                 costs ~160 KiB/token (32K -> ~5 GiB,
#                                 128K -> ~20 GiB, 256K -> ~40 GiB).
#   QUANTIZATION                 leave empty for the pre-quantized FP8
#                                 checkpoint; e.g. "fp8" only for the BF16 repo
#   KV_CACHE_DTYPE                empty = default; e.g. "fp8" (pair with QUANTIZATION=fp8)
#   TENSOR_PARALLEL_SIZE          GPU shard count               (default 1)
#   VLLM_API_KEY                  bearer key required by clients. REQUIRED in
#                                 practice: the pod is reachable over RunPod's
#                                 public proxy, so this is the only thing
#                                 stopping a stranger from using your GPU /
#                                 seeing your prompts. Warns loudly if unset.
#   HF_TOKEN                     passed through, for gated HF repos
#   VLLM_EXTRA_ARGS               extra args appended after everything else
#   SKIP_TOOL_CALLING=1           escape hatch: drop the tool-calling flags
#                                 below (should not normally be needed)
#   SKIP_MISTRAL_FORMAT=1         escape hatch: drop --tokenizer_mode/
#                                 --config_format/--load_format mistral
#                                 (e.g. if loading a non-Mistral-format repo)
#
# Fixed (not overridable): --enable-auto-tool-choice --tool-call-parser mistral
# — native function calling is the point of this image. Ministral 3 Instruct
# has no reasoning parser (the Reasoning variant is a separate checkpoint).
###############################################################################
set -euo pipefail

: "${MODEL_ID:=mistralai/Ministral-3-14B-Instruct-2512}"
: "${VLLM_HOST:=0.0.0.0}"
: "${VLLM_PORT:=8000}"
: "${GPU_MEMORY_UTILIZATION:=0.90}"
: "${TENSOR_PARALLEL_SIZE:=1}"

echo "=================== vLLM OpenAI-compatible server ==================="
echo "-- model:  $MODEL_ID"
echo "-- listen: $VLLM_HOST:$VLLM_PORT"

if [ -z "${VLLM_API_KEY:-}" ]; then
    echo "!! VLLM_API_KEY is empty — the OpenAI-compatible endpoint will be OPEN to anyone who can reach the port"
fi

# --- extra args from the baked-in file (mirrors comfyui_args.txt) ----------
ARGS_FILE=/opt/vllm_args.txt
FILE_ARGS=""
# `|| true`: grep exits 1 when the file is all comments/blank (the default), and
# `set -o pipefail` would otherwise make this abort the whole entrypoint.
if [ -s "$ARGS_FILE" ]; then
    FILE_ARGS="$(grep -vE '^\s*#' "$ARGS_FILE" | tr '\n' ' ' || true)"
fi

FORMAT_ARGS="--tokenizer_mode mistral --config_format mistral --load_format mistral"
if [ "${SKIP_MISTRAL_FORMAT:-0}" = "1" ]; then
    echo "!! SKIP_MISTRAL_FORMAT=1 — Mistral-format tokenizer/config/loader DISABLED"
    FORMAT_ARGS=""
fi

TOOL_ARGS="--enable-auto-tool-choice --tool-call-parser mistral"
if [ "${SKIP_TOOL_CALLING:-0}" = "1" ]; then
    echo "!! SKIP_TOOL_CALLING=1 — tool calling is DISABLED"
    TOOL_ARGS=""
fi

echo "-- exec: vllm serve $MODEL_ID --host $VLLM_HOST --port $VLLM_PORT ..."
echo "================================================================"
exec vllm serve "$MODEL_ID" \
    --host "$VLLM_HOST" --port "$VLLM_PORT" \
    --gpu-memory-utilization "$GPU_MEMORY_UTILIZATION" \
    --tensor-parallel-size "$TENSOR_PARALLEL_SIZE" \
    ${MAX_MODEL_LEN:+--max-model-len "$MAX_MODEL_LEN"} \
    ${QUANTIZATION:+--quantization "$QUANTIZATION"} \
    ${KV_CACHE_DTYPE:+--kv-cache-dtype "$KV_CACHE_DTYPE"} \
    ${VLLM_API_KEY:+--api-key "$VLLM_API_KEY"} \
    $FORMAT_ARGS $TOOL_ARGS $FILE_ARGS ${VLLM_EXTRA_ARGS:-}
