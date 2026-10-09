# images/agent/bot.Dockerfile

# Base pinned to an explicit Debian release rather than the floating
# `python:3.11-slim`, so two builds of the same commit cannot land on a
# different Debian release. That matters from v0.5.2 on, when this image
# becomes a published release binary: a rebuild inside a release line must not
# change the Debian release underneath a version that has already been gated.
# It pins the distribution, not the dependency tree -- this alone does not make
# the image reproducible from the commit.
#
# This pins the release tag, not a digest, so it still follows upstream
# rebuilds within trixie: Debian point releases and Python patch versions can
# still move under it, and the exact base can differ between builds. So
# changing this line -- or rebuilding after the tag has moved -- means
# re-running this image's gate:
#
#   * `torch.version.cuda` is None, and no `nvidia-*` packages are installed.
#     Assert on CUDA absence, and never on a `+cpu` version string: that
#     suffix is not applied uniformly across architectures or torch versions,
#     so a literal `+cpu` check can fail a perfectly correct image. Do not use
#     `torch.cuda.is_available()` either -- it reports False on any machine
#     without an NVIDIA driver, so it passes just as readily for a CUDA build.
#   * the build-time embedding model loads with `--network none` and returns
#     384 dimensions.
#   * the container reports healthy.
#   * the GraphRAG chain answers a real question against a real graph.
#
# The pytest suite does not exercise this image, so it is not part of that gate.
FROM python:3.11-slim-trixie

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    STREAMLIT_BROWSER_GATHER_USAGE_STATS=false \
    STREAMLIT_SERVER_HEADLESS=true

RUN apt-get update && apt-get install -y --no-install-recommends \
      curl build-essential \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app

# Upgrade pip before any install so the resolver used below is current.
RUN pip install --no-cache-dir -U pip

# Install torch CPU-only before requirements.txt (separate index).
# Mirrors images/core/Dockerfile — keep the two in step.
#
# Must be a separate step: pip's index resolution with +cpu local version
# labels inside requirements.txt alongside a standard index is
# unpredictable. Two-step install is deterministic.
# Do NOT add torch to requirements.txt. Left on the default PyPI index it
# resolves to the CUDA build (torch 2.5.1+cu124), which drags in ~2.7 GB of
# nvidia-*-cu12 packages that this image can never use — the compose GPU
# profile is commented out and the Agent only ever embeds on CPU.
#
# Architecture-aware, and specific to the torch version pinned below: at
# 2.5.1 the `+cpu` local-version wheels are published for x86_64 / Windows but
# NOT for aarch64, so arm64 (e.g. Apple Silicon, where Docker builds a
# linux/arm64 image) gets the plain manylinux aarch64 wheel instead. That
# wheel is CPU-only -- 92 MB, against 2.4 GB for the CUDA aarch64 wheel
# PyTorch does publish at this same version on its cu124 index -- so the arm64
# branch is safe because of which index serves it, not because no aarch64 CUDA
# build exists.
#
# This is version-contingent: aarch64 `+cpu` wheels DO exist from torch 2.6.0
# onward. If the pin below moves to 2.6.0 or later, collapse the two branches
# into a single `+cpu` install and delete this note.
#
# TARGETARCH is a BuildKit built-in build arg ("arm64" / "amd64").
ARG TARGETARCH
RUN if [ "$TARGETARCH" = "arm64" ]; then \
      pip install --no-cache-dir torch==2.5.1 \
        --extra-index-url https://download.pytorch.org/whl/cpu; \
    else \
      pip install --no-cache-dir torch==2.5.1+cpu \
        --extra-index-url https://download.pytorch.org/whl/cpu; \
    fi

# deps first for caching
COPY requirements.txt /app/requirements.txt
RUN pip install --no-cache-dir -r /app/requirements.txt

# Pre-download embedding model at build time (mirrors Core Dockerfile).
# Both images must use the same model name.
ENV SENTENCE_TRANSFORMERS_HOME=/opt/embedding_model
RUN python -c "from sentence_transformers import SentenceTransformer; \
               SentenceTransformer('all-MiniLM-L6-v2')"

# Load the model baked above from disk only; never revalidate it against the
# Hub at runtime. Measured on the shipped default: every model load made 19
# requests to huggingface.co (15 HEAD + 4 GET) re-checking seven metadata files
# it already has. They carry no browsing data -- no pages, URLs, queries or
# graph content -- only the public repo name and the commit already in this
# image, plus whatever any HTTPS request exposes: this IP, a user agent and a
# timestamp, once per model load. Not free, though:
#
#   * with huggingface.co unreachable rather than absent (a firewall, a captive
#     portal), the load did not finish in 400 s. That is the failure this line
#     prevents. `--network none` was never the realistic bad case: it fails fast
#     and the model loads.
#   * revalidation also WRITES. `refs/main` in the cache is rewritten on every
#     networked load. It rewrote the same commit here, so nothing moved -- but
#     the mechanism means an upstream retag of `main` would repoint it at a
#     commit this image holds no snapshot for, so without this line the baked
#     model is not guaranteed frozen. (Reasoned from the cache layout; upstream
#     has not moved, so not observed.)
#
# MUST stay after the bake above. Set earlier, that RUN fails: offline mode has
# nothing cached to load yet.
#
# Container-global, which is the cost -- any future code needing the Hub at
# runtime fails here instead of working. Nothing does today: this image loads
# exactly one model (app/chains.py), and the narrower `local_files_only=True`
# measured worse (one request survives; 136 s against 3.5 s when the Hub is
# unreachable). An ENV is a default, not a lock: override it to refresh the
# model deliberately.
ENV HF_HUB_OFFLINE=1

# app code
COPY app/ /app/

EXPOSE 8501
HEALTHCHECK CMD curl --fail --silent http://localhost:8501/_stcore/health || exit 1

ENTRYPOINT ["streamlit", "run", "bot.py", "--server.port=8501", "--server.address=0.0.0.0"]
