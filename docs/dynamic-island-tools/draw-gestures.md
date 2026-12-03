# Draw Gestures

Draw a shape with three fingers on the trackpad and lift to run its action, like mouse gestures in a browser, for every app on the Mac. The island shows your shape as you draw and the action it would run.

<p align="center"><img src="images/draw-gesture.svg" width="80%" alt="Three fingers draw an arc on the trackpad; the island shows the arc and New Tab or Window"></p>

## Before you start

Three fingers have to belong to Draw Gestures, so macOS mustn't use them:

- Turn off **three-finger drag**: System Settings → Accessibility → Pointer Control → Trackpad Options.
- Move every three-finger gesture to four fingers, or turn it off, in System Settings → Trackpad: swipe between pages, swipe between full-screen apps, Mission Control, App Exposé, and Look Up with a three-finger tap.

If one of these comes back on, Draw Gestures pauses and its settings page says which. It also needs Accessibility access, to send shortcuts to the app in front and read its menus.

## Drawing

- **Rest three fingers lightly and move them together.** No click. The stroke is the point between your three fingers.
- **Lift** to run the action. The island folds back the moment your fingers lift; there's no lingering animation.
- **The island shows the action's name only while lifting would run it.** If the name disappears before you lift, the shape has stopped matching and nothing will run. A shape that matches nothing never shows a name.
- **Cancel** by putting down a fourth finger, or by drawing for more than 2.5 seconds.
- **Very short strokes do nothing**, so a twitch or a resting hand can't trigger anything. A thumb or palm resting on the trackpad is ignored.
- **Scrolling still works.** Two fingers scroll as usual. Three fingers only stop scrolling once all three have moved together; a touch that turns out not to be a stroke hands scrolling straight back.

## Gestures and actions

Each gesture is a shape plus an action. Like Apple's App Shortcuts, a gesture belongs either to **All Apps** or to one app. The app in front is checked first, then All Apps, so an app can give a shape its own meaning.

Actions:

| Kind | Examples |
| --- | --- |
| **Tabs & Windows** | New Tab or Window (⌘T where the app has it, otherwise ⌘N), Close Tab or Window, Quit App, Reopen Closed Tab, Minimise Window, Enter or Exit Full Screen, Hide App, Show Last Hidden App |
| **Navigation** | Back, Forward, Previous Tab, Next Tab, Reload |
| **System** | Mission Control |
| **Keyboard Shortcut…** | Any key combination, sent to the app in front |
| **Shortcuts** | Any Apple Shortcuts shortcut |
| **MacTools Actions** | Anything MacTools exposes as an action |
| **Do Nothing** | For one app: turns an All Apps gesture off there |

<p align="center"><img src="images/draw-gestures-settings.png" width="80%" alt="Draw Gestures settings: switches for Draw Gestures, Show Trail and Island Display, and the list of gestures with their actions"></p>

**Making a gesture.** In Settings → Draw Gestures, choose **New Gesture…**, then **Draw on Trackpad** and draw the shape with three fingers, or pick a template. Choose the action and, optionally, an app. If your shape looks like an existing one, the editor warns "Looks like … and may be confused with it". Shapes that sit halfway between two gestures run neither, so keep them clearly different.

**Teaching it your way of drawing.** People draw the same shape differently from one day to the next. Open a gesture and choose **Draw Again to Improve Matching** a few times; each drawing is kept as another sample. **Keep First Only** removes the extras.

**Off in these apps.** Turns three-finger drawing off completely in the apps you list, so three fingers behave normally there, for games or drawing apps.

## Island display

Settings → Draw Gestures → **Island Display**:

<p align="center"><img src="images/island-styles.svg" width="90%" alt="The three island display styles: Stamp, Plate and Compact"></p>

| Style | Looks like |
| --- | --- |
| **Stamp** (default) | A large square under the island: your shape as you draw, then the action's name. |
| **Plate** | A wide bar under the island with your shape, the action's name and its symbol. |
| **Compact** | Small wings beside the island with your shape and the action. Also used whenever a notification card or the hover panel is already at the island. |

**Show Trail** draws a line behind the pointer while you draw. **Preview** plays a sample gesture at the island. The island and the trail are left out of screenshots and screen recordings, so a gesture that takes a screenshot doesn't capture itself.

## Backup and Gesturefy

<p align="center"><img src="images/draw-gestures-backup.png" width="80%" alt="Draw Gestures settings: Export, Import and Import from Gesturefy, and Off in These Apps"></p>

- Gestures are saved with MacTools' settings backup, and can also be exported and imported on their own (**Export…** / **Import…**). Importing replaces your gestures and settings.
- **Import from Gesturefy** adds the gestures from a Gesturefy browser-extension backup. Gesturefy's browser commands map to the matching actions here; any without a match are listed as skipped.

## Troubleshooting

| Problem | Cause and fix |
| --- | --- |
| Nothing happens and the island doesn't appear | A three-finger macOS gesture is back on, Accessibility was reset after a rebuild, or the app is in **Off in These Apps**. The settings page shows which. |
| The island shows a name, then nothing runs | The name vanished just before you lifted, because the end of your stroke drifted off the shape. Add another sample with **Draw Again to Improve Matching**. |
| A stroke starting straight up briefly shows a one-stroke gesture such as Hide | A one-stroke gesture can match before the stroke is long enough to run. It only runs if you lift once the stroke is long enough. |
| A gesture runs the wrong action | Two gestures are too alike. The editor's "may be confused" warning shows which; redraw one of them. |
| The action ran but the app ignored it | That app has no such shortcut in its menus. A failed action plays the system beep. |

To see each stroke's shape, match scores and outcome:

```bash
log stream --level debug --predicate 'subsystem == "MacTools.DrawGestures"'
```

It logs shapes and scores only.

## Credits

The shape matcher is adapted from [Gesturefy](https://github.com/Robbendebiene/Gesturefy) (GPL-3.0).
