# Chat History

The chats you had with all your coding tools, on one page. Search what was said in them, see which folder and branch each one was on, and pick any of them up again.

![The page: projects on the left, chats from several tools in the middle, and where the selected chat was and how it ended on the right](screenshot.png)

```sh
tern plugin install github.com/camjac251/tern-plugins/chat-history
```

> [!IMPORTANT]
> If your chats are on another machine, install it there as well. That machine needs Linux or macOS and Python 3.9 or later.

## Using it

Press <kbd>Ctrl</kbd>+<kbd>Alt</kbd>+<kbd>H</kbd> or click History under your tabs, then type to search names, folders, branches and everything that was said. Pick a tool above the list or a project beside it to see only those chats.

| Key | What it does |
| --- | --- |
| <kbd>Enter</kbd> | Goes on with the chat in omp, or goes to its tab if it's already open |
| <kbd>Ctrl</kbd>+<kbd>Enter</kbd> | Opens it in the tool it came from |
| <kbd>Shift</kbd>+<kbd>Enter</kbd> | Like <kbd>Enter</kbd>, in a tab behind this page |
| <kbd>Tab</kbd> | Shows the chats of the next tool |
| <kbd>Esc</kbd> | Clears the search, then closes the page |

## Which tools

| Tool | Goes on in omp | Opens in its own tool |
| --- | --- | --- |
| [omp](https://github.com/can1357/oh-my-pi) | yes | |
| Claude Code | as a copy, with its tool calls | yes |
| Codex, Antigravity, Gemini, OpenCode, Pi | as a copy of what was said | yes |

> [!NOTE]
> Going on in omp leaves the original alone. The copy is made once, so the next time you go back to the same one, unless the original has moved on since.

Without omp, <kbd>Enter</kbd> opens the chat in its own tool.

> [!TIP]
> If you turned on Settings › Agents › ACP chats in Tern, Claude Code, Codex, Antigravity, OpenCode and Pi open in Tern's own chat view.

Chats that scripts and helper agents started are left out, and so are chats in `/tmp`.

## Folders and branches

Claude Code and Codex write down which branch a chat was on. omp doesn't, so for its chats the page shows the branch the folder is on now, and says so. A chat in a Git worktree also shows which repository the worktree belongs to.

## Your chats stay on your machine

The plugin only reads what your tools saved, and copies what was said into a search index at `~/.local/state/chat-history`. Nothing is sent anywhere. The first reading can take a few minutes if you have gigabytes of chats, and you can use the page meanwhile. You can delete that folder at any time, and it's built again the next time you open the page.

If a chat can't be read, the page says so at the top, keeps what it knew of that chat, and tries again later.
