"""The chats of every coding tool on this machine, for the Chat History page: list, search, read and resume them.

Reading them all takes a while, so what was said is copied into an index that only reads what a chat gained since. The
index can be deleted; it is built again.
"""

import fcntl
import functools
import json
import os
import re
import shutil
import sqlite3
import subprocess
import sys
import uuid
from collections import Counter
from datetime import datetime, timezone
from pathlib import Path

from sources import TOOLS

HOME = Path.home()
STATE = Path(os.environ.get("XDG_STATE_HOME") or HOME / ".local/state") / "chat-history"
SCRATCH = ("/tmp/", "/var/tmp/")  # chats that scripts and tests start
PROGRAMS = (HOME / ".local/bin", HOME / ".bun/bin", HOME / ".opencode/bin", Path("/opt/homebrew/bin"), Path("/usr/local/bin"))
NATIVE = ("claude", "codex", "agy", "opencode", "pi")  # the tools Tern can show in its own chat
TURNS = 8
FOUND = 200
RESUMED = re.compile(r"(?:-r|-s|resume|--conversation|--session)[ =](?:\w+:)?([\w-]{8,})")
VERSION = 1
SCHEMA = """
CREATE TABLE chats(path TEXT PRIMARY KEY, tool TEXT, id TEXT, title TEXT DEFAULT '', cwd TEXT DEFAULT '', branch TEXT DEFAULT '',
  script INTEGER DEFAULT 0, copy_of TEXT DEFAULT '', stamp TEXT, size INTEGER, done TEXT DEFAULT '', read INTEGER DEFAULT 0, at REAL, first TEXT DEFAULT '');
CREATE INDEX chats_id ON chats(id);
CREATE TABLE said(n INTEGER PRIMARY KEY, path TEXT, role TEXT, at REAL, text TEXT);
CREATE INDEX said_path ON said(path, n);
CREATE VIRTUAL TABLE words USING fts5(text, content='said', content_rowid='n', tokenize='unicode61 remove_diacritics 2', prefix='2 3');
CREATE TRIGGER said_in AFTER INSERT ON said BEGIN INSERT INTO words(rowid, text) VALUES (new.n, new.text); END;
CREATE TRIGGER said_out AFTER DELETE ON said BEGIN INSERT INTO words(words, rowid, text) VALUES ('delete', old.n, old.text); END;
"""


def connect():
    STATE.mkdir(mode=0o700, parents=True, exist_ok=True)
    path = STATE / "index.sqlite"
    path.touch(mode=0o600)
    db = sqlite3.connect(path, timeout=20)
    db.row_factory = sqlite3.Row
    db.execute("PRAGMA journal_mode=WAL")
    if db.execute("PRAGMA user_version").fetchone()[0] != VERSION:
        with locked():
            if db.execute("PRAGMA user_version").fetchone()[0] != VERSION:
                for table in ("words", "said", "chats"):
                    db.execute(f"DROP TABLE IF EXISTS {table}")
                db.executescript(SCHEMA + f"PRAGMA user_version = {VERSION};")
    return db


def locked():
    lock = open(STATE / "lock", "w")  # noqa: SIM115 - held until the caller lets go of it
    fcntl.flock(lock, fcntl.LOCK_EX)
    return lock


def names(db):
    """Brings the list up to date without reading what was said."""
    with db:
        for tool in TOOLS.values():
            known = dict(db.execute("SELECT path, stamp FROM chats WHERE tool = ?", (tool.id,)))
            try:
                for chat in tool.chats(known):
                    path = chat["path"]
                    if known.pop(path, None) != chat["stamp"]:
                        chat = {"tool": tool.id, **chat}
                        db.execute(
                            f"INSERT INTO chats({', '.join(chat)}) VALUES ({', '.join('?' * len(chat))}) ON CONFLICT(path) DO UPDATE SET "
                            # What was said gives a better time and title than the file does.
                            + ", ".join(
                                f"{key} = excluded.{key}"
                                for key in chat
                                if key not in ("path", "at") and not (key == "title" and not chat[key])
                            ),
                            [int(value) if isinstance(value, bool) else value for value in chat.values()],
                        )
            except (OSError, sqlite3.Error) as err:  # a tool that cannot be read keeps what was known of it
                print(f"{tool.id}: {err}", file=sys.stderr)
                continue
            for path in known:
                db.execute("DELETE FROM said WHERE path = ?", (path,))
                db.execute("DELETE FROM chats WHERE path = ?", (path,))


