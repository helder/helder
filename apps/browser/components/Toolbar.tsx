import { Show } from "helder/view";
import styles from "../browser.module.css";
import { hostOf, pathOf, type BrowserView, type TabState } from "../types";
import { BackIcon, BoxIcon, ForwardIcon, KeptBoxIcon, ReloadIcon, SearchIcon, StopIcon } from "./Icons";

export interface ToolbarProps {
	state: () => TabState | null;
	shownView: () => BrowserView;
	urlDraft: () => string;
	urlFocused: () => boolean;
	showFullAddress: () => boolean;
	popoverOpen: () => boolean;
	onBack: () => void;
	onForward: () => void;
	onReloadOrStop: () => void;
	onUrlFocus: () => void;
	onUrlBlur: () => void;
	onUrlInput: (value: string) => void;
	onUrlSubmit: (value: string) => void;
	onUrlCancel: () => void;
	onTogglePopover: () => void;
}

export function Toolbar(props: ToolbarProps) {
	const isPage = () => props.shownView() === "page";
	const loading = () => props.state()?.loading === true;
	const url = () => props.state()?.url ?? "";
	const host = () => hostOf(url());
	const path = () => pathOf(url());
	const topSite = () => props.state()?.topSite ?? "";
	const siteTrusted = () => props.state()?.siteTrusted === true;
	const showPretty = () => isPage() && !props.urlFocused() && host() !== "";

	const siteBtnClass = () => {
		let cls = styles.siteBtn;
		if (siteTrusted()) cls += ` ${styles.siteBtnSaved}`;
		if (props.popoverOpen()) cls += ` ${styles.siteBtnOpen}`;
		return cls;
	};

	return (
		<div class={styles.row2}>
			<div class={props.urlFocused() ? `${styles.field} ${styles.fieldFocused}` : styles.field}>
				<div class={styles.inNav}>
					<button
						class={isPage() && props.state()?.canBack ? styles.fb : `${styles.fb} ${styles.fbDisabled}`}
						title="Back"
						aria-label="Back"
						onClick={props.onBack}
					>
						<BackIcon size={15} />
					</button>

					<button
						class={isPage() && props.state()?.canForward ? styles.fb : `${styles.fb} ${styles.fbDisabled}`}
						title="Forward"
						aria-label="Forward"
						onClick={props.onForward}
					>
						<ForwardIcon size={15} />
					</button>

					<Show
						when={isPage()}
						fallback={
							<span class={styles.glyph}>
								<SearchIcon size={14} />
							</span>
						}
					>
						<button
							class={styles.fb}
							title={loading() ? "Stop" : "Reload"}
							aria-label={loading() ? "Stop" : "Reload"}
							onClick={props.onReloadOrStop}
						>
							<Show when={loading()} fallback={<ReloadIcon size={15} />}>
								<StopIcon size={15} />
							</Show>
						</button>
					</Show>
				</div>

				<div class={styles.urlWrap}>
					<input
						id="url-input"
						class={showPretty() ? `${styles.urlInput} ${styles.urlInputHidden}` : styles.urlInput}
						type="text"
						placeholder="Search or enter address"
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

					<Show when={showPretty()}>
						<div class={styles.pretty}>
							<span>{host()}</span>
							<Show when={props.showFullAddress() && path() !== ""}>
								<span class={styles.prettyPath}>{path()}</span>
							</Show>
						</div>
					</Show>
				</div>

				<Show when={isPage() && topSite() !== ""}>
					<button
						id="site-trust-btn"
						class={siteBtnClass()}
						title={siteTrusted() ? `Site data saved for ${topSite()}` : `Site data for ${topSite()}`}
						aria-label="Site data"
						onClick={e => {
							e.stopPropagation();
							props.onTogglePopover();
						}}
					>
						<Show when={siteTrusted()} fallback={<BoxIcon size={14} />}>
							<KeptBoxIcon size={14} />
							<span>Saved</span>
						</Show>
					</button>
				</Show>
			</div>
		</div>
	);
}
