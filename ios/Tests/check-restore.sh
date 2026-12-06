#!/bin/bash
set -euo pipefail
# A fresh simulator library contains only the synthetic green test clip.
device=$(xcrun simctl list devices available --json | python3 -c '
import json, sys
print(next(d["udid"] for runtime, devices in json.load(sys.stdin)["devices"].items()
           if "iOS-" in runtime for d in devices if "iPhone" in d["name"]))')
xcrun simctl boot "$device" &
boot=$!
xcodebuild -project ArchiveReview.xcodeproj -scheme ArchiveReview -configuration Debug \
  -destination "id=$device" -derivedDataPath "$RUNNER_TEMP/RestoreSimulator" build-for-testing >/dev/null
wait "$boot"
xcrun simctl bootstatus "$device" -b
bundle=local.videoarchive.review
xcrun simctl install "$device" "$RUNNER_TEMP/RestoreSimulator/Build/Products/Debug-iphonesimulator/ArchiveReview.app"
xcrun simctl privacy "$device" grant photos "$bundle"
container=$(xcrun simctl get_app_container "$device" "$bundle" data)
trap 'container=$(xcrun simctl get_app_container "$device" "$bundle" data); ls -laR "$container/Documents" || true; xcrun simctl spawn "$device" log show --last 4m --predicate "subsystem == \"local.videoarchive.review\"" | tail -40 || true' ERR
digest=$(shasum -a 256 Tests/restore-fixture.mov | cut -d' ' -f1)
# XCTest can install the app again. Wait for the running receiver to advertise
# its inbox in the current container before simulating the Windows USB sender.
stage_fixtures() {
  local last_container=""
  for i in {1..180}; do
    container=$(xcrun simctl get_app_container "$device" "$bundle" data 2>/dev/null || true)
    if [[ -n "$container" && "$last_container" != "$container" ]]; then
      xcrun simctl privacy "$device" grant photos "$bundle"
      last_container="$container"
    fi
    inbox="$container/Documents/Restore Inbox"
    if [[ -n "$container" && -f "$inbox/hidden-restores-v1" ]]; then
      job="$inbox/$digest"
      mkdir -p "$job" "$job.hidden"
      cp Tests/restore-fixture.mov "$job/restore-fixture.partial"
      cp Tests/restore-fixture.mov "$job.hidden/hidden-fixture.partial"
      mv "$job/restore-fixture.partial" "$job/restore-fixture.mov"
      mv "$job.hidden/hidden-fixture.partial" "$job.hidden/hidden-fixture.mov"
      return 0
    fi
    sleep 2
  done
  return 1
}
stage_fixtures &
sender=$!
xcodebuild -project ArchiveReview.xcodeproj -scheme ArchiveReview -configuration Debug \
  -destination "id=$device" -derivedDataPath "$RUNNER_TEMP/RestoreSimulator" \
  -parallel-testing-enabled NO test-without-building
wait "$sender"
container=$(xcrun simctl get_app_container "$device" "$bundle" data)
job="$container/Documents/Restore Inbox/$digest"
test -s "$job/imported.receipt"
test ! -e "$job/restore-fixture.mov"
test -s "$job.hidden/imported.receipt"
test ! -e "$job.hidden/hidden-fixture.mov"
photos="$HOME/Library/Developer/CoreSimulator/Devices/$device/data/Media/PhotoData/Photos.sqlite"
for expected in 0 1; do
  source="$job"
  if [[ "$expected" == 1 ]]; then source="$job.hidden"; fi
  asset_id=$(cut -d/ -f1 "$source/imported.receipt")
  [[ "$asset_id" =~ ^[[:xdigit:]-]+$ ]]
  table=$(sqlite3 -readonly "$photos" "SELECT name FROM sqlite_master WHERE name IN ('ZASSET','ZGENERICASSET') ORDER BY name LIMIT 1")
  test -n "$table"
  test "$(sqlite3 -readonly "$photos" "SELECT ZHIDDEN FROM $table WHERE ZUUID = '$asset_id' COLLATE NOCASE")" = "$expected"
done
echo "PhotoKit committed the restore and consumed the verified source."
