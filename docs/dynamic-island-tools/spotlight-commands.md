# Spotlight commands

Raycast-style commands for macOS Spotlight, each with its own icon. Type **quit app**, press Tab, and pick an app from the list of open apps.

| Command | Icon | Does |
| --- | --- | --- |
| **Quit App** | white ✕ on red | Quits the app you pick, as ⌘Q does. The app may still ask to save a document first. |
| **Force Quit App** | white bolt on graphite | Force quits the app you pick, after you confirm. Unsaved changes are lost. |

## Using them

1. Open Spotlight and type the command's name, for example **quit app**.
2. Choose the row with the command's icon (the line under it says **Commands**) and press **Tab**.
3. Spotlight lists your open apps. Move to one with the arrow keys, or type part of its name, and press Return.

Spotlight shows the top app as highlighted, but Return only acts once you've moved onto a row or typed part of a name. That's Spotlight's own behaviour; a default choice didn't help, because Spotlight then hides the list.

Give a command a **quick key** (the button on its row) so a short abbreviation brings it to the top.

## Why each command is its own app

Spotlight shows every action with the icon and name of the app that provides it. It ignores per-action icons, even for Apple's own actions. So the only way to give each command its own icon is a tiny app per command. A shortcut gets its own icon too, but Spotlight then only offers a text box, not the list of open apps.

The apps have no window, Dock icon or menu. macOS starts one when its command runs and stops it when it's idle. They're installed in `~/Library/Application Support/MacTools/Commands.noindex`, which keeps them out of Spotlight's file results while their commands still show.

## Adding a command

Commands live in [`Commands/`](../../Commands):

- `commands.json` lists each command: its id, title, intent, SF Symbol and two gradient colours.
- `Intents/<Intent>.swift` holds the action itself. `Shared/` has the running-apps list and the app shell every command uses.
- `build.py` renders each icon, generates one app target per command, builds them signed with your team, installs them and registers them with macOS. A command removed from the list is unregistered and deleted.

```bash
python3 Commands/build.py
```

Signing uses `DEVELOPMENT_TEAM` from `LocalConfig.xcconfig`, or the team of the installed MacTools. Spotlight only runs actions from team-signed apps.
