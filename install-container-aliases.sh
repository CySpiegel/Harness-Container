#!/usr/bin/env bash
# Installs shell functions that run AI coding agents inside the harness container.
# Supports Podman and Docker, bash and zsh, custom command prefixes, agent
# selection, login migration, and optional default settings.
# Re-running this script replaces the previously installed block in the target rc file.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ALL_AGENTS=(claude codex opencode pi harness2 agy hermes)

USE_DEFAULTS=0
CLI_RUNTIME="${HARNESS_RUNTIME:-}"
CLI_RC=""
CLI_PREFIX=""
CLI_PREFIX_SET=0
CLI_AGENTS=""
CLI_IMAGE_ACTION=""
CLI_MEMORY=""
CLI_MEMORY_SET=0
CLI_CPUS=""
CLI_CPUS_SET=0
CLI_NETWORK=""
CLI_SSH=""
CLI_GIT_TOKENS=""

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
                          claude codex opencode pi harness2 agy hermes (default: all)
      --memory <limit>    Default memory limit with unit, e.g. 8g or 4096m
                          (default: 8g; min: 64m; 0 or none for unlimited)
      --cpus <limit>      Default CPU core limit, e.g. 1 = 1 core, 0.5 = half a core,
                          4 = 4 cores (min: 0.01; 0 or none for unlimited)
      --network <mode>    Default network mode: default, none (offline), or a
                          Podman/Docker network name (e.g. mcp-net)
      --ssh               Forward SSH agent by default
      --git-tokens        Forward GitHub/GitLab tokens by default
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
    --memory)
      [ "$#" -ge 2 ] || { echo "Error: --memory requires a value." >&2; exit 1; }
      CLI_MEMORY="$2"; CLI_MEMORY_SET=1; shift 2 ;;
    --cpus)
      [ "$#" -ge 2 ] || { echo "Error: --cpus requires a value." >&2; exit 1; }
      CLI_CPUS="$2"; CLI_CPUS_SET=1; shift 2 ;;
    --network)
      [ "$#" -ge 2 ] || { echo "Error: --network requires a value." >&2; exit 1; }
      CLI_NETWORK="$2"; shift 2 ;;
    --ssh) CLI_SSH="1"; shift ;;
    --git-tokens) CLI_GIT_TOKENS="1"; shift ;;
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

normalize_memory() {
  local raw="$1" res status=0
  res="$(LC_ALL=C _H_VAL="$raw" awk '
    BEGIN {
      raw = ENVIRON["_H_VAL"]
      s = tolower(raw)
      gsub(/^[ \t\r\n]+|[ \t\r\n]+$/, "", s)
      if (s == "" || s == "default") { print "8g"; exit 0 }
      if (s == "0" || s == "none" || s == "unlimited" || s == "off") { print "0"; exit 0 }
      if (s ~ /^([0-9]+(\.[0-9]+)?|\.[0-9]+)$/) {
        val = s + 0
        if (val == 0) { print "0"; exit 0 }
        print "ERR:bare"
        exit 1
      }
      if (s !~ /^([0-9]+(\.[0-9]+)?|\.[0-9]+)[ \t]*[a-z]+$/) {
        print "ERR:format"
        exit 1
      }
      num_str = s
      sub(/[ \t]*[a-z]+$/, "", num_str)
      unit = s
      sub(/^([0-9]+(\.[0-9]+)?|\.[0-9]+)[ \t]*/, "", unit)
      if (unit == "b" || unit == "byte" || unit == "bytes") mult = 1
      else if (unit == "k" || unit == "kb" || unit == "ki" || unit == "kib") mult = 1024
      else if (unit == "m" || unit == "mb" || unit == "mi" || unit == "mib") mult = 1048576
      else if (unit == "g" || unit == "gb" || unit == "gi" || unit == "gib") mult = 1073741824
      else if (unit == "t" || unit == "tb" || unit == "ti" || unit == "tib") mult = 1099511627776
      else { print "ERR:format"; exit 1 }
      val = num_str + 0
      if (val == 0) { print "0"; exit 0 }
      bytes = val * mult
      if (bytes < 67108864) { print "ERR:low"; exit 1 }
      is_int = (num_str ~ /^[0-9]+$/)
      if (is_int && (unit == "g" || unit == "gb" || unit == "gi" || unit == "gib")) {
        printf "%.0fg\n", val; exit 0
      }
      if (is_int && (unit == "m" || unit == "mb" || unit == "mi" || unit == "mib")) {
        printf "%.0fm\n", val; exit 0
      }
      if (is_int && (unit == "t" || unit == "tb" || unit == "ti" || unit == "tib")) {
        printf "%.0fg\n", val * 1024; exit 0
      }
      mib = int(bytes / 1048576 + 0.5)
      if (mib % 1024 == 0) printf "%.0fg\n", mib / 1024
      else printf "%.0fm\n", mib
      exit 0
    }
  ')" || status=$?
  if [ "$status" -ne 0 ]; then
    case "$res" in
      ERR:bare)
        echo "Invalid memory limit '$raw': include a unit (e.g. 8g, 16g, or 4096m — bare numbers are treated as bytes by Podman/Docker), or 0/none for unlimited." >&2
        ;;
      ERR:low)
        echo "Memory limit '$raw' is too low (minimum is 64m; 4g-8g is recommended, or 0/none for unlimited)." >&2
        ;;
      *)
        echo "Invalid memory limit '$raw' (use e.g. 8g, 16g, 4096m, 1.5g, or 0/none for unlimited)." >&2
        ;;
    esac
    return 1
  fi
  printf '%s' "$res"
}

normalize_cpus() {
  local raw="$1" res status=0
  res="$(LC_ALL=C _H_VAL="$raw" awk '
    BEGIN {
      raw = ENVIRON["_H_VAL"]
      s = tolower(raw)
      gsub(/^[ \t\r\n]+|[ \t\r\n]+$/, "", s)
      if (s == "" || s == "0" || s == "none" || s == "unlimited" || s == "off" || s == "default") {
        exit 0
      }
      if (s !~ /^([0-9]+(\.[0-9]+)?|\.[0-9]+)$/) {
        print "ERR:format"
        exit 1
      }
      val = s + 0
      if (val == 0) { exit 0 }
      if (val < 0.01) { print "ERR:low"; exit 1 }
      out = sprintf("%.4f", val)
      sub(/0+$/, "", out)
      sub(/\.$/, "", out)
      print out
      exit 0
    }
  ')" || status=$?
  if [ "$status" -ne 0 ]; then
    case "$res" in
      ERR:low)
        echo "CPU limit '$raw' is too low (minimum is 0.01; enter e.g. 4 or 1.5, or 0/none for unlimited)." >&2
        ;;
      *)
        echo "Invalid CPU limit '$raw' (enter a positive number like 4 or 1.5, or 0/none for unlimited)." >&2
        ;;
    esac
    return 1
  fi
  printf '%s' "$res"
}

