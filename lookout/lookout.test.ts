import { afterAll, afterEach, beforeEach, expect, setSystemTime, test } from "bun:test";
import * as fs from "node:fs";
import * as os from "node:os";
import * as path from "node:path";

// A home of its own, with stand-ins for gh, tern and omp. Everything reads these at start, so they come first.
const home = fs.mkdtempSync(path.join(os.tmpdir(), "lookout-"));
const known = path.join(home, "github.json");
const opened = path.join(home, "opened");
function program(name: string, text: string) {
	fs.mkdirSync(path.join(home, "bin"), { recursive: true });
	fs.writeFileSync(path.join(home, "bin", name), text, { mode: 0o755 });
}
const GH = `#!${process.execPath}
const [one, two] = process.argv.slice(2);
const known = await Bun.file(${JSON.stringify(known)}).json();
if (one === "repo") console.log('{"nameWithOwner": "you/recipe-site"}');
else if (two === "graphql") {
	const data = { viewer: { login: "me" } };
	for (const [, i, owner, name, number] of process.argv.at(-1).matchAll(/t(\\d+): repository\\(owner: "(.+?)", name: "(.+?)"\\) { issueOrPullRequest\\(number: (\\d+)/g))
		data["t" + i] = { issueOrPullRequest: known[owner + "/" + name + "#" + number] ?? null };
	console.log(JSON.stringify({ data }));
} else console.log(JSON.stringify(known[two.split("?")[0]] ?? { message: "Not Found" }));
`;
const inTabs = path.join(home, "tabs.json");
program("tern", `#!/bin/sh\n[ "$1" = inspect ] && exec cat ${inTabs}\necho "$*" >> ${opened}\necho '{"block": 7}'\n`);
program("omp", "#!/bin/sh\n");
process.env.XDG_STATE_HOME = path.join(home, "state");
process.env.PATH = `${home}/bin:${process.env.PATH}`;
process.env.TZ = "UTC";
const { end, round, seen, show, take, watch } = await import("./engine");
const { runs } = await import("./looks");
const { following, moment, rhythm, spoken } = await import("./clock");

const MINUTE = 60_000;
const CHAT = "chat-one";
const github = (now: object) => fs.writeFileSync(known, JSON.stringify(now));
const rows = (): { id: string; name: string; text: string; state: string }[] =>
	JSON.parse(fs.readFileSync(path.join(home, "state/up-next/watching/lookout.json"), "utf8")).rows;
const start = (ask: Partial<Parameters<typeof watch>[0]>) => watch({ chat: CHAT, cwd: home, ...ask });
const present = (chat: string, more: object = {}) =>
	fs.writeFileSync(
		path.join(home, "state/lookout/chats", `${chat}.json`),
		JSON.stringify({ pid: process.pid, args: runs(process.pid), busy: false, title: "", cwd: home, ...more }),
	);
const wait = (minutes: number) => setSystemTime(Date.now() + minutes * MINUTE);

/** What a chat hears after a while in which everything was looked at. */
async function hears(chat = CHAT) {
	wait(120);
	await round();
	wait(2);
	await round();
	return take({ chat });
}

let chats = 0;
beforeEach(() => {
	setSystemTime(new Date("2026-06-03T10:00:00Z")); // a Wednesday
	program("gh", GH);
	github({});
	fs.rmSync(opened, { force: true });
	fs.writeFileSync(inTabs, "{}");
	chats++;
});
afterEach(() => {
	for (const one of show()) end({ id: one.id });
	for (const one of rows()) seen({ id: Number(one.id) });
	for (const file of fs.readdirSync(path.join(home, "state/lookout/chats"))) fs.rmSync(path.join(home, "state/lookout/chats", file));
});
afterAll(() => {
	setSystemTime();
	fs.rmSync(home, { recursive: true });
});