def read_on(db, chat):
    """Adds what a chat gained since it was last read."""
    tool, path, start = TOOLS[chat["tool"]], chat["path"], chat["read"]
    whole = not hasattr(tool, "worth")  # kept in one piece, so read anew
    if whole or chat["size"] < start:
        start = 0
    said, facts = [], {}
    for place, what, at, value in tool.read(path, start):
        end = place
        if what in ("user", "assistant"):
            said.append((path, what, at, value))
        elif what:
            facts[what] = value
    title = facts.get("title") or chat["title"] or facts.get("title if none") or ""
    first = chat["first"] if start else ""
    first = first or next((text[:200] for _, role, _, text in said if role == "user"), "")
    times = [at for _, _, at, _ in said if at]
    with db:
        if not start:
            db.execute("DELETE FROM said WHERE path = ?", (path,))
        db.executemany("INSERT INTO said(path, role, at, text) VALUES (?, ?, ?, ?)", said)
        db.execute(
            "UPDATE chats SET done = stamp, read = ?, at = coalesce(?, at), first = ?, title = ?, branch = ?, copy_of = ? WHERE path = ?",
            (
                end,
                max(times, default=None),
                first,
                title,
                facts.get("branch") or chat["branch"],
                facts.get("copy of") or chat["copy_of"],
                path,
            ),
        )


def behind(db):
    return db.execute("SELECT * FROM chats WHERE done <> stamp AND NOT script ORDER BY at DESC").fetchall()


def program(name):
    """Where a tool's program is. Tern's service may not know your shell's folders."""
    return shutil.which(name) or next((str(folder / name) for folder in PROGRAMS if os.access(folder / name, os.X_OK)), None)


def tern(*args):
    return subprocess.run([os.environ.get("TERN_EXE") or program("tern") or "tern", *args], capture_output=True, text=True, timeout=20)


def opened():
    """Chat → the pane it is open in, asleep or not."""
    found = {}

    def walk(node):
        if isinstance(node, list):
            for each in node:
                walk(each)
        elif isinstance(node, dict):
            path, pane = node.get("omp_session_file"), node.get("pane") or node.get("id")
            if pane and node.get("exited") is None:
                if path:
                    found[Path(path).stem.split("_", 1)[-1]] = pane
                # Other tools, and an omp that is still starting, show which chat they have by how they were started.
                elif asked := RESUMED.search(node.get("command") or " ".join(node.get("args") or [])):
                    found.setdefault(asked[1], pane)
            for each in node.values():
                walk(each)

    try:
        walk(json.loads(tern("inspect", "--json").stdout))
    except (OSError, ValueError, subprocess.SubprocessError):
        return None
    return found


def short(path):
    return "~" + str(path)[len(str(HOME)) :] if Path(path).is_relative_to(HOME) else str(path)


