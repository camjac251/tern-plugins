// What can be watched, and how each thing is looked at.
import * as fs from "node:fs";
import * as os from "node:os";
import * as path from "node:path";
import { following, type Rhythm, spoken } from "./clock";
import * as github from "./github";

export type Sort = "thread" | "releases" | "run" | "page" | "file" | "command" | "chat" | "time";

export interface Watch {
	id: number;
	chat: string;
	/** The chat's own file, by which Up Next finds its tab. */
	file?: string;
	cwd: string;
	/** Where the chat finds its programs, for a command: Tern may know fewer folders. */
	path?: string;
	sort: Sort;
	/** owner/repo#12, owner/repo, owner/repo/RUN, an address, a path, a command, a chat's id, or the time as it was given. */
	on: string;
	name: string;
	named: boolean;
	/** What the chat does when there is news. Without it you are only told. */
	task?: string;
	news: string[];
	find?: string;
	notice: "passes" | "fails" | "changes";
	again: boolean;
	pace?: number;
	rhythm?: Rhythm;
	times?: number;
	count: number;
	ends?: number;
	made: number;
	due: number;
	live: boolean;
	memory: Memory;
	stands: string;
	/** Looks in a row that did not work. */
	tries: number;
	/** When there was news last. */
	stirred?: number;
	/** When it started the chat in the last day. */
	woke: number[];
	/** The round that looks at it now. Changed meanwhile, it is not what that round looked at. */
	claim?: string;
}

interface Memory {
	/** When a thread was looked at last. */
	at?: number;
	known?: string[];
	without?: string[];
	mark?: string;
	text?: string;
	there?: boolean;
}

export interface Look {
	news: github.News;
	stands: string;
	memory: Memory;
	over?: boolean;
	name?: string;
	tried?: { exit: number; output: string };
}

export interface Chat {
	pid: number;
	args: string;
	busy: boolean;
	title: string;
	cwd: string;
	file?: string;
}

const PAGE = 3_000_000;
const KEPT = 100_000;
const MINUTE = 60_000;
const PATIENCE = 80_000; // for one look, so that one that hangs never holds up the others
const SKEW = 10 * MINUTE; // how far GitHub's clock and this one may be apart

export const STATE = path.join(process.env.XDG_STATE_HOME || path.join(os.homedir(), ".local/state"), "lookout");

/** The command a process runs, by which a number that was given out again is told from the chat that had it. */
export function runs(pid: number): string {
	return Bun.spawnSync(["ps", "-o", "args=", "-p", String(pid)])
		.stdout.toString()
		.trim();
}

/** What an open chat said about itself last, or nothing when it isn't open. */
export function chatOf(id: string): Chat | undefined {
	try {
		const chat: Chat = JSON.parse(fs.readFileSync(path.join(STATE, "chats", `${id}.json`), "utf8"));
		return runs(chat.pid) === chat.args ? chat : undefined;
	} catch {
		return undefined;
	}
}

export function openChats(): Map<string, Chat> {
	const found = new Map<string, Chat>();
	for (const file of fs.readdirSync(path.join(STATE, "chats"))) {
		const id = /^(.+)\.json$/.exec(file)?.[1];
		const chat = id && chatOf(id);
		if (chat) found.set(id, chat);
	}
	return found;
}

const ENTITIES = new Map(Object.entries({ amp: "&", lt: "<", gt: ">", quot: '"', apos: "'", nbsp: " ", rsquo: "’", ldquo: "“", rdquo: "”" }));
const letter = (code: number) => (code <= 0x10ffff ? String.fromCodePoint(code) : " ");
/** Typed quotes and printed ones are the same to somebody who looks for words. */
const loose = (text: string) => text.toLowerCase().replace(/[‘’]/g, "'").replace(/[“”]/g, '"');

