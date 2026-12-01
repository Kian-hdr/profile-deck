#!/bin/bash
set -euo pipefail
status="${HOME}/Library/Application Support/Profile Deck/capability-status.json"
if [[ ! -r "$status" ]]; then
    echo 'Profile Deck has not published a capability report yet.' >&2
    exit 1
fi
exec /bin/cat "$status"
