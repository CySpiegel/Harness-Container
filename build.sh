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

echo "Building harness-container:local with $RUNTIME..."
exec "$RUNTIME" build -t harness-container:local -f "$SCRIPT_DIR/Containerfile" "${EXTRA_ARGS[@]}" "$SCRIPT_DIR"
