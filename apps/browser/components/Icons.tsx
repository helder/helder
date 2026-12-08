import styles from "../browser.module.css";
import { BuildInfo } from "../engine/BuildInfo.hx";

const SPIN_CLASSES = [
	styles.spin0,
	styles.spin1,
	styles.spin2,
	styles.spin3,
	styles.spin4,
	styles.spin5,
	styles.spin6,
	styles.spin7
];

export function SpinnerIcon(props: { frame: () => number; size?: number }) {
	const sz = String(props.size ?? 13);
	return (
		<span class={`${styles.spinWrap} ${SPIN_CLASSES[props.frame() & 7]}`}>
			<svg width={sz} height={sz} viewBox="0 0 16 16" fill="none">
				<circle cx="8" cy="8" r="5.5" stroke="currentColor" stroke-opacity="0.22" stroke-width="1.5" />
				<path d="M8 2.5A5.5 5.5 0 0 1 13.5 8" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" />
			</svg>
		</span>
	);
}

export function BackIcon(props: { size?: number }) {
	const sz = String(props.size ?? 15);
	return (
		<svg width={sz} height={sz} viewBox="0 0 16 16" fill="none">
			<path d="M13 8H3.5M7.5 4L3.5 8l4 4" stroke="currentColor" stroke-width="1.25" stroke-linecap="butt" stroke-linejoin="miter" />
		</svg>
	);
}

export function ForwardIcon(props: { size?: number }) {
	const sz = String(props.size ?? 15);
	return (
		<svg width={sz} height={sz} viewBox="0 0 16 16" fill="none">
			<path d="M3 8h9.5M8.5 4L12.5 8l-4 4" stroke="currentColor" stroke-width="1.25" stroke-linecap="butt" stroke-linejoin="miter" />
		</svg>
	);
}

export function ReloadIcon(props: { size?: number }) {
	const sz = String(props.size ?? 15);
	return (
		<svg width={sz} height={sz} viewBox="0 0 16 16" fill="none">
			<path d="M12.08 9.9A4.5 4.5 0 1 1 11.18 4.82L13 6.5" stroke="currentColor" stroke-width="1.25" stroke-linecap="butt" stroke-linejoin="miter" />
			<path d="M13 3v3.5H9.5" stroke="currentColor" stroke-width="1.25" stroke-linecap="butt" stroke-linejoin="miter" />
		</svg>
	);
}

export function StopIcon(props: { size?: number }) {
	const sz = String(props.size ?? 15);
	return (
		<svg width={sz} height={sz} viewBox="0 0 16 16" fill="none">
			<path d="M5 5l6 6M11 5l-6 6" stroke="currentColor" stroke-width="1.25" stroke-linecap="butt" stroke-linejoin="miter" />
		</svg>
	);
}

export function CloseIcon(props: { size?: number }) {
	const sz = String(props.size ?? 14);
	return (
		<svg width={sz} height={sz} viewBox="0 0 16 16" fill="none">
			<path d="M5 5l6 6M11 5l-6 6" stroke="currentColor" stroke-width="1.25" stroke-linecap="butt" stroke-linejoin="miter" />
		</svg>
	);
}

export function PlusIcon(props: { size?: number }) {
	const sz = String(props.size ?? 16);
	return (
		<svg width={sz} height={sz} viewBox="0 0 16 16" fill="none">
			<path d="M8 3.5v9M3.5 8h9" stroke="currentColor" stroke-width="1.25" stroke-linecap="butt" stroke-linejoin="miter" />
		</svg>
	);
}

export function MinusIcon(props: { size?: number }) {
	const sz = String(props.size ?? 12);
	return (
		<svg width={sz} height={sz} viewBox="0 0 16 16" fill="none">
			<path d="M3.5 8h9" stroke="currentColor" stroke-width="1.25" stroke-linecap="butt" stroke-linejoin="miter" />
		</svg>
	);
}

export function BookmarkIcon(props: { size?: number }) {
	const sz = String(props.size ?? 16);
	return (
		<svg width={sz} height={sz} viewBox="0 0 16 16" fill="none">
			<path d="M4.5 2.5h7v11L8 10.75 4.5 13.5z" stroke="currentColor" stroke-width="1.25" stroke-linecap="butt" stroke-linejoin="miter" />
		</svg>
	);
}

