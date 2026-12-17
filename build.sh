#!/usr/bin/env bash
# Builds the harness container image locally as harness-container:local.
# Uses Podman if installed, falling back to Docker (or asks if both are present).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RUNTIME="${HARNESS_RUNTIME:-}"
EXTRA_ARGS=()

while [ "$#" -gt 0 ]; do
  case "$1" in
    --podman) RUNTIME="podman"; shift ;;
    --docker) RUNTIME="docker"; shift ;;
    -h|--help)
      echo "Usage: ./build.sh [--podman|--docker] [extra build args...]"
      exit 0
      ;;
    *) EXTRA_ARGS+=("$1"); shift ;;
  esac
done

if [ -z "$RUNTIME" ]; then
  has_podman=0; command -v podman >/dev/null 2>&1 && has_podman=1
  has_docker=0; command -v docker >/dev/null 2>&1 && has_docker=1

  if [ "$has_podman" -eq 1 ] && [ "$has_docker" -eq 1 ]; then
    if [ -t 0 ]; then
      printf "Both Podman and Docker are installed. Build with [1] podman (default) or [2] docker? "
      read -r choice
      case "$choice" in
        2|docker|Docker) RUNTIME="docker" ;;
        *) RUNTIME="podman" ;;
      esac
    else
      RUNTIME="podman"
    fi
  elif [ "$has_podman" -eq 1 ]; then
    RUNTIME="podman"
  elif [ "$has_docker" -eq 1 ]; then
    RUNTIME="docker"
  else
    echo "Error: neither podman nor docker was found in PATH." >&2
    exit 1
  fi
fi

if ! command -v "$RUNTIME" >/dev/null 2>&1; then
  echo "Error: requested runtime '$RUNTIME' is not installed." >&2
  exit 1
fi

before_id=""
if [ "$RUNTIME" = "podman" ]; then
  before_id="$("$RUNTIME" image inspect --format '{{.Id}}' harness-container:local 2>/dev/null || true)"
fi

echo "Building harness-container:local with $RUNTIME..."
"$RUNTIME" build -t harness-container:local -f "$SCRIPT_DIR/Containerfile" "${EXTRA_ARGS[@]}" "$SCRIPT_DIR"

# Pre-warm rootless Podman's one-time --userns=keep-id layer copy so the first
# agent invocation starts immediately instead of pausing silently.
if [ "$RUNTIME" = "podman" ]; then
  rt_info="$("$RUNTIME" info --format '{{.Host.Security.Rootless}}|{{if .Store.GraphStatus}}{{index .Store.GraphStatus "Supports shifting"}}{{end}}' 2>/dev/null || true)"
  case "$rt_info" in
    true\|true) ;;
    true\|*)
      after_id="$("$RUNTIME" image inspect --format '{{.Id}}' harness-container:local 2>/dev/null || true)"
      stamp="$HOME/.harness/.podman-keepid-warmed"
      if [ -n "$after_id" ] && { [ "$after_id" != "$before_id" ] || ! grep -Fxq "$after_id" "$stamp" 2>/dev/null; }; then
        echo "Preparing rootless Podman user-namespace cache for harness-container:local (one-time per build)..."
        if cid="$("$RUNTIME" create --network=none --userns=keep-id:uid=1000,gid=1000 harness-container:local true)"; then
          "$RUNTIME" rm "$cid" >/dev/null 2>&1 || true
          mkdir -p "$HOME/.harness" && chmod 700 "$HOME/.harness"
          if [ -f "$stamp" ] && [ "$(wc -l < "$stamp" 2>/dev/null | tr -d ' ')" -ge 32 ]; then
            tail -n 15 "$stamp" > "${stamp}.tmp" && mv "${stamp}.tmp" "$stamp"
          fi
          if ! grep -Fxq "$after_id" "$stamp" 2>/dev/null; then
            printf '%s\n' "$after_id" >> "$stamp"
          fi
          echo "Rootless Podman cache ready."
        fi
      fi
      ;;
  esac
fi
