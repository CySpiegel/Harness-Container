# Every input to this image is pinned to an exact version and verified by
# digest or checksum. To update:
#   - base images (FROM lines) and agents/ (npm agents): Dependabot opens PRs
#   - the ARGs below: update by hand, including the checksums
#     (see "Updating pinned versions" in README.md)

FROM ghcr.io/astral-sh/uv:0.13.14@sha256:c27ad011934a5ce853963fef628d402706dac38f6621bf9ccdae416e8fb225e8 AS uv

# Stage 1: install Node.js LTS from official checksum-verified tarball, use its
# bundled npm once to install /opt/agents from package-lock.json, then strip npm
# so its unpatched node-tar dependency never enters the runtime image.
FROM debian:trixie-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0 AS node-builder

ARG NODE_VERSION=26.15.0
ARG NODE_SHA256_AMD64=8cca2e7a67e8e7d21ba7929638b18c5ad1c77a3229c1105b687dd1522b7c3fc6
ARG NODE_SHA256_ARM64=9e5b85bcf94d014fa1790a3215f9d72974ad5832fa9f9b9459fa01d415fd30af
ARG DEBIAN_FRONTEND=noninteractive

RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates \
    curl \
    libatomic1 \
    xz-utils \
    && rm -rf /var/lib/apt/lists/*

RUN set -eu; \
    arch="$(dpkg --print-architecture)"; \
    case "$arch" in \
      amd64) node_arch="x64";   sum="$NODE_SHA256_AMD64" ;; \
      arm64) node_arch="arm64"; sum="$NODE_SHA256_ARM64" ;; \
      *) echo "unsupported architecture: $arch" >&2; exit 1 ;; \
    esac; \
    tarball="node-v${NODE_VERSION}-linux-${node_arch}.tar.xz"; \
    curl -fsSL -o "/tmp/$tarball" "https://nodejs.org/dist/v${NODE_VERSION}/$tarball"; \
    echo "$sum  /tmp/$tarball" | sha256sum -c -; \
    mkdir -p /opt/node; \
    tar -xJf "/tmp/$tarball" -C /opt/node --strip-components=1 --no-same-owner; \
    rm -f "/tmp/$tarball"

COPY agents/package.json agents/package-lock.json /opt/agents/
RUN export PATH="/opt/node/bin:$PATH"; \
    cd /opt/agents && \
    npm ci --omit=dev --no-audit --no-fund && \
    rm -rf /opt/node/lib/node_modules/npm \
           /opt/node/lib/node_modules/corepack \
           /opt/node/bin/npm \
           /opt/node/bin/npx \
           /opt/node/bin/corepack \
           /opt/node/CHANGELOG.md \
           /opt/node/README.md \
           /opt/node/LICENSE

# Stage 2: runtime image built directly on Debian slim
FROM debian:trixie-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0

ARG GH_VERSION=2.107.0
ARG GH_SHA256_AMD64=eef63efde703127117947baa68b4b21d29b3959a839a5ff131bcbad5e1967ba2
ARG GH_SHA256_ARM64=5bfb8243c06d2ae01f7370ebe8d04cac4ff76c46e9b0348e57489eb4415151c5
ARG GLAB_VERSION=1.138.0
ARG GLAB_SHA256_AMD64=d6ed875a6dcb6daf4e333e17b22dbb423c364cc6565c5e96aad852f8a78625c3
ARG GLAB_SHA256_ARM64=33ac9023e0815c1a3051f25189a1c5fb9cba214327bd5dcf5c2ae73ed5db969e
ARG AGY_RELEASE=1.5.28-5974023193100288
ARG AGY_SHA512_AMD64=011437903a2f6ecd91e7ad84730a8601429ae143efdbd3ffe1878147674bd5d083a692d6af5324dd85bb81806d7e78deacf0b97b2cb24e5a75711699597ebc11
ARG AGY_SHA512_ARM64=1e38c0ebd06af60180a5966bbae154679b96dd1532cb90e2ca812ca4b8f0ade8cee7d2fc81a8038424beadd3f557bfdc9b7f69db9ba9fe62806b169326f98d16
ARG HARNESS2_COMMIT=6868817518876de8fd170c6a8354daca273b6191

ARG DEBIAN_FRONTEND=noninteractive

# 1. Non-root runtime user (uid/gid 1000 matches --userns=keep-id:uid=1000,gid=1000),
#    Debian security updates, base utilities, build tools, ripgrep, and Python 3
RUN groupadd --gid 1000 node && \
    useradd --uid 1000 --gid node --shell /bin/bash --create-home node && \
    apt-get update && apt-get upgrade -y && apt-get install -y --no-install-recommends \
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
    libatomic1 \
    tini \
    python3 \
    python3-venv \
    python3-pip \
    && ln -s /usr/bin/fdfind /usr/local/bin/fd \
    && rm -rf /var/lib/apt/lists/*

# 2. GitHub CLI (gh), pinned version, checksum-verified
RUN set -eu; \
    arch="$(dpkg --print-architecture)"; \
    case "$arch" in \
      amd64) sum="$GH_SHA256_AMD64" ;; \
      arm64) sum="$GH_SHA256_ARM64" ;; \
      *) echo "unsupported architecture: $arch" >&2; exit 1 ;; \
    esac; \
    deb="gh_${GH_VERSION}_linux_${arch}.deb"; \
    curl -fsSL -o "/tmp/$deb" "https://github.com/cli/cli/releases/download/v${GH_VERSION}/$deb"; \
    echo "$sum  /tmp/$deb" | sha256sum -c -; \
    dpkg -i "/tmp/$deb"; \
    rm -f "/tmp/$deb"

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

# 4. Node.js LTS runtime + pre-installed Node agents + pnpm/yarn/npm/npx shims via corepack
ENV COREPACK_ENABLE_DOWNLOAD_PROMPT=0
COPY --from=node-builder /opt/node/ /usr/local/
COPY --from=node-builder /opt/agents /opt/agents
RUN cd /opt/agents && \
    node -e 'for (const d of Object.keys(require("./package.json").dependencies)) { \
        const p = require(`./node_modules/${d}/package.json`); \
        const b = typeof p.bin === "string" ? {[p.name.split("/").pop()]: p.bin} : (p.bin || {}); \
        for (const n of Object.keys(b)) console.log(n); }' > /tmp/agent-bins && \
    while read -r bin; do ln -s "/opt/agents/node_modules/.bin/$bin" "/usr/local/bin/$bin"; done < /tmp/agent-bins && \
    rm /tmp/agent-bins && \
    /usr/local/bin/corepack enable --install-directory /usr/local/bin && \
    /usr/local/bin/corepack enable --install-directory /usr/local/bin npm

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

# 8. Strip all setuid/setgid bits across the filesystem
RUN find / -xdev -perm /6000 -type f -exec chmod a-s {} +

USER node
WORKDIR /workspace
ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/harness-entry"]
CMD ["bash"]
