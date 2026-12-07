import type { TabCrash, TabSession, TabState } from "./engine/TabSession.hx";
import type { signal } from "helder/view";

export type { TabCrash, TabSession, TabState };

export interface Tab {
	id: number;
	view: TabSession;
	state: ReturnType<typeof signal<TabState>>;
	crash: ReturnType<typeof signal<TabCrash | null>>;
}

export type SchemeKind = "https" | "file" | "other";

export function schemeOf(url: string): SchemeKind {
	if (url.startsWith("https://")) return "https";
	if (url.startsWith("file://")) return "file";
	return "other";
}

export function shortScript(s: string): string {
	const idx = s.lastIndexOf("/");
	const tail = idx >= 0 ? s.slice(idx + 1) : s;
	return tail.length > 42 ? tail.slice(0, 39) + "..." : tail;
}

export function formatCompactInfo(st: TabState | null, cr: TabCrash | null): string {
	if (cr) return cr.badge;
	if (!st || st.loading || st.url === "about:blank") return "";
	const parts: string[] = [];
	if (st.loadMs > 0) parts.push(`${st.loadMs}ms`);
	if (st.elements > 0) parts.push(`${st.elements} els`);
	if (st.heapMb > 0) parts.push(`${Math.round(st.heapMb)} MB`);
	if (st.scriptErrors > 0) parts.push(`${st.scriptErrors} err`);
	if (st.zoom && Math.round(st.zoom * 100) !== 100) parts.push(`${Math.round(st.zoom * 100)}%`);
	return parts.join(" · ");
}

export function formatStatus(st: TabState | null, cr: TabCrash | null): string {
	if (cr) return `${cr.badge} · ${cr.url}`;
	if (!st) return "Ready";
	if (st.loading) {
		const extra = st.activeScript ? ` · ${shortScript(st.activeScript)}` : "";
		return `${st.stage}${extra}`;
	}
	if (st.url === "about:blank") return "Ready";
	const parts = [`${st.loadMs}ms`, `${st.resources} res`];
	if (st.jsEnabled) {
		parts.push(st.scriptErrors > 0 ? `${st.scripts} js (${st.scriptErrors} err)` : `${st.scripts} js`);
	}
	if (st.elements > 0) parts.push(`${st.elements} els`);
	if (st.heapMb > 0) parts.push(`${st.heapMb} MB`);
	if (st.zoom && Math.round(st.zoom * 100) !== 100) parts.push(`${Math.round(st.zoom * 100)}%`);
	return parts.join(" · ");
}
