import json
import os
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).parents[1] / "history.py"
AT = "2026-01-01T10:00:00.000Z"


class Chats(unittest.TestCase):
    def setUp(self):
        # Not under /tmp: chats there are left out on purpose.
        folder = tempfile.TemporaryDirectory(dir=Path(__file__).parent)
        self.addCleanup(folder.cleanup)
        self.home = Path(folder.name)
        self.bin = self.home / ".local/bin"
        self.env = {"HOME": str(self.home), "PATH": "/usr/bin:/bin", "PYTHONDONTWRITEBYTECODE": "1"}
        # Stands in for Tern: no chats are open, and a new tab notes what runs in it.
        self.program("tern", 'case $1 in new) echo "$*" >> ~/ran; echo \'{"block": 7}\';; *) echo "{}";; esac')

    def program(self, name, script):
        self.bin.mkdir(parents=True, exist_ok=True)
        (self.bin / name).write_text(f"#!/bin/sh\n{script}\n")
        (self.bin / name).chmod(0o755)

    def lines(self, path, entries):
        path = self.home / path
        path.parent.mkdir(parents=True, exist_ok=True)
        with path.open("a") as file:
            file.writelines(json.dumps(entry, separators=(",", ":")) + "\n" for entry in entries)
        return path

    def omp(self, id_, cwd, *said):
        talk = [{"role": "assistant" if i % 2 else "user", "content": [{"type": "text", "text": text}]} for i, text in enumerate(said)]
        return self.lines(
            f".omp/agent/sessions/x/2026_{id_}.jsonl",
            [
                {"type": "session", "id": id_, "cwd": str(cwd), "title": id_},
                *({"type": "message", "timestamp": AT, "message": message} for message in talk),
            ],
        )

    def claude(self, id_, cwd, text, **more):
        return self.lines(
            f".claude/projects/x/{id_}.jsonl",
            [
                {
                    "isSidechain": False,
                    "type": "user",
                    "message": {"role": "user", "content": text},
                    "timestamp": AT,
                    "cwd": str(cwd),
                    "gitBranch": "fix/login",
                    "entrypoint": "cli",
                    **more,
                }
            ],
        )

    def codex(self, id_, cwd, *said):
        path = self.lines(
            ".codex/sessions/rollout.jsonl",
            [
                {
                    "timestamp": AT,
                    "type": "response_item",
                    "payload": {"type": "message", "role": role, "content": [{"type": "input_text", "text": text}]},
                }
                for role, text in said
            ],
        )
        db = sqlite3.connect(self.home / ".codex/state_5.sqlite")
        db.execute("CREATE TABLE threads(id, rollout_path, source, cwd, title, git_branch)")
        db.execute("INSERT INTO threads VALUES (?, ?, 'cli', ?, 'A title', 'main')", (id_, str(path), str(cwd)))
        db.commit()

    def ask(self, op, **args):
        done = subprocess.run([sys.executable, SCRIPT, op, json.dumps(args)], env=self.env, capture_output=True, text=True, check=True)
        return json.loads(done.stdout)

    def found(self, **args):
        return [row["id"] for row in self.ask("find", **args)["rows"]]


