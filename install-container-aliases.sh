#!/usr/bin/env bash
# Installs shell functions that run AI coding agents inside the harness container.
# Supports Podman and Docker, bash and zsh, custom command prefixes, agent
# selection, login migration, and optional default settings.
# Re-running this script replaces the previously installed block in the target rc file.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ALL_AGENTS=(claude codex opencode pi harness2 agy)

USE_DEFAULTS=0
CLI_RUNTIME="${HARNESS_RUNTIME:-}"
CLI_RC=""
CLI_PREFIX=""
CLI_PREFIX_SET=0
CLI_AGENTS=""
CLI_IMAGE_ACTION=""

usage() {
  cat <<'USAGE'
Usage: ./install-container-aliases.sh [options]

Interactive by default; press Enter at any prompt to accept its default.

Options:
  -y, --defaults          Non-interactive install with default settings
      --podman            Use Podman as the container backend
      --docker            Use Docker as the container backend
      --rc <path>         Shell config file to update (default: ~/.bashrc or ~/.zshrc)
      --prefix <prefix>   Prefix for agent commands (e.g. "container_" -> container_claude,
                          or "container" -> containerclaude)
      --agents <list>     Comma- or space-separated subset of:
                          claude codex opencode pi harness2 agy (default: all)
      --build             Build harness-container:local during install
      --pull              Pull docker.io/cyspiegel/harness-container:latest during install
  -h, --help              Show this help
USAGE
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    -y|--defaults) USE_DEFAULTS=1; shift ;;
    --podman) CLI_RUNTIME="podman"; shift ;;
    --docker) CLI_RUNTIME="docker"; shift ;;
    --rc)
      [ "$#" -ge 2 ] || { echo "Error: --rc requires a path." >&2; exit 1; }
      CLI_RC="$2"; shift 2 ;;
    --prefix)
      [ "$#" -ge 2 ] || { echo "Error: --prefix requires a value." >&2; exit 1; }
      CLI_PREFIX="$2"; CLI_PREFIX_SET=1; shift 2 ;;
    --agents)
      [ "$#" -ge 2 ] || { echo "Error: --agents requires a list." >&2; exit 1; }
      CLI_AGENTS="$2"; shift 2 ;;
    --build) CLI_IMAGE_ACTION="build"; shift ;;
    --pull)  CLI_IMAGE_ACTION="pull"; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage >&2; exit 1 ;;
  esac
done

INTERACTIVE=1
if [ "$USE_DEFAULTS" -eq 1 ] || [ ! -t 0 ]; then
  INTERACTIVE=0
fi

expand_home() {
  case "$1" in
    "~") printf '%s' "$HOME" ;;
    "~/"*) printf '%s/%s' "$HOME" "${1#\~/}" ;;
    *) printf '%s' "$1" ;;
  esac
}

valid_prefix() {
  case "$1" in
    "") return 0 ;;
    [!A-Za-z_]*|*[!A-Za-z0-9_-]*) return 1 ;;
    *) return 0 ;;
  esac
}

valid_agent() {
  local a
  for a in "${ALL_AGENTS[@]}"; do
    [ "$a" = "$1" ] && return 0
  done
  return 1
}

parse_agents() {
  local raw="${1//,/ }" tok
  SELECTED_AGENTS=()
  if [ -z "$raw" ] || [ "$raw" = "all" ]; then
    SELECTED_AGENTS=("${ALL_AGENTS[@]}")
    return 0
  fi
  for tok in $raw; do
    if ! valid_agent "$tok"; then
      echo "Unknown agent '$tok'. Valid choices: ${ALL_AGENTS[*]}" >&2
      return 1
    fi
    local existing dup=0
    for existing in "${SELECTED_AGENTS[@]:-}"; do
      [ "$existing" = "$tok" ] && dup=1
    done
    [ "$dup" -eq 0 ] && SELECTED_AGENTS+=("$tok")
  done
  [ "${#SELECTED_AGENTS[@]}" -gt 0 ]
}

