# Hangar for Mac

Run several Claude Code sessions at once, from any app. Hangar is a panel that opens with a shortcut: your chats, tickets and reviews on the left, with the ones that need you on top, and the Claude you pick on the right. Your editor is only for looking at the code.

![Hangar's panel: chats and tickets grouped by what needs you, with their branches, pull requests, CI and shortcuts](docs/screenshot.png)

## What it does

- **Chats:** start a Claude by typing what you want, and come back to it any time. It's the real Claude Code, in a terminal, next to your list. Stop on one and its Claude opens, and it keeps running until you quit Hangar.
- **From any app:** copy an error, a message, a picture or a file and press ⇧⌘Space. Hangar opens with it, and you say what to do with it or pick the conversation it belongs in.
- **At a glance:** who's waiting on you, plus each one's branches, pull requests, CI, issue and uncommitted files, also over several repos and with pull requests stacked on each other.
- **In the menu bar:** the icon lights up with a count, green when a Claude has finished and orange when one is asking you something.
- **Names:** tickets are named after what they're about, with the ID in a tag, and you can rename anything.
- **Labels:** park what you can't finish yet, like *Waiting on someone*. It moves to the bottom until its Claude needs you.
- **Cleaning up:** tickets and reviews whose pull requests are merged or closed gather under *Done*, and one shortcut deletes them. Anything with unsaved work stays.
- **A terminal:** ⌘S opens one under the conversation, in its worktree, for the commands you run yourself.
- **Changes in your editor:** side by side in VS Code, VSCodium, Cursor and Windsurf, or as a diff file in others.
- **Tickets:** type an ID or paste a Linear or GitHub issue, and either pick the repos, or let Claude find out which it needs. Each gets a branch and worktree. A chat can move to a new branch too, and keeps its conversation.
- **Reviews:** paste a pull request link. Claude reviews it in a worktree of its own and tells you what it found.
- **Search:** typing narrows the list. ⌘F also looks in what was said in your conversations and, if you like, in your MCP servers that can search, such as notes or meetings. Pick them in Settings, under *Include in Search*.

![Searching for "checkout": conversations, meetings and notes that mention it on the left, the matching part of a note on the right](docs/search.png)

Rather work in your editor? [Hangar for VS Code](https://github.com/panopticonism/hangar-plugin) is the alternative that lives in its sidebar.

## Shortcuts

| | |
| --- | --- |
| ⇧⌥Space | Show or hide Hangar (or click its menu bar icon) |
| ⇧⌘Space | Paste what you copied into Hangar, from any app |
| ⌘V | In the search: take a copied picture, file or several lines along |
| ↑ ↓ ⏎, ⌘1–9 | Open a chat, ticket or review |
| ⌘F | Search inside conversations and MCP servers for what you typed, then go to the next match in a result |
| ⌘↓ | Show more of a result |
| ⇥ | Attach a search result from an MCP server |
| ⌘⏎ | Start a chat with what you typed |
| ⌘N, ⇧⌘N | New empty chat, new ticket |
| ⌘B | Move a chat to a new branch |
| ⌘J | Go to the next one that needs you |
| ⌘K | From a conversation to the search, and back |
| ⌘E | Hide or show the list next to a conversation |
| ⌘D, ⌘O | Open its changes, or its folder, in your editor |
| ⌘G, ⌘T | Open its pull request, or its Linear or GitHub issue |
| 1–9 | Pick which one, when there are several |
| ⌘S, ⇧⌘S | Terminal under the conversation, the next repo's |
| ⇧⌘F | Terminal in full screen, and back |
| ⌘R, ⌘L | Rename it, label it |
| ⌘⌫, ⇧⌘⌫ | Delete it, or everything that's done |
| ⌘P | Pin: stay open, on top of other windows |
| ⇧⏎ | New line in Claude's prompt |
| ⌘+ ⌘− ⌘0 | Text size |
| ⌘, | Settings: start folder, shortcut, editor, what to search, open at login |
| esc | Leave the results, clear the search, then hide. In a conversation it goes to Claude |

## Install

```sh
curl -fsSL https://raw.githubusercontent.com/panopticonism/hangar-app/main/scripts/install.sh | bash
```

This puts the latest release in `~/Applications`. Run it again to update.

You need macOS 14 or later and [Claude Code](https://code.claude.com/docs). Pull requests, reviews and CI also need [`gh`](https://cli.github.com), signed in.

You can also download `Hangar.zip` from [Releases](https://github.com/panopticonism/hangar-app/releases). macOS then asks you to allow it once, under System Settings → Privacy & Security → *Open Anyway*.

The first time, Hangar asks where to start: the folder your repos are in, or a single repo.

## Build it yourself

With Xcode 26 or later:

```sh
git clone https://github.com/panopticonism/hangar-app
cd hangar-app
scripts/build-app.sh --install
```

`swift test` runs the tests.

## Licence

[MIT](LICENSE). The terminal is [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm), also MIT.