@functools.cache
def place(cwd):
    """What a folder is part of: the checkout, the repository's own folder, and the branch checked out there now."""
    folder = Path(cwd)
    spot = {"name": "~" if not cwd or folder == HOME else folder.name, "gone": bool(cwd) and not folder.is_dir()}
    known = re.search(r"^(.*/([^/]+))/\.?worktrees/", cwd)
    for each in (folder, *folder.parents) if cwd else ():
        if each == HOME:  # a home folder kept in git is not the project of everything in it
            break
        git = each / ".git"
        try:
            if not git.exists():
                continue
            own = main = git
            if git.is_file():  # a worktree: names its own folder, which names the repository's
                own = Path(os.path.normpath(each / git.read_text().removeprefix("gitdir:").strip()))
                shared = own / "commondir"
                main = Path(os.path.normpath(own / shared.read_text().strip())) if shared.is_file() else git
            repo = main.parent if main.name.startswith(".") else main
            head = (own / "HEAD").read_text().strip()
            spot |= {
                "name": repo.name.removesuffix(".git"),
                "top": str(each),
                "worktree": own != main and main != git,
                "main": str(repo),
                "branch": head.removeprefix("ref: refs/heads/") if head.startswith("ref:") else head[:8],
            }
            break
        except OSError:
            continue
    if known:
        spot |= {"name": known[2], "worktree": True, "main": known[1]}
    return spot


def brief(path, most=52):
    """A folder in one short line: its end says more than its middle."""
    if len(path) <= most:
        return path
    parts = path.split("/")
    for cut_ in range(2, len(parts)):
        line = "/".join([parts[0], "…", *parts[cut_:]])
        if len(line) <= most or cut_ == len(parts) - 1:
            return line


def label(chat):
    return (chat["title"] or chat["first"].split("\n")[0] or "No title").strip()


def find(db, query="", tool="", project="", limit=150, **_):
    """The chats to show, newest first, and how many each tool and project has. Projects come in the order you last used them."""
    panes, shown, seen, copies = opened(), [], set(), {}
    for chat in db.execute(
        "SELECT tool, id, title, cwd, branch, at, first, copy_of FROM chats WHERE NOT script AND id <> '' AND (first <> '' OR done = '') ORDER BY at DESC"
    ):
        if chat["id"] in seen or (chat["cwd"] + "/").startswith(SCRATCH):
            continue
        seen.add(chat["id"])
        shown.append(chat)
        if chat["copy_of"]:
            copies.setdefault(chat["copy_of"], chat)
    home = {chat["id"]: place(chat["cwd"]) for chat in shown}
    here = [chat for chat in shown if not project or home[chat["id"]]["name"] == project]
    tools = Counter(chat["tool"] for chat in here)
    projects = Counter(home[chat["id"]]["name"] for chat in shown if not tool or chat["tool"] == tool)
    here = [chat for chat in here if not tool or chat["tool"] == tool]
    passages = {}
    if query.strip():
        terms, named = query.lower().split(), []
        for chat in here:
            spot = home[chat["id"]]
            words = f"{label(chat)} {spot['name'].replace('-', ' ')} {chat['cwd']} {chat['branch'] or spot.get('branch', '')}".lower()
            if all(term in words for term in terms):
                named.append(chat)
        passages = search(db, query)
        taken, by_id = {chat["id"] for chat in named}, {chat["id"]: chat for chat in here}
        said = [by_id[id_] for id_ in passages if id_ in by_id and id_ not in taken]
        here = named + said
        groups = ["By name"] * len(named) + ["Said in the chat"] * len(said)
    else:
        groups = [None] * len(here)
    result = []
    for chat, group in zip(here[:limit], groups):
        spot = home[chat["id"]]
        result.append(
            {
                "id": chat["id"],
                "tool": chat["tool"],
                "name": label(chat)[:160],
                "path": brief(short(chat["cwd"])) if chat["cwd"] else "",
                # A chat's own branch, or that of its worktree, which stays on one. A repository's own folder may have moved on.
                "branch": chat["branch"] or (spot.get("branch") if spot.get("worktree") else None),
                "worktree": spot.get("worktree"),
                "project": spot["name"],
                "gone": spot["gone"],
                "at": chat["at"],
                "group": group,
                "passage": passages.get(chat["id"]),
                "pane": (panes or {}).get(chat["id"]),
                "copy": chat["id"] in copies,
                "copied": bool(chat["copy_of"]),
            }
        )
    return {
        "rows": result,
        "matches": len(here),
        "total": len(shown),
        "tools": [{"id": id_, "count": tools[id_]} for id_ in TOOLS if any(chat["tool"] == id_ for chat in shown)],
        "projects": [{"id": name, "count": count} for name, count in projects.items()],
        "left": len(behind(db)),
    }


