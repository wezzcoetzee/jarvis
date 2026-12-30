# Architecture

Jarvis is a macOS Dock replacement with a capture box, for one person's Obsidian vault. A SwiftUI app draws the Dock and runs a Bun CLI as child processes; the CLI owns the vault logic and calls Claude Code for anything that needs AI.

The [README](README.md) covers [what it does](README.md#what-it-does), [configuration and the note formats it expects](README.md#configure), the [safety rules](README.md#safety) and the [commands](README.md#cli). This page covers how the parts fit and what has to stay true between them.

## Topology

```mermaid
flowchart LR
  Dock["Dock app"] -->|"runs commands"| CLI["jarvis CLI"]
  Dock -->|"keeps running"| Watch["jarvis watch"]
  Dock -->|"hides, then restores"| SysDock["macOS Dock settings"]
  CLI -->|"ask and draft"| Claude["claude -p"]
  Watch -->|"draft"| Claude
  Claude -->|"before each file tool"| Hook["jarvis hook"]
  Claude -->|"reads and edits"| Vault[("Obsidian vault")]
  CLI -->|"reads and writes notes"| Vault
  Watch -->|"polls recordings"| Vault
  Hook -->|"backs up notes"| State[("State folder")]
  CLI -->|"runs, events"| State
  Watch -->|"queue, heartbeat"| State
  Dock -->|"watches queue"| State
  CLI -->|"reads and writes"| Config[("Config folder")]
  Dock -->|"pinned apps"| Config
```

| Part | Job | Where |
|---|---|---|
| Dock app | UI only, plus the Mac-side work: apps, badges, Downloads, Trash, hotkey | [`dock/Sources/JarvisDock/`](dock/Sources/JarvisDock) |
| CLI | One process per command; `main.ts` is the command table | [`src/main.ts`](src/main.ts) |
| Watcher | The one long-running command; drafts new recordings into the queue | [`src/meetings.ts`](src/meetings.ts), [`Watcher.swift`](dock/Sources/JarvisDock/Watcher.swift) |
| Claude runner | Spawns `claude -p`, validates its structured output, picks proxy or Claude Code's login | [`src/claude.ts`](src/claude.ts) |
| Hook | The same program, run by Claude Code to allow or block each file access | [`src/backup-hook.ts`](src/backup-hook.ts) |
| Vault | The user's notes, including the meetings folder an external call recorder writes to | [`src/vault.ts`](src/vault.ts) |
| State folder | `~/.local/share/jarvis/`: queue, seen list, undo backups, logs | [`src/state.ts`](src/state.ts), [`src/runs.ts`](src/runs.ts) |
| Config folder | `~/.config/jarvis/`: `config.json` for both, `dock.json` for pinned apps | [`src/config.ts`](src/config.ts) |

`search` and `capture` never call Claude. There are two different Claude calls: `ask` gets file tools inside the vault, while meeting drafting ([`src/extract.ts`](src/extract.ts)) gets no tools, settings or plugins and only returns a proposal.

## An ask, start to finish

```mermaid
sequenceDiagram
  participant D as "Dock"
  participant A as "jarvis ask"
  participant C as "claude -p"
  participant H as "jarvis hook"
  participant V as "Vault"
  participant S as "State folder"
  D->>A: "ask with the frontmost app and text"
  A->>C: "prompt, schema, tools, deny rules, hook (cwd is the vault)"
  loop "each file tool call"
    C->>H: "PreToolUse payload, JARVIS_RUN in env"
    H->>S: "before the first edit of a note, copy it"
    H-->>C: "allow, or exit 2 to block"
    C->>V: "read or edit"
    C-->>A: "stream-json event"
    A-->>D: "step: line on stderr"
  end
  C-->>A: "structured answer"
  A->>S: "seal the run with each note's hash"
  A-->>D: "JSON on stdout"
  D->>A: "later: jarvis undo with the run id"
  A->>V: "restore notes not changed since"
```

If the ask fails or is stopped, `ask` seals the run and undoes it before reporting the error.

`capture` and a meeting save write without Claude, but go through the same backup and seal steps (`commitRun` in [`src/runs.ts`](src/runs.ts)), so `undo` treats all three alike.

## A recording's life

```mermaid
stateDiagram-v2
  [*] --> Ignored: "already there when the folder is first watched"
  [*] --> Unseen: "recorder writes a new note"
  Unseen --> Queued: "unchanged for 20 s and drafted"
  Unseen --> Retrying: "draft fails"
  Retrying --> Queued: "draft succeeds 5 min or more later"
  Retrying --> Undrafted: "third failure"
  Undrafted --> Queued: "Draft again (jarvis process)"
  Queued --> Saved: "jarvis resolve"
  Queued --> Skipped: "jarvis resolve --skip"
  Undrafted --> Saved: "lines typed by hand"
  Undrafted --> Skipped: "jarvis resolve --skip"
  Ignored --> Queued: "jarvis process"
```

- "Queued" and "Undrafted" are a file in `pending/`; the second has `draftFailed` set and an empty proposal.
- The Dock delays a skip for a few seconds so it can be undone. The CLI only hears about it after that.
- Turning meetings off, or choosing another folder, makes the recordings present at that point "Ignored" once watching starts there.

## Constraints

**Between the Dock and the CLI.** Nothing type-checks across this boundary, so change both sides together.

| Contract | Breaks if changed on one side |
|---|---|
| JSON on stdout when piped, decoded by structs in [`Jarvis.swift`](dock/Sources/JarvisDock/Jarvis.swift) and [`DockModel.swift`](dock/Sources/JarvisDock/DockModel.swift) | The Dock can't read the result |
| `step: ` lines on stderr | No progress while Claude works |
| `error: ` and `detail: ` lines on stderr, non-zero exit | Failures show as a generic message |
| Draft line format on `resolve`'s stdin ([`src/review.ts`](src/review.ts)) | Todos and decisions are filed wrongly or dropped |
| Fields of `pending/<note>.json` | Meeting prompts don't appear |
| `watch-heartbeat` touched by the watcher | A working watcher is reported as stuck |
| `JARVIS_*` overrides and `vault` in `config.json`, read by both | The two look in different places |

**Writes are not locked in the CLI.** Notes are edited by read, modify, rename. The Dock runs its own vault writes one at a time and holds them until no ask is running. Asks themselves can overlap, which is why `undo` also leaves alone a note that a later run changed. A command typed in a terminal during an ask gets no such protection and can overwrite Claude's edit.

**The hook must fail closed.** Claude Code only blocks a tool call on exit 2. So the hook command ends in `|| exit 2`, a bad `config.json` exits 2, and the hook's own 20 s deadline stays well inside the 60 s hook timeout, because a timed-out hook lets the call through. Private folders are also denied by permission rules, which are what filter vault-wide searches; keep both.

**Adding a tool to `ask`** means checking it in the hook, and naming a file tool in the hook's matcher in [`src/ask.ts`](src/ask.ts), or the hook never sees it. Bash is left out because shell edits would skip the backup and the checks.

**Undo lasts a week.** Older runs, which hold full copies of notes, are deleted when the next run starts.

**The macOS Dock must come back.** While Jarvis hides it, a small shell waits on a pipe that closes however Jarvis ends, then runs `Jarvis --restore-system-dock` ([`Preferences.swift`](dock/Sources/JarvisDock/Preferences.swift)).

**Badges use private Launch Services symbols**, looked up at runtime ([`AppShelf.swift`](dock/Sources/JarvisDock/AppShelf.swift)). A macOS update can remove them.

## Key decisions

| Decision | Why |
|---|---|
| Vault logic lives in the CLI, not the app | The Dock stays a thin UI |
| `ask` runs from the vault root and loads the vault's own skills, not `~/.claude` | Jarvis learns how this vault works instead of imposing a structure |
| The watcher polls the meetings folder every 15 s | Cheap for one folder, and avoids FSEvents quirks in cloud-synced folders |
| The app runs the watcher as a child | No separate login item for meetings; the watcher exits if the app dies |
| Drafting strips Claude Code down with flags instead of using `--bare` | A much smaller prompt that can still use the keychain login |
| The CLI is compiled into `Jarvis.app` ([`scripts/package.sh`](scripts/package.sh)) | An install needs neither Bun nor this repo |