export function LockIcon(props: { size?: number }) {
	const sz = String(props.size ?? 18);
	return (
		<svg width={sz} height={sz} viewBox="0 0 16 16" fill="none">
			<rect x="3.5" y="7" width="9" height="6.5" rx="1.25" stroke="currentColor" stroke-width="1.25" />
			<path d="M5.5 7V5a2.5 2.5 0 0 1 5 0v2" stroke="currentColor" stroke-width="1.25" />
		</svg>
	);
}

export function InfoIcon(props: { size?: number }) {
	const sz = String(props.size ?? 18);
	return (
		<svg width={sz} height={sz} viewBox="0 0 16 16" fill="none">
			<circle cx="8" cy="8" r="5.75" stroke="currentColor" stroke-width="1.25" />
			<path d="M8 7.25v3.75M8 4.75v1.25" stroke="currentColor" stroke-width="1.25" />
		</svg>
	);
}

export function SlidersIcon(props: { size?: number }) {
	const sz = String(props.size ?? 16);
	return (
		<svg width={sz} height={sz} viewBox="0 0 16 16" fill="none">
			<path d="M2 5h5.25M10.75 5H14M2 11h2.25M7.75 11H14" stroke="currentColor" stroke-width="1.25" stroke-linecap="butt" stroke-linejoin="miter" />
			<circle cx="9" cy="5" r="1.75" stroke="currentColor" stroke-width="1.25" />
			<circle cx="6" cy="11" r="1.75" stroke="currentColor" stroke-width="1.25" />
		</svg>
	);
}

// A site added to what is kept, and kept
export function SaveIcon(props: { size?: number }) {
	const sz = String(props.size ?? 18);
	return (
		<svg width={sz} height={sz} viewBox="0 0 16 16" fill="none">
			<circle cx="8" cy="8" r="5.75" stroke="currentColor" stroke-width="1.25" />
			<path d="M8 5.25v5.5M5.25 8h5.5" stroke="currentColor" stroke-width="1.25" stroke-linecap="round" />
		</svg>
	);
}

export function SavedIcon(props: { size?: number }) {
	const sz = String(props.size ?? 18);
	return (
		<svg width={sz} height={sz} viewBox="0 0 16 16" fill="none">
			<circle cx="8" cy="8" r="6.375" fill="currentColor" />
			<path d="M5.25 8.25l2 2 3.5-4" stroke="var(--desk)" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" />
		</svg>
	);
}

export function SearchIcon(props: { size?: number }) {
	const sz = String(props.size ?? 14);
	return (
		<svg width={sz} height={sz} viewBox="0 0 16 16" fill="none">
			<circle cx="7" cy="7" r="4.25" stroke="currentColor" stroke-width="1.25" />
			<path d="M10.25 10.25L13.5 13.5" stroke="currentColor" stroke-width="1.25" stroke-linecap="butt" stroke-linejoin="miter" />
		</svg>
	);
}

export function EraseIcon(props: { size?: number }) {
	const sz = String(props.size ?? 15);
	return (
		<svg width={sz} height={sz} viewBox="0 0 16 16" fill="none">
			<path d="M5.75 3.5h7.75v9H5.75L2 8z" stroke="currentColor" stroke-width="1.25" stroke-linecap="butt" stroke-linejoin="miter" />
			<path d="M8 6.25l3.5 3.5M11.5 6.25L8 9.75" stroke="currentColor" stroke-width="1.25" stroke-linecap="butt" stroke-linejoin="miter" />
		</svg>
	);
}

export function HalfIcon(props: { size?: number }) {
	const sz = String(props.size ?? 15);
	return (
		<svg width={sz} height={sz} viewBox="0 0 16 16" fill="none">
			<circle cx="8" cy="8" r="5.5" stroke="currentColor" stroke-width="1.25" />
			<path d="M8 2.5a5.5 5.5 0 0 1 0 11z" fill="currentColor" />
		</svg>
	);
}

export function UpDownIcon(props: { size?: number }) {
	const sz = String(props.size ?? 12);
	return (
		<svg width={sz} height={sz} viewBox="0 0 16 16" fill="none">
			<path d="M5.5 6.5L8 4l2.5 2.5M5.5 9.5L8 12l2.5-2.5" stroke="currentColor" stroke-width="1.25" stroke-linecap="butt" stroke-linejoin="miter" />
		</svg>
	);
}

export function AlertIcon(props: { size?: number }) {
	const sz = String(props.size ?? 13);
	return (
		<svg width={sz} height={sz} viewBox="0 0 16 16" fill="none">
			<path d="M8 2.25L14 13a.75.75 0 0 1-.66 1.1H2.66A.75.75 0 0 1 2 13L8 2.25z" stroke="currentColor" stroke-width="1.35" stroke-linejoin="round" />
			<path d="M8 6.25v3.25M8 11.5v.25" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" />
		</svg>
	);
}

