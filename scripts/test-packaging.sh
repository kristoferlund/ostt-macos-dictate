#!/bin/bash
# Portable contract tests. Real Mach-O and signing checks run on macOS CI.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
temporary=$(mktemp -d)
trap 'rm -rf "$temporary"' EXIT
mkdir -p "$temporary/tools" "$temporary/Test App.app/Contents/MacOS"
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
[[ $1 == -arch && $2 == all ]] || exit 1
shift 2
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
touch "$app/Contents/MacOS/OSTTDictation"
mkdir -p "$app/Contents/Frameworks/MediaRemoteAdapter.framework" "$app/Contents/Resources"
touch "$app/Contents/Frameworks/MediaRemoteAdapter.framework/MediaRemoteAdapter" \
  "$app/Contents/Resources/mediaremote-adapter.pl"
chmod +x "$temporary/tools/"* "$app/Contents/MacOS/OSTTDictation"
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
mkdir -p "$app/Contents/Helpers"
touch "$app/Contents/Helpers/ostt"
expect_failure bash "$root/scripts/verify-bundle.sh" "$app"

export NOTARY_KEYCHAIN_PROFILE=test
bash "$root/scripts/notarize.sh" "$temporary/test.dmg"
expect_failure env FAKE_NOTARY_STATUS=Invalid bash "$root/scripts/notarize.sh" "$temporary/test.dmg"
[[ -f "$temporary/test.dmg.notary-log.json" ]] || { echo 'Missing notarization diagnostic log' >&2; exit 1; }
expect_failure env FAKE_NOTARY_EXIT=1 bash "$root/scripts/notarize.sh" "$temporary/test.dmg"

# Exercise the complete credential-free packaging path in an isolated project.
# Only macOS commands are stubbed, not build-app.sh.
fixture="$temporary/project"
mkdir -p "$fixture/scripts" "$fixture/Resources" "$temporary/swift-bin" \
  "$temporary/adapter/MediaRemoteAdapter.framework"
touch "$temporary/adapter/MediaRemoteAdapter.framework/MediaRemoteAdapter" \
  "$temporary/adapter/mediaremote-adapter.pl" "$temporary/adapter/LICENSE"
cp "$root/scripts/build-app.sh" "$root/scripts/verify-bundle.sh" "$fixture/scripts/"
cp "$root/Resources/Info.plist" "$fixture/Resources/"
touch "$fixture/Resources/AppIcon.png"
cp "$app/Contents/MacOS/OSTTDictation" "$temporary/swift-bin/OSTTDictation"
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
  TEST_SWIFT_BIN="$temporary/swift-bin" ADAPTER_PREBUILT="$temporary/adapter" \
  TEST_CODESIGN_LOG="$temporary/codesign.log" \
  bash "$fixture/scripts/build-app.sh" test > "$temporary/build.log"
[[ -f "$fixture/build/OSTT-Dictation-test.dmg" ]] || { echo 'Credential-free build did not produce a DMG' >&2; exit 1; }
grep -q -- '--force --sign -' "$temporary/codesign.log"

echo 'Packaging contracts passed (macOS commands stubbed; not a native runtime test).'
