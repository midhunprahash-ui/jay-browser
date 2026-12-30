#!/bin/zsh
# Checks the real filter lists, then heavy real sites with blocking on, signed out and muted. Uses the network.
set -e
cd "$(dirname "$0")/.."
swift build --product Jay 2>&1 | grep -E 'error:|Build of' | sort -u
home=$(mktemp -d); trap 'rm -rf "$home"' EXIT
JAY_HOME=$home/a .build/debug/Jay --measure-filters
JAY_HOME=$home/b .build/debug/Jay --try-sites
