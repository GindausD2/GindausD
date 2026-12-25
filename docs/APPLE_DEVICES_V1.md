# Max V1 on Apple devices

The Max iOS target keeps the current chat and access flow. Wide windows place the same live chat beside **Your Space → Thoughts** based on available width. Narrow windows open Thoughts from the chat's plus menu. The MaxWatch and MaxMac schemes are native companions for thought capture and playback. They run without an iPhone nearby and use iCloud to share thoughts after opt-in. They do not include the managed chat or the V1 subscription checkout.

## Signing and iCloud

- Enable CloudKit on the iOS, Mac and independent Watch App IDs in the same developer team. Associate all three with `iCloud.com.gindausd.max` and refresh signing profiles. Use signed builds for iCloud and microphone testing.
- Use the six type definitions in [Max.ckdb](../ios-swift/CloudKit/Max.ckdb). On a Mac with an authorized CloudKit management session, run `python3 ios-swift/scripts/cloudkit_development.py` to preview additions. Add `--apply` to import them into development and verify the export. The script preserves existing definitions and stops on conflicting fields. It cannot publish to production. Never import the fragment by itself.
- Test on signed devices with sample content. Sync a thought to another device, check account isolation, transfer an iPad snapshot and a skill, confirm Mac presence and cancel a pending Watch request. Verify deletion behavior and check the [privacy policy](https://max-ai-legal.vercel.app/privacy) before release. After testing, review the schema difference in CloudKit Console before promoting the additions for TestFlight.
- On iPhone/iPad, cross-device sync is available for a signed-in Max account. The first synced Max account links the private iCloud inbox. The companions use the Apple Account on the device. Enable **Sync with iCloud** in each app. Offline recordings remain on their original device, and a fresh sync runs when the app next becomes active.
- Keep this branch out of production until the account deletion policy covers the private iCloud thought records and all companion installations. A user can remove Max's iCloud data through their Apple Account settings. The existing Max account deletion endpoint does not remove this independent iCloud data.

## Build for internal TestFlight

Use a Mac with Xcode 27.1 or newer, XcodeGen, and an Xcode account on the Max Apple Developer team. Register the app IDs and embedded extension IDs as needed. The three apps share the iCloud container above. They have distinct bundle IDs in this branch.

| Archive command | Bundle ID | App Store Connect record |
| --- | --- | --- |
| `bash ios-swift/scripts/archive-beta.sh ios` | `com.gindausd.max` | Existing iOS Max record, for iPhone and iPad |
| `bash ios-swift/scripts/archive-beta.sh watchos` | `com.gindausd.max.watch` | Watch-only build with the `com.gindausd.max.watch.capture` extension |
| `bash ios-swift/scripts/archive-beta.sh macos` | `com.gindausd.max.mac` | Separate macOS app record for this bundle ID |

From the branch root, set up the public iOS beta configuration. If you already have a local `Public.xcconfig`, preserve your settings and use the beta endpoint from the template.

```sh
cp -n ios-swift/Configuration/Public.beta.example.xcconfig ios-swift/Configuration/Public.xcconfig
export MAX_APPLE_TEAM_ID=YOURTEAMID
export MAX_BUILD_NUMBER=12
bash ios-swift/scripts/archive-beta.sh ios
```

Replace the example build number with an unused positive integer for the corresponding app and marketing version. Set the app-specific privacy policy in the local configuration. The script validates the selected app, build number, embedded extensions, and iOS beta endpoint, then checks the archive signature. Archives are stored under `ios-swift/build/internal-beta`.

Open the requested archive in Xcode Organizer. Choose **Distribute App → TestFlight Internal Only**, then add the processed build to the intended internal test group in App Store Connect. For independent Watch or Mac testing, repeat with the corresponding scheme and app record. [Apple’s internal TestFlight guide](https://developer.apple.com/help/app-store-connect/test-a-beta-version/add-internal-testers)

Before distributing, use a signed development build to verify CloudKit and promote the tested schema to the CloudKit production environment so a TestFlight installation can access it. [Apple’s CloudKit schema guide](https://developer.apple.com/documentation/cloudkit/deploying-an-icloud-container-s-schema)

On the original iPhone, first check that a fresh demo can send and receive one regular chat message. If it reports that OpenAI data sharing must be reviewed, verify that the TestFlight build and its beta backend agree on the consent flow before treating chat as ready. The Apple-device archive does not certify that live beta path.

## Archive for TestFlight and App Review

The shared TestFlight and App Store build uses `ios-swift/project-app-store.yml` for version 1.0.6. This configuration embeds MaxWatch and its capture complication in the iOS app. The watch can still run independently. The regular development project keeps its watch-only scheme.

Use a fresh checkout on a Mac with Xcode 27.1 or newer, XcodeGen, and the Max team signed in to Xcode. Confirm the next build number in App Store Connect before uploading. Build 42 follows build 41. Check the production API, privacy policy and any local OAuth settings in `ios-swift/Configuration/Public.xcconfig`. The upload command copies the public production template only if that file is absent. It preserves any existing file.

To archive, verify and upload to App Store Connect, run this command once from the repository root.

```bash
bash ios-swift/scripts/upload-app-store.sh 42
```

To stop after signing and verification, prepare the production configuration first and run `MAX_APPLE_TEAM_ID=56ZT72AZ82 MAX_BUILD_NUMBER=42 bash ios-swift/scripts/archive-beta.sh ios-app-store` instead. Existing archives are never overwritten. If an upload is interrupted, check for a processing build first. Xcode Organizer can upload the verified archive under `ios-swift/build/app-store` using **TestFlight & App Store**.

The GitHub packaging job checks an unsigned device archive. Only the signing Mac uploads. Verify processing and test the signed build in TestFlight before attaching it to the matching App Store draft and submitting for review. [Apple’s distribution guide](https://developer.apple.com/documentation/xcode/distributing-your-app-for-beta-testing-and-releases)

## Device acceptance

Use Xcode 27.1 or newer for the full iPhone Duo display and the Duo simulator in Device Hub. The existing Xcode 26 GitHub workflow checks compatibility with the older SDK. It cannot validate Duo screen transitions.

1. iPhone Duo: start typing in chat on the outer screen. Open, narrow in multitasking, and fold back. The same chat draft must remain. Check chat, text scaling, VoiceOver, microphone and demo badge on both displays.
2. Watch: add the **Save a thought** complication to a supported watch face. Tap it and verify it opens the editor, then tap **Record thought**. Repeat with the phone disconnected. Record and save a thought, quit, reopen, and replay. Reconnect, sync, and verify the same thought on iPhone, iPad and Mac. Repeated sync must not create duplicates. Verify that a second Max account on iPhone cannot load the linked iCloud inbox.
3. iPhone/iPad: allow alarms, schedule a near-term alarm from a saved thought, and confirm it rings with Max backgrounded. Reopen the same thought and verify **Manage alarm** can cancel it. Repeat for reminders and verify sign-out cancels alerts from the former account. Repeat with permission denied and verify the UI reports the error. A regular reminder is a local notification. Mac and Watch companions currently support local reminders rather than scheduling iPhone alarms remotely.
4. HomePod: with Max installed and access configured on a companion iPhone/iPad, try the **Save a thought** shortcut, answer the prompt, and look for the result in Thoughts. Check the locked-device behavior and any authentication handoff. HomePod does not run a separately installed Max app. This shortcut captures text and does not schedule HomePod alarms.