# 1. Container runtime detection / selection
has_podman=0; command -v podman >/dev/null 2>&1 && has_podman=1
has_docker=0; command -v docker >/dev/null 2>&1 && has_docker=1

RUNTIME="$CLI_RUNTIME"
if [ -n "$RUNTIME" ]; then
  if [ "$RUNTIME" != "podman" ] && [ "$RUNTIME" != "docker" ]; then
    echo "Error: runtime must be 'podman' or 'docker' (got '$RUNTIME')." >&2
    exit 1
  fi
  if ! command -v "$RUNTIME" >/dev/null 2>&1; then
    echo "Error: requested runtime '$RUNTIME' is not installed." >&2
    exit 1
  fi
else
  if [ "$has_podman" -eq 0 ] && [ "$has_docker" -eq 0 ]; then
    echo "Error: neither Podman nor Docker was found in PATH. Install one first." >&2
    exit 1
  elif [ "$has_podman" -eq 1 ] && [ "$has_docker" -eq 0 ]; then
    RUNTIME="podman"
    echo "Detected container runtime: podman"
  elif [ "$has_podman" -eq 0 ] && [ "$has_docker" -eq 1 ]; then
    RUNTIME="docker"
    echo "Detected container runtime: docker"
  else
    if [ "$INTERACTIVE" -eq 1 ]; then
      echo "Both Podman and Docker are installed."
      printf "Which backend should the aliases use? [1] podman (default)  [2] docker: "
      read -r rt_choice
      case "$rt_choice" in
        2|docker|Docker) RUNTIME="docker" ;;
        *) RUNTIME="podman" ;;
      esac
    else
      RUNTIME="podman"
    fi
  fi
fi

# 2. Target shell rc file
case "${SHELL:-}" in
  */zsh) DEFAULT_RC="$HOME/.zshrc" ;;
  *)     DEFAULT_RC="$HOME/.bashrc" ;;
esac

if [ -n "$CLI_RC" ]; then
  TARGET_RC="$(expand_home "$CLI_RC")"
elif [ "$INTERACTIVE" -eq 1 ]; then
  printf "\nShell config file to update [%s]: " "$DEFAULT_RC"
  read -r rc_ans
  if [ -n "$rc_ans" ]; then
    TARGET_RC="$(expand_home "$rc_ans")"
  else
    TARGET_RC="$DEFAULT_RC"
  fi
else
  TARGET_RC="$DEFAULT_RC"
fi

# 3. Image source (Docker Hub vs pull now vs local build)
IMAGE_ACTION="$CLI_IMAGE_ACTION"
if [ -z "$IMAGE_ACTION" ] && [ "$INTERACTIVE" -eq 1 ]; then
  local_note=""
  if "$RUNTIME" image inspect harness-container:local >/dev/null 2>&1; then
    local_note=" (harness-container:local is already built and will be used)"
  fi
  echo
  echo "Container image setup${local_note}:"
  echo "  [1] Use Docker Hub on demand, or local build if present (default)"
  echo "  [2] Pull docker.io/cyspiegel/harness-container:latest now"
  echo "  [3] Build harness-container:local from Containerfile now"
  printf "Choice [1]: "
  read -r img_choice
  case "$img_choice" in
    2) IMAGE_ACTION="pull" ;;
    3) IMAGE_ACTION="build" ;;
    *) IMAGE_ACTION="lazy" ;;
  esac
fi

case "$IMAGE_ACTION" in
  pull)
    echo "Pulling docker.io/cyspiegel/harness-container:latest with $RUNTIME..."
    "$RUNTIME" pull docker.io/cyspiegel/harness-container:latest
    ;;
  build)
    "$SCRIPT_DIR/build.sh" "--$RUNTIME"
    ;;
esac

# 4. Which agent aliases to install
SELECTED_AGENTS=()
if [ -n "$CLI_AGENTS" ]; then
  parse_agents "$CLI_AGENTS"
