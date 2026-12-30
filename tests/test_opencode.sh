#!/bin/bash
set -uo pipefail

# shellcheck source=lib.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT

# Validate opencode/config.jsonc uses OpenCode V2 keys, enforces OpenRouter
# ZDR-only routing and blocked provider lists, denies the signed-out free tier,
# and stays aligned with agents/permissions.json.
python3 - "$ROOT" <<'PY'
import json
import sys
from pathlib import Path

root = Path(sys.argv[1])
cfg = json.loads((root / "opencode/config.jsonc").read_text())
claude_perms = json.loads((root / "agents/permissions.json").read_text())

assert cfg.get("$schema") == "https://opencode.ai/config.json", "missing V2 schema"
for deprecated in ("permission", "provider", "disabled_providers", "enabled_providers"):
    assert deprecated not in cfg, f"deprecated V1 key present: {deprecated}"

openrouter = cfg["providers"]["openrouter"]["body"]["provider"]
assert openrouter["zdr"] is True, "OpenRouter ZDR must be enabled"
assert openrouter["data_collection"] == "deny", "OpenRouter data_collection must be deny"
ignored = set(openrouter["ignore"])
for slug in ("alibaba", "antdigital", "baidu", "deepseek", "minimax", "moonshotai", "novita", "seed", "siliconflow", "stepfun", "streamlake", "tencent", "xiaomi", "z-ai"):
    assert slug in ignored, f"missing blocked OpenRouter provider: {slug}"

policies = {(p["action"], p["resource"], p["effect"]) for p in cfg["policies"]}
assert ("integration.use", "opencode", "deny") in policies, "signed-out opencode free tier must be denied"
for resource in ("*-cn", "alibaba", "alibaba-*", "deepseek", "deepseek-*", "minimax", "moonshotai", "novita-*", "siliconflow", "stepfun", "tencent-*", "volcengine", "xiaomi", "zai", "zhipuai"):
    assert ("provider.use", resource, "deny") in policies, f"missing provider deny policy: {resource}"

claude_shell = {
    rule[5:-1]
    for rule in claude_perms["permissions"]["deny"]
    if rule.startswith("Bash(") and rule.endswith(")")
}
opencode_shell = {
    rule["resource"]
    for rule in cfg["permissions"]
    if rule["action"] == "shell" and rule["effect"] == "deny"
}
missing_shell = claude_shell - opencode_shell
assert not missing_shell, f"shell denies missing from opencode/config.jsonc: {sorted(missing_shell)}"
PY
assert_eq "opencode/config.jsonc satisfies V2 schema, ZDR, policy, and permission checks" "$?" "0"

# Config sync: dry-run makes no changes; real sync merges user keys, links the
# plugin, and is idempotent.
mkdir -p "$tmp/home/.config/opencode"
cat > "$tmp/home/.config/opencode/opencode.jsonc" <<'JSON'
{
  "model": "openrouter/anthropic/claude-sonnet-5.5"
}
JSON

DRY_RUN=true HOME="$tmp/home" bash "$ROOT/installers/config/opencode.sh" >/dev/null
assert_not_contains "dry-run leaves existing opencode config untouched" \
    "$(< "$tmp/home/.config/opencode/opencode.jsonc")" '"zdr": true'
assert_eq "dry-run does not link OpenCode plugin" \
    "$(test -e "$tmp/home/.config/opencode/plugins/block-models.js" && echo exists || echo missing)" \
    "missing"

HOME="$tmp/home" bash "$ROOT/installers/config/opencode.sh" >/dev/null
merged="$(< "$tmp/home/.config/opencode/opencode.jsonc")"
assert_contains "sync preserves user-only keys" "$merged" '"model": "openrouter/anthropic/claude-sonnet-5.5"'
assert_contains "sync injects OpenRouter ZDR setting" "$merged" '"zdr": true'
assert_contains "sync injects provider policies" "$merged" '"action": "provider.use"'
assert_eq "sync symlinks model filter plugin" \
    "$(readlink "$tmp/home/.config/opencode/plugins/block-models.js")" \
    "$ROOT/opencode/plugins/block-models.js"

