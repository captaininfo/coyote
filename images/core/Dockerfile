# Dockerfile for Coyote Core
# Build context should be images/core/core_analysis/

FROM python:3.11-slim-bullseye

# Set environment variables
ENV PYTHONDONTWRITEBYTECODE=1
ENV PYTHONUNBUFFERED=1

# Set the working directory
WORKDIR /app

# Install system dependencies
RUN apt-get update && apt-get install -y \
    build-essential \
    && rm -rf /var/lib/apt/lists/*

# Install torch CPU-only before requirements.txt (separate index).
# Must be a separate step: pip's index resolution with +cpu local version
# labels inside requirements.txt alongside a standard index is
# unpredictable. Two-step install is deterministic.
# Do NOT add torch to requirements.txt.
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

# Copy requirements first for better layer caching
COPY requirements.txt /app/requirements.txt
RUN pip install --no-cache-dir -r /app/requirements.txt \
    && pip install --no-cache-dir \
       https://github.com/explosion/spacy-models/releases/download/en_core_web_sm-3.7.1/en_core_web_sm-3.7.1-py3-none-any.whl \
    && python -m spacy validate

# Pre-download the embedding model at build time.
# Eliminates HuggingFace Hub download on first container start.
# CRITICAL: If EMBEDDING_MODEL_NAME changes in shared/embedding_config.py,
# update this line to match and rebuild both images.
ENV SENTENCE_TRANSFORMERS_HOME=/opt/embedding_model
RUN python -c "from sentence_transformers import SentenceTransformer; \
               SentenceTransformer('all-MiniLM-L6-v2')"

# Pre-download nltk corpora needed by rake-nltk (extract_topics_with_rake.py
# on search, hyperlink, and annotation event paths). rake-nltk's defaults
# need both punkt (sentence tokenizer) and stopwords (phrase-boundary
# detection); without this step, first event invocation fails with
# LookupError: Resource punkt not found.
RUN python -c "import nltk; nltk.download('punkt', quiet=True); nltk.download('stopwords', quiet=True)"

# Copy the coyote package
COPY coyote/ /app/coyote/

# Copy shared modules (embedding_config.py)
COPY shared/ /app/shared/

# Create data directories
RUN mkdir -p /app/data/logs

# Expose Flask port
EXPOSE 5000

# Run the server
CMD ["python", "-m", "coyote.coyote_server"]