elif [ "$INTERACTIVE" -eq 1 ]; then
  while true; do
    echo
    echo "Available agents: ${ALL_AGENTS[*]}"
    printf "Install aliases for [all, or list specific agents]: "
    read -r agents_ans
    if parse_agents "$agents_ans"; then
      break
    fi
  done
else
  SELECTED_AGENTS=("${ALL_AGENTS[@]}")
fi

# 5. Optional command prefix (coexist with native installs)
PREFIX=""
if [ "$CLI_PREFIX_SET" -eq 1 ]; then
  if ! valid_prefix "$CLI_PREFIX"; then
    echo "Error: invalid prefix '$CLI_PREFIX' (use letters, digits, '_' or '-', starting with a letter or '_')." >&2
    exit 1
  fi
  PREFIX="$CLI_PREFIX"
elif [ "$INTERACTIVE" -eq 1 ]; then
  echo
  printf "Add a prefix to commands so native host installs stay untouched? [y/N]: "
  read -r want_prefix
  case "$want_prefix" in
    y|Y|yes|YES)
      while true; do
        printf "Enter prefix (e.g. 'container_' -> %s, or 'container' -> %s): " \
          "container_${SELECTED_AGENTS[0]}" "container${SELECTED_AGENTS[0]}"
        read -r pfx_ans
        if [ -z "$pfx_ans" ]; then
          PREFIX=""
          break
        elif valid_prefix "$pfx_ans"; then
          PREFIX="$pfx_ans"
          break
        else
          echo "Invalid prefix. Use letters, digits, '_' or '-', starting with a letter or '_'."
        fi
      done
      ;;
  esac
fi

mkdir -p "$HOME/.harness" && chmod 700 "$HOME/.harness"

# 6. Copy existing host logins into isolated ~/.harness/<agent>/home
agent_selected() {
  local a
  for a in "${SELECTED_AGENTS[@]}"; do
    [ "$a" = "$1" ] && return 0
  done
  return 1
}

MIGRATABLE=()
if agent_selected claude && { [ -d "$HOME/.claude" ] || [ -f "$HOME/.claude.json" ]; } && \
   [ ! -d "$HOME/.harness/claude/home/.claude" ] && [ ! -f "$HOME/.harness/claude/home/.claude.json" ]; then
  MIGRATABLE+=("claude (~/.claude, ~/.claude.json)")
fi
if agent_selected codex && [ -d "$HOME/.codex" ] && [ ! -d "$HOME/.harness/codex/home/.codex" ]; then
  MIGRATABLE+=("codex (~/.codex)")
fi
if agent_selected pi && [ -d "$HOME/.pi" ] && [ ! -d "$HOME/.harness/pi/home/.pi" ]; then
  MIGRATABLE+=("pi (~/.pi)")
fi
if agent_selected agy && [ -d "$HOME/.gemini" ] && [ ! -d "$HOME/.harness/agy/home/.gemini" ]; then
  MIGRATABLE+=("agy (~/.gemini)")
fi

