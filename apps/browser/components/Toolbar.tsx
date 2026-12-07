import { Show } from "helder/view";
import styles from "../browser.module.css";
import { schemeOf, type TabState } from "../types";
import { BackIcon, EphemeralIcon, FileIcon, ForwardIcon, GlobeIcon, LockIcon, ReloadIcon, SavedIcon, SpinnerIcon, StopIcon } from "./Icons";

export interface ToolbarProps {
	state: () => TabState | null;
	urlDraft: () => string;
	spinFrame: () => number;
	onBack: () => void;
	onForward: () => void;
	onReloadOrStop: () => void;
	onUrlFocus: () => void;
	onUrlBlur: () => void;
	onUrlInput: (value: string) => void;
	onUrlSubmit: (value: string) => void;
	onUrlCancel: () => void;
	onToggleSiteTrust: () => void;
}

export function Toolbar(props: ToolbarProps) {
	const loading = () => props.state()?.loading === true;
	const scheme = () => schemeOf(props.state()?.url ?? "");
	const topSite = () => props.state()?.topSite ?? "";
	const siteTrusted = () => props.state()?.siteTrusted === true;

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
				<span class={loading() ? `${styles.schemeIcon} ${styles.schemeIconLoading}` : styles.schemeIcon}>
					<Show
						when={loading()}
						fallback={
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
						}
					>
						<SpinnerIcon frame={props.spinFrame} size={12} />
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
		</div>
	);
}