host_cpu_count() {
  nproc 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || true
}

host_mem_gb() {
  if [ -r /proc/meminfo ]; then
    LC_ALL=C awk '/^MemTotal:/ { gb = int($2 / 1048576 + 0.5); if (gb > 0) print gb "g"; exit }' /proc/meminfo
  elif command -v sysctl >/dev/null 2>&1; then
    sysctl -n hw.memsize 2>/dev/null | LC_ALL=C awk '{ gb = int($1 / 1073741824 + 0.5); if (gb > 0) print gb "g" }'
  fi
}

podman_has_cgroup_controller() {
  local ctrl="$1"
  [ "$RUNTIME" = "podman" ] || return 0
  [ "$(uname -s)" = "Linux" ] || return 0
  [ "$(id -u)" -ne 0 ] || return 0
  [ -z "${CONTAINER_HOST:-}" ] || return 0
  [ -f /sys/fs/cgroup/cgroup.controllers ] || return 0

  local uid ctrl_file=""
  uid="$(id -u)"
  if [ -S "/run/user/${uid}/bus" ] && [ -r "/sys/fs/cgroup/user.slice/user-${uid}.slice/user@${uid}.service/cgroup.controllers" ]; then
    ctrl_file="/sys/fs/cgroup/user.slice/user-${uid}.slice/user@${uid}.service/cgroup.controllers"
  elif [ -r /proc/self/cgroup ]; then
    local rel
    rel="$(awk -F: '$1 == "0" { print $3; exit }' /proc/self/cgroup)"
    if [ -n "$rel" ] && [ -r "/sys/fs/cgroup${rel}/cgroup.controllers" ]; then
      ctrl_file="/sys/fs/cgroup${rel}/cgroup.controllers"
    fi
  fi
  [ -n "$ctrl_file" ] || return 0
  case " $(cat "$ctrl_file" 2>/dev/null) " in
    *" $ctrl "*) return 0 ;;
    *) return 1 ;;
  esac
}

warm_podman_keepid() {
  local image="$1"
  local prev_id="${2:-__NONE__}"
  [ "$RUNTIME" = "podman" ] || return 0

  local img_id=""
  img_id="$("$RUNTIME" image inspect --format '{{.Id}}' "$image" 2>/dev/null || true)"
  [ -n "$img_id" ] || return 0

  local stamp="$HOME/.harness/.podman-keepid-warmed"
  if [ "$img_id" = "$prev_id" ] && [ -f "$stamp" ] && grep -Fxq "$img_id" "$stamp" 2>/dev/null; then
    return 0
  fi

  local rt_info=""
  rt_info="$("$RUNTIME" info --format '{{.Host.Security.Rootless}}|{{if .Store.GraphStatus}}{{index .Store.GraphStatus "Supports shifting"}}{{end}}' 2>/dev/null || true)"
  case "$rt_info" in
    true\|true)
      mkdir -p "$HOME/.harness" && chmod 700 "$HOME/.harness"
      if ! grep -Fxq "$img_id" "$stamp" 2>/dev/null; then
        printf '%s\n' "$img_id" >> "$stamp"
      fi
      return 0
      ;;
    true\|*) ;;
    *) return 0 ;;
  esac

  echo "Preparing rootless Podman user-namespace cache for $image (one-time per image update, ~20-60s — please wait)..."
  local cid=""
  cid="$("$RUNTIME" create --network=none --userns=keep-id:uid=1000,gid=1000 "$image" true)" || return $?
  "$RUNTIME" rm "$cid" >/dev/null 2>&1 || true

  mkdir -p "$HOME/.harness" && chmod 700 "$HOME/.harness"
  if [ -f "$stamp" ] && [ "$(wc -l < "$stamp" 2>/dev/null | tr -d ' ')" -ge 32 ]; then
    tail -n 15 "$stamp" > "${stamp}.tmp" && mv "${stamp}.tmp" "$stamp"
  fi
  if ! grep -Fxq "$img_id" "$stamp" 2>/dev/null; then
    printf '%s\n' "$img_id" >> "$stamp"
  fi
  echo "Rootless Podman cache ready."
}

normalize_network() {
  case "$1" in
    ""|default|Default|DEFAULT) printf '%s' ""; return 0 ;;
    none|None|NONE|offline|Offline) printf '%s' "none"; return 0 ;;
    *[!A-Za-z0-9_.-]*) return 1 ;;
    *) printf '%s' "$1"; return 0 ;;
  esac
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
    _pull_before_id=""
    if [ "$RUNTIME" = "podman" ]; then
      _pull_before_id="$("$RUNTIME" image inspect --format '{{.Id}}' docker.io/cyspiegel/harness-container:latest 2>/dev/null || printf '__NONE__')"
    fi
    echo "Pulling docker.io/cyspiegel/harness-container:latest with $RUNTIME..."
    "$RUNTIME" pull docker.io/cyspiegel/harness-container:latest
    warm_podman_keepid "docker.io/cyspiegel/harness-container:latest" "$_pull_before_id"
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
if agent_selected hermes && { [ -f "$HOME/.hermes/config.yaml" ] || [ -f "$HOME/.hermes/auth.json" ] || [ -f "$HOME/.hermes/.env" ]; } && \
   [ ! -d "$HOME/.harness/hermes/home/.hermes" ]; then
  MIGRATABLE+=("hermes (~/.hermes/config.yaml, auth.json, .env, skins)")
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
      if agent_selected hermes && [ ! -d "$HOME/.harness/hermes/home/.hermes" ]; then
        mkdir -p "$HOME/.harness/hermes/home/.hermes"
        chmod 700 "$HOME/.harness/hermes/home/.hermes"
        [ -f "$HOME/.hermes/config.yaml" ] && cp -a "$HOME/.hermes/config.yaml" "$HOME/.harness/hermes/home/.hermes/"
        [ -f "$HOME/.hermes/auth.json" ] && cp -a "$HOME/.hermes/auth.json" "$HOME/.harness/hermes/home/.hermes/"
        # .env holds the secret values that config.yaml/auth.json reference via
        # ${VAR} (e.g. custom-provider API keys), so Hermes can authenticate in
        # the isolated home the same way it does on the host.
        [ -f "$HOME/.hermes/.env" ] && cp -a "$HOME/.hermes/.env" "$HOME/.harness/hermes/home/.hermes/"
        [ -d "$HOME/.hermes/skins" ] && cp -a "$HOME/.hermes/skins" "$HOME/.harness/hermes/home/.hermes/"
        echo "  Copied Hermes config/auth/.env -> ~/.harness/hermes/home/.hermes/"
      fi
      chmod 700 "$HOME/.harness"
      ;;
  esac
