#!/usr/bin/env bash
# Developers only. The app ships the generated stylesheet so it needs no Node or CDN.
set -eu
cd "$(dirname "$0")/.."
if [ -n "${TAILWINDCSS:-}" ]; then
  cli=("$TAILWINDCSS")
else
  cli=(npx --yes tailwindcss@3.4.19)
fi
"${cli[@]}" --content './templates/*.html,./static/*.js' --minify -o static/utilities.css
