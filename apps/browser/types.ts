import type { TabCrash, TabSession, TabState } from "./engine/TabSession.hx";
import { BuildInfo } from "./engine/BuildInfo.hx";
import type { signal } from "helder/view";

export type { TabCrash, TabSession, TabState };

export interface Tab {
	id: number;
	view: TabSession;
	state: ReturnType<typeof signal<TabState>>;
	crash: ReturnType<typeof signal<TabCrash | null>>;
}

export type BrowserView = "page" | "bookmarks" | "settings";
export type SettingsSection = "general" | "privacy" | "appearance" | "shortcuts";
export type ThemePref = "system" | "light" | "dark";
export type StartupPref = "bookmarks" | "last";

export interface Bookmark {
	group: string;
	url: string;
	host: string;
	title: string;
}

export const SEARCH_ENGINES: Array<{ name: string; template: string }> = [
	{ name: "DuckDuckGo", template: "https://duckduckgo.com/?q=" },
	{ name: "Kagi", template: "https://kagi.com/search?q=" },
	{ name: "Google", template: "https://www.google.com/search?q=" }
];

export const DEFAULT_BOOKMARKS: Bookmark[] = [
	{ group: "Work", url: "https://github.com", host: "github.com", title: "GitHub" },
	{ group: "Work", url: "https://codeurs.be", host: "codeurs.be", title: "Codeurs" },
	{ group: "Work", url: "https://linear.app", host: "linear.app", title: "Linear" },
	{ group: "Work", url: "https://stripe.com", host: "stripe.com", title: "Stripe" },
	{ group: "Work", url: "https://wpt.fyi", host: "wpt.fyi", title: "web-platform-tests" },
	{ group: "Reference", url: "https://developer.mozilla.org", host: "developer.mozilla.org", title: "MDN Web Docs" },
	{ group: "Reference", url: "https://sqlite.org", host: "sqlite.org", title: "SQLite" },
	{ group: "Reference", url: "https://rsms.me/inter", host: "rsms.me", title: "Inter" },
	{ group: "Reference", url: "https://en.wikipedia.org", host: "en.wikipedia.org", title: "Wikipedia" },
	{ group: "Reference", url: "https://news.ycombinator.com", host: "news.ycombinator.com", title: "Hacker News" }
];

const SITE_COLORS: Record<string, string | undefined> = {
	"linear.app": "#5e6ad2",
	"github.com": "#24292f",
	"figma.com": "#e4572e",
	"codeurs.be": "#0f6e5a",
	"stripe.com": "#635bff",
	"wpt.fyi": "#2e7d4f",
	"developer.mozilla.org": "#15141a",
	"en.wikipedia.org": "#6b6f76",
	"sqlite.org": "#0f80cc",
	"news.ycombinator.com": "#f26522",
	"rsms.me": "#1b1c1f",
	"youtube.com": "#e62117",
	"playbit.app": "#3a3d44"
};

const PALETTE = ["#5e6ad2", "#0f6e5a", "#635bff", "#2e7d4f", "#0f80cc", "#c75d2c", "#6b6f76", "#3a3d44"];

export function hostOf(url: string): string {
	if (!url || url === "about:blank") return "";
	if (url.startsWith("file://")) return "local";
	const m = url.match(/^[a-zA-Z][a-zA-Z0-9+.-]*:\/\/([^/?#]+)/);
	if (!m) return url;
	return m[1].replace(/^www\./i, "").toLowerCase();
}

export function pathOf(url: string): string {
	if (!url || url === "about:blank") return "";
	if (url.startsWith("file://")) return url.slice(7);
	const m = url.match(/^[a-zA-Z][a-zA-Z0-9+.-]*:\/\/[^/?#]+(.*)$/);
	if (!m) return "";
	const rest = m[1];
	return rest === "/" ? "" : rest;
}

export function favColor(host: string): string {
	if (!host) return "#74777f";
	const direct = SITE_COLORS[host];
	if (direct) return direct;
	let h = 0;
	for (let i = 0; i < host.length; i++) h = (h * 31 + host.charCodeAt(i)) | 0;
	return PALETTE[Math.abs(h) % PALETTE.length];
}

export function favLetter(host: string, title?: string): string {
	const src = (host && host !== "local" ? host : title || "?").replace(/^www\./i, "");
	return (src[0] || "?").toUpperCase();
}

export function formatBytes(bytes: number): string {
	if (bytes <= 0) return "No data";
	if (bytes >= 1024 * 1024) return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
	return `${Math.max(1, Math.round(bytes / 1024))} KB`;
}

export function isBlankUrl(url: string): boolean {
	return !url || url === "about:blank";
}

export function isLikelyAddress(input: string): boolean {
	const v = input.trim();
	if (!v) return false;
	if (/^(https?|file|about|data):/i.test(v)) return true;
	if (v.startsWith("/") || v.startsWith("./") || v.startsWith("../")) return true;
	if (/^localhost(:\d+)?(\/|$)/i.test(v)) return true;
	if (/^\d{1,3}(\.\d{1,3}){3}(:\d+)?(\/|$)/.test(v)) return true;
	if (/^\S+\.\S+$/.test(v) && !v.includes(" ")) return true;
	return false;
}

export interface IssueInfo {
	url: string;
	stage?: string;
	reason?: string;
	script?: string;
}

export function buildIssueUrl(kind: "site" | "crash", info: IssueInfo): string {
	const host = hostOf(info.url) || info.url || "page";
	const title = kind === "crash" ? `Crash on ${host}` : `Broken site: ${host}`;
	const lines: string[] = [
		`URL: ${info.url || "(none)"}`,
		`Build: ${BuildInfo.version()} (${BuildInfo.sha()})`,
		`Platform: ${BuildInfo.platform()}`
	];
	if (kind === "crash") {
		if (info.stage) lines.push(`Stage: ${info.stage}`);
		if (info.reason) lines.push(`Reason: ${info.reason}`);
		if (info.script) lines.push(`Script: ${info.script}`);
	}
	lines.push("", "What happened:", "");
	return `https://github.com/helder/helder/issues/new?title=${encodeURIComponent(title)}&body=${encodeURIComponent(lines.join("\n"))}`;
}
