FROM node:26-slim

# 1. Install base utilities, build tools, ripgrep, and Python 3 dependencies
RUN apt-get update && apt-get install -y --no-install-recommends \
    git \
    ca-certificates \
    curl \
    wget \
    unzip \
    ripgrep \
    fd-find \
    jq \
    less \
    procps \
    file \
    tree \
    openssh-client \
    build-essential \
    tini \
    python3 \
    python3-venv \
    python3-pip \
    && ln -s /usr/bin/fdfind /usr/local/bin/fd \
    && rm -rf /var/lib/apt/lists/*

# 1b. Install GitHub CLI (gh) from GitHub's apt repository
RUN mkdir -p -m 755 /etc/apt/keyrings && \
    curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg \
      -o /etc/apt/keyrings/githubcli-archive-keyring.gpg && \
    chmod go+r /etc/apt/keyrings/githubcli-archive-keyring.gpg && \
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
      > /etc/apt/sources.list.d/github-cli.list && \
    apt-get update && apt-get install -y --no-install-recommends gh && \
    rm -rf /var/lib/apt/lists/*

# 1c. Install GitLab CLI (glab) from the latest GitLab release, checksum-verified
RUN set -eux; \
    ARCH="$(dpkg --print-architecture)"; \
    API="https://gitlab.com/api/v4/projects/gitlab-org%2Fcli/releases/permalink/latest"; \
    RELEASE="$(curl -fsSL "$API")"; \
    DEB_URL="$(echo "$RELEASE" | jq -r --arg a "$ARCH" '.assets.links[] | select(.name | endswith("_linux_" + $a + ".deb")) | .url')"; \
    SUMS_URL="$(echo "$RELEASE" | jq -r '.assets.links[] | select(.name == "checksums.txt") | .url')"; \
    DEB_NAME="$(echo "$RELEASE" | jq -r --arg a "$ARCH" '.assets.links[] | select(.name | endswith("_linux_" + $a + ".deb")) | .name')"; \
    cd /tmp; \
    curl -fsSL -o "$DEB_NAME" "$DEB_URL"; \
    curl -fsSL -o checksums.txt "$SUMS_URL"; \
    grep " ${DEB_NAME}\$" checksums.txt | sha256sum -c -; \
    apt-get install -y "./$DEB_NAME"; \
    rm -f "$DEB_NAME" checksums.txt

# 2. Install Node-based agents with postinstall scripts explicitly allowed
RUN npm install -g \
    --allow-scripts=@anthropic-ai/claude-code,@opencode/cli,protobufjs \
    @anthropic-ai/claude-code@latest \
    @openai/codex@latest \
    @opencode/cli@latest \
    @earendil-works/pi-coding-agent@latest \
    corepack@latest && \
    corepack enable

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

# 5. Entrypoint that points agents at a LiteLLM/compatible gateway when HARNESS_LLM_URL is set
COPY --chmod=755 harness-entry.sh /usr/local/bin/harness-entry

USER node
WORKDIR /workspace
ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/harness-entry"]
CMD ["bash"]
