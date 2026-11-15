# Dynamic Island Notifications (fork only)

Enable the plugin's switch and grant Accessibility through the standard permission card. The switch defaults to off and remains local to this Mac. An active built-in display with a camera housing is required; external-only and closed-lid setups keep native banners.

The plugin observes newly created NotificationCenter AX groups, validates their containing window, and moves that window off-screen before presenting its own non-activating card. It never changes notification preferences, reads the notification database, or closes temporary banners. macOS still applies Focus, notification styles and preview privacy before creating a banner.

Temporary cards expire after five visible seconds, pausing on hover or while the MacTools hover panel is visible. Persistent cards wait for dismissal. Cards enter a FIFO queue, with a waiting count. Cards do not take keyboard focus from the front app. Click to invoke the native Show action; a known app is the fallback when the native element has expired. Hover to reveal the close button; persistent dismissal invokes Close only on the hidden alert. Accessibility exposes Open and Dismiss actions. Reduce Motion skips the springs, and each newly presented card announces once.

The plugin resolves app identity only from explicit AX metadata matching an installed application. If macOS provides none, it displays title and body alone. Native temporary AX elements may expire before a hovered or queued card is clicked; an exact-item action is then unavailable, and app activation is possible only when identity was exposed.

Disabling, deactivation, loss of the built-in screen, and normal app termination restore surviving hidden persistent windows to their original positions, using the built-in display’s normal origin when first encountering an already stranded window. Deactivation and normal termination complete restoration synchronously, with a 0.05-second timeout per AX operation. Forced termination cannot run cleanup. Recovery errors are logged without notification text. Unknown windows or failed structural reads are left untouched.

The reusable spring model, surface geometry, path and mask view are in `Sources/PluginSupport/NotchMorphSurface.swift`. Only the host's header placement remains in `NotchMenuBarPanel.swift`. The plugin's `project.yml` adds the shared file to its core target; public PluginKit types are unchanged.

## Manual acceptance

Use a separately built fork without installing it over an existing app. No live AX test or permission grant is part of automated validation.

- With the switch off, denied permission, or only external displays active, confirm native banners are unchanged and no card appears.
- Enable on a notched MacBook. Test temporary banners, private previews, disabled Desktop notifications and Focus. Check for flashes/ghosts and retained Notification Centre history.
- While typing in another app, hover a card and use its close button; confirm keyboard focus stays in that app. Hover a temporary card beyond five seconds; leave and confirm expiry resumes. Click a fresh card and verify the exact item opens; repeat after native AX expiry and check the documented fallback.
- Test persistent alerts: close the island card, then confirm native dismissal. Disable, unload, quit normally, and close the lid with an alert queued/current; confirm surviving native alerts return on-screen.
- Send several notifications, including repeated temporary banners after expiry. Confirm FIFO/count and no duplicate or skipped cards. Open the hover panel first, then send notifications; cards should wait. Open the hover panel while a card is visible; it should resume afterward without repeating the announcement.
- Test NotificationCenter restart, sleep/wake, display changes, native history opening, and AX failures. No unrelated system window should move.
- Check narrow/wide notches, light/dark appearance, long title/body, English/Chinese and runtime language changes. Verify Reduce Motion, VoiceOver actions, one announcement per card, and close-button hit testing.
