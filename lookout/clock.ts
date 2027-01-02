// Times as people write them: "in 2h", "6pm", "tomorrow 9:00", "every monday 10:00". In milliseconds since 1970.
export type Rhythm = { length: number } | { days: number[]; at: Clock };
type Clock = [hour: number, minute: number];

const UNITS: Record<string, number> = { s: 1e3, m: 6e4, h: 36e5, d: 864e5, w: 6048e5 };
// Whole words only: a month or a morning is not a minute.
const PIECE = /(\d+)\s*(s(?:ec(?:ond)?s?)?|m(?:in(?:ute)?s?)?|h(?:(?:ou)?rs?)?|d(?:ays?)?|w(?:(?:ee)?ks?)?)(?![a-z])/g;
const DAYS = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"];
const MORNING: Clock = [9, 0]; // for a day without a time

const plain = (text: string) => text.trim().toLowerCase().replace(/\s+/g, " ");

/** How long "90m", "1h30m" or "2 days" is. */
export function span(text: string): number | undefined {
	const rest = plain(text);
	if (!rest || rest.replace(PIECE, "").replace(/ |and/g, "")) return undefined;
	return [...rest.matchAll(PIECE)].reduce((sum, [, count, unit]) => sum + Number(count) * UNITS[unit[0]], 0);
}

/** The time of day in "18:00", "6pm" or "6:30 pm". */
function hour(text: string): Clock | undefined {
	const found = /^(?:at )?(\d{1,2})(?::(\d{2}))?\s*(am|pm)?$/.exec(plain(text));
	if (!found || !(found[2] || found[3])) return undefined;
	let h = Number(found[1]);
	const m = Number(found[2] ?? 0);
	if (found[3]) {
		if (h < 1 || h > 12) return undefined;
		h = (h % 12) + (found[3] === "pm" ? 12 : 0);
	}
	return h < 24 && m < 60 ? [h, m] : undefined;
}

/** A day so many days after another, at a time of day. */
function on(day: number, ahead: number, [h, m]: Clock): number {
	const date = new Date(day);
	date.setDate(date.getDate() + ahead);
	return date.setHours(h, m, 0, 0);
}

/** When "in 2h", "6pm", "tomorrow", "friday 10:00" or "2026-12-24 09:00" is. */
export function moment(text: string, now: number): number | undefined {
	const words = plain(text);
	const length = span(words.replace(/^in /, ""));
	if (length !== undefined) return now + length;
	const alone = hour(words);
	if (alone) return on(now, on(now, 0, alone) > now ? 0 : 1, alone);
	const [first, ...rest] = words.split(" ");
	const at = rest.length ? hour(rest.join(" ")) : MORNING;
	if (at && (first === "today" || first === "tomorrow")) return on(now, first === "today" ? 0 : 1, at);
	if (at && DAYS.includes(first)) {
		const ahead = (DAYS.indexOf(first) - new Date(now).getDay() + 7) % 7;
		return on(now, on(now, ahead, at) > now ? ahead : ahead + 7, at);
	}
	const date = /^(\d{4}-\d{2}-\d{2})(?:[t ](\d{1,2}:\d{2}(?::\d{2})?)(z|[+-]\d{2}:?\d{2})?)?$/.exec(words);
	if (!date) return undefined;
	const found = Date.parse(`${date[1]}T${(date[2] ?? "09:00").padStart(5, "0")}${(date[3] ?? "").toUpperCase()}`);
	return Number.isNaN(found) ? undefined : found;
}

/** What "every 2h", "every day 9:00", "every morning" or "every weekday 6pm" repeats at. */
export function rhythm(text: string): Rhythm | undefined {
	const rest = /^every (.+)$/.exec(plain(text))?.[1];
	if (!rest) return undefined;
	const [first, ...time] = rest.split(" ");
	const day = first.replace(/s$/, "");
	const days =
		day === "weekday"
			? [1, 2, 3, 4, 5]
			: day === "morning" || (day === "day" && time.length)
				? [0, 1, 2, 3, 4, 5, 6]
				: DAYS.includes(day)
					? [DAYS.indexOf(day)]
					: [];
	if (days.length) {
		const at = time.length ? hour(time.join(" ")) : MORNING;
		return at && { days, at };
	}
	const length = span(/^\d/.test(rest) ? rest : `1 ${rest}`);
	return length ? { length } : undefined;
}

/** The next time of a rhythm. Days follow the calendar, also when the clocks change. */
export function following(beat: Rhythm, after: number): number {
	if ("length" in beat) return after + beat.length;
	for (let ahead = 0; ; ahead++) {
		const then = on(after, ahead, beat.at);
		if (then > after && beat.days.includes(new Date(then).getDay())) return then;
	}
}

/** A time as you would say it: "6:00 PM", "Friday 9:00 AM" or "Dec 24, 9:00 AM". */
export function spoken(at: number, now: number): string {
	const time = new Date(at).toLocaleTimeString("en-US", { hour: "numeric", minute: "2-digit" }).replace("\u202f", " ");
	const days = Math.round((on(at, 0, [0, 0]) - on(now, 0, [0, 0])) / UNITS.d);
	if (days === 0) return time;
	if (days === 1) return `tomorrow ${time}`;
	const day = new Date(at).toLocaleDateString("en-US", days > 1 && days < 7 ? { weekday: "long" } : { month: "short", day: "numeric" });
	return `${day}${days > 1 && days < 7 ? "" : ","} ${time}`;
}
