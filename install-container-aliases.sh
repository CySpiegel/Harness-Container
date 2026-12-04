#!/usr/bin/env bash
# Installs shell functions that run AI coding agents inside the harness container.
# Re-running this script replaces the previously installed block in ~/.bashrc.
set -euo pipefail

BASHRC="$HOME/.bashrc"
START_MARK="# >>> harness-container aliases >>>"
END_MARK="# <<< harness-container aliases <<<"

touch "$BASHRC"
mkdir -p "$HOME/.harness" && chmod 700 "$HOME/.harness"

# Remove a block installed by this script (marked version)
sed -i "/^${START_MARK}\$/,/^${END_MARK}\$/d" "$BASHRC"
# Remove a block installed by older versions of this script (unmarked)
sed -i '/^# Shared Podman runner for AI coding agents$/,/^agy()      { _run_ai_agent agy "\$@"; }$/d' "$BASHRC"

echo "$START_MARK" >> "$BASHRC"

cat << 'EOF' >> "$BASHRC"
# Runs an AI coding agent in an isolated Podman container.
#
# Each agent gets its own home directory under ~/.harness/<agent>/home, separate
# from your real ~/.claude, ~/.codex, etc., so nothing an agent changes in its
# config can affect agents you run directly on the host.
#
# Settings (environment variables, all optional):
#   HARNESS_IMAGE       image to run (default: docker.io/cyspiegel/harness-container:latest)
#   HARNESS_SSH=1       forward your SSH agent (gives the agent use of your loaded keys)
#   HARNESS_GIT_TOKENS=1  pass GH_TOKEN, GITHUB_TOKEN, GITLAB_TOKEN, GITLAB_HOST
#   HARNESS_ENV         extra variable names to pass through, space-separated
#   HARNESS_MEMORY      memory limit (default 8g; 0 = no limit)
#   HARNESS_CPUS        CPU limit, e.g. 4 (default: no limit)
#   HARNESS_PIDS        process limit (default 4096)
#   HARNESS_HOST_ACCESS=1 let the container reach services on this machine
#                       (blocked by default; other machines on your network stay reachable)
#   HARNESS_MASK        file/dir name patterns to hide from the agent (default: common
#                       secret files, see _HARNESS_MASK_DEFAULT); "none" hides nothing
#   HARNESS_MASK_EXTRA  extra patterns to hide on top of HARNESS_MASK
#
# Using a LiteLLM (or other OpenAI/Anthropic-compatible) gateway instead of vendor clouds:
#   HARNESS_LLM_URL     gateway address, e.g. http://192.168.1.50:4000
#   HARNESS_LLM_MODEL   model name from the gateway (required with HARNESS_LLM_URL)
#   HARNESS_LLM_SMALL_MODEL  model for background/fast tasks (default: HARNESS_LLM_MODEL)
#   HARNESS_LLM_KEY     gateway key
_HARNESS_MASK_DEFAULT=".env .env.* *.pem *.key *.p12 *.pfx *.jks *.keystore \
id_rsa id_dsa id_ecdsa id_ed25519 .npmrc .pypirc .netrc .git-credentials .pgpass \
credentials.json service-account*.json *.tfvars *.tfstate *.tfstate.backup \
.aws .ssh .gnupg .docker .kube"

