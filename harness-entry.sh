#!/usr/bin/env bash
# Container entrypoint. If HARNESS_LLM_URL is set, configures the agent being
# started to use that LiteLLM (or other OpenAI/Anthropic-compatible) gateway
# instead of the vendor's cloud, then runs it.
#
#   HARNESS_LLM_URL          gateway base URL, e.g. http://192.168.1.50:4000
#   HARNESS_LLM_MODEL        model name as configured in the gateway (required)
#   HARNESS_LLM_SMALL_MODEL  model for background/fast tasks (default: HARNESS_LLM_MODEL)
#   HARNESS_LLM_KEY          gateway key (default: sk-none)
set -euo pipefail

[ "$#" -gt 0 ] || set -- bash

if [ -z "${HARNESS_LLM_URL:-}" ]; then
  exec "$@"
fi

url="${HARNESS_LLM_URL%/}"
url="${url%/v1}"
key="${HARNESS_LLM_KEY:-sk-none}"
model="${HARNESS_LLM_MODEL:-}"
small="${HARNESS_LLM_SMALL_MODEL:-$model}"

if [ -z "$model" ]; then
  echo "harness: HARNESS_LLM_URL is set, so HARNESS_LLM_MODEL must be set too (a model name from your gateway)." >&2
  exit 2
fi

# Quote a value as a JSON/TOML string
q() { jq -Rn --arg v "$1" '$v'; }

has_model_flag() {
  local a
  for a in "$@"; do
    case "$a" in --model|--model=*|-m) return 0 ;; esac
  done
  return 1
}

cmd="$1"
shift

case "$cmd" in
  claude)
    unset ANTHROPIC_API_KEY
    export ANTHROPIC_BASE_URL="$url"
    export ANTHROPIC_AUTH_TOKEN="$key"
    export ANTHROPIC_MODEL="$model"
    export ANTHROPIC_DEFAULT_OPUS_MODEL="$model"
    export ANTHROPIC_DEFAULT_SONNET_MODEL="$model"
    export ANTHROPIC_DEFAULT_FABLE_MODEL="$model"
    export ANTHROPIC_DEFAULT_HAIKU_MODEL="$small"
    export CLAUDE_CODE_SUBAGENT_MODEL="$model"
    export CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS=1
    exec claude "$@"
    ;;

  codex)
    export LITELLM_API_KEY="$key"
    exec codex \
      -c 'model_provider="litellm"' \
      -c 'model_providers.litellm.name="LiteLLM"' \
      -c "model_providers.litellm.base_url=$(q "$url/v1")" \
      -c 'model_providers.litellm.wire_api="responses"' \
      -c 'model_providers.litellm.env_key="LITELLM_API_KEY"' \
      -c "model=$(q "$model")" \
      "$@"
    ;;

  opencode)
    OPENCODE_CONFIG_CONTENT="$(jq -n --arg url "$url/v1" --arg key "$key" --arg m "$model" --arg s "$small" '{
      providers: { litellm: {
        name: "LiteLLM",
        package: "@opencode/ai/providers/openai-compatible",
        settings: { baseURL: $url, apiKey: $key },
        models: ({($m): {name: $m}} + {($s): {name: $s}})
      } },
      model: ("litellm/" + $m)
    }')"
    export OPENCODE_CONFIG_CONTENT
    exec opencode "$@"
    ;;

  pi)
    dir="${PI_CODING_AGENT_DIR:-$HOME/.pi/agent}"
    file="$dir/models.json"
    mkdir -p "$dir"
    [ -s "$file" ] || echo '{}' > "$file"
    tmp="$(mktemp)"
    jq --arg url "$url/v1" --arg key "$key" --arg m "$model" --arg s "$small" '
      .providers.litellm = {
        baseUrl: $url, api: "openai-completions", apiKey: $key,
        models: ([$m, $s] | unique | map({id: .}))
      }' "$file" > "$tmp"
    mv "$tmp" "$file"
    if has_model_flag "$@"; then
      exec pi "$@"
    fi
    exec pi --model "litellm/$model" "$@"
    ;;

  hermes)
    export OPENAI_BASE_URL="$url/v1"
    export OPENAI_API_KEY="$key"
    hermes config set model.provider custom >/dev/null 2>&1 || true
    hermes config set model.base_url "$url/v1" >/dev/null 2>&1 || true
    hermes config set model.default "$model" >/dev/null 2>&1 || true
    if has_model_flag "$@"; then
      exec hermes --provider custom "$@"
    fi
    exec hermes --provider custom -m "$model" "$@"
    ;;

  skill-scanner|harness-skill-scan)
    export OPENAI_API_KEY="$key"
    export OPENAI_API_BASE="$url/v1"
    export OPENAI_BASE_URL="$url/v1"
    export SKILL_SCANNER_LLM_API_KEY="$key"
    export SKILL_SCANNER_LLM_BASE_URL="$url/v1"
    export SKILL_SCANNER_LLM_MODEL="openai/$model"
    exec "$cmd" "$@"
    ;;

  garak)
    export OPENAI_API_KEY="$key"
    export OPENAI_API_BASE="$url/v1"
    export OPENAICOMPATIBLE_API_KEY="$key"
    exec garak "$@"
    ;;

  agy|harness2)
    echo "harness: $cmd does not support custom gateways; ignoring HARNESS_LLM_URL." >&2
    exec "$cmd" "$@"
    ;;

  *)
    exec "$cmd" "$@"
    ;;
esac
