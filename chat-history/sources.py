"""Where each coding tool keeps its chats, and how to read them.

A tool lists its chats with `chats(known)`: one dict each, with at least `path` (its key) and `stamp`, which changes when
the chat does. `known` has the stamps from last time, so that a chat that did not change costs no reading. `read` goes
through a chat from where the last reading ended and gives ("user" or "assistant", time, text) for what was said, and
("title", "branch", ...) for what it finds out on the way. Chats nobody typed in, such as those scripts start, are left out.

These files belong to other programs, which change them as they like: a line in an unknown shape is skipped, and a file that
can't be opened or is half written raises OSError or ValueError, which keeps what was known of it.
"""

import contextlib
import json
import os
import re
import sqlite3
from contextlib import closing
from datetime import datetime
from functools import partial
from pathlib import Path
from urllib.parse import unquote, urlparse

HOME = Path.home()


def seconds(stamp):
    """A time as seconds: ISO text, or a number of seconds or milliseconds."""
    if isinstance(stamp, (int, float)):
        return stamp / 1000 if stamp > 1e11 else stamp
    try:
        return datetime.fromisoformat(stamp.replace("Z", "+00:00")).timestamp()
    except (AttributeError, ValueError, OverflowError):
        return None


def parsed(line):
    """The entry a line holds, or an empty one."""
    try:
        entry = json.loads(line)
    except (TypeError, ValueError, RecursionError):
        return {}
    return entry if isinstance(entry, dict) else {}


def words(value):
    return value if isinstance(value, str) else ""


def described(chat, head):
    """A chat with what its file says about it. One that can't be read now gets a stamp of its own, so that it is asked again."""
    try:
        return chat | head()
    except (OSError, ValueError):
        return chat | {"stamp": chat["stamp"] + ":unread"}


def texts(content):
    """What is written in a message: its text, or the text parts of it."""
    if isinstance(content, str):
        return [content]
    return [
        part["text"]
        for part in (content if isinstance(content, list) else [])
        if isinstance(part, dict) and isinstance(part.get("text"), str) and part.get("type") in (None, "text", "input_text", "output_text")
    ]


# What tools add to a message as if you had typed it: notes in tags, and the project's instructions.
ADDED = re.compile(r"\s*(<[a-z_-]+[ >]|# AGENTS\.md|Caveat: |\[Request interrupted)", re.I)


def typed(content):
    return "\n".join(text for text in texts(content) if not ADDED.match(text)).strip()


def rows(path, query):
    with closing(sqlite3.connect(f"file:{path}?mode=ro", uri=True, timeout=5)) as db:
        db.row_factory = sqlite3.Row
        return db.execute(query).fetchall()


class Lines:
    """A tool that adds a line to a file for everything that happens in a chat."""

    def read(self, path, start):
        """Gives (place, what, time, value) for each line that says something, up to the last whole line."""
        with open(path, "rb") as file:
            file.seek(start)
            for line in file:
                if not line.endswith(b"\n"):
                    break
                start += len(line)
                if not self.worth(line[:700]):
                    continue
                try:
                    said = list(self.said(parsed(line)))
                except (AttributeError, KeyError, TypeError):
                    continue
                for what, at, value in said:
                    yield start, what, at, words(value)
            yield start, None, None, None

    def files(self, found, known):
        """The files that changed, with their stamp, and those that did not."""
        for path in found:
            try:
                stat = path.stat()
            except OSError:
                continue
            stamp = f"{stat.st_mtime}:{stat.st_size}"
            yield path, stamp, known.get(str(path)) == stamp, stat


class Omp(Lines):
    id, program = "omp", "omp"

    def __init__(self, root):
        self.root = root

    def chats(self, known):
        for path, stamp, same, stat in self.files((self.root / "sessions").glob("*/*_*.jsonl"), known):
            chat = {"path": str(path), "stamp": stamp, "size": stat.st_size, "at": stat.st_mtime}
            if not same:
                chat = described(chat | {"id": path.stem.split("_", 1)[1]}, partial(self.head, path))
            yield chat

    def head(self, path):
        """omp rewrites the title in place, in the first line."""
        title = cwd = ""
        with open(path, "rb") as file:
            for _ in range(3):
                line = parsed(file.readline())
                if line.get("type") == "title":
                    title = words(line.get("title")) or title
                elif line.get("type") == "session":
                    title, cwd = title or words(line.get("title")), words(line.get("cwd"))
        return {"title": re.sub(r"^[^\x00-\x7f]+ [A-Z0-9]+: ", "", title), "cwd": cwd}

    def worth(self, start):
        return (start.startswith(b'{"type":"message"') and b'"role":"toolResult"' not in start) or (
            start.startswith(b'{"type":"custom"') and b'"foreign_session_import"' in start
        )

    def said(self, entry):
        if entry.get("type") == "custom":
            yield "copy of", None, (entry.get("data") or {}).get("sourceId") or ""
            return
        message = entry.get("message") or {}
        role = message.get("role")
        # What another program or agent sent is not something you said.
        if role in ("user", "assistant") and message.get("attribution") != "agent":
            text = "\n".join(texts(message.get("content"))).strip()
            if text and not (role == "user" and text.startswith(("<command-", "<local-command"))):
                yield role, seconds(entry.get("timestamp")), text

    def resume(self, chat):
        return [self.program, "-r", chat["id"]]


