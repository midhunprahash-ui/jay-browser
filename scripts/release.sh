#!/bin/zsh
# Makes the two files a GitHub release needs, dist/Jay.zip and dist/Jay.zip.sha256, and puts the
# checksum in the Homebrew cask. It uploads nothing.
set -e
cd "$(dirname "$0")/.."
scripts/build-app.sh
version=$(plutil -extract version raw -o - package.json)
rm -rf dist; mkdir dist
ditto -c -k --keepParent --norsrc build/Jay.app dist/Jay.zip
(cd dist && shasum -a 256 Jay.zip > Jay.zip.sha256)
sum=$(cut -d' ' -f1 dist/Jay.zip.sha256)
sed -i '' -E "s/^  version .*/  version \"$version\"/; s/^  sha256 .*/  sha256 \"$sum\"/" Casks/jay-browser.rb
echo "dist/Jay.zip for v$version, $(du -h dist/Jay.zip | cut -f1 | tr -d ' '), sha256 $sum"