fi

# 7. Optional default runtime settings
DEF_MEMORY="8g"
DEF_CPUS=""
DEF_NETWORK=""
DEF_SSH="${CLI_SSH:-0}"
DEF_GIT_TOKENS="${CLI_GIT_TOKENS:-0}"
DEF_LLM_URL=""
DEF_LLM_MODEL=""
DEF_LLM_SMALL=""

if [ "$CLI_MEMORY_SET" -eq 1 ]; then
  DEF_MEMORY="$(normalize_memory "$CLI_MEMORY")" || exit 1
fi
if [ "$CLI_CPUS_SET" -eq 1 ]; then
  DEF_CPUS="$(normalize_cpus "$CLI_CPUS")" || exit 1
fi
if [ -n "$CLI_NETWORK" ]; then
  DEF_NETWORK="$(normalize_network "$CLI_NETWORK")" || { echo "Error: invalid --network '$CLI_NETWORK'." >&2; exit 1; }
fi

if [ "$INTERACTIVE" -eq 1 ]; then
  echo
  printf "Customize default resource limits, network/MCP, SSH/Git forwarding, or LiteLLM gateway? [y/N]: "
  read -r cust_ans
  case "$cust_ans" in
    y|Y|yes|YES)
      _h_mem="$(host_mem_gb)"
      _h_mem_note=""
      [ -n "$_h_mem" ] && _h_mem_note="; this machine has ~${_h_mem} RAM"
      echo "  Memory limit requires a unit suffix: 'g' (GB) or 'm' (MB), e.g. 8g, 16g, 4096m (min 64m${_h_mem_note}; 0/none = unlimited)."
      while true; do
        mem_disp="$DEF_MEMORY"
        [ "$mem_disp" = "0" ] && mem_disp="none"
        printf "  Default memory limit [%s]: " "$mem_disp"
        read -r ans
        if [ -z "$ans" ]; then
          break
        elif parsed="$(normalize_memory "$ans")"; then
          DEF_MEMORY="$parsed"
          break
        fi
      done

      _h_cpus="$(host_cpu_count)"
      _h_cpus_note=""
      [ -n "$_h_cpus" ] && _h_cpus_note="; this machine has ${_h_cpus} cores"
      echo "  CPU limit is max CPU cores (1 = 1 core, 0.5 = half a core, 4 = 4 cores${_h_cpus_note}; 0/none = unlimited)."
      while true; do
        printf "  Default CPU limit [%s]: " "${DEF_CPUS:-none}"
        read -r ans
        if [ -z "$ans" ]; then
          break
        elif parsed="$(normalize_cpus "$ans")"; then
          DEF_CPUS="$parsed"
          break
        fi
      done

      while true; do
        printf "  Default network mode [%s; default, none for offline, or Podman/Docker network name for MCP]: " "${DEF_NETWORK:-default}"
        read -r ans
        if [ -z "$ans" ]; then
          break
        elif parsed="$(normalize_network "$ans")"; then
          DEF_NETWORK="$parsed"
          break
        else
          echo "  Invalid network name '$ans'."
        fi
      done

      printf "  Forward SSH agent by default (gives container agents use of loaded SSH keys)? [y/N]: "
      read -r ans
      case "$ans" in y|Y|yes|YES) DEF_SSH="1" ;; esac

      printf "  Forward GitHub/GitLab tokens (GH_TOKEN, GITHUB_TOKEN, GITLAB_TOKEN) by default? [y/N]: "
      read -r ans
      case "$ans" in y|Y|yes|YES) DEF_GIT_TOKENS="1" ;; esac

      printf "  Default LiteLLM/gateway URL [leave blank for vendor clouds]: "
      read -r ans
      case "$ans" in ""|none|None|NONE|off) ans="" ;; esac
      if [ -n "$ans" ]; then
        DEF_LLM_URL="$ans"
        while [ -z "$DEF_LLM_MODEL" ]; do
          printf "  Default gateway model name (required with gateway URL): "
          read -r DEF_LLM_MODEL
        done
        printf "  Default small/fast gateway model [same as %s]: " "$DEF_LLM_MODEL"
        read -r DEF_LLM_SMALL
        case "$DEF_LLM_SMALL" in ""|none|None|NONE|same) DEF_LLM_SMALL="" ;; esac
        echo "  (Note: export HARNESS_LLM_KEY in your shell environment if your gateway requires a key.)"
      fi
      ;;
  esac
fi

# Warn early if configured limits exceed host CPUs or lack rootless cgroup v2 delegation
if [ -n "$DEF_CPUS" ]; then
  _host_cpus="$(host_cpu_count)"
  if [ -n "$_host_cpus" ] && LC_ALL=C awk -v c="$DEF_CPUS" -v h="$_host_cpus" 'BEGIN { exit !(c + 0 > h + 0) }'; then
    echo "Warning: default CPU limit ($DEF_CPUS) exceeds available host CPUs ($_host_cpus); Docker rejects --cpus above host CPUs." >&2
  fi
fi

