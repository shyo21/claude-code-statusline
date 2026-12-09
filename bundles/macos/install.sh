#!/bin/bash
# Installs this folder's status line on this Mac, or updates an earlier install. HANDOFF.md says
# when to run it and what to do when it stops. `bash install.sh --help` lists the options.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# Without Apple's Command Line Tools, /usr/bin/python3 only offers to install them.
if ! python3 -c 'import sys; sys.exit(sys.version_info < (3, 9))' 2> /dev/null; then
    echo "STOP: python3 3.9 or later is missing (Apple's Command Line Tools)"
    echo "NEXT: ask the person to run \`xcode-select --install\` and finish its dialog, then run again"
    exit 2
fi
exec python3 "$here/install.py" "$@"