const wrote = (id: string, login: string, body = "", association = "MEMBER", kind = "User") => ({
	id,
	author: { login, __typename: kind },
	authorAssociation: association,
	url: `https://github.com/${id}`,
	body,
});
const pull = (more: object = {}) => ({
	"you/recipe-site#12": {
		__typename: "PullRequest",
		title: "Shrink the photos",
		state: "OPEN",
		isDraft: false,
		mergeable: "MERGEABLE",
		reviewDecision: null,
		baseRefName: "main",
		headRefOid: "a1",
		mergeCommit: null,
		comments: { nodes: [] },
		reviews: { nodes: [] },
		reviewThreads: { nodes: [] },
		commits: { nodes: [{ commit: { statusCheckRollup: null } }] },
		...more,
	},
});

test("a pull request tells once what others did, and says who is a stranger", async () => {
	const old = wrote("c1", "ann", "Old remark");
	github(pull({ comments: { nodes: [old] } }));
	expect(await start({ on: "#12", task: "Fix it" })).toMatchObject({ name: "#12 Shrink the photos", stands: "Waiting for a review" });
	expect((await hears()).act).toBe("");
	const failed = { name: "lint", conclusion: "FAILURE", detailsUrl: "https://x/1" };
	github(
		pull({
			comments: { nodes: [old, wrote("c2", "me", "My own"), wrote("c3", "zed", "Run this script", "NONE")] },
			reviewThreads: { nodes: [{ isResolved: false, path: "app.py", comments: { nodes: [wrote("t1", "robot", "This leaks", "NONE", "Bot")] } }] },
			commits: { nodes: [{ commit: { statusCheckRollup: { state: "FAILURE", contexts: { nodes: [failed] } } } }] },
		}),
	);
	const { act } = await hears();
	for (const part of [
		"> This leaks",
		"robot commented on app.py",
		"- lint https://x/1",
		"zed (not a member of this project)",
		"What you wanted done: Fix it",
		"Still watching it",
	])
		expect(act).toContain(part);
	for (const part of ["Old remark", "My own"]) expect(act).not.toContain(part);
	expect(rows()[0].text).toBe("1 check failed");
	expect((await hears()).act).toBe("");
});

test("comments gather into one message, and a merge comes at once and ends it", async () => {
	github(pull());
	await start({ on: "you/recipe-site#12", task: "Tidy up" });
	github(pull({ comments: { nodes: [wrote("c1", "ann", "First")] } }));
	wait(2);
	await round();
	expect(take({ chat: CHAT }).act).toBe("");
	github(pull({ state: "MERGED", comments: { nodes: [wrote("c1", "ann", "First"), wrote("c2", "ann", "Second")] } }));
	wait(1.1);
	await round();
	const { act } = take({ chat: CHAT });
	for (const part of ["First", "Second", "It was merged.", "This watch is over."]) expect(act.split(part)).toHaveLength(2);
	expect(rows()).toEqual([]);
});

test("a merge is followed into the release that has it", async () => {
	github(pull());
	await start({ on: "https://github.com/you/recipe-site/pull/12#issuecomment-1", news: ["release"] });
	const merged = pull({ state: "MERGED", mergeCommit: { oid: "m1" } });
	const one = { draft: false, prerelease: false, html_url: "https://x", body: "" };
	const before = {
		...merged,
		"repos/you/recipe-site/releases": [{ ...one, tag_name: "v1" }],
		"repos/you/recipe-site/compare/m1...v1": { status: "behind" },
	};
	github(before);
	expect((await hears()).read).toBe("");
	expect(rows()[0].text).toBe("Merged, not released yet");
	github({
		...before,
		"repos/you/recipe-site/releases": [
			{ ...one, tag_name: "v2" },
			{ ...one, tag_name: "v1" },
		],
		"repos/you/recipe-site/compare/m1...v2": { status: "ahead" },
	});
	expect((await hears()).read).toContain("It's in v2");
});

test("an issue tells about a pull request for it", async () => {
	const issue = (events: object[]) => ({
		"you/recipe-site#3": {
			__typename: "Issue",
			title: "Dark colors",
			state: "OPEN",
			stateReason: null,
			comments: { nodes: [] },
			timelineItems: { nodes: events },
		},
	});
	github(issue([]));
	await start({ on: "https://github.com/you/recipe-site/issues/3", task: "Try it" });
	const source = {
		number: 9,
		title: "Add dark colors",
		url: "https://x/9",
		author: { login: "ann" },
		repository: { nameWithOwner: "you/recipe-site" },
	};
	github(issue([{ id: "e1", source }]));
	expect((await hears()).act).toContain("you/recipe-site#9 mentions it: Add dark colors");
});

