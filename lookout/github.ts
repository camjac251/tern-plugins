// What happened on GitHub, asked through gh. All threads go into one question, so twenty cost what one does.
import { $ } from "bun";

export type News = Record<string, [sort: string, text: string]>;

interface Written {
	id: string;
	author: { login: string; __typename: string } | null;
	authorAssociation: string;
	url: string;
	body: string;
	state?: string;
}

interface List<T> {
	nodes: T[];
}

interface Check {
	name: string;
	conclusion?: string;
	state?: string;
	detailsUrl?: string;
	targetUrl?: string;
}

interface Pull {
	__typename: "PullRequest";
	title: string;
	state: "OPEN" | "CLOSED" | "MERGED";
	isDraft: boolean;
	mergeable: string;
	reviewDecision: string | null;
	baseRefName: string;
	headRefOid: string;
	mergeCommit: { oid: string } | null;
	comments: List<Written>;
	reviews: List<Written>;
	reviewThreads: List<{ isResolved: boolean; path: string; comments: List<Written> }>;
	commits: List<{ commit: { statusCheckRollup: { state: string; contexts: List<Check> } | null } }>;
}

interface Issue {
	__typename: "Issue";
	title: string;
	state: "OPEN" | "CLOSED";
	stateReason: string | null;
	comments: List<Written>;
	timelineItems: List<{
		id: string;
		source: { number?: number; title: string; url: string; author: { login: string } | null; repository: { nameWithOwner: string } };
	} | null>;
}

export type Thread = Pull | Issue;

export interface Release {
	tag_name: string;
	html_url: string;
	body: string;
	draft: boolean;
	prerelease: boolean;
}

/** GitHub, or gh, gave no answer. */
export class Unreachable extends Error {}

export const REPO = "[A-Za-z0-9-]{1,39}/[\\w.-]{1,100}";
const MEMBERS = ["OWNER", "MEMBER", "COLLABORATOR"];
const BROKEN = ["FAILURE", "ERROR", "TIMED_OUT", "STARTUP_FAILURE", "ACTION_REQUIRED"];
const MOST = 600; // letters of a comment that go into a message

const WROTE = "id body url authorAssociation author { login __typename }";
const ASK = `__typename
... on Issue { title state stateReason comments(last: 30) { nodes { ${WROTE} } }
  timelineItems(last: 20, itemTypes: [CROSS_REFERENCED_EVENT]) { nodes { ... on CrossReferencedEvent {
    id source { ... on PullRequest { number title url author { login } repository { nameWithOwner } } } } } } }
... on PullRequest { title state isDraft mergeable reviewDecision baseRefName headRefOid mergeCommit { oid }
  comments(last: 30) { nodes { ${WROTE} } }
  reviews(last: 20) { nodes { state ${WROTE} } }
  reviewThreads(last: 60) { nodes { isResolved path comments(last: 6) { nodes { ${WROTE} } } } }
  commits(last: 1) { nodes { commit { statusCheckRollup { state contexts(first: 60) { nodes {
    ... on CheckRun { name conclusion detailsUrl } ... on StatusContext { name: context state targetUrl } } } } } } } }`;

async function gh<T>(args: string[], cwd?: string): Promise<T> {
	const program = Bun.which("gh", { PATH: process.env.PATH });
	if (!program) throw new Unreachable("gh isn't installed");
	const done = await $`${program} ${args}`
		.cwd(cwd ?? process.cwd())
		.quiet()
		.nothrow();
	try {
		// A question with one bad part fails as a whole, but still holds the answers to the others.
		return JSON.parse(done.stdout.toString());
	} catch {
		const why = done.stderr.toString().trim();
		throw new Unreachable(why.includes("auth login") ? "gh isn't logged in" : why.split("\n")[0].slice(0, 160) || "gh gave no answer");
	}
}

