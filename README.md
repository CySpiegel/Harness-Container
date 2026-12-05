# Harness Container

A container image with several AI coding agents ready to run against your local projects:

| Command    | Agent |
|------------|-------|
| `claude`   | [Claude Code](https://www.npmjs.com/package/@anthropic-ai/claude-code) |
| `codex`    | [OpenAI Codex CLI](https://www.npmjs.com/package/@openai/codex) |
| `opencode` | [opencode](https://www.npmjs.com/package/@opencode/cli) |
| `pi`       | [pi coding agent](https://www.npmjs.com/package/@earendil-works/pi-coding-agent) |
| `harness2` | [Google Research Harness2](https://github.com/google-research/harness2) |
| `agy`      | Google Antigravity CLI |

The image also includes:
- **Version control and forges:** `git`, `gh` (GitHub CLI), `glab` (GitLab CLI), `openssh-client`
- **Search and files:** `ripgrep`, `fd`, `jq`, `tree`, `file`, `less`
- **Build:** `build-essential` (gcc, g++, make), Node.js with `pnpm`/`yarn` via corepack, Python 3 with `uv`
- **Process handling:** `tini`

Image: [`docker.io/cyspiegel/harness-container`](https://hub.docker.com/r/cyspiegel/harness-container)
Source: [github.com/CySpiegel/Harness-Container](https://github.com/CySpiegel/Harness-Container)

## Quick start

Requires [Podman](https://podman.io/) (rootless) and bash.

```bash
git clone https://github.com/CySpiegel/Harness-Container.git
cd Harness-Container
./install-container-aliases.sh
source ~/.bashrc
```

The installer adds shell functions to `~/.bashrc`. The first time you run one, Podman downloads the image from Docker Hub.

## Usage

Run an agent in the current directory:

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
| `~/.harness/<agent>/home` | `/home/node` | Read-write: that agent's own settings and logins |
| `~/.gitconfig` (if it exists) | `/home/node/.gitconfig` | Read-only: so commits use your name and email |

Nothing else from your home directory is visible. Each agent gets its own home under `~/.harness/`, separate from the `~/.claude`, `~/.codex`, etc. used by agents you run directly on the host, so the agents can't change each other's settings or yours. Logins persist between runs.

Files the agent creates are owned by your user on the host (the container runs with `--userns=keep-id`).

The aliases refuse to run with your home directory or `/` as the workspace.

### API keys

Each agent only receives the keys it uses, if they are set in your shell:

| Agent | Variables passed |
|-------|------------------|
| `claude` | `ANTHROPIC_API_KEY` |
| `codex` | `OPENAI_API_KEY` |
| `opencode`, `pi` | `ANTHROPIC_API_KEY`, `OPENAI_API_KEY`, `GEMINI_API_KEY` |
| `harness2`, `agy` | `GEMINI_API_KEY`, `GOOGLE_CLOUD_PROJECT`, `GOOGLE_CLOUD_LOCATION` |

### Options

Set these in your shell (or before a single command, e.g. `HARNESS_SSH=1 claude`):

| Variable | Default | Effect |
|----------|---------|--------|
| `HARNESS_SSH=1` | off | Forward your SSH agent so `git` over SSH works. The agent can then use every key loaded in your agent. |
| `HARNESS_GIT_TOKENS=1` | off | Pass `GH_TOKEN`, `GITHUB_TOKEN`, `GITLAB_TOKEN`, `GITLAB_HOST` for `gh` / `glab`. Use tokens scoped to the repos you need. |
| `HARNESS_ENV` | empty | Extra variable names to pass, space-separated, e.g. `HARNESS_ENV="DEEPSEEK_API_KEY"` |
| `HARNESS_MEMORY` | `8g` | Memory limit; `0` for none |
| `HARNESS_CPUS` | none | CPU limit, e.g. `4` |
| `HARNESS_PIDS` | `4096` | Process limit |
| `HARNESS_MASK` | common secret files | Name patterns of files and folders to hide from the agent (see below); `none` hides nothing |
| `HARNESS_MASK_EXTRA` | empty | Extra patterns to hide on top of the defaults, e.g. `"secrets.yaml *.sqlite"` |
| `HARNESS_HOST_ACCESS=1` | off | Let the container reach services running on this machine. Other machines on your network are reachable either way. |
| `HARNESS_IMAGE` | published image | Image to run |

### Hidden secret files

Before each run, files in the project matching these names are replaced with an empty, read-only file inside the container (folders with an empty folder). Your real files are untouched:

`.env`, `.env.*`, `*.pem`, `*.key`, `*.p12`, `*.pfx`, `*.jks`, `*.keystore`, `id_rsa`, `id_dsa`, `id_ecdsa`, `id_ed25519`, `.npmrc`, `.pypirc`, `.netrc`, `.git-credentials`, `.pgpass`, `credentials.json`, `service-account*.json`, `*.tfvars`, `*.tfstate`, `*.tfstate.backup`, and the folders `.aws`, `.ssh`, `.gnupg`, `.docker`, `.kube`.

Files ending in `.example`, `.sample`, `.template`, `.tmpl` or `.dist` are left visible, and `node_modules`, `.git`, `.venv` and `venv` are not searched. The search goes 6 folders deep (`HARNESS_MASK_DEPTH` to change).

If a project needs one of these files to run (for example `.env` for a dev server), set your own list: `HARNESS_MASK="*.pem .aws" claude`, or `HARNESS_MASK=none` to hide nothing.

Limits: secrets committed to git history are still readable through `.git`, and files created during the run aren't hidden.

### Moving existing logins into the container

Container agents don't use your host `~/.claude`, `~/.codex`, etc. Either log in again inside the container, or copy your existing config once (a copy, so the container can't modify the original):

```bash
mkdir -p ~/.harness/claude/home && cp -a ~/.claude ~/.claude.json ~/.harness/claude/home/
mkdir -p ~/.harness/codex/home  && cp -a ~/.codex ~/.harness/codex/home/
mkdir -p ~/.harness/agy/home    && cp -a ~/.gemini ~/.harness/agy/home/   # then: agy plugin import gemini
```

## Using a LiteLLM gateway (local or self-hosted models)

Instead of each vendor's cloud, the agents can use a [LiteLLM](https://docs.litellm.ai/) proxy, which can front local model servers (Ollama, vLLM, llama.cpp, LM Studio) and cloud providers behind one address.

```bash
export HARNESS_LLM_URL=http://192.168.1.50:4000   # your LiteLLM address
export HARNESS_LLM_MODEL=qwen3-coder               # a model_name from your LiteLLM config
export HARNESS_LLM_KEY=sk-...                      # LiteLLM master or virtual key, if required
claude
```

Optional: `HARNESS_LLM_SMALL_MODEL` sets a faster model for background tasks (Claude Code uses it for things like titles and summaries).

When `HARNESS_LLM_URL` is set, no vendor API keys are passed to the container, and each agent is configured automatically:

| Agent | Connects to | How it's configured |
|-------|-------------|---------------------|
| `claude` | `/v1/messages` (Anthropic format) | `ANTHROPIC_BASE_URL`, `ANTHROPIC_AUTH_TOKEN` and model variables |
| `codex` | `/v1/responses` (OpenAI Responses) | `-c` overrides for a `litellm` provider |
| `opencode` | `/v1/chat/completions` | `OPENCODE_CONFIG_CONTENT` with a `litellm` provider |
| `pi` | `/v1/chat/completions` | a `litellm` provider added to `~/.pi/agent/models.json` (other providers are kept) |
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

## Security model

The container is meant to let agents work on a project without access to the rest of your machine.

**What it protects:**
- Rootless Podman, a non-root user inside the container, no `sudo`, all Linux capabilities dropped and `no-new-privileges` set.
- Only the project directory, the agent's own home under `~/.harness/` and a read-only `~/.gitconfig` are mounted.
- Each agent gets only its own API keys. SSH keys and GitHub/GitLab tokens are not shared unless you opt in.
- Common secret files in the project (`.env`, private keys, cloud credentials) are hidden from the agent.
- Agent logins under `~/.harness` are only readable by your user.
- Memory and process limits stop a runaway agent from overloading the host.
- Services running on this machine can't be reached from the container unless you set `HARNESS_HOST_ACCESS=1`.

**What it does not protect against:**
- **Files in the project that run on your host later.** The agent can edit anything in the project, including `.git/hooks`, `.git/config` (`core.hooksPath`, `core.fsmonitor`), `.envrc`, `.vscode/tasks.json`, `Makefile` and package scripts. Any of these can run code when you use the project outside the container. The aliases warn you if `.git/hooks` or `.git/config` changed during a run; review other changes before running them on the host.
- **Network access.** The agent can reach the internet and other machines on your network, so it can send anything in the project or its API keys anywhere. Blocking this machine's services is best-effort: services listening on a second network interface or a VPN address of this machine may still be reachable.
- **Whatever you opt into.** With `HARNESS_SSH=1` or `HARNESS_GIT_TOKENS=1` the agent can act as you on every server or repo those credentials reach.
- **The agents themselves.** You're trusting each agent's vendor and their dependencies.

**Supply chain:** every input to the image is pinned to an exact version and verified: base images by digest, npm agents by `agents/package-lock.json` integrity hashes, `glab` and `agy` by SHA-256/SHA-512 checksums, Harness2 by git commit, GitHub Actions by commit SHA. Updates arrive as Dependabot pull requests that build and scan before you merge. Every build is scanned with [Grype](https://github.com/anchore/grype) and [Trivy](https://github.com/aquasecurity/trivy) before anything is published. Both scanners fail the build on high or critical vulnerabilities that have a fix available, and Trivy also fails it on any secret found in the image. Known findings that can't be fixed yet are listed once, in `.trivyignore.yaml`, each with a reason, the file it applies to and an expiry date, after which the build fails again until someone reviews it. Trivy reads the file directly; the workflow converts it into Grype's ignore rules (`.github/scripts/grype-ignore.py`). The file is written as JSON (which Trivy accepts as YAML) so it can be converted without extra tools; dates must be full timestamps like `2027-02-05T00:00:00Z`. Trivy runs from its official image pinned by digest (`.github/trivy/Dockerfile`), against a saved copy of the image, with no access to Docker or credentials. Each published image carries provenance and an SBOM (`docker buildx imagetools inspect cyspiegel/harness-container:latest --format '{{ json .SBOM }}'`).

## Updating

New agent versions are released when you merge a Dependabot pull request; the image is also rebuilt weekly to pick up Debian security updates. To get the newest image:

```bash
harness-update
```

To pick up changes to the aliases themselves, pull this repo and run `./install-container-aliases.sh` again. It replaces the previous install instead of adding a duplicate.

## Image tags

| Tag | Contents |
|-----|----------|
| `latest` | Newest build: every push to `main`, every release, and the weekly rebuild |
| `X.Y.Z`, `X.Y`, `X` | Tagged releases (e.g. `1.2.3`, `1.2`, `1`) |

## Updating pinned versions

Dependabot (`.github/dependabot.yml`) opens weekly pull requests for:
- the Node agents in `agents/package.json` (with `package-lock.json`)
- the base images in the `Containerfile` `FROM` lines
- the GitHub Actions in the workflow
- the Trivy scanner image in `.github/trivy/Dockerfile`

The rest are `ARG`s at the top of the `Containerfile`, updated by hand:

| Tool | Version `ARG` | Checksum to update |
|------|---------------|--------------------|
| `gh` | `GH_VERSION` | none (Debian package signed by GitHub) |
| `glab` | `GLAB_VERSION` | `GLAB_SHA256_*`, from `checksums.txt` on the [release page](https://gitlab.com/gitlab-org/cli/-/releases) |
| `agy` | `AGY_RELEASE` | `AGY_SHA512_*`, from `https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests/linux_amd64.json` (and `linux_arm64.json`) |
| Harness2 | `HARNESS2_COMMIT` | none (git commit hash) |

To add or update an npm agent by hand: edit `agents/package.json`, then run `npm install --package-lock-only --ignore-scripts` in `agents/`. Install scripts are only allowed for packages listed under `allowScripts`.

## Building locally

```bash
./build.sh                              # builds localhost/ai-agents
export HARNESS_IMAGE=localhost/ai-agents  # make the aliases use it
```

Unset `HARNESS_IMAGE` to go back to the published image.

To scan a local build with the same Trivy version CI uses:

```bash
podman save -o /tmp/ai-agents.tar localhost/ai-agents
podman run --rm -v /tmp/ai-agents.tar:/scan/image.tar:ro,z \
  "$(sed -n 's/^FROM //p' .github/trivy/Dockerfile)" \
  image --input /scan/image.tar --scanners vuln,secret --severity HIGH,CRITICAL --ignore-unfixed
# add -v "$PWD/.trivyignore.yaml:/scan/.trivyignore.yaml:ro,z" and --ignorefile /scan/.trivyignore.yaml to match CI
```

## License

Apache License 2.0. See [LICENSE](https://github.com/CySpiegel/Harness-Container/blob/main/LICENSE).
