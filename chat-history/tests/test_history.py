import json
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).parents[1] / "history.py"
AT = "2026-01-01T10:00:00.000Z"


class History(unittest.TestCase):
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
            f".codex/sessions/{id_}.jsonl",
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
        self.assertEqual(self.ask("show", id="one")["main"], "~/code/recipe-site")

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


if __name__ == "__main__":
    unittest.main()
