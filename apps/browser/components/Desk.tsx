import { For, Show } from "helder/view";
import styles from "../browser.module.css";
import { type Bookmark } from "../types";
import { Favicon } from "./Favicon";
import { SaveIcon } from "./Icons";

export interface DeskProps {
	bookmarks: () => Bookmark[];
	// the saved sites' hosts
	saved: () => string[];
	filter: () => string;
	faviconRev: () => number;
	hasMacControls: boolean;
	onOpenBookmark: (bm: Bookmark) => void;
	onOpenSaved: (host: string) => void;
	onOpenCommandBar: () => void;
	onOpenPrivacy: () => void;
}

// What the user keeps: the saved sites, and the bookmarks beside them
export function Desk(props: DeskProps) {
	const query = () => props.filter().trim().toLowerCase();
	const marks = () =>
		props.bookmarks().filter(m => m.title.toLowerCase().includes(query()) || m.host.toLowerCase().includes(query()));
	const sites = () => props.saved().filter(h => h.includes(query()));
	const empty = () => props.bookmarks().length === 0 && props.saved().length === 0;

	return (
		<div id="desk-view" class={styles.desk}>
			<Show
				when={!empty()}
				fallback={
					<div id="desk-empty" class={styles.empty}>
						<SaveIcon size={40} />
						<div class={styles.emptyHint}>Sites you save appear here</div>
					</div>
				}
			>
				<div class={styles.cols}>
					<div id="desk-saved">
						<div class={styles.headRow}>
							<h2 class={styles.heading}>Saved sites</h2>
							<Show when={props.saved().length > 0}>
								<button class={styles.tbtn} onClick={props.onOpenPrivacy}>
									Manage
								</button>
							</Show>
						</div>
						<Show
							when={sites().length > 0}
							fallback={<div class={styles.none}>{query() ? "No match" : "Save a site to stay signed in"}</div>}
						>
							<For each={sites}>
								{host => (
									<div class={styles.bm} onClick={() => props.onOpenSaved(host())}>
										<Favicon host={host} title={host} rev={props.faviconRev} />
										<span class={styles.bmName}>{host()}</span>
									</div>
								)}
							</For>
						</Show>
					</div>

					<div id="desk-bookmarks">
						<div class={styles.headRow}>
							<h2 class={styles.heading}>Bookmarks</h2>
						</div>
						<Show
							when={marks().length > 0}
							fallback={<div class={styles.none}>{query() ? "No match" : "No bookmarks"}</div>}
						>
							<For each={marks}>
								{bm => (
									<div class={styles.bm} onClick={() => props.onOpenBookmark(bm())}>
										<Favicon host={() => bm().host} title={() => bm().title} rev={props.faviconRev} />
										<span class={styles.bmName}>{bm().title}</span>
										<span class={styles.bmHost}>{bm().host}</span>
									</div>
								)}
							</For>
						</Show>
					</div>
				</div>
			</Show>

			<div class={styles.deskFoot}>
				<button class={styles.hintBtn} onClick={props.onOpenCommandBar}>
					<span class={styles.kbd}>{props.hasMacControls ? "⌘" : "Ctrl"}</span>
					<span class={styles.kbd}>K</span>
					<span class={styles.hintLabel}>Search tabs, bookmarks and actions</span>
				</button>
			</div>
		</div>
	);
}
