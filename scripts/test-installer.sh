#!/bin/zsh
# Tries the installer against a fake release server on this Mac, in throwaway folders. Needs dist/ from scripts/release.sh.
cd "$(dirname "$0")/.."
[[ -f dist/Jay.zip ]] || { echo "run scripts/release.sh first"; exit 1; }
t=$(cd $(mktemp -d) && pwd -P); mkdir -p $t/www/good $t/www/bad $t/home $t/apps
port=59873; failed=0
cp dist/Jay.zip dist/Jay.zip.sha256 $t/www/good; cp dist/Jay.zip.sha256 $t/www/bad; (cat dist/Jay.zip; echo x) > $t/www/bad/Jay.zip
python3 -m http.server $port --bind 127.0.0.1 -d $t/www >/dev/null 2>&1 & server=$!
trap 'kill $server; [[ -n $jay ]] && kill -9 $jay 2>/dev/null; rm -rf $t' EXIT
sleep 1
run() { out=$(HOME=$t/home JAY_RELEASE_URL=${url:-http://127.0.0.1:$port/good} ${js:-node} bin/jay-browser.mjs "$@" 2>&1); code=$? }
check() { if eval "$2"; then echo "ok    $1"; else echo "FAIL  $1  [$code] $out"; failed=1; fi }
app=$t/apps/Jay.app

run --help;                            check "help" '[[ $code == 0 && $out == *uninstall* ]]'
run --bogus;                           check "unknown option is refused" '[[ $code == 1 ]]'
url=http://127.0.0.1:$port/bad run --dir $t/apps --no-open
                                       check "wrong checksum installs nothing" '[[ $code == 1 && $out == *checksum* && -z $(ls -A $t/apps) ]]'
url=http://127.0.0.1:$port/none run --dir $t/apps --no-open
                                       check "no release yet is said plainly" '[[ $code == 1 && $out == *"no Jay release"* ]]'
url=http://example.com run --dir $t/apps --no-open
                                       check "plain HTTP is refused" '[[ $code == 1 && $out == *HTTPS* ]]'
run --dir $t/apps --no-open;           check "fresh install" '[[ $code == 0 && $out == *Installed* ]] && codesign --verify --deep --strict $app'
check "nothing left beside it" '[[ $(ls -A $t/apps) == Jay.app ]]'
check "not quarantined" '! xattr -p com.apple.quarantine $app >/dev/null 2>&1'

JAY_HOME=$t/data $app/Contents/MacOS/Jay >/dev/null 2>&1 & jay=$!
sleep 3
run --dir $t/apps --no-open;           check "update quits the running Jay first" '[[ $code == 0 && $out == *"to quit"* && $out == *Updated* ]] && ! kill -0 $jay 2>/dev/null'
jay=
check "its session was saved" '[[ -s $t/data/session.plist ]]'
check "the update left one app" '[[ $(ls -A $t/apps) == Jay.app ]]'

mkdir -p "$t/home/Library/Application Support/Jay" $t/home/Library/WebKit/io.github.midhunprahash-ui.jay $t/home/Library/WebKit/other
run uninstall --dir $t/apps;           check "uninstall keeps the memory" '[[ $code == 0 && ! -e $app && -d "$t/home/Library/Application Support/Jay" ]]'
run uninstall --dir $t/apps --delete-data
                                       check "--delete-data removes it and only it" '[[ $code == 0 && ! -e "$t/home/Library/Application Support/Jay" && ! -e $t/home/Library/WebKit/io.github.midhunprahash-ui.jay && -d $t/home/Library/WebKit/other ]]'
mkdir -p $app/Contents; plutil -create xml1 $app/Contents/Info.plist; plutil -insert CFBundleIdentifier -string com.other.jay $app/Contents/Info.plist
run --dir $t/apps --no-open;           check "another app called Jay is left alone" '[[ $code == 1 && $out == *"different app"* && -e $app ]]'
run uninstall --dir $t/apps;           check "and is not uninstalled" '[[ $code == 1 && -e $app ]]'
rm -rf $app
out=$(node -e "Object.defineProperty(process,'platform',{value:'linux'});import('$PWD/bin/jay-browser.mjs')" 2>&1); code=$?
                                       check "refuses off the Mac" '[[ $code == 1 && $out == *"Mac app"* ]]'
if which bun >/dev/null; then js=bun run --dir $t/apps --no-open; check "works with bun" '[[ $code == 0 && -d $app ]]'; else echo "skip  bun is not here"; fi
exit $failed
