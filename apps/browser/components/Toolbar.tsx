import { Show } from "helder/view";
import styles from "../browser.module.css";
import { formatCompactInfo, formatStatus, schemeOf, type TabCrash, type TabState } from "../types";
import {
	AlertIcon,
	BackIcon,
	DevToolsIcon,
	EphemeralIcon,
	FileIcon,
	ForwardIcon,
	GlobeIcon,
	LockIcon,
	ReloadIcon,
	SavedIcon,
	ScriptIcon,
	StopIcon
} from "./Icons";

export interface ToolbarProps {
	state: () => TabState | null;
	crash: () => TabCrash | null;
	urlDraft: () => string;
	onBack: () => void;
	onForward: () => void;
	onReloadOrStop: () => void;
	onUrlFocus: () => void;
	onUrlBlur: () => void;
	onUrlInput: (value: string) => void;
	onUrlSubmit: (value: string) => void;
	onUrlCancel: () => void;
	onToggleSiteTrust: () => void;
	onToggleJs: () => void;
	onOpenDevtools: () => void;
}

export function Toolbar(props: ToolbarProps) {
	const loading = () => props.state()?.loading === true;
	const scheme = () => schemeOf(props.state()?.url ?? "");
	const topSite = () => props.state()?.topSite ?? "";
	const siteTrusted = () => props.state()?.siteTrusted === true;
	const hasCrash = () => props.crash() != null;
	const hasScriptErrors = () => (props.state()?.scriptErrors ?? 0) > 0;
	const jsEnabled = () => props.state()?.jsEnabled !== false;
	const devtoolsPort = () => props.state()?.devtoolsPort ?? 0;
	const compactInfo = () => formatCompactInfo(props.state(), props.crash());

	return (
		<div class={styles.toolbar}>
			<div class={styles.navGroup}>
				<button
					class={props.state()?.canBack ? styles.iconBtn : `${styles.iconBtn} ${styles.iconBtnDisabled}`}
					title="Back"
					onClick={props.onBack}
				>
					<BackIcon />
				</button>

				<button
					class={props.state()?.canForward ? styles.iconBtn : `${styles.iconBtn} ${styles.iconBtnDisabled}`}
					title="Forward"
					onClick={props.onForward}
				>
					<ForwardIcon />
				</button>

				<button class={styles.iconBtn} title={loading() ? "Stop" : "Reload"} onClick={props.onReloadOrStop}>
					<Show when={loading()} fallback={<ReloadIcon />}>
						<StopIcon />
					</Show>
				</button>
			</div>

			<div class={styles.omnibox}>
				<span class={styles.schemeIcon}>
					<Show
						when={scheme() === "https"}
						fallback={
							<Show when={scheme() === "file"} fallback={<GlobeIcon size={12} />}>
								<FileIcon />
							</Show>
						}
					>
						<LockIcon />
					</Show>
				</span>

				<input
					id="url-input"
					class={styles.urlInput}
					type="text"
					placeholder="Enter address or local file path"
					value={props.urlDraft()}
					onFocus={props.onUrlFocus}
					onBlur={props.onUrlBlur}
					onInput={e => props.onUrlInput(e.currentTarget.value)}
					onKeyDown={e => {
						if (e.key === "Enter") {
							const target = e.currentTarget.value.trim();
							if (target) {
								props.onUrlSubmit(target);
								e.currentTarget.blur();
							}
						} else if (e.key === "Escape") {
							props.onUrlCancel();
							e.currentTarget.blur();
						}
					}}
				/>

				<Show when={topSite() !== ""}>
					<button
						id="site-trust-btn"
						class={siteTrusted() ? `${styles.trustPill} ${styles.trustPillSaved}` : styles.trustPill}
						title={
							siteTrusted()
								? `Keeping cookies & storage for ${topSite()} — click to forget & wipe`
								: "Site data is wiped when closed — click to save"
						}
						onClick={props.onToggleSiteTrust}
					>
						<Show when={siteTrusted()} fallback={<EphemeralIcon />}>
							<SavedIcon />
						</Show>
						<span>{siteTrusted() ? "Saved" : "Ephemeral"}</span>
					</button>
				</Show>
			</div>

			<div class={styles.toolbarTools}>
				<Show when={compactInfo() !== ""}>
					<span
						class={
							hasCrash()
								? `${styles.infoChip} ${styles.infoChipError}`
								: hasScriptErrors()
									? `${styles.infoChip} ${styles.infoChipWarn}`
									: styles.infoChip
						}
						title={formatStatus(props.state(), props.crash())}
					>
						<Show when={hasCrash() || hasScriptErrors()}>
							<AlertIcon size={11} />
						</Show>
						<span>{compactInfo()}</span>
					</span>
				</Show>

				<button
					id="js-toggle-btn"
					class={jsEnabled() ? `${styles.toolBtn} ${styles.toolBtnActive}` : `${styles.toolBtn} ${styles.toolBtnMuted}`}
					title="Toggle JavaScript execution for this tab"
					onClick={props.onToggleJs}
				>
					<ScriptIcon />
					<span>{jsEnabled() ? "JS On" : "JS Off"}</span>
				</button>

				<button
					id="devtools-btn"
					class={devtoolsPort() > 0 ? styles.toolBtn : `${styles.toolBtn} ${styles.toolBtnDisabled}`}
					title={devtoolsPort() > 0 ? `Open Chrome DevTools (127.0.0.1:${devtoolsPort()})` : "Waiting for DevTools endpoint..."}
					onClick={props.onOpenDevtools}
				>
					<DevToolsIcon />
					<span>DevTools</span>
				</button>
			</div>
		</div>
	);
}
