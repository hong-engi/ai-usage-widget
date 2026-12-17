#!/bin/bash
set -euo pipefail

for variable in "${!CLAUDE@}" "${!ANTHROPIC@}"; do
    unset "$variable"
done
case "${0##*/}" in
    "Claude 1.command") ;;
    "Claude 2.command") export CLAUDE_CONFIG_DIR="$HOME/Library/Application Support/Claude 2/Code" ;;
    "Claude 3.command") export CLAUDE_CONFIG_DIR="$HOME/Library/Application Support/Claude 3/Code" ;;
    *) exit 2 ;;
esac
exec "$HOME/.local/bin/claude" auth login --claudeai
