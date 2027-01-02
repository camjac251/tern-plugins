"""The chats of every coding tool on this machine, for the Chat History page: list, search, read and resume them.

Reading them all takes a while, so what was said is copied into an index that only reads what a chat gained since. The
index can be deleted; it is built again.
"""

import contextlib
import fcntl
import functools
import json
import os
import re
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import time
import traceback
import uuid
from collections import Counter
from datetime import datetime, timezone
from pathlib import Path

from sources import TOOLS

HOME = Path.home()
STATE = Path(os.environ.get("XDG_STATE_HOME") or HOME / ".local/state") / "chat-history"
OPENING = STATE.parent / "tern-plugins/opening.sqlite"  # held by whoever opens a chat: this, or Lookout
SCRATCH = ("/tmp/", "/var/tmp/")  # chats that scripts and tests start
PROGRAMS = (HOME / ".local/bin", HOME / ".bun/bin", HOME / ".opencode/bin", Path("/opt/homebrew/bin"), Path("/usr/local/bin"))
NATIVE = ("claude", "codex", "agy", "opencode", "pi")  # the tools Tern can show in its own chat
GONE = "This chat is no longer there."
TURNS = 8
FOUND = 200
RESUMED = re.compile(r"(?:\s-r|\s-s|resume|--conversation|--session)[ =](?:\w+:)?(\S{8,})")
PLAIN = re.compile(r"\w[\w.-]*")  # what a chat's id looks like, which goes into commands and file names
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
MORE = (
    # What couldn't be read: a chat as it was then, or all of a tool, by its id. It is tried again later, or once it changes.
    "CREATE TABLE IF NOT EXISTS trouble(path TEXT PRIMARY KEY, stamp TEXT, times INTEGER, later REAL)",
    # How far a chat was when its copy was made.
    "CREATE TABLE IF NOT EXISTS copies(id TEXT PRIMARY KEY, upto REAL)",
)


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
    for table in MORE:
        db.execute(table)
    return db


def locked():
    lock = open(STATE / "lock", "w")  # noqa: SIM115 - held until the caller lets go of it
    fcntl.flock(lock, fcntl.LOCK_EX)
    return lock


def tidy(value):
    """What the index can hold: half an emoji, which a cut off text may end in, is no text to it."""
    return value.encode(errors="replace").decode() if isinstance(value, str) else value


def missed(db, path, stamp):
    """Notes what couldn't be read, with the error for the log, and waits longer each time before it tries again."""
    traceback.print_exc()
    times = (db.execute("SELECT times FROM trouble WHERE path = ?", (path,)).fetchone() or [0])[0] + 1
    later = time.time() + min(600 * 2**times, 86400)
    db.execute("INSERT OR REPLACE INTO trouble VALUES (?, ?, ?, ?)", (path, stamp, times, later))


def gone(path):
    """Whether a chat was removed. One on a disk that doesn't answer just now was not."""
    try:
        os.stat(path)
    except (FileNotFoundError, NotADirectoryError):
        return True
    except OSError:
        return False
    return True  # its tool no longer lists it


def names(db):
    """Brings the list up to date without reading what was said."""
    for tool in TOOLS.values():
        known = dict(db.execute("SELECT path, stamp FROM chats WHERE tool = ?", (tool.id,)))
        try:
            with db:
                for chat in tool.chats(known):
                    path = chat["path"]
                    if known.pop(path, None) != chat["stamp"] and PLAIN.fullmatch(chat.get("id", "unknown")):
                        chat = {"tool": tool.id, **chat}
                        db.execute(
                            f"INSERT INTO chats({', '.join(chat)}) VALUES ({', '.join('?' * len(chat))}) ON CONFLICT(path) DO UPDATE SET "
                            # What was said gives a better time and title than the file does.
                            + ", ".join(
                                f"{key} = excluded.{key}"
                                for key in chat
                                if key not in ("path", "at") and not (key == "title" and not chat[key])
                            ),
                            [value if key == "path" else tidy(value) for key, value in chat.items()],
                        )
                for path in filter(gone, known):
                    for table in ("said", "chats", "trouble"):
                        db.execute(f"DELETE FROM {table} WHERE path = ?", (path,))
                db.execute("DELETE FROM trouble WHERE path = ?", (tool.id,))
        except Exception:  # whatever is wrong with one tool's files, its chats stay as they were and the rest goes on
            with db:
                missed(db, tool.id, "")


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
            said.append((path, what, at, tidy(value)))
        elif what:
            facts[what] = tidy(value)
    title = facts.get("title") or chat["title"] or facts.get("title if none") or ""
    first = chat["first"] if start else ""
    first = first or next((text[:200] for _, role, _, text in said if role == "user"), "")
    times = [at for _, _, at, _ in said if at]
    with db:
        if not start:
            db.execute("DELETE FROM said WHERE path = ?", (path,))
        db.executemany("INSERT INTO said(path, role, at, text) VALUES (?, ?, ?, ?)", said)
        db.execute(
            # It may have gained more since: what was read is the chat as it was when this began.
            "UPDATE chats SET done = ?, read = ?, at = coalesce(?, at), first = ?, title = ?, branch = ?, copy_of = ? WHERE path = ?",
            (
                chat["stamp"],
                end,
                max(times, default=None),
                first,
                title,
                facts.get("branch") or chat["branch"],
                facts.get("copy of") or chat["copy_of"],
                path,
            ),
        )
        db.execute("DELETE FROM trouble WHERE path = ?", (path,))