_run_ai_agent() {
  local cmd="$1"
  shift

  local image="${HARNESS_IMAGE:-docker.io/cyspiegel/harness-container:latest}"

  local target_dir="$(pwd)"
  if [ -n "${1:-}" ] && [ -d "$1" ]; then
    target_dir="$(realpath "$1")"
    shift
    set -- . "$@"
  fi

  if [ "$target_dir" = "$HOME" ] || [ "$target_dir" = "/" ]; then
    echo "harness: refusing to mount $target_dir as the workspace; cd into a project first." >&2
    return 1
  fi

  # API keys: only the ones this agent needs
  local keys=()
  if [ -n "${HARNESS_LLM_URL:-}" ]; then
    # Gateway mode: send the gateway settings, not any vendor keys
    keys=(HARNESS_LLM_URL HARNESS_LLM_MODEL HARNESS_LLM_SMALL_MODEL HARNESS_LLM_KEY)
  else
  case "$cmd" in
    claude)       keys=(ANTHROPIC_API_KEY) ;;
    codex)        keys=(OPENAI_API_KEY) ;;
    opencode|pi)  keys=(ANTHROPIC_API_KEY OPENAI_API_KEY GEMINI_API_KEY) ;;
    harness2|agy) keys=(GEMINI_API_KEY GOOGLE_CLOUD_PROJECT GOOGLE_CLOUD_LOCATION) ;;
  esac
  fi
  if [ "${HARNESS_GIT_TOKENS:-0}" = "1" ]; then
    keys+=(GH_TOKEN GITHUB_TOKEN GITLAB_TOKEN GITLAB_HOST)
  fi
  local name
  for name in ${HARNESS_ENV:-}; do keys+=("$name"); done

  # Values go through podman's environment, not its command line, so they
  # don't show up in `ps`
  local args=() envs=()
  for name in "${keys[@]}"; do
    if [ -n "${!name:-}" ]; then
      envs+=("$name=${!name}")
      args+=(-e "$name")
    fi
  done

  # Block access to services on this machine unless asked for
  if [ "${HARNESS_HOST_ACCESS:-0}" != "1" ]; then
    args+=(--network pasta:--map-guest-addr,none)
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
  if [ "${HARNESS_SSH:-0}" = "1" ]; then
    if [ -n "${SSH_AUTH_SOCK:-}" ] && [ -S "$SSH_AUTH_SOCK" ]; then
      args+=(-v "$SSH_AUTH_SOCK:/tmp/ssh-agent.sock" -e SSH_AUTH_SOCK=/tmp/ssh-agent.sock)
    else
      echo "harness: HARNESS_SSH=1 but no SSH agent is running; continuing without it." >&2
    fi
  fi

  # Hide secret files in the project from the agent
  _harness_mask_args "$target_dir"
  args+=("${_HARNESS_MASK_ARGS[@]}")

  # Resource limits
  local mem="${HARNESS_MEMORY:-8g}"
  if [ "$mem" != "0" ]; then args+=(--memory "$mem"); fi
  if [ -n "${HARNESS_CPUS:-}" ]; then args+=(--cpus "$HARNESS_CPUS"); fi
  args+=(--pids-limit "${HARNESS_PIDS:-4096}")

  # Snapshot git hooks/config so changes made inside the container can be flagged
  local git_before=""
  if [ -d "$target_dir/.git" ]; then
    git_before="$(_harness_git_snapshot "$target_dir/.git")"
  fi

  env "${envs[@]}" podman run -it --rm \
    --userns=keep-id:uid=1000,gid=1000 \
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
  local target_dir="$1"
  _HARNESS_MASK_ARGS=()
  local patterns="${HARNESS_MASK-$_HARNESS_MASK_DEFAULT}"
  [ "$patterns" = "none" ] && patterns=""
  patterns="$patterns ${HARNESS_MASK_EXTRA:-}"

  local -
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
  local git_dir="$1"
  (
    cd "$git_dir" || exit 0
    find hooks config -type f 2>/dev/null | LC_ALL=C sort | while IFS= read -r f; do
      printf '%s  %s\n' "$(sha256sum < "$f" | cut -d' ' -f1)" "$f"
    done
  )
}

# Pull the newest published image
harness-update() { podman pull "${HARNESS_IMAGE:-docker.io/cyspiegel/harness-container:latest}"; }

claude()   { _run_ai_agent claude "$@"; }
codex()    { _run_ai_agent codex "$@"; }
opencode() { _run_ai_agent opencode "$@"; }
pi()       { _run_ai_agent pi "$@"; }
harness2() { _run_ai_agent harness2 "$@"; }
agy()      { _run_ai_agent agy "$@"; }
EOF

echo "$END_MARK" >> "$BASHRC"

echo "Installed harness-container aliases into $BASHRC."
echo "Run 'source ~/.bashrc' or open a new terminal to use them."
