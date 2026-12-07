import { UiWindow, args } from "helder/app";
import { memo, render, signal } from "helder/view";
import styles from "./browser.module.css";
import { CrashOverlay } from "./components/CrashOverlay";
import { Footer } from "./components/Footer";
import { TabBar } from "./components/TabBar";
import { Toolbar } from "./components/Toolbar";
import { TabSession, type TabState } from "./engine/TabSession.hx";
import type { Tab, TabCrash } from "./types";

// Isolated site-process renderer mode: when spawned as a site worker, never open a window.
if (TabSession.runContentProcessIfAsked()) {
	// Child process runs its own GPU loop and exits cleanly when parent closes stdin.
} else {
	startBrowser();
}

function startBrowser() {
	let initialUrl = "https://example.com";
	let initialJs = true;
	let openDevtoolsOnStart = false;
	let hangMs = 8000;
	for (const a of args()) {
		if (a === "--no-js") initialJs = false;
		else if (a === "--no-sandbox") TabSession.setSandboxEnabled(false);
		else if (a === "--devtools") openDevtoolsOnStart = true;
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

	// Reactive browser state
	let nextTabId = 1;
	const tabs = signal<Tab[]>([]);
	const activeId = signal(0);
	const urlDraft = signal("");
	const urlFocused = signal(false);
	const maximized = signal(win.maximized);
	const spinFrame = signal(0);

	let canvasEl: HTMLCanvasElement | null = null;
	let urlInputEl: HTMLInputElement | null = null;
	let dragSpacerEl: HTMLElement | null = null;
	let winMaximizeEl: HTMLElement | null = null;
	let currentTab: Tab | null = null;

	const activeTab = memo<Tab | null>(() => {
		const id = activeId();
		for (const t of tabs()) if (t.id === id) return t;
		return tabs()[0] ?? null;
	});

	const activeState = memo<TabState | null>(() => {
		const t = activeTab();
		return t ? t.state() : null;
	});

	const activeCrash = memo<TabCrash | null>(() => {
		const t = activeTab();
		return t ? t.crash() : null;
	});

	function anyTabLoading(): boolean {
		for (const t of tabs()) if (t.state().loading) return true;
		return false;
	}

	let spinTimer: ReturnType<typeof setInterval> | null = null;
	function syncSpinner() {
		if (anyTabLoading()) {
			if (spinTimer == null) {
				spinTimer = setInterval(() => {
					if (!anyTabLoading()) {
						if (spinTimer != null) {
							clearInterval(spinTimer);
							spinTimer = null;
						}
						return;
					}
					spinFrame((spinFrame() + 1) & 7);
				}, 85);
			}
		} else if (spinTimer != null) {
			clearInterval(spinTimer);
			spinTimer = null;
		}
	}

	function viewportBounds(): { width: number; height: number; scale: number } {
		const s = ui.scale > 0 ? ui.scale : 1;
		if (canvasEl) {
			const r = canvasEl.getBoundingClientRect();
			if (r.width >= 64 && r.height >= 64) return { width: r.width, height: r.height, scale: s };
		}
		return {
			width: Math.max(64, Math.floor(win.width / s)),
			height: Math.max(64, Math.floor(win.height / s) - 104),
			scale: s
		};
	}

	function syncViewport(tab: Tab | null) {
		if (!tab || !canvasEl) return;
		const r = canvasEl.getBoundingClientRect();
		if (r.width >= 64 && r.height >= 64) tab.view.syncSize(r.width, r.height, ui.scale);
	}

	function activateTab(next: Tab) {
		const switched = currentTab != null && currentTab.id !== next.id;
		if (switched && currentTab) {
			currentTab.view.setVisible(false);
			currentTab.view.attach(null);
		}
		currentTab = next;
		activeId(next.id);
		next.view.setVisible(true);
		if (canvasEl) {
			next.view.attach(canvasEl);
			syncViewport(next);
		}
		const st = next.state();
		if (switched || !urlFocused()) {
			urlFocused(false);
			urlDraft(st.url === "about:blank" ? "" : st.url);
		}
		win.title = st.title || "Helder Browser";
	}

	function openTab(url?: string, js = initialJs) {
		const vp = viewportBounds();
		const view = new TabSession({ jsEnabled: js, hangMs, width: vp.width, height: vp.height, scale: vp.scale });
		const st = signal<TabState>(view.state());
		const cr = signal<TabCrash | null>(null);
		const tab: Tab = { id: nextTabId++, view, state: st, crash: cr };

		view.onUpdate = next => {
			st(next);
			cr(view.crash());
			syncSpinner();
			if (openDevtoolsOnStart && next.devtoolsPort > 0) {
				openDevtoolsOnStart = false;
				view.openDevtools();
			}
			if (currentTab?.id === tab.id) {
				if (!urlFocused()) urlDraft(next.url === "about:blank" ? "" : next.url);
				win.title = next.title || "Helder Browser";
			}
		};
		view.onCrash = info => {
			cr(info);
			syncSpinner();
		};
		view.onNewTab = linkUrl => {
			openTab(linkUrl, initialJs);
		};

		tabs([...tabs(), tab]);
		activateTab(tab);
		if (url) view.navigate(url);
		syncSpinner();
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
			if (spinTimer != null) {
				clearInterval(spinTimer);
				spinTimer = null;
			}
			TabSession.shutdownAll();
			ui.close();
			return;
		}
		tabs(nextList);
		if (currentTab?.id === id) {
			currentTab = null;
			const pick = nextList[Math.min(idx, nextList.length - 1)];
			activateTab(pick);
		}
		syncSpinner();
	}

	function shutdownAll() {
		if (spinTimer != null) {
			clearInterval(spinTimer);
			spinTimer = null;
		}
		for (const t of tabs()) t.view.destroy();
		TabSession.shutdownAll();
		ui.close();
	}

	ui.onClose = shutdownAll;

	// Window hit-testing for inset titlebar drag region and Windows 11 Snap Layouts maximize button.
	win.titlebarAt = (px, py) => {
		const s = ui.scale;
		const x = px / s;
		const y = py / s;
		if (y > 38) return "content";
		if (winMaximizeEl) {
			const r = winMaximizeEl.getBoundingClientRect();
			if (x >= r.left && x <= r.right && y >= r.top && y <= r.bottom) return "maximize";
		}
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
		} else if ((key === "=" || key === "+" || e.code === "Equal") && cur) {
			e.preventDefault();
			cur.view.setZoom(Math.round((cur.view.getZoom() + 0.1) * 100) / 100);
		} else if ((key === "-" || key === "_" || e.code === "Minus") && cur) {
			e.preventDefault();
			cur.view.setZoom(Math.round((cur.view.getZoom() - 0.1) * 100) / 100);
		} else if ((key === "0" || e.code === "Digit0") && cur) {
			e.preventDefault();
			cur.view.setZoom(1.0);
		} else if (key === "i" && (hasMacControls ? e.altKey : e.shiftKey) && cur) {
			e.preventDefault();
			cur.view.openDevtools();
		}
	});

	function BrowserChrome() {
		return (
			<div class={styles.shell}>
				<TabBar
					hasMacControls={hasMacControls}
					tabs={tabs}
					activeId={activeId}
					maximized={maximized}
					spinFrame={spinFrame}
					onSelect={activateTab}
					onClose={closeTab}
					onNewTab={() => {
						openTab("about:blank");
						if (urlInputEl) urlInputEl.focus();
					}}
					onMinimize={() => win.minimize()}
					onToggleMaximize={() => {
						win.maximized = !win.maximized;
						maximized(win.maximized);
					}}
					onCloseWindow={shutdownAll}
				/>

				<Toolbar
					state={activeState}
					urlDraft={urlDraft}
					spinFrame={spinFrame}
					onBack={() => activeTab()?.view.back()}
					onForward={() => activeTab()?.view.forward()}
					onReloadOrStop={() => {
						const cur = activeTab();
						if (!cur) return;
						if (cur.state().loading) cur.view.stop();
						else cur.view.reload();
					}}
					onUrlFocus={() => urlFocused(true)}
					onUrlBlur={() => {
						urlFocused(false);
						const st = activeState();
						if (st) urlDraft(st.url === "about:blank" ? "" : st.url);
					}}
					onUrlInput={value => urlDraft(value)}
					onUrlSubmit={target => activeTab()?.view.navigate(target)}
					onUrlCancel={() => {
						const st = activeState();
						if (st) urlDraft(st.url === "about:blank" ? "" : st.url);
					}}
					onToggleSiteTrust={() => activeTab()?.view.toggleSiteTrust()}
				/>

				<div class={styles.viewport}>
					<canvas id="viewport-canvas" class={styles.viewportCanvas} tabindex="0" />
					<CrashOverlay
						crash={activeCrash}
						onRetry={() => activeTab()?.view.retry()}
						onRetryWithoutJs={() => activeTab()?.view.retryWithoutJs()}
						onDismiss={() => activeTab()?.view.dismissCrash()}
					/>
				</div>

				<Footer
					state={activeState}
					crash={activeCrash}
					spinFrame={spinFrame}
					onToggleJs={() => {
						const cur = activeTab();
						if (!cur) return;
						cur.view.setJsEnabled(!cur.state().jsEnabled);
					}}
					onOpenDevtools={() => activeTab()?.view.openDevtools()}
				/>
			</div>
		);
	}

	render(<BrowserChrome />, document.body);

	canvasEl = document.querySelector("#viewport-canvas") as HTMLCanvasElement | null;
	urlInputEl = document.querySelector("#url-input") as HTMLInputElement | null;
	dragSpacerEl = document.querySelector("#drag-space") as HTMLElement | null;
	winMaximizeEl = document.querySelector("#win-maximize") as HTMLElement | null;

	openTab(initialUrl, initialJs);
	TabSession.warmSpare();

	UiWindow.loop();
}