if [ "${#MIGRATABLE[@]}" -gt 0 ] && [ "$INTERACTIVE" -eq 1 ]; then
  echo
  echo "Found existing host agent configs not yet in ~/.harness/:"
  for item in "${MIGRATABLE[@]}"; do
    echo "  - $item"
  done
  printf "Copy these into isolated ~/.harness/<agent>/home directories (originals stay untouched)? [y/N]: "
  read -r copy_ans
  case "$copy_ans" in
    y|Y|yes|YES)
      if agent_selected claude && [ ! -d "$HOME/.harness/claude/home/.claude" ] && [ ! -f "$HOME/.harness/claude/home/.claude.json" ]; then
        mkdir -p "$HOME/.harness/claude/home"
        [ -d "$HOME/.claude" ] && cp -a "$HOME/.claude" "$HOME/.harness/claude/home/"
        [ -f "$HOME/.claude.json" ] && cp -a "$HOME/.claude.json" "$HOME/.harness/claude/home/"
        echo "  Copied Claude config -> ~/.harness/claude/home/"
      fi
      if agent_selected codex && [ -d "$HOME/.codex" ] && [ ! -d "$HOME/.harness/codex/home/.codex" ]; then
        mkdir -p "$HOME/.harness/codex/home"
        cp -a "$HOME/.codex" "$HOME/.harness/codex/home/"
        echo "  Copied Codex config -> ~/.harness/codex/home/"
      fi
      if agent_selected pi && [ -d "$HOME/.pi" ] && [ ! -d "$HOME/.harness/pi/home/.pi" ]; then
        mkdir -p "$HOME/.harness/pi/home"
        cp -a "$HOME/.pi" "$HOME/.harness/pi/home/"
        echo "  Copied pi config -> ~/.harness/pi/home/"
      fi
      if agent_selected agy && [ -d "$HOME/.gemini" ] && [ ! -d "$HOME/.harness/agy/home/.gemini" ]; then
        mkdir -p "$HOME/.harness/agy/home"
        cp -a "$HOME/.gemini" "$HOME/.harness/agy/home/"
        echo "  Copied Gemini config -> ~/.harness/agy/home/ (run '${PREFIX}agy plugin import gemini' once)"
      fi
      chmod 700 "$HOME/.harness"
      ;;
  esac
fi

# 7. Optional default runtime settings
DEF_MEMORY="8g"
DEF_CPUS=""
DEF_SSH="0"
DEF_GIT_TOKENS="0"
DEF_LLM_URL=""
DEF_LLM_MODEL=""
DEF_LLM_SMALL=""

if [ "$INTERACTIVE" -eq 1 ]; then
  echo
  printf "Customize default resource limits, SSH/Git forwarding, or LiteLLM gateway? [y/N]: "
  read -r cust_ans
  case "$cust_ans" in
    y|Y|yes|YES)
      printf "  Default memory limit [%s, or 0 for none]: " "$DEF_MEMORY"
      read -r ans
      [ -n "$ans" ] && DEF_MEMORY="$ans"

      printf "  Default CPU limit [none, e.g. 4]: "
      read -r ans
      [ -n "$ans" ] && DEF_CPUS="$ans"

      printf "  Forward SSH agent by default (gives container agents use of loaded SSH keys)? [y/N]: "
      read -r ans
      case "$ans" in y|Y|yes|YES) DEF_SSH="1" ;; esac

      printf "  Forward GitHub/GitLab tokens (GH_TOKEN, GITHUB_TOKEN, GITLAB_TOKEN) by default? [y/N]: "
      read -r ans
      case "$ans" in y|Y|yes|YES) DEF_GIT_TOKENS="1" ;; esac

      printf "  Default LiteLLM/gateway URL [leave blank for vendor clouds]: "
      read -r ans
      if [ -n "$ans" ]; then
        DEF_LLM_URL="$ans"
        while [ -z "$DEF_LLM_MODEL" ]; do
          printf "  Default gateway model name (required with gateway URL): "
          read -r DEF_LLM_MODEL
        done
        printf "  Default small/fast gateway model [same as %s]: " "$DEF_LLM_MODEL"
        read -r DEF_LLM_SMALL
        echo "  (Note: export HARNESS_LLM_KEY in your shell environment if your gateway requires a key.)"
      fi
      ;;
  esac
fi

# Write block to target shell rc file
START_MARK="# >>> harness-container aliases >>>"
END_MARK="# <<< harness-container aliases <<<"

mkdir -p "$(dirname "$TARGET_RC")"
touch "$TARGET_RC"

