#!/bin/zsh
# Builds Jay and runs the self-test in a throwaway folder. Pass "release" to test the release build.
set -e
cd "$(dirname "$0")/.."
config=${1:-debug}
swift build -c $config --product Jay 2>&1 | grep -E 'error:|Build of' | sort -u || true
bin=$(swift build -c $config --show-bin-path)/Jay
[[ $bin -nt Sources/Jay/Harness.swift ]] || { echo "build failed"; exit 1; }
home=$(mktemp -d)
trap 'rm -rf "$home"' EXIT
failed=0
JAY_HOME=$home $bin --self-test 2>&1 || failed=1
JAY_HOME=$home $bin --self-test-relaunch 2>&1 || failed=1
JAY_HOME=$home/extensions $bin --test-extensions 2>&1 || failed=1
exit $failed
