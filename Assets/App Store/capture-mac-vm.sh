#!/bin/zsh
set -eu
exec "${0:A:h}/capture-mac.sh" "$@"
