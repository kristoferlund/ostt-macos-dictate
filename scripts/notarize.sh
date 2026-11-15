#!/bin/bash
# Used for the app ZIP and the final signed DMG. Never treat Invalid as success.
set -euo pipefail
file=${1:?usage: notarize.sh <zip-or-dmg>}
: "${NOTARY_KEYCHAIN_PROFILE:?Set a notarytool keychain profile}"
arguments=(--keychain-profile "$NOTARY_KEYCHAIN_PROFILE")
if [[ ${NOTARY_KEYCHAIN_PATH:-} ]]; then
  arguments+=(--keychain "$NOTARY_KEYCHAIN_PATH")
fi
result="$file.notary.json"
submission_status=0
xcrun notarytool submit "$file" "${arguments[@]}" --wait --output-format json > "$result" || submission_status=$?
if ! status=$(plutil -extract status raw -o - "$result"); then
  echo "Notarization failed without a status. See $result and the notarytool error above." >&2
  exit 1
fi
if [[ $status != Accepted || $submission_status != 0 ]]; then
  if id=$(plutil -extract id raw -o - "$result"); then
    xcrun notarytool log "$id" "${arguments[@]}" "$file.notary-log.json"
  fi
  echo "Apple did not accept $file. See $file.notary-log.json." >&2
  exit 1
fi
