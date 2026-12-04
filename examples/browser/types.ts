import type { WebView, WebViewCrash, WebViewState } from "helder/app";
import type { signal } from "helder/view";

export interface Tab {
	id: number;
	view: WebView;
	state: ReturnType<typeof signal<WebViewState>>;
	crash: ReturnType<typeof signal<WebViewCrash | null>>;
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

export function formatStatus(st: WebViewState | null, cr: WebViewCrash | null): string {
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
	return parts.join(" · ");
}
