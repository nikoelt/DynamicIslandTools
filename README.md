# Dynamic Island Tools

A personal build of [MacTools](https://github.com/mactools-app/MacTools) for the MacBook Pro with the camera island (macOS 27 or later). It turns the island into a place where things happen: notifications grow out of it, you reply to Messages and Claude from it, and three-finger drawings on the trackpad run actions with feedback at the island.

<p align="center">
  <img src="docs/dynamic-island-tools/images/card.png" width="48%" alt="A notification card growing out of the camera island">
  <img src="docs/dynamic-island-tools/images/notifications-list.png" width="40%" alt="The Notifications panel with a stack of notifications">
</p>

Everything MacTools does still works. This repo adds and changes the island features, and documents how they behave in daily use.

## What's added

| Feature | What it does | Guide |
| --- | --- | --- |
| **Island notifications** | macOS banners become cards that grow out of the camera island. Swipe, pull, click, reply, and keep a list of recent notifications. | [Island notifications](docs/dynamic-island-tools/island-notifications.md) |
| **Messages replies** | Reply from the card. The reply goes to the exact conversation Notification Centre showed, never one matched by name. | [Replies](docs/dynamic-island-tools/island-notifications.md#replying-to-messages) |
| **Mark as Read** | Pulling a Messages card open marks the message read, as Apple's own button does. | [Mark as Read](docs/dynamic-island-tools/island-notifications.md#mark-as-read) |
| **Claude chat cards** | When a Claude Code chat finishes while Claude is in the background, a card shows the reply and lets you answer it. | [Claude cards](docs/dynamic-island-tools/island-notifications.md#claude-chat-cards) |
| **Draw Gestures** | Draw a shape with three fingers on the trackpad to run an action, in all apps or just one. | [Draw Gestures](docs/dynamic-island-tools/draw-gestures.md) |
| **Island downloads** | Download progress beside the island, and a card when a download finishes. | [Getting started](docs/dynamic-island-tools/getting-started.md#island-downloads) |
| **Spotlight commands** | 16 Spotlight commands, each with its own icon: Quit App (Tab picks from your open apps), Low Power Mode, Restart, Dark Mode, Wi-Fi and more. | [Spotlight commands](docs/dynamic-island-tools/spotlight-commands.md) |
| **Island hover panel** | Rest the pointer on the island to open the MacTools panel. | [Hover panel](docs/plugins/notch-hover-panel.md) |

New here? Start with **[Getting started](docs/dynamic-island-tools/getting-started.md)**: build it, grant permissions, and turn the features on.

Quick reference: **[Gestures cheat sheet](docs/dynamic-island-tools/gestures.md)**.

<p align="center"><img src="docs/dynamic-island-tools/images/draw-gesture.svg" width="80%" alt="Drawing a gesture with three fingers while the island shows the shape and its action"></p>

## Requirements

- A MacBook Pro with the camera island, on macOS 27 or later, with the built-in display on. On other Macs the island features report that they're unavailable and do nothing.
- Xcode and an Apple Developer team to build and sign it (see [Getting started](docs/dynamic-island-tools/getting-started.md#build-and-install)).
- An administrator account for Messages replies.

## Relationship to MacTools

This is a fork of MacTools by [ggbond268](https://github.com/ggbond268) and contributors. Upstream is the `upstream` remote. Island Notifications began as a [pull request to MacTools](https://github.com/mactools-app/MacTools/pulls); this repo carries the newer versions and the private features.

The original MacTools README, with its full feature list, is in [MacTools-README.md](MacTools-README.md).

## License

GPL-3.0-only, the same as MacTools. See [LICENSE](LICENSE). Draw Gestures adapts the matcher from [Gesturefy](https://github.com/Robbendebiene/Gesturefy) (GPL-3.0); see [Third-party notices](Sources/Resources/ThirdPartyNotices).
