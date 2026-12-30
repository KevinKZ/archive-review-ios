# Photo Shuttle for iPhone

Photo Shuttle 1.15 is the optional companion for Windows Preview 21. Windows copies accessible original and edited videos directly over USB. Open Photo Shuttle for on-demand exports, iCloud downloads, restoration and Photos removal confirmation.

## Upgrading from Archive Review

Photo Shuttle keeps the app identifier `local.videoarchive.review`, existing preferences and USB file formats. Use the same signing team and effective bundle ID as your installed app, including any sideloading suffix. Install over the existing app without uninstalling it. Check the ID under **Settings → Bundle ID**. Windows recognizes both names. The `ArchiveReview-` prefix on older and newly synced manifests is intentional for compatibility.

## Back up from Windows

Select videos once in Windows, choose **Back up selection**, review the group settings and per-video exceptions, then choose **Start backup**. Local extraction does not require the companion. When a job uses the companion, the phone can show transfer activity and results. If the connection is lost, reopen the same session in Windows and review unfinished work.

In **Settings**, iCloud downloads, USB restore and preserving Hidden membership default to on. Old capture requests are ignored by default. Enable **Prepare edits for older Windows apps** under Recovery tools only when using a previous client. It resets on quit. If an unverified temporary export disappears, Windows can request the same bytes again. Verified exports stay cleared. An explicit Windows restore issues a separate, expiring ticket for each job. Older queued files alone cannot start an import. Use **Recovery tools** for legacy manifest review, manual preparation, staging cleanup, replacement and Favorite repair.

## Show on iPhone (1.12)

Keep Photo Shuttle in the foreground on the unlocked phone. Choose **Show on iPhone** on one Windows video. Photo Shuttle resolves its Photos identifier and opens a search for videos on the capture day in the phone's current time zone. Pick the matching thumbnail. A successful handoff only means iOS accepted the search link. Search indexing, language, and iOS version can affect results. The Photos search URL is undocumented.

For the exact clip, return to Photo Shuttle and tap **View Windows selection**. Hidden videos, missing dates and declined links use the in-app preview directly. Previewing a cloud-only video may require an iCloud download. Bring Photo Shuttle back to the foreground before sending another command. Showing a video does not change the Photos library.

## Build for iPhone from Windows using GitHub Actions

Use a dedicated public repository for the contents of **Photo Shuttle 1.15 - hosted build.zip**. It contains the companion source, a synthetic test fixture, the XcodeGen project description, a guide, and a manually triggered workflow. Keep your Windows workspace, videos, real export manifests, and Apple signing credentials local.