export function DevToolsIcon(props: { size?: number }) {
	const sz = String(props.size ?? 15);
	return (
		<svg width={sz} height={sz} viewBox="0 0 16 16" fill="none">
			<path d="M5.5 4.25L2 8l3.5 3.75M10.5 4.25L14 8l-3.5 3.75M9 3L7 13" stroke="currentColor" stroke-width="1.25" stroke-linecap="butt" stroke-linejoin="miter" />
		</svg>
	);
}

export function ScriptIcon(props: { size?: number }) {
	const sz = String(props.size ?? 15);
	return (
		<svg width={sz} height={sz} viewBox="0 0 16 16" fill="none">
			<path d="M9.25 2.25L4 9h4l-1.25 4.75L12 7H8l1.25-4.75z" stroke="currentColor" stroke-width="1.25" stroke-linejoin="miter" />
		</svg>
	);
}

// The window's buttons as the system draws them: on Windows the glyphs of its
// own icon font (10px, as its title bars), elsewhere the same shapes.
const ON_WINDOWS = BuildInfo.platform().startsWith("win32");

export function MinimizeIcon() {
	return ON_WINDOWS ? (
		<span class={styles.winGlyph}>{"\uE921"}</span>
	) : (
		<svg width="10" height="10" viewBox="0 0 10 10" fill="none">
			<path d="M0 5.5h10" stroke="currentColor" stroke-width="1" />
		</svg>
	);
}

export function MaximizeIcon(props: { maximized: boolean }) {
	return ON_WINDOWS ? (
		<span class={styles.winGlyph}>{props.maximized ? "\uE923" : "\uE922"}</span>
	) : (
		<svg width="10" height="10" viewBox="0 0 10 10" fill="none">
			<path
				d={props.maximized ? "M0.5 2.5h7v7h-7zM2.5 2.5v-2h7v7h-2" : "M0.5 0.5h9v9h-9z"}
				stroke="currentColor"
				stroke-width="1"
			/>
		</svg>
	);
}

export function WinCloseIcon() {
	return ON_WINDOWS ? (
		<span class={styles.winGlyph}>{"\uE8BB"}</span>
	) : (
		<svg width="10" height="10" viewBox="0 0 10 10" fill="none">
			<path d="M0.5 0.5l9 9M9.5 0.5l-9 9" stroke="currentColor" stroke-width="1" />
		</svg>
	);
}

// The Desk with nothing on it yet: a page, kept with a ribbon
export function EmptyDeskArt() {
	return (
		<svg width="120" height="96" viewBox="0 0 120 96" fill="none">
			<rect x="31" y="9" width="58" height="74" rx="7" fill="var(--hover)" transform="rotate(-9 60 46)" />
			<rect x="31" y="9" width="58" height="74" rx="7" fill="var(--raised)" stroke="var(--edge)" />
			<path d="M41 50h38M41 58h38M41 66h24" stroke="var(--track)" stroke-width="3" stroke-linecap="round" />
			<path d="M64 9h15v27l-7.5-6.5L64 36z" fill="var(--focus)" />
			<rect x="41" y="20" width="15" height="15" rx="4" fill="var(--track)" />
		</svg>
	);
}

export function UpdateAvailableIcon(props: { size?: number }) {
	const sz = String(props.size ?? 16);
	return (
		<svg width={sz} height={sz} viewBox="0 0 16 16" fill="none">
			<circle cx="8" cy="8" r="5.75" stroke="currentColor" stroke-width="1.25" />
			<path d="M8 5v5.5M5.5 8.25L8 10.75l2.5-2.5" stroke="currentColor" stroke-width="1.25" stroke-linecap="butt" stroke-linejoin="miter" />
		</svg>
	);
}

export function UpdateRestartIcon(props: { size?: number }) {
	const sz = String(props.size ?? 16);
	return (
		<svg width={sz} height={sz} viewBox="0 0 16 16" fill="none">
			<path d="M12.5 8a4.5 4.5 0 1 1-1.32-3.18L13 6.5" stroke="currentColor" stroke-width="1.25" stroke-linecap="butt" stroke-linejoin="miter" />
			<path d="M13 3v3.5H9.5" stroke="currentColor" stroke-width="1.25" stroke-linecap="butt" stroke-linejoin="miter" />
		</svg>
	);
}