if [ "$RUNTIME" = "podman" ] && [ "$(uname -s)" = "Linux" ] && [ "$(id -u)" -ne 0 ] && [ -z "${CONTAINER_HOST:-}" ]; then
  if [ ! -f /sys/fs/cgroup/cgroup.controllers ] && { [ "$DEF_MEMORY" != "0" ] || [ -n "$DEF_CPUS" ]; }; then
    echo "Warning: Linux cgroup v1 detected; rootless Podman ignores memory/CPU limits on cgroup v1." >&2
  else
    _missing_ctrls=()
    if [ "$DEF_MEMORY" != "0" ] && ! podman_has_cgroup_controller memory; then
      _missing_ctrls+=(memory)
    fi
    if [ -n "$DEF_CPUS" ] && ! podman_has_cgroup_controller cpu; then
      _missing_ctrls+=(cpu)
    fi
    if [ "${#_missing_ctrls[@]}" -gt 0 ]; then
      echo "Warning: rootless Podman cgroup v2 controller(s) not delegated to this user: ${_missing_ctrls[*]}." >&2
      echo "  Resource limits for ${_missing_ctrls[*]} will be skipped at runtime until delegation is enabled:" >&2
      printf '  %s\n' "sudo mkdir -p /etc/systemd/system/user@.service.d" >&2
      printf '  %s\n' "printf '[Service]\\nDelegate=cpu cpuset io memory pids\\n' | sudo tee /etc/systemd/system/user@.service.d/delegate.conf" >&2
      printf '  %s\n' "sudo systemctl daemon-reload   # then log out and back in" >&2
    fi
  fi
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
#   HARNESS_IMAGE             image to run (default: harness-container:local if built,
#                             otherwise docker.io/cyspiegel/harness-container:latest)
#   HARNESS_NETWORK           default, none (offline), or a Podman/Docker network name
#                             (e.g. mcp-net to reach MCP servers / local LiteLLM)
#   HARNESS_HOST_ACCESS=1     let the container reach services on this machine
#   HARNESS_ALLOW_GIT_CONFIG=1 allow writing to .git/hooks, .git/config, .envrc,
#                             and .vscode/tasks.json (mounted read-only by default)
#   HARNESS_READONLY=1        mount container root filesystem read-only (with /tmp tmpfs)
#   HARNESS_SSH=1             forward your SSH agent (0 to disable)
#   HARNESS_GIT_TOKENS=1      pass GH_TOKEN, GITHUB_TOKEN, GITLAB_TOKEN, GITLAB_HOST
#   HARNESS_ENV               extra variable names to pass through, space-separated
#   HARNESS_MEMORY            memory limit with unit (e.g. 8g, 4096m; min 64m; 0 or none = no limit)
#   HARNESS_CPUS              max CPU cores (1 = 1 core, 0.5 = half a core, 4 = 4 cores; 0 or none = no limit)
#   HARNESS_PIDS              process limit (default 4096; 0 or none = no limit)
#   HARNESS_MASK              secret file/dir patterns to hide ("none" hides nothing)
#   HARNESS_MASK_EXTRA        extra patterns to hide on top of HARNESS_MASK
#   HARNESS_LLM_URL           LiteLLM / compatible gateway URL ("" disables a saved default)
#   HARNESS_LLM_MODEL         model name from the gateway
#   HARNESS_LLM_SMALL_MODEL   fast/background model name
#   HARNESS_LLM_KEY           gateway key
HEADER

  echo "# Command prefix — edit this single line and re-source to rename all commands"
  echo "# (e.g. _HARNESS_PREFIX=container_ -> container_claude, or _HARNESS_PREFIX='' -> claude):"
  printf '_HARNESS_PREFIX=%q\n' "$PREFIX"
  printf '_HARNESS_AGENTS=(%s)\n' "${SELECTED_AGENTS[*]}"
  printf '_HARNESS_RUNTIME=%q\n' "$RUNTIME"
  printf '_HARNESS_DEFAULT_MEMORY=%q\n' "$DEF_MEMORY"
  printf '_HARNESS_DEFAULT_CPUS=%q\n' "$DEF_CPUS"
  printf '_HARNESS_DEFAULT_NETWORK=%q\n' "$DEF_NETWORK"
  printf '_HARNESS_DEFAULT_SSH=%q\n' "$DEF_SSH"
  printf '_HARNESS_DEFAULT_GIT_TOKENS=%q\n' "$DEF_GIT_TOKENS"
  printf '_HARNESS_DEFAULT_LLM_URL=%q\n' "$DEF_LLM_URL"
  printf '_HARNESS_DEFAULT_LLM_MODEL=%q\n' "$DEF_LLM_MODEL"
  printf '_HARNESS_DEFAULT_LLM_SMALL_MODEL=%q\n' "$DEF_LLM_SMALL"

  cat <<'CORE'
# Common secret files hidden inside /workspace (MCP config files are intentionally
# left visible so project MCP servers on your container network continue to work).
_HARNESS_MASK_DEFAULT=".env .env.* *.pem *.key *.p12 *.pfx *.jks *.keystore \
id_rsa id_dsa id_ecdsa id_ed25519 .npmrc .yarnrc.yml .pypirc .netrc .git-credentials .pgpass \
credentials.json service-account*.json *.tfvars *.tfstate *.tfstate.backup \
kubeconfig kubeconfig.* .vault-token *.kdbx *.age \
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

_harness_normalize_memory() {
  [ -n "${ZSH_VERSION:-}" ] && emulate -L ksh
  local raw="$1" res status=0
  res="$(LC_ALL=C _H_VAL="$raw" awk '
    BEGIN {
      raw = ENVIRON["_H_VAL"]
      s = tolower(raw)
      gsub(/^[ \t\r\n]+|[ \t\r\n]+$/, "", s)
      if (s == "" || s == "0" || s == "none" || s == "unlimited" || s == "off") { exit 0 }
      if (s == "default") { print "8g"; exit 0 }
      if (s ~ /^([0-9]+(\.[0-9]+)?|\.[0-9]+)$/) {
        val = s + 0
        if (val == 0) { exit 0 }
        print "ERR:bare"
        exit 1
      }
      if (s !~ /^([0-9]+(\.[0-9]+)?|\.[0-9]+)[ \t]*[a-z]+$/) {
        print "ERR:format"
        exit 1
      }
      num_str = s
      sub(/[ \t]*[a-z]+$/, "", num_str)
      unit = s
      sub(/^([0-9]+(\.[0-9]+)?|\.[0-9]+)[ \t]*/, "", unit)
      if (unit == "b" || unit == "byte" || unit == "bytes") mult = 1
      else if (unit == "k" || unit == "kb" || unit == "ki" || unit == "kib") mult = 1024
      else if (unit == "m" || unit == "mb" || unit == "mi" || unit == "mib") mult = 1048576
      else if (unit == "g" || unit == "gb" || unit == "gi" || unit == "gib") mult = 1073741824
      else if (unit == "t" || unit == "tb" || unit == "ti" || unit == "tib") mult = 1099511627776
      else { print "ERR:format"; exit 1 }
      val = num_str + 0
      if (val == 0) { exit 0 }
      bytes = val * mult
      if (bytes < 67108864) { print "ERR:low"; exit 1 }
      is_int = (num_str ~ /^[0-9]+$/)
      if (is_int && (unit == "g" || unit == "gb" || unit == "gi" || unit == "gib")) {
        printf "%.0fg\n", val; exit 0
      }
      if (is_int && (unit == "m" || unit == "mb" || unit == "mi" || unit == "mib")) {
        printf "%.0fm\n", val; exit 0
      }
      if (is_int && (unit == "t" || unit == "tb" || unit == "ti" || unit == "tib")) {
        printf "%.0fg\n", val * 1024; exit 0
      }
      mib = int(bytes / 1048576 + 0.5)
      if (mib % 1024 == 0) printf "%.0fg\n", mib / 1024
      else printf "%.0fm\n", mib
      exit 0
    }
  ')" || status=$?
  if [ "$status" -ne 0 ]; then
    case "$res" in
      ERR:bare)
        echo "harness: invalid memory limit '$raw': include a unit (e.g. 8g, 16g, or 4096m — bare numbers are treated as bytes by Podman/Docker), or 0/none for unlimited." >&2
        ;;
      ERR:low)
        echo "harness: memory limit '$raw' is too low (minimum is 64m; 4g-8g is recommended, or 0/none for unlimited)." >&2
        ;;
      *)
        echo "harness: invalid memory limit '$raw' (use e.g. 8g, 16g, 4096m, 1.5g, or 0/none for unlimited)." >&2
        ;;
    esac
    return 1
  fi
  printf '%s' "$res"
}

