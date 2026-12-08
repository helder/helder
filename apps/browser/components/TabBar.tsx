import { For, Show } from "helder/view";
import styles from "../browser.module.css";
import { hostOf, isBlankUrl, type BrowserView, type Tab } from "../types";
import { Favicon } from "./Favicon";
import {
	AlertIcon,
	BookmarkIcon,
	CloseIcon,
	MaximizeIcon,
	MinimizeIcon,
	PlusIcon,
	SlidersIcon,
	SpinnerIcon,
	UpdateAvailableIcon,
	UpdateRestartIcon,
	WinCloseIcon
} from "./Icons";

export interface TabBarProps {
	hasMacControls: boolean;
	tabs: () => Tab[];
	activeId: () => number;
	view: () => BrowserView;
	tabWidth: () => number;
	maximized: () => boolean;
	spinFrame: () => number;
	faviconRev: () => number;
	updateStatus: () => string;
	onSelect: (tab: Tab) => void;
	onClose: (id: number) => void;
	onNewTab: () => void;
	onStripLeave: () => void;
	onToggleView: (target: "bookmarks" | "settings") => void;
	onUpdateClick: () => void;
	onMinimize: () => void;
	onToggleMaximize: () => void;
	onCloseWindow: () => void;
}

export function TabBar(props: TabBarProps) {
	return (
		<div class={props.hasMacControls ? styles.row1 : `${styles.row1} ${styles.row1NoMac}`}>
			<Show when={props.hasMacControls}>
				<div class={styles.macLights} />
			</Show>

			<div id="tab-strip" class={styles.strip} onMouseLeave={props.onStripLeave}>
				<div id="tabs-list" class={styles.tabs} role="tablist">
					<For each={props.tabs}>
						{tab => {
							const isActive = () => props.activeId() === tab().id;
							const isLoading = () => tab().state().loading;
							const isCrashed = () => tab().crash() != null;
							const url = () => tab().state().url;
							const blank = () => isBlankUrl(url());
							const host = () => hostOf(url());
							const title = () => {
								const t = tab().state().title;
								if (t && t !== "about:blank") return t;
								return blank() ? "New tab" : host() || "New tab";
							};
							const tabClass = () => {
								if (!isActive()) return styles.tab;
								if (props.view() === "page") return `${styles.tab} ${styles.tabOn}`;
								return `${styles.tab} ${styles.tabParked}`;
							};

							return (
								<div
									class={tabClass()}
									style={`width:${props.tabWidth()}px`}
									role="tab"
									title={title()}
									onClick={() => props.onSelect(tab())}
									onMouseDown={e => {
										if (e.button === 1) e.preventDefault();
									}}
									onAuxClick={e => {
										if (e.button === 1) {
											e.preventDefault();
											e.stopPropagation();
											props.onClose(tab().id);
										}
									}}
								>
									<Show
										when={isLoading()}
										fallback={
											<Show
												when={isCrashed()}
												fallback={
													<Show when={!blank()}>
														<Favicon host={host} title={title} iconUrl={() => tab().state().iconUrl} rev={props.faviconRev} />
													</Show>
												}
											>
												<span class={`${styles.tabIcon} ${styles.tabIconError}`}>
													<AlertIcon size={13} />
												</span>
											</Show>
										}
									>
										<span class={`${styles.tabIcon} ${styles.tabIconLoading}`}>
											<SpinnerIcon frame={props.spinFrame} size={15} />
										</span>
									</Show>

									<span class={styles.tabTitle}>{title()}</span>

									<button
										class={styles.tabClose}
										title="Close tab"
										aria-label="Close tab"
										onClick={e => {
											e.stopPropagation();
											props.onClose(tab().id);
										}}
									>
										<CloseIcon size={20} />
									</button>
								</div>
							);
						}}
					</For>
				</div>

				<button id="new-tab-btn" class={styles.ib} title="New tab" aria-label="New tab" onClick={props.onNewTab}>
					<PlusIcon size={20} />
				</button>

				<div class={styles.dragSpace} id="drag-space" />
			</div>

			<div class={styles.side}>
				<Show
					when={
						props.updateStatus() === "available" ||
						props.updateStatus() === "downloading" ||
						props.updateStatus() === "ready"
					}
				>
					<button
						id="update-btn"
						class={
							props.updateStatus() === "ready"
								? `${styles.ib} ${styles.ibUpdateReady}`
								: props.updateStatus() === "available"
									? `${styles.ib} ${styles.ibUpdateAvail}`
									: styles.ib
						}
						title={
							props.updateStatus() === "ready"
								? "Update downloaded — click to restart"
								: props.updateStatus() === "downloading"
									? "Downloading update…"
									: "Update available — click to download"
						}
						aria-label={
							props.updateStatus() === "ready"
								? "Update downloaded — click to restart"
								: props.updateStatus() === "downloading"
									? "Downloading update…"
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
					class={props.view() === "bookmarks" ? `${styles.ib} ${styles.ibOn}` : styles.ib}
					title="Bookmarks"
					aria-label="Bookmarks"
					onClick={() => props.onToggleView("bookmarks")}
				>
					<BookmarkIcon size={20} />
				</button>
				<button
					id="settings-btn"
					class={props.view() === "settings" ? `${styles.ib} ${styles.ibOn}` : styles.ib}
					title="Settings"
					aria-label="Settings"
					onClick={() => props.onToggleView("settings")}
				>
					<SlidersIcon size={20} />
				</button>
			</div>

			<Show when={!props.hasMacControls}>
				<div id="win-controls" class={styles.winControls}>
					<button class={styles.winBtn} title="Minimize" aria-label="Minimize" onClick={props.onMinimize}>
						<MinimizeIcon />
					</button>
					<button
						id="win-maximize"
						class={styles.winBtn}
						title={props.maximized() ? "Restore" : "Maximize"}
						aria-label={props.maximized() ? "Restore" : "Maximize"}
						onClick={props.onToggleMaximize}
					>
						<MaximizeIcon maximized={props.maximized()} />
					</button>
					<button class={`${styles.winBtn} ${styles.winBtnClose}`} title="Close" aria-label="Close" onClick={props.onCloseWindow}>
						<WinCloseIcon />
					</button>
				</div>
			</Show>
		</div>
	);
}
