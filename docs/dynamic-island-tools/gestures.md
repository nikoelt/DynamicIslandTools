# Gestures cheat sheet

"Swipe up" and "pull down" describe what the card does, whatever your scrolling direction setting. A gesture needs about 30 points of finger travel to count, and the glide after your fingers lift never counts.

## Notification cards

<p align="center"><img src="images/card-gestures.svg" width="85%" alt="Swipe up dismisses, pull down opens or holds, click opens, Esc closes, hover pauses"></p>

| Card | Do this | What happens |
| --- | --- | --- |
| Closed | **Swipe up** | Dismisses it into the island. |
| Closed | **Pull down** | Opens it to the full message and reply box. If there's nothing more to show, holds it on screen until you dismiss it. On Messages, also marks the message read. |
| Closed | **Hover** | Pauses its 5-second timer. |
| Any | **Click** | Opens the exact item in its app (the email, the chat, the file). |
| Any | **Esc** | Closes it. With text in the reply box, Esc first gives the keyboard back. |
| Any | **×** | Closes it. |
| Open | **Scroll** | Scrolls a long message. Never closes the card. |
| Open | **Swipe up** | Closes it, but only when the whole message already fits and the reply box is empty. Long messages and drafts are protected. |
| Open | **Click outside** | Closes it. |
| Open | **Return** in the reply box | Sends. Shift-Return or Option-Return adds a line. |

A card only reacts once it has been on screen for 0.3 seconds and after the pointer reaches it, so a swipe meant for the app underneath doesn't hit it.

## Notifications list (in the panel)

| Do this | What happens |
| --- | --- |
| Click a stack | Unfolds it. |
| Click an entry | Opens the exact item, the same as clicking the notification in Notification Centre. |
| Click × on an entry | Clears it here and in Notification Centre. |

Opening and clearing entries depend on Notification Centre accepting a hidden press. See [known issues](island-notifications.md#known-issues) if they stop working.

## Draw Gestures (trackpad)

<p align="center"><img src="images/draw-gesture.svg" width="80%" alt="Three fingers draw an arc on the trackpad; the island shows the arc and New Tab or Window"></p>

| Do this | What happens |
| --- | --- |
| Rest three fingers lightly and draw, no click | Draws a stroke. The island shows your shape, and the action's name while lifting would run it. |
| Lift | Runs the action shown. If no name shows, nothing runs. |
| Put down a fourth finger | Cancels the stroke. |
| Keep drawing past 2.5 seconds | Cancels the stroke. |

## Island hover panel

| Do this | What happens |
| --- | --- |
| Rest the pointer on the island | Opens the MacTools panel. |
| Move into the panel | Keeps it open. |
| Move away from both | Closes it after a short delay. |