_harness_normalize_cpus() {
  [ -n "${ZSH_VERSION:-}" ] && emulate -L ksh
  local raw="$1" res status=0
  res="$(LC_ALL=C _H_VAL="$raw" awk '
    BEGIN {
      raw = ENVIRON["_H_VAL"]
      s = tolower(raw)
      gsub(/^[ \t\r\n]+|[ \t\r\n]+$/, "", s)
      if (s == "" || s == "0" || s == "none" || s == "unlimited" || s == "off" || s == "default") {
        exit 0
      }
      if (s !~ /^([0-9]+(\.[0-9]+)?|\.[0-9]+)$/) {
        print "ERR:format"
        exit 1
      }
      val = s + 0
      if (val == 0) { exit 0 }
      if (val < 0.01) { print "ERR:low"; exit 1 }
      out = sprintf("%.4f", val)
      sub(/0+$/, "", out)
      sub(/\.$/, "", out)
      print out
      exit 0
    }
  ')" || status=$?
  if [ "$status" -ne 0 ]; then
    case "$res" in
      ERR:low)
        echo "harness: CPU limit '$raw' is too low (minimum is 0.01; enter e.g. 4 or 1.5, or 0/none for unlimited)." >&2
        ;;
      *)
        echo "harness: invalid CPU limit '$raw' (enter a positive number like 4 or 1.5, or 0/none for unlimited)." >&2
        ;;
    esac
    return 1
  fi
  printf '%s' "$res"
}

_harness_podman_has_cgroup_controller() {
  [ -n "${ZSH_VERSION:-}" ] && emulate -L ksh
  local ctrl="$1"
  [ "$_HARNESS_RUNTIME" = "podman" ] || return 0
  [ "$(uname -s)" = "Linux" ] || return 0
  [ "$(id -u)" -ne 0 ] || return 0
  [ -z "${CONTAINER_HOST:-}" ] || return 0
  [ -f /sys/fs/cgroup/cgroup.controllers ] || return 0

  local uid ctrl_file=""
  uid="$(id -u)"
  if [ -S "/run/user/${uid}/bus" ] && [ -r "/sys/fs/cgroup/user.slice/user-${uid}.slice/user@${uid}.service/cgroup.controllers" ]; then
    ctrl_file="/sys/fs/cgroup/user.slice/user-${uid}.slice/user@${uid}.service/cgroup.controllers"
  elif [ -r /proc/self/cgroup ]; then
    local rel
    rel="$(awk -F: '$1 == "0" { print $3; exit }' /proc/self/cgroup)"
    if [ -n "$rel" ] && [ -r "/sys/fs/cgroup${rel}/cgroup.controllers" ]; then
      ctrl_file="/sys/fs/cgroup${rel}/cgroup.controllers"
    fi
  fi
  [ -n "$ctrl_file" ] || return 0
  case " $(cat "$ctrl_file" 2>/dev/null) " in
    *" $ctrl "*) return 0 ;;
    *) return 1 ;;
  esac
}

_harness_cgroup_delegate_hint() {
  printf '%s\n' "harness: To enable rootless Podman resource limits on systemd cgroup v2:" >&2
  printf '%s\n' "harness:   sudo mkdir -p /etc/systemd/system/user@.service.d" >&2
  printf '%s\n' "harness:   printf '[Service]\\nDelegate=cpu cpuset io memory pids\\n' | sudo tee /etc/systemd/system/user@.service.d/delegate.conf" >&2
  printf '%s\n' "harness:   sudo systemctl daemon-reload   # then log out and back in" >&2
}