def behind(db):
    return db.execute(
        "SELECT chats.* FROM chats LEFT JOIN trouble USING (path, stamp) WHERE done <> stamp AND NOT script AND coalesce(later, 0) < ?"
        " ORDER BY at DESC",
        (time.time(),),
    ).fetchall()


def unread(db):
    """How many chats couldn't be read as they are now, and the tools whose chats couldn't even be listed."""
    chats = db.execute("SELECT count(*) FROM trouble JOIN chats USING (path, stamp) WHERE NOT script").fetchone()[0]
    return {"chats": chats, "tools": [id_ for (id_,) in db.execute("SELECT path FROM trouble WHERE stamp = ''") if id_ in TOOLS]}


def program(name):
    """Where a tool's program is. Tern's service may not know your shell's folders."""
    return shutil.which(name) or next((str(folder / name) for folder in PROGRAMS if os.access(folder / name, os.X_OK)), None)


def tern(*args):
    return subprocess.run([os.environ.get("TERN_EXE") or program("tern") or "tern", *args], capture_output=True, text=True, timeout=20)


def opened(db):
    """Chat → the pane it is open in, asleep or not. None when Tern can't say."""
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
                    found.setdefault(asked[1] if "/" not in asked[1] else Path(asked[1]).stem.split("_", 1)[-1], pane)
            for each in node.values():
                walk(each)

    try:
        walk(json.loads(tern("inspect", "--json").stdout))
    except (OSError, ValueError, subprocess.SubprocessError):
        return None
    for asked in list(found):  # a chat can also be started with just the beginning of its id
        whole = db.execute("SELECT DISTINCT id FROM chats WHERE substr(id, 1, ?) = ? LIMIT 2", (len(asked), asked)).fetchall()
        if len(whole) == 1:
            found.setdefault(whole[0]["id"], found[asked])
    return found


@contextlib.contextmanager
def opening():
    """Waits while another chat is being opened, here or by Lookout: opened twice, two programs would write to one file.
    The lock goes with the program that holds it, also when that is stopped halfway."""
    OPENING.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with contextlib.closing(sqlite3.connect(OPENING, timeout=20, isolation_level=None)) as lock:
        lock.execute("BEGIN IMMEDIATE")
        yield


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
        except (OSError, ValueError):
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
    panes, shown, seen = opened(db) or {}, [], set()
    for chat in db.execute(
        "SELECT path, tool, id, title, cwd, branch, at, first, copy_of FROM chats WHERE NOT script AND id <> '' AND (first <> '' OR done = '') ORDER BY at DESC"
    ):
        if chat["id"] in seen or (chat["cwd"] + "/").startswith(SCRATCH):
            continue
        seen.add(chat["id"])
        shown.append(chat)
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
        passages = search(db, query, [chat["path"] for chat in here])
        taken, by_id = {chat["id"] for chat in named}, {chat["id"]: chat for chat in here}
        said = [by_id[id_] for id_ in passages if id_ not in taken]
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
                "pane": panes.get(chat["id"]),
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
        "unread": unread(db),
    }


def search(db, query, paths):
    """Those of the chats in which one message has every word, best match first, with that passage."""
    terms = re.findall(r"\w+", query)
    found = {}
    # A chat can have thousands of these messages, and only its best one is shown: no time is spent on the passages of the rest.
    db.create_function("first", 1, lambda id_: id_ not in found)
    db.execute("CREATE TEMP TABLE fits(path TEXT PRIMARY KEY) WITHOUT ROWID")
    db.executemany("INSERT INTO fits VALUES (?)", ((path,) for path in paths))
    for id_, passage in (
        db.execute(
            "SELECT chats.id, CASE WHEN first(chats.id) THEN snippet(words, 0, char(1), char(2), '…', 16) END"
            " FROM words CROSS JOIN said ON said.n = words.rowid CROSS JOIN fits USING (path) CROSS JOIN chats USING (path)"
            " WHERE words MATCH ? ORDER BY rank",
            (" ".join(f'"{term}"*' for term in terms),),
        )
        if terms
        else ()
    ):
        if passage is not None:
            found.setdefault(id_, " ".join(passage.split()))  # SQLite can be a row ahead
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
    if not chat:
        return {"error": GONE}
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
        "missed": db.execute("SELECT 1 FROM trouble WHERE path = ? AND stamp = ?", (chat["path"], chat["stamp"])).fetchone() is not None,
        "can": {"omp": program("omp") is not None, "own": program(TOOLS[chat["tool"]].program) is not None},
    }


