#!/bin/bash
# Run from a project checkout. Keep stdout outside the disposable root.
set -euo pipefail
cd "$(dirname "$0")/../../../.."
mode=${1:-smoke}
case "$mode" in
  doctor|smoke|full) ;;
  *) echo "usage: $0 [doctor|smoke|full]" >&2; exit 2 ;;
esac
test "$(uname -s)" = Darwin && test "$(uname -m)" = arm64 || exit 2
for tool in swiftc xcrun codesign sips ffmpeg ffprobe cwebp; do command -v "$tool"; done
if [[ $mode == full ]]; then
  command -v soffice || test -x /Applications/LibreOffice.app/Contents/MacOS/soffice
fi
test -x ./build.sh && test -s Resources/fonts.conf || exit 2
swiftc --version
git rev-parse --short HEAD
git status --short
if [[ $mode == doctor ]]; then exit 0; fi

root=$(mktemp -d "${TMPDIR:-/tmp}/totori-verify.XXXXXXXX")
root=$(cd "$root" && pwd -P)
trap 'rm -rf -- "$root"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
export TOTORI_OUTPUT_APP="$root/Totori.app" TOTORI_CHECKS=1
unset TOTORI_RUNTIME_DIR TOTORI_LIBREOFFICE_APP
./build.sh
codesign --verify --deep --strict "$TOTORI_OUTPUT_APP"
bin="$TOTORI_OUTPUT_APP/Contents/MacOS/Totori"
export TOTORI_TEST_ROOT="$root" CFFIXED_USER_HOME="$root/home" HOME="$root/home" TMPDIR="$root/tmp"
mkdir "$HOME" "$TMPDIR" "$root/input" "$root/out"
cp Resources/menubar.png "$root/input/样本 A.png"
cp Resources/menubar@2x.png "$root/input/样本 B.png"
printf 'existing' > "$root/out/样本 A.jpg"
run() { echo "==> $*"; "$bin" "$@"; }
run --bench-batch "$root/input" jpg "$root/out"
test "$(cat "$root/out/样本 A.jpg")" = existing
for name in '样本 A 2' '样本 B'; do
  sips -g format -g pixelWidth -g pixelHeight "$root/out/$name.jpg" | tee "$root/info"
  grep -q 'format: jpeg' "$root/info"
  grep -Eq "pixelWidth: [1-9][0-9]*" "$root/info"
  grep -Eq "pixelHeight: [1-9][0-9]*" "$root/info"
done
run --properties
if [[ $mode == full ]]; then
  for flag in menu-mode favorites favorite-preview fan-safety interactions task-options recent-tasks workflow \
      output-summary conversion-impact comparison-batch shelf-enhancements theme assets paw paw-tick shelf-ui comparison-ui iteration; do
    run "--probe-$flag"
  done
  run --selftest
  run --probe-document-pdf
fi
echo "PASS verify-totori $mode"