1. Extract the ZIP into an empty folder. Commit its **.github** and **ios** folders to the root of the public repository's default branch. The workflow uses the standard **macos-15** runner, which has zero runner-minute cost for public repositories. Larger macOS runners incur charges even in public repositories. [GitHub Actions billing](https://docs.github.com/en/billing/concepts/product-billing/github-actions)
2. From Windows, open **Actions → Build Photo Shuttle for iPhone → Run workflow**. The hosted Mac uses its installed iOS SDK. It builds an unsigned device app and checks its architecture, Photos permission text, and file-sharing settings. The build needs no signing secrets. [GitHub's manual workflow guide](https://docs.github.com/en/actions/how-tos/manage-workflow-runs/manually-run-a-workflow)
3. In the completed run, download **PhotoShuttle-iPhone** from **Artifacts**. Unzip that download once to get **PhotoShuttle.ipa**. The workflow retains the unsigned IPA for seven days. Anyone signed into GitHub with read access can download it during that time. [GitHub artifact access](https://docs.github.com/en/actions/how-tos/manage-workflow-runs/download-workflow-artifacts)
4. On Windows, follow Sideloadly's current Windows prerequisites, connect and trust your unlocked iPhone, select the IPA, then sign and install it with your Apple Account. Enable Developer Mode and trust the developer on the phone if prompted. The signing tool handles enrollment/signing. Photo Shuttle itself uses the iPhone's Photos permission. A free account normally needs re-signing every seven days. [Sideloadly installation and signing FAQ](https://sideloadly.io/faq)
5. To iterate, commit companion changes, run the workflow again, and install the new IPA using the same signing account and bundle ID. Sending a new manifest to an installed build requires only the USB transfer below.

## Install with Xcode on a Mac

1. Copy **Photo Shuttle 1.15.zip** to a Mac with Xcode and unzip it. Open **Photo Shuttle.swiftpm** in Xcode. The deployment target is iOS 16 or later. Use an Xcode version that supports the iOS version on your phone.
2. Choose your signing team in the app settings. If Xcode asks for a unique bundle identifier, change `local.videoarchive.review` to your own. A personal Apple Account can sign a development build in Xcode.
3. Connect and unlock your iPhone, trust the Mac, choose the iPhone as the run destination, then press **Run**. Enable Developer Mode on the phone if prompted. After installation, use the app directly on the iPhone with your Windows exports. [Apple's device setup guide](https://developer.apple.com/documentation/xcode/running-your-app-on-simulated-or-physical-devices)

If you want to review the same synced library on your iPad, you can also try opening the unzipped **Photo Shuttle.swiftpm** in Swift Playground on the iPad, tapping **Run App**, then choosing a manifest in Files. The app compares the originals accessible on that iPad. [Apple's iPad playground guide](https://support.apple.com/guide/playgrounds-ipad/run-your-app-itc650868b1f/ipados)

## Review an older backup from Settings → Recovery tools

1. In the Windows archive app, choose **Open batch**. Keep the exported videos and companions on your PC. The iPhone needs only the batch's **manifest.json**.
2. Open **Settings → Recovery tools → Review an older backup** in Photo Shuttle on the unlocked, trusted iPhone. In Windows 1.4 or later, choose **Sync manifest with iPhone…** and pick the session's **manifest.json**. Windows checks for confirmed removals, updates the PC manifest, and sends a verified snapshot over USB. If prompted, enter the Bundle ID displayed on the phone. Tap **Open latest USB manifest** to review remaining videos.
   You can also drag **manifest.json** into **Apple Devices → Files → Photo Shuttle** and use the same button. [Apple Devices file sharing guide](https://support.apple.com/guide/devices-windows/transfer-files-between-your-devices-mchl4bd77d3a/windows)
3. Alternatively, use **Open PC manifest** to choose a JSON file already accessible in Files. You can rename manifests to distinguish batches when using the picker.

After Photos confirms a removal, Photo Shuttle saves a receipt and updates its session manifest. Previously confirmed videos appear under **Removed by Photos**. Choose **Sync manifest with iPhone…** again to record those removals on the PC. You can disconnect between reviews. Older companion versions kept deletion results only in memory. Unconfirmed requests and videos missing from Photos cannot establish a past deletion. A recorded removal is a historical event and remains recorded if you later recover or reimport the video.

## Restore exported videos into Photos

Keep Photo Shuttle open with **Import USB restores into Photos** enabled. Choose **Restore to iPhone** in Windows Preview 19 or later. Windows stages verified files and sends a job-specific authorization. After Photos commits the import, the companion records a receipt. For unprocessed or expired jobs, check Photos and the import status before requesting restore again. Earlier senders without import tickets cannot start new imports.

**Return originally hidden videos to Hidden** is on by default. Windows 1.2 and later records confirmed Hidden membership in the export manifest. Photo Shuttle applies that flag while creating the video in Photos. Turn the switch off before sending a restore to import those videos visibly. Older exports and videos with unknown membership import with normal visibility. For videos with a Hidden flag, use Photo Shuttle.

Open **Hidden** or **Recently Saved** in Photos to find the restored videos. The movie carries its embedded date and GPS tags. Automatic retry protection covers transfers through this queue. A previous manual save is a separate import.

## Review and confirm

1. Allow Photos access. Full access lets the app check for duplicates throughout the accessible library. With limited access it can compare only the videos you shared with it.
2. The app tries each same-name standalone original with downloads disabled and compares its byte count and SHA-256 to the PC export. If Photos explicitly requires network access, the row says so. Turn on **Allow downloads from iCloud on this device** and tap **Verify again** to allow a retry after a local read fails. Other failures show the underlying error and code. The phone handles downloads with its existing Photos account.
3. Each exported video shows either a verified match or the reason it was skipped. Incomplete export records, unreadable same-name originals, ambiguous matches, and read-only assets cannot be selected. Live Photo motion components and edited-only renditions cannot qualify as standalone originals.
4. Select the matches you want and tap **Review selection**. Tap a video to play, pause, or scrub through the current Photos version including edits. Go back to review the next video. To remove the selected items, tap **Move … to Recently Deleted** and respond to the iOS Photos confirmation. If an item changed or became unavailable since verification, the app asks for another scan.
5. For a first run, select one exported video, then open **Photos → Recently Deleted** to see the result. With iCloud Photos enabled, the removal syncs across devices. A Shared Library deletion affects its participants. Photos normally allows recovery for 30 days. [Apple's deletion and recovery guide](https://support.apple.com/guide/icloud/delete-and-recover-photos-and-videos-mm08b49040b5/icloud)

In **Review by status**, tap a count to expand its videos. Open **Verified matches** to select individual videos or all matches. Related filenames, edited renditions, and Live Photo components appear in their own group with the evidence Photos reported. A locked Hidden album can limit which originals Photos returns. [Apple’s documentation on hidden assets](https://developer.apple.com/documentation/photos/phasset/ishidden)

If you are over your iCloud storage limit, Apple says deleted items can be removed immediately. Check your iCloud storage before relying on Recently Deleted for recovery. The app reports when Photos accepts the removal. Check the album in Photos to confirm recovery is available. [Apple's storage guide](https://support.apple.com/en-us/108922)

The fingerprint covers the original media bytes. The manifest reports what the PC verified at export time. The phone cannot tell if the PC archive was later moved, damaged, or deleted. Check your archive before confirming, especially for videos with edits, adjusted dates or locations, or album membership that you want to restore.

## Development

The package contains the SwiftUI app, the PhotoKit adapter, and the manifest and matching logic in **ArchiveCore**. On Linux the package exposes ArchiveCore for testing without a device. From this directory run `swift test --package-path "Photo Shuttle.swiftpm"`. Use Xcode and a physical device to exercise Photos authorization, original-resource reads, and the system deletion prompt.
