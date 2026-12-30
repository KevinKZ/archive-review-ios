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
# Initialize Photos on the newly booted simulator before requesting library access.
xcrun simctl addmedia "$device" Tests/restore-fixture.mov
bundle=local.videoarchive.review
xcrun simctl install "$device" "$RUNNER_TEMP/RestoreSimulator/Build/Products/Debug-iphonesimulator/ArchiveReview.app"
container=$(xcrun simctl get_app_container "$device" "$bundle" data)
diagnose() {
  container=$(xcrun simctl get_app_container "$device" "$bundle" data)
  ls -laR "$container/Documents" || true
  xcrun simctl spawn "$device" log show --last 5m --predicate 'subsystem == "local.videoarchive.review" OR process == "ReportCrash" OR (process == "tccd" AND eventMessage CONTAINS[c] "local.videoarchive.review")' | tail -100 || true
  find "$HOME/Library/Logs/DiagnosticReports" -name 'ArchiveReview*.ips' -exec tail -c 32000 {} \; || true
}
trap diagnose ERR
digest=$(shasum -a 256 Tests/restore-fixture.mov | cut -d' ' -f1)
# XCTest can install the app again. Wait for the running receiver to advertise
# its inbox in the current container before simulating the Windows USB sender.
stage_fixtures() {
  for i in {1..180}; do
    container=$(xcrun simctl get_app_container "$device" "$bundle" data 2>/dev/null || true)
    inbox="$container/Documents/Restore Inbox"
    if [[ -n "$container" && -f "$inbox/hidden-restores-v1" && -f "$inbox/favorite-restores-v1" ]]; then
      job="$inbox/$digest"
      mkdir -p "$job" "$job.hidden"
      touch "$job.hidden/favorite-v1"
      cp Tests/restore-fixture.mov "$job/restore-fixture.partial"
      cp Tests/restore-fixture.mov "$job.hidden/hidden-fixture.partial"
      mv "$job/restore-fixture.partial" "$job/restore-fixture.mov"
      mv "$job.hidden/hidden-fixture.partial" "$job.hidden/hidden-fixture.mov"
      # Legacy queued files must remain inert until Windows authorizes each job.
      sleep 4
      test ! -e "$job/imported.receipt" && test ! -e "$job.hidden/imported.receipt" || return 1
      for folder in "$job" "$job.hidden"; do
        printf '{"job":"%s","request":"%s"}' "$(basename "$folder")" "$(uuidgen)" > "$folder/import.partial"
        mv "$folder/import.partial" "$folder/import-now.json"
      done
      for attempt in {1..100}; do
        if [[ -s "$job/imported.receipt" && -s "$job.hidden/imported.receipt" ]]; then
          python3 Tests/check-commands.py "$container/Documents/Photos Commands v1" "$job"
          return $?
        fi
        sleep 1
      done
      return 1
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
  test "$(sqlite3 -readonly "$photos" "SELECT ZFAVORITE FROM $table WHERE ZUUID = '$asset_id' COLLATE NOCASE")" = "$expected"
done
echo "PhotoKit preserved the Favorite marker and the legacy unmarked import."
normal_uuid=$(cut -d/ -f1 "$job/imported.receipt")
test "$(sqlite3 -readonly "$photos" "SELECT count(*) FROM $table WHERE ZUUID = '$normal_uuid' COLLATE NOCASE AND ZTRASHEDSTATE > 0")" = "1"
echo "The synthetic USB deletion moved the selected video to Recently Deleted."
echo "PhotoKit committed the restore and consumed the verified source."