def transcript(db, chat, folder):
    """What was said in a chat, the way Claude Code writes it."""
    last = None
    for n, (role, at, text) in enumerate(db.execute("SELECT role, at, text FROM said WHERE path = ? ORDER BY n", (chat["path"],))):
        id_ = str(uuid.uuid5(uuid.NAMESPACE_OID, f"{chat['id']} {n}"))
        when = datetime.fromtimestamp(at or chat["at"], timezone.utc).isoformat(timespec="milliseconds")
        yield {
            "parentUuid": last,
            "isSidechain": False,
            "type": role,
            "uuid": id_,
            "sessionId": chat["id"],
            "cwd": str(folder),
            "message": {"role": role, "content": [{"type": "text", "text": text}]},
            "timestamp": when.replace("+00:00", "Z"),
        }
        last = id_
    yield {"type": "custom-title", "customTitle": label(chat)[:200], "sessionId": chat["id"]}


def copy(db, chat, folder):
    """Makes an omp chat of another tool's. omp reads Claude Code's, so the others are first written the way it does."""
    with tempfile.TemporaryDirectory(dir=STATE) as private:
        path = chat["path"]
        if chat["tool"] != "claude":
            path = Path(private) / f"{chat['id']}.jsonl"
            with path.open("w") as file:
                file.writelines(json.dumps(entry) + "\n" for entry in transcript(db, chat, folder))
        done = subprocess.run(
            [program("omp") or "omp", "session", "import-claude", str(path), "--cwd", str(folder)],
            capture_output=True,
            text=True,
            timeout=120,
        )
    if done.returncode:
        raise RuntimeError((done.stderr or done.stdout).strip().split("\n")[-1] or "omp couldn't copy this chat.")
    made = Path(done.stdout.strip().split("\n")[-1])
    id_ = made.stem.split("_", 1)[1]
    with db:  # known at once, so that it is not copied again before the next time everything is listed
        db.execute(
            "INSERT OR IGNORE INTO chats(path, tool, id, title, cwd, copy_of, stamp, at) VALUES (?, 'omp', ?, ?, ?, ?, '', ?)",
            (str(made), id_, label(chat)[:200], str(folder), chat["id"], chat["at"]),
        )
        db.execute("INSERT OR REPLACE INTO copies VALUES (?, ?)", (id_, chat["at"]))
    return id_


def copied(db, chat, folder):
    """The omp chat that goes on with another tool's: the one made before, unless the chat went on without it."""
    with locked():
        names(db)
        chat = get(db, chat["id"])
        if not chat:
            raise RuntimeError(GONE)
        if chat["done"] != chat["stamp"]:  # a copy must have all of it
            read_on(db, chat)
            chat = get(db, chat["id"])
        made = db.execute(  # one that omp made by itself isn't among `copies`
            "SELECT id FROM chats LEFT JOIN copies USING (id) WHERE copy_of = ? AND coalesce(upto, at) >= ? ORDER BY at DESC",
            (chat["id"], chat["at"]),
        ).fetchone()
        return made["id"] if made else copy(db, chat, folder)


def native():
    """Whether Tern opens other tools in its own chat (Settings › Agents › ACP chats)."""
    try:
        folder = Path(os.environ.get("XDG_CONFIG_HOME") or HOME / ".config") / "tern"
        return json.loads((folder / "settings.json").read_text()).get("auto_acp") is True
    except (OSError, ValueError):
        return False


def resume(db, id_, how="omp", stay=False, **_):
    """Goes to the tab a chat is open in, else goes on with it in a new one: in omp, or in the tool it is from."""
    chat = get(db, id_)
    if not chat or not PLAIN.fullmatch(id_):
        return {"error": GONE}
    tool = TOOLS[chat["tool"]]
    folder = Path(chat["cwd"] or HOME)
    while not folder.is_dir():  # omp then asks whether to move the chat
        folder = folder.parent
    if how == "omp" and tool.id != "omp":
        id_ = copied(db, chat, folder)
        command = [program("omp") or "omp", "-r", id_]
    elif tool.id in NATIVE and native():
        command = [program("tern") or "tern", "acp", "--resume", f"{tool.id}:{id_}"]
    else:
        command = tool.resume(chat)
        command[0] = program(command[0]) or command[0]
    with opening():
        panes = opened(db)
        if panes is None:
            return {"error": "Tern didn't answer, so I can't tell whether this chat is already open."}
        if pane := panes.get(id_):
            done = tern("focus", str(pane))
            return {"error": done.stderr.strip()} if done.returncode else {"pane": pane}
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
            until = time.time() + ask.get("for", 3)
            for chat in behind(db):
                try:
                    read_on(db, chat)
                except Exception:  # whatever is wrong with one chat, the next one is read
                    with db:
                        missed(db, chat["path"], chat["stamp"])
                if time.time() > until:
                    break
        return find(db, **ask)
    if op == "show":
        return show(db, ask["id"])
    if op == "resume":
        try:
            return resume(db, ask.pop("id"), **ask)
        except RuntimeError as err:
            return {"error": str(err)}
        except Exception:
            traceback.print_exc()
            return {"error": "That didn't work. Tern's log says what went wrong."}
    raise SystemExit(f"unknown: {op}")


if __name__ == "__main__":
    print(json.dumps(main(*sys.argv[1:])))
