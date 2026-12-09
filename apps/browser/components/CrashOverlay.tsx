import { Show } from "helder/view";
import styles from "../browser.module.css";
import type { TabCrash } from "../types";
import { AlertIcon } from "./Icons";

export interface CrashOverlayProps {
	crash: () => TabCrash | null;
	onRetry: () => void;
	onRetryWithoutJs: () => void;
	onReportIssue: () => void;
	// (Developer mode: Ask an agent, with this crash)
	canAsk: () => boolean;
	onAsk: () => void;
	onDismiss: () => void;
}

export function CrashOverlay(props: CrashOverlayProps) {
	const isHang = () => props.crash()?.kind === "hang";

	return (
		<Show when={props.crash() != null}>
			<div class={styles.overlay}>
				<div class={styles.alertSheet}>
					<div class={isHang() ? `${styles.alertIconWrap} ${styles.alertIconHang}` : styles.alertIconWrap}>
						<AlertIcon size={22} />
					</div>

					<h3 class={styles.alertTitle}>{props.crash()?.title ?? ""}</h3>
					<p class={styles.alertMessage}>{props.crash()?.reason ?? ""}</p>

					<div class={styles.alertDetails}>
						<div class={styles.alertRow}>
							<span class={styles.alertKey}>Address</span>
							<span class={styles.alertVal} title={props.crash()?.url ?? ""}>
								{props.crash()?.url ?? ""}
							</span>
						</div>

						<Show when={(props.crash()?.script ?? "") !== ""}>
							<div class={styles.alertRow}>
								<span class={styles.alertKey}>Script</span>
								<span class={styles.alertVal} title={props.crash()?.script ?? ""}>
									{props.crash()?.script ?? ""}
								</span>
							</div>
						</Show>

						<div class={styles.alertRow}>
							<span class={styles.alertKey}>Report</span>
							<span class={styles.alertVal} title={props.crash()?.reportPath ?? ""}>
								{props.crash()?.reportPath ?? ""}
							</span>
						</div>
					</div>

					<div class={styles.alertActions}>
						<button class={`${styles.sheetBtn} ${styles.sheetBtnPrimary}`} onClick={props.onRetry}>
							Reload Tab
						</button>
						<button class={styles.sheetBtn} onClick={props.onRetryWithoutJs}>
							Reload Without JavaScript
						</button>
						<button class={styles.sheetBtn} onClick={props.onReportIssue}>
							Report issue
						</button>
						<Show when={props.canAsk()}>
							<button class={styles.sheetBtn} onClick={props.onAsk}>
								Ask an agent…
							</button>
						</Show>
						<button class={`${styles.sheetBtn} ${styles.sheetBtnSubtle}`} onClick={props.onDismiss}>
							Dismiss
						</button>
					</div>
				</div>
			</div>
		</Show>
	);
}
