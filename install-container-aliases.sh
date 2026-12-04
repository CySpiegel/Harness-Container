#!/usr/bin/env bash
# Installs shell aliases that run AI coding agents inside the harness container.
# Re-running this script replaces the previously installed block in ~/.bashrc.
set -euo pipefail

BASHRC="$HOME/.bashrc"
START_MARK="# >>> harness-container aliases >>>"
END_MARK="# <<< harness-container aliases <<<"

touch "$BASHRC"

# Remove a block installed by this script (marked version)
sed -i "/^${START_MARK}\$/,/^${END_MARK}\$/d" "$BASHRC"
# Remove a block installed by older versions of this script (unmarked)
sed -i '/^# Shared Podman runner for AI coding agents$/,/^agy()      { _run_ai_agent agy "\$@"; }$/d' "$BASHRC"

cat << EOF >> "$BASHRC"
${START_MARK}
EOF

cat << 'EOF' >> "$BASHRC"
# Shared Podman runner for AI coding agents.
# Uses the published image by default; set HARNESS_IMAGE to override,
# e.g. HARNESS_IMAGE=localhost/ai-agents to use an image built with build.sh.
_run_ai_agent() {
  local cmd="$1"
  shift

  local image="${HARNESS_IMAGE:-docker.io/cyspiegel/harness-container:latest}"

  local target_dir="$(pwd)"
  if [ -n "$1" ] && [ -d "$1" ]; then
    target_dir="$(realpath "$1")"
    shift
    set -- . "$@"
  fi

  mkdir -p \
    "$HOME/.claude" \
    "$HOME/.codex" \
    "$HOME/.config/opencode" \
    "$HOME/.pi" \
    "$HOME/.gemini" \
    "$HOME/.config/gcloud"
  touch "$HOME/.claude.json"

  podman run -it --rm \
    --userns=keep-id:uid=1000,gid=1000 \
    -e ANTHROPIC_API_KEY \
    -e OPENAI_API_KEY \
    -e GEMINI_API_KEY \
    -e GOOGLE_CLOUD_PROJECT \
    -e GOOGLE_CLOUD_LOCATION \
    -v "$target_dir:/workspace:Z" \
    -v "$HOME/.claude:/home/node/.claude:Z" \
    -v "$HOME/.claude.json:/home/node/.claude.json:Z" \
    -v "$HOME/.codex:/home/node/.codex:Z" \
    -v "$HOME/.config/opencode:/home/node/.config/opencode:Z" \
    -v "$HOME/.pi:/home/node/.pi:Z" \
    -v "$HOME/.gemini:/home/node/.gemini:Z" \
    -v "$HOME/.config/gcloud:/home/node/.config/gcloud:Z" \
    "$image" "$cmd" "$@"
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

cat << EOF >> "$BASHRC"
${END_MARK}
EOF

echo "Installed harness-container aliases into $BASHRC."
echo "Run 'source ~/.bashrc' or open a new terminal to use them."