/** A web page as the lines you would read. */
function words(raw: string): string[] {
	return raw
		.replace(/<(script|style|noscript|svg|head)\b[\s\S]*?<\/\1>/gi, " ")
		.replace(/<(?:br|\/title|\/p|\/div|\/li|\/h\d|\/tr|\/td|\/section|\/article)\b[^>]*>/gi, "\n")
		.replace(/<[^>]+>/g, " ")
		.replace(/&(?:#(\d+)|#x([\da-f]+)|(\w+));/gi, (all, code, hex, name) =>
			name ? (ENTITIES.get(name) ?? all) : letter(code ? Number(code) : Number.parseInt(hex, 16)),
		)
		.split("\n")
		.map(line => line.replace(/\s+/g, " ").trim())
		.filter(Boolean);
}

function differs(old: string, now: string): string {
	const before = old.split("\n");
	const after = now.split("\n");
	const lines = [
		...before.filter(line => !after.includes(line)).map(line => `- ${line}`),
		...after.filter(line => !before.includes(line)).map(line => `+ ${line}`),
	];
	return `${lines
		.slice(0, 8)
		.map(line => line.slice(0, 200))
		.join("\n")}${lines.length > 8 ? "\n…" : ""}`;
}

async function page({ on, find, memory }: Watch): Promise<Look> {
	const answer = await fetch(on, {
		headers: { "User-Agent": "Mozilla/5.0 (X11; Linux x86_64) Lookout", Accept: "text/html,*/*" },
		signal: AbortSignal.timeout(25_000),
	});
	if (!answer.ok) throw new Error(`the page answered ${answer.status}`);
	const raw = (await answer.text()).slice(0, PAGE);
	const lines = raw.slice(0, 2000).includes("<") ? words(raw) : raw.split("\n");
	if (find) {
		const there = loose(lines.join(" ")).includes(loose(find));
		const text = `"${find}" is ${there ? "on" : "gone from"} the page now: ${on}`;
		const news: github.News = memory.there !== undefined && memory.there !== there ? { [`${there} ${Date.now()}`]: ["page", text] } : {};
		return { news, stands: `"${find}" is ${there ? "there" : "not there"}`, memory: { there } };
	}
	const text = lines.join("\n").slice(0, KEPT);
	const changed = memory.text !== undefined && memory.text !== text;
	return {
		news: changed ? { [String(Date.now())]: ["page", `The page changed: ${on}\n${github.cited(differs(memory.text ?? "", text))}`] } : {},
		stands: changed ? "Changed" : "No change yet",
		memory: { text },
	};
}

async function file({ on, memory }: Watch): Promise<Look> {
	const now = fs.statSync(on, { throwIfNoEntry: false });
	const mark = now ? `${now.mtimeMs} ${now.size}` : "gone";
	const was = memory.mark ?? mark;
	const did = was === "gone" ? "is there now" : mark === "gone" ? "is gone" : "changed";
	return {
		news: was === mark ? {} : { [`${mark} ${Date.now()}`]: ["file", `${on} ${did}.`] },
		stands: now ? "No change yet" : "Not there yet",
		memory: { mark },
	};
}

/** What a program writes, as far as it has come. */
function gathered(stream: ReadableStream<Uint8Array>): { end: Promise<void>; text: () => string } {
	const parts: Uint8Array[] = [];
	const read = async () => {
		for await (const part of stream) parts.push(part);
	};
	return { end: read(), text: () => Buffer.concat(parts).toString() };
}

async function command({ on, cwd, path: PATH, notice, memory }: Watch): Promise<Look> {
	const child = Bun.spawn(["/bin/sh", "-c", on], {
		cwd,
		env: { ...process.env, PATH },
		stdin: "ignore",
		stdout: "pipe",
		stderr: "pipe",
		detached: true,
	});
	// Ends whatever the shell started too, which would otherwise go on and hold its output open.
	const stop = () => {
		try {
			process.kill(-child.pid, "SIGKILL");
		} catch {} // it all ended by itself
	};
	let late = false;
	const timer = setTimeout(() => {
		late = true;
		stop();
	}, MINUTE);
	const [outs, errs] = [gathered(child.stdout), gathered(child.stderr)];
	const exit = await child.exited;
	clearTimeout(timer);
	stop();
	// What made itself independent, such as a shared ssh connection, can still hold it open.
	await Promise.race([Promise.all([outs.end, errs.end]), Bun.sleep(1000)]);
	if (late) throw new Error("the command took over a minute");
	const [out, err] = [outs.text(), errs.text()];
	if (exit === 126 || exit === 127) throw new Error(`the command can't run: ${err.trim().slice(-200)}`);
	// Else a check that broke would look like one that has nothing to tell yet, forever.
	if (notice === "passes" && exit > 1 && err.trim()) throw new Error(`the command ended with ${exit}: ${err.trim().slice(-200)}`);
	if (notice === "changes" && exit) throw new Error(`the command failed: ${err.trim().slice(-200) || exit}`);
	const output = (out.trim() || err.trim()).slice(-1500);
	const mark = notice === "changes" ? String(Bun.hash(out)) : exit ? "fails" : "passes";
	const news = mark !== memory.mark && (notice === "changes" ? memory.mark !== undefined : mark === notice);
	const what = { changes: "The output changed.", passes: "It's true now.", fails: "It's no longer true." }[notice];
	return {
		news: news ? { [`${mark} ${Date.now()}`]: ["command", `${what}\n${github.quoted(output)}`.trimEnd()] } : {},
		stands: output.split("\n").at(-1)?.slice(0, 80) || { passes: "Not yet", fails: "Fine so far", changes: "No change yet" }[notice],
		memory: { mark },
		tried: { exit, output },
	};
}

async function chat({ on, name }: Watch): Promise<Look> {
	const other = chatOf(on);
	if (other?.busy) return { news: {}, stands: "Working", memory: {} };
	return {
		news: { over: ["chat", `The chat "${name}" ${other ? "finished its turn" : "was closed"}.`] },
		stands: "Finished",
		memory: {},
		over: true,
	};
}

async function run({ on }: Watch): Promise<Look> {
	const [owner, repo, number] = on.split("/");
	const { over, stands, title } = await github.run(`${owner}/${repo}`, number);
	const news: github.News = over
		? { over: ["run", `The run ended with ${stands}: https://github.com/${owner}/${repo}/actions/runs/${number}\n${github.quoted(title)}`] }
		: {};
	return { news, stands: stands[0].toUpperCase() + stands.slice(1), memory: {}, over, name: title };
}

async function releases({ on, memory }: Watch): Promise<Look> {
	const newest = await github.releases(on);
	const known = memory.known;
	const fresh = known ? newest.filter(one => !known.includes(one.tag_name)) : [];
	return {
		news: Object.fromEntries(
			fresh.map(one => [one.tag_name, ["release", `${on} ${one.tag_name} is out: ${one.html_url}\n${github.quoted(one.body)}`.trim()]]),
		),
		stands: newest[0] ? `Newest is ${newest[0].tag_name}` : "No release yet",
		memory: { known: [...new Set([...(known ?? []), ...newest.map(one => one.tag_name)])] },
	};
}

async function time({ due, rhythm }: Watch): Promise<Look> {
	const now = Date.now();
	const late = now - due > 15 * MINUTE ? ` (meant for ${spoken(due, now)})` : "";
	return { news: { [due]: ["time", `It's ${spoken(now, now)}${late}.`] }, stands: "", memory: {}, over: !rhythm };
}

async function thread({ on, news: wants, memory, made }: Watch, found: github.Thread | null, me: string): Promise<Look> {
	if (!found) throw new Error(`${on} isn't there, or you can't see it`);
	const [repo, number] = on.split("#");
	const { news, stands } = github.happened(found, repo, me, made - SKEW);
	const lists = { comments: found.comments.nodes, reviews: found.__typename === "PullRequest" ? found.reviews.nodes : [] };
	for (const kind of ["comments", "reviews"] as const) {
		const [oldest] = lists[kind];
		if (memory.at && lists[kind].length >= github.LAST[kind] && Date.parse(oldest.createdAt) > memory.at)
			news[`gap ${oldest.id}`] = ["reply", "More was written than I can list here. Read the whole thread."];
	}
	const look: Look = {
		news: {},
		stands,
		memory: { at: Date.now(), known: [...new Set([...(memory.known ?? []), ...Object.keys(news)])].slice(-3000) },
		over: found.state !== "OPEN",
		name: `#${number} ${found.title}`,
	};
	for (const id in news) {
		if (wants.includes(news[id][0]) && !memory.known?.includes(id)) look.news[id] = news[id];
	}
	if (found.__typename === "PullRequest" && found.mergeCommit && found.state === "MERGED" && wants.includes("release")) {
		// Releases that don't have it will never have it.
		const without = new Set(memory.without);
		look.over = false;
		look.stands = "Merged, not released yet";
		for (const one of (await github.releases(repo)).reverse()) {
			if (without.has(one.tag_name)) continue;
			if (await github.contains(repo, one.tag_name, found.mergeCommit.oid)) {
				look.news.release = ["release", `It's in ${one.tag_name}: ${one.html_url}`];
				look.stands = `Released in ${one.tag_name}`;
				look.over = true;
				break;
			}
			without.add(one.tag_name);
		}
		look.memory.without = [...without];
	}
	// Nothing ends without a word, such as one you only wanted to hear about once it is merged.
	const end = news.merged ?? news.closed;
	if (look.over && end && !look.news.merged && !look.news.closed && !look.news.release) look.news.over = end;
	return look;
}

const LOOKS: Record<Exclude<Sort, "thread">, (watch: Watch) => Promise<Look>> = { page, file, command, chat, run, releases, time };
const PACE: Record<Sort, number> = {
	page: 15 * MINUTE,
	file: 15_000,
	command: 5 * MINUTE,
	chat: 10_000,
	run: MINUTE,
	releases: 30 * MINUTE,
	time: MINUTE,
	thread: MINUTE,
};

/** When to look next. GitHub threads are looked at often while something is going on. */
export function next(watch: Watch, look: Look, now: number): number {
	if (watch.rhythm) return following(watch.rhythm, Math.max(now, watch.due));
	if (watch.pace) return now + watch.pace;
	const quiet = now - (watch.stirred ?? watch.made);
	if (watch.sort !== "thread" || look.stands === "Checks running" || quiet < 60 * MINUTE) return now + PACE[watch.sort];
	return now + (quiet < 1440 * MINUTE ? 3 : 10) * MINUTE;
}

/** Looks at many things at once, and passes on each as soon as it is known. One that didn't work gives the reason instead. */
export async function lookAt(watches: Watch[], found: (watch: Watch, look: Look | string) => void): Promise<void> {
	const keep = async (watch: Watch, look: () => Promise<Look>) => {
		const { promise, reject } = Promise.withResolvers<never>();
		const timer = setTimeout(() => reject(new Error("it took too long")), PATIENCE);
		const result = await Promise.race([look(), promise]).catch(err => (err instanceof Error ? err.message : String(err)));
		clearTimeout(timer);
		found(watch, result);
	};
	const asked = watches.filter(one => one.sort === "thread");
	const jobs = watches.map(one => (one.sort === "thread" ? undefined : keep(one, () => LOOKS[one.sort as Exclude<Sort, "thread">](one))));
	for (let i = 0; i < asked.length; i += 20) {
		const some = asked.slice(i, i + 20);
		const answer = github.threads(some.map(one => one.on));
		jobs.push(...some.map((one, k) => keep(one, async () => thread(one, (await answer).found[k], (await answer).me))));
	}
	await Promise.all(jobs);
}
