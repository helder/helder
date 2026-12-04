import type { WebViewState } from "helder/app";
import { Show } from "helder/view";
import styles from "../browser.module.css";
import { schemeOf } from "../types";
import { BackIcon, FileIcon, ForwardIcon, GlobeIcon, LockIcon, ReloadIcon, SpinnerIcon, StopIcon } from "./Icons";

export interface ToolbarProps {
	state: () => WebViewState | null;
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
}

export function Toolbar(props: ToolbarProps) {
	const loading = () => props.state()?.loading === true;
	const scheme = () => schemeOf(props.state()?.url ?? "");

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
			</div>
		</div>
	);
}