second="$(HOME="$tmp/home" bash "$ROOT/installers/config/opencode.sh")"
assert_contains "second sync reports config already current" "$second" "already current:"
assert_contains "second sync reports plugin already linked" "$second" "already linked:"

# Unit-test the plugin's filter logic directly whenever node is available.
if command -v node >/dev/null 2>&1; then
    node - "$ROOT/opencode/plugins/block-models.js" <<'JS'
const fs = require("fs");
const src = fs
  .readFileSync(process.argv[2], "utf8")
  .replace(/^import\s+\{[^}]*\}\s+from\s+["']@opencode\/plugin["'];?\s*$/m, "")
  .replace(/export\s+default\s+Plugin\.define\(/, "return (");

const def = new Function(src)();
if (def.id !== "local.block-models") {
  throw new Error(`unexpected plugin id: ${def.id}`);
}

const initial = [
  { providerID: "openrouter", id: "anthropic/claude-sonnet-5.5" },
  { providerID: "openrouter", id: "openai/gpt-6.3-astra" },
  { providerID: "openrouter", id: "google/gemini-4-neon" },
  { providerID: "openrouter", id: "x-ai/grok-4.7" },
  { providerID: "openrouter", id: "mistralai/mistral-large-4-0" },
  { providerID: "openrouter", id: "deepseek/deepseek-v3.2" },
  { providerID: "openrouter", id: "~deepseek/deepseek-pro-latest" },
  { providerID: "openrouter", id: "qwen/qwen3-coder" },
  { providerID: "openrouter", id: "moonshotai/kimi-k2.5" },
  { providerID: "openrouter", id: "~moonshotai/kimi-latest" },
  { providerID: "openrouter", id: "z-ai/glm-5" },
  { providerID: "openrouter", id: "~z-ai/glm-latest" },
  { providerID: "openrouter", id: "minimax/minimax-m2.5" },
  { providerID: "openrouter", id: "baidu/ernie-5.5-flash-preview" },
  { providerID: "openrouter", id: "bytedance-seed/seed-2.0" },
  { providerID: "openrouter", id: "inclusionai/ling-3.2-flash" },
  { providerID: "openrouter", id: "tencent/hunyuan-t1" },
  { providerID: "openrouter", id: "stepfun/step-3.5-flash" },
  { providerID: "openrouter", id: "xiaomi/mimo-v2.6" },
  { providerID: "openrouter", id: "nex-agi/nex-ic" },
  { providerID: "openrouter", id: "openrouter/auto" },
  { providerID: "openrouter", id: "openrouter/free" },
  { providerID: "openrouter", id: "tngtech/deepseek-r1t2-chimera" },
  { providerID: "opencode", id: "deepseek-v4.1-flash-free" },
  { providerID: "opencode", id: "hy4-flash-free" },
  { providerID: "opencode", id: "mimo-v2.6-flash-free" },
];

const kept = new Map(initial.map((m) => [`${m.providerID}/${m.id}`, m]));
let transformFn;
const ctx = {
  model: {
    async transform(fn) {
      transformFn = fn;
    },
  },
};

Promise.resolve(def.setup(ctx)).then(() => {
  transformFn({
    list: () => Array.from(kept.values()),
    remove: (providerID, id) => kept.delete(`${providerID}/${id}`),
  });
  const remaining = Array.from(kept.keys()).sort();
  const expected = [
    "openrouter/anthropic/claude-sonnet-5.5",
    "openrouter/google/gemini-4-neon",
    "openrouter/mistralai/mistral-large-4-0",
    "openrouter/openai/gpt-6.3-astra",
    "openrouter/x-ai/grok-4.7",
  ];
  if (JSON.stringify(remaining) !== JSON.stringify(expected)) {
    throw new Error(`unexpected remaining models: ${JSON.stringify(remaining)}`);
  }
});
JS
    assert_eq "plugin removes blocked models and OpenRouter auto-routers" "$?" "0"
fi

test_result
