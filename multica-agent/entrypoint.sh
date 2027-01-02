#!/bin/bash
set -euo pipefail

if [ -z "${MULTICA_TOKEN:-}" ]; then
  echo 1>&2 "error: missing MULTICA_TOKEN environment variable"
  exit 1
fi

# The daemon only reads the token saved by `multica login`, never MULTICA_TOKEN.
# Piped on stdin so the token does not show up in the process list.
# MULTICA_SERVER_URL / MULTICA_APP_URL (if set) point it at a self-hosted server.
printf '%s\n' "$MULTICA_TOKEN" | multica login --token

# Keep the token out of the agent tasks' environment.
unset MULTICA_TOKEN

exec multica daemon start --foreground "$@"