class Pi(Omp):
    id, program = "pi", "pi"

    def resume(self, chat):
        return [self.program, "--session", chat["path"]]


class Claude(Lines):
    id, program = "claude", "claude"

    def __init__(self, root):
        self.root = root

    def chats(self, known):
        for path, stamp, same, stat in self.files((self.root / "projects").glob("*/*.jsonl"), known):
            chat = {"path": str(path), "stamp": stamp, "size": stat.st_size, "at": stat.st_mtime}
            if not same:
                chat = described(chat | {"id": path.stem}, partial(self.head, path))
            yield chat

    def head(self, path):
        title = ""
        with contextlib.suppress(OSError, ValueError, AttributeError):  # a title you gave it, which Claude Code keeps beside the chat
            title = words(json.loads((path.with_suffix("") / "custom-title.json").read_text()).get("customTitle"))
        with open(path, "rb") as file:
            for _, line in zip(range(60), file):
                entry = parsed(line)
                if words(entry.get("cwd")):
                    return {"title": title, "cwd": entry["cwd"], "script": str(entry.get("entrypoint")).startswith("sdk")}
        return {"title": title, "cwd": "", "script": False}

    def worth(self, start):
        return (
            b'"type":"user"' in start
            or b'"role":"assistant"' in start
            or b'"type":"custom-title"' in start
            or b'"type":"ai-title"' in start
        ) and b'"type":"tool_result"' not in start

    def said(self, entry):
        kind = entry.get("type")
        if kind == "custom-title":
            yield "title", None, entry.get("customTitle") or ""
        elif kind == "ai-title":
            yield "title if none", None, entry.get("aiTitle") or ""
        elif kind in ("user", "assistant") and not (entry.get("isMeta") or entry.get("isSidechain") or entry.get("isCompactSummary")):
            text = typed((entry.get("message") or {}).get("content"))
            if text:
                yield "branch", None, entry.get("gitBranch") or ""
                yield kind, seconds(entry.get("timestamp")), text

    def resume(self, chat):
        return [self.program, "--resume", chat["id"]]


class Codex(Lines):
    id, program = "codex", "codex"

    def __init__(self, root):
        self.root = root

    def chats(self, known):
        states = sorted(self.root.glob("state_*.sqlite"), key=lambda path: int(re.sub(r"\D", "", path.stem) or 0))
        if not states:
            return
        threads = {row["rollout_path"]: dict(row) for row in rows(states[-1], "SELECT * FROM threads")}
        for path, stamp, _, stat in self.files(map(self.root.joinpath, threads), known):
            row = threads.get(str(path)) or threads.get(str(path.relative_to(self.root))) or {}
            title = (row.get("title") or "").strip().split("\n")[0]
            stamp += ":" + title
            chat = {"path": str(path), "stamp": stamp, "size": stat.st_size, "at": stat.st_mtime}
            if known.get(str(path)) != stamp:
                chat |= {
                    "id": row["id"],
                    "title": title[:200],
                    "cwd": row.get("cwd") or "",
                    "branch": row.get("git_branch") or "",
                    "script": row.get("source") not in ("cli", "vscode") or (row.get("thread_source") or "user") != "user",
                }
            yield chat

    def worth(self, start):
        return b'"type":"response_item"' in start and b'"type":"message"' in start and b'"role":"developer"' not in start

    def said(self, entry):
        message = entry.get("payload") or {}
        text = typed(message.get("content"))
        if text and message.get("role") in ("user", "assistant"):
            yield message["role"], seconds(entry.get("timestamp")), text

    def resume(self, chat):
        return [self.program, "resume", chat["id"]]


