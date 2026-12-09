import { UiWindow, args } from "helder/app";
import { For, Show, flush, memo, render, signal } from "helder/view";
import styles from "./browser.module.css";
import { CommandBar, type CommandItem } from "./components/CommandBar";
import { CrashOverlay } from "./components/CrashOverlay";
import { Desk } from "./components/Desk";
import { FindBar } from "./components/FindBar";
import { CloseIcon } from "./components/Icons";
import { Settings } from "./components/Settings";
import { SitePopover } from "./components/SitePopover";
import { TabBar } from "./components/TabBar";
import { Toolbar } from "./components/Toolbar";
import { AppMenu } from "./engine/AppMenu.hx";
import { BrowserStore } from "./engine/BrowserStore.hx";
import { BuildInfo } from "./engine/BuildInfo.hx";
import { ContextMenu } from "./engine/ContextMenu.hx";
import type { MenuTarget } from "./engine/MenuTarget.hx";
import { DownloadManager, type DownloadItem } from "./engine/DownloadManager.hx";
import { FaviconStore } from "./engine/FaviconStore.hx";
import { LocalBuilds, type LocalBuild } from "./engine/LocalBuilds.hx";
import { SiteKey } from "./engine/SiteKey.hx";
import { TabSession, type TabState } from "./engine/TabSession.hx";
import { UpdateChecker, type UpdateState } from "./engine/UpdateChecker.hx";
import {
	SEARCH_ENGINES,
	buildIssueUrl,
	agentPrompt,
	formatBytes,
	hostOf,
	isBlankUrl,
	isLikelyAddress,
	type Bookmark,
	type BrowserView,
	type PageContext,
	type SettingsSection,
	type StartupPref,
	type Tab,
	type TabCrash,
	type ThemePref
} from "./types";

function loadBookmarks(): Bookmark[] {
	const raw = BrowserStore.getItem("bookmarks");
	if (raw) {
		try {
			const parsed = JSON.parse(raw);
			if (Array.isArray(parsed)) return parsed as Bookmark[];
		} catch {}
	}
	return [];
}

function saveBookmarks(list: Bookmark[]) {
	try {
		BrowserStore.setItem("bookmarks", JSON.stringify(list));
	} catch {}
}

function loadTheme(): ThemePref {
	const v = BrowserStore.getItem("theme");
	if (v === "light" || v === "dark" || v === "system") return v;
	return "system";
}

function loadStartup(): StartupPref {
	return BrowserStore.getItem("startup") === "last" ? "last" : "bookmarks";
}

function loadIntPref(key: string, fallback: number): number {
	const v = BrowserStore.getItem(key);
	if (!v) return fallback;
	const n = parseInt(v, 10);
	return Number.isFinite(n) ? n : fallback;
}

function loadBoolPref(key: string, fallback: boolean): boolean {
	const v = BrowserStore.getItem(key);
	if (v === "1" || v === "true") return true;
	if (v === "0" || v === "false") return false;
	return fallback;
}

interface SavedSession {
	urls: string[];
	active: number;
}

function loadSessionTabs(): SavedSession | null {
	const raw = BrowserStore.getItem("session");
	if (!raw) return null;
	try {
		const parsed = JSON.parse(raw) as { urls?: unknown; active?: unknown };
		if (!parsed || !Array.isArray(parsed.urls)) return null;
		const urls: string[] = [];
		for (const u of parsed.urls) {
			if (typeof u === "string" && !isBlankUrl(u)) urls.push(u);
		}
		if (urls.length === 0) return null;
		const rawActive =
			typeof parsed.active === "number" && Number.isFinite(parsed.active) ? Math.floor(parsed.active) : 0;
		const active = Math.max(0, Math.min(urls.length - 1, rawActive));
		return { urls, active };
	} catch {
		return null;
	}
}

