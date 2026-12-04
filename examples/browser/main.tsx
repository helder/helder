import { UiWindow, WebView, args, type WebViewCrash, type WebViewState } from "helder/app";
import { For, Show, memo, render, signal } from "helder/view";
import { CHROME_CSS } from "./styles";

// Isolated content renderer mode: when spawned as a tab worker, never open a window.
if (WebView.runContentProcessIfAsked()) {
	// Child process runs its own loop and exits cleanly when parent closes stdin.
} else {
	startBrowser();
}

interface Tab {
	id: number;
	view: WebView;
	state: ReturnType<typeof signal<WebViewState>>;
	crash: ReturnType<typeof signal<WebViewCrash | null>>;
}

function startBrowser() {
	let initialUrl = "https://example.com";
	let initialJs = true;
	let hangMs = 8000;
	for (const a of args()) {
		if (a === "--no-js") initialJs = false;
		else if (a.startsWith("--hang-ms=")) {
			const n = parseInt(a.slice(10), 10);
			if (n >= 500) hangMs = n;
		} else if (!a.startsWith("--") && initialUrl === "https://example.com") initialUrl = a;
	}

	const ui = UiWindow.open(null, {
		title: "Helder Browser",
		width: 1240,
		height: 840,
		titlebar: "inset"
	});
	const win = ui.window;
	const hasMacControls = win.systemControls() != null;

	// Position macOS native traffic lights cleanly inside the 38px tab strip.
	let placedScale = 0;
	let placedWidth = 0;
	function placeNativeControls() {
		if (!hasMacControls) return;
		const s = ui.scale;
		if (s === placedScale && win.width === placedWidth) return;
		placedScale = s;
		placedWidth = win.width;
		win.placeControls(Math.round(14 * s), Math.round(11 * s));
	}
	placeNativeControls();

	// Tab state
	let nextTabId = 1;
	const tabs = signal<Tab[]>([]);
	const activeId = signal(0);
	const urlDraft = signal("");
	const urlFocused = signal(false);
	const maximized = signal(win.maximized);

	let canvasEl: HTMLCanvasElement | null = null;
	let urlInputEl: HTMLInputElement | null = null;
	let dragSpacerEl: HTMLElement | null = null;

	const activeTab = memo<Tab | null>(() => {
		const id = activeId();
		for (const t of tabs()) if (t.id === id) return t;
		return tabs()[0] ?? null;
	});

	const activeState = memo<WebViewState | null>(() => {
		const t = activeTab();
		return t ? t.state() : null;
	});

	const activeCrash = memo<WebViewCrash | null>(() => {
		const t = activeTab();
		return t ? t.crash() : null;
	});

	function syncViewport(tab: Tab | null) {
		if (!tab || !canvasEl) return;
		const r = canvasEl.getBoundingClientRect();
		if (r.width >= 64 && r.height >= 64) tab.view.syncSize(r.width, r.height, ui.scale);
	}

	function activateTab(id: number) {
		const prev = activeTab();
		if (prev && prev.id !== id) prev.view.attach(null);
		activeId(id);
		const next = activeTab();
		if (!next) return;
		if (canvasEl) {
			next.view.attach(canvasEl);
			syncViewport(next);
		}
		const st = next.state();
		if (!urlFocused()) urlDraft(st.url === "about:blank" ? "" : st.url);
		win.title = st.title || "Helder Browser";
	}

	function openTab(url?: string, js = initialJs) {
		const view = new WebView({ jsEnabled: js, hangMs });
		const st = signal<WebViewState>(view.state());
		const cr = signal<WebViewCrash | null>(null);
		const tab: Tab = { id: nextTabId++, view, state: st, crash: cr };

		view.onUpdate = next => {
			st(next);
			cr(view.crash());
			if (activeId() === tab.id) {
				if (!urlFocused()) urlDraft(next.url === "about:blank" ? "" : next.url);
				win.title = next.title || "Helder Browser";
			}
		};
		view.onCrash = info => {
			cr(info);
		};

		tabs([...tabs(), tab]);
		activateTab(tab.id);
		if (url) view.navigate(url);
		return tab;
	}

	function closeTab(id: number) {
		const list = tabs();
		const idx = list.findIndex(t => t.id === id);
		if (idx < 0) return;
		const target = list[idx];
		target.view.destroy();
		const nextList = list.filter(t => t.id !== id);
		if (nextList.length === 0) {
			ui.close();
			return;
		}
		tabs(nextList);
		if (activeId() === id) {
			const pick = nextList[Math.min(idx, nextList.length - 1)];
			activateTab(pick.id);
		}
	}

	function shutdownAll() {
		for (const t of tabs()) t.view.destroy();
		ui.close();
	}

	ui.onClose = shutdownAll;

	// Window hit-testing for inset titlebar drag region.
	win.titlebarAt = (px, py) => {
		const s = ui.scale;
		const x = px / s;
		const y = py / s;
		if (y > 38) return "content";
		if (dragSpacerEl) {
			const r = dragSpacerEl.getBoundingClientRect();
			if (x >= r.left && x <= r.right && y >= r.top && y <= r.bottom) return "drag";
		}
		return "content";
	};

	// Keep macOS traffic lights and active WebView viewport synced with window resizes.
	ui.onFrame = () => {
		placeNativeControls();
		if (win.maximized !== maximized()) maximized(win.maximized);
		syncViewport(activeTab());
	};

	// Browser keyboard shortcuts (Cmd on macOS, Ctrl on Linux/Windows)
	document.addEventListener("keydown", e => {
		const mod = hasMacControls ? e.metaKey : e.ctrlKey;
		if (!mod) return;
		const key = e.key.toLowerCase();
		const cur = activeTab();
		if (key === "l") {
			e.preventDefault();
			if (urlInputEl) {
				urlInputEl.focus();
				urlInputEl.select();
			}
		} else if (key === "r" && cur) {
			e.preventDefault();
			cur.view.reload();
		} else if (key === "t") {
			e.preventDefault();
			openTab("about:blank");
			if (urlInputEl) urlInputEl.focus();
		} else if (key === "w" && cur) {
			e.preventDefault();
			closeTab(cur.id);
		} else if (key === "[" && cur) {
			e.preventDefault();
			cur.view.back();
		} else if (key === "]" && cur) {
			e.preventDefault();
			cur.view.forward();
		} else if (key === "." && cur) {
			e.preventDefault();
			cur.view.stop();
		}
	});

	// Host element + Shadow DOM encapsulation for all browser chrome
	document.documentElement.style.cssText = "height:100%;margin:0;padding:0;overflow:hidden";
	document.body.style.cssText = "height:100%;margin:0;padding:0;overflow:hidden";
	const host = document.createElement("div");
	host.style.cssText = "width:100%;height:100%;display:block";
	document.body.appendChild(host);
	const shadow = host.attachShadow({ mode: "open" });

	function formatStatus(st: WebViewState | null, cr: WebViewCrash | null): string {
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

	function shortScript(s: string): string {
		const idx = s.lastIndexOf("/");
		const tail = idx >= 0 ? s.slice(idx + 1) : s;
		return tail.length > 42 ? tail.slice(0, 39) + "..." : tail;
	}

	function schemeKind(url: string): string {
		if (url.startsWith("https://")) return "scheme-dot secure";
		if (url.startsWith("file://")) return "scheme-dot local";
		return "scheme-dot";
	}

	function tabDotClass(st: WebViewState, cr: WebViewCrash | null): string {
		if (cr) return "tab-dot crashed";
		if (st.loading) return "tab-dot loading";
		if (st.url !== "about:blank") return "tab-dot ready";
		return "tab-dot";
	}

	function statusDotClass(st: WebViewState | null, cr: WebViewCrash | null): string {
		if (cr) return cr.kind === "hang" ? "status-dot warn" : "status-dot err";
		if (st?.loading) return "status-dot loading";
		if (st && st.scriptErrors > 0) return "status-dot warn";
		return "status-dot";
	}

	function progressWidth(st: WebViewState | null): string {
		if (!st || !st.loading) return "width:0%;opacity:0";
		const pct = Math.max(8, Math.min(96, Math.round(st.progress * 100)));
		return `width:${pct}%;opacity:1`;
	}

	function BrowserChrome() {
		return (
			<div class="shell">
				<style>{CHROME_CSS}</style>

				{/* Inset titlebar & tab strip */}
				<div class="strip">
					<Show when={hasMacControls}>
						<div class="mac-spacer" />
					</Show>

					<div class="tabs">
						<For each={tabs}>
							{tab => (
								<div
									class={activeId() === tab().id ? "tab active" : "tab"}
									onClick={() => activateTab(tab().id)}
									title={tab().state().url}
								>
									<span class={tabDotClass(tab().state(), tab().crash())} />
									<span class="tab-title">{tab().state().title || "New Tab"}</span>
									<button
										class="tab-close"
										title="Close tab"
										onClick={e => {
											e.stopPropagation();
											closeTab(tab().id);
										}}
									>
										×
									</button>
								</div>
							)}
						</For>
						<button
							class="new-tab"
							title="New tab"
							onClick={() => {
								openTab("about:blank");
								if (urlInputEl) urlInputEl.focus();
							}}
						>
							+
						</button>
					</div>

					<div class="drag-space" id="drag-space" />

					<Show when={!hasMacControls}>
						<div class="win-controls">
							<button class="win-btn" title="Minimize" onClick={() => win.minimize()}>
								−
							</button>
							<button
								class="win-btn"
								title={maximized() ? "Restore" : "Maximize"}
								onClick={() => {
									win.maximized = !win.maximized;
									maximized(win.maximized);
								}}
							>
								{maximized() ? "❐" : "□"}
							</button>
							<button class="win-btn close" title="Close" onClick={shutdownAll}>
								×
							</button>
						</div>
					</Show>
				</div>

				{/* Navigation toolbar */}
				<div class="toolbar">
					<div class="nav-group">
						<button
							class={activeState()?.canBack ? "icon-btn" : "icon-btn disabled"}
							title="Back"
							onClick={() => activeTab()?.view.back()}
						>
							<svg width="14" height="14" viewBox="0 0 16 16" fill="none">
								<path d="M10.5 3.25L5.75 8L10.5 12.75" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round" />
							</svg>
						</button>
						<button
							class={activeState()?.canForward ? "icon-btn" : "icon-btn disabled"}
							title="Forward"
							onClick={() => activeTab()?.view.forward()}
						>
							<svg width="14" height="14" viewBox="0 0 16 16" fill="none">
								<path d="M5.5 3.25L10.25 8L5.5 12.75" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round" />
							</svg>
						</button>
						<button
							class="icon-btn"
							title={activeState()?.loading ? "Stop" : "Reload"}
							onClick={() => {
								const cur = activeTab();
								if (!cur) return;
								if (cur.state().loading) cur.view.stop();
								else cur.view.reload();
							}}
						>
							<Show
								when={activeState()?.loading === true}
								fallback={
									<svg width="14" height="14" viewBox="0 0 16 16" fill="none">
										<path d="M13 8a5 5 0 1 1-1.35-3.42M13 3.25v2.6h-2.6" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" />
									</svg>
								}
							>
								<svg width="14" height="14" viewBox="0 0 16 16" fill="none">
									<path d="M4.5 4.5l7 7M11.5 4.5l-7 7" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" />
								</svg>
							</Show>
						</button>
					</div>

					<div class="omnibox">
						<span class={schemeKind(activeState()?.url ?? "")} />
						<input
							id="url-input"
							class="url-input"
							type="text"
							placeholder="Enter address or local file path"
							value={urlDraft()}
							onFocus={() => urlFocused(true)}
							onBlur={() => {
								urlFocused(false);
								const st = activeState();
								if (st) urlDraft(st.url === "about:blank" ? "" : st.url);
							}}
							onInput={e => urlDraft(e.currentTarget.value)}
							onKeyDown={e => {
								if (e.key === "Enter") {
									const target = e.currentTarget.value.trim();
									if (target) {
										activeTab()?.view.navigate(target);
										e.currentTarget.blur();
									}
								} else if (e.key === "Escape") {
									const st = activeState();
									if (st) urlDraft(st.url === "about:blank" ? "" : st.url);
									e.currentTarget.blur();
								}
							}}
						/>
					</div>
				</div>

				{/* Content viewport + in-window crash/hang overlay */}
				<div class="viewport">
					<canvas id="viewport-canvas" class="viewport-canvas" tabindex="0" />

					<Show when={activeCrash() != null}>
						<div class="overlay">
							<div class="crash-card">
								<div class="crash-head">
									<span class={activeCrash()?.kind === "hang" ? "crash-badge hang" : "crash-badge"}>
										{activeCrash()?.badge ?? ""}
									</span>
								</div>
								<h3 class="crash-title">{activeCrash()?.title ?? ""}</h3>
								<p class="crash-reason">{activeCrash()?.reason ?? ""}</p>
								<div class="crash-meta">
									<div class="crash-line">
										<span class="crash-label">url    </span>
										{activeCrash()?.url ?? ""}
									</div>
									<Show when={(activeCrash()?.script ?? "") !== ""}>
										<div class="crash-line">
											<span class="crash-label">script </span>
											{activeCrash()?.script ?? ""}
										</div>
									</Show>
									<div class="crash-line" title={activeCrash()?.reportPath ?? ""}>
										<span class="crash-label">report </span>
										{activeCrash()?.reportPath ?? ""}
									</div>
								</div>
								<div class="crash-actions">
									<button class="btn primary" onClick={() => activeTab()?.view.retry()}>
										Reload
									</button>
									<button class="btn" onClick={() => activeTab()?.view.retryWithoutJs()}>
										Open without JS
									</button>
									<button class="btn ghost" onClick={() => activeTab()?.view.dismissCrash()}>
										Dismiss
									</button>
								</div>
							</div>
						</div>
					</Show>
				</div>

				{/* Minimal graphic footer: progress hairline, status, JS toggle, DevTools */}
				<div class="footer">
					<div class="progress-track">
						<div class="progress-fill" style={progressWidth(activeState())} />
					</div>

					<div class="footer-left">
						<span class={statusDotClass(activeState(), activeCrash())} />
						<span class="status-text">{formatStatus(activeState(), activeCrash())}</span>
					</div>

					<div class="footer-right">
						<button
							class={activeState()?.jsEnabled !== false ? "pill-btn on" : "pill-btn off"}
							title="Toggle JavaScript execution for this tab"
							onClick={() => {
								const cur = activeTab();
								if (!cur) return;
								cur.view.setJsEnabled(!cur.state().jsEnabled);
							}}
						>
							<span class="pill-dot" />
							JS
						</button>

						<button
							class={(activeState()?.devtoolsPort ?? 0) > 0 ? "pill-btn" : "pill-btn disabled"}
							title={
								(activeState()?.devtoolsPort ?? 0) > 0
									? `Open DevTools (127.0.0.1:${activeState()?.devtoolsPort})`
									: "Waiting for DevTools endpoint..."
							}
							onClick={() => activeTab()?.view.openDevtools()}
						>
							<svg width="11" height="11" viewBox="0 0 16 16" fill="none">
								<path d="M5.5 4.25L2 8l3.5 3.75M10.5 4.25L14 8l-3.5 3.75M9 3L7 13" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" />
							</svg>
							DevTools
						</button>
					</div>
				</div>
			</div>
		);
	}

	render(<BrowserChrome />, shadow);

	canvasEl = shadow.querySelector("#viewport-canvas") as HTMLCanvasElement | null;
	urlInputEl = shadow.querySelector("#url-input") as HTMLInputElement | null;
	dragSpacerEl = shadow.querySelector("#drag-space") as HTMLElement | null;

	openTab(initialUrl, initialJs);

	UiWindow.loop();
}
