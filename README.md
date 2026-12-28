# Hangar for Mac

Run several Claude Code sessions at once, from any app. Hangar is a search panel that opens with a shortcut: your chats and tickets, which Claude is waiting on you, and each Claude itself, right in the panel. Your editor is only for looking at the code.

![Hangar's panel: chats and tickets grouped by what needs you, with their branches, pull requests, CI and shortcuts](docs/screenshot.png)

## What it does

- **Chats:** start a Claude by typing what you want, and come back to it any time. It's the real Claude Code, in a terminal.
- **At a glance:** who's waiting on you, plus each one's branch, pull request, CI, issue and uncommitted files.
- **Labels:** park what you can't finish yet, like *Waiting on someone*. It moves to the bottom until its Claude asks you something.
- **Changes in your editor:** side by side in VS Code, VSCodium, Cursor and Windsurf, or as a diff file in others.
- **Tickets:** every git worktree in your projects, grouped by the ticket in its branch name.

It goes with the [Hangar extension](https://github.com/panopticonism/hangar-plugin) for VS Code and shares its chats and tickets. The extension is where you add projects, create tickets, epics and reviews, and turn on Claude's status.

## Shortcuts

| | |
| --- | --- |
| ⇧⌥Space | Show or hide Hangar (or click its menu bar icon) |
| ↑ ↓ ⏎, ⌘1–9 | Open a chat or ticket |
| ⌘⏎ | Start a chat with what you typed |
| ⌘N | New empty chat |
| ⌘K | From a conversation to the search, and back |
| ⌘D, ⌘O | Open its changes, or its folder, in your editor |
| ⌘G, ⌘T | Open its pull request, or its Linear or GitHub issue (with ⇧, the second one) |
| ⌘L | Label it |
| ⌘⌫ | Delete it |
| ⌘P | Pin: stay open when you click elsewhere |
| ⇧⏎ | New line in Claude's prompt |
| ⌘+ ⌘− ⌘0 | Text size |
| ⌘, | Settings: shortcut, editor, open at login |
| esc | Clear the search, then hide. In a conversation it goes to Claude |

## Install

You need macOS 14 or later, Xcode 26 or later, [Claude Code](https://code.claude.com/docs) and the [Hangar extension](https://github.com/panopticonism/hangar-plugin), opened once with your projects. Pull requests and CI also need [`gh`](https://cli.github.com), signed in.

```sh
git clone https://github.com/panopticonism/hangar-app
cd hangar-app
scripts/build-app.sh --install   # ~/Applications/Hangar.app
```

`swift test` runs the tests.

## Licence

[MIT](LICENSE). The terminal is [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm), also MIT.
