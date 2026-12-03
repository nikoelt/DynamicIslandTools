# Spotlight commands

Raycast-style commands for macOS Spotlight, each with its own icon. Type **quit app**, press Tab, and pick an app from the list of open apps.

| Command | Icon | Does |
| --- | --- | --- |
| **Quit App** | white ✕ on red | Quits the app you pick, as ⌘Q does. The app may still ask to save a document first. |
| **Force Quit App** | white bolt on graphite | Force quits the app you pick at once. Unsaved changes are lost. |
| **Low Power Mode** | white battery on yellow | Tab offers **On** and **Off**, with the current one marked "· now". Picking one sets it, for battery and power adapter alike. |
| **Charge Limit** | white battery and bolt on green | Tab offers **100% until tomorrow** (macOS goes back to the previous limit the next day), **100%** and **80%**, with the current limit marked "· now". Each choice runs a hidden shortcut with Apple's Set Battery Charge Limit action: "Charge Limit 100 Until Tomorrow", "Charge Limit 100", "Charge Limit 80". |
| **Quit All Apps** | outlined ✕ on orange | Asks every open app to quit; each may ask to save first. |
| **Restart**, **Shut Down**, **Log Out** | green arrow, dark red power, grey door | Act straight away: typing the command is the confirmation. |
| **Sleep**, **Lock Screen** | blue moon with zzz, green lock | Sleep the Mac, or lock the screen. |
| **Dark Mode**, **Do Not Disturb**, **Wi-Fi**, **Bluetooth** | half circle, purple moon, Wi-Fi waves, radio waves | Toggle each one. |
| **Keep Awake**, **Mute**, **Mute Microphone** | cup, crossed speaker, crossed microphone | Toggle Keep Awake, the sound and the microphone. Mute Microphone flips the microphone's own mute directly, because MacTools always asks to confirm a microphone change started from another app. |

## Using them

1. Open Spotlight and type the command's name, for example **quit app**.
2. Choose the row with the command's icon (the line under it says **Commands**) and press **Tab**.
3. Spotlight lists your open apps. Move to one with the arrow keys, or type part of its name, and press Return.

Spotlight shows the top app as highlighted, but Return only acts once you've moved onto a row or typed part of a name. That's Spotlight's own behaviour; a default choice didn't help, because Spotlight then hides the list.

Give a command a **quick key** (the button on its row) so a short abbreviation brings it to the top.

## Low Power Mode's one-time permission

Changing Low Power Mode needs admin rights. A one-off rule lets exactly two commands run without your password: `pmset -a powermode 1` (on) and `pmset -a powermode 0` (off). Nothing else gets past the password prompt. Install it once (macOS checks the rule before it's used):

```bash
F=$(mktemp) && echo "$(id -un) ALL=(root) NOPASSWD: /usr/bin/pmset -a powermode 0, /usr/bin/pmset -a powermode 1" > "$F" && sudo visudo -cf "$F" && sudo install -m 0440 -o root -g wheel "$F" /etc/sudoers.d/lowpowermode; rm -f "$F"
```

To remove it: `sudo rm /etc/sudoers.d/lowpowermode`. Without it, the command says it needs its one-time permission.

Spotlight needs you to pick On or Off: pressing Return without Tab doesn't toggle.

## Shortcuts behind some commands

Restart, Shut Down, Log Out, Sleep, Lock Screen, Dark Mode, Do Not Disturb, Wi-Fi, Bluetooth and Quit All Apps run your personal shortcut of the same name in the background, because only Shortcuts can do them without extra permissions. Keep those shortcuts, with **Show in Spotlight** turned off so each command shows once. Keep Awake and Mute open MacTools' own toggle links and need no shortcut. Commands never ask for confirmation: typing one is the confirmation. A permission macOS asks for once is fine.

## Why each command is its own app

Spotlight shows every action with the icon and name of the app that provides it. It ignores per-action icons, even for Apple's own actions. So the only way to give each command its own icon is a tiny app per command. A shortcut gets its own icon too, but Spotlight then only offers a text box, not the list of open apps.

The apps have no window, Dock icon or menu. macOS starts one when its command runs and stops it when it's idle. They're installed in `~/Library/Application Support/MacTools/Commands.noindex`, which keeps them out of Spotlight's file results while their commands still show.

## Adding a command

Commands live in [`Commands/`](../../Commands):

- `commands.json` lists each command: its id, title, SF Symbol and two gradient colours, and what it does: an `intent` written in `Intents/`, a `shortcut` to run, or a `url` to open. Commands with a shortcut or url get their action generated.
- `Intents/<Intent>.swift` holds the action itself. `Shared/` has the running-apps list and the app shell every command uses.
- `build.py` renders each icon, generates one app target per command, builds them signed with your team, installs them and registers them with macOS. A command removed from the list is unregistered and deleted.

```bash
python3 Commands/build.py
```

Signing uses `DEVELOPMENT_TEAM` from `LocalConfig.xcconfig`, or the team of the installed MacTools. Spotlight only runs actions from team-signed apps.