# On rootless Podman without kernel idmapped overlay shifting, the first run of
# each newly pulled or built image with --userns=keep-id copies and chowns image
# layers silently for ~20-60s before caching them. Warm it explicitly once per
# image ID with a clear progress message so first launch never looks hung.
_harness_ensure_podman_keepid() {
  [ -n "${ZSH_VERSION:-}" ] && emulate -L ksh
  local image="$1"
  local prev_id="${2:-}"
  [ "$_HARNESS_RUNTIME" = "podman" ] || return 0
  if [ "$(id -u)" -eq 0 ] && [ "$(uname -s)" = "Linux" ] && [ -z "${CONTAINER_HOST:-}" ]; then
    return 0
  fi

  local img_id=""
  img_id="$("$_HARNESS_RUNTIME" image inspect --format '{{.Id}}' "$image" 2>/dev/null || true)"
  if [ -z "$img_id" ]; then
    "$_HARNESS_RUNTIME" pull "$image" || return $?
    img_id="$("$_HARNESS_RUNTIME" image inspect --format '{{.Id}}' "$image" 2>/dev/null || true)"
    [ -n "$img_id" ] || return 0
  fi

  local stamp="$HOME/.harness/.podman-keepid-warmed"
  if { [ -z "$prev_id" ] || [ "$img_id" = "$prev_id" ]; } && \
     [ -f "$stamp" ] && grep -Fxq "$img_id" "$stamp" 2>/dev/null; then
    return 0
  fi

  local rt_info=""
  rt_info="$("$_HARNESS_RUNTIME" info --format '{{.Host.Security.Rootless}}|{{if .Store.GraphStatus}}{{index .Store.GraphStatus "Supports shifting"}}{{end}}' 2>/dev/null || true)"
  case "$rt_info" in
    true\|true)
      mkdir -p "$HOME/.harness" && chmod 700 "$HOME/.harness"
      if ! grep -Fxq "$img_id" "$stamp" 2>/dev/null; then
        printf '%s\n' "$img_id" >> "$stamp"
      fi
      return 0
      ;;
    true\|*) ;;
    *) return 0 ;;
  esac

  echo "harness: preparing rootless Podman user-namespace cache for this image (one-time per image update, ~20-60s — please wait)..." >&2
  local cid=""
  cid="$("$_HARNESS_RUNTIME" create --network=none --userns=keep-id:uid=1000,gid=1000 "$image" true)" || return $?
  "$_HARNESS_RUNTIME" rm "$cid" >/dev/null 2>&1 || true

  mkdir -p "$HOME/.harness" && chmod 700 "$HOME/.harness"
  if [ -f "$stamp" ] && [ "$(wc -l < "$stamp" 2>/dev/null | tr -d ' ')" -ge 32 ]; then
    tail -n 15 "$stamp" > "${stamp}.tmp" && mv "${stamp}.tmp" "$stamp"
  fi
  if ! grep -Fxq "$img_id" "$stamp" 2>/dev/null; then
    printf '%s\n' "$img_id" >> "$stamp"
  fi
  echo "harness: cache ready." >&2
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
  case "$llm_url" in ""|none|None|NONE|off) llm_url="" ;; esac
  case "$llm_small" in ""|none|None|NONE|same) llm_small="" ;; esac
  local git_tokens="${HARNESS_GIT_TOKENS-$_HARNESS_DEFAULT_GIT_TOKENS}"
  local ssh_fwd="${HARNESS_SSH-$_HARNESS_DEFAULT_SSH}"
  local host_access="${HARNESS_HOST_ACCESS:-0}"
  local net_mode="${HARNESS_NETWORK-$_HARNESS_DEFAULT_NETWORK}"
  local allow_git_cfg="${HARNESS_ALLOW_GIT_CONFIG:-0}"
  local readonly_root="${HARNESS_READONLY:-0}"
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
      hermes)       keys=(OPENROUTER_API_KEY NOUS_API_KEY ANTHROPIC_API_KEY CLAUDE_CODE_OAUTH_TOKEN OPENAI_API_KEY GEMINI_API_KEY GOOGLE_API_KEY DEEPSEEK_API_KEY XAI_API_KEY GLM_API_KEY ZAI_API_KEY KIMI_API_KEY MINIMAX_API_KEY DASHSCOPE_API_KEY HF_TOKEN) ;;
      garak)        keys=(OPENAI_API_KEY ANTHROPIC_API_KEY GEMINI_API_KEY OPENAICOMPATIBLE_API_KEY) ;;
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

  # Backend- and OS-specific user mapping
  local host_os
  host_os="$(uname -s)"
  if [ "$_HARNESS_RUNTIME" = "podman" ]; then
    args+=(--userns=keep-id:uid=1000,gid=1000)
  else
    # On Linux, map host UID/GID directly so workspace files stay user-owned.
    # On macOS (Darwin), Docker VM VirtioFS translates ownership automatically,
    # and staying on container UID 1000 (node) keeps /etc/passwd lookups (ssh/git) valid.
    if [ "$host_os" != "Darwin" ]; then
      args+=(--user "$(id -u):$(id -g)" -e HOME=/home/node)
    fi
  fi

  # Network mode: default (host-isolated), none (offline), or custom Podman/Docker network (e.g. MCP)
  case "$net_mode" in
    ""|default|Default|DEFAULT)
      if [ "$_HARNESS_RUNTIME" = "podman" ]; then
        if [ "$host_access" != "1" ]; then
          args+=(--network pasta:--map-guest-addr,none)
        fi
      else
        if [ "$host_access" = "1" ]; then
          args+=(--add-host=host.containers.internal:host-gateway)
        fi
      fi
      ;;
    none|None|NONE|offline|Offline)
      args+=(--network=none)
      ;;
    *)
      args+=(--network "$net_mode")
      if [ "$_HARNESS_RUNTIME" = "docker" ] && [ "$host_access" = "1" ]; then
        args+=(--add-host=host.containers.internal:host-gateway)
      fi
      ;;
  esac

  # Optional immutable root filesystem
  if [ "$readonly_root" = "1" ]; then
    args+=(
      --read-only
      --tmpfs /tmp:rw,nosuid,nodev,size=2g
      --tmpfs /var/tmp:rw,nosuid,nodev,size=1g
    )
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

  # Lock host-execution files (.git/hooks, .git/config, .envrc, .vscode/tasks.json)
  # read-only inside /workspace unless HARNESS_ALLOW_GIT_CONFIG=1 is set.
  if [ "$allow_git_cfg" != "1" ]; then
    if [ -d "$target_dir/.git" ]; then
      mkdir -p "$target_dir/.git/hooks"
      args+=(-v "$target_dir/.git/hooks:/workspace/.git/hooks:ro")
      if [ -f "$target_dir/.git/config" ]; then
        args+=(-v "$target_dir/.git/config:/workspace/.git/config:ro")
      fi
    fi
    if [ -f "$target_dir/.envrc" ]; then
      args+=(-v "$target_dir/.envrc:/workspace/.envrc:ro")
    fi
    if [ -f "$target_dir/.vscode/tasks.json" ]; then
      args+=(-v "$target_dir/.vscode/tasks.json:/workspace/.vscode/tasks.json:ro")
    fi
  fi

  # Resource limits
  mem="$(_harness_normalize_memory "$mem")" || return 1
  cpus="$(_harness_normalize_cpus "$cpus")" || return 1
  local showed_cgroup_hint=0
  if [ -n "$mem" ]; then
    if _harness_podman_has_cgroup_controller memory; then
      args+=(--memory "$mem")
    else
      echo "harness: WARNING: skipping --memory $mem (rootless Podman cgroup v2 'memory' controller is not delegated to this user)." >&2
      if [ "$showed_cgroup_hint" -eq 0 ]; then _harness_cgroup_delegate_hint; showed_cgroup_hint=1; fi
    fi
  fi
  if [ -n "$cpus" ]; then
    if _harness_podman_has_cgroup_controller cpu; then
      args+=(--cpus "$cpus")
    else
      echo "harness: WARNING: skipping --cpus $cpus (rootless Podman cgroup v2 'cpu' controller is not delegated to this user)." >&2
      if [ "$showed_cgroup_hint" -eq 0 ]; then _harness_cgroup_delegate_hint; showed_cgroup_hint=1; fi
    fi
  fi
  local pids="${HARNESS_PIDS:-4096}"
  case "$pids" in
    ""|0|none|None|NONE|unlimited|off) ;;
    *)
      if _harness_podman_has_cgroup_controller pids; then
        args+=(--pids-limit "$pids")
      else
        echo "harness: WARNING: skipping --pids-limit $pids (rootless Podman cgroup v2 'pids' controller is not delegated to this user)." >&2
        if [ "$showed_cgroup_hint" -eq 0 ]; then _harness_cgroup_delegate_hint; showed_cgroup_hint=1; fi
      fi
      ;;
  esac

  _harness_ensure_podman_keepid "$image" || return $?

  # Snapshot host-execution files so newly created ones (or edits when unlocked) are flagged
  local exec_before
  exec_before="$(_harness_exec_snapshot "$target_dir")"

  local tty_flags=(-i)
  if [ -t 0 ] && [ -t 1 ]; then tty_flags=(-it); fi

  env "${envs[@]}" "$_HARNESS_RUNTIME" run "${tty_flags[@]}" --rm \
    --cap-drop=ALL \
    --security-opt=no-new-privileges \
    --ipc=private \
    --hostname harness \
    -v "$target_dir:/workspace:z" \
    "${args[@]}" \
    "$image" "$cmd" "$@"
  local status=$?

  local exec_after
  exec_after="$(_harness_exec_snapshot "$target_dir")"
  if [ "$exec_before" != "$exec_after" ]; then
    echo >&2
    echo "harness: WARNING: the agent created or changed host-executed config (.git/hooks, .git/config, .envrc, or .vscode/tasks.json) in $target_dir." >&2
    echo "harness: Review these before using git, direnv, or VS Code on the host:" >&2
    diff <(echo "$exec_before") <(echo "$exec_after") | grep '^[<>]' >&2 || true
  fi

  return $status
}

