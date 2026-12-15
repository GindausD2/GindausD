# Max Mac cursor preview

The Max menu bar opens a native control panel with Guide and Execute modes. The overlay uses the official glacier-blue asset from `Sources/SharedBrand`; the arrow tip sits at the center of its ring. The cursor overlay is a nonactivating, mouse-transparent AppKit panel. It appears only for an explicit Guide action and disappears after six seconds or when Stop is pressed.

- **Guide** offers **Point in 3 Seconds**. Place the mouse over the desired spot, and Max moves its marker there. With Accessibility permission, it asks macOS for the control under that point and outlines supported controls. Without permission or a usable control frame it points at the chosen spot. Guide uses accessibility roles and geometry only. It reads no control values and logs no screen coordinates.
- **Execute** can open Calculator or TextEdit. Review and explicitly approve the named app before Max asks macOS to open it. The approval is in-memory, single-use, and cleared when you stop or switch modes. Success means the matching application finished launching and remains running. Stop cancels Max's pending work and verification. macOS can still complete a launch it has already accepted.
- **Read a window** uses Apple's chooser and on-device text recognition. Enable **Keep reading the selected window** for refreshed text. Max takes successive snapshots roughly two seconds apart and clears the capture when you stop watching or close the sheet.
- **Speak** starts one on-device voice command. Try “read this window,” “find budget,” “open Calculator,” or “stop.” Speech ends after the command, on Stop Mic, or after a short timeout. The command uses the currently recognized text and macOS speech feedback. A spoken request to launch Calculator or TextEdit still requires approval.
- **Choose Calculator Digit** and **Choose TextEdit Target** prepare a single Accessibility action. For TextEdit, place an insertion caret in the document, enter the text to submit in Max, then use the countdown to select the document. Review the exact text in the approval. Max checks the target and caret again before inserting. For Calculator, Max reports the acknowledgement from macOS. Check the display for the actual result.

The menu bar panel uses Liquid Glass for approval on macOS 26 and the native regular material on macOS 14 and 15. Reduce Motion disables the marker transition and idle pulse. Max leaves the hardware pointer and keyboard untouched. Native SwiftUI and AppKit require no new dependencies, backend variables, or hosting.

## Verify locally

1. Use the existing [MacBook handoff](MAX_MAC_CODEX_HANDOFF.md) to generate the Xcode project. Select the `MaxMac` scheme, configure development signing, and run on **My Mac**. Leave the existing sandbox and signing entitlements in place.
2. From the repository root, run the geometry regression on macOS.

   ```sh
   max_cursor_test="$(mktemp -d)"
   xcrun swiftc ios-swift/Sources/MaxMac/CursorGeometry.swift \
     ios-swift/scripts/CursorGeometryRegression.swift -o "$max_cursor_test/max-cursor-test"
   "$max_cursor_test/max-cursor-test"
   ```

3. In the Max menu bar, choose Guide. Run the countdown and aim at a position in TextEdit. Confirm the actual pointer stays unchanged and that clicks pass through the overlay. Try with and without Accessibility permission. With permission granted, use a distinct standard button and confirm the outline matches the visible bounds. Check the left and upper displays if available, and verify the overlay clears on Stop or when the display arrangement changes. If the authorized signed build cannot access another app's control, record the exact capability result; keep the permissions and sandbox in place.
4. Switch to Execute. Test Cancel, approval, a mode change during approval, and an already-running app. Observe the actual app launching before recording success. Confirm that Stop prevents pending actions and clears Max's state. Test both light and dark and Reduce Motion, then capture a real recording or screenshot on the Mac.
5. Retest the existing window reader, Meeting Notes, and Thought capture. Keep the Qwen production/preview behavior and TestFlight gates unchanged.

## Verify speech and approved input

1. Enable **Keep reading the selected window**, choose TextEdit, and change its visible text. Verify the text refreshes, the stop control clears the capture, and selecting a different window requires the picker again.
2. Test **Speak** with microphone and Speech Recognition permitted and denied. Try “find” with both a matching and missing word, “read this window,” and a spoken app launch. Verify the visible transcript, spoken reply, and launch approval interaction. Verify the mic stops after the command, after closing, and on **Stop Mic**.
3. With Accessibility authorized, test a Calculator digit from the menu and insertion at a TextEdit caret. Check Cancel, repeat prevention, an expired approval, a changed caret, permission denial, and attempting another application. Observe the actual Calculator display and TextEdit result. Record when a signed sandboxed build cannot use Accessibility on the selected control.

The preview handles specific voice commands and visible text. General screen reasoning, continuous conversation, task sequences across arbitrary apps, audio-reactive animation, and remote commands still require implementation.
