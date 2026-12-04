FROM node:26-slim

# 1. Install base utilities, ripgrep, and Python 3 dependencies
RUN apt-get update && apt-get install -y --no-install-recommends \
    git \
    ca-certificates \
    curl \
    unzip \
    ripgrep \
    python3 \
    python3-venv \
    python3-pip \
    && rm -rf /var/lib/apt/lists/*

# 2. Install Node-based agents with postinstall scripts explicitly allowed
RUN npm install -g \
    --allow-scripts=@anthropic-ai/claude-code,@opencode/cli,protobufjs \
    @anthropic-ai/claude-code@latest \
    @openai/codex@latest \
    @opencode/cli@latest \
    @earendil-works/pi-coding-agent@latest

# 3. Install uv + Google Harness2 CLI (URL split to avoid UI truncation)
RUN PROTO="https://" && \
    HOST="github.com" && \
    REPO="google-research/harness2.git" && \
    pip3 install --no-cache-dir --break-system-packages uv && \
    UV_TOOL_DIR=/opt/uv-tools UV_TOOL_BIN_DIR=/usr/local/bin \
    uv tool install "git+${PROTO}${HOST}/${REPO}"

# 4. Install Google Antigravity CLI (agy) into /usr/local/bin
RUN PROTO="https://" && \
    HOST="antigravity.google" && \
    curl -fsSL "${PROTO}${HOST}/cli/install.sh" | bash && \
    find /root -name "agy" -type f -exec mv {} /usr/local/bin/agy \; && \
    chmod +x /usr/local/bin/agy

USER node
WORKDIR /workspace
CMD ["bash"]