# Builds mount arguments in _HARNESS_MASK_ARGS that cover matching files with an
# empty read-only file and matching directories with an empty tmpfs.
_harness_mask_args() {
  [ -n "${ZSH_VERSION:-}" ] && emulate -L ksh
  local target_dir="$1"
  local dest_root="${2:-/workspace}"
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
      _HARNESS_MASK_ARGS+=(--mount "type=tmpfs,destination=${dest_root}/$rel,tmpfs-size=1m")
    else
      _HARNESS_MASK_ARGS+=(-v "/dev/null:${dest_root}/$rel:ro")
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

_harness_exec_snapshot() {
  (
    cd "$1" || exit 0
    local hasher="sha256sum"
    command -v sha256sum >/dev/null 2>&1 || hasher="shasum -a 256"
    find .git/hooks .git/config .envrc .vscode/tasks.json -type f 2>/dev/null | LC_ALL=C sort | while IFS= read -r f; do
      printf '%s  %s\n' "$($hasher < "$f" | cut -d' ' -f1)" "$f"
    done
  )
}

# Pull the newest published image from Docker Hub (and verify Cosign signature if cosign is installed)
harness-update() {
  [ -n "${ZSH_VERSION:-}" ] && emulate -L ksh
  local pull_img="${HARNESS_IMAGE:-docker.io/cyspiegel/harness-container:latest}"
  local before_id=""
  if [ "$_HARNESS_RUNTIME" = "podman" ]; then
    before_id="$("$_HARNESS_RUNTIME" image inspect --format '{{.Id}}' "$pull_img" 2>/dev/null || printf '__NONE__')"
  fi
  "$_HARNESS_RUNTIME" pull "$pull_img" || return $?
  case "$pull_img" in
    docker.io/cyspiegel/harness-container*|cyspiegel/harness-container*)
      if command -v cosign >/dev/null 2>&1; then
        echo "harness: verifying Sigstore Cosign image signature..." >&2
        cosign verify \
          --certificate-oidc-issuer "https://token.actions.githubusercontent.com" \
          --certificate-identity-regexp '^https://github\.com/[Cc]y[Ss]piegel/[Hh]arness-[Cc]ontainer/\.github/workflows/release\.yml@refs/(heads/main|tags/v.*)$' \
          "$pull_img" >/dev/null && echo "harness: signature verified." >&2
      fi
      ;;
  esac
  _harness_ensure_podman_keepid "$pull_img" "$before_id"
  if [ -z "${HARNESS_IMAGE:-}" ] && "$_HARNESS_RUNTIME" image inspect harness-container:local >/dev/null 2>&1; then
    echo "harness: note: local build 'harness-container:local' is present and takes precedence until removed ('$_HARNESS_RUNTIME rmi harness-container:local')." >&2
  fi
}

# Scan installed skills, custom commands, and MCP configs for one harness or all harnesses.
# Runs 100% offline (--network=none) with read-only mounts by default.
harness-scan() {
  [ -n "${ZSH_VERSION:-}" ] && emulate -L ksh
  local target="${1:-all}"
  case "$target" in
    -h|--help)
      cat <<'SCANHELP'
Usage: harness-scan [claude|codex|opencode|pi|harness2|agy|hermes|all] [project-dir] [skill-scanner options...]

Launches the container offline (--network=none) with read-only mounts, scans all
installed skills (SKILL.md), custom commands, and MCP configs for the selected
harness (or every harness), and prints a security report.

Examples:
  harness-scan claude
  harness-scan hermes
  harness-scan codex ~/projects/my-app
  harness-scan all
  harness-scan claude --format markdown --detailed
  harness-scan claude --fail-on-severity high
  harness-scan claude --use-llm          # uses LiteLLM gateway or vendor API key