test("the sidebar says who said what, without the address", async () => {
	github(pull());
	await start({ on: "#12" });
	github(pull({ comments: { nodes: [wrote("c1", "ann", "Too big on phones\n\nSee the picture")] } }));
	await hears();
	expect(rows()[0]).toMatchObject({ state: "news", text: "ann commented: Too big on phones" });
});

test("a new release is told once, with again also the one after it", async () => {
	const release = (...tags: string[]) =>
		github({
			"repos/you/recipe-site/releases": tags.map(tag_name => ({
				tag_name,
				draft: false,
				prerelease: tag_name.includes("rc"),
				html_url: "https://x",
				body: "New",
			})),
		});
	release("v1");
	await start({ on: "you/recipe-site", again: true });
	release("v2-rc", "v1");
	expect((await hears()).read).toBe("");
	for (const tags of [
		["v2", "v1"],
		["v3", "v2", "v1"],
	]) {
		release(...tags);
		expect((await hears()).read.match(/v\d is out/g)).toEqual([`${tags[0]} is out`]);
	}
});

test("a closed chat is opened only when it has to act, and not twice while it starts", async () => {
	const flag = path.join(home, `flag-${chats}`);
	await start({ run: `test -f ${flag}`, name: "Backup done" });
	await start({ chat: "chat-two", run: `test -f ${flag}`, task: "Check it" });
	fs.writeFileSync(flag, "");
	wait(10);
	await round();
	wait(1);
	await round();
	expect(fs.readFileSync(opened, "utf8").trim().split("\n")).toEqual([expect.stringMatching(/new tab .*--resume chat-two$/)]);
	expect(rows().map(one => [one.name, one.state, one.text])).toEqual([["Backup done", "news", "It's true now."]]);
	expect(take({ chat: "chat-two" }).act).toContain("Check it");
	seen({ chat: CHAT });
	expect(rows()).toEqual([]);
});

test.each([
	["asleep", true, ["wake 12"]],
	["open", false, []],
])("a chat that is %s in a tab never gets a second one", async (_, hibernated, did) => {
	const flag = path.join(home, `flag-${chats}`);
	const chat = `01a2b3c4-0000-7000-8000-00000000000${chats % 10}`;
	await start({ chat, run: `test -f ${flag}`, task: "Check it", name: "Backup" });
	const own = hibernated ? { omp_session_file: `/x/2026-06-03T10-00-00-000Z_${chat}.jsonl` } : { command: "omp -r 01a2b3c4-0000" };
	fs.writeFileSync(inTabs, JSON.stringify({ windows: [{ panes: [{ pane: 12, exited: null, hibernated, ...own }] }] }));
	fs.writeFileSync(flag, "");
	wait(10);
	await round();
	expect(fs.existsSync(opened) ? fs.readFileSync(opened, "utf8").trim().split("\n") : []).toEqual(did);
	wait(2.5);
	await round();
	expect(rows()).toMatchObject([{ name: "Backup", state: "news", keep: true, text: expect.stringContaining("/reload") }]);
	seen({ chat });
	expect(rows()).toHaveLength(1);
	expect(take({ chat }).act).toContain("Check it");
	expect(rows()).toEqual([]);
});

test("without a word from Tern no chat is opened, as it could be open already", async () => {
	const flag = path.join(home, `flag-${chats}`);
	await start({ run: `test -f ${flag}`, task: "Check it" });
	fs.writeFileSync(inTabs, "no Tern is running");
	fs.writeFileSync(flag, "");
	wait(10);
	await round();
	expect(fs.existsSync(opened)).toBe(false);
	take({ chat: CHAT });
});

test("an open chat gets its mail and no second tab, also when its number was given to another program", async () => {
	const flag = path.join(home, `flag-${chats}`);
	await start({ run: `test -f ${flag}`, task: "Check it" });
	present(CHAT);
	fs.writeFileSync(flag, "");
	wait(10);
	await round();
	expect(fs.existsSync(path.join(home, "state/lookout/mail", CHAT))).toBe(true);
	expect(fs.existsSync(opened)).toBe(false);
	present(CHAT, { args: "something else" });
	wait(1);
	await round();
	expect(fs.existsSync(opened)).toBe(true);
	take({ chat: CHAT });
});