# Remove any previously installed block (marked or legacy unmarked) portably
# across Linux and macOS (without relying on GNU vs BSD sed -i flags).
TMP_RC="$(mktemp "${TARGET_RC}.XXXXXX")"
awk -v s="$START_MARK" -v e="$END_MARK" '
  $0 == s { skip = 1; next }
  $0 == e && skip { skip = 0; next }
  /^# Shared Podman runner for AI coding agents$/ { leg = 1; next }
  leg && /^agy\(\)[[:space:]]*\{ _run_ai_agent agy "\$@"; \}$/ { leg = 0; next }
  !skip && !leg { print }
' "$TARGET_RC" > "$TMP_RC"

{
  echo "$START_MARK"
  cat <<'HEADER'
# Runs AI coding agents in an isolated Podman or Docker container.
# Re-run install-container-aliases.sh to change backend, prefix, or defaults.
#
# Per-run environment overrides (all optional):
#   HARNESS_IMAGE            image to run (default: harness-container:local if built,
#                            otherwise docker.io/cyspiegel/harness-container:latest)
#   HARNESS_SSH=1            forward your SSH agent (0 to disable)
#   HARNESS_GIT_TOKENS=1     pass GH_TOKEN, GITHUB_TOKEN, GITLAB_TOKEN, GITLAB_HOST
#   HARNESS_ENV              extra variable names to pass through, space-separated
#   HARNESS_MEMORY           memory limit (e.g. 8g; 0 = no limit)
#   HARNESS_CPUS             CPU limit (e.g. 4)
#   HARNESS_PIDS             process limit (default 4096)
#   HARNESS_HOST_ACCESS=1    let the container reach services on this machine
#   HARNESS_MASK             secret file/dir patterns to hide ("none" hides nothing)
#   HARNESS_MASK_EXTRA       extra patterns to hide on top of HARNESS_MASK
#   HARNESS_LLM_URL          LiteLLM / compatible gateway URL ("" disables a saved default)
#   HARNESS_LLM_MODEL        model name from the gateway
#   HARNESS_LLM_SMALL_MODEL  fast/background model name
#   HARNESS_LLM_KEY          gateway key
HEADER

  printf '_HARNESS_RUNTIME=%q\n' "$RUNTIME"
  printf '_HARNESS_DEFAULT_MEMORY=%q\n' "$DEF_MEMORY"
  printf '_HARNESS_DEFAULT_CPUS=%q\n' "$DEF_CPUS"
  printf '_HARNESS_DEFAULT_SSH=%q\n' "$DEF_SSH"
  printf '_HARNESS_DEFAULT_GIT_TOKENS=%q\n' "$DEF_GIT_TOKENS"
  printf '_HARNESS_DEFAULT_LLM_URL=%q\n' "$DEF_LLM_URL"
  printf '_HARNESS_DEFAULT_LLM_MODEL=%q\n' "$DEF_LLM_MODEL"
  printf '_HARNESS_DEFAULT_LLM_SMALL_MODEL=%q\n' "$DEF_LLM_SMALL"

  cat <<'CORE'
_HARNESS_MASK_DEFAULT=".env .env.* *.pem *.key *.p12 *.pfx *.jks *.keystore \
id_rsa id_dsa id_ecdsa id_ed25519 .npmrc .pypirc .netrc .git-credentials .pgpass \
credentials.json service-account*.json *.tfvars *.tfstate *.tfstate.backup \
.aws .ssh .gnupg .docker .kube"

_harness_getvar() {
  case "$1" in
    ''|[!A-Za-z_]*|*[!A-Za-z0-9_]*) return 1 ;;
  esac
  if [ -n "${ZSH_VERSION:-}" ]; then
    eval "printf '%s' \"\${$1:-}\""
  else
    printf '%s' "${!1:-}"
  fi
}

_harness_resolve_image() {
  if [ -n "${HARNESS_IMAGE:-}" ]; then
    printf '%s' "$HARNESS_IMAGE"
  elif "$_HARNESS_RUNTIME" image inspect harness-container:local >/dev/null 2>&1; then
    printf '%s' "harness-container:local"
  elif "$_HARNESS_RUNTIME" image inspect localhost/ai-agents:latest >/dev/null 2>&1; then
    printf '%s' "localhost/ai-agents:latest"
  else
    printf '%s' "docker.io/cyspiegel/harness-container:latest"
  fi
}

