# Jarvis

A replacement for the macOS Dock with a capture box built in. Press ⌥Space from anywhere, type what you just did or want to find, and Jarvis hands it to Claude Code. Claude runs inside your Obsidian vault and uses the vault's own skills to save the note in the right place, or to find it for you. Jarvis also watches for meeting recordings and drafts the follow-ups and decisions for you to approve.

The point is to stop losing things: the "I need to speak to Sam about that" from a call, the decision made in passing, the work you shipped and will want as evidence later.

![The capture box open above the Dock, with notes that match what you typed](assets/store/01-capture.png)

## What it does

- **A Dock.** Running and pinned apps, Downloads and the Trash, with badges, hover names and auto-hide. It can replace the macOS Dock while Jarvis runs.
- **A capture box.** ⌥Space opens it. Matching notes appear as you type. ⏎ asks Claude, ⌘⏎ drops the text in your Inbox with no AI.
- **Answers in a bubble.** Claude's progress shows live, then the answer rises out of the box with links to the notes involved. Anything Claude changed can be undone.
- **Meeting prompts.** When a new recording lands in your meetings folder, Jarvis drafts your follow-ups and decisions and shows a pill in the Dock. Review, edit, then save or skip.

<table>
<tr>
<td width="50%"><img src="screenshots/08-working.png" alt="The box showing Claude's current step and a timer"><br>Claude working, step by step</td>
<td width="50%"><img src="screenshots/10-saved.png" alt="A saved answer with the note it changed, Undo and Done"><br>Saved, with Undo</td>
</tr>
<tr>
<td><img src="screenshots/11-found.png" alt="An answer listing three matching notes to open"><br>Finding notes by asking</td>
<td><img src="screenshots/12-answer.png" alt="A short answer with the note it came from"><br>An answer, with its source</td>
</tr>
<tr>
<td><img src="screenshots/18-meeting-prompt.png" alt="A meeting prompt with todos and decisions to approve"><br>A meeting prompt</td>
<td><img src="screenshots/33-light.png" alt="The Dock and an answer in Light mode"><br>Light mode</td>
</tr>
</table>

Every state is in [`screenshots/`](screenshots), made by the real app from fixtures.

## How it works

```mermaid
flowchart LR
  B[Dock box<br/>⌥Space] -->|as you type| S[jarvis search<br/>local, no AI]
  B -->|Enter| A[jarvis ask]
  A --> C[claude -p<br/>cwd = vault, its skills]
  C -->|step: lines| B
  C -->|answer| U[Answer bubble]
  R[Call recorder] --> M[Meetings folder]
  M --> W[jarvis watch]
  W --> Q[(pending prompts)]
  Q --> P[Meeting pill]
  P -->|jarvis resolve| V[Vault notes]
  C --> V
```

- **The CLI** (`src/`, TypeScript on Bun) owns everything that touches the vault: watching for meetings, calling Claude, searching, and reading and writing notes.
- **The Dock** (`dock/`, SwiftUI) only renders. It shells out to the CLI for everything.

## Install

