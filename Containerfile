# Every input to this image is pinned to an exact version and verified by
# digest or checksum. To update:
#   - base images (FROM lines) and agents/ (npm agents): Dependabot opens PRs
#   - the ARGs below: update by hand, including the checksums
#     (see "Updating pinned versions" in README.md)

FROM ghcr.io/astral-sh/uv:0.13.15@sha256:9e1afff0fa28872489c48436636abdb8b81f1a7cb4ad2052e73cb28b834f0027 AS uv

# Stage 0b: compile cisco-ai-skill-scanner's Go CEL helper with patched Go 1.27+
# so the image does not inherit Go stdlib CVEs from the upstream prebuilt wheel binary.
FROM golang:1.27-trixie@sha256:0927a69e8e51ee2a7c8a9eebd81faf0dc9b363f3192a7e84f8c9b41635565f3c AS cel-builder
ARG SKILL_SCANNER_VERSION=2.3.3
ARG SKILL_SCANNER_SDIST_SHA256=928fa81f77c46f10d58160d2126e95aa2a6ed1797190e2bce3cd0eb1eb971b5a
RUN set -eu; \
    python3 -c 'import json, sys, urllib.request; \
ver = sys.argv[1]; \
d = json.loads(urllib.request.urlopen(f"https://pypi.org/pypi/cisco-ai-skill-scanner/{ver}/json", timeout=30).read()); \
url = next(u["url"] for u in d["urls"] if u["filename"].endswith(".tar.gz")); \
urllib.request.urlretrieve(url, "/tmp/ss.tar.gz")' "$SKILL_SCANNER_VERSION" 2>/dev/null || \
    (apt-get update && apt-get install -y --no-install-recommends jq curl ca-certificates && \
     url="$(curl -fsSL "https://pypi.org/pypi/cisco-ai-skill-scanner/${SKILL_SCANNER_VERSION}/json" | jq -r '.urls[] | select(.filename | endswith(".tar.gz")) | .url')" && \
     curl -fsSL -o /tmp/ss.tar.gz "$url"); \
    echo "$SKILL_SCANNER_SDIST_SHA256  /tmp/ss.tar.gz" | sha256sum -c -; \
    mkdir -p /tmp/ss && tar -xzf /tmp/ss.tar.gz -C /tmp/ss --strip-components=1; \
    if ! command -v python3 >/dev/null 2>&1; then \
      apt-get update && apt-get install -y --no-install-recommends python3 && rm -rf /var/lib/apt/lists/*; \
    fi; \
    cd /tmp/ss; \
    python3 scripts/build_cel_helper.py --output-dir /out --helper-version "$SKILL_SCANNER_VERSION"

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
    curl -fsSL --retry 5 --retry-all-errors --retry-delay 3 -o "/tmp/$tarball" "https://nodejs.org/dist/v${NODE_VERSION}/$tarball"; \
    echo "$sum  /tmp/$tarball" | sha256sum -c -; \
    mkdir -p /opt/node; \
    tar -xJf "/tmp/$tarball" -C /opt/node --strip-components=1 --no-same-owner; \
    rm -f "/tmp/$tarball"

COPY agents/package.json agents/package-lock.json /opt/agents/
RUN export PATH="/opt/node/bin:$PATH"; \
    cd /opt/agents && \
    npm ci --omit=dev --no-audit --no-fund && \
    test -x /opt/agents/node_modules/@opencode/cli/bin/opencode.exe && \
    rm -rf /opt/agents/node_modules/@opencode/cli-linux-* && \
    find /opt/agents/node_modules -type f \( \
      -name '*.map' -o -name '*.d.ts' -o -name '*.d.mts' -o -name '*.d.cts' \
    \) -delete && \
    rm -rf /opt/node/lib/node_modules/npm \
           /opt/node/lib/node_modules/corepack \
           /opt/node/bin/npm \
           /opt/node/bin/npx \
           /opt/node/bin/corepack \
           /opt/node/include \
           /opt/node/share \
           /opt/node/CHANGELOG.md \
           /opt/node/README.md \
           /opt/node/LICENSE

# Stage 2: runtime image built directly on Debian slim
FROM debian:trixie-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0

ARG GH_VERSION=2.108.0
ARG GH_SHA256_AMD64=76a64c047e63e296c7dc193ec56918dd852b6da8f1dbeeab5e60eb1faed01b7f
ARG GH_SHA256_ARM64=dc79baf37de1cd59e48ea51176ab2e2f86822da14fc1f7aec7a9c5f6792843ac
ARG GLAB_VERSION=1.139.0
ARG GLAB_SHA256_AMD64=3d0723fc46713ffb3c51394ad74cac00e9393ede5fa279997e4a373b5a8ffa49
ARG GLAB_SHA256_ARM64=c9faf46bc7d3bf5cd44f31184d3432fe720c6cffda3c83af7142ab66cfdad4aa
ARG AGY_RELEASE=1.5.30-6546581994995712
ARG AGY_SHA512_AMD64=de52a594377781005cf96e28736e15f9e198abec6c473a366ada3c96072798d37a6327c8af4e6297e9bada5f3a1419c686588d85d09ac59a38335525d99dc868
ARG AGY_SHA512_ARM64=9d8cd240217558b6bfd78d1128f61972266e2da8461f1c0a099e211042847863c50bc9873232f3927b123901585faa8513375b614cd4318817452b41562f0e83
ARG HARNESS2_COMMIT=6868817518876de8fd170c6a8354daca273b6191
ARG HERMES_VERSION=1.0.3
ARG HERMES_COMMIT=60f02fd5d097727771f516774922ee6f319ee02f
ARG PYTHON314_TAG=20261211
ARG PYTHON314_VERSION=3.14.11
ARG PYTHON314_SHA256_AMD64=aaa35bdf0d0e1319bebdeb87b480c990ad47aecf3d76ac20bcfcb4f482907aaa
ARG PYTHON314_SHA256_ARM64=e3f52f9be7062b915c5c45d3d7f91dd757f3e28c9ad4e76d19f8fc75b0c8797e
ARG SKILL_SCANNER_VERSION=2.3.3
ARG SKILL_SCANNER_SHA256_AMD64=b4941d549e0dcbebdce5d5913a785aac356f9a1de3004207a19409c3fe1b5db0
ARG SKILL_SCANNER_SHA256_ARM64=0ce3aaf89e31684feadb6f87322565ab7476b80ea29f4ba5bf9bca06ab6049b8
ARG GARAK_VERSION=0.18.0
ARG GARAK_SHA256=011e97f1c4d07a64c4313cadf48b07ee41e6b17d35ebb2f88cb9546366d4c762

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
    tmux \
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
    curl -fsSL --retry 5 --retry-all-errors --retry-delay 3 -o "/tmp/$deb" "https://github.com/cli/cli/releases/download/v${GH_VERSION}/$deb"; \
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
    curl -fsSL --retry 5 --retry-all-errors --retry-delay 3 -o "/tmp/$deb" "https://gitlab.com/gitlab-org/cli/-/releases/v${GLAB_VERSION}/downloads/$deb"; \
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

# 5. uv (from the pinned image above) + Google Harness2 + security scanners
#    (cisco-ai-skill-scanner for offline per-harness skill auditing, and NVIDIA
#    garak for local LLM red-teaming), all checksum-verified before install.
COPY --from=uv /uv /uvx /usr/local/bin/
COPY --from=cel-builder /out/ /tmp/cel-out/
RUN set -eu; \
    export UV_TOOL_DIR=/opt/uv-tools UV_TOOL_BIN_DIR=/usr/local/bin; \
    uv tool install "git+https://github.com/google-research/harness2.git@${HARNESS2_COMMIT}"; \
    arch="$(dpkg --print-architecture)"; \
    case "$arch" in \
      amd64) whl_arch="manylinux_2_17_x86_64";  ss_sum="$SKILL_SCANNER_SHA256_AMD64" ;; \
      arm64) whl_arch="manylinux_2_17_aarch64"; ss_sum="$SKILL_SCANNER_SHA256_ARM64" ;; \
      *) echo "unsupported architecture: $arch" >&2; exit 1 ;; \
    esac; \
    python3 -c 'import json, sys, urllib.request; \
ss_ver, whl_arch, gk_ver = sys.argv[1], sys.argv[2], sys.argv[3]; \
ss = json.loads(urllib.request.urlopen(f"https://pypi.org/pypi/cisco-ai-skill-scanner/{ss_ver}/json", timeout=30).read()); \
ss_url = next(u["url"] for u in ss["urls"] if u["filename"].endswith(f"{whl_arch}.whl")); \
urllib.request.urlretrieve(ss_url, "/tmp/skill_scanner.whl"); \
open("/tmp/ss_name", "w").write(ss_url.rsplit("/", 1)[-1]); \
gk = json.loads(urllib.request.urlopen(f"https://pypi.org/pypi/garak/{gk_ver}/json", timeout=30).read()); \
gk_url = next(u["url"] for u in gk["urls"] if u["filename"].endswith("-py3-none-any.whl")); \
urllib.request.urlretrieve(gk_url, "/tmp/garak.whl"); \
open("/tmp/gk_name", "w").write(gk_url.rsplit("/", 1)[-1])' "$SKILL_SCANNER_VERSION" "$whl_arch" "$GARAK_VERSION"; \
    ss_file="/tmp/$(cat /tmp/ss_name)"; mv /tmp/skill_scanner.whl "$ss_file"; \
    gk_file="/tmp/$(cat /tmp/gk_name)"; mv /tmp/garak.whl "$gk_file"; \
    echo "$ss_sum  $ss_file" | sha256sum -c -; \
    echo "$GARAK_SHA256  $gk_file" | sha256sum -c -; \
    uv tool install "$ss_file"; \
    cel_dir="/opt/uv-tools/cisco-ai-skill-scanner/lib/python3.13/site-packages/skill_scanner/core/cel/_bin"; \
    install -m 755 "/tmp/cel-out/skill-scanner-cel-go-linux-${arch}" "$cel_dir/skill-scanner-cel-go-linux-${arch}"; \
    install -m 644 /tmp/cel-out/manifest.json "$cel_dir/manifest.json"; \
    sed -i '/[sp]k_test_/d' /opt/uv-tools/cisco-ai-skill-scanner/lib/python3.13/site-packages/skill_scanner/data/*_policy.yaml; \
    uv tool install --torch-backend cpu \
      --with "litellm>=1.100.4,<2,!=1.101.0,!=1.101.1,!=1.101.2,!=1.102.0,!=1.102.1,!=1.103.0,!=1.107.0" \
      --with "click>=8.3.3" \
      --with "urllib3>=2.8.0" \
      --with "pyjwt>=2.15.0" \
      --with "httplib2>=0.32.0" \
      --with "pyasn1>=0.6.5" \
      "$gk_file"; \
    uv pip uninstall --python /opt/uv-tools/garak/bin/python pip; \
    rm -rf /opt/uv-tools/garak/lib/python*/site-packages/torch/include \
           /opt/uv-tools/garak/lib/python*/site-packages/torch/test \
           /opt/uv-tools/garak/lib/python*/site-packages/torch/share \
           /opt/uv-tools/garak/lib/python*/site-packages/torch/bin/test_* \
           /opt/uv-tools/garak/lib/python*/site-packages/torch/bin/*Test \
           /opt/uv-tools/garak/lib/python*/site-packages/torch/bin/protoc* \
           /opt/uv-tools/garak/lib/python*/site-packages/pandas/tests \
           /opt/uv-tools/garak/lib/python*/site-packages/pyarrow/include; \
    case "$arch" in \
      amd64) py_arch="x86_64";  py_sum="$PYTHON314_SHA256_AMD64" ;; \
      arm64) py_arch="aarch64"; py_sum="$PYTHON314_SHA256_ARM64" ;; \
    esac; \
    py_tar="cpython-${PYTHON314_VERSION}+${PYTHON314_TAG}-${py_arch}-unknown-linux-gnu-install_only_stripped.tar.gz"; \
    curl -fsSL --retry 5 --retry-all-errors --retry-delay 3 -o "/tmp/$py_tar" \
      "https://github.com/astral-sh/python-build-standalone/releases/download/${PYTHON314_TAG}/cpython-${PYTHON314_VERSION}%2B${PYTHON314_TAG}-${py_arch}-unknown-linux-gnu-install_only_stripped.tar.gz"; \
    echo "$py_sum  /tmp/$py_tar" | sha256sum -c -; \
    mkdir -p /opt/python314; \
    tar -xzf "/tmp/$py_tar" -C /opt/python314 --strip-components=1 --no-same-owner; \
    rm -rf "/tmp/$py_tar" \
           /opt/python314/lib/python3.14/site-packages/pip* \
           /opt/python314/share/terminfo \
           /opt/python314/share/man; \
    git init -q /opt/hermes; \
    git -C /opt/hermes fetch -q --depth 1 https://github.com/NousResearch/hermes-agent.git "${HERMES_COMMIT}"; \
    git -C /opt/hermes checkout -q FETCH_HEAD; \
    rm -rf /opt/hermes/.git \
           /opt/hermes/tests /opt/hermes/apps /opt/hermes/web /opt/hermes/website /opt/hermes/docs \
           /opt/hermes/contributors /opt/hermes/.github /opt/hermes/tests-js /opt/hermes/docker /opt/hermes/nix; \
    sed -i "s/^version = \"0\\.0\\.0\"$/version = \"${HERMES_VERSION}\"/" /opt/hermes/pyproject.toml; \
    sed -i '/service-account JSON/d' /opt/hermes/agent/redact_secret_sources.py; \
    cd /opt/hermes; \
    uv sync --python /opt/python314/bin/python3.14 --frozen --no-dev --extra anthropic --extra documents --no-install-project; \
    uv pip install --python /opt/hermes/.venv/bin/python --no-deps -e .; \
    printf '{"schemaVersion":2,"commit":"%s","distribution":"docker","source":"harness-container","updateMechanism":"external"}\n' \
      "$HERMES_COMMIT" > /opt/hermes/install-stamp.json; \
    printf 'docker\n' > /opt/hermes/.install_method; \
    rm -f /opt/hermes/.venv/.lock; \
    find /opt/uv-tools /opt/hermes /opt/python314 -type d -name '__pycache__' -prune -exec rm -rf {} +; \
    find /opt/uv-tools /opt/hermes /opt/python314 -type f \( -name '*.pyc' -o -name '*.pyo' \) -delete; \
    chmod -R a+rX,go-w /opt/hermes /opt/python314; \
    ln -sf /opt/hermes/.venv/bin/hermes /usr/local/bin/hermes; \
    ln -sf /opt/hermes/.venv/bin/hermes-acp /usr/local/bin/hermes-acp; \
    rm -rf "$ss_file" "$gk_file" /tmp/ss_name /tmp/gk_name /tmp/cel-out /tmp/uv-* /root/.cache/uv /root/.local/bin