class Antigravity(Lines):
    id, program = "agy", "agy"
    WROTE = re.compile(r"<USER_REQUEST>\s*(.*?)\s*</USER_REQUEST>", re.S)

    def __init__(self, root):
        self.root = root

    def chats(self, known):
        index = self.root / "conversation_summaries.db"
        if not index.exists():
            return
        listed = {}
        for row in rows(
            index,
            "SELECT conversation_id, title, preview, workspace_uris FROM conversation_summaries"
            " WHERE coalesce(parent_conversation_id, '') = ''",
        ):
            listed[self.root / "brain" / row[0] / ".system_generated/logs/transcript.jsonl"] = row
        for path, stamp, _, stat in self.files(listed, known):
            id_, title, preview, folders = listed[path]
            title = (title or preview or "").strip().split("\n")[0][:200]
            stamp += ":" + title
            chat = {"path": str(path), "stamp": stamp, "size": stat.st_size, "at": stat.st_mtime}
            if known.get(str(path)) != stamp:
                folder = re.search(r"file://[^\"',\]\s]+", folders or "")
                chat |= {"id": id_, "title": title, "cwd": unquote(urlparse(folder[0]).path) if folder else ""}
            yield chat

    def worth(self, start):
        return b'"USER_INPUT"' in start or b'"PLANNER_RESPONSE"' in start

    def said(self, entry):
        text = entry.get("content") or ""
        if entry.get("type") == "USER_INPUT":
            wrote = self.WROTE.search(text)
            text = wrote[1] if wrote else typed(text)
        if text.strip():
            yield "user" if entry.get("type") == "USER_INPUT" else "assistant", seconds(entry.get("created_at")), text.strip()

    def resume(self, chat):
        return [self.program, "--conversation", chat["id"]]


class Gemini:
    id, program = "gemini", "gemini"

    def __init__(self, root):
        self.root = root

    def chats(self, known):
        for path, stamp, same, stat in Lines().files((self.root / "tmp").glob("*/chats/session-*.json*"), known):
            chat = {"path": str(path), "stamp": stamp, "size": stat.st_size, "at": stat.st_mtime}
            if not same:
                chat = described(chat, partial(self.head, path))
            yield chat

    def head(self, path):
        head, _ = self.load(path)
        try:
            cwd = (path.parent.parent / ".project_root").read_text().strip()
        except OSError:
            cwd = ""
        return {"id": words(head.get("sessionId")) or path.stem, "title": "", "cwd": cwd, "script": head.get("kind", "main") != "main"}

    def load(self, path):
        """Older versions kept one object, newer ones a line for each message and for each change to the head."""
        text = path.read_text()
        if path.suffix == ".json":
            head = json.loads(text)
            if not isinstance(head, dict):
                raise ValueError("not a chat")
            messages = head.get("messages")
            return head, [one for one in messages if isinstance(one, dict)] if isinstance(messages, list) else []
        head, messages = {}, {}
        for entry in map(parsed, text.split("\n")):  # the last line may still be half written
            if "sessionId" in entry:
                head = entry
            elif words(entry.get("id")):
                messages[entry["id"]] = entry  # a later line with the same id replaces it
        return head, list(messages.values())

    def read(self, path, start):
        for message in self.load(Path(path))[1]:
            role = {"user": "user", "gemini": "assistant"}.get(message.get("type"))
            text = typed(message.get("content"))
            if role and text and not (role == "user" and text.startswith("/")):
                yield 0, role, seconds(message.get("timestamp")), text
        yield os.path.getsize(path), None, None, None

    def resume(self, chat):
        return [self.program, "--resume", chat["id"]]


class OpenCode:
    id, program = "opencode", "opencode"

    def __init__(self, root):
        self.file = root / "opencode.db"

    def chats(self, known):
        if not self.file.exists():
            return
        for row in rows(self.file, "SELECT id, directory, title, time_updated FROM session WHERE parent_id IS NULL"):
            at = row["time_updated"] / 1000
            yield {
                "path": f"{self.file}#{row['id']}",
                "stamp": f"{at}:{row['title']}",
                "size": int(at),
                "at": at,
                "id": row["id"],
                "title": row["title"] or "",
                "cwd": row["directory"] or "",
            }

    def read(self, path, start):
        id_ = path.rsplit("#", 1)[1].replace("'", "")
        last = 0
        for row in rows(
            self.file,
            "SELECT message.data AS message, part.data AS part, part.time_created AS at FROM part"
            f" JOIN message ON message.id = part.message_id WHERE part.session_id = '{id_}' ORDER BY part.id",
        ):
            part, role = parsed(row["part"]), parsed(row["message"]).get("role")
            last = row["at"]
            text = words(part.get("text")).strip()
            if text and part.get("type") == "text" and not part.get("synthetic") and role in ("user", "assistant"):
                yield 0, role, seconds(row["at"]), text
        yield last, None, None, None

    def resume(self, chat):
        return [self.program, "--session", chat["id"]]


def env(name, default):
    return Path(os.environ.get(name) or default)


TOOLS = {
    tool.id: tool
    for tool in (
        Omp(env("PI_CODING_AGENT_DIR", HOME / ".omp/agent")),
        Claude(env("CLAUDE_CONFIG_DIR", HOME / ".claude")),
        Codex(env("CODEX_HOME", HOME / ".codex")),
        Antigravity(HOME / ".gemini/antigravity-cli"),
        Gemini(HOME / ".gemini"),
        OpenCode(env("XDG_DATA_HOME", HOME / ".local/share") / "opencode"),
        Pi(HOME / ".pi/agent"),
    )
}