/** The pull requests and issues named as "owner/repo#12", in the same order, and who is asking. */
export async function threads(names: string[]): Promise<{ found: (Thread | null)[]; me: string }> {
	const parts = names.map((name, i) => {
		const [owner, repo, number] = name.split(/[/#]/);
		return `t${i}: repository(owner: "${owner}", name: "${repo}") { issueOrPullRequest(number: ${Number(number)}) { ${ASK} } }`;
	});
	const answer = await gh<{ data?: { viewer: { login: string } } & Record<string, { issueOrPullRequest: Thread | null } | null> }>([
		"api",
		"graphql",
		"-f",
		`query=query { viewer { login } ${parts.join(" ")} }`,
	]);
	const data = answer.data;
	if (!data) throw new Unreachable("GitHub gave no answer");
	return { found: names.map((_, i) => data[`t${i}`]?.issueOrPullRequest ?? null), me: data.viewer.login };
}

export function quoted(text: string | null): string {
	const clean = (text ?? "")
		.replace(/<!--[\s\S]*?-->/g, "")
		.trim()
		.replace(/\n{3,}/g, "\n\n");
	if (!clean) return "";
	return (clean.length > MOST ? `${clean.slice(0, MOST)}…` : clean)
		.split(/\r?\n/)
		.map(line => `> ${line}`)
		.join("\n");
}

/** Everything on a thread that could be news, and a few words on how it stands. What you did yourself is not news. */
export function happened(thread: Thread, me: string): { news: News; stands: string } {
	const news: News = {};
	const wrote = (one: Written, did: string) => {
		const author = one.author ?? { login: "ghost", __typename: "User" };
		if (author.login === me) return;
		const stranger = author.__typename !== "Bot" && !MEMBERS.includes(one.authorAssociation);
		const body = quoted(one.body);
		news[one.id] = ["reply", `${author.login}${stranger ? " (not a member of this project)" : ""} ${did}: ${one.url}${body && `\n${body}`}`];
	};
	for (const one of thread.comments.nodes) wrote(one, "commented");

	if (thread.__typename === "Issue") {
		for (const one of thread.timelineItems.nodes) {
			const pull = one?.source;
			if (!one || !pull?.number || pull.author?.login === me) continue;
			news[one.id] = ["link", `${pull.repository.nameWithOwner}#${pull.number} mentions it: ${pull.title} ${pull.url}`];
		}
		if (thread.state === "OPEN") return { news, stands: "Open" };
		news.closed = ["closed", thread.stateReason === "COMPLETED" ? "It was closed as done." : "It was closed."];
		return { news, stands: "Closed" };
	}

	for (const one of thread.reviews.nodes) {
		// A review with no words of its own only carries the comments below.
		if (one.state === "APPROVED") wrote(one, "approved it");
		else if (one.state === "CHANGES_REQUESTED") wrote(one, "asked for changes");
		else if (one.body) wrote(one, "reviewed it");
	}
	for (const talk of thread.reviewThreads.nodes) {
		for (const one of talk.comments.nodes) wrote(one, `commented on ${talk.path}`);
	}
	if (thread.state !== "OPEN") {
		const merged = thread.state === "MERGED";
		news[merged ? "merged" : "closed"] = merged ? ["merged", "It was merged."] : ["closed", "It was closed without merging."];
		return { news, stands: merged ? "Merged" : "Closed" };
	}
	const rollup = thread.commits.nodes[0]?.commit.statusCheckRollup;
	const failed = (rollup?.contexts.nodes ?? []).filter(one => BROKEN.includes(one.conclusion || one.state || ""));
	const broken = rollup?.state === "FAILURE" || rollup?.state === "ERROR";
	const conflict = thread.mergeable === "CONFLICTING" && `onflicts with ${thread.baseRefName}`;
	if (broken) {
		const names = failed.slice(0, 10).map(one => `\n- ${one.name} ${one.detailsUrl ?? one.targetUrl ?? ""}`.trimEnd());
		news[`failed ${thread.headRefOid}`] = ["checks", `Checks failed on the newest commit:${names.join("")}`];
	}
	if (rollup?.state === "SUCCESS") news[`passed ${thread.headRefOid}`] = ["green", "All checks passed on the newest commit."];
	if (conflict) news[`conflict ${thread.headRefOid}`] = ["conflict", `It c${conflict}.`];
	const open = thread.reviewThreads.nodes.filter(one => !one.isResolved).length;
	const stands = conflict
		? `C${conflict}`
		: broken
			? `${failed.length || "Some"} check${failed.length === 1 ? "" : "s"} failed`
			: open
				? `${open} open comment${open === 1 ? "" : "s"}`
				: thread.isDraft
					? "Draft"
					: rollup?.state === "PENDING"
						? "Checks running"
						: thread.reviewDecision === "APPROVED"
							? "Approved"
							: "Waiting for a review";
	return { news, stands };
}

/** The newest releases of a repository, newest first, without drafts and previews. */
export async function releases(repo: string): Promise<Release[]> {
	const found = await gh<Release[] | { message?: string }>(["api", `repos/${repo}/releases?per_page=10`]);
	if (!Array.isArray(found)) throw new Unreachable(`${repo}: ${found.message ?? "no answer"}`);
	return found.filter(one => !one.draft && !one.prerelease);
}

export async function contains(repo: string, tag: string, commit: string): Promise<boolean> {
	const found = await gh<{ status?: string }>(["api", `repos/${repo}/compare/${commit}...${tag}?per_page=1`]);
	return found.status === "ahead" || found.status === "identical";
}

/** A workflow run on GitHub Actions. */
export async function run(repo: string, number: string): Promise<{ over: boolean; stands: string; title: string }> {
	const found = await gh<{ status?: string; conclusion?: string; display_title: string; message?: string }>([
		"api",
		`repos/${repo}/actions/runs/${number}`,
	]);
	if (!found.display_title || !found.status) throw new Unreachable(`${repo}: ${found.message ?? "no answer"}`);
	const over = found.status === "completed";
	return { over, stands: ((over && found.conclusion) || found.status).replaceAll("_", " "), title: found.display_title };
}

/** What a bare number means in a folder, as "owner/repo#12". Without one: the pull request of its branch. */
export async function here(cwd: string, number?: string): Promise<string> {
	if (number) return `${(await gh<{ nameWithOwner: string }>(["repo", "view", "--json", "nameWithOwner"], cwd)).nameWithOwner}#${number}`;
	const { url } = await gh<{ url: string }>(["pr", "view", "--json", "url"], cwd);
	return url.replace(/^https?:\/\/[^/]+\//, "").replace("/pull/", "#");
}