def search(db, query):
    """Chats in which one message has every word, best match first, with that passage."""
    terms = re.findall(r"\w+", query)
    found = {}
    for id_, passage in (
        db.execute(
            "SELECT chats.id, snippet(words, 0, char(1), char(2), '…', 16) FROM words JOIN said ON said.n = words.rowid"
            " JOIN chats ON chats.path = said.path WHERE words MATCH ? ORDER BY rank LIMIT 3000",
            (" ".join(f'"{term}"*' for term in terms),),
        )
        if terms
        else ()
    ):
        found.setdefault(id_, " ".join(passage.split()))
        if len(found) == FOUND:
            break
    return found


def get(db, id_):
    return db.execute("SELECT * FROM chats WHERE id = ? ORDER BY at DESC", (id_,)).fetchone()


def cut(text, most):
    return text if len(text) <= most else text[:most].rsplit(" ", 1)[0] + " …"


def recap(id_):
    """What a chat was about, if omp wrote that down."""
    try:
        with sqlite3.connect(f"file:{TOOLS['omp'].root / 'history.db'}?mode=ro", uri=True, timeout=2) as db:
            row = db.execute("SELECT recap FROM session_recaps WHERE session_id = ? ORDER BY created_at DESC, id DESC", (id_,)).fetchone()
    except sqlite3.Error:
        return None
    return row and row[0]


def show(db, id_):
    """Where a chat was and how it ended: what you said, and what the agent said last before you spoke again."""
    chat = get(db, id_)
    turns = []
    for role, text in db.execute("SELECT role, text FROM said WHERE path = ? ORDER BY n DESC", (chat["path"],)):
        if turns and role == turns[-1]["role"] == "assistant":
            continue
        if len(turns) == TURNS:
            break
        turns.append({"role": role, "text": cut(text, 1200 if role == "assistant" else 600)})
    spot = place(chat["cwd"])
    began, sent = db.execute("SELECT min(at), sum(role = 'user') FROM said WHERE path = ?", (chat["path"],)).fetchone()
    origin = chat["copy_of"] and get(db, chat["copy_of"])
    return {
        "id": id_,
        "turns": turns[::-1],
        "recap": recap(id_),
        "folder": short(chat["cwd"]) if chat["cwd"] else None,
        "gone": spot["gone"],
        "main": short(spot["main"]) if spot.get("worktree") else None,
        "branch": chat["branch"] or None,
        "now": spot.get("branch"),
        "began": began,
        "sent": sent or 0,
        "from": (origin["tool"] if origin else None),
        "read": chat["done"] != "",
        "can": {"omp": program("omp") is not None, "own": program(TOOLS[chat["tool"]].program) is not None},
    }


def copy(db, chat, folder):
    """Makes an omp chat of another tool's. omp reads Claude Code's, so the others are first written the way it does."""
    path = chat["path"]
    if chat["tool"] != "claude":
        path, last = STATE / "copies" / f"{chat['id']}.jsonl", None
        path.parent.mkdir(mode=0o700, exist_ok=True)
        with open(path, "w", opener=lambda name, flags: os.open(name, flags, 0o600)) as file:
            for n, (role, at, text) in enumerate(db.execute("SELECT role, at, text FROM said WHERE path = ? ORDER BY n", (chat["path"],))):
                id_ = str(uuid.uuid5(uuid.NAMESPACE_OID, f"{chat['id']} {n}"))
                file.write(
                    json.dumps(
                        {
                            "parentUuid": last,
                            "isSidechain": False,
                            "type": role,
                            "uuid": id_,
                            "sessionId": chat["id"],
                            "cwd": str(folder),
                            "message": {"role": role, "content": [{"type": "text", "text": text}]},
                            "timestamp": datetime.fromtimestamp(at or chat["at"], timezone.utc)
                            .isoformat(timespec="milliseconds")
                            .replace("+00:00", "Z"),
                        }
                    )
                    + "\n"
                )
                last = id_
            file.write(json.dumps({"type": "custom-title", "customTitle": label(chat)[:200], "sessionId": chat["id"]}) + "\n")
    done = subprocess.run(
        [program("omp") or "omp", "session", "import-claude", str(path), "--cwd", str(folder)], capture_output=True, text=True, timeout=120
    )
    if chat["tool"] != "claude":
        Path(path).unlink()
    if done.returncode:
        raise RuntimeError((done.stderr or done.stdout).strip().split("\n")[-1] or "omp couldn't copy this chat.")
    return Path(done.stdout.strip().split("\n")[-1]).stem.split("_", 1)[1]


