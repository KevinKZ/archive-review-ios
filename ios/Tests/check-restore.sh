#!/bin/bash
set -euo pipefail
# A fresh simulator library contains only the synthetic green test clip.
device=$(xcrun simctl list devices available --json | python3 -c '
import json, sys
print(next(d["udid"] for runtime, devices in json.load(sys.stdin)["devices"].items()
           if "iOS-" in runtime for d in devices if "iPhone" in d["name"]))')
xcrun simctl boot "$device"
xcrun simctl bootstatus "$device" -b
xcodebuild -project ArchiveReview.xcodeproj -scheme ArchiveReview -configuration Debug \
  -destination "id=$device" -derivedDataPath "$RUNNER_TEMP/RestoreSimulator" build >/dev/null
bundle=local.videoarchive.review
xcrun simctl install "$device" "$RUNNER_TEMP/RestoreSimulator/Build/Products/Debug-iphonesimulator/ArchiveReview.app"
xcrun simctl privacy "$device" grant photos "$bundle"
container=$(xcrun simctl get_app_container "$device" "$bundle" data)
trap 'ls -laR "$container/Documents" || true; xcrun simctl spawn "$device" log show --last 4m --predicate "subsystem == \"local.videoarchive.review\"" | tail -40 || true' ERR
mkdir -p "$container/Library/Preferences"
defaults write "$container/Library/Preferences/$bundle" automaticUSBRestores -bool YES
xcrun simctl launch "$device" "$bundle"
for i in {1..60}; do
  if [[ -d "$container/Documents/Restore Inbox" ]]; then break; fi
  sleep 1
done
test -d "$container/Documents/Restore Inbox"
digest=$(shasum -a 256 Tests/restore-fixture.mov | cut -d' ' -f1)
job="$container/Documents/Restore Inbox/$digest"
mkdir -p "$job"
cp Tests/restore-fixture.mov "$job/restore-fixture.partial"
sleep 6
test ! -e "$job/imported.receipt"
mv "$job/restore-fixture.partial" "$job/restore-fixture.mov"
for i in {1..90}; do
  if [[ -s "$job/imported.receipt" ]]; then break; fi
  sleep 2
done
test -s "$job/imported.receipt"
test ! -e "$job/restore-fixture.mov"
echo "PhotoKit committed the restore and consumed the verified source."
