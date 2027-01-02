# tern-plugins

Five plugins for [Tern](https://stencil.so/tern), Stencil's terminal, made for having a lot of coding agents open at once. Each one works on its own, so install only what you want.

| Plugin | What it does | Shortcut |
| --- | --- | --- |
| [**Chat History**](#chat-history) | Finds any chat you had with your coding tools and picks it up again | <kbd>Ctrl</kbd>+<kbd>Alt</kbd>+<kbd>H</kbd> |
| [**Up Next**](#up-next) | Lists the agents that need you, and lets you answer them from the sidebar | |
| [**Lookout**](#lookout) | Watches pull requests, releases, pages and more for your omp chats, and brings them back when there is news | |
| [**Bar fit**](#bar-fit) | Keeps the bottom bar readable when the window is narrow | |
| [**Phone Sync**](#phone-sync) | Copies your plugins to Tern on your phone, and asks you first | |

![Chat History: projects on the left, chats from omp, Claude Code and Codex in the middle, and where the selected chat was and how it ended on the right](chat-history/screenshot.png)

<sub>All chats in these pictures are made up.</sub>

## Chat History

Lists the chats saved by omp, Claude Code, Codex, Antigravity, Gemini, OpenCode and Pi on one page. You can search everything that was said, and see which folder, branch and worktree a chat was on before you open it. Go on with it in omp, or in the tool it came from.

```sh
tern plugin install github.com/camjac251/tern-plugins/chat-history
```

Open it with <kbd>Ctrl</kbd>+<kbd>Alt</kbd>+<kbd>H</kbd> or from the sidebar. [More about Chat History](chat-history)

## Up Next

<img src="up-next/screenshot.png" alt="The list under the tabs: a question with its choices, and a field to type an answer" width="200" align="right">

A line under your tabs says how many agents need you. Open it to see what each one asks, and pick a choice, type an answer or allow a command without leaving the tab you're in. Below that are the chats that finished while you were elsewhere, and the ones still working.

It also keeps tab titles short, and <kbd>Ctrl</kbd>+<kbd>Alt</kbd>+<kbd>Shift</kbd>+<kbd>Z</kbd> hides every name in the sidebar before you share your screen.

```sh
tern plugin install github.com/camjac251/tern-plugins/up-next
```

[More about Up Next](up-next)

<br clear="right">

## Lookout

<img src="lookout/screenshot.png" alt="The list of what is being watched: a pull request with its checks running, and a backup that isn't done yet" width="200" align="right">

Tell an omp chat what to wait for, such as "keep an eye on PR 42 and fix what reviewers find". Code does the looking, so waiting costs no tokens. When something happens the chat goes on with it, also after you closed it.

It watches pull requests, issues, releases, web pages, files, commands, other chats and times. What is being watched shows in Up Next.

```sh
tern plugin install github.com/camjac251/tern-plugins/lookout
```

[More about Lookout](lookout)

<br clear="right">

## Bar fit

Tern cuts off whatever doesn't fit in the bottom bar. This shortens the items step by step instead, and a usage limit that is almost used up always stays complete.

```sh
tern plugin install github.com/camjac251/tern-plugins/bar-fit
```

[More about Bar fit](bar-fit)

## Phone Sync

Up Next and Chat History also work in Tern on a phone, with buttons made for fingers. Tern can't install plugins there, so this copies them from your computer, each time after asking you. Read [whether that is safe for you](phone-sync#is-it-safe) first.

```sh
tern plugin install github.com/camjac251/tern-plugins/phone-sync
```

[How to set it up](phone-sync)

## Good to know

> [!IMPORTANT]
> If your agents run on another machine, such as WSL or a server you connect to, install Up Next and Chat History there too. Part of each runs in the window, and part runs where the chats are. Lookout only needs to be there.

> [!NOTE]
> Nothing about your chats leaves your machine. Chat History keeps its search index in `~/.local/state/chat-history`. Lookout only asks GitHub, or the page you name, for what it watches.

To update a plugin, run its install command again with `--force`.

| Tested with | Version |
| --- | --- |
| Tern on Windows and Linux | 1.0.8 |
| [omp](https://github.com/can1357/oh-my-pi) | 19.9.1 |

<details>
<summary><b>Working on them</b></summary>

`tern plugin link ./up-next` uses a plugin straight from your checkout, and `tern plugin reload up-next` loads your changes. With [mise](https://mise.jdx.dev), this gets the tools and runs every check:

```sh
mise install
mise run check
```

[AGENTS.md](AGENTS.md) explains how the code is laid out and what to watch for. Commit messages follow [Conventional Commits](https://www.conventionalcommits.org), with the plugin as the scope: `fix(up-next): …`.

</details>

## License

[MIT](LICENSE)
