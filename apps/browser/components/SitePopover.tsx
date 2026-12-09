import { Show } from "helder/view";
import styles from "../browser.module.css";
import { formatBytes } from "../types";

export interface SitePopoverProps {
	open: () => boolean;
	// opened by the pill's right end (Saved), not its left
	atEnd: () => boolean;
	topSite: () => string;
	siteTrusted: () => boolean;
	siteBytes: () => number;
	bookmarked: () => boolean;
	jsEnabled: () => boolean;
	onClose: () => void;
	onToggleTrust: () => void;
	onToggleBookmark: () => void;
	onToggleJs: () => void;
	onReportBrokenSite: () => void;
	canAsk: () => boolean;
	onAsk: () => void;
	onClearData: () => void;
}

export function SitePopover(props: SitePopoverProps) {
	return (
		<Show when={props.open() && props.topSite() !== ""}>
			<div>
				<div class={styles.popBackdrop} onClick={props.onClose} />
				<div id="site-popover" class={props.atEnd() ? `${styles.pop} ${styles.popEnd}` : styles.pop} onClick={e => e.stopPropagation()}>
					<div class={styles.popHead}>
						<div class={styles.popTop}>
							<span class={styles.popHost}>{props.topSite()}</span>
							<span class={styles.popSize}>{formatBytes(props.siteBytes())}</span>
						</div>
						<div class={styles.popSub}>
							{props.siteTrusted()
								? "Saved: you stay signed in."
								: "Cleared when this tab closes."}
						</div>
					</div>

					<div class={styles.cut} />

					<button id="pop-keep-btn" class={styles.mi} role="switch" onClick={props.onToggleTrust}>
						<span>Save this site</span>
						<span class={props.siteTrusted() ? `${styles.sw} ${styles.swOn}` : styles.sw}>
							<span class={styles.swKnob} />
						</span>
					</button>

					<button id="pop-js-btn" class={styles.mi} role="switch" onClick={props.onToggleJs}>
						<span>{props.jsEnabled() ? "JavaScript On" : "JavaScript Off"}</span>
						<span class={props.jsEnabled() ? `${styles.sw} ${styles.swOn}` : styles.sw}>
							<span class={styles.swKnob} />
						</span>
					</button>

					<div class={styles.cut} />

					<button class={styles.mi} onClick={props.onToggleBookmark}>
						<span>{props.bookmarked() ? "Remove bookmark" : "Add bookmark"}</span>
					</button>

					<button id="pop-report-btn" class={styles.mi} onClick={props.onReportBrokenSite}>
						<span>Report broken site</span>
					</button>

					<Show when={props.canAsk()}>
						<button id="pop-ask-btn" class={styles.mi} onClick={props.onAsk}>
							<span>Ask an agent…</span>
						</button>
					</Show>

					<button
						class={`${styles.mi} ${styles.miDanger}`}
						onClick={props.onClearData}
					>
						<span>Clear data</span>
					</button>
				</div>
			</div>
		</Show>
	);
}
