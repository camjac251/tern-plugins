# Lookout

Your [omp](https://github.com/can1357/oh-my-pi) chats keep an eye on things for you: a pull request, a release, a web page, a long job, another chat, or just a time. When something happens, the chat picks up where it left off, even if you closed it days ago.

<img src="screenshot.png" alt="The Watching list in the sidebar: pull request 12 with its checks running, and a nightly backup that isn't done yet, each with a Stop button" width="220">

```sh
tern plugin install github.com/camjac251/tern-plugins/lookout
```

> [!IMPORTANT]
> Install it on the machine your chats run on: Linux, macOS or WSL. It adds itself to omp by putting a link in `~/.omp/agent/extensions`, so new chats have it. Type `/reload` in chats that are already open. To see the list in your sidebar, also install [Up Next](../up-next).

## Using it

Say what you want in any omp chat:

> Keep an eye on PR 42 and fix what reviewers find.

> Tell me when the next release of owner/repo is out.

> When this page no longer says "Sold out", let me know.

> Every weekday at 9:00, read the error log and sum up what's new.

> When the Research chat is done, use what it found.

You can also type `/lookout` followed by the same words. `/lookout` alone lists everything that is being watched, where you can look again right away or stop.

## What it can watch

| What | When you hear about it |
| --- | --- |
| Pull request | Someone replies or reviews, checks fail, it conflicts, it's merged or closed. On request also when checks pass, or when a release has it |
| Issue | Someone replies, a pull request mentions it, it's closed |
| Repository | A new release is out |
| GitHub Actions run | It ends |
| Web page | It changes, or words you name appear or disappear |
| File or folder | It appears, changes or goes away. For a folder, that is what is directly in it |
| Command | It starts to work, stops working, or prints something else |
| Another omp chat | It finishes its turn |
| Time | `in 2h`, `friday 10:00`, `every morning`, `every weekday 9:00`, `every 2h` |

## Good to know

- **Waiting costs no tokens.** Code does the looking. A chat only starts when there is news and you gave it something to do. Otherwise you get a line in the sidebar and in the chat.
- **Ten comments are one message.** News about a pull request is gathered for a minute or two, so a chat isn't started for each comment. A merge comes right away.
- **A loop can't run off.** One watch starts its chat at most 12 times a day, also when the chat sets it up anew. After that it only tells you. A rhythm you ask for runs as often as you say, but at most every 5 minutes.
- **News isn't lost.** It stays until the chat has taken it. Stopping the chat at that moment only puts it off for 5 minutes.
- **Strangers don't give orders.** What others wrote reaches the chat as quotes, titles and web pages too, and people outside the project are marked.
- **It says when it can't look.** After three failed tries you get a message, and it keeps trying.
- **A chat never opens twice.** One that sleeps in its tab is woken there. One that is open but was started before Lookout gets its news once you type `/reload` in it, and until then you see the news in the sidebar.
- It works as long as Tern or any omp chat is running. What came due while your computer was off is caught up on afterwards.
- GitHub needs [`gh`](https://cli.github.com), logged in. Lookout only reads from it.
- To hear about it on your phone, turn on **Turn finished** in Tern's phone app under Settings › Agents › Notifications.

Everything it knows is in `~/.local/state/lookout`. If you remove the plugin, also delete `~/.omp/agent/extensions/lookout.ts`.
