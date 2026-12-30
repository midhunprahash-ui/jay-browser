#!/bin/zsh
# Has Jay write pictures of its own windows into docs/screenshots.
set -e
cd "$(dirname "$0")/.."
swift build --product Jay 2>&1 | grep -E 'error:|Build of' | sort -u
home=$(mktemp -d); trap 'rm -rf "$home"' EXIT
JAY_HOME=$home JAY_SHOTS=$PWD/docs/screenshots .build/debug/Jay --shots
