import { Show } from "helder/view";
import styles from "../browser.module.css";
import { hostOf, pathOf, type BrowserView, type TabState } from "../types";
import {
	BackIcon,
	BookmarkIcon,
	SaveIcon,
	ForwardIcon,
	InfoIcon,
	SavedIcon,
	LockIcon,
	ReloadIcon,
	SearchIcon,
	SlidersIcon,
	SpinnerIcon,
	StopIcon,
	UpdateAvailableIcon,
	UpdateRestartIcon
} from "./Icons";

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
	spinFrame: () => number;
	updateStatus: () => string;
	// saves the site, or says what saving keeps where it is saved
	onSave: () => void;
	onToggleView: (target: "bookmarks" | "settings") => void;
	onUpdateClick: () => void;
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

	const siteBtnClass = () => (props.popoverOpen() ? `${styles.siteBtn} ${styles.siteBtnOpen}` : styles.siteBtn);

	return (
		<div class={styles.row2}>
			<button
				class={isPage() && props.state()?.canBack ? styles.fb : `${styles.fb} ${styles.fbDisabled}`}
				title="Back"
				aria-label="Back"
				onClick={props.onBack}
			>
				<BackIcon size={20} />
			</button>

			<button
				class={isPage() && props.state()?.canForward ? styles.fb : `${styles.fb} ${styles.fbDisabled}`}
				title="Forward"
				aria-label="Forward"
				onClick={props.onForward}
			>
				<ForwardIcon size={20} />
			</button>

			<button
				class={isPage() ? styles.fb : `${styles.fb} ${styles.fbDisabled}`}
				title={loading() ? "Stop" : "Reload"}
				aria-label={loading() ? "Stop" : "Reload"}
				onClick={props.onReloadOrStop}
			>
				<Show when={loading()} fallback={<ReloadIcon size={20} />}>
					<StopIcon size={20} />
				</Show>
			</button>

			<div id="address-field" class={props.urlFocused() ? `${styles.field} ${styles.fieldFocused}` : styles.field}>
				<Show
					when={isPage() && topSite() !== ""}
					fallback={
						<span class={styles.glyph}>
							<SearchIcon size={18} />
						</span>
					}
				>
					<button
						id="site-info-btn"
						class={siteBtnClass()}
						title="Site information"
						aria-label="Site information"
						onClick={e => {
							e.stopPropagation();
							props.onTogglePopover();
						}}
					>
						<Show when={url().startsWith("https:")} fallback={<InfoIcon size={18} />}>
							<LockIcon size={18} />
						</Show>
					</button>
				</Show>

				<div class={styles.urlWrap}>
					<input
						id="url-input"
						class={showPretty() ? `${styles.urlInput} ${styles.urlInputHidden}` : styles.urlInput}
						type="text"
						placeholder={showPretty() ? "" : "Search or enter address"}
						value={showPretty() ? "" : props.urlDraft()}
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
						id="site-save-btn"
						class={siteTrusted() ? `${styles.siteBtn} ${styles.saveBtn} ${styles.saveBtnOn}` : `${styles.siteBtn} ${styles.saveBtn}`}
						title={siteTrusted() ? "Saved" : "Save: stay signed in, and find it on a new tab"}
						aria-label={siteTrusted() ? "Saved" : "Save site"}
						onClick={e => {
							e.stopPropagation();
							props.onSave();
						}}
					>
						<Show when={siteTrusted()} fallback={<SaveIcon size={18} />}>
							<SavedIcon size={18} />
						</Show>
					</button>
				</Show>
			</div>

			<div class={styles.side}>
				<Show
					when={
						props.updateStatus() === "available" ||
						props.updateStatus() === "manual" ||
						props.updateStatus() === "downloading" ||
						props.updateStatus() === "ready"
					}
				>
					<button
						id="update-btn"
						class={
							props.updateStatus() === "ready"
								? `${styles.fb} ${styles.fbUpdateReady}`
								: props.updateStatus() === "available" || props.updateStatus() === "manual"
									? `${styles.fb} ${styles.fbUpdateAvail}`
									: styles.fb
						}
						title={
							props.updateStatus() === "ready"
								? "Update downloaded — click to restart"
								: props.updateStatus() === "downloading"
									? "Downloading update…"
									: props.updateStatus() === "manual"
										? "Update available at helder.io"
										: "Update available — click to download"
						}
						aria-label={
							props.updateStatus() === "ready"
								? "Update downloaded — click to restart"
								: props.updateStatus() === "downloading"
									? "Downloading update…"
									: props.updateStatus() === "manual"
										? "Update available at helder.io"
										: "Update available — click to download"
						}
						onClick={props.onUpdateClick}
					>
						<Show
							when={props.updateStatus() === "downloading"}
							fallback={
								<Show
									when={props.updateStatus() === "ready"}
									fallback={<UpdateAvailableIcon size={20} />}
								>
									<UpdateRestartIcon size={20} />
								</Show>
							}
						>
							<SpinnerIcon frame={props.spinFrame} size={16} />
						</Show>
					</button>
				</Show>
				<button
					id="bookmarks-btn"
					class={props.shownView() === "bookmarks" ? `${styles.fb} ${styles.fbOn}` : styles.fb}
					title="Bookmarks"
					aria-label="Bookmarks"
					onClick={() => props.onToggleView("bookmarks")}
				>
					<BookmarkIcon size={20} />
				</button>
				<button
					id="settings-btn"
					class={props.shownView() === "settings" ? `${styles.fb} ${styles.fbOn}` : styles.fb}
					title="Settings"
					aria-label="Settings"
					onClick={() => props.onToggleView("settings")}
				>
					<SlidersIcon size={20} />
				</button>
			</div>
		</div>
	);
}
