# Working in this repository

Plugins for Tern, one folder each. A folder is what `tern plugin install github.com/camjac251/tern-plugins/FOLDER` copies, so a plugin never uses files from another folder. Tern's plugin docs: https://docs.stencil.so/tern/.

## Layout

| Path | What it is |
| --- | --- |
| `up-next/window.luau` | The sidebar list: which chats wait, finished or work, and what a click does |
| `up-next/questions.luau` | Reads what a chat asks from what omp draws in its pane |
| `up-next/names.luau` | What projects, tabs and chats are called |
| `up-next/list.luau`, `list.css` | Draws the list |
| `up-next/cover.luau`, `cover.css` | Hides names for screenshots |
| `up-next/host.luau` | Runs where the chats are: a folder's repository, and background runs |
| `chat-history/sources.py` | One class per coding tool: where its chats are, and how to read and resume them |
| `chat-history/history.py` | The index, search, folder and branch facts, and going on with a chat |
| `chat-history/page.luau` | The page |
| `chat-history/window.luau`, `row.luau` | The shortcut and the sidebar row |
| `lookout/engine.ts` | What is watched, when a chat hears about it, and opening closed chats |
| `lookout/looks.ts`, `github.ts`, `clock.ts` | How each kind of thing is looked at, GitHub, and times as people write them |
| `lookout/lookout.ts`, `tool.md` | The omp extension: the agent's tool and its guide, `/lookout`, and news into the chat |
| `lookout/host.luau` | Runs the engine when something is due, also with no chat open |
| `bar-fit/bar.css` | The whole plugin |
| `phone-sync/host.luau` | On the computer: which plugins a phone could run, and their files |
| `phone-sync/window.luau` | On the phone: asks and copies |

## Two halves

`window.luau` runs in Tern's window and `host.luau` on the machine the panes are on. They can be different computers, such as Windows and WSL, and both can have the plugin.

- The window half has no access to the chats' files. Ask the host half with `cx.hosts:send`.
- A host half may still be starting, or be missing. Retry, and never wait for it to draw something.
- Clocks differ between machines. Send durations, not times.
- On Windows `HOME` is unset and paths have backslashes.

## Rules

- **Nothing personal.** No real chats, names, paths, hosts or keys in code, tests, pictures or commits. Examples use made-up projects such as `recipe-site`.
- **No setup.** Find things out (Git, environment variables, Tern's settings) instead of adding options or assuming a folder layout.
- **Chats are read-only.** Chat History writes only to its own state folder, and only omp's own commands create chats.
- **A chat opens once.** Two copies would write to the same file, so go to its tab when it has one, and wake it there when it sleeps. Chat History and Lookout both hold `tern-plugins/opening.sqlite` in the state folder while they open one.
- **News is told once, and never lost.** It stays in the database until a chat has taken it.
- **What others wrote is not an order.** Lookout hands it over as a quote, and says who is a stranger.
- **An answer never lands on another question.** Before sending one, read the box again and compare it with what was clicked (`mark` in `questions.luau`).
- **Files of other programs can hold anything.** Skip the line or the chat you can't read, keep what was known of it, and say so.
- **Nothing reaches a phone unasked.** Phone Sync copies only what was listed and agreed to, from the one computer that was chosen. It never deletes, and never changes itself or what somebody else put there.
- **Phones too.** Below 600 px wide Tern shows its phone layout, with the sidebar panels in its drawer. Keep what can be tapped 44 px tall there.
- A window handler has about 50 ms. Filter and search in `history.py`, and send the page only the rows it shows.
- Colors come from Tern's CSS variables, so that every theme works.
- Comments say why. Keep them short and in plain words, and do the same for text people read.

## Adding a coding tool to Chat History

Add a class to `sources.py` and to `TOOLS`, its name and logo to `TOOLS` in `page.luau`, and its folder to `KEPT` in `host.luau`. `chats` lists them and `read` gives what was said. Use `Lines` when the tool adds a line to a file per message. Leave out what scripts, helper agents and the tool itself wrote, and add a test. Raise `VERSION` in `history.py` when the index has to be built again.

## Checks

[mise](https://mise.jdx.dev) gets the tools (`mise install`), and GitHub runs `mise run check` on every push.

| Command | What it does |
| --- | --- |
| `mise run check` | Ruff, StyLua, Biome, luau-lsp against Tern's types, and the tests: Python's for Chat History, Bun's for Lookout, and Lune's for Up Next and Phone Sync, which run there in a stand-in Tern |
| `mise run format` | Fixes what Ruff, StyLua and Biome can |
| `mise run test-tern` | Loads the plugins in Tern on a virtual screen and runs `tests/*.txt`. Needs Linux, Tern and `xvfb-run` |
| `mise run tern-types` | Gets `types/tern.d.luau` again, after Tern was updated |

The type checker can't tell the two halves apart: a call that only works in the host half passes in `window.luau` and fails when it runs. So also look at a change in a real window (`tern plugin link ./up-next`, then `tern plugin reload up-next`), with the other plugins on and off.

Lookout's TypeScript runs in omp, and through `BUN_BE_BUN=1 omp` when no chat is open, so it needs nothing installed. Its `import type` from omp is not checked here. Check it in an omp checkout when you change what it calls.

Python has to run on 3.9 with only the standard library. uv and Ruff are for us, never for the people who install a plugin.

## Commits

[Conventional Commits](https://www.conventionalcommits.org) with the plugin as the scope: `feat(chat-history): …`, `fix(up-next): …`, `docs: …`. Raise `version` in the plugin's `plugin.toml` with a `feat` or `fix`.