class History(Chats):
    def test_a_folder_inside_a_repository_belongs_to_it(self):
        (self.home / "code/recipe-site/.git").mkdir(parents=True)
        (self.home / "code/recipe-site/.git/HEAD").write_text("ref: refs/heads/main\n")
        self.omp("one", self.home / "code/recipe-site/src/pages", "hello")
        self.assertEqual(self.ask("read")["rows"][0]["project"], "recipe-site")

    def test_a_worktree_shows_its_branch_and_its_repository(self):
        git = self.home / "code/recipe-site/.git/worktrees/fix"
        git.mkdir(parents=True)
        (git / "commondir").write_text("../..\n")
        (git / "HEAD").write_text("ref: refs/heads/fix/start\n")
        (self.home / "elsewhere/fix").mkdir(parents=True)
        (self.home / "elsewhere/fix/.git").write_text(f"gitdir: {git}\n")
        self.omp("one", self.home / "elsewhere/fix", "hello")
        row = self.ask("read")["rows"][0]
        self.assertEqual((row["project"], row["branch"], row["worktree"]), ("recipe-site", "fix/start", True))
        shown = self.ask("show", id="one")
        self.assertEqual((shown["main"], shown["branch"], shown["now"]), ("~/code/recipe-site", None, "fix/start"))

    def test_a_home_folder_kept_in_git_is_not_a_project(self):
        (self.home / ".git").mkdir()
        self.omp("one", self.home / "notes", "hello")
        self.assertEqual(self.ask("read")["rows"][0]["project"], "notes")

    def test_search_needs_every_word_in_one_message_and_reads_what_was_added(self):
        self.omp("one", self.home / "a", "make the rain icon blue", "Done.")
        self.omp("two", self.home / "b", "rain", "blue")
        self.ask("read")
        self.assertEqual(self.found(query="blue rain"), ["one"])
        self.lines(
            ".omp/agent/sessions/x/2026_one.jsonl", [{"type": "message", "message": {"role": "user", "content": "now the snow icon"}}]
        )
        self.ask("read")
        self.assertEqual(self.found(query="snow"), ["one"])

    def test_chats_of_every_tool_are_listed_without_what_scripts_and_tools_wrote(self):
        self.omp("one", self.home / "a", "hello")
        self.claude("two", self.home / "a", "fix the login")
        self.claude("three", self.home / "a", "started by a script", entrypoint="sdk-cli")
        self.codex("four", self.home / "a", ("user", "<environment_context>secret plans</environment_context>"), ("user", "plant tomatoes"))
        answer = self.ask("read")
        self.assertEqual({row["id"]: row["tool"] for row in answer["rows"]}, {"one": "omp", "two": "claude", "four": "codex"})
        self.assertEqual(next(row["branch"] for row in answer["rows"] if row["id"] == "two"), "fix/login")
        self.assertEqual(self.found(tool="codex"), ["four"])
        self.assertEqual(self.found(query="secret plans"), [])

    def test_going_on_with_another_tools_chat_in_omp_copies_it_once(self):
        # Stands in for omp: keeps the chat it is given, as its own.
        self.program(
            "omp",
            "\n".join(
                (
                    'echo "$3" >> ~/copied; mkdir -p ~/.omp/agent/sessions/x; to=~/.omp/agent/sessions/x/2026_copy.jsonl',
                    'grep -q "plant tomatoes" "$3" || exit 1',
                    'echo \'{"type":"session","id":"copy","cwd":"/gone","title":"A title"}\' > $to',
                    f'echo \'{{"type":"message","timestamp":"{AT}","message":{{"role":"user","content":"plant tomatoes"}}}}\' >> $to',
                    'echo \'{"type":"custom","customType":"foreign_session_import","data":{"sourceId":"four"}}\' >> $to; echo $to',
                )
            ),
        )
        self.codex("four", self.home / "a", ("user", "plant tomatoes"))
        self.ask("read")
        self.assertEqual(self.ask("resume", id="four"), {"pane": 7})
        self.ask("read")
        self.assertEqual(self.ask("resume", id="four"), {"pane": 7})
        self.assertEqual(len((self.home / "copied").read_text().splitlines()), 1)
        ran = (self.home / "ran").read_text().splitlines()
        self.assertTrue(all(line.endswith("omp -r copy") for line in ran) and len(ran) == 2, ran)

    def test_opening_a_chat_in_its_own_tool(self):
        self.program("claude", "")
        self.claude("two", self.home / "a", "fix the login")
        self.ask("read")
        self.ask("resume", id="two", how="own")
        self.assertTrue((self.home / "ran").read_text().strip().endswith("claude --resume two"))