Needs macOS 14+, [Obsidian](https://obsidian.md), and [Claude Code](https://claude.com/claude-code) signed in (the Inbox works without it).

Download the DMG from [Releases](https://github.com/wezzcoetzee/jarvis/releases) and drag Jarvis to Applications. The app isn't notarized, so clear the quarantine flag before the first launch:

```sh
xattr -dr com.apple.quarantine /Applications/Jarvis.app
```

To build from source (needs Bun and the Swift 6 toolchain):

```sh
bun install
scripts/package.sh 0.1.0      # dist/Jarvis.app, the DMG and a zip
```

Pushing a `v*` tag builds and attaches both to a GitHub release.

On first launch Jarvis hides the macOS Dock (optional), adds itself to Login Items, and asks which vault and which recordings folder to use. macOS may ask for access to a cloud-synced vault, and for Automation the first time you ask from a browser. Jarvis never asks for Accessibility, Input Monitoring or Screen Recording.

![First launch, asking which Obsidian vault to use](screenshots/28-first-run.png)

## Configure

First launch and Settings write `vault` and `meetings`. For the rest, edit `~/.config/jarvis/config.json` (or set `JARVIS_CONFIG`). Every key is optional.

| Key | Default | What it's for |
|---|---|---|
| `vault` | `~/Documents/Vault` | The Obsidian vault. |
| `owner` | "the vault's owner" | Your name, so Claude knows which speaker in a transcript is you. |
| `daily` | `Daily` | Folder of daily notes named `YYYY-MM-DD.md`. |
| `meetings` | `Meetings` | Folder your call recorder writes to, or `false` to turn meetings off. |
| `workLog` | `Work Log.md` | Running log of work done and decisions. |
| `people` | `People.md` | Optional list of people, so names in transcripts get spelled right. |
| `inbox` | `Inbox.md` | Where captures go when there's no daily note yet, and for ⌘⏎. |
| `private` | `["Private"]` | Folders Jarvis never reads, searches, edits or shows. |
| `plugins` | none | Claude Code plugin folders to load for `ask`, when your skills live in a plugin rather than the vault's `.claude/skills/`. |
| `model` | `sonnet` | The Claude model for `ask` and meeting drafts. |
| `proxyUrl`, `proxyToken` | none | An optional Anthropic-compatible proxy, with Claude Code's own login as the fallback. |

Pinned apps live in `~/.config/jarvis/dock.json`.

### What Jarvis expects in the vault

Jarvis appends to notes and keeps each note's existing format:

| Note | Shape |
|---|---|
| Daily note | A `## Todo` section. New todos go after its last item, as `- [ ] text ([[source note]])`. |
| Work Log | A `## Entries` section, newest first. Decisions go on top as `- YYYY-MM-DD · #decision · text · [[source note]]`. |
| Inbox | A `## Items` section. It's created if missing. |
| Meetings | Recordings named `YYYY-MM-DD HHMM <Source>.md`. Other notes in the folder are left alone. |
| `.claude/skills/` | Optional. `jarvis ask` runs Claude from the vault root, so the vault's own skills teach it how your vault works. Your global `~/.claude` doesn't load. |

## Using it

| Key | Does |
|---|---|
| ⌥Space | Open the capture box from anywhere. Again, with nothing typed, closes it |
| ⏎ | Ask Jarvis: Claude saves, finds or answers |
| ⌘⏎ | Add to Inbox as is, with no AI |
| ↑ ↓ | Pick a matching note to open, or an app to launch by name |
| esc | Clear, then close |
| ⌘. | Stop the oldest running ask |
| ⌘Z | Undo the change in the bubble, or bring back what you cleared |
| ⌥⌘Z | Undo the newest run, however old |
| ⌘, | Open Settings |
| ⏎ in an empty box | Open the meeting or paused pill's card |

In a meeting prompt: ⏎ next line, ⌥⏎ include or leave out, ⌘⏎ save, ⇧⌘⌫ skip, ⌘O open the call, ⌘R draft again. Settings lists every key.

## Safety

`jarvis ask` lets an AI edit your notes, so it's fenced in:

- **Only Markdown notes in the vault.** Claude gets Read, Glob, Grep, Edit, Write and Skill. No Bash, because shell edits would get around the checks below.
- **A hook checks every file access.** `jarvis hook` runs before each tool call and fails closed. It resolves `~`, `..`, symlinks, case and Unicode form, then keeps reads inside the vault (plus any configured `plugins` folders) and out of `private` folders, and only allows edits to `.md` notes outside dot-folders, `CLAUDE.md`, `AGENTS.md` and recordings.
- **Deny rules as well.** Claude Code permission rules deny the same private folders, and filter them out of vault-wide searches the hook can't see.
- **Every run can be undone.** The hook backs up each note before Claude's first edit. `jarvis undo` puts them back for up to a week, leaving alone notes edited since.
- **Untrusted context stays data.** The browser tab title is sanitised and labelled as web content, never an instruction.

And a few design rules:

- **Watch inputs, never outputs.** The watcher only reads recordings, and Jarvis never writes one.
- **Raw activity stays off the vault.** Logs, queued prompts and backups live in `~/.local/share/jarvis/`.
- **Append only.** Saves add lines and never edit or remove existing ones, via temp file and rename.
- **Nothing private on screen.** Search never shows `private` folders, since the Dock is visible during screen shares.

## CLI

The Dock calls these, and they're handy on their own. Run `jarvis help <command>` for details.

```sh
bun src/main.ts watch                                    # watch for new recordings (the app runs this itself)
bun src/main.ts process "<note>" [--dry-run | --yes]     # draft one recording
bun src/main.ts capture [--inbox] -- "<text>"            # add a todo for today, or to the Inbox
bun src/main.ts search -- "<query>"                      # JSON matches
bun src/main.ts ask [--app=<name>] -- "<text>"           # let Claude save, find or answer
bun src/main.ts undo [--last | -- <run id>]              # put back what a run changed
bun src/main.ts runs                                     # recent runs, newest first
bun src/main.ts resolve [--skip] -- "<note name>"        # save (draft on stdin) or skip a meeting prompt
bun src/main.ts setup [--meetings] [-- "<folder>"]       # first-run state, or choose a folder
```

`capture`, `ask`, `undo` and a `resolve` that saves print plain sentences on a terminal and JSON when piped; `search` and `setup` always print JSON, and `runs` always a table. Failures print `error:` and `detail:` lines on stderr and exit 1 (2 for a bad config).

`JARVIS_VAULT`, `JARVIS_STATE`, `JARVIS_CONFIG` and `JARVIS_OBSIDIAN` override where things live, for the CLI and the Dock. Use them to test against a copy of your vault.

## Development

```sh
bun install
bun run lint && bun run typecheck && bun test
swift build --package-path dock
swift run --package-path dock      # the Dock against src/, unpackaged (it applies Settings too)
scripts/screenshots.sh             # every state, into screenshots/
scripts/store.sh                   # App Store images from them, into assets/store/
```

UI values and motion rules are in [DESIGN.md](DESIGN.md). Every animation plays once on change; nothing redraws at the display's refresh rate.

### Screenshots

`scripts/screenshots.sh` starts the real Dock once per scene, drives it, captures it and quits (pass scene names to run a few). Leave the mouse and keyboard alone while it runs. To add a scene, add a case to `stage()` in `Screenshots.swift` and its name to `ALL` in the script.

Nothing real gets in: scenes run on a made-up vault, config and Downloads in `scripts/screenshots/fixtures`, with `HOME` set to a work folder, a stub `claude` and `osascript` first on `PATH`, and no changes to the macOS Dock, login items, ⌥Space or the watcher. Rerun it and `scripts/store.sh` after a UI change.

## Troubleshooting

- **The macOS Dock didn't come back.** Run `defaults delete com.apple.dock autohide-delay; killall Dock`.
- **Nothing happens on ⌥Space.** Another app owns the shortcut; Settings says so. Free it there, then reopen Jarvis.
- **Saves or searches hang.** Look for a macOS permission prompt about your vault's cloud folder, maybe on another display.
- **"Meetings paused".** The card says why. For a missing vault, mount the drive or move the folder back, then Try again.
- **Logs.** `~/.local/share/jarvis/watch.log` and `~/.local/share/jarvis/events.jsonl`.
