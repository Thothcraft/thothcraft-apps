# Thoth Presence — desktop tray

Build the **Electron Edge** profile from this directory on Windows, macOS or Linux
(`pnpm dev:thothcraft` or the existing packaged Edge build process). The Swift
macOS app is not a second implementation of this interface.

- Click the tray glyph (or choose **Thoth quick panel** in its OS menu). On Linux,
  StatusNotifier support depends on the desktop environment; the existing in-app
  Thoth button opens the same utility panel, and the shortcut is a second fallback.
- Shortcut: `CommandOrControl+Shift+Space`; override with
  `OMI_THOTH_TRAY_SHORTCUT` at launch. If registration fails, the menu still works.
- The tray reports cognition, attention, microphone capture and connectivity by
  shape. The OS tooltip exposes counts, never task text. macOS template images
  use system tint; Windows/Linux use light/dark native PNG representations.
- Primary renderer owns the authenticated task/turn APIs; auxiliary renderer
  receives an in-memory projection over IPC. Requests are revalidated before
  approval. Keys and sign-in details remain in the full task/integration surface.
- Quiet mode mutes routine desktop notifications but not action-required ones.
  Mic pause only changes the continuous microphone preference, not other
  sensors or tasks. Full privacy settings remain in the application.
- Hold the mic button (or hold Space while focused), release to transcribe into the draft, then review before sending. Dictation uses the existing capture window, stops on panel dismissal, account change, disconnect or 30-second limit, and never sends the prompt automatically.
- Escape/blur dismisses the panel. Lock/suspend hides it; session changes clear
  the owner projection. Native positioning may be compositor-managed on Wayland.

## Manual acceptance
Run the same Edge commit on each OS; sign in to the same Brain. Open the tray,
ask a question, delegate a multi-stage task, review the exact waiting approval
and approve/decline, verify the stage in Tasks, disconnect/reconnect the Brain,
toggle quiet and microphone capture, switch owner, and lock/unlock. Verify the
tray icon, drag-free placement, and that locked-screen tooltips expose no task
titles. This feature adds no separate authentication client or elevated privileges.
