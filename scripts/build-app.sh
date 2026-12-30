#!/bin/zsh
# Makes build/Jay.app, a release build for Apple silicon and Intel with an ad-hoc signature.
# "scripts/build-app.sh native" builds for this Mac only, which is faster.
set -e
cd "$(dirname "$0")/.."
version=$(plutil -extract version raw -o - package.json)
mac=$(uname -m)
archs=(arm64 x86_64); [[ $1 == native ]] && archs=($mac)
app=build/Jay.app
bins=()
for a in $archs; do
  # Each processor has its own build folder: they share no files that could go stale.
  dir=.build; [[ $a != $mac ]] && dir=.build/other
  log=$(swift build -c release --product Jay --triple $a-apple-macosx15.0 --scratch-path $dir 2>&1) || { print -r -- $log | grep -E 'error' ; echo "$a build failed"; exit 1; }
  bins+=$(swift build -c release --triple $a-apple-macosx15.0 --scratch-path $dir --show-bin-path)/Jay
done
rm -rf $app; mkdir -p $app/Contents/MacOS $app/Contents/Resources
lipo -create $bins -output $app/Contents/MacOS/Jay
strip -x $app/Contents/MacOS/Jay 2>/dev/null
set=$(mktemp -d)/Jay.iconset; mkdir $set
${bins[$archs[(i)$mac]]} --write-icon $set
iconutil -c icns $set -o $app/Contents/Resources/Jay.icns
rm -rf $(dirname $set)
sed "s/VERSION/$version/" scripts/Info.plist > $app/Contents/Info.plist
plutil -lint -s $app/Contents/Info.plist
codesign --force --sign - $app
codesign --verify --deep --strict $app
echo "$app $version, $(lipo -archs $app/Contents/MacOS/Jay), $(du -sh $app | cut -f1 | tr -d ' ')"