def native():
    """Whether Tern opens other tools in its own chat (Settings › Agents › ACP chats)."""
    try:
        folder = Path(os.environ.get("XDG_CONFIG_HOME") or HOME / ".config") / "tern"
        return json.loads((folder / "settings.json").read_text()).get("auto_acp") is True
    except (OSError, ValueError):
        return False


def resume(db, id_, how="omp", stay=False, **_):
    """Goes to the tab a chat is open in, else goes on with it in a new one: in omp, or in the tool it is from. A chat never
    opens twice, because both would write to the same file."""
    panes = opened()
    if panes is None:
        return {"error": "Tern didn't answer, so I can't tell whether this chat is already open."}
    chat = get(db, id_)
    tool = TOOLS[chat["tool"]]
    folder = Path(chat["cwd"] or HOME)
    while not folder.is_dir():  # omp then asks whether to move the chat
        folder = folder.parent
    if how == "omp" and tool.id != "omp":
        # A copy made before is the one to go on with, unless the chat went on without it.
        made = db.execute("SELECT * FROM chats WHERE copy_of = ? AND at >= ? ORDER BY at DESC", (id_, chat["at"])).fetchone()
        try:
            id_ = made["id"] if made else copy(db, chat, folder)
        except (OSError, RuntimeError, subprocess.SubprocessError) as err:
            return {"error": str(err)}
        command = [program("omp") or "omp", "-r", id_]
    elif tool.id in NATIVE and native():
        command = [program("tern") or "tern", "acp", "--resume", f"{tool.id}:{id_}"]
    else:
        command = tool.resume(chat)
        command[0] = program(command[0]) or command[0]
    if id_ in panes:
        done = tern("focus", str(panes[id_]))
        return {"error": done.stderr.strip()} if done.returncode else {"pane": panes[id_]}
    done = tern("new", "tab", "--json", "--cwd", str(folder), "--", *command)
    if done.returncode:
        return {"error": done.stderr.strip()}
    pane = json.loads(done.stdout)["block"]
    if not stay:
        tern("focus", str(pane))
    return {"pane": pane}


def main(op, given="{}"):
    db, ask = connect(), json.loads(given)
    if op == "find":
        return find(db, **ask)
    if op == "names":
        names(db)
        return find(db, **ask)
    if op == "read":  # a part at a time, so that the page can show how far it is
        with locked():
            names(db)
            until = datetime.now().timestamp() + ask.get("for", 3)
            for chat in behind(db):
                try:
                    read_on(db, chat)
                except (OSError, sqlite3.Error, ValueError) as err:
                    print(f"{chat['tool']}: {err}", file=sys.stderr)
                    with db:
                        db.execute("UPDATE chats SET done = stamp WHERE path = ?", (chat["path"],))
                if datetime.now().timestamp() > until:
                    break
        return find(db, **ask)
    if op == "show":
        return show(db, ask["id"])
    if op == "resume":
        return resume(db, ask.pop("id"), **ask)
    raise SystemExit(f"unknown: {op}")


if __name__ == "__main__":
    print(json.dumps(main(*sys.argv[1:])))
