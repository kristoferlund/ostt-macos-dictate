#!/bin/bash
# Portable contract tests. Real Mach-O, signing and audio checks run on macOS CI.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
temporary=$(mktemp -d)
trap 'rm -rf "$temporary"' EXIT
mkdir -p "$temporary/tools" "$temporary/Test App.app/Contents/MacOS" "$temporary/Test App.app/Contents/Helpers"
app="$temporary/Test App.app"

cat > "$temporary/tools/xcrun" <<'EOF'
#!/bin/bash
set -euo pipefail
if [[ $1 == lipo && ${3:-} == -verify_arch ]]; then
  [[ $# == 5 && $4 == arm64 && $5 == x86_64 ]] || exit 1
  exit "${FAKE_ARCH_EXIT:-0}"
fi
case "$1 $2" in
  'lipo -create') cp "$3" "${@: -1}" ;;
  'notarytool submit')
    printf '{"id":"submission","status":"%s"}\n' "${FAKE_NOTARY_STATUS:-Accepted}"
    exit "${FAKE_NOTARY_EXIT:-0}" ;;
  'notarytool log') printf '{}\n' > "${@: -1}" ;;
  *) echo "Unexpected xcrun call: $*" >&2; exit 1 ;;
esac
EOF
cat > "$temporary/tools/otool" <<'EOF'
#!/bin/bash
if [[ $1 == -L ]]; then
  printf '%s:\n\t%s (compatibility version 1.0.0)\n' "$2" "${FAKE_LIBRARY:-/usr/lib/libSystem.B.dylib}"
elif [[ ${FAKE_LEGACY:-0} == 1 ]]; then
  printf 'cmd LC_VERSION_MIN_MACOSX\nversion %s\n' "${FAKE_MINOS:-15.0}"
else
  printf 'cmd LC_BUILD_VERSION\nminos %s\n' "${FAKE_MINOS:-15.0}"
fi
EOF
cat > "$temporary/tools/plutil" <<'EOF'
#!/bin/bash
case "$2" in
  status) printf '%s\n' "${FAKE_NOTARY_STATUS:-Accepted}" ;;
  id) printf 'submission\n' ;;
  *) exit 1 ;;
esac
EOF
cat > "$app/Contents/Helpers/ostt" <<'EOF'
#!/bin/bash
printf 'ostt 0.0.35\n'
EOF
cat > "$app/Contents/Helpers/ffmpeg" <<'EOF'
#!/bin/bash
if [[ $1 == -version ]]; then
  printf 'ffmpeg test stub\n'
else
  /bin/dd if=/dev/zero of="${@: -1}" bs=4800 count=1 2>/dev/null
fi
EOF
cp "$app/Contents/Helpers/ostt" "$app/Contents/MacOS/OSTTDictation"
chmod +x "$temporary/tools/"* "$app/Contents/Helpers/"* "$app/Contents/MacOS/OSTTDictation"
export PATH="$temporary/tools:$PATH"

expect_failure() {
  if "$@" > "$temporary/failure.log" 2>&1; then
    echo "Expected failure: $*" >&2
    exit 1
  fi
}

bash "$root/scripts/verify-bundle.sh" "$app" > /dev/null
FAKE_LEGACY=1 FAKE_MINOS=10.12 bash "$root/scripts/verify-bundle.sh" "$app" > /dev/null
expect_failure env FAKE_LIBRARY=/opt/homebrew/lib/libssl.dylib bash "$root/scripts/verify-bundle.sh" "$app"
expect_failure env FAKE_LIBRARY=@rpath/libmissing.dylib bash "$root/scripts/verify-bundle.sh" "$app"
expect_failure env FAKE_MINOS=16.0 bash "$root/scripts/verify-bundle.sh" "$app"
expect_failure env FAKE_MINOS=15.1 bash "$root/scripts/verify-bundle.sh" "$app"
expect_failure env FAKE_ARCH_EXIT=1 bash "$root/scripts/verify-bundle.sh" "$app"
chmod -x "$app/Contents/Helpers/ffmpeg"
expect_failure bash "$root/scripts/verify-bundle.sh" "$app"

export NOTARY_KEYCHAIN_PROFILE=test
bash "$root/scripts/notarize.sh" "$temporary/test.dmg"
expect_failure env FAKE_NOTARY_STATUS=Invalid bash "$root/scripts/notarize.sh" "$temporary/test.dmg"
[[ -f "$temporary/test.dmg.notary-log.json" ]] || { echo 'Missing notarization diagnostic log' >&2; exit 1; }
expect_failure env FAKE_NOTARY_EXIT=1 bash "$root/scripts/notarize.sh" "$temporary/test.dmg"

# Exercise the complete credential-free packaging path in an isolated project.
# Only macOS commands and runtime preparation are stubbed, not build-app.sh.
fixture="$temporary/project"
mkdir -p "$fixture/scripts" "$fixture/Resources" "$temporary/swift-bin"
cp "$root/scripts/build-app.sh" "$root/scripts/verify-bundle.sh" "$fixture/scripts/"
cp "$root/Resources/Info.plist" "$fixture/Resources/"
touch "$fixture/Resources/AppIcon.png"
chmod +x "$app/Contents/Helpers/ffmpeg"
cp "$app/Contents/MacOS/OSTTDictation" "$temporary/swift-bin/OSTTDictation"
cat > "$fixture/scripts/prepare-runtime.sh" <<'EOF'
#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$root/.runtime/bin" "$root/.runtime/ThirdParty"
cp "$TEST_HELPERS/ostt" "$TEST_HELPERS/ffmpeg" "$root/.runtime/bin/"
EOF
cat > "$temporary/tools/swift" <<'EOF'
#!/bin/bash
printf '%s\n' "$TEST_SWIFT_BIN"
EOF
cat > "$temporary/tools/codesign" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$TEST_CODESIGN_LOG"
EOF
for command in sips iconutil hdiutil; do
  cat > "$temporary/tools/$command" <<'EOF'
#!/bin/bash
touch "${@: -1}"
EOF
done
chmod +x "$temporary/tools/"*
env -u DEVELOPER_ID_APPLICATION -u SIGNING_KEY -u SIGNING_CERT \
  -u NOTARIZE -u NOTARY_KEYCHAIN_PROFILE -u NOTARY_KEYCHAIN_PATH \
  TEST_HELPERS="$app/Contents/Helpers" TEST_SWIFT_BIN="$temporary/swift-bin" \
  TEST_CODESIGN_LOG="$temporary/codesign.log" \
  bash "$fixture/scripts/build-app.sh" test > "$temporary/build.log"
[[ -f "$fixture/build/OSTT-Dictation-test.dmg" ]] || { echo 'Credential-free build did not produce a DMG' >&2; exit 1; }
grep -q -- '--force --sign -' "$temporary/codesign.log"

source "$root/scripts/runtime-versions.env"
for checksum in "$OSTT_ARM64_SHA256" "$OSTT_X86_64_SHA256" "$FFMPEG_SHA256"; do
  [[ $checksum =~ ^[a-f0-9]{64}$ ]] || { echo 'Invalid runtime checksum pin' >&2; exit 1; }
done
echo 'Packaging contracts passed (macOS commands stubbed; not a native runtime test).'
