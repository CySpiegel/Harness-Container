# Every input to this image is pinned to an exact version and verified by
# digest or checksum. To update:
#   - base images (FROM lines) and agents/ (npm agents): Dependabot opens PRs
#   - the ARGs below: update by hand, including the checksums
#     (see "Updating pinned versions" in README.md)

FROM ghcr.io/astral-sh/uv:0.13.13@sha256:b22461f453ec935bce4a4c3f81f6a0b108868936a28d19ba268187a561bb27af AS uv

FROM node:26-slim@sha256:0266f6c9d930c7e62881a56f737231ea23fc02b0e96703da0784a09032f71389

ARG GH_VERSION=2.106.1
ARG GLAB_VERSION=1.135.0
ARG GLAB_SHA256_AMD64=e2eba0ce951b1cdf96b7f7b5a81a6048df38f7ee9b62013c771cfbf9c8302a05
ARG GLAB_SHA256_ARM64=8d11f94990025840e659f9578dde2ca2baf9f33cfc4d32a2a0cb499b64e8c4e1
ARG AGY_RELEASE=1.5.24-5270640559783936
ARG AGY_SHA512_AMD64=00366289579d1e30e65a8b98ffff59ede938f3c2faf0b216701e2c78f0e9b71406026a93fced86aec98746e52f4c509cf7f5a2a96831d0441de1f34da1e20fe4
ARG AGY_SHA512_ARM64=5349ccec3d7bafc36cbdd06237a190717c24df57288cbcc26636fec4b9d2f366ff7337cc1c64c50e028ad251de2a48e1b83baaa0682fba7921e5e3149936186c
ARG HARNESS2_COMMIT=6868817518876de8fd170c6a8354daca273b6191

ARG DEBIAN_FRONTEND=noninteractive

# 1. Debian security updates, then base utilities, build tools, ripgrep, and Python 3
#    (from Debian's signed repos)
RUN apt-get update && apt-get upgrade -y && apt-get install -y --no-install-recommends \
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

# 2. GitHub CLI (gh), pinned version from GitHub's signed apt repository
RUN mkdir -p -m 755 /etc/apt/keyrings && \
    curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg \
      -o /etc/apt/keyrings/githubcli-archive-keyring.gpg && \
    chmod go+r /etc/apt/keyrings/githubcli-archive-keyring.gpg && \
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
      > /etc/apt/sources.list.d/github-cli.list && \
    apt-get update && apt-get install -y --no-install-recommends "gh=${GH_VERSION}" && \
    rm -rf /var/lib/apt/lists/*

# 3. GitLab CLI (glab), pinned version, checksum-verified
RUN set -eu; \
    arch="$(dpkg --print-architecture)"; \
    case "$arch" in \
      amd64) sum="$GLAB_SHA256_AMD64" ;; \
      arm64) sum="$GLAB_SHA256_ARM64" ;; \
      *) echo "unsupported architecture: $arch" >&2; exit 1 ;; \
    esac; \
    deb="glab_${GLAB_VERSION}_linux_${arch}.deb"; \
    curl -fsSL -o "/tmp/$deb" "https://gitlab.com/gitlab-org/cli/-/releases/v${GLAB_VERSION}/downloads/$deb"; \
    echo "$sum  /tmp/$deb" | sha256sum -c -; \
    apt-get update && apt-get install -y --no-install-recommends "/tmp/$deb"; \
    rm -rf "/tmp/$deb" /var/lib/apt/lists/*

# 4. Node-based agents, installed from agents/package-lock.json (exact versions + integrity hashes)
COPY agents/package.json agents/package-lock.json /opt/agents/
RUN cd /opt/agents && \
    npm ci --omit=dev --no-audit --no-fund && \
    npm cache clean --force && \
    node -e 'for (const d of Object.keys(require("./package.json").dependencies)) { \
        const p = require(`./node_modules/${d}/package.json`); \
        const b = typeof p.bin === "string" ? {[p.name.split("/").pop()]: p.bin} : (p.bin || {}); \
        for (const n of Object.keys(b)) console.log(n); }' > /tmp/agent-bins && \
    while read -r bin; do ln -s "/opt/agents/node_modules/.bin/$bin" "/usr/local/bin/$bin"; done < /tmp/agent-bins && \
    rm /tmp/agent-bins

# 5. uv (from the pinned image above) + Google Harness2 at a pinned commit
COPY --from=uv /uv /uvx /usr/local/bin/
RUN UV_TOOL_DIR=/opt/uv-tools UV_TOOL_BIN_DIR=/usr/local/bin \
    uv tool install "git+https://github.com/google-research/harness2.git@${HARNESS2_COMMIT}" && \
    rm -rf /root/.cache/uv

# 6. Google Antigravity CLI (agy), pinned release, checksum-verified
RUN set -eu; \
    arch="$(dpkg --print-architecture)"; \
    case "$arch" in \
      amd64) path="linux-x64/cli_linux_x64.tar.gz";   sum="$AGY_SHA512_AMD64" ;; \
      arm64) path="linux-arm/cli_linux_arm64.tar.gz"; sum="$AGY_SHA512_ARM64" ;; \
      *) echo "unsupported architecture: $arch" >&2; exit 1 ;; \
    esac; \
    curl -fsSL -o /tmp/agy.tar.gz "https://storage.googleapis.com/antigravity-public/antigravity-cli/${AGY_RELEASE}/${path}"; \
    echo "$sum  /tmp/agy.tar.gz" | sha512sum -c -; \
    tar -xzf /tmp/agy.tar.gz -C /tmp antigravity; \
    install -m 755 /tmp/antigravity /usr/local/bin/agy; \
    rm -f /tmp/agy.tar.gz /tmp/antigravity

# 7. Entrypoint that points agents at a LiteLLM/compatible gateway when HARNESS_LLM_URL is set
COPY --chmod=755 harness-entry.sh /usr/local/bin/harness-entry

USER node
WORKDIR /workspace
ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/harness-entry"]
CMD ["bash"]
