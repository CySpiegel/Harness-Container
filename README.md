# Harness Container

A container image with several AI coding agents ready to run against your local projects:

| Command    | Agent |
|------------|-------|
| `claude`   | [Claude Code](https://www.npmjs.com/package/@anthropic-ai/claude-code) |
| `codex`    | [OpenAI Codex CLI](https://www.npmjs.com/package/@openai/codex) |
| `hermes`   | [Hermes Agent](https://github.com/NousResearch/hermes-agent) (Nous Research) |
| `opencode` | [opencode](https://www.npmjs.com/package/@opencode/cli) |
| `pi`       | [pi coding agent](https://www.npmjs.com/package/@earendil-works/pi-coding-agent) |
| `harness2` | [Google Research Harness2](https://github.com/google-research/harness2) |
| `agy`      | Google Antigravity CLI |

The image also includes:
- **Security & red-teaming:** `skill-scanner` (`harness-scan` for offline per-harness skill, command and MCP security auditing) and [NVIDIA Garak](https://github.com/NVIDIA/garak) (`garak` for local/cloud LLM vulnerability red-teaming)
- **Version control and forges:** `git`, `gh` (GitHub CLI), `glab` (GitLab CLI), `openssh-client`
- **Search and files:** `ripgrep`, `fd`, `jq`, `tree`, `file`, `less`
- **Build:** `build-essential` (gcc, g++, make), Node.js 26 LTS with `npm`/`pnpm`/`yarn` via Corepack, Python 3 with `uv`
- **Process handling:** `tini`

Image: [`docker.io/cyspiegel/harness-container`](https://hub.docker.com/r/cyspiegel/harness-container) (`linux/amd64` and `linux/arm64` / Apple Silicon)
Source: [github.com/CySpiegel/Harness-Container](https://github.com/CySpiegel/Harness-Container)

## Quick start

Works on Linux (`x86_64` and `arm64`) and macOS (Apple Silicon and Intel). Requires [Podman](https://podman.io/) (rootless recommended) or [Docker](https://www.docker.com/), and `bash` or `zsh`.

```bash
git clone https://github.com/CySpiegel/Harness-Container.git
cd Harness-Container
./install-container-aliases.sh
source ~/.bashrc   # or ~/.zshrc
```

The installer walks through a quick interactive setup (press Enter at any prompt to keep the default, or pass `-y` / `--defaults` for a non-interactive install):

1. **Container backend:** auto-detects Podman or Docker, and asks which to use if both are installed (`--podman` / `--docker`).
2. **Shell config file:** auto-detects `~/.bashrc` or `~/.zshrc` from `$SHELL` (`--rc <path>`).
3. **Image source:** pull from Docker Hub on first run, pull immediately (`--pull`), or build `harness-container:local` right away (`--build`). Whenever `harness-container:local` exists, the aliases use it automatically.
4. **Agent selection:** install all 7 agent commands or pick a subset (`--agents "claude codex hermes"`).
5. **Command prefix (keep native installs alongside container installs):** optionally add any prefix to the installed commands (`--prefix <prefix>`), for example `container_` (`container_claude`, `container_hermes`, ...) or `container` (`containerclaude`, `containerhermes`, ...), leaving host-installed agents untouched. The chosen prefix is stored on a single `_HARNESS_PREFIX=...` line at the top of the block in `~/.bashrc` / `~/.zshrc`, so you can change or clear it later by editing that one line and re-sourcing.
6. **Import existing logins:** if `~/.claude`, `~/.codex`, `~/.hermes`, `~/.pi`, or `~/.gemini` exist on the host, optionally copy them once into isolated `~/.harness/<agent>/home` directories.
7. **Default settings:** optionally set default memory/CPU limits, SSH/Git token forwarding, or a default LiteLLM gateway.

## Usage

Run an agent in the current directory (using `claude`, or `<prefix>claude` if you chose a prefix during install):

```bash
cd ~/projects/my-app
claude
```

Or pass a directory as the first argument:

```bash
codex ~/projects/my-app
```

Any further arguments go to the agent, for example `claude --version`.

### What the agent can access

| Host path | Container path | Access |
|-----------|----------------|--------|
| Current dir (or the directory you passed) | `/workspace` | Read-write: the project the agent works on |
| `.git/hooks`, `.git/config`, `.envrc`, `.vscode/tasks.json` in the project | `/workspace/...` | Read-only by default (`HARNESS_ALLOW_GIT_CONFIG=1` to unlock) |
| `~/.harness/<agent>/home` | `/home/node` | Read-write: that agent's own settings and logins |
| `~/.gitconfig` (if it exists) | `/home/node/.gitconfig` | Read-only: so commits use your name and email |

Nothing else from your home directory is visible. Each agent gets its own home under `~/.harness/`, separate from the `~/.claude`, `~/.codex`, etc. used by agents you run directly on the host, so the agents can't change each other's settings or yours. Logins persist between runs.

Files the agent creates are owned by your user on the host (`--userns=keep-id` on Podman, `--user $(id -u):$(id -g)` on Docker). On rootless Linux Podman without kernel idmapped overlay mounts, Podman builds a one-time cached user-namespace copy of each newly pulled or locally built image; `./build.sh`, `./install-container-aliases.sh --pull`/`--build`, `harness-update`, and first launch pre-warm this cache automatically with a status message so subsequent runs start immediately.

The aliases refuse to run with your home directory or `/` as the workspace.

### API keys

Each agent only receives the keys it uses, if they are set in your shell:

| Agent | Variables passed |
|-------|------------------|
| `claude` | `ANTHROPIC_API_KEY` |
| `codex` | `OPENAI_API_KEY` |
| `hermes` | `OPENROUTER_API_KEY`, `NOUS_API_KEY`, `ANTHROPIC_API_KEY`, `CLAUDE_CODE_OAUTH_TOKEN`, `OPENAI_API_KEY`, `GEMINI_API_KEY`, `GOOGLE_API_KEY`, `DEEPSEEK_API_KEY`, `XAI_API_KEY`, `GLM_API_KEY`, `ZAI_API_KEY`, `KIMI_API_KEY`, `MINIMAX_API_KEY`, `DASHSCOPE_API_KEY`, `HF_TOKEN` |
| `opencode`, `pi` | `ANTHROPIC_API_KEY`, `OPENAI_API_KEY`, `GEMINI_API_KEY` |
| `harness2`, `agy` | `GEMINI_API_KEY`, `GOOGLE_CLOUD_PROJECT`, `GOOGLE_CLOUD_LOCATION` |

### Options

Set these in your shell (or before a single command, e.g. `HARNESS_SSH=1 claude`) to override your installed defaults:

| Variable | Default | Effect |
|----------|---------|--------|
| `HARNESS_NETWORK` | `default` | Network mode: `default` (internet allowed, host services isolated), `none` (completely offline), or any Podman/Docker network name (e.g. `mcp-net` to connect to MCP servers and/or a local LiteLLM container on the same container network). |
| `HARNESS_ALLOW_GIT_CONFIG=1` | off | Allow the agent to modify `.git/hooks`, `.git/config`, `.envrc`, and `.vscode/tasks.json` (mounted read-only by default). |
| `HARNESS_READONLY=1` | off | Mount the container root filesystem read-only (with bounded tmpfs on `/tmp` and `/var/tmp`). |
| `HARNESS_SSH=1` | off | Forward your SSH agent so `git` over SSH works (`0` disables a saved default). The agent can then use every key loaded in your agent. |
| `HARNESS_GIT_TOKENS=1` | off | Pass `GH_TOKEN`, `GITHUB_TOKEN`, `GITLAB_TOKEN`, `GITLAB_HOST` for `gh` / `glab`. Use tokens scoped to the repos you need. |
| `HARNESS_ENV` | empty | Extra variable names to pass, space-separated, e.g. `HARNESS_ENV="DEEPSEEK_API_KEY"` |
| `HARNESS_MEMORY` | `8g` | Memory limit with unit, e.g. `8g`, `16g`, `4096m` (min `64m`); `0` or `none` for unlimited |
| `HARNESS_CPUS` | none | Max CPU cores (`1` = 1 core, `0.5` = half a core, `4` = 4 cores; min `0.01`); `0` or `none` for unlimited |
| `HARNESS_PIDS` | `4096` | Process limit |
| `HARNESS_MASK` | common secret files | Name patterns of files and folders to hide from the agent (see below); `none` hides nothing |
| `HARNESS_MASK_EXTRA` | empty | Extra patterns to hide on top of the defaults, e.g. `"secrets.yaml *.sqlite"` |
| `HARNESS_HOST_ACCESS=1` | off | Let the container reach services running on this machine. Other machines on your network are reachable either way. |
| `HARNESS_IMAGE` | local build if present, else published image | Image to run |

### Hidden secret files

Before each run, files in the project matching these names are replaced with an empty, read-only file inside the container (folders with an empty tmpfs). Your real files are untouched, and MCP configuration files (such as `.mcp.json`) are intentionally left visible so agents can connect to MCP servers on your Podman/Docker network:

`.env`, `.env.*`, `*.pem`, `*.key`, `*.p12`, `*.pfx`, `*.jks`, `*.keystore`, `id_rsa`, `id_dsa`, `id_ecdsa`, `id_ed25519`, `.npmrc`, `.yarnrc.yml`, `.pypirc`, `.netrc`, `.git-credentials`, `.pgpass`, `credentials.json`, `service-account*.json`, `*.tfvars`, `*.tfstate`, `*.tfstate.backup`, `kubeconfig`, `kubeconfig.*`, `.vault-token`, `*.kdbx`, `*.age`, and the folders `.aws`, `.ssh`, `.gnupg`, `.docker`, `.kube`.

Files ending in `.example`, `.sample`, `.template`, `.tmpl` or `.dist` are left visible, and `node_modules`, `.git`, `.venv` and `venv` are not searched. The search goes 6 folders deep (`HARNESS_MASK_DEPTH` to change).

If a project needs one of these files to run (for example `.env` for a dev server), set your own list: `HARNESS_MASK="*.pem .aws" claude`, or `HARNESS_MASK=none` to hide nothing.

Limits: secrets committed to git history are still readable through `.git`, and files created during the run aren't hidden.

### Moving existing logins into the container

`./install-container-aliases.sh` offers to copy existing host configs automatically. You can also log in inside the container or copy them by hand once (a copy, so the container can't modify the original):

```bash
mkdir -p ~/.harness/claude/home && cp -a ~/.claude ~/.claude.json ~/.harness/claude/home/
mkdir -p ~/.harness/codex/home  && cp -a ~/.codex ~/.harness/codex/home/
mkdir -p ~/.harness/hermes/home/.hermes && cp -a ~/.hermes/config.yaml ~/.hermes/auth.json ~/.hermes/.env ~/.harness/hermes/home/.hermes/
mkdir -p ~/.harness/pi/home     && cp -a ~/.pi ~/.harness/pi/home/
mkdir -p ~/.harness/agy/home    && cp -a ~/.gemini ~/.harness/agy/home/   # then: agy plugin import gemini
```

## Using a LiteLLM gateway (local or self-hosted models)

Instead of each vendor's cloud, the agents can use a [LiteLLM](https://docs.litellm.ai/) proxy, which can front local model servers (Ollama, vLLM, llama.cpp, LM Studio) and cloud providers behind one address. You can set a default gateway during `./install-container-aliases.sh` or export these variables:

```bash
export HARNESS_LLM_URL=http://192.168.1.50:4000   # your LiteLLM address
export HARNESS_LLM_MODEL=qwen3-coder               # a model_name from your LiteLLM config
export HARNESS_LLM_KEY=sk-...                      # LiteLLM master or virtual key, if required
claude
```

Optional: `HARNESS_LLM_SMALL_MODEL` sets a faster model for background tasks (Claude Code uses it for things like titles and summaries). Set `HARNESS_LLM_URL=""` on a command to bypass a saved default gateway for a single run.

When `HARNESS_LLM_URL` is set, no vendor API keys are passed to the container, and each agent is configured automatically:

| Agent | Connects to | How it's configured |
|-------|-------------|---------------------|
| `claude` | `/v1/messages` (Anthropic format) | `ANTHROPIC_BASE_URL`, `ANTHROPIC_AUTH_TOKEN` and model variables |
| `codex` | `/v1/responses` (OpenAI Responses) | `-c` overrides for a `litellm` provider |
| `opencode` | `/v1/chat/completions` | `OPENCODE_CONFIG_CONTENT` with a `litellm` provider |
| `pi` | `/v1/chat/completions` | a `litellm` provider added to `~/.pi/agent/models.json` (other providers are kept) |
| `hermes` | `/v1/chat/completions` | `hermes config set` for the `custom` OpenAI-compatible provider + `--provider custom -m <model>` |
| `agy`, `harness2` | not supported | they keep using Google's cloud |

Pick models by their LiteLLM `model_name`; inside opencode and pi they appear as `litellm/<name>`.

Things to know:
- **Use models with tool calling.** All the agents depend on it. Mark local models with `supports_function_calling: true` in LiteLLM's `model_info`.
- **Context length.** Agents send large prompts. Give local models at least 32k context, ideally 64k or more (with Ollama, set `OLLAMA_CONTEXT_LENGTH`).
- **Codex** warns that it has no metadata for non-OpenAI model names. That's expected.
- **Claude Code** isn't officially supported by Anthropic on non-Claude models, and its `/model` menu only lists the model you set.
- **pi** stores the gateway key in `~/.harness/pi/home/.pi/agent/models.json`.
- **Keep LiteLLM updated and pinned.** LiteLLM had two compromised releases in 2026 (1.82.7/1.82.8 in March, 1.107.0 in October) and several serious CVEs. Run a recent version, pin it by digest, and rotate any keys it held if you ever ran an affected release.

If LiteLLM runs on the **same machine** as the containers, set `HARNESS_HOST_ACCESS=1` and use `http://host.containers.internal:4000`. LiteLLM must listen on your network address (not only `127.0.0.1`).

## Skill security scanning & LLM red-teaming

Two open-source security tools run locally inside the container — no data is sent to NVIDIA, Cisco, or any third party.

### Per-harness skill & MCP scanning (`harness-scan`)

`harness-scan` mounts a harness's isolated home (`~/.harness/<agent>/home`) read-only with `--network=none` (completely offline), audits all installed `SKILL.md` packages (YARA signatures, prompt-injection rules, AST/behavioral dataflow analysis on bundled Python/bash/JS scripts, and trigger checks), checks custom command markdown files, and summarizes configured MCP servers:

```bash
harness-scan claude                         # scan skills/commands/MCP installed in Claude Code
harness-scan codex ~/projects/my-app        # scan Codex skills + project-level skills in my-app
harness-scan all                            # scan every harness (claude, codex, opencode, pi, harness2, agy, hermes)
harness-scan claude --format markdown --detailed
harness-scan claude --fail-on-severity high # exit non-zero on high/critical findings
harness-scan claude --use-llm               # optional semantic pass via your LiteLLM gateway or API key
```

### Local LLM vulnerability red-teaming (`garak`)

[NVIDIA Garak](https://github.com/NVIDIA/garak) (`garak`, or `<prefix>garak` if you configured a command prefix) runs inside the isolated container with CPU PyTorch and reports saved under `~/.harness/garak/home`:

```bash
garak --list_probes
# Red-team a local LiteLLM / OpenAI-compatible model on your LAN:
HARNESS_LLM_URL=http://192.168.1.50:4000 HARNESS_LLM_MODEL=qwen3-coder \
  garak --model_type openai --model_name qwen3-coder --probes promptinject
```

## Security model

The container is meant to let agents work on a project without access to the rest of your machine.

**What it protects:**
- Built directly on `debian:trixie-slim` with a non-root user (`node`), no `sudo`, all `setuid`/`setgid` bits stripped from the filesystem, all Linux capabilities dropped (`--cap-drop=ALL`), `no-new-privileges` set, private IPC namespace (`--ipc=private`), and isolated container hostname (`--hostname harness`). Rootless Podman is recommended where available.
- Only the project directory, the agent's own home under `~/.harness/` and a read-only `~/.gitconfig` are mounted.
- `.git/hooks`, `.git/config`, `.envrc` and `.vscode/tasks.json` in the project are mounted read-only by default (so prompt injection cannot plant git hooks or `core.fsmonitor` / `core.sshCommand` commands that run on your host later), and any newly created `.envrc` or `.vscode/tasks.json` is flagged when the session exits.
- Each agent gets only its own API keys. SSH keys and GitHub/GitLab tokens are not shared unless you opt in.
- Common secret files in the project (`.env`, private keys, cloud/Vault/Kubernetes credentials, password databases) are hidden from the agent, while leaving MCP server configs usable.
- Agent logins under `~/.harness` are only readable by your user.
- Memory and process limits stop a runaway agent from overloading the host.
- Services running on this machine are isolated by default (`pasta --map-guest-addr,none` on Podman, bridge isolation without host-gateway mapping on Docker) unless you set `HARNESS_HOST_ACCESS=1`. You can also set `HARNESS_NETWORK=none` for offline runs or `HARNESS_NETWORK=<network>` to attach directly to an isolated Podman/Docker network hosting MCP servers and/or LiteLLM (create the network with `--internal` to block all public internet egress while keeping local models and MCP servers reachable).

**What it does not protect against:**
- **Other project files you execute on your host later.** The agent can still edit `Makefile`, shell scripts, and `package.json` scripts inside `/workspace`. Review project diffs before running build scripts directly on the host.
- **Network access (in default mode).** Unless `HARNESS_NETWORK=none` or an `--internal` container network is used, the agent can reach the internet and other machines on your network, so it can send anything in the project or its API keys anywhere. Blocking this machine's services is best-effort: services listening on a second network interface or a VPN address of this machine may still be reachable.
- **Whatever you opt into.** With `HARNESS_SSH=1` or `HARNESS_GIT_TOKENS=1` the agent can act as you on every server or repo those credentials reach; with `HARNESS_ALLOW_GIT_CONFIG=1` it can edit `.git/config` and `.git/hooks`.
- **The agents themselves.** You're trusting each agent's vendor and their dependencies.

**Supply chain:** every input to the image is pinned to an exact version and verified: base images (`debian:trixie-slim`, `uv`) by multi-arch digest, Node.js 26 LTS, `gh`, `glab` and `agy` by official SHA-256/SHA-512 checksums, npm agents by `agents/package-lock.json` integrity hashes (enforcing `allowScripts` and built in an isolated builder stage so bundled `npm` is never copied into the runtime image; `npm`, `pnpm` and `yarn` run via Corepack shims), Harness2 by git commit, and GitHub Actions by commit SHA. Every Monday (and on manual workflow runs), `.github/scripts/update-versions.py` automatically bumps all pinned versions, checksums, and digests to their newest upstream releases before building without cache. Every build (`linux/amd64` and `linux/arm64`) is scanned with [Grype](https://github.com/anchore/grype) and [Trivy](https://github.com/aquasecurity/trivy) before anything is committed back to `main` or published to Docker Hub. Both scanners fail the build on high or critical vulnerabilities that have a fix available, and Trivy also fails it on any secret found in the image. Known findings that can't be fixed yet (currently none) are listed once in `.trivyignore.yaml`, each with a reason, the file it applies to and an expiry date, after which the build fails again until someone reviews it. Trivy reads the file directly; the workflow converts it into Grype's ignore rules (`.github/scripts/grype-ignore.py`). Trivy runs from its official image pinned by digest (`.github/trivy/Dockerfile`), against a saved copy of the image, with no access to Docker or credentials. Each published multi-arch image carries SLSA provenance, an SBOM, and a keyless [Sigstore Cosign](https://docs.sigstore.dev/) signature tied to GitHub Actions OIDC (`harness-update` verifies the signature automatically whenever `cosign` is installed on the host, while local builds via `./build.sh` work without signing or keys).

## Updating

Every push to `main` and every Monday scheduled rebuild automatically cuts a new date-based GitHub Release (`vYYYY.MM.DD`) and publishes matching `YYYY.MM.DD` and `latest` tags to Docker Hub after passing both vulnerability scanners. To pull the newest published image (and pre-warm the rootless Podman user-namespace cache automatically on Linux):

```bash
harness-update
```

To pick up changes to the aliases or reconfigure your prefix, backend or defaults, pull this repo and run `./install-container-aliases.sh` again. It replaces the previous block instead of adding a duplicate.

## Image tags

Every published tag is a multi-arch manifest supporting `linux/amd64` and `linux/arm64` (native on Apple Silicon Macs and ARM64 Linux):

| Tag | Contents |
|-----|----------|
| `latest` | Newest build: every push to `main` and every weekly Monday update/rebuild |
| `YYYY.MM.DD` (or `YYYY.MM.DD-N`) | Date-stamped release matching the `vYYYY.MM.DD` GitHub Release (e.g. `2026.12.11`, `2026.12.11-2` if multiple releases occur on the same UTC day) |

## Updating pinned versions

All container inputs are updated automatically every Monday (and whenever the workflow is triggered manually via `workflow_dispatch`) by `.github/scripts/update-versions.py`, and committed to `main` only after the build, Grype scan, and Trivy scan succeed:
- base image multi-arch digests (`debian:trixie-slim`, `uv`, and `.github/trivy/Dockerfile`)
- the Node agents in `agents/package.json` and `agents/package-lock.json` (rejecting any unexpected dependency install scripts outside `allowScripts`)
- all `Containerfile` `ARG`s and their official checksums (`NODE_VERSION`, `GH_VERSION`, `GLAB_VERSION`, `AGY_RELEASE`, `HARNESS2_COMMIT`)

Dependabot (`.github/dependabot.yml`) opens weekly pull requests for the pinned GitHub Actions commit SHAs in `.github/workflows/release.yml`.

You can also run `python3 .github/scripts/update-versions.py` locally at any time, or edit any `ARG` at the top of `Containerfile` by hand:

| Tool | Version `ARG` | Checksum to update |
|------|---------------|--------------------|
| Node.js | `NODE_VERSION` | `NODE_SHA256_*`, from `https://nodejs.org/dist/v<VERSION>/SHASUMS256.txt` |
| `gh` | `GH_VERSION` | `GH_SHA256_*`, from `gh_<VERSION>_checksums.txt` on the [release page](https://github.com/cli/cli/releases) |
| `glab` | `GLAB_VERSION` | `GLAB_SHA256_*`, from `checksums.txt` on the [release page](https://gitlab.com/gitlab-org/cli/-/releases) |
| `agy` | `AGY_RELEASE` | `AGY_SHA512_*`, from `https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests/linux_amd64.json` (and `linux_arm64.json`) |
| `skill-scanner` | `SKILL_SCANNER_VERSION` | `SKILL_SCANNER_SHA256_*` and `SKILL_SCANNER_SDIST_SHA256`, from `https://pypi.org/pypi/cisco-ai-skill-scanner/<VERSION>/json` |
| `garak` | `GARAK_VERSION` | `GARAK_SHA256`, from `https://pypi.org/pypi/garak/<VERSION>/json` |
| Hermes Agent | `HERMES_VERSION`, `HERMES_COMMIT` | none (git commit hash; Python dependencies verified via `uv.lock`) |
| Python 3.14 (Hermes) | `PYTHON314_VERSION`, `PYTHON314_TAG` | `PYTHON314_SHA256_*`, from `astral-sh/python-build-standalone` release assets |
| Harness2 | `HARNESS2_COMMIT` | none (git commit hash) |

To add or update an npm agent by hand: edit `agents/package.json`, then run `npm install --package-lock-only --ignore-scripts` in `agents/`. Install scripts are only allowed for packages listed under `allowScripts`.

## Building locally

```bash
./build.sh   # auto-detects Podman or Docker and builds harness-container:local
```

Installed aliases automatically prefer `harness-container:local` whenever it exists in your selected runtime. To switch back to the published Docker Hub image, remove the local tag (`podman rmi harness-container:local` or `docker rmi harness-container:local`) or set `HARNESS_IMAGE=docker.io/cyspiegel/harness-container:latest`.

To scan a local build with the same Trivy version CI uses:

```bash
podman save -o /tmp/harness-container.tar harness-container:local
podman run --rm -v /tmp/harness-container.tar:/scan/image.tar:ro,z \
  -v "$PWD/.trivyignore.yaml:/scan/.trivyignore.yaml:ro,z" \
  "docker.io/$(sed -n 's/^FROM //p' .github/trivy/Dockerfile)" \
  image --input /scan/image.tar --ignorefile /scan/.trivyignore.yaml \
  --scanners vuln,secret --severity HIGH,CRITICAL --ignore-unfixed
```

## License

Apache License 2.0. See [LICENSE](https://github.com/CySpiegel/Harness-Container/blob/main/LICENSE).
