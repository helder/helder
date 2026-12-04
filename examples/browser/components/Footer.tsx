import type { WebViewCrash, WebViewState } from "helder/app";
import { Show } from "helder/view";
import styles from "../browser.module.css";
import { formatStatus } from "../types";
import { AlertIcon, DevToolsIcon, ScriptIcon, SpinnerIcon } from "./Icons";

export interface FooterProps {
	state: () => WebViewState | null;
	crash: () => WebViewCrash | null;
	spinFrame: () => number;
	onToggleJs: () => void;
	onOpenDevtools: () => void;
}

const PROGRESS_CLASSES = [
	"",
	styles.p1,
	styles.p2,
	styles.p3,
	styles.p4,
	styles.p5,
	styles.p6,
	styles.p7,
	styles.p8
];

function progressClass(st: WebViewState | null): string {
	if (!st || !st.loading) return styles.progressFill;
	const bucket = Math.max(1, Math.min(8, Math.ceil(st.progress * 8)));
	return `${styles.progressFill} ${PROGRESS_CLASSES[bucket]}`;
}

export function Footer(props: FooterProps) {
	const loading = () => props.state()?.loading === true;
	const hasCrash = () => props.crash() != null;
	const hasScriptErrors = () => (props.state()?.scriptErrors ?? 0) > 0;
	const jsEnabled = () => props.state()?.jsEnabled !== false;
	const devtoolsPort = () => props.state()?.devtoolsPort ?? 0;

	return (
		<div class={styles.footer}>
			<div class={styles.progressTrack}>
				<div class={progressClass(props.state())} />
			</div>

			<div class={styles.footerLeft}>
				<Show when={loading()}>
					<span class={`${styles.footerIcon} ${styles.footerIconLoading}`}>
						<SpinnerIcon frame={props.spinFrame} size={11} />
					</span>
				</Show>
				<Show when={!loading() && (hasCrash() || hasScriptErrors())}>
					<span class={hasCrash() ? `${styles.footerIcon} ${styles.footerIconError}` : `${styles.footerIcon} ${styles.footerIconWarn}`}>
						<AlertIcon size={11} />
					</span>
				</Show>
				<span class={styles.statusText}>{formatStatus(props.state(), props.crash())}</span>
			</div>

			<div class={styles.footerRight}>
				<button
					class={jsEnabled() ? `${styles.footerBtn} ${styles.footerBtnActive}` : `${styles.footerBtn} ${styles.footerBtnMuted}`}
					title="Toggle JavaScript execution for this tab"
					onClick={props.onToggleJs}
				>
					<ScriptIcon />
					{jsEnabled() ? "JS On" : "JS Off"}
				</button>

				<button
					class={devtoolsPort() > 0 ? styles.footerBtn : `${styles.footerBtn} ${styles.footerBtnDisabled}`}
					title={devtoolsPort() > 0 ? `Open Chrome DevTools (127.0.0.1:${devtoolsPort()})` : "Waiting for DevTools endpoint..."}
					onClick={props.onOpenDevtools}
				>
					<DevToolsIcon />
					DevTools
				</button>
			</div>
		</div>
	);
}
