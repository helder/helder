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
	onSelect: (tab: Tab) => void;
	onClose: (id: number) => void;
	onTabMenu: (tab: Tab) => void;
	onNewTab: () => void;
	onView: (view: "bookmarks" | "settings") => void;
	onStripLeave: () => void;
	onMinimize: () => void;
	onToggleMaximize: () => void;
	onCloseWindow: () => void;
}

export function TabBar(props: TabBarProps) {
	const viewTab = (target: "bookmarks" | "settings", label: string) => (
		<div
			id={`${target}-tab`}
			class={props.view() === target ? `${styles.tab} ${styles.viewTab} ${styles.tabOn}` : `${styles.tab} ${styles.viewTab}`}
			role="tab"
			title={label}
			aria-label={label}
			onClick={() => props.onView(target)}
		>
			{target === "bookmarks" ? <BookmarkIcon size={17} /> : <SlidersIcon size={17} />}
		</div>
	);

	return (
		<div class={props.hasMacControls ? styles.row1 : `${styles.row1} ${styles.row1NoMac}`}>
			<Show when={props.hasMacControls}>
				<div class={styles.macLights} />
			</Show>

			<div id="tab-strip" class={styles.strip} onMouseLeave={props.onStripLeave}>
				<div id="tabs-list" class={styles.tabs} role="tablist">
					<For each={props.tabs}>
						{tab => {
							const isActive = () => props.view() === "page" && props.activeId() === tab().id;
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
								let cls = styles.tab;
								if (props.tabWidth() < 72) cls += ` ${styles.tabNarrow}`;
								if (isActive()) cls += ` ${styles.tabOn}`;
								return cls;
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
									onContextMenu={e => {
										e.preventDefault();
										props.onTabMenu(tab());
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

			<div class={styles.viewTabs} role="tablist">
				{viewTab("bookmarks", "Bookmarks")}
				{viewTab("settings", "Settings")}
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
