#!/usr/bin/env bash
# Saves the Apple sign-in that notarize.sh uses. Run this first, then copy an app-specific password: nothing to type or paste.
# Usage: save_apple_signin.sh <Apple ID email> <team ID>
set -uo pipefail
[ $# -eq 2 ] || { echo "Usage: $0 <Apple ID email> <team ID>" >&2; exit 1; }
echo "Waiting. Now copy the app-specific password from account.apple.com (signed in as $1)."
tried=""
for _ in $(seq 1 900); do
  p="$(pbpaste 2>/dev/null | tr -d '[:space:]')"
  if [[ "$p" =~ ^[a-z]{4}(-[a-z]{4}){3}$ && "$p" != "$tried" ]]; then
    tried="$p"
    echo "Got a password. Checking it with Apple..."
    if xcrun notarytool store-credentials "${NOTARY_PROFILE:-opengm}" --apple-id "$1" --team-id "$2" --password "$p" >/dev/null 2>&1; then
      printf '' | pbcopy
      echo "Saved. You're done, and the password is off your clipboard."
      exit 0
    fi
    echo "Apple refused that one. Make a new password while signed in as $1, then copy it. Still waiting..."
  fi
  sleep 1
done
echo "Stopped after 15 minutes. Run it again when you're ready."
exit 1
