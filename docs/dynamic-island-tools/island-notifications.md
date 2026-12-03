# Island notifications

macOS notifications become cards that grow out of the camera island, the way iPhone shows them from the Dynamic Island. Notification Centre stays the record: every notification still lands there, and Focus, notification styles and preview privacy still apply before anything reaches the island. The island only shows what macOS would have shown.

For the technical design (how banners are read and hidden, recovery after a crash), see the [plugin guide](../plugins/island-notifications.md). For every swipe and click on one page, see the [gestures cheat sheet](gestures.md).

<p align="center"><img src="images/card.png" width="60%" alt="A notification card under the camera island"></p>

## Cards

- **One at a time.** A newer notification replaces an idle card after one second. A card you're holding, hovering, replying to or reading is never interrupted; the next one waits, and the card says how many are waiting.
- **Lifetime.** A banner's card stays five seconds, paused while you hover it, hold it, type in it, or while the MacTools panel is open over it. A persistent alert's card waits until you dismiss it.
- **Preview lines.** Settings → Dynamic Island Notifications → **Preview lines** sets how many message lines a closed card shows. Pull down to see the rest.
- **Live Activities.** With a compact system Live Activity in the island, the card splits below it. With an expanded one, banners stay as normal macOS banners.
- **Clicking** a card opens exactly what the notification is about, through the notification's own action, as clicking the banner would.

| Closed: a bar at the bottom means there's more | Open: the whole message, with × to close |
| --- | --- |
| <img src="images/card-more.png" alt="A closed card whose long message is cut off, with a grabber bar"> | <img src="images/card-open.png" alt="The same card pulled open, showing the whole message"> |

<p align="center"><img src="images/card-gestures.svg" width="85%" alt="Swipe up dismisses, pull down opens or holds, click opens, Esc closes, hover pauses"></p>

## Replying to Messages

Messages cards have a reply box. Type and press Return.

**Where the reply goes.** As Notification Centre shows a Messages banner, it writes a line to the system log naming the conversation that notification belongs to. The card reads that line three seconds after the banner appears and sends your reply to exactly that conversation, through Messages itself. Nothing is ever matched by name or by message text, so two people with the same name, or the same "OK" from two chats, can't be confused.

**When it says "Couldn't find this conversation":**

- Two different conversations showed banners within about two seconds of each other. The card can't tell which line is its own, so it refuses rather than guess. Click the card to open Messages.
- The banner was already on screen before MacTools saw it arrive, for example right after MacTools started. Such cards have no reply box at all.
- You're on a standard (non-administrator) macOS account, which can't read the system log. Messages cards then have no reply box.

**Timing.** If you press Send within three seconds of the banner, the card waits for the answer, about 3.7 seconds after the banner at most, then sends.

**Late messages are fine.** Messages that arrive late, for example right after your Mac wakes, and messages you've already read on your iPhone still get the right conversation, because the log line is written when the banner shows and is never withdrawn.

**First reply.** macOS asks whether MacTools may control Messages. If you declined, the card says so: allow it in System Settings → Privacy & Security → Automation.

After a reply is sent, the card closes and its notification is removed from the list.

## Mark as Read

Pulling a Messages card down, or opening the rest of its message, marks the message read. The card presses the banner's own **Mark as Read**, the same button macOS offers. Messages then removes its notification, and the card stays open so you can still reply or just dismiss it.

Limits, all from macOS:

- Messages offers Mark as Read on text messages, not on photos or files.
- The button lives on the banner, which macOS removes about five seconds after it appears. A card you hovered for a while before pulling, or one that waited behind another card, may be too late. The message then stays unread.
- A card you only glance at, or let time out, leaves the message unread.

## Claude chat cards

Off by default: Settings → Dynamic Island Notifications → **Claude chat cards**.

When a Claude Code chat in the Claude desktop app finishes a turn while Claude is in the background, MacTools posts a notification of its own, and its banner becomes a card with the reply. Type in the card to answer that chat without bringing Claude forward. The chat is checked by its ID just before sending. A chat with unsent text in Claude, or two chats with the same title, refuse the reply and tell you why.

Your MacTools notification settings, Focus and preview privacy apply to these cards like any other.

## Notifications list

The **Notifications** panel lists what the island has shown since MacTools started, stacked by app. It lives in memory only and is cleared when MacTools quits.

<p align="center"><img src="images/notifications-list.png" width="50%" alt="The Notifications panel: one app's notifications stacked, the newest on top"></p>

Opening or clearing an entry acts on its row in Notification Centre, so the app opens the exact item. Notification Centre is opened out of sight for this and closed again. A Messages entry whose conversation was found opens that conversation directly. If the row is gone, the entry opens its app.

## Settings

<p align="center"><img src="images/island-notifications-settings.png" width="80%" alt="Dynamic Island Notifications settings: Enable Dynamic Island notifications, Claude chat cards, and Preview lines"></p>

- **Enable Dynamic Island notifications** turns the cards on or off. Off, every banner stays a normal macOS banner.
- **Claude chat cards** turns on cards for finished Claude Code chats (see [above](#claude-chat-cards)).
- **Preview lines** sets how many message lines a closed card shows.

## Troubleshooting

| Problem | Likely cause and fix |
| --- | --- |
| No cards at all, but notifications are in Notification Centre | macOS thinks your screen is shared and is hiding banners. An app capturing the screen (a computer-use agent, recorder or call) is enough. Turn on **System Settings → Notifications → Allow notifications when mirroring or sharing the display**, or quit that app. |
| No cards for one app | That app's banner style is **None**, or a Focus silences it. |
| No cards, and nothing in Notification Centre | The app never sent the notification. |
| Cards stopped after the display slept | Fixed: the island now looks again when the screens wake. Quit and reopen MacTools if you're on an older build. |
| A banner shows normally instead of a card | The island couldn't read the banner completely, so it left it alone on purpose. Banners already on screen when Notification Centre is opened are also handed back. |
| A card's reply box is missing | See [replying](#replying-to-messages): arrival not seen, a standard account, or a card type without replies. |

To see what the island did, run:

```bash
/usr/bin/log show --last 30m --style compact --predicate 'subsystem == "MacTools.IslandNotifications"'
```

It logs steps only (card opened, closed, lookup found or refused), never message text.

## Known issues

- **Opening and clearing list entries, and clearing a notification after a reply, can stop working.** They rely on Notification Centre's accessibility actions to open it out of sight. On one Mac those actions disappeared after a restart (Notification Centre's accessibility add-on wasn't loaded), and every hidden press failed. Entries then fall back to opening their app, and replied notifications stay in Notification Centre. Restarting Notification Centre didn't bring the actions back; the cause is still being investigated.
