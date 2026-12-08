import { For, Show } from "helder/view";
import styles from "../browser.module.css";
import { type Bookmark } from "../types";
import { Favicon } from "./Favicon";
import { EmptyDeskArt } from "./Icons";

export interface DeskProps {
	bookmarks: () => Bookmark[];
	filter: () => string;
	trustedCount: () => number;
	faviconRev: () => number;
	hasMacControls: boolean;
	onOpenBookmark: (bm: Bookmark) => void;
	onOpenCommandBar: () => void;
	onOpenPrivacy: () => void;
}

export function Desk(props: DeskProps) {
	const filtered = () => {
		const q = props.filter().trim().toLowerCase();
		if (!q) return props.bookmarks();
		return props.bookmarks().filter(m => m.title.toLowerCase().includes(q) || m.host.toLowerCase().includes(q));
	};

	const groups = () => {
		const list = filtered();
		const seen: string[] = [];
		for (const m of list) {
			if (!seen.includes(m.group)) seen.push(m.group);
		}
		return seen;
	};

	const savedLabel = () => {
		const n = props.trustedCount();
		if (n <= 0) return "No saved sites";
		return n === 1 ? "1 saved site" : `${n} saved sites`;
	};

	return (
		<div id="desk-view" class={styles.desk}>
			<h2 class={styles.heading}>Bookmarks</h2>

			<Show
				when={filtered().length > 0}
				fallback={
					<Show
						when={props.bookmarks().length > 0}
						fallback={
							<div id="desk-empty" class={styles.empty}>
								<EmptyDeskArt />
								<div class={styles.emptyTitle}>No bookmarks yet</div>
								<div class={styles.emptyHint}>
									<span class={styles.kbd}>{props.hasMacControls ? "⌘" : "Ctrl"}</span>
									<span class={styles.kbd}>D</span>
									<span class={styles.hintLabel}>saves a site and keeps it here</span>
								</div>
							</div>
						}
					>
						<div class={styles.none}>
							No bookmark matches &ldquo;{props.filter().trim()}&rdquo;. Press Return to go there.
						</div>
					</Show>
				}
			>
				<div class={styles.cols}>
					<For each={groups}>
						{group => (
							<div>
								<Show when={group() !== ""}>
									<div class={styles.grp}>{group()}</div>
								</Show>
								<For each={() => filtered().filter(m => m.group === group())}>
									{bm => (
										<div class={styles.bm} onClick={() => props.onOpenBookmark(bm())}>
											<Favicon host={() => bm().host} title={() => bm().title} rev={props.faviconRev} />
											<span class={styles.bmName}>{bm().title}</span>
											<span class={styles.bmHost}>{bm().host}</span>
										</div>
									)}
								</For>
							</div>
						)}
					</For>
				</div>
			</Show>

			<div class={styles.deskFoot}>
				<button class={styles.hintBtn} onClick={props.onOpenCommandBar}>
					<span class={styles.kbd}>{props.hasMacControls ? "⌘" : "Ctrl"}</span>
					<span class={styles.kbd}>K</span>
					<span class={styles.hintLabel}>Search tabs, bookmarks and actions</span>
				</button>
				<button class={styles.tbtn} onClick={props.onOpenPrivacy}>
					{savedLabel()}
				</button>
			</div>
		</div>
	);
}