function startBrowser() {
	let initialUrl = "";
	let initialJs = true;
	let openDevtoolsOnStart = false;
	let updating = false;
	let hangMs = 8000;
	for (const a of args()) {
		if (a === "--no-js") initialJs = false;
		else if (a === "--no-sandbox") TabSession.setSandboxEnabled(false);
		else if (a === "--devtools") openDevtoolsOnStart = true;
		else if (a === "--update") updating = true;
		else if (a.startsWith("--hang-ms=")) {
			const n = parseInt(a.slice(10), 10);
			if (n >= 500) hangMs = n;
		} else if (!a.startsWith("--") && initialUrl === "") {
			initialUrl = SiteKey.argument(a);
		}
	}

	const ui = UiWindow.open(null, {
		title: "Helder Browser",
		width: 1240,
		height: 840,
		titlebar: "inset",
		background: TabSession.windowBackground()
	});
	const win = ui.window;
	// (Windows 11: the system's material behind the tabs; none, the Desk's colour there)
	const glass = TabSession.useBackdrop();
	const hasMacControls = win.systemControls() != null;

	// Position macOS native traffic lights cleanly inside the 40px Row 1 tab strip.
	let placedScale = 0;
	let placedWidth = 0;
	function placeNativeControls() {
		if (!hasMacControls) return;
		const s = ui.scale;
		if (s === placedScale && win.width === placedWidth) return;
		placedScale = s;
		placedWidth = win.width;
		win.placeControls(Math.round(14 * s), Math.round(14 * s));
	}
	placeNativeControls();

	// Persisted & reactive browser preferences
	const bookmarks = signal<Bookmark[]>(loadBookmarks());
	const themePref = signal<ThemePref>(loadTheme());
	const systemDark = signal<boolean>(TabSession.systemDark());
	const startupPref = signal<StartupPref>(loadStartup());
	const engineIndex = signal<number>(Math.max(0, loadIntPref("engine", 0)) % SEARCH_ENGINES.length);
	const zoomPercent = signal<number>(Math.max(50, Math.min(200, loadIntPref("zoom", 100))));
	const showFullAddress = signal<boolean>(loadBoolPref("fullAddress", true));
	const clearOnClose = signal<boolean>(loadBoolPref("clearOnClose", true));
	TabSession.setClearOnClose(clearOnClose());
	// (Ask an agent: off, none of it exists, no menu item, no folder watched)
	const developerMode = signal<boolean>(loadBoolPref("developer", false));
	const localState = LocalBuilds.current();

	// Reactive browser chrome state
	let nextTabId = 1;
	const tabs = signal<Tab[]>([]);
	const activeId = signal(0);
	const view = signal<BrowserView>("page");
	const settingsSection = signal<SettingsSection>("privacy");
	const urlDraft = signal("");
	const urlFocused = signal(false);
	const popoverOpen = signal(false);
	const popoverAtEnd = signal(false);
	const tip = signal<{ text: string; style: string } | null>(null);
	const commandOpen = signal(false);
	const commandQuery = signal("");
	const commandSel = signal(0);
	const findOpen = signal(false);
	const findQuery = signal("");
	const downloadToast = signal<DownloadItem | null>(null);
	const updateState = signal<UpdateState>(UpdateChecker.state());
	const maximized = signal(win.maximized);
	const spinFrame = signal(0);
	const tabWidth = signal(168);
	const trustedRev = signal(0);
	const faviconRev = signal(0);
	const notice = signal<{ text: string; error: boolean } | null>(null);
	const pendingBuild = signal<LocalBuild | null>(null);
	const buildDialog = signal(false);
	const asking = signal<{ tab?: Tab; element?: MenuTarget } | null>(null);
	const askText = signal("");
	const askCopied = signal(false);
	const showChanges = signal(false);
	const localBar = signal(localState.running);
	// (just switched to a build asked from a page: the bar says to try it again there)
	const retrying = localState.running && localState.url !== "" && BrowserStore.getItem("restoreOnce") === "1";

	let holdTabWidth = false;
	let widenTimer: ReturnType<typeof setTimeout> | null = null;
	let restoringSession = false;
	let shuttingDown = false;
	let lastStripWidth = 0;
	let downloadHideTimer: ReturnType<typeof setTimeout> | null = null;
	let canvasEl: HTMLCanvasElement | null = null;
	let urlInputEl: HTMLInputElement | null = null;
	let stripEl: HTMLElement | null = null;
	let dragSpacerEl: HTMLElement | null = null;
	let winMaximizeEl: HTMLElement | null = null;
	let currentTab: Tab | null = null;
	const closedUrls: string[] = [];

	const isDark = memo<boolean>(() => (themePref() === "system" ? systemDark() : themePref() === "dark"));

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

	const shownView = memo<BrowserView>(() => {
		if (view() === "settings") return "settings";
		const st = activeState();
		if (view() === "bookmarks" || !st || isBlankUrl(st.url)) return "bookmarks";
		return "page";
	});

	const trustedSites = memo<Array<{ host: string; bytes: number }>>(() => {
		trustedRev();
		const list = TabSession.listTrustedSites();
		return list.map(host => ({ host, bytes: TabSession.siteDataSizeBytes(host) }));
	});

	const activeSiteBytes = memo<number>(() => {
		trustedRev();
		const ts = activeState()?.topSite ?? "";
		return ts ? TabSession.siteDataSizeBytes(ts) : 0;
	});

	const activeBookmarked = memo<boolean>(() => {
		const url = activeState()?.url ?? "";
		const h = hostOf(url);
		if (!h) return false;
		return bookmarks().some(m => m.host === h);
	});

	const downloadText = memo<string>(() => {
		const item = downloadToast();
		if (!item) return "";
		if (item.status === "downloading") return `Downloading ${item.filename}…`;
		if (item.status === "error") return `Download failed: ${item.filename}`;
		return item.bytes > 0
			? `Saved ${item.filename} (${formatBytes(item.bytes)}) to Downloads`
			: `Saved ${item.filename} to Downloads`;
	});

	function saveSessionTabs() {
		if (restoringSession) return;
		const urls: string[] = [];
		let activeIdx = 0;
		const curId = activeId();
		for (const t of tabs()) {
			const u = t.state().url;
			if (!isBlankUrl(u)) {
				if (t.id === curId) activeIdx = urls.length;
				urls.push(u);
			}
		}
		try {
			BrowserStore.setItem("session", JSON.stringify({ urls, active: activeIdx }));
		} catch {}
	}

	function dismissDownloadToast() {
		if (downloadHideTimer != null) {
			clearTimeout(downloadHideTimer);
			downloadHideTimer = null;
		}
		downloadToast(null);
	}

	DownloadManager.subscribe(item => {
		if (downloadHideTimer != null) {
			clearTimeout(downloadHideTimer);
			downloadHideTimer = null;
		}
		downloadToast(item);
		if (item.status === "done") {
			downloadHideTimer = setTimeout(() => {
				downloadHideTimer = null;
				downloadToast(null);
			}, 6000);
		}
	});

	UpdateChecker.subscribe(s => {
		updateState(s);
		flush();
		syncSpinner();
		if (updating) console.log(`update: ${s.status} ${s.error}`);
		if (updating && (s.status === "available" || s.status === "ready")) setTimeout(handleUpdateClick, 0);
	});
	// (the macOS app menu's Check for Updates…: the About section, where the result shows)
	AppMenu.installUpdateMenu(() => {
		openAbout();
		UpdateChecker.checkNow();
	});
	UpdateChecker.checkOnBoot();
	const updateTimer = setInterval(() => UpdateChecker.checkAgain(), 3600000);

	function openAbout() {
		settingsSection("about");
		setViewMode("settings");
	}

	// ---- Ask an agent (Developer mode): started from the chrome alone, never from a page ----

	let noticeTimer: ReturnType<typeof setTimeout> | null = null;
	function showNotice(text: string, error = false) {
		if (noticeTimer != null) clearTimeout(noticeTimer);
		notice({ text, error });
		noticeTimer = setTimeout(() => {
			noticeTimer = null;
			notice(null);
		}, 6000);
	}

	// (the tabs whose agent link is open, each until a local build arrives or the tab closes: an agent's look
	// at the page can outlast any fixed time)
	const fixRelays = new Set<Tab>();
	function closeFixRelay(tab: Tab) {
		fixRelays.delete(tab);
		tab.view.closeFixRelay();
	}

	// (from a tab: its page's context, with what was right-clicked in it; asked first what should change, nothing
	// made or opened until the prompt is copied)
	function askAgent(tab?: Tab, element?: MenuTarget | null) {
		if (!developerMode()) return;
		asking({ tab, element: element ?? undefined });
		askText("");
		askCopied(false);
		setTimeout(() => (document.querySelector("#ask-text") as HTMLTextAreaElement | null)?.focus(), 0);
	}

	function askContext(tab?: Tab, element?: MenuTarget, devtools = ""): PageContext | undefined {
		if (!tab) return undefined;
		const st = tab.state();
		const c = tab.crash();
		return {
			url: c?.url || st.url,
			crash: c ? `${c.title}: ${c.reason}` : undefined,
			errors: tab.view.recentErrors(),
			devtools,
			element
		};
	}

	// (the prompt as it will be, but for the request typed above it; what is made at the copy shown as such)
	function askPreview(): string {
		const ask = asking();
		if (!ask) return "";
		const live = ask.tab != null && ask.tab.state().pid > 0 && ask.tab.crash() == null;
		const lines = agentPrompt("(a new folder, made as you copy)", localState, askContext(ask.tab, ask.element, live ? "(opened as you copy)" : "")).split("\n");
		return lines.slice(0, -1).join("\n");
	}

	function copyAsk() {
		const ask = asking();
		if (!ask || askText().trim() === "") return;
		const tab = ask.tab;
		let folder = "";
		try {
			folder = LocalBuilds.begin(tab ? tab.crash()?.url || tab.state().url : "");
		} catch (e) {
			showNotice(`Could not make a build folder: ${e}`, true);
			return;
		}
		let devtools = "";
		if (tab) {
			closeFixRelay(tab);
			devtools = tab.state().pid > 0 && tab.crash() == null ? tab.view.openFixRelay() : "";
			if (devtools) fixRelays.add(tab);
		}
		if (LocalBuilds.copy(agentPrompt(folder, localState, askContext(tab, ask.element, devtools), askText()))) askCopied(true);
		else showNotice("Could not copy the prompt", true);
	}

	let buildTimer: ReturnType<typeof setInterval> | null = null;
	function watchBuilds() {
		const on = developerMode();
		AppMenu.setAskAgent(on ? () => askAgent() : null);
		syncMenus();
		if (on && buildTimer == null) buildTimer = setInterval(pollBuilds, 2000);
		if (!on && buildTimer != null) {
			clearInterval(buildTimer);
			buildTimer = null;
		}
	}

	function pollBuilds() {
		const b = LocalBuilds.poll();
		if (!b) return;
		for (const t of [...fixRelays.keys()]) closeFixRelay(t);
		pendingBuild(b);
		showChanges(false);
		buildDialog(true);
	}

	function restartIntoBuild() {
		const b = pendingBuild();
		if (!b) return;
		saveSessionTabs();
		const error = LocalBuilds.restart(b.folder);
		if (error) {
			buildDialog(false);
			showNotice(error, true);
			return;
		}
		shutdownAll();
	}

	function backToOfficial() {
		saveSessionTabs();
		const error = LocalBuilds.backToOfficial();
		if (error) showNotice(error, true);
		else shutdownAll();
	}

	function buildSummary(b: LocalBuild): string {
		const n = b.changes.length;
		const on = b.base === BuildInfo.commit() ? BuildInfo.version() : b.base.slice(0, 7);
		const dirty = b.dirty ? ", with uncommitted edits" : "";
		return `${n} ${n === 1 ? "change" : "changes"} on top of ${on}${dirty}`;
	}

	// (the browser is up: a switch to this build, waiting for that, is done: LocalBuilds.started)
	let upReported = false;
	function reportUp() {
		if (upReported) return;
		upReported = true;
		LocalBuilds.started();
	}
	setTimeout(reportUp, 8000);
	watchBuilds();

	function handleUpdateClick() {
		const s = updateState();
		if (s.status === "manual") {
			openTab("https://helder.io", initialJs);
		} else if (s.status === "available") {
			UpdateChecker.downloadUpdate();
		} else if (s.status === "ready") {
			saveSessionTabs();
			if (UpdateChecker.applyAndRestart()) {
				shutdownAll();
			}
		}
	}

	function openFindBar() {
		if (shownView() !== "page") return;
		popoverOpen(false);
		findOpen(true);
		const q = findQuery();
		if (q !== "") activeTab()?.view.findInPage(q, true);
		setTimeout(() => {
			const el = document.querySelector("#find-input") as HTMLInputElement | null;
			if (el) {
				el.focus();
				el.select();
			}
		}, 0);
	}

	function closeFindBar() {
		if (!findOpen() && findQuery() === "") return;
		findOpen(false);
		findQuery("");
		activeTab()?.view.clearFind();
	}

	function updateFindQuery(q: string) {
		findQuery(q);
		const cur = activeTab();
		if (!cur) return;
		if (q === "") cur.view.clearFind();
		else cur.view.findInPage(q, true);
	}

	function stepFind(forward: boolean) {
		const q = findQuery();
		if (q === "") return;
		activeTab()?.view.findInPage(q, forward);
	}

	function applyTheme() {
		flush();
		const d = isDark();
		TabSession.setWindowDark(d);
		for (const t of tabs()) t.view.setDark(d);
	}
	applyTheme();

	TabSession.onSystemDarkChange(d => {
		systemDark(d);
		applyTheme();
	});

	TabSession.onTrustChange(() => {
		trustedRev(trustedRev() + 1);
	});

	FaviconStore.onChange(() => {
		faviconRev(faviconRev() + 1);
	});

	function anyTabLoading(): boolean {
		if (updateState().status === "downloading") return true;
		for (const t of tabs()) if (t.state().loading) return true;
		return false;
	}

	let spinTimer: ReturnType<typeof setInterval> | null = null;
	function syncSpinner() {
		flush();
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

	function fitTabWidth() {
		if (holdTabWidth) return;
		const n = Math.max(1, tabs().length);
		const s = ui.scale > 0 ? ui.scale : 1;
		let stripW = Math.max(240, Math.floor(win.width / s) - (hasMacControls ? 178 : 186));
		if (stripEl) {
			const r = stripEl.getBoundingClientRect();
			if (r.width > 120) stripW = r.width;
		}
		lastStripWidth = stripW;
		const room = Math.max(112, stripW - 56);
		const w = Math.max(36, Math.min(168, Math.floor((room - (n - 1) * 6) / n)));
		if (w !== tabWidth()) tabWidth(w);
	}

	// (tabs made narrow stay so while some are closed, the next one's close under the pointer; then they ease wide again)
	function widenLater(ms: number) {
		if (widenTimer != null) clearTimeout(widenTimer);
		widenTimer = setTimeout(() => {
			widenTimer = null;
			holdTabWidth = false;
			fitTabWidth();
		}, ms);
	}

	function viewportBounds(): { width: number; height: number; scale: number } {
		const s = ui.scale > 0 ? ui.scale : 1;
		if (canvasEl && shownView() === "page") {
			const r = canvasEl.getBoundingClientRect();
			if (r.width >= 64 && r.height >= 64) return { width: r.width, height: r.height, scale: s };
		}
		return {
			width: Math.max(64, Math.floor(win.width / s)),
			height: Math.max(64, Math.floor(win.height / s) - 86),
			scale: s
		};
	}

	// (a write is read once flushed: a switch flushes before it acts on what it wrote, or the tab left is the one shown)
	function viewNow(): BrowserView {
		if (view() === "settings") return "settings";
		return view() === "bookmarks" || !currentTab || isBlankUrl(currentTab.state().url) ? "bookmarks" : "page";
	}

	function syncViewport(tab: Tab | null) {
		if (!tab || !canvasEl || viewNow() !== "page") return;
		const r = canvasEl.getBoundingClientRect();
		if (r.width >= 64 && r.height >= 64) tab.view.syncSize(r.width, r.height, ui.scale);
	}

	function syncSurfaceVisibility(forcedView?: BrowserView) {
		const cur = currentTab;
		if (!cur) return;
		const effective = forcedView ?? viewNow();
		const pageVisible = effective === "page" && !isBlankUrl(cur.state().url);
		cur.view.setVisible(pageVisible);
		if (pageVisible && canvasEl) {
			cur.view.attach(canvasEl);
			syncViewport(cur);
		}
	}

	function syncUrlBar(forcedView?: BrowserView) {
		if (urlFocused()) return;
		const effective = forcedView ?? viewNow();
		if (effective === "page") {
			const st = currentTab?.state() ?? null;
			const next = st && !isBlankUrl(st.url) ? st.url : "";
			urlDraft(next);
		} else {
			urlDraft("");
		}
	}

	function setViewMode(next: BrowserView) {
		if (next === "page") {
			const st = currentTab?.state();
			if (!st || isBlankUrl(st.url)) {
				const nonBlank = tabs().find(t => !isBlankUrl(t.state().url));
				if (nonBlank) activateTab(nonBlank);
			}
		} else {
			closeFindBar();
		}
		view(next);
		popoverOpen(false);
		flush();
		syncSurfaceVisibility(next);
		syncUrlBar(next);
	}

	function activateTab(next: Tab) {
		const switched = currentTab != null && currentTab.id !== next.id;
		if (switched && currentTab) {
			if (findOpen() || findQuery() !== "") {
				currentTab.view.clearFind();
				findOpen(false);
				findQuery("");
			}
			currentTab.view.setVisible(false);
			currentTab.view.attach(null);
		}
		currentTab = next;
		activeId(next.id);
		view("page");
		popoverOpen(false);
		flush();
		const st = next.state();
		zoomPercent(Math.round((st.zoom || 1) * 100));
		syncSurfaceVisibility();
		if (switched || !urlFocused()) {
			urlFocused(false);
			urlDraft(isBlankUrl(st.url) ? "" : st.url);
		}
		win.title = st.title || "Helder Browser";
		saveSessionTabs();
	}

	function searchEngine() {
		return SEARCH_ENGINES[engineIndex() % SEARCH_ENGINES.length] ?? SEARCH_ENGINES[0];
	}

	// (each tab's page menu: Search with the engine)
	function syncMenus() {
		for (const t of tabs()) t.view.setMenu(developerMode(), searchEngine().name);
	}

	function openTab(url?: string, js = initialJs) {
		const vp = viewportBounds();
		const session = new TabSession({
			jsEnabled: js,
			dark: isDark(),
			hangMs,
			width: vp.width,
			height: vp.height,
			scale: vp.scale
		});
		const defaultZoom = zoomPercent() / 100;
		if (Math.abs(defaultZoom - 1) > 0.001) session.setZoom(defaultZoom);
		const st = signal<TabState>(session.state());
		const cr = signal<TabCrash | null>(null);
		const tab: Tab = { id: nextTabId++, view: session, state: st, crash: cr };

		session.onUpdate = next => {
			const prevUrl = st().url;
			st(next);
			cr(session.crash());
			syncSpinner();
			if (next.url !== prevUrl) {
				saveSessionTabs();
				if (currentTab?.id === tab.id && findOpen()) {
					closeFindBar();
				}
			}
			if (next.pid > 0 && !next.loading && session.crash() == null) reportUp();
			if (openDevtoolsOnStart && next.pid > 0 && !next.loading) {
				openDevtoolsOnStart = false;
				session.openDevtools();
			}
			if (currentTab?.id === tab.id) {
				if (!urlFocused() && viewNow() === "page") {
					urlDraft(isBlankUrl(next.url) ? "" : next.url);
				}
				win.title = next.title || "Helder Browser";
				syncSurfaceVisibility();
			}
		};
		session.onCrash = info => {
			cr(info);
			syncSpinner();
		};
		session.onNewTab = linkUrl => {
			openTab(linkUrl, initialJs);
		};
		session.onAskAgent = element => askAgent(tab, element);
		session.onSearch = text => openTab(searchEngine().template + encodeURIComponent(text), initialJs);
		session.setMenu(developerMode(), searchEngine().name);

		holdTabWidth = false;
		tabs([...tabs(), tab]);
		flush();
		activateTab(tab);
		fitTabWidth();
		if (url && !isBlankUrl(url)) {
			session.navigate(url);
		}
		syncSurfaceVisibility();
		syncSpinner();
		saveSessionTabs();
		return tab;
	}

	// (the chrome's right-click menus: shown after the event's dispatch, the window's own)
	function tabMenu(tab: Tab) {
		setTimeout(() => {
			const others = tabs().filter(t => t.id !== tab.id);
			const items = ["Reload", "Duplicate", "-", "Close Tab", ...(others.length > 0 ? ["Close Other Tabs"] : [])];
			switch (items[ContextMenu.show(ui, items)]) {
				case "Reload":
					tab.view.reload();
					break;
				case "Duplicate":
					openTab(tab.state().url);
					break;
				case "Close Tab":
					closeTab(tab.id);
					break;
				case "Close Other Tabs":
					for (const t of others) closeTab(t.id);
			}
		}, 0);
	}

	function urlMenu() {
		setTimeout(() => {
			const items = ["Cut", "Copy", "Paste", "Paste and Go", "-", "Select All"];
			const ops = ["cut", "copy", "paste", "", "", "selectAll"];
			const pick = ContextMenu.show(ui, items);
			if (pick === 3) {
				ContextMenu.paste(ui, text => {
					if (text.trim()) navigateActive(text.trim());
				});
			} else if (ops[pick]) ContextMenu.edit(ui, ops[pick]);
		}, 0);
	}

	function closeTab(id: number) {
		const list = tabs();
		const idx = list.findIndex(t => t.id === id);
		if (idx < 0) return;
		const target = list[idx];
		if (!isBlankUrl(target.state().url)) closedUrls.push(target.state().url);
		closeFixRelay(target);
		target.view.destroy();
		const nextList = list.filter(t => t.id !== id);
		if (nextList.length === 0) {
			if (spinTimer != null) {
				clearInterval(spinTimer);
				spinTimer = null;
			}
			if (downloadHideTimer != null) {
				clearTimeout(downloadHideTimer);
				downloadHideTimer = null;
			}
			TabSession.shutdownAll();
			ui.close();
			return;
		}
		// Keep tab widths held while closing so the next close button lands under the pointer.
		holdTabWidth = true;
		widenLater(1500);
		tabs(nextList);
		flush();
		if (currentTab?.id === id) {
			currentTab = null;
			// (what was typed in its address bar goes with it: the next tab's address shown)
			urlFocused(false);
			const pick = nextList[Math.min(idx, nextList.length - 1)];
			activateTab(pick);
		} else {
			saveSessionTabs();
		}
		syncSpinner();
	}

	function navigateActive(raw: string) {
		const v = raw.trim();
		if (!v) return;
		let targetUrl = v;
		if (!isLikelyAddress(v)) {
			// When filtering bookmarks on the Desk, Enter opens the top matching bookmark if any.
			if (shownView() === "bookmarks") {
				const lower = v.toLowerCase();
				const hit = bookmarks().find(
					m => m.title.toLowerCase().includes(lower) || m.host.toLowerCase().includes(lower)
				);
				const saved = hit ?? savedSite(trustedSites().find(s => s.host.includes(lower))?.host ?? "");
				if (saved) {
					openBookmark(saved);
					return;
				}
			}
			targetUrl = searchEngine().template + encodeURIComponent(v);
		}
		const cur = activeTab();
		if (!cur) {
			openTab(targetUrl, initialJs);
			return;
		}
		closeFindBar();
		view("page");
		popoverOpen(false);
		flush();
		cur.view.navigate(targetUrl);
		syncSurfaceVisibility();
		saveSessionTabs();
	}

	function savedSite(host: string): Bookmark | null {
		return host ? { group: "", url: `https://${host}`, host, title: host } : null;
	}

	function openBookmark(bm: Bookmark) {
		const existing = tabs().find(t => hostOf(t.state().url) === bm.host && !isBlankUrl(t.state().url));
		if (existing) {
			activateTab(existing);
			return;
		}
		const cur = activeTab();
		if (cur && isBlankUrl(cur.state().url)) {
			closeFindBar();
			view("page");
			flush();
			cur.view.navigate(bm.url);
			syncSurfaceVisibility();
			saveSessionTabs();
			return;
		}
		openTab(bm.url, initialJs);
	}

	function toggleBookmarkForActive() {
		const st = activeState();
		if (!st || isBlankUrl(st.url)) return;
		const h = hostOf(st.url);
		if (!h) return;
		const list = bookmarks();
		const exists = list.some(m => m.host === h);
		const next = exists
			? list.filter(m => m.host !== h)
			: [...list, { group: "", url: st.url, host: h, title: st.title || h }];
		bookmarks(next);
		saveBookmarks(next);
	}

	// Saving is how a site is kept: its data and sign-ins, and a place on the Desk, beside the bookmarks.
	// One saved shows what that keeps instead: a click must not sign anyone out.
	function saveActiveSite() {
		const cur = currentTab;
		const st = cur?.state();
		if (!cur || !st || !st.topSite) return;
		if (st.siteTrusted) {
			popoverAtEnd(true);
			popoverOpen(!popoverOpen());
			return;
		}
		cur.view.trustSite();
		trustedRev(trustedRev() + 1);
	}

	function applyZoomDelta(delta: number) {
		const nextPct = Math.max(50, Math.min(200, zoomPercent() + delta));
		zoomPercent(nextPct);
		BrowserStore.setItem("zoom", String(nextPct));
		const cur = activeTab();
		if (cur) cur.view.setZoom(Math.round(nextPct) / 100);
	}

	function openCommandBar() {
		popoverOpen(false);
		commandQuery("");
		commandSel(0);
		commandOpen(true);
		setTimeout(() => {
			const el = document.querySelector("#command-input") as HTMLInputElement | null;
			if (el) el.focus();
		}, 0);
	}

	function closeCommandBar() {
		commandOpen(false);
		commandQuery("");
	}

	const commandItems = memo<CommandItem[]>(() => {
		if (!commandOpen()) return [];
		const q = commandQuery().trim().toLowerCase();
		const has = (s: string) => !q || s.toLowerCase().includes(q);
		const mod = hasMacControls ? "⌘" : "Ctrl+";
		const out: CommandItem[] = [];
		const pushItem = (item: Omit<CommandItem, "index" | "showGroup">) => {
			const prev = out.length > 0 ? out[out.length - 1] : null;
			out.push({
				...item,
				index: out.length,
				showGroup: !prev || prev.group !== item.group
			});
		};

		// Open tabs
		const openTabs = tabs()
			.filter(t => {
				const st = t.state();
				if (isBlankUrl(st.url)) return false;
				const h = hostOf(st.url);
				return has(st.title || h) || has(h);
			})
			.slice(0, q ? 6 : 3);
		for (const t of openTabs) {
			const st = t.state();
			const h = hostOf(st.url);
			pushItem({
				id: `tab-${t.id}`,
				group: "Tabs",
				icon: "fav",
				host: h,
				name: st.title || h || "Tab",
				meta: h,
				run: () => activateTab(t)
			});
		}

		// Actions
		const cur = activeTab();
		const st = activeState();
		const onPage = shownView() === "page" && st != null && !isBlankUrl(st.url);
		const actions: Array<Omit<CommandItem, "index" | "showGroup"> | null> = [
			{
				id: "act-new-tab",
				group: "Actions",
				icon: "plus",
				name: "New tab",
				meta: `${mod}T`,
				run: () => {
					openTab("about:blank");
					if (urlInputEl) urlInputEl.focus();
				}
			},
			onPage && st && st.topSite
				? {
						id: "act-trust",
						group: "Actions",
						icon: st.siteTrusted ? "kept" : "box",
						name: st.siteTrusted ? `Stop saving ${st.topSite}` : `Save ${st.topSite}`,
						run: () => {
							if (!st.siteTrusted) return saveActiveSite();
							cur?.view.forgetSite();
							trustedRev(trustedRev() + 1);
						}
					}
				: null,
			onPage && st && st.topSite
				? {
						id: "act-clear",
						group: "Actions",
						icon: "erase",
						name: `Clear data for ${st.topSite}`,
						run: () => {
							cur?.view.clearSiteData();
							trustedRev(trustedRev() + 1);
						}
					}
				: null,
			{
				id: "act-bookmarks",
				group: "Actions",
				icon: "bookmark",
				name: "Bookmarks",
				meta: `${mod}B`,
				run: () => setViewMode("bookmarks")
			},
			{
				id: "act-settings",
				group: "Actions",
				icon: "sliders",
				name: "Settings",
				meta: `${mod},`,
				run: () => setViewMode("settings")
			},
			{
				id: "act-about",
				group: "Actions",
				icon: "info",
				name: "About Helder Browser",
				run: openAbout
			},
			{
				id: "act-theme",
				group: "Actions",
				icon: "half",
				name: isDark() ? "Use light appearance" : "Use dark appearance",
				run: () => {
					const next: ThemePref = isDark() ? "light" : "dark";
					themePref(next);
					BrowserStore.setItem("theme", next);
					applyTheme();
				}
			},
			cur
				? {
						id: "act-js",
						group: "Actions",
						icon: "script",
						name: cur.state().jsEnabled ? "Disable JavaScript for this tab" : "Enable JavaScript for this tab",
						run: () => cur.view.setJsEnabled(!cur.state().jsEnabled)
					}
				: null,
			developerMode()
				? {
						id: "act-ask",
						group: "Actions",
						icon: "change",
						name: "Ask an agent…",
						run: () => askAgent()
					}
				: null,
			cur && cur.state().pid > 0
				? {
						id: "act-devtools",
						group: "Actions",
						icon: "devtools",
						name: "Open Developer Tools",
						run: () => cur.view.openDevtools()
					}
				: null
		];
		for (const a of actions) {
			if (a && has(a.name)) pushItem(a);
		}

		// Bookmarks (when searching)
		if (q) {
			const matchingMarks = bookmarks()
				.filter(m => has(m.title) || has(m.host))
				.slice(0, 5);
			for (const m of matchingMarks) {
				pushItem({
					id: `bm-${m.host}`,
					group: "Bookmarks",
					icon: "fav",
					host: m.host,
					name: m.title,
					meta: m.host,
					run: () => openBookmark(m)
				});
			}
		}

		return out;
	});

	function shutdownAll() {
		if (shuttingDown) return;
		shuttingDown = true;
		clearInterval(updateTimer);
		if (buildTimer != null) clearInterval(buildTimer);
		if (noticeTimer != null) clearTimeout(noticeTimer);
		for (const t of [...fixRelays.keys()]) closeFixRelay(t);
		saveSessionTabs();
		if (spinTimer != null) {
			clearInterval(spinTimer);
			spinTimer = null;
		}
		if (downloadHideTimer != null) {
			clearTimeout(downloadHideTimer);
			downloadHideTimer = null;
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
		if (y > 40) return "content";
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

	// Keep macOS traffic lights, tab widths, and active WebView viewport synced with window resizes.
	ui.onFrame = () => {
		placeNativeControls();
		if (win.maximized !== maximized()) maximized(win.maximized);
		if (stripEl) {
			const r = stripEl.getBoundingClientRect();
			if (r.width > 120 && Math.abs(r.width - lastStripWidth) > 2 && !holdTabWidth) {
				fitTabWidth();
			}
		}
		syncViewport(currentTab);
	};

	// Tooltips: the title of what the pointer rests on, under it
	let tipTimer: ReturnType<typeof setTimeout> | null = null;
	let tipFor: Element | null = null;
	function hideTip() {
		if (tipTimer != null) clearTimeout(tipTimer);
		tipTimer = null;
		if (tip() != null) tip(null);
	}
	document.addEventListener("mouseover", e => {
		let el = e.target as Element | null;
		while (el && !el.getAttribute("title")) el = el.parentElement;
		if (el === tipFor) return;
		tipFor = el;
		hideTip();
		if (!el) return;
		const over = el;
		tipTimer = setTimeout(() => {
			tipTimer = null;
			const text = over.getAttribute("title") ?? "";
			const r = over.getBoundingClientRect();
			if (!text || r.width === 0) return;
			const w = win.width / (ui.scale > 0 ? ui.scale : 1);
			const side = r.left > w / 2 ? `right:${Math.max(8, Math.round(w - r.right))}px` : `left:${Math.max(8, Math.round(r.left))}px`;
			tip({ text, style: `top:${Math.round(r.bottom + 6)}px;${side}` });
		}, 500);
	});
	document.addEventListener("mousedown", hideTip);
	document.addEventListener("keydown", hideTip);

	// Browser keyboard shortcuts (Cmd on macOS, Ctrl on Linux/Windows)
	document.addEventListener("keydown", e => {
		if (e.key === "Escape") {
			if (commandOpen()) {
				e.preventDefault();
				closeCommandBar();
				return;
			}
			if (popoverOpen()) {
				e.preventDefault();
				popoverOpen(false);
				return;
			}
			if (findOpen()) {
				e.preventDefault();
				closeFindBar();
				return;
			}
			if (view() !== "page") {
				e.preventDefault();
				setViewMode("page");
				return;
			}
			return;
		}

		// (as Chrome has them: TabSession.ownShortcut keeps them from the page)
		if (!hasMacControls && e.altKey && e.key === "F4") {
			e.preventDefault();
			shutdownAll();
			return;
		}
		if (e.key === "F5") {
			e.preventDefault();
			currentTab?.view.reload();
			return;
		}
		if (!hasMacControls && e.altKey && !e.ctrlKey && (e.key === "ArrowLeft" || e.key === "ArrowRight")) {
			e.preventDefault();
			if (e.key === "ArrowLeft") currentTab?.view.back();
			else currentTab?.view.forward();
			return;
		}
		if (e.ctrlKey && e.key === "Tab") {
			e.preventDefault();
			const list = tabs();
			const at = list.findIndex(t => t.id === currentTab?.id);
			if (list.length > 1) activateTab(list[(at + (e.shiftKey ? list.length - 1 : 1)) % list.length]);
			return;
		}

		const mod = hasMacControls ? e.metaKey : e.ctrlKey;
		if (!mod || (e.ctrlKey && e.altKey)) return;
		const key = e.key.toLowerCase();
		const cur = activeTab();
		if (hasMacControls && key === "q") {
			e.preventDefault();
			shutdownAll();
		} else if (key === "f") {
			if (shownView() === "page") {
				e.preventDefault();
				openFindBar();
			}
		} else if (key === "k") {
			e.preventDefault();
			if (commandOpen()) closeCommandBar();
			else openCommandBar();
		} else if (key === "l") {
			e.preventDefault();
			if (urlInputEl) {
				urlInputEl.focus();
				urlInputEl.select();
			}
		} else if (key === "r" && cur) {
			e.preventDefault();
			cur.view.reload();
		} else if (key === "t" && e.shiftKey) {
			e.preventDefault();
			const last = closedUrls.pop();
			if (last) openTab(last);
		} else if (key === "t") {
			e.preventDefault();
			openTab("about:blank");
			if (urlInputEl) urlInputEl.focus();
		} else if (key === "w" && cur) {
			e.preventDefault();
			closeTab(cur.id);
		} else if (key === "b") {
			e.preventDefault();
			setViewMode(view() === "bookmarks" ? "page" : "bookmarks");
			if (view() === "bookmarks" && urlInputEl) urlInputEl.focus();
		} else if (key === "d") {
			e.preventDefault();
			if (viewNow() === "page") saveActiveSite();
		} else if (key === ",") {
			e.preventDefault();
			setViewMode(view() === "settings" ? "page" : "settings");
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
			applyZoomDelta(10);
		} else if ((key === "-" || key === "_" || e.code === "Minus") && cur) {
			e.preventDefault();
			applyZoomDelta(-10);
		} else if ((key === "0" || e.code === "Digit0") && cur) {
			e.preventDefault();
			zoomPercent(100);
			BrowserStore.setItem("zoom", "100");
			cur.view.setZoom(1.0);
		} else if (key === "i" && (hasMacControls ? e.altKey : e.shiftKey) && cur) {
			e.preventDefault();
			cur.view.openDevtools();
		}
	});

	function BrowserChrome() {
		return (
			<div class={`${styles.shell}${isDark() ? ` ${styles.shellDark}` : ""}${glass ? ` ${styles.shellGlass}` : ""}`}>
				<div class={styles.chrome}>
					<TabBar
						hasMacControls={hasMacControls}
						tabs={tabs}
						activeId={activeId}
						view={view}
						tabWidth={tabWidth}
						maximized={maximized}
						spinFrame={spinFrame}
						faviconRev={faviconRev}
						onSelect={activateTab}
						onClose={closeTab}
						onTabMenu={tabMenu}
						onView={target => {
							setViewMode(target);
							if (target === "bookmarks" && urlInputEl) urlInputEl.focus();
						}}
						onNewTab={() => {
							openTab("about:blank");
							if (urlInputEl) urlInputEl.focus();
						}}
						onStripLeave={() => {
							if (holdTabWidth) widenLater(300);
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
						shownView={shownView}
						urlDraft={urlDraft}
						urlFocused={urlFocused}
						showFullAddress={showFullAddress}
						popoverOpen={() => popoverOpen() && !popoverAtEnd()}
						spinFrame={spinFrame}
						updateStatus={() => updateState().status}
						onSave={saveActiveSite}
						onUpdateClick={handleUpdateClick}
						buildReady={() => developerMode() && pendingBuild() != null}
						onBuildClick={() => {
							showChanges(false);
							buildDialog(true);
						}}
						onBack={() => activeTab()?.view.back()}
						onForward={() => activeTab()?.view.forward()}
						onReloadOrStop={() => {
							const cur = activeTab();
							if (!cur) return;
							if (cur.state().loading) cur.view.stop();
							else cur.view.reload();
						}}
						onUrlFocus={() => {
							popoverOpen(false);
							urlFocused(true);
							flush();
							// (a click in it, Ctrl+L: all of it selected, typed over)
							if (urlInputEl) urlInputEl.select();
						}}
						onUrlBlur={() => {
							urlFocused(false);
							if (shownView() === "page") syncUrlBar();
						}}
						onUrlInput={value => urlDraft(value)}
						onUrlSubmit={navigateActive}
						onUrlMenu={urlMenu}
						onUrlCancel={() => {
							urlFocused(false);
							syncUrlBar();
						}}
						onTogglePopover={() => {
							popoverAtEnd(false);
							trustedRev(trustedRev() + 1);
							popoverOpen(!popoverOpen());
						}}
					/>

					<Show when={localBar()}>
						<div id="local-build-bar" class={styles.localBar}>
							<span class={styles.localBarText}>
								{`Local build · ${localState.head.slice(0, 7)}${localState.branch ? ` · ${localState.branch}` : ""}${retrying ? " · try it again" : ""}`}
							</span>
							<Show when={localState.canGoBack}>
								<button class={styles.localBarBtn} onClick={backToOfficial}>
									Back to official
								</button>
							</Show>
							<button class={styles.pillClose} aria-label="Hide" onClick={() => localBar(false)}>
								<CloseIcon size={12} />
							</button>
						</div>
					</Show>
				</div>

				<div class={styles.stage}>
					<div class={shownView() === "page" ? styles.viewport : `${styles.viewport} ${styles.hidden}`}>
						<canvas id="viewport-canvas" class={styles.viewportCanvas} tabindex="0" />
						<FindBar
							open={() => findOpen() && shownView() === "page"}
							query={findQuery}
							active={() => activeState()?.findActive ?? 0}
							total={() => activeState()?.findTotal ?? 0}
							onQuery={updateFindQuery}
							onStep={stepFind}
							onClose={closeFindBar}
						/>
						<CrashOverlay
							crash={activeCrash}
							onRetry={() => activeTab()?.view.retry()}
							onRetryWithoutJs={() => activeTab()?.view.retryWithoutJs()}
							onReportIssue={() => {
								const c = activeCrash();
								const issueUrl = buildIssueUrl("crash", {
									url: c?.url ?? activeState()?.url ?? "",
									stage: c?.stage,
									reason: c?.reason,
									script: c?.script
								});
								openTab(issueUrl, initialJs);
							}}
							canAsk={developerMode}
							onAsk={() => {
								const cur = activeTab();
								if (cur) askAgent(cur);
							}}
							onDismiss={() => activeTab()?.view.dismissCrash()}
						/>
					</div>

					<div class={shownView() === "bookmarks" ? styles.stage : styles.hidden}>
						<Desk
							bookmarks={bookmarks}
							filter={() => (shownView() === "bookmarks" ? urlDraft() : "")}
							saved={() => trustedSites().map(s => s.host)}
							faviconRev={faviconRev}
							hasMacControls={hasMacControls}
							onOpenBookmark={openBookmark}
							onOpenSaved={host => {
								const site = savedSite(host);
								if (site) openBookmark(site);
							}}
							onOpenCommandBar={openCommandBar}
							onOpenPrivacy={() => {
								settingsSection("privacy");
								setViewMode("settings");
							}}
						/>
					</div>

					<div class={shownView() === "settings" ? styles.stage : styles.hidden}>
						<Settings
							hasMacControls={hasMacControls}
							section={settingsSection}
							startup={startupPref}
							engineIndex={engineIndex}
							theme={themePref}
							zoomPercent={zoomPercent}
							showFullAddress={showFullAddress}
							jsEnabled={() => activeState()?.jsEnabled ?? initialJs}
							canOpenDevtools={() => (activeState()?.pid ?? 0) > 0}
							clearOnClose={clearOnClose}
							trustedSites={trustedSites}
							faviconRev={faviconRev}
							updateState={updateState}
							developerMode={developerMode}
							localState={localState}
							pendingBuild={pendingBuild}
							onSection={s => {
								if (s === "privacy") trustedRev(trustedRev() + 1);
								settingsSection(s);
							}}
							onStartup={s => {
								startupPref(s);
								BrowserStore.setItem("startup", s);
							}}
							onCycleEngine={() => {
								const next = (engineIndex() + 1) % SEARCH_ENGINES.length;
								engineIndex(next);
								BrowserStore.setItem("engine", String(next));
								syncMenus();
							}}
							onTheme={t => {
								themePref(t);
								BrowserStore.setItem("theme", t);
								applyTheme();
							}}
							onZoomDelta={applyZoomDelta}
							onToggleFullAddress={() => {
								const next = !showFullAddress();
								showFullAddress(next);
								BrowserStore.setItem("fullAddress", next ? "1" : "0");
							}}
							onToggleJs={() => {
								const cur = activeTab();
								if (!cur) return;
								cur.view.setJsEnabled(!cur.state().jsEnabled);
							}}
							onOpenDevtools={() => activeTab()?.view.openDevtools()}
							onToggleClearOnClose={() => {
								const next = !clearOnClose();
								clearOnClose(next);
								TabSession.setClearOnClose(next);
								BrowserStore.setItem("clearOnClose", next ? "1" : "0");
							}}
							onForgetSite={host => {
								TabSession.forgetTrustedSite(host);
								trustedRev(trustedRev() + 1);
							}}
							onCheckUpdates={() => UpdateChecker.checkNow()}
							onDownloadUpdate={handleUpdateClick}
							onRestartToUpdate={handleUpdateClick}
							onToggleDeveloperMode={() => {
								const next = !developerMode();
								developerMode(next);
								BrowserStore.setItem("developer", next ? "1" : "0");
								watchBuilds();
							}}
							onAskAgent={() => askAgent()}
							onShowBuild={() => {
								showChanges(false);
								buildDialog(true);
							}}
							onBackToOfficial={backToOfficial}
						/>
					</div>

					<Show when={downloadToast() != null}>
						<div id="download-toast" class={styles.dlToast}>
							<span
								class={
									downloadToast()?.status === "error"
										? `${styles.dlToastText} ${styles.dlToastError}`
										: styles.dlToastText
								}
							>
								{downloadText()}
							</span>
							<button
								class={styles.pillClose}
								aria-label="Dismiss download notification"
								onClick={dismissDownloadToast}
							>
								<CloseIcon size={12} />
							</button>
						</div>
					</Show>

					<Show when={notice() != null}>
						<div id="notice-toast" class={`${styles.dlToast} ${styles.noticeToast}`}>
							<span class={notice()?.error ? `${styles.dlToastText} ${styles.dlToastError}` : styles.dlToastText}>
								{notice()?.text ?? ""}
							</span>
							<button class={styles.pillClose} aria-label="Dismiss" onClick={() => notice(null)}>
								<CloseIcon size={12} />
							</button>
						</div>
					</Show>

					<Show when={asking() != null}>
						<div id="ask-agent-dialog" class={styles.overlay} onClick={e => e.target === e.currentTarget && asking(null)}>
							<div class={`${styles.alertSheet} ${styles.askSheet}`}>
								<h3 class={styles.alertTitle}>Ask an agent</h3>
								<Show
									when={askCopied()}
									fallback={
										<>
											<textarea
												class={styles.askText}
												placeholder="What should change?"
												value={askText()}
												id="ask-text"
												onInput={e => askText(e.currentTarget.value)}
												onKeyDown={e => {
													if (e.key === "Enter" && (e.metaKey || e.ctrlKey)) {
														e.preventDefault();
														copyAsk();
													} else if (e.key === "Escape") {
														e.preventDefault();
														asking(null);
													}
												}}
											/>
											<pre class={styles.askPreview}>{askPreview()}</pre>
											<div class={styles.alertActions}>
												<button
													class={`${styles.sheetBtn} ${styles.sheetBtnPrimary}`}
													disabled={askText().trim() === ""}
													onClick={copyAsk}
												>
													Copy prompt
												</button>
												<button class={styles.sheetBtn} onClick={() => asking(null)}>
													Cancel
												</button>
											</div>
										</>
									}
								>
									<p class={styles.alertMessage}>Copied. Paste it into your coding agent; when it has built your change, Helder offers to restart into it.</p>
									<div class={styles.alertActions}>
										<button class={`${styles.sheetBtn} ${styles.sheetBtnPrimary}`} onClick={() => asking(null)}>
											Done
										</button>
									</div>
								</Show>
							</div>
						</div>
					</Show>

					<Show when={buildDialog() && pendingBuild() != null}>
						<div id="local-build-dialog" class={styles.overlay}>
							<div class={styles.alertSheet}>
								<h3 class={styles.alertTitle}>Local build ready</h3>
								<p class={styles.alertMessage}>
									{`${pendingBuild() ? buildSummary(pendingBuild()!) : ""}${pendingBuild()?.branch ? ` · ${pendingBuild()?.branch}` : ""}`}
								</p>
								<Show when={pendingBuild()?.older === true}>
									<p class={`${styles.alertMessage} ${styles.alertWarn}`}>
										{`It starts from ${pendingBuild()?.base.slice(0, 7) ?? ""}, older than the build you run (${BuildInfo.sha()}): what changed since then is not in it.`}
									</p>
								</Show>
								<Show
									when={showChanges()}
									fallback={
										<button class={`${styles.sheetBtn} ${styles.sheetBtnSubtle}`} onClick={() => showChanges(true)}>
											Show changes
										</button>
									}
								>
									<div class={`${styles.alertDetails} ${styles.changeList}`}>
										<For each={() => pendingBuild()?.changes ?? []}>
											{c => <div class={styles.changeItem}>{c()}</div>}
										</For>
										<Show when={pendingBuild()?.dirty === true}>
											<div class={styles.changeItem}>Uncommitted edits</div>
										</Show>
									</div>
								</Show>
								<div class={styles.alertActions}>
									<button class={`${styles.sheetBtn} ${styles.sheetBtnPrimary}`} onClick={restartIntoBuild}>
										Restart
									</button>
									<button class={styles.sheetBtn} onClick={() => buildDialog(false)}>
										Later
									</button>
								</div>
							</div>
						</div>
					</Show>
				</div>

				<SitePopover
					open={() => popoverOpen() && shownView() === "page"}
					atEnd={popoverAtEnd}
					topSite={() => activeState()?.topSite ?? ""}
					siteTrusted={() => activeState()?.siteTrusted === true}
					siteBytes={activeSiteBytes}
					bookmarked={activeBookmarked}
					jsEnabled={() => activeState()?.jsEnabled ?? initialJs}
					onClose={() => popoverOpen(false)}
					onToggleTrust={() => {
						const cur = activeTab();
						if (!cur) return;
						if (cur.state().siteTrusted) {
							cur.view.forgetSite();
							trustedRev(trustedRev() + 1);
						} else saveActiveSite();
					}}
					onToggleBookmark={toggleBookmarkForActive}
					onToggleJs={() => {
						const cur = activeTab();
						if (!cur) return;
						cur.view.setJsEnabled(!cur.state().jsEnabled);
					}}
					onReportBrokenSite={() => {
						popoverOpen(false);
						const issueUrl = buildIssueUrl("site", { url: activeState()?.url ?? "" });
						openTab(issueUrl, initialJs);
					}}
					canAsk={developerMode}
					onAsk={() => {
						popoverOpen(false);
						const cur = activeTab();
						if (cur) askAgent(cur);
					}}
					onClearData={() => {
						activeTab()?.view.clearSiteData();
						trustedRev(trustedRev() + 1);
					}}
				/>

				<Show when={tip() != null}>
					<div id="tip" class={styles.tip} style={tip()?.style ?? ""}>
						{tip()?.text ?? ""}
					</div>
				</Show>

				<CommandBar
					open={commandOpen}
					query={commandQuery}
					items={commandItems}
					selectedIndex={commandSel}
					faviconRev={faviconRev}
					onQuery={q => {
						commandQuery(q);
						commandSel(0);
					}}
					onSelectIndex={i => commandSel(i)}
					onRun={item => {
						closeCommandBar();
						item.run();
					}}
					onClose={closeCommandBar}
				/>
			</div>
		);
	}

	render(<BrowserChrome />, document.body);

	canvasEl = document.querySelector("#viewport-canvas") as HTMLCanvasElement | null;
	urlInputEl = document.querySelector("#url-input") as HTMLInputElement | null;
	stripEl = document.querySelector("#tab-strip") as HTMLElement | null;
	dragSpacerEl = document.querySelector("#drag-space") as HTMLElement | null;
	winMaximizeEl = document.querySelector("#win-maximize") as HTMLElement | null;

	// (a switch of builds, LocalBuilds: the tabs as they were, once, whatever the startup setting)
	const restoreOnce = BrowserStore.getItem("restoreOnce") === "1";
	if (restoreOnce) BrowserStore.setItem("restoreOnce", "");
	const savedSession = initialUrl === "" && (startupPref() === "last" || restoreOnce) ? loadSessionTabs() : null;
	if (savedSession && savedSession.urls.length > 0) {
		restoringSession = true;
		const opened: Tab[] = [];
		for (const u of savedSession.urls) {
			opened.push(openTab(u, initialJs));
		}
		// (a switch to a build asked from a page: that page, to try again on)
		const retry = restoreOnce && localState.url !== "" ? savedSession.urls.indexOf(localState.url) : -1;
		const targetTab = opened[retry >= 0 ? retry : savedSession.active] ?? opened[0];
		if (targetTab) activateTab(targetTab);
		if (restoreOnce && localState.url !== "" && retry < 0) activateTab(openTab(localState.url, initialJs));
		restoringSession = false;
		saveSessionTabs();
	} else {
		openTab(initialUrl || (restoreOnce && localState.url) || "about:blank", initialJs);
	}
	TabSession.warmSpare();
	if (localState.failed) showNotice("The local build didn't start: this is the build from before it", true);

	UiWindow.loop();
}

// Isolated site-process renderer mode: when spawned as a site worker, never open a window.
if (TabSession.runContentProcessIfAsked()) {
	// Child process runs its own GPU loop and exits cleanly when parent closes stdin.
} else {
	startBrowser();
}