# 6. Google Antigravity CLI (agy), pinned release, checksum-verified
RUN set -eu; \
    arch="$(dpkg --print-architecture)"; \
    case "$arch" in \
      amd64) path="linux-x64/cli_linux_x64.tar.gz";   sum="$AGY_SHA512_AMD64" ;; \
      arm64) path="linux-arm/cli_linux_arm64.tar.gz"; sum="$AGY_SHA512_ARM64" ;; \
      *) echo "unsupported architecture: $arch" >&2; exit 1 ;; \
    esac; \
    curl -fsSL --retry 5 --retry-all-errors --retry-delay 3 -o /tmp/agy.tar.gz "https://storage.googleapis.com/antigravity-public/antigravity-cli/${AGY_RELEASE}/${path}"; \
    echo "$sum  /tmp/agy.tar.gz" | sha512sum -c -; \
    tar -xzf /tmp/agy.tar.gz -C /tmp antigravity; \
    install -m 755 /tmp/antigravity /usr/local/bin/agy; \
    rm -f /tmp/agy.tar.gz /tmp/antigravity

# 7. Entrypoint that points agents at a LiteLLM/compatible gateway when HARNESS_LLM_URL is set,
#    plus per-harness offline skill scanner driver
COPY --chmod=755 harness-entry.sh /usr/local/bin/harness-entry
COPY --chmod=755 harness-skill-scan.sh /usr/local/bin/harness-skill-scan

# 8. Strip all setuid/setgid bits across the filesystem
RUN find / -xdev -perm /6000 -type f -exec chmod a-s {} +

USER node
WORKDIR /workspace
ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/harness-entry"]
CMD ["bash"]
