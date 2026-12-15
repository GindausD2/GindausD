# Max Mac cursor preview

The Max menu bar opens a native control panel with Guide and Execute modes. The overlay uses the official glacier-blue asset from `Sources/SharedBrand`; the arrow tip sits at the center of its ring. The cursor overlay is a nonactivating, mouse-transparent AppKit panel. It appears only for an explicit Guide action and disappears after six seconds or when Stop is pressed.

- **Guide** offers **Point in 3 Seconds**. Place the mouse over the desired spot, and Max moves its marker there. With Accessibility permission, it asks macOS for the control under that point and outlines supported controls. Without permission or a usable control frame it points at the chosen spot. Guide uses accessibility roles and geometry only. It reads no control values and logs no screen coordinates.
- **Execute** can open Calculator or TextEdit. Review and explicitly approve the named app before Max asks macOS to open it. The approval is in-memory, single-use, and cleared when you stop or switch modes. Success means the matching application finished launching and remains running. Stop cancels Max's pending work and verification. macOS can still complete a launch it has already accepted.
- **Read a window** remains in the main Max window and uses an Apple-controlled window picker with on-device text recognition.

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

This preview has no background screen recording or automatic keyboard/mouse input. Voice-driven tasks, live screen reasoning, remote commands, app-sandbox feasibility for broader control, Agent Connect, and audio-reactive speech are separate unverified deliverables.
