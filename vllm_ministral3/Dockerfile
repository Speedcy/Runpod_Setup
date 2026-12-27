# syntax=docker/dockerfile:1.7
###############################################################################
# vLLM OpenAI-compatible server — Ministral 3 14B Instruct
#
#   * Built on the official prebuilt vllm/vllm-openai image (pinned tag), no
#     from-source build needed.
#   * The model itself is NOT baked in. vLLM downloads it from Hugging Face
#     (MODEL_ID) into its HF cache on first start; a volume mounted at
#     /root/.cache/huggingface is an optional cache, never a requirement.
#   * Default MODEL_ID is Mistral's official FP8 checkpoint (no-loss FP8,
#     ~16 GB download). Point MODEL_ID at the -BF16 repo for BF16 instead.
#   * This server only ever answers OpenAI-compatible chat-completion /
#     tool-calling requests. It never mounts or touches any local
#     filesystem/repo — that stays entirely on the machine running the
#     coding agent (see README).
#
# Build:  docker build -t vllm-ministral3:latest .
# Run:    docker run --gpus all -p 8000:8000 -e VLLM_API_KEY=changeme vllm-ministral3:latest
###############################################################################

ARG VLLM_IMAGE=vllm/vllm-openai:v0.29.0-cu129
FROM ${VLLM_IMAGE}

ENV MODEL_ID=mistralai/Ministral-3-14B-Instruct-2512 \
    VLLM_HOST=0.0.0.0 \
    VLLM_PORT=8000 \
    GPU_MEMORY_UTILIZATION=0.90 \
    TENSOR_PARALLEL_SIZE=1

COPY entrypoint.sh          /opt/entrypoint.sh
COPY config/vllm_args.txt   /opt/vllm_args.txt
RUN chmod +x /opt/entrypoint.sh

EXPOSE 8000

# No VOLUME is declared on purpose: by default the container is stateless and
# re-downloads the model from Hugging Face each start. Mount your own volume
# at /root/.cache/huggingface to cache it across restarts.

ENTRYPOINT ["/opt/entrypoint.sh"]
