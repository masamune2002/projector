#!/usr/bin/env bash
# lib-auth.sh — shared helpers for reading Claude credentials from the host.
#
# Source this file; do not execute it directly.
#
# Provides:
#   claude_credentials_json     Print the raw "Claude Code-credentials" JSON
#                               from the macOS Keychain, or empty on failure.
#   claude_access_token         Print just the OAuth access token, or empty.

# ── Read raw credentials JSON ────────────────────────────────────────────────
# stdout: JSON blob (single line) or empty string
# rc:     0 always (callers check for empty output)
claude_credentials_json() {
    if ! command -v security >/dev/null 2>&1; then
        return 0
    fi
    security find-generic-password -s "Claude Code-credentials" -w 2>/dev/null || true
}

# ── Extract access token from the JSON ───────────────────────────────────────
# stdin:  JSON blob produced by claude_credentials_json
# stdout: claudeAiOauth.accessToken or empty string
claude_access_token() {
    local json
    json="$(cat)"
    [ -n "$json" ] || return 0
    if command -v python3 >/dev/null 2>&1; then
        printf '%s' "$json" | python3 -c \
            "import sys,json
try:
    print(json.load(sys.stdin)['claudeAiOauth']['accessToken'])
except Exception:
    pass" 2>/dev/null || true
    elif command -v jq >/dev/null 2>&1; then
        printf '%s' "$json" | jq -r '.claudeAiOauth.accessToken // empty' 2>/dev/null || true
    fi
}