_run_ai_agent() {
  [ -n "${ZSH_VERSION:-}" ] && emulate -L ksh
  local cmd="$1"
  shift

  local image
  image="$(_harness_resolve_image)"

  local target_dir
  target_dir="$(pwd -P)"
  if [ -n "${1:-}" ] && [ -d "$1" ]; then
    target_dir="$(cd "$1" && pwd -P)"
    shift
    set -- . "$@"
  fi

  if [ "$target_dir" = "$HOME" ] || [ "$target_dir" = "/" ]; then
    echo "harness: refusing to mount $target_dir as the workspace; cd into a project first." >&2
    return 1
  fi

  local args=() envs=()
  local llm_url="${HARNESS_LLM_URL-$_HARNESS_DEFAULT_LLM_URL}"
  local llm_model="${HARNESS_LLM_MODEL-$_HARNESS_DEFAULT_LLM_MODEL}"
  local llm_small="${HARNESS_LLM_SMALL_MODEL-$_HARNESS_DEFAULT_LLM_SMALL_MODEL}"
  local git_tokens="${HARNESS_GIT_TOKENS-$_HARNESS_DEFAULT_GIT_TOKENS}"
  local ssh_fwd="${HARNESS_SSH-$_HARNESS_DEFAULT_SSH}"
  local host_access="${HARNESS_HOST_ACCESS:-0}"
  local mem="${HARNESS_MEMORY-$_HARNESS_DEFAULT_MEMORY}"
  local cpus="${HARNESS_CPUS-$_HARNESS_DEFAULT_CPUS}"

  # API keys: only the ones this agent needs (values go via env, not argv, so ps stays clean)
  local keys=()
  if [ -n "$llm_url" ]; then
    envs+=("HARNESS_LLM_URL=$llm_url")
    args+=(-e HARNESS_LLM_URL)
    if [ -n "$llm_model" ]; then
      envs+=("HARNESS_LLM_MODEL=$llm_model")
      args+=(-e HARNESS_LLM_MODEL)
    fi
    if [ -n "$llm_small" ]; then
      envs+=("HARNESS_LLM_SMALL_MODEL=$llm_small")
      args+=(-e HARNESS_LLM_SMALL_MODEL)
    fi
    keys=(HARNESS_LLM_KEY)
  else
    case "$cmd" in
      claude)       keys=(ANTHROPIC_API_KEY) ;;
      codex)        keys=(OPENAI_API_KEY) ;;
      opencode|pi)  keys=(ANTHROPIC_API_KEY OPENAI_API_KEY GEMINI_API_KEY) ;;
      harness2|agy) keys=(GEMINI_API_KEY GOOGLE_CLOUD_PROJECT GOOGLE_CLOUD_LOCATION) ;;
    esac
  fi
  if [ "$git_tokens" = "1" ]; then
    keys+=(GH_TOKEN GITHUB_TOKEN GITLAB_TOKEN GITLAB_HOST)
  fi
  local name val
  for name in ${HARNESS_ENV:-}; do keys+=("$name"); done

  for name in "${keys[@]}"; do
    val="$(_harness_getvar "$name" || true)"
    if [ -n "$val" ]; then
      envs+=("$name=$val")
      args+=(-e "$name")
    fi
  done

  # Backend- and OS-specific user mapping and host-network isolation
  local host_os
  host_os="$(uname -s)"
  if [ "$_HARNESS_RUNTIME" = "podman" ]; then
    args+=(--userns=keep-id:uid=1000,gid=1000)
    if [ "$host_access" != "1" ]; then
      args+=(--network pasta:--map-guest-addr,none)
    fi
  else
    # On Linux, map host UID/GID directly so workspace files stay user-owned.
    # On macOS (Darwin), Docker VM VirtioFS translates ownership automatically,
    # and staying on container UID 1000 (node) keeps /etc/passwd lookups (ssh/git) valid.
    if [ "$host_os" != "Darwin" ]; then
      args+=(--user "$(id -u):$(id -g)" -e HOME=/home/node)
    fi
    if [ "$host_access" = "1" ]; then
      args+=(--add-host=host.containers.internal:host-gateway)
    fi
  fi

  # Per-agent home directory, isolated from the host's own agent configs
  local agent_home="$HOME/.harness/$cmd/home"
  mkdir -p "$agent_home"
  chmod 700 "$HOME/.harness"
  args+=(-v "$agent_home:/home/node:z")

  # Git identity (read-only)
  if [ -f "$HOME/.gitconfig" ]; then
    args+=(-v "$HOME/.gitconfig:/home/node/.gitconfig:ro,z")
  fi

  # SSH agent forwarding: opt-in only
  if [ "$ssh_fwd" = "1" ]; then
    if [ "$host_os" = "Darwin" ] && [ "$_HARNESS_RUNTIME" = "docker" ] && \
       [ "$(docker info --format '{{.OperatingSystem}}' 2>/dev/null || true)" = "Docker Desktop" ]; then
      args+=(-v /run/host-services/ssh-auth.sock:/run/host-services/ssh-auth.sock -e SSH_AUTH_SOCK=/run/host-services/ssh-auth.sock)
    elif [ -n "${SSH_AUTH_SOCK:-}" ] && [ -S "$SSH_AUTH_SOCK" ]; then
      args+=(-v "$SSH_AUTH_SOCK:/tmp/ssh-agent.sock" -e SSH_AUTH_SOCK=/tmp/ssh-agent.sock)
    else
      echo "harness: HARNESS_SSH=1 but no SSH agent is running; continuing without it." >&2
    fi
  fi

  # Hide secret files in the project from the agent
  _harness_mask_args "$target_dir"
  args+=("${_HARNESS_MASK_ARGS[@]}")

  # Resource limits
  if [ -n "$mem" ] && [ "$mem" != "0" ]; then args+=(--memory "$mem"); fi
  if [ -n "$cpus" ]; then args+=(--cpus "$cpus"); fi
  args+=(--pids-limit "${HARNESS_PIDS:-4096}")

  # Snapshot git hooks/config so changes made inside the container can be flagged
  local git_before=""
  if [ -d "$target_dir/.git" ]; then
    git_before="$(_harness_git_snapshot "$target_dir/.git")"
  fi

  local tty_flags=(-i)
  if [ -t 0 ] && [ -t 1 ]; then tty_flags=(-it); fi

  env "${envs[@]}" "$_HARNESS_RUNTIME" run "${tty_flags[@]}" --rm \
    --cap-drop=ALL \
    --security-opt=no-new-privileges \
    -v "$target_dir:/workspace:z" \
    "${args[@]}" \
    "$image" "$cmd" "$@"
  local status=$?

  if [ -n "$git_before" ]; then
    local git_after
    git_after="$(_harness_git_snapshot "$target_dir/.git")"
    if [ "$git_before" != "$git_after" ]; then
      echo >&2
      echo "harness: WARNING: the agent changed $target_dir/.git/hooks or .git/config." >&2
      echo "harness: These can run code on your host the next time you use git there." >&2
      echo "harness: Review them before running git outside the container:" >&2
      diff <(echo "$git_before") <(echo "$git_after") | grep '^[<>]' >&2 || true
    fi
  fi

  return $status
}