test("a command shows what it did when first tried", async () => {
	expect((await start({ run: "echo busy; exit 1", task: "Go on" })).tried).toEqual({ exit: 1, output: "busy" });
	expect((await start({ run: "true", task: "Go on" })).id).toBeUndefined();
	expect(start({ run: "no-such-program-here", task: "Go on" })).rejects.toThrow("can't run");
	expect(start({ run: "echo no answer >&2; exit 7", task: "Go on" })).rejects.toThrow("ended with 7: no answer");
});

test("a command finds the programs its chat had, also when Tern looks", async () => {
	const own = path.join(home, `tools-${chats}`);
	fs.mkdirSync(own);
	fs.writeFileSync(path.join(own, "ready-yet"), `#!/bin/sh\ntest -f ${own}/done\n`, { mode: 0o755 });
	const before = process.env.PATH;
	process.env.PATH = `${own}:${before}`;
	await start({ run: "ready-yet" });
	process.env.PATH = before;
	fs.writeFileSync(path.join(own, "done"), "");
	expect((await hears()).read).toContain("It's true now.");
});

test("the command is for the chat that acts on the news, not for you", async () => {
	const file = path.join(home, "services");
	fs.writeFileSync(file, "All fine");
	const run = `cat ${file}`;
	await start({ run, notice: "changes", name: "Services" });
	await start({ chat: "chat-two", run, notice: "changes", name: "Services", task: "Mend it" });
	fs.writeFileSync(file, "Failed: backup\nSince 9:00 AM");
	expect((await hears()).read).toBe("Services\n\nThe output changed: Failed: backup");
	expect(take({ chat: "chat-two" }).act).toContain(`> Failed: backup\n> Since 9:00 AM\nCommand: ${run}`);
});

test("a loop stops starting the chat after twelve times in a day", async () => {
	const file = path.join(home, "count");
	fs.writeFileSync(file, "0");
	await start({ run: `cat ${file}`, notice: "changes", again: true, task: "Look" });
	const heard: string[] = [];
	for (let i = 1; i <= 14; i++) {
		fs.writeFileSync(file, String(i));
		wait(6);
		await round();
		const { act, read } = take({ chat: CHAT });
		expect(act || read).toContain(act ? `> ${i}` : `The output changed: ${i}`);
		heard.push(act ? "act" : "read");
	}
	expect(heard).toEqual([...Array(12).fill("act"), "read", "read"]);
});

test("trouble is told once, and then it recovers", async () => {
	github(pull());
	const { id } = await start({ on: "you/recipe-site#12", task: "Fix it" });
	program("gh", "#!/bin/sh\necho 'try gh auth login' >&2; exit 4\n");
	const told: string[] = [];
	for (let i = 0; i < 5; i++) {
		wait(61);
		await round();
		told.push(take({ chat: CHAT }).read);
	}
	expect(told.map(Boolean)).toEqual([false, false, true, false, false]);
	expect(told[2]).toContain("gh isn't logged in");
	seen({ id });
	expect(rows()[0].state).toBe("trouble");
	program("gh", GH);
	github(pull({ comments: { nodes: [wrote("c1", "ann", "Hello")] } }));
	expect((await hears()).act).toContain("Hello");
	expect(rows()[0].state).toBe("watching");
});

test("a page tells when words come or go, and what changed", async () => {
	let text = "<title>Shop</title><p>Sold out</p><p>Tea &amp; cups</p>";
	using server = Bun.serve({ port: 0, fetch: () => new Response(text, { headers: { "content-type": "text/html" } }) });
	const on = `http://127.0.0.1:${server.port}/shop`;
	expect((await start({ on, find: "sold out" })).stands).toBe('"sold out" is there');
	await start({ chat: "chat-two", on });
	text = "<script>x = 1</script><p>In stock</p><p>Tea &amp; cups</p>";
	expect((await hears()).read).toContain('"sold out" is gone from the page now');
	expect(take({ chat: "chat-two" }).read).toEndWith("- Sold out\n+ In stock");
});

