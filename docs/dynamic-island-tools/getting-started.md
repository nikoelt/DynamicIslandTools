# Getting started

This guide takes you from a fresh clone to island notifications and Draw Gestures working on your Mac.

## What you need

- A MacBook Pro with the camera island, on macOS 27 or later. The island features only run on the built-in display; with the lid closed on an external display they stay off.
- Xcode, and an Apple Developer team to sign the app. A team ID matters: macOS keeps permissions such as Accessibility tied to the signature, so a properly signed build keeps them across rebuilds.
- An administrator account if you want to reply to Messages from the island (see [Replying to Messages](island-notifications.md#replying-to-messages)).
- The Rust 1.97.1 toolchain with both Apple targets, for the Voice Control plugin that ships with MacTools. The first build compiles its driver and keeps it under `build/Dependencies`:

  ```bash
  rustup toolchain install 1.97.1 && rustup target add --toolchain 1.97.1 aarch64-apple-darwin x86_64-apple-darwin
  ```

## Build and install

1. Create your local config and fill in your team:

   ```bash
   make setup
   ```

   Edit `LocalConfig.xcconfig` and set `DEVELOPMENT_TEAM` and `BUNDLE_IDENTIFIER_PREFIX`. These stay on your Mac and are never committed.

2. Generate the Xcode project. Run this again after pulling changes that add or remove files:

   ```bash
   make generate
   ```

3. Try it from Xcode's build folder:

   ```bash
   make run
   ```

   This builds a Debug app, syncs the plugin packages and launches it.

4. For an everyday install, build a signed Release and copy `MacTools.app` to `/Applications`:

   ```bash
   xcodebuild -project MacTools.xcodeproj -scheme MacTools -configuration Release -derivedDataPath build/DerivedDataSignedRelease "CODE_SIGN_IDENTITY=Apple Development" CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=<your team ID> build
   ```

   Plugins are installed as packages under `~/Library/Application Support/MacTools/Plugins/Installed/`. To update one plugin, quit MacTools, replace its `.bundle` inside the matching `.mactoolsplugin` folder with the one from `build/DerivedDataSignedRelease/Build/Products/Release/`, and open MacTools again.

5. Turn off MacTools' automatic updates in its settings. An update from the official MacTools would replace this build.

After installing, open MacTools Settings and check the **Permissions** page: a new signature can reset a permission.

## Turn the features on

In MacTools Settings, open each plugin's page:

| Plugin | Turn on | It asks for |
| --- | --- | --- |
| Dynamic Island Notifications | **Enable Dynamic Island notifications**. Optionally **Claude chat cards**. | Accessibility, to read and move banners. |
| Draw Gestures | **Enable Draw Gestures**. Offered a starter set: next and previous tab, new, close and reload. | Accessibility, to send shortcuts to the app in front. |
| Dynamic Island Downloads | **Show Progress Beside the Island** and **Notify When a Download Finishes**. | Nothing extra. |
| Dynamic Island Hover Panel | On by default once installed. | Nothing. |

<p align="center"><img src="images/island-notifications-settings.png" width="80%" alt="Dynamic Island Notifications settings page"></p>

The hover panel's page sets how far around the island the pointer opens the panel, and how long it waits before showing and hiding:

<p align="center"><img src="images/hover-panel-settings.png" width="80%" alt="Dynamic Island Hover Panel settings: panel style, trigger width, lower trigger, show and hide delays"></p>

## macOS settings that matter

These are system settings, so you change them yourself:

- **Notifications while an app watches your screen.** macOS hides banners while it thinks your screen is shared. Any app that captures the screen continuously counts, including AI computer-use helpers such as Codex Computer Use, screen recorders and video calls. With no banner, there's no island card. To keep notifications, turn on **System Settings → Notifications → Allow notifications when mirroring or sharing the display**. This applies to real screen shares too.
- **Banner style per app.** The island only takes over notifications that macOS shows as banners or alerts. An app set to **None** in System Settings → Notifications never reaches the island.
- **Focus.** A Focus that silences an app silences its banners, so it silences its island cards as well.
- **For Draw Gestures:** three fingers have to be free. Turn off three-finger drag (System Settings → Accessibility → Pointer Control → Trackpad Options) and move or turn off every three-finger gesture in System Settings → Trackpad (swipe between pages and full-screen apps, Mission Control, App Exposé, Look Up). Draw Gestures pauses and tells you if one of these comes back on.

## Island downloads

While a file downloads, an arrow and the percentage show on either side of the island, never over a menu or status item. When it finishes you get an island card, which also stays in Notification Centre. Click it to show the file in Finder.

## Next

- [Island notifications](island-notifications.md): cards, replies, Mark as Read, the list, troubleshooting.
- [Draw Gestures](draw-gestures.md): drawing, making gestures, actions, troubleshooting.
- [Gestures cheat sheet](gestures.md): every swipe and click on one page.