# Builds mount arguments in _HARNESS_MASK_ARGS that cover matching files with an
# empty read-only file and matching directories with an empty tmpfs.
_harness_mask_args() {
  [ -n "${ZSH_VERSION:-}" ] && emulate -L ksh
  local target_dir="$1"
  _HARNESS_MASK_ARGS=()
  local patterns="${HARNESS_MASK-$_HARNESS_MASK_DEFAULT}"
  [ "$patterns" = "none" ] && patterns=""
  patterns="$patterns ${HARNESS_MASK_EXTRA:-}"

  if [ -z "${ZSH_VERSION:-}" ]; then local -; fi
  set -f  # patterns must reach find unexpanded
  local match=() p
  for p in $patterns; do
    [ ${#match[@]} -gt 0 ] && match+=(-o)
    match+=(-name "$p")
  done
  [ ${#match[@]} -eq 0 ] && return 0

  local path rel hidden=() skipped=()
  while IFS= read -r -d '' path; do
    rel="${path#"$target_dir"/}"
    case "$rel" in
      *:*|*,*) skipped+=("$rel"); continue ;;
    esac
    if [ -d "$path" ]; then
      _HARNESS_MASK_ARGS+=(--mount "type=tmpfs,destination=/workspace/$rel,tmpfs-size=1m")
    else
      _HARNESS_MASK_ARGS+=(-v "/dev/null:/workspace/$rel:ro")
    fi
    hidden+=("$rel")
  done < <(find "$target_dir" -maxdepth "${HARNESS_MASK_DEPTH:-6}" \
      \( -name node_modules -o -name .git -o -name .venv -o -name venv \) -prune -o \
      \( -type f -o -type d \) \( "${match[@]}" \) \
      ! -name '*.example' ! -name '*.sample' ! -name '*.template' ! -name '*.tmpl' ! -name '*.dist' \
      -print0 -prune 2>/dev/null)

  if [ ${#hidden[@]} -gt 0 ]; then
    local shown="${hidden[*]:0:5}"
    [ ${#hidden[@]} -gt 5 ] && shown="$shown ..."
    echo "harness: hiding ${#hidden[@]} secret file(s) from the agent: $shown" >&2
    echo "harness: (set HARNESS_MASK=none to disable, or HARNESS_MASK=\"...\" to choose patterns)" >&2
  fi
  if [ ${#skipped[@]} -gt 0 ]; then
    echo "harness: WARNING: could not hide (name contains ':' or ','): ${skipped[*]}" >&2
  fi
}

_harness_git_snapshot() {
  (
    cd "$1" || exit 0
    local hasher="sha256sum"
    command -v sha256sum >/dev/null 2>&1 || hasher="shasum -a 256"
    find hooks config -type f 2>/dev/null | LC_ALL=C sort | while IFS= read -r f; do
      printf '%s  %s\n' "$($hasher < "$f" | cut -d' ' -f1)" "$f"
    done
  )
}

# Pull the newest published image from Docker Hub
harness-update() {
  "$_HARNESS_RUNTIME" pull "${HARNESS_IMAGE:-docker.io/cyspiegel/harness-container:latest}"
  if [ -z "${HARNESS_IMAGE:-}" ] && "$_HARNESS_RUNTIME" image inspect harness-container:local >/dev/null 2>&1; then
    echo "harness: note: local build 'harness-container:local' is present and takes precedence until removed ('$_HARNESS_RUNTIME rmi harness-container:local')." >&2
  fi
}
CORE

  for agent in "${SELECTED_AGENTS[@]}"; do
    printf '%s%s() { _run_ai_agent %s "$@"; }\n' "$PREFIX" "$agent" "$agent"
  done
  echo "$END_MARK"
} >> "$TMP_RC"
mv "$TMP_RC" "$TARGET_RC"

INSTALLED_CMDS=()
for agent in "${SELECTED_AGENTS[@]}"; do
  INSTALLED_CMDS+=("${PREFIX}${agent}")
done

echo
echo "Installed harness-container functions (${RUNTIME} backend) into ${TARGET_RC}:"
echo "  Commands: ${INSTALLED_CMDS[*]} (plus harness-update)"
echo "Run 'source ${TARGET_RC}' or open a new terminal to use them."
