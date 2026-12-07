import { For, Show } from "helder/view";
import styles from "../browser.module.css";
import type { Tab } from "../types";
import { AlertIcon, CloseIcon, GlobeIcon, MaximizeIcon, MinimizeIcon, PlusIcon, SpinnerIcon, WinCloseIcon } from "./Icons";

export interface TabBarProps {
	hasMacControls: boolean;
	tabs: () => Tab[];
	activeId: () => number;
	maximized: () => boolean;
	spinFrame: () => number;
	onSelect: (tab: Tab) => void;
	onClose: (id: number) => void;
	onNewTab: () => void;
	onMinimize: () => void;
	onToggleMaximize: () => void;
	onCloseWindow: () => void;
}

export function TabBar(props: TabBarProps) {
	return (
		<div class={styles.strip}>
			<Show when={props.hasMacControls}>
				<div class={styles.macSpacer} />
			</Show>

			<div class={styles.tabs}>
				<For each={props.tabs}>
					{tab => {
						const isActive = () => props.activeId() === tab().id;
						const isLoading = () => tab().state().loading;
						const isCrashed = () => tab().crash() != null;

						return (
							<div
								class={isActive() ? `${styles.tab} ${styles.tabActive}` : styles.tab}
								title={tab().state().url}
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
								<span
									class={
										isCrashed()
											? `${styles.tabIcon} ${styles.tabIconError}`
											: isLoading()
												? `${styles.tabIcon} ${styles.tabIconLoading}`
												: styles.tabIcon
									}
								>
									<Show
										when={isLoading()}
										fallback={
											<Show when={isCrashed()} fallback={<GlobeIcon size={13} />}>
												<AlertIcon size={13} />
											</Show>
										}
									>
										<SpinnerIcon frame={props.spinFrame} size={13} />
									</Show>
								</span>

								<span class={styles.tabTitle}>{tab().state().title || "New Tab"}</span>

								<button
									class={styles.tabClose}
									title="Close tab"
									onClick={e => {
										e.stopPropagation();
										props.onClose(tab().id);
									}}
								>
									<CloseIcon size={10} />
								</button>
							</div>
						);
					}}
				</For>

				<button class={styles.newTab} title="New tab" onClick={props.onNewTab}>
					<PlusIcon />
				</button>
			</div>

			<div class={styles.dragSpace} id="drag-space" />

			<Show when={!props.hasMacControls}>
				<div class={styles.winControls}>
					<button class={styles.winBtn} title="Minimize" onClick={props.onMinimize}>
						<MinimizeIcon />
					</button>
					<button id="win-maximize" class={styles.winBtn} title={props.maximized() ? "Restore" : "Maximize"} onClick={props.onToggleMaximize}>
						<MaximizeIcon maximized={props.maximized()} />
					</button>
					<button class={`${styles.winBtn} ${styles.winBtnClose}`} title="Close" onClick={props.onCloseWindow}>
						<WinCloseIcon />
					</button>
				</div>
			</Show>
		</div>
	);
}