class OddFiles(Chats):
    """The files belong to other programs, so anything can be in them."""

    def test_a_line_in_an_unknown_shape_costs_only_that_line(self):
        path = self.omp("one", self.home / "a", "water the plants")
        head, rest = path.read_text().split("\n", 1)
        odd = ["null", "[]", "7", "{", '{"type":"message","message":"text"}', '{"type":"message","message":{"role":"user","content":7}}']
        path.write_text("\n".join([odd[0], head, *odd, '{"type":"message","message":{"role":"user","content":"half \\ud83d"}}', rest]))
        two = self.claude("two", self.home / "a", "fix the login")
        two.write_text("null\n[1]\n" + two.read_text())
        answer = self.ask("read")
        self.assertEqual({row["id"]: row["name"] for row in answer["rows"]}, {"one": "one", "two": "fix the login"})
        self.assertEqual((answer["left"], answer["unread"]), (0, {"chats": 0, "tools": []}))
        self.assertEqual((self.found(query="water plants"), self.found(query="half")), (["one"], ["one"]))

    @unittest.skipIf(os.geteuid() == 0, "root can read everything")
    def test_a_chat_that_cannot_be_read_is_told_and_read_once_it_can_be(self):
        self.omp("one", self.home / "a", "water the plants").chmod(0)
        self.claude("two", self.home / "a", "fix the login")
        answer = self.ask("read")
        self.assertEqual((answer["left"], answer["unread"]["chats"], self.found(query="login")), (0, 1, ["two"]))
        self.assertTrue(self.ask("show", id="one")["missed"])
        (self.home / ".omp/agent/sessions/x/2026_one.jsonl").chmod(0o600)
        answer = self.ask("read")
        self.assertEqual((answer["unread"]["chats"], self.found(query="plants")), (0, ["one"]))
        self.assertEqual(next(row["name"] for row in answer["rows"] if row["id"] == "one"), "one")

    def test_a_tool_that_cannot_be_listed_keeps_its_chats(self):
        self.codex("four", self.home / "a", ("user", "plant tomatoes"))
        self.ask("read")
        (self.home / ".codex/state_6.sqlite").write_text("not a database")
        self.omp("one", self.home / "a", "hello")
        answer = self.ask("read")
        self.assertEqual(answer["unread"]["tools"], ["codex"])
        self.assertEqual((self.found(query="tomatoes"), self.found(query="hello")), (["four"], ["one"]))

    def test_a_folder_with_an_odd_git_file_is_still_listed(self):
        (self.home / "a").mkdir()
        (self.home / "a/.git").write_bytes(b"gitdir: \xff\xfe")
        self.omp("one", self.home / "a", "hello")
        self.assertEqual([row["project"] for row in self.ask("read")["rows"]], ["a"])

    @unittest.skipIf(os.geteuid() == 0, "root can read everything")
    def test_chats_in_a_folder_that_cannot_be_opened_just_now_stay_known(self):
        folder = self.omp("one", self.home / "a", "water the plants").parent
        self.ask("read")
        folder.chmod(0)
        self.addCleanup(folder.chmod, 0o700)
        self.ask("read")
        self.assertEqual(self.found(query="plants"), ["one"])

    def test_a_gemini_chat_that_is_half_written_keeps_what_was_known(self):
        path = self.home / ".gemini/tmp/x/chats/session-1.json"
        path.parent.mkdir(parents=True)
        whole = json.dumps({"sessionId": "five", "messages": [{"type": "user", "timestamp": AT, "content": "bake bread"}]})
        path.write_text(whole)
        self.ask("read")
        path.write_text(whole[:-9])
        answer = self.ask("read")
        self.assertEqual((answer["left"], answer["unread"]["chats"], self.found(query="bread")), (0, 1, ["five"]))
        path.write_text(whole.replace("bread", "fresh bread"))
        self.assertEqual((self.ask("read")["unread"]["chats"], self.found(query="fresh")), (0, ["five"]))

    def test_a_gemini_chat_survives_a_half_written_last_line(self):
        lines = [{"sessionId": "six"}, {"id": "a", "type": "user", "content": "bake\u2028bread"}]
        path = self.home / ".gemini/tmp/x/chats/session-2.jsonl"
        path.parent.mkdir(parents=True)
        path.write_text("".join(json.dumps(line, ensure_ascii=False) + "\n" for line in lines) + '{"id": "b", "typ')
        self.ask("read")
        self.assertEqual(self.found(query="bread"), ["six"])

    def test_what_a_chat_gains_while_it_is_read_is_read_next(self):
        path = self.omp("one", self.home / "a", "first")
        more = json.dumps({"type": "message", "message": {"role": "user", "content": "second"}}, separators=(",", ":"))
        script = (
            "import history as h; db = h.connect(); h.names(db); chat = h.behind(db)[0]\n"
            f"h.read_on(db, chat); db.execute('UPDATE chats SET done = ?', ('',)); db.commit()\n"
            f"open({str(path)!r}, 'a').write({more!r} + chr(10)); h.names(db); h.read_on(db, chat); print(len(h.behind(db)))"
        )
        env = {**self.env, "PYTHONPATH": str(SCRIPT.parent)}
        done = subprocess.run([sys.executable, "-c", script], env=env, capture_output=True, text=True, check=True)
        self.assertEqual(done.stdout.strip(), "1")

    def test_an_id_that_is_a_path_reaches_no_other_file(self):
        mine = self.lines("mine.jsonl", [{"keep": "me"}])
        (self.home / ".local/state/chat-history/copies").mkdir(parents=True)  # where an older version made its copies
        self.program("omp", "exit 1")
        self.codex("../../../../mine", self.home / "a", ("user", "plant tomatoes"))
        self.ask("read")
        self.ask("resume", id="../../../../mine")
        self.assertEqual(mine.read_text(), '{"keep":"me"}\n')


