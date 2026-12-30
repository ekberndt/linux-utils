#!/bin/bash
set -euo pipefail

# Merge opencode/config.jsonc into $OPENCODE_CONFIG_DIR/opencode.jsonc and link
# the OpenCode plugins under $OPENCODE_CONFIG_DIR/plugins/. OpenCode allows
# every tool unless a rule says otherwise and rejects Claude's rule syntax, so
# its file carries the deny rules of agents/permissions.json, rewritten by hand
# in OpenCode's format, plus its own `gh pr` denies, blocked-provider policies,
# and OpenRouter ZDR-only routing preferences. Honors DRY_RUN and
# OPENCODE_CONFIG_DIR.

# shellcheck source=lib.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

TARGET="${OPENCODE_CONFIG_DIR:-$HOME/.config/opencode}"

inject_config opencode/config.jsonc "$TARGET/opencode.jsonc"
apply_link "$REPO_ROOT/opencode/plugins/block-models.js" "$TARGET/plugins/block-models.js"