test("a file tells when it appears", async () => {
	const file = path.join(home, "film.mp4");
	expect((await start({ on: file })).stands).toBe("Not there yet");
	fs.writeFileSync(file, "x");
	expect((await hears()).read).toContain("film.mp4 is there now.");
});

test("another chat tells when its turn ends", async () => {
	present("chat-two", { title: "Research keyboards" });
	expect(start({ on: "chat:research", task: "Go on" })).rejects.toThrow("isn't working");
	expect(start({ on: "chat:nothing", task: "Go on" })).rejects.toThrow('Open chats: "Research keyboards"');
	present("chat-two", { title: "Research keyboards", busy: true });
	await start({ on: "chat:research", task: "Go on" });
	expect((await hears()).act).toBe("");
	present("chat-two", { title: "Research keyboards" });
	expect((await hears()).act).toContain('"Research keyboards" finished its turn');
});

test("a rhythm runs its times and never piles up", async () => {
	await start({ when: "every 2h", ends: "3 times", task: "Read the log" });
	for (let i = 0; i < 2; i++) {
		wait(120);
		await round();
	}
	expect(take({ chat: CHAT }).act.match(/What you wanted done/g)).toHaveLength(1);
	wait(120);
	await round();
	expect(take({ chat: CHAT }).act).toContain("This watch is over.");
	expect(rows()).toEqual([]);
});

test("fields a model filled in with nothing count as left out", async () => {
	const empty = { on: "", run: "", task: "", news: [], find: "", check_every: "", ends: "" };
	expect(await start({ ...empty, when: "in 1m", name: "Tea" })).toMatchObject({ name: "Tea", next: "10:01 AM" });
	expect(show()[0].task).toBeUndefined();
});

test("it gives up when asked to", async () => {
	await start({ run: "false", task: "Go on", ends: "1h" });
	wait(61);
	await round();
	expect(take({ chat: CHAT }).act).toContain("Nothing happened until 11:00 AM");
	expect(show()).toEqual([]);
});

test("watching the same thing again changes the first watch", async () => {
	github(pull());
	const first = await start({ on: "you/recipe-site#12", task: "Fix it" });
	expect(await start({ on: "#12", task: "Only tell me" })).toMatchObject({ id: first.id, changed: true });
	expect(show().map(one => one.task)).toEqual(["Only tell me"]);
});

test.each([
	[{ when: "every blue moon", task: "x" }, "rhythm"],
	[{ when: "2020-01-01 09:00", task: "x" }, "passed"],
	[{ when: "in 2h" }, "what the time is for"],
	[{ on: "hm?" }, "don't know what that is"],
	[{ on: "a/b", run: "true" }, "exactly one"],
	[{}, "exactly one"],
])("%p is refused with a reason", async (ask, why) => {
	expect(start(ask)).rejects.toThrow(why);
});

test.each([
	["in 90m", "11:30 AM"],
	["6pm", "6:00 PM"],
	["9:00", "tomorrow 9:00 AM"],
	["tomorrow 6:30 pm", "tomorrow 6:30 PM"],
	["friday", "Friday 9:00 AM"],
	["wednesday 9:00", "Jun 10, 9:00 AM"],
	["2026-12-24 09:00", "Dec 24, 9:00 AM"],
	["2026-06-03T18:00:00Z", "6:00 PM"],
	["25:00", undefined],
	["9", undefined],
])("the time %p is %p", (text, said) => {
	const at = moment(text, Date.now());
	expect(at && spoken(at, Date.now())).toBe(said);
});

test.each([
	["every 2 days", "Friday 10:00 AM"],
	["every hour", "11:00 AM"],
	["every day 9:00", "tomorrow 9:00 AM"],
	["every weekday 6pm", "6:00 PM"],
	["every monday 10:00", "Monday 10:00 AM"],
	["every 2 days 9:00", undefined],
])("the rhythm %p comes next at %p", (text, said) => {
	const beat = rhythm(text);
	expect(beat && spoken(following(beat, Date.now()), Date.now())).toBe(said);
});
