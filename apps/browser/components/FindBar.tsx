import { Show } from "helder/view";
import styles from "../browser.module.css";
import { CloseIcon } from "./Icons";

export interface FindBarProps {
	open: () => boolean;
	query: () => string;
	active: () => number;
	total: () => number;
	onQuery: (q: string) => void;
	onStep: (forward: boolean) => void;
	onClose: () => void;
}

export function FindBar(props: FindBarProps) {
	const countText = () => {
		if (props.query() === "") return "";
		const tot = props.total();
		return `${tot > 0 ? props.active() : 0} / ${tot}`;
	};

	return (
		<Show when={props.open()}>
			<div id="find-bar" class={styles.findBar} onClick={e => e.stopPropagation()}>
				<input
					id="find-input"
					class={styles.findInput}
					type="text"
					placeholder="Find in page"
					value={props.query()}
					onInput={e => props.onQuery(e.currentTarget.value)}
					onKeyDown={e => {
						if (e.key === "Enter") {
							e.preventDefault();
							props.onStep(!e.shiftKey);
						} else if (e.key === "Escape") {
							e.preventDefault();
							e.stopPropagation();
							props.onClose();
						}
					}}
				/>

				<Show when={props.query() !== ""}>
					<span
						class={
							props.total() === 0
								? `${styles.findCount} ${styles.findCountEmpty}`
								: styles.findCount
						}
					>
						{countText()}
					</span>
				</Show>

				<span class={styles.findSep} />

				<button
					id="find-prev-btn"
					class={props.total() > 0 ? styles.findBtn : `${styles.findBtn} ${styles.findBtnDisabled}`}
					aria-label="Previous match"
					onClick={() => props.onStep(false)}
				>
					<svg width="13" height="13" viewBox="0 0 16 16" fill="none">
						<path
							d="M4.25 10L8 6.25L11.75 10"
							stroke="currentColor"
							stroke-width="1.35"
							stroke-linecap="butt"
							stroke-linejoin="miter"
						/>
					</svg>
				</button>

				<button
					id="find-next-btn"
					class={props.total() > 0 ? styles.findBtn : `${styles.findBtn} ${styles.findBtnDisabled}`}
					aria-label="Next match"
					onClick={() => props.onStep(true)}
				>
					<svg width="13" height="13" viewBox="0 0 16 16" fill="none">
						<path
							d="M4.25 6L8 9.75L11.75 6"
							stroke="currentColor"
							stroke-width="1.35"
							stroke-linecap="butt"
							stroke-linejoin="miter"
						/>
					</svg>
				</button>

				<button
					id="find-close-btn"
					class={styles.findBtn}
					aria-label="Close find bar"
					onClick={props.onClose}
				>
					<CloseIcon size={13} />
				</button>
			</div>
		</Show>
	);
}