SCANHELP
      return 0
      ;;
    claude|codex|opencode|pi|harness2|agy|hermes|all)
      [ "$#" -gt 0 ] && shift
      ;;
    *)
      echo "harness-scan: unknown harness '$target' (expected: claude, codex, opencode, pi, harness2, agy, hermes, or all)." >&2
      return 2
      ;;
  esac

  local project_dir=""
  if [ -n "${1:-}" ] && [ -d "$1" ]; then
    project_dir="$(cd "$1" && pwd -P)"
    shift
    if [ "$project_dir" = "$HOME" ] || [ "$project_dir" = "/" ]; then
      echo "harness-scan: refusing to mount $project_dir as a project workspace." >&2
      return 1
    fi
  fi

  local agents=()
  if [ "$target" = "all" ]; then
    agents=(claude codex opencode pi harness2 agy hermes)
  else
    agents=("$target")
  fi

  local needs_net=0 arg
  for arg in "$@"; do
    case "$arg" in
      --use-llm|--use-osv|--use-virustotal|--use-aidefense) needs_net=1 ;;
    esac
  done

  local image
  image="$(_harness_resolve_image)"
  _harness_ensure_podman_keepid "$image" || return $?

  local host_os
  host_os="$(uname -s)"
  local tty_flags=(-i)
  if [ -t 0 ] && [ -t 1 ]; then tty_flags=(-it); fi

  local overall_rc=0 agent
  for agent in "${agents[@]}"; do
    local args=() envs=()
    if [ "$_HARNESS_RUNTIME" = "podman" ]; then
      args+=(--userns=keep-id:uid=1000,gid=1000)
    elif [ "$host_os" != "Darwin" ]; then
      args+=(--user "$(id -u):$(id -g)" -e HOME=/home/node)
    fi

    if [ "$needs_net" -eq 0 ]; then
      args+=(--network=none)
    else
      local net_mode="${HARNESS_NETWORK-$_HARNESS_DEFAULT_NETWORK}"
      local host_access="${HARNESS_HOST_ACCESS:-0}"
      case "$net_mode" in
        ""|default|Default|DEFAULT)
          if [ "$_HARNESS_RUNTIME" = "podman" ] && [ "$host_access" != "1" ]; then
            args+=(--network pasta:--map-guest-addr,none)
          elif [ "$_HARNESS_RUNTIME" = "docker" ] && [ "$host_access" = "1" ]; then
            args+=(--add-host=host.containers.internal:host-gateway)
          fi
          ;;
        none|None|NONE|offline|Offline) args+=(--network=none) ;;
        *)
          args+=(--network "$net_mode")
          if [ "$_HARNESS_RUNTIME" = "docker" ] && [ "$host_access" = "1" ]; then
            args+=(--add-host=host.containers.internal:host-gateway)
          fi
          ;;
      esac

      local llm_url="${HARNESS_LLM_URL-$_HARNESS_DEFAULT_LLM_URL}"
      local llm_model="${HARNESS_LLM_MODEL-$_HARNESS_DEFAULT_LLM_MODEL}"
      case "$llm_url" in ""|none|None|NONE|off) llm_url="" ;; esac
      local keys=()
      if [ -n "$llm_url" ]; then
        envs+=("HARNESS_LLM_URL=$llm_url")
        args+=(-e HARNESS_LLM_URL)
        [ -n "$llm_model" ] && { envs+=("HARNESS_LLM_MODEL=$llm_model"); args+=(-e HARNESS_LLM_MODEL); }
        keys=(HARNESS_LLM_KEY)
      else
        keys=(ANTHROPIC_API_KEY OPENAI_API_KEY GEMINI_API_KEY VIRUSTOTAL_API_KEY AI_DEFENSE_API_KEY)
      fi
      local name val
      for name in "${keys[@]}"; do
        val="$(_harness_getvar "$name" || true)"
        if [ -n "$val" ]; then
          envs+=("$name=$val")
          args+=(-e "$name")
        fi
      done
    fi

    local agent_home="$HOME/.harness/$agent/home"
    if [ -d "$agent_home" ]; then
      args+=(-v "$agent_home:/scan/agent-home:ro,z")
    fi

    if [ -n "$project_dir" ]; then
      args+=(-v "$project_dir:/scan/workspace:ro,z")
      _harness_mask_args "$project_dir" "/scan/workspace"
      args+=("${_HARNESS_MASK_ARGS[@]}")
      # Only scan project workspace once when target=all
      project_dir=""
    fi

    env "${envs[@]}" "$_HARNESS_RUNTIME" run "${tty_flags[@]}" --rm \
      --cap-drop=ALL \
      --security-opt=no-new-privileges \
      --ipc=private \
      --hostname harness \
      "${args[@]}" \
      "$image" harness-skill-scan "$agent" "$@" || overall_rc=$?
  done

  return "$overall_rc"
}

_harness_register_aliases() {
  [ -n "${ZSH_VERSION:-}" ] && emulate -L ksh
  local a
  if [ -n "${_HARNESS_ACTIVE_PREFIX+x}" ] && [ "$_HARNESS_ACTIVE_PREFIX" != "$_HARNESS_PREFIX" ]; then
    for a in claude codex opencode pi harness2 agy hermes garak; do
      unset -f "${_HARNESS_ACTIVE_PREFIX}${a}" 2>/dev/null || true
    done
    if [ -n "$_HARNESS_ACTIVE_PREFIX" ]; then
      unset -f "${_HARNESS_ACTIVE_PREFIX}harness-scan" "${_HARNESS_ACTIVE_PREFIX}harness-update" 2>/dev/null || true
    fi
  fi
  case "$_HARNESS_PREFIX" in
    "") ;;
    [!A-Za-z_]*|*[!A-Za-z0-9_-]*)
      echo "harness: invalid _HARNESS_PREFIX '$_HARNESS_PREFIX' (must start with letter/_ and use letters/digits/_/-)." >&2
      return 1
      ;;
  esac
  for a in "${_HARNESS_AGENTS[@]}" garak; do
    eval "${_HARNESS_PREFIX}${a}() { _run_ai_agent ${a} \"\$@\"; }"
  done
  if [ -n "$_HARNESS_PREFIX" ]; then
    eval "${_HARNESS_PREFIX}harness-scan() { harness-scan \"\$@\"; }"
    eval "${_HARNESS_PREFIX}harness-update() { harness-update \"\$@\"; }"
  fi
  _HARNESS_ACTIVE_PREFIX="$_HARNESS_PREFIX"
}
_harness_register_aliases
CORE

  echo "$END_MARK"
} >> "$TMP_RC"
mv "$TMP_RC" "$TARGET_RC"

INSTALLED_CMDS=()
for agent in "${SELECTED_AGENTS[@]}"; do
  INSTALLED_CMDS+=("${PREFIX}${agent}")
done

echo
echo "Installed harness-container functions (${RUNTIME} backend) into ${TARGET_RC}:"
echo "  Commands: ${INSTALLED_CMDS[*]} ${PREFIX}garak (plus harness-scan and harness-update)"
echo "  (Tip: edit _HARNESS_PREFIX in ${TARGET_RC} and re-source to change the prefix anytime.)"
echo "Run 'source ${TARGET_RC}' or open a new terminal to use them."
