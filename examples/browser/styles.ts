export const CHROME_CSS = `
:host {
	display: block;
	width: 100%;
	height: 100%;
	--bg-strip: #e8ecf1;
	--bg-bar: #f6f8fa;
	--bg-surface: #ffffff;
	--bg-hover: rgba(15, 23, 42, 0.06);
	--bg-active: rgba(15, 23, 42, 0.1);
	--border: #d8dee6;
	--border-subtle: #e5e9f0;
	--text: #111827;
	--text-muted: #5b6676;
	--text-faint: #8792a2;
	--accent: #2563eb;
	--accent-soft: rgba(37, 99, 235, 0.12);
	--ok: #10b981;
	--ok-soft: rgba(16, 185, 129, 0.14);
	--ok-text: #047857;
	--warn: #f59e0b;
	--warn-soft: rgba(245, 158, 11, 0.14);
	--warn-text: #b45309;
	--err: #ef4444;
	--err-soft: rgba(239, 68, 68, 0.14);
	--err-text: #b91c1c;
	--shadow-card: 0 18px 48px rgba(15, 23, 42, 0.18), 0 2px 8px rgba(15, 23, 42, 0.08);
	font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", system-ui, sans-serif;
	color: var(--text);
	user-select: none;
}

@media (prefers-color-scheme: dark) {
	:host {
		--bg-strip: #171a21;
		--bg-bar: #1f232c;
		--bg-surface: #14171d;
		--bg-hover: rgba(255, 255, 255, 0.07);
		--bg-active: rgba(255, 255, 255, 0.12);
		--border: #2c3240;
		--border-subtle: #252a36;
		--text: #eef2f7;
		--text-muted: #9aa4b5;
		--text-faint: #6c7689;
		--accent: #60a5fa;
		--accent-soft: rgba(96, 165, 250, 0.18);
		--ok: #34d399;
		--ok-soft: rgba(52, 211, 153, 0.16);
		--ok-text: #6ee7b7;
		--warn: #fbbf24;
		--warn-soft: rgba(251, 191, 36, 0.16);
		--warn-text: #fcd34d;
		--err: #f87171;
		--err-soft: rgba(248, 113, 113, 0.16);
		--err-text: #fca5a5;
		--shadow-card: 0 22px 54px rgba(0, 0, 0, 0.55), 0 2px 10px rgba(0, 0, 0, 0.35);
	}
}

* {
	box-sizing: border-box;
}

.shell {
	display: flex;
	flex-direction: column;
	width: 100%;
	height: 100%;
	background: var(--bg-bar);
	overflow: hidden;
}

/* ---- Inset Titlebar & Tab Strip ---- */
.strip {
	height: 38px;
	display: flex;
	align-items: center;
	gap: 4px;
	padding: 6px 8px 0 8px;
	background: var(--bg-strip);
	border-bottom: 1px solid var(--border);
	flex-shrink: 0;
}

.mac-spacer {
	width: 72px;
	height: 100%;
	flex-shrink: 0;
}

.tabs {
	display: flex;
	align-items: flex-end;
	gap: 4px;
	height: 100%;
	min-width: 0;
	overflow: hidden;
}

.tab {
	height: 31px;
	min-width: 110px;
	max-width: 220px;
	padding: 0 8px 0 11px;
	border-radius: 8px 8px 0 0;
	display: flex;
	align-items: center;
	gap: 7px;
	font-size: 12px;
	font-weight: 500;
	color: var(--text-muted);
	background: transparent;
	border: 1px solid transparent;
	border-bottom: none;
	cursor: pointer;
	position: relative;
	transition: background 120ms ease, color 120ms ease;
}

.tab:hover {
	background: var(--bg-hover);
	color: var(--text);
}

.tab.active {
	background: var(--bg-bar);
	color: var(--text);
	border-color: var(--border);
	margin-bottom: -1px;
	padding-bottom: 1px;
}

.tab-dot {
	width: 6px;
	height: 6px;
	border-radius: 50%;
	background: var(--text-faint);
	flex-shrink: 0;
}

.tab-dot.loading {
	background: var(--accent);
}

.tab-dot.crashed {
	background: var(--err);
}

.tab-dot.ready {
	background: var(--ok);
}

.tab-title {
	flex: 1;
	min-width: 0;
	overflow: hidden;
	text-overflow: ellipsis;
	white-space: nowrap;
}

.tab-close {
	width: 18px;
	height: 18px;
	border-radius: 5px;
	border: none;
	background: transparent;
	color: var(--text-faint);
	display: flex;
	align-items: center;
	justify-content: center;
	cursor: pointer;
	padding: 0;
	font-size: 12px;
	line-height: 1;
	flex-shrink: 0;
}

.tab-close:hover {
	background: var(--bg-active);
	color: var(--text);
}

.new-tab {
	width: 26px;
	height: 26px;
	margin-bottom: 4px;
	margin-left: 2px;
	border-radius: 6px;
	border: none;
	background: transparent;
	color: var(--text-muted);
	display: flex;
	align-items: center;
	justify-content: center;
	cursor: pointer;
	font-size: 16px;
	line-height: 1;
	flex-shrink: 0;
}

.new-tab:hover {
	background: var(--bg-hover);
	color: var(--text);
}

.drag-space {
	flex: 1;
	height: 100%;
	min-width: 24px;
}

/* ---- Linux / Windows Right-Side Window Controls ---- */
.win-controls {
	display: flex;
	align-items: center;
	gap: 2px;
	margin-bottom: 5px;
	flex-shrink: 0;
}

.win-btn {
	width: 30px;
	height: 26px;
	border: none;
	border-radius: 6px;
	background: transparent;
	color: var(--text-muted);
	display: flex;
	align-items: center;
	justify-content: center;
	cursor: pointer;
	font-size: 12px;
	line-height: 1;
}

.win-btn:hover {
	background: var(--bg-hover);
	color: var(--text);
}

.win-btn.close:hover {
	background: #e11d48;
	color: #ffffff;
}

/* ---- Navigation Toolbar ---- */
.toolbar {
	height: 40px;
	display: flex;
	align-items: center;
	gap: 6px;
	padding: 0 10px;
	background: var(--bg-bar);
	border-bottom: 1px solid var(--border);
	flex-shrink: 0;
}

.nav-group {
	display: flex;
	align-items: center;
	gap: 2px;
	flex-shrink: 0;
}

.icon-btn {
	width: 28px;
	height: 28px;
	border-radius: 7px;
	border: none;
	background: transparent;
	color: var(--text);
	display: flex;
	align-items: center;
	justify-content: center;
	cursor: pointer;
	padding: 0;
	transition: background 100ms ease, opacity 100ms ease;
}

.icon-btn:hover {
	background: var(--bg-hover);
}

.icon-btn:active {
	background: var(--bg-active);
}

.icon-btn.disabled {
	opacity: 0.34;
	cursor: default;
}

.icon-btn.disabled:hover {
	background: transparent;
}

.omnibox {
	flex: 1;
	height: 28px;
	display: flex;
	align-items: center;
	gap: 7px;
	padding: 0 10px;
	border-radius: 8px;
	background: var(--bg-surface);
	border: 1px solid var(--border);
	transition: border-color 120ms ease, box-shadow 120ms ease;
}

.omnibox:focus-within {
	border-color: var(--accent);
	box-shadow: 0 0 0 2px var(--accent-soft);
}

.scheme-dot {
	width: 7px;
	height: 7px;
	border-radius: 50%;
	background: var(--text-faint);
	flex-shrink: 0;
}

.scheme-dot.secure {
	background: var(--ok);
}

.scheme-dot.local {
	background: var(--accent);
}

.url-input {
	flex: 1;
	height: 100%;
	border: none;
	outline: none;
	background: transparent;
	color: var(--text);
	font: 13px/1 -apple-system, BlinkMacSystemFont, "Segoe UI", system-ui, sans-serif;
	user-select: text;
}

/* ---- Content Viewport & Crash Overlay ---- */
.viewport {
	flex: 1;
	position: relative;
	overflow: hidden;
	background: var(--bg-surface);
}

.viewport-canvas {
	display: block;
	width: 100%;
	height: 100%;
	outline: none;
}

.overlay {
	position: absolute;
	inset: 0;
	display: flex;
	align-items: center;
	justify-content: center;
	padding: 24px;
	background: rgba(15, 23, 42, 0.34);
}

.crash-card {
	width: 100%;
	max-width: 460px;
	background: var(--bg-surface);
	border: 1px solid var(--border);
	border-radius: 12px;
	padding: 18px 20px;
	box-shadow: var(--shadow-card);
	display: flex;
	flex-direction: column;
	gap: 11px;
}

.crash-head {
	display: flex;
	align-items: center;
	gap: 9px;
}

.crash-badge {
	font-size: 11px;
	font-weight: 600;
	letter-spacing: 0.02em;
	padding: 3px 8px;
	border-radius: 999px;
	background: var(--err-soft);
	color: var(--err-text);
}

.crash-badge.hang {
	background: var(--warn-soft);
	color: var(--warn-text);
}

.crash-title {
	margin: 0;
	font-size: 15px;
	font-weight: 600;
	color: var(--text);
}

.crash-reason {
	margin: 0;
	font-size: 12.5px;
	line-height: 1.45;
	color: var(--text-muted);
	user-select: text;
}

.crash-meta {
	display: flex;
	flex-direction: column;
	gap: 4px;
	padding: 9px 11px;
	border-radius: 8px;
	background: var(--bg-bar);
	border: 1px solid var(--border-subtle);
	font: 11px/1.45 ui-monospace, SFMono-Regular, Menlo, Monaco, monospace;
	color: var(--text-muted);
	user-select: text;
	overflow: hidden;
}

.crash-line {
	overflow: hidden;
	text-overflow: ellipsis;
	white-space: nowrap;
}

.crash-label {
	color: var(--text-faint);
}

.crash-actions {
	display: flex;
	align-items: center;
	gap: 8px;
	margin-top: 2px;
}

.btn {
	height: 28px;
	padding: 0 12px;
	border-radius: 7px;
	border: 1px solid var(--border);
	background: var(--bg-bar);
	color: var(--text);
	font: 12px/1 inherit;
	font-weight: 500;
	cursor: pointer;
	display: inline-flex;
	align-items: center;
	justify-content: center;
}

.btn:hover {
	background: var(--bg-hover);
}

.btn.primary {
	background: var(--accent);
	border-color: var(--accent);
	color: #ffffff;
}

.btn.primary:hover {
	opacity: 0.92;
}

.btn.ghost {
	margin-left: auto;
	border-color: transparent;
	background: transparent;
	color: var(--text-muted);
}

.btn.ghost:hover {
	color: var(--text);
	background: var(--bg-hover);
}

/* ---- Minimal Graphic Footer ---- */
.footer {
	height: 24px;
	position: relative;
	display: flex;
	align-items: center;
	justify-content: space-between;
	gap: 10px;
	padding: 0 10px;
	background: var(--bg-bar);
	border-top: 1px solid var(--border);
	flex-shrink: 0;
}

.progress-track {
	position: absolute;
	top: -1px;
	left: 0;
	right: 0;
	height: 2px;
	background: transparent;
	overflow: hidden;
	pointer-events: none;
}

.progress-fill {
	height: 100%;
	background: var(--accent);
	transition: width 140ms ease, opacity 240ms ease;
}

.footer-left {
	display: flex;
	align-items: center;
	gap: 7px;
	min-width: 0;
	overflow: hidden;
}

.status-dot {
	width: 6px;
	height: 6px;
	border-radius: 50%;
	background: var(--ok);
	flex-shrink: 0;
}

.status-dot.loading {
	background: var(--accent);
}

.status-dot.warn {
	background: var(--warn);
}

.status-dot.err {
	background: var(--err);
}

.status-text {
	font: 11px/1 ui-monospace, SFMono-Regular, Menlo, Monaco, monospace;
	color: var(--text-muted);
	white-space: nowrap;
	overflow: hidden;
	text-overflow: ellipsis;
}

.footer-right {
	display: flex;
	align-items: center;
	gap: 6px;
	flex-shrink: 0;
}

.pill-btn {
	height: 18px;
	padding: 0 7px;
	border-radius: 5px;
	border: 1px solid var(--border);
	background: var(--bg-surface);
	color: var(--text-muted);
	font: 10.5px/1 ui-monospace, SFMono-Regular, Menlo, Monaco, monospace;
	font-weight: 600;
	display: inline-flex;
	align-items: center;
	gap: 5px;
	cursor: pointer;
	transition: background 100ms ease, color 100ms ease, border-color 100ms ease;
}

.pill-btn:hover {
	color: var(--text);
	background: var(--bg-hover);
}

.pill-btn.on {
	background: var(--ok-soft);
	border-color: rgba(16, 185, 129, 0.35);
	color: var(--ok-text);
}

.pill-btn.off {
	background: var(--err-soft);
	border-color: rgba(239, 68, 68, 0.32);
	color: var(--err-text);
}

.pill-dot {
	width: 5px;
	height: 5px;
	border-radius: 50%;
	background: currentColor;
}

.pill-btn.disabled {
	opacity: 0.4;
	cursor: default;
}
`;