class Opening(Chats):
    COPIES = "\n".join(
        (
            'echo "$3" >> ~/copied; cat "$3" > ~/given; mkdir -p ~/.omp/agent/sessions/x; to=~/.omp/agent/sessions/x/2026_copy.jsonl',
            'echo \'{"type":"session","id":"copy","cwd":"/gone","title":"A title"}\' > $to; echo $to',
        )
    )

    def tabs(self, *panes):
        self.program("tern", f"case $1 in inspect) echo '{json.dumps(panes)}';; new) echo \"$*\" >> ~/ran;; esac")

    def ran(self):
        file = self.home / "ran"
        return file.read_text().splitlines() if file.exists() else []

    def test_a_copy_has_everything_and_is_made_once_also_before_anything_was_read(self):
        self.program("omp", self.COPIES)
        self.codex("four", self.home / "a", ("user", "plant tomatoes"))
        self.ask("names")
        self.assertEqual(self.ask("resume", id="four"), {"pane": 7})
        self.assertIn("plant tomatoes", (self.home / "given").read_text())
        self.assertEqual(self.ask("resume", id="four"), {"pane": 7})
        self.assertEqual(len((self.home / "copied").read_text().splitlines()), 1)
        self.assertEqual([line.rsplit(" ", 1)[1] for line in self.ran()], ["copy", "copy"])
        self.assertFalse(Path((self.home / "copied").read_text().strip()).parent.exists())

    def test_a_copy_that_fails_says_why_and_opens_nothing(self):
        self.program("omp", "echo 'No room left.' >&2; exit 1")
        self.codex("four", self.home / "a", ("user", "plant tomatoes"))
        self.ask("names")
        self.assertEqual(self.ask("resume", id="four"), {"error": "No room left."})
        self.assertEqual(self.ran(), [])

    def test_a_chat_that_is_open_is_never_opened_again(self):
        """Also when Tern only knows how it was started: with the start of its id, or for Pi with its file."""
        id_ = "01a2c46c-aa5f-71be-a84e-24e70b65a76a"
        self.omp(id_, self.home / "a", "hello")
        pi = self.lines(".pi/agent/sessions/x/2026_seven.jsonl", [{"type": "message", "message": {"role": "user", "content": "hi"}}])
        self.tabs({"id": 3, "command": "omp -r 01a2c46c"}, {"id": 4, "command": f"pi --session {pi}"})
        self.ask("read")
        self.assertEqual(self.ask("resume", id=id_), {"pane": 3})
        self.assertEqual(self.ask("resume", id="seven", how="own"), {"pane": 4})
        self.assertEqual(self.ran(), [])
        self.assertEqual({row["id"]: row["pane"] for row in self.ask("find")["rows"]}, {id_: 3, "seven": 4})
        # Two that begin alike: which of them it is can't be told.
        self.omp("01a2c46c-other", self.home / "a", "hello")
        self.assertEqual([row["pane"] for row in self.ask("names")["rows"] if row["tool"] == "omp"], [None, None])

    def test_a_chat_lookout_is_opening_is_not_opened_again(self):
        self.omp("one", self.home / "a", "hello")
        self.ask("read")
        lock = self.home / ".local/state/tern-plugins/opening.sqlite"
        lock.parent.mkdir()
        other = sqlite3.connect(lock, isolation_level=None)
        self.addCleanup(other.close)
        other.execute("BEGIN IMMEDIATE")
        mine = subprocess.Popen([sys.executable, SCRIPT, "resume", '{"id": "one"}'], env=self.env, stdout=subprocess.PIPE, text=True)
        with self.assertRaises(subprocess.TimeoutExpired):
            mine.wait(1)
        self.tabs({"id": 3, "command": "omp -r one-and-only"}, {"id": 5, "omp_session_file": "/x/2026_one.jsonl"})
        other.execute("ROLLBACK")
        self.assertEqual(json.loads(mine.communicate(timeout=20)[0]), {"pane": 5})
        self.assertEqual(self.ran(), [])

    def test_a_copy_is_made_anew_once_the_chat_went_on_without_it(self):
        """Also when you went on in the copy later than that: what the chat gained isn't in there."""
        self.program("omp", self.COPIES.replace("2026_copy", "2026_copy$(wc -l < ~/copied)"))
        self.codex("four", self.home / "a", ("user", "plant tomatoes"))
        self.ask("names")
        self.ask("resume", id="four")
        new = {"role": "user", "content": [{"type": "input_text", "text": "and some beans"}]}
        later = {"timestamp": "2026-01-02T10:00:00.000Z", "type": "response_item", "payload": {"type": "message", **new}}
        self.lines(".codex/sessions/rollout.jsonl", [later])
        said = {"type": "message", "timestamp": "2026-01-03T10:00:00.000Z", "message": {"role": "user", "content": "thanks"}}
        self.lines(".omp/agent/sessions/x/2026_copy1.jsonl", [said])
        self.ask("read")
        self.ask("resume", id="four")
        self.assertIn("beans", (self.home / "given").read_text())
        self.assertEqual([line.rsplit(" ", 1)[1] for line in self.ran()], ["copy1", "copy2"])

    def test_a_search_in_one_tool_is_not_crowded_out_by_the_others(self):
        for n in range(210):
            self.omp(f"omp{n}", self.home / "a", "zebra")
        self.codex("four", self.home / "a", ("user", "a zebra between very many other words " + "and more " * 50))
        self.ask("read", **{"for": 60})
        self.assertEqual(self.found(query="zebra", tool="codex"), ["four"])


if __name__ == "__main__":
    unittest.main()
