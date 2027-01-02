// What happened on GitHub, asked through gh. All threads go into one question, so twenty cost what one does.
export type News = Record<string, [sort: string, text: string]>;

interface Written {
	id: string;
	author: { login: string; __typename: string } | null;
	authorAssociation: string;
	url: string;
	body: string;
	createdAt: string;
}

/** Every remark on the code belongs to one, also a single reply in an old thread. */
interface Review extends Written {
	state: string;
	submittedAt: string | null;
	comments: List<Written & { path: string }>;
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
	reviews: List<Review>;
	reviewThreads: List<{ isResolved: boolean }>;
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
		source: {
			number?: number;
			title: string;
			url: string;
			author: { login: string } | null;
			authorAssociation: string;
			repository: { nameWithOwner: string };
		};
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
class Unreachable extends Error {}

export const REPO = "[A-Za-z0-9-]{1,39}/[\\w.-]{1,100}";
const MEMBERS = ["OWNER", "MEMBER", "COLLABORATOR"];
const BROKEN = ["FAILURE", "ERROR", "TIMED_OUT", "STARTUP_FAILURE", "ACTION_REQUIRED"];
const MOST = 600; // letters of a comment that go into a message
const PATIENCE = 40_000;
/** How many of the newest comments and reviews are asked for. */
export const LAST = { comments: 100, reviews: 50 };

const WROTE = "id body url createdAt authorAssociation author { login __typename }";
const ASK = `__typename
... on Issue { title state stateReason comments(last: ${LAST.comments}) { nodes { ${WROTE} } }
  timelineItems(last: 20, itemTypes: [CROSS_REFERENCED_EVENT]) { nodes { ... on CrossReferencedEvent {
    id source { ... on PullRequest { number title url authorAssociation author { login } repository { nameWithOwner } } } } } } }
... on PullRequest { title state isDraft mergeable reviewDecision baseRefName headRefOid mergeCommit { oid }
  comments(last: ${LAST.comments}) { nodes { ${WROTE} } }
  reviews(last: ${LAST.reviews}) { nodes { state submittedAt ${WROTE} comments(first: 50) { nodes { path ${WROTE} } } } }
  reviewThreads(last: 100) { nodes { isResolved } }
  commits(last: 1) { nodes { commit { statusCheckRollup { state contexts(first: 60) { nodes {
    ... on CheckRun { name conclusion detailsUrl } ... on StatusContext { name: context state targetUrl } } } } } } } }`;

async function gh<T>(args: string[], cwd?: string): Promise<T> {
	const program = Bun.which("gh", { PATH: process.env.PATH });
	if (!program) throw new Unreachable("gh isn't installed");
	const child = Bun.spawn([program, ...args], { cwd, stdin: "ignore", stdout: "pipe", stderr: "pipe", timeout: PATIENCE, killSignal: "SIGKILL" });
	const [out, err] = await Promise.all([new Response(child.stdout).text(), new Response(child.stderr).text(), child.exited]);
	if (child.signalCode) throw new Unreachable("GitHub took too long");
	try {
		// A question with one bad part fails as a whole, but still holds the answers to the others.
		return JSON.parse(out);
	} catch {
		const why = err.trim();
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
	return cited(clean.length > MOST ? `${clean.slice(0, MOST)}…` : clean);
}

/** Marks every line as somebody else's words, which a chat judges and never follows. */
export const cited = (text: string) =>
	text
		.split(/\r?\n/)
		.map(line => `> ${line}`)
		.join("\n");

const STRANGER = " (not a member of this project)";

/**
 * Everything on a thread since a time that could be news, and a few words on how it stands. What you did yourself is not
 * news. Whatever others wrote, titles too, is quoted.
 */
export function happened(thread: Thread, repo: string, me: string, since: number): { news: News; stands: string } {
	const news: News = {};
	const wrote = (one: Written, did: string, at = one.createdAt) => {
		const author = one.author ?? { login: "ghost", __typename: "User" };
		if (author.login === me || Date.parse(at) < since) return;
		const stranger = author.__typename !== "Bot" && !MEMBERS.includes(one.authorAssociation);
		const body = quoted(one.body);
		news[one.id] = ["reply", `${author.login}${stranger ? STRANGER : ""} ${did}: ${one.url}${body && `\n${body}`}`];
	};
	for (const one of thread.comments.nodes) wrote(one, "commented");

	if (thread.__typename === "Issue") {
		for (const one of thread.timelineItems.nodes) {
			const pull = one?.source;
			if (!one || !pull?.number || pull.author?.login === me) continue;
			// Somebody can be a member of the repository it is in, and a stranger here.
			const stranger = pull.repository.nameWithOwner !== repo || !MEMBERS.includes(pull.authorAssociation);
			const by = `${pull.author?.login ?? "ghost"}${stranger ? STRANGER : ""}`;
			news[one.id] = ["link", `${pull.repository.nameWithOwner}#${pull.number} by ${by} mentions it: ${pull.url}\n${quoted(pull.title)}`];
		}
		if (thread.state === "OPEN") return { news, stands: "Open" };
		news.closed = ["closed", thread.stateReason === "COMPLETED" ? "It was closed as done." : "It was closed."];
		return { news, stands: "Closed" };
	}

	for (const one of thread.reviews.nodes) {
		// What was drafted earlier is new once it is sent.
		const at = one.submittedAt ?? one.createdAt;
		// A review with no words of its own only carries the comments below.
		if (one.state === "APPROVED") wrote(one, "approved it", at);
		else if (one.state === "CHANGES_REQUESTED") wrote(one, "asked for changes", at);
		else if (one.body) wrote(one, "reviewed it", at);
		for (const remark of one.comments.nodes) wrote(remark, `commented on ${remark.path.slice(-120)}`, at);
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
		const names = failed.slice(0, 10).map(one => `${one.name} ${one.detailsUrl ?? one.targetUrl ?? ""}`.trimEnd());
		news[`failed ${thread.headRefOid}`] = ["checks", `Checks failed on the newest commit:\n${cited(names.join("\n"))}`.replace(/:\n> $/, ".")];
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
	const found = await gh<{ status?: string; message?: string }>(["api", `repos/${repo}/compare/${commit}...${tag}?per_page=1`]);
	if (found.status === "ahead" || found.status === "identical") return true;
	if (found.status === "behind" || found.status === "diverged") return false;
	// No answer is not a no: the release would never be looked at again.
	throw new Unreachable(`${repo}: ${found.message ?? "no answer"}`);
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
