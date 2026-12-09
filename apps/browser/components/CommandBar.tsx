import { For, Show } from "helder/view";
import styles from "../browser.module.css";
import { Favicon } from "./Favicon";
import {
	InfoIcon,
	BookmarkIcon,
	SaveIcon,
	DevToolsIcon,
	EraseIcon,
	HalfIcon,
	SavedIcon,
	PlusIcon,
	ScriptIcon,
	SearchIcon,
	SlidersIcon,
	WrenchIcon
} from "./Icons";

export type CommandIconKind =
	| "fav"
	| "plus"
	| "box"
	| "kept"
	| "erase"
	| "bookmark"
	| "sliders"
	| "half"
	| "devtools"
	| "info"
	| "change"
	| "script";

export interface CommandItem {
	id: string;
	index: number;
	group: string;
	showGroup: boolean;
	icon: CommandIconKind;
	host?: string;
	name: string;
	meta?: string;
	run: () => void;
}

export interface CommandBarProps {
	open: () => boolean;
	query: () => string;
	items: () => CommandItem[];
	selectedIndex: () => number;
	faviconRev: () => number;
	onQuery: (q: string) => void;
	onSelectIndex: (idx: number) => void;
	onRun: (item: CommandItem) => void;
	onClose: () => void;
}

function CommandItemIcon(props: { item: CommandItem; faviconRev: () => number }) {
	const kind = props.item.icon;
	if (kind === "fav") {
		const h = props.item.host ?? "";
		return <Favicon host={() => h} title={() => props.item.name} rev={props.faviconRev} />;
	}
	if (kind === "plus") return <PlusIcon size={15} />;
	if (kind === "box") return <SaveIcon size={14} />;
	if (kind === "kept") return <SavedIcon size={14} />;
	if (kind === "erase") return <EraseIcon size={15} />;
	if (kind === "bookmark") return <BookmarkIcon size={15} />;
	if (kind === "sliders") return <SlidersIcon size={15} />;
	if (kind === "half") return <HalfIcon size={15} />;
	if (kind === "devtools") return <DevToolsIcon size={15} />;
	if (kind === "info") return <InfoIcon size={15} />;
	if (kind === "change") return <WrenchIcon size={15} />;
	return <ScriptIcon size={15} />;
}

export function CommandBar(props: CommandBarProps) {
	return (
		<Show when={props.open()}>
			<div>
				<div class={styles.scrim} onClick={props.onClose} />
				<div id="command-bar" class={styles.cmd} onClick={e => e.stopPropagation()}>
					<div class={styles.cmdIn}>
						<SearchIcon size={15} />
						<input
							id="command-input"
							class={styles.cmdInput}
							type="text"
							placeholder="Search tabs, bookmarks and actions"
							value={props.query()}
							onInput={e => props.onQuery(e.currentTarget.value)}
							onKeyDown={e => {
								const list = props.items();
								if (e.key === "ArrowDown" && list.length > 0) {
									e.preventDefault();
									props.onSelectIndex((props.selectedIndex() + 1) % list.length);
								} else if (e.key === "ArrowUp" && list.length > 0) {
									e.preventDefault();
									props.onSelectIndex((props.selectedIndex() - 1 + list.length) % list.length);
								} else if (e.key === "Enter") {
									e.preventDefault();
									const picked = list[props.selectedIndex()];
									if (picked) props.onRun(picked);
								} else if (e.key === "Escape") {
									e.preventDefault();
									e.stopPropagation();
									props.onClose();
								}
							}}
						/>
						<span class={styles.kbd}>esc</span>
					</div>

					<div class={styles.cmdList}>
						<Show when={props.items().length > 0} fallback={<div class={styles.cmdGroup}>Nothing found</div>}>
							<For each={props.items}>
								{item => (
									<div>
										<Show when={item().showGroup}>
											<div class={styles.cmdGroup}>{item().group}</div>
										</Show>
										<div
											class={item().index === props.selectedIndex() ? `${styles.ci} ${styles.ciSel}` : styles.ci}
											onMouseMove={() => {
												if (props.selectedIndex() !== item().index) props.onSelectIndex(item().index);
											}}
											onClick={() => props.onRun(item())}
										>
											<span class={styles.ciIcon}>
												<CommandItemIcon item={item()} faviconRev={props.faviconRev} />
											</span>
											<span class={styles.ciName}>{item().name}</span>
											<Show when={(item().meta ?? "") !== ""}>
												<span class={styles.ciMeta}>{item().meta}</span>
											</Show>
										</div>
									</div>
								)}
							</For>
						</Show>
					</div>
				</div>
			</div>
		</Show>
	);
}
