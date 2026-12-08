import { Show } from "helder/view";
import styles from "../browser.module.css";
import { FaviconStore } from "../engine/FaviconStore.hx";
import { favColor, favLetter } from "../types";

export interface FaviconProps {
	host: () => string;
	title?: () => string;
	iconUrl?: () => string;
	rev: () => number;
}

export function Favicon(props: FaviconProps) {
	const src = () => {
		props.rev();
		const h = props.host();
		if (!h || h === "local") return "";
		const cached = FaviconStore.get(h);
		if (cached) return cached;
		FaviconStore.request(h, props.iconUrl ? props.iconUrl() : "");
		return "";
	};

	return (
		<Show
			when={src() !== ""}
			fallback={
				<span class={styles.fav} style={`background:${favColor(props.host())}`}>
					{favLetter(props.host(), props.title ? props.title() : "")}
				</span>
			}
		>
			<img class={styles.favImg} src={src()} alt="" />
		</Show>
	);
}
