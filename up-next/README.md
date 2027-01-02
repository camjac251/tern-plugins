# Up Next

A list under your tabs of what your agents want from you. It stays one line, such as "3 need you", until you point at it. Click the line to keep the list open.

<img src="screenshot.png" alt="The list under the tabs, with a question, its choices and a field to type an answer" width="220">

```sh
tern plugin install github.com/camjac251/tern-plugins/up-next
```

> [!IMPORTANT]
> If your agents run on another machine, install it there as well.

## What it shows

- **Needs you:** agents waiting for an answer or an approval. For omp chats you can pick a choice, type an answer, or allow a command without leaving the tab you're in. Commands too long for the sidebar open in their own tab, so you never approve something you can only see part of.
- **Finished:** chats that ended while you were in another tab. The arrow shows the last thing the agent said, with a field to reply.
- **Working:** the rest, with the helpers each one started.
- **Watched:** what [Lookout](../lookout) keeps an eye on, if you have it. News gets a row of its own.

Agents other than omp are listed too, but you answer those in their tab.

It also shortens tab titles to the project name, and adds the task when a project has more than one agent. If you group tabs by Git remote, the project is already in the heading, so the title is only the task. The project name comes from the Git repository, or from the folder when there is none.

Machines you muted in Settings › Hosts stay out of the count. Each gets a gray line where you can disconnect it or connect it again.

## Hide names

<kbd>Ctrl</kbd>+<kbd>Alt</kbd>+<kbd>Shift</kbd>+<kbd>Z</kbd> covers every name and message in the sidebar before you take a screenshot or share your screen. Press it again to bring them back. This stays on after a restart.

## For other add-ons

<details>
<summary>List what your own plugin or script is watching</summary>

Keep one file in `~/.local/state/up-next/watching/<name>.json` on the machine the chats are on:

```json
{ "rows": [{ "id": "7", "name": "Nightly backup", "text": "Not yet", "state": "watching", "session": "/path/to/the/chat.jsonl" }] }
```

- `state` is `watching`, `trouble` when you can't look at it, or `news`. News also needs `at`, the time it came, in milliseconds since 1970. It counts as read once you look at its chat. With `"keep": true` its chat still has to act on it: then it stays, and has Drop instead of a tick.
- A press becomes an empty file `<name>/<act>-<id>` next to it, which you remove. `open` asks for the chat to be opened, `seen` says the news was read, `end` stops watching, and `drop` throws news with `keep` away.

</details>

## Background runs

<details>
<summary>Show your own script's progress as a card</summary>

A script that runs helpers for an omp chat can show its progress as a card. Keep one JSON file per run in `~/.omp/agent/workflows/runs/<id>.json`, and rewrite it at least every 10 seconds while the script runs. Times are in milliseconds since 1970.

```json
{
  "id": "check-links-1", "name": "check-links", "session": "/path/to/the/chat.jsonl",
  "state": "running", "started": 1767225600000, "at": 1767225660000,
  "stages": ["Collect", "Check", "Report"], "stage": 1,
  "helpers": [{ "name": "first-half", "stage": 1, "state": "working", "since": 1767225630000 }]
}
```

- A helper's `state` is `working`, `quiet`, `done` or `failed`. A quiet one also needs `last`, the time it last did something.
- When the run ends, set `state` to `done` or `broke`, add `ended`, and give the result in `answer`. `points` can hold a list of details, with `label` as its heading.
- Stop creates `<id>.stop` next to the file, which your script should look for. Resume sends `/workflow resume <name>` to the chat.

</details>
