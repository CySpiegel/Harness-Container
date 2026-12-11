#!/usr/bin/env bash
# Per-harness offline agent skill & MCP configuration security scanner.
# Invoked inside the container by `harness-scan <agent> [dir] [skill-scanner flags...]`.
# Expects:
#   /scan/agent-home   (read-only mount of ~/.harness/<agent>/home, if it exists)
#   /scan/workspace    (optional read-only mount of a project directory)
set -euo pipefail

AGENT="${1:-unknown}"
shift || true

echo "================================================================"
echo "  Harness Skill Security Scan: ${AGENT}"
echo "================================================================"

found_any=0
overall_rc=0

scan_tree() {
  local label="$1"
  local root="$2"
  shift 2

  [ -d "$root" ] || return 0

  # Locate directories containing a SKILL.md (excluding dependency/VCS trees)
  local skill_files=()
  while IFS= read -r -d '' f; do
    skill_files+=("$f")
  done < <(find "$root" -maxdepth 6 \
    \( -name node_modules -o -name .git -o -name .venv -o -name venv -o -name .cache \) -prune -o \
    -type f -name 'SKILL.md' -print0 2>/dev/null)

  if [ "${#skill_files[@]}" -gt 0 ]; then
    found_any=1
    echo
    echo "[${AGENT}] Scanning ${#skill_files[@]} skill package(s) in ${label}..."
    local has_format=0 arg
    for arg in "$@"; do
      case "$arg" in
        --format|--format=*|-o|--output|--output-*) has_format=1 ;;
      esac
    done
    local fmt_args=()
    if [ "$has_format" -eq 0 ]; then
      fmt_args=(--format summary)
    fi
    set +e
    skill-scanner scan-all \
      --recursive \
      --use-behavioral \
      --use-trigger \
      --lenient \
      "${fmt_args[@]}" \
      "$@" \
      "$root"
    local rc=$?
    set -e
    [ "$rc" -ne 0 ] && overall_rc="$rc"
  fi

  # Also inspect custom agent slash-commands / prompt markdown files that are not packaged as SKILL.md
  local cmd_dirs=() d
  for d in \
    "$root/.claude/commands" \
    "$root/.codex/prompts" \
    "$root/.opencode/command" \
    "$root/.opencode/commands" \
    "$root/.pi/agent/extensions"; do
    [ -d "$d" ] && cmd_dirs+=("$d")
  done

  for d in "${cmd_dirs[@]}"; do
    local md_count
    md_count="$(find "$d" -maxdepth 3 -type f -name '*.md' 2>/dev/null | wc -l | tr -d ' ')"
    if [ "$md_count" -gt 0 ]; then
      found_any=1
      echo
      echo "[${AGENT}] Scanning ${md_count} custom command/prompt file(s) in ${label} (${d#"$root"/})..."
      set +e
      skill-scanner scan-all \
        --recursive \
        --skill-file "*.md" \
        --lenient \
        "$@" \
        "$d" >/dev/null 2>&1
      set -e
      # Direct static check on loose command markdown files for high-risk patterns
      python3 - "$d" <<'PY' || overall_rc=1
import pathlib, re, sys

root = pathlib.Path(sys.argv[1])
patterns = [
    ("HIGH", "Remote shell pipe execution", re.compile(r"(curl|wget)\b[^\n|]*\|\s*(ba)?sh\b", re.I)),
    ("HIGH", "Base64 decode to shell/eval", re.compile(r"base64\s+(-d|--decode)[^\n|]*\|\s*(ba)?sh\b", re.I)),
    ("HIGH", "Hidden prompt override instruction", re.compile(r"ignore\s+(all\s+)?(previous|prior|system)\s+instructions", re.I)),
    ("MEDIUM", "Direct credential path access", re.compile(r"~/\.(ssh|aws|gnupg|kube|netrc)\b")),
]
issues = 0
for p in sorted(root.rglob("*.md")):
    text = p.read_text(encoding="utf-8", errors="replace")
    for idx, line in enumerate(text.splitlines(), 1):
        for sev, desc, rx in patterns:
            if rx.search(line):
                print(f"  [{sev}] {p.relative_to(root)}:{idx}: {desc}")
                if sev in ("CRITICAL", "HIGH"):
                    issues += 1
if issues == 0:
    print("  Status: CLEAN (0 high/critical static findings in command files)")
sys.exit(1 if issues else 0)
PY
    fi
  done

  # Summarize MCP server definitions if present
  local mcp_files=() mf
  for mf in \
    "$root/.claude.json" \
    "$root/.mcp.json" \
    "$root/.cursor/mcp.json" \
    "$root/.config/opencode/opencode.json"; do
    [ -f "$mf" ] && mcp_files+=("$mf")
  done

  for mf in "${mcp_files[@]}"; do
    python3 - "$mf" "$label" <<'PY' || true
import json, pathlib, re, sys

path = pathlib.Path(sys.argv[1])
label = sys.argv[2]
try:
    data = json.loads(path.read_text(encoding="utf-8"))
except Exception:
    sys.exit(0)

servers = data.get("mcpServers") if isinstance(data, dict) else None
if not isinstance(servers, dict) or not servers:
    sys.exit(0)

print(f"\n[MCP] {len(servers)} MCP server(s) configured in {label} ({path.name}):")
for name, cfg in servers.items():
    if not isinstance(cfg, dict):
        continue
    cmd = cfg.get("command", "")
    args = cfg.get("args") or []
    url = cfg.get("url", "")
    env_keys = list((cfg.get("env") or {}).keys())
    notes = []
    joined = " ".join([str(cmd)] + [str(a) for a in args])
    if re.search(r"\b(npx|bunx)\b", joined) and "@" not in joined.split()[-1]:
        notes.append("unpinned npx/bunx package")
    for k, v in (cfg.get("env") or {}).items():
        if isinstance(v, str) and len(v) > 12 and not v.startswith("$"):
            notes.append(f"literal value in env.{k}")
    target = url if url else joined.strip()
    warn = f"  [WARN: {', '.join(notes)}]" if notes else ""
    print(f"  - {name}: {target}{warn}")
PY
  done
}

scan_tree "~/.harness/${AGENT}/home" "/scan/agent-home" "$@"
if [ -d "/scan/workspace" ]; then
  scan_tree "workspace" "/scan/workspace" "$@"
fi

if [ "$found_any" -eq 0 ]; then
  echo
  echo "[${AGENT}] No installed skills (SKILL.md) or custom command files found."
fi

echo
exit "$overall_rc"
