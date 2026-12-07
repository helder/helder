import styles from "../browser.module.css";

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
				<circle cx="8" cy="8" r="5.5" stroke="currentColor" stroke-opacity="0.22" stroke-width="1.75" />
				<path d="M8 2.5A5.5 5.5 0 0 1 13.5 8" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" />
			</svg>
		</span>
	);
}

export function BackIcon() {
	return (
		<svg width="15" height="15" viewBox="0 0 16 16" fill="none">
			<path d="M13 8H3.5M7.75 3.75L3.5 8l4.25 4.25" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" />
		</svg>
	);
}

export function ForwardIcon() {
	return (
		<svg width="15" height="15" viewBox="0 0 16 16" fill="none">
			<path d="M3 8h9.5M8.25 3.75L12.5 8l-4.25 4.25" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" />
		</svg>
	);
}

export function ReloadIcon() {
	return (
		<svg width="14" height="14" viewBox="0 0 16 16" fill="none">
			<path d="M13 8a5 5 0 1 1-1.35-3.42M13 3.25v2.6h-2.6" stroke="currentColor" stroke-width="1.55" stroke-linecap="round" stroke-linejoin="round" />
		</svg>
	);
}

export function StopIcon() {
	return (
		<svg width="14" height="14" viewBox="0 0 16 16" fill="none">
			<path d="M4.5 4.5l7 7M11.5 4.5l-7 7" stroke="currentColor" stroke-width="1.65" stroke-linecap="round" />
		</svg>
	);
}

export function CloseIcon(props: { size?: number }) {
	const sz = String(props.size ?? 10);
	return (
		<svg width={sz} height={sz} viewBox="0 0 12 12" fill="none">
			<path d="M3 3l6 6M9 3l-6 6" stroke="currentColor" stroke-width="1.45" stroke-linecap="round" />
		</svg>
	);
}

export function PlusIcon() {
	return (
		<svg width="12" height="12" viewBox="0 0 12 12" fill="none">
			<path d="M6 2.25v7.5M2.25 6h7.5" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" />
		</svg>
	);
}

export function LockIcon() {
	return (
		<svg width="12" height="12" viewBox="0 0 16 16" fill="none">
			<rect x="3.5" y="7.25" width="9" height="6.25" rx="1.6" stroke="currentColor" stroke-width="1.4" />
			<path d="M5.5 7.25V5.25a2.5 2.5 0 0 1 5 0v2" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" />
		</svg>
	);
}

export function GlobeIcon(props: { size?: number }) {
	const sz = String(props.size ?? 13);
	return (
		<svg width={sz} height={sz} viewBox="0 0 16 16" fill="none">
			<circle cx="8" cy="8" r="5.5" stroke="currentColor" stroke-width="1.35" />
			<path d="M2.8 8h10.4M8 2.5c1.6 1.5 2.4 3.4 2.4 5.5S9.6 12 8 13.5M8 2.5C6.4 4 5.6 5.9 5.6 8S6.4 12 8 13.5" stroke="currentColor" stroke-width="1.25" />
		</svg>
	);
}

export function FileIcon() {
	return (
		<svg width="12" height="12" viewBox="0 0 16 16" fill="none">
			<path d="M4.25 2.5h5l3 3v8a1 1 0 0 1-1 1h-7a1 1 0 0 1-1-1v-10a1 1 0 0 1 1-1z" stroke="currentColor" stroke-width="1.35" stroke-linejoin="round" />
			<path d="M9 2.5v3.25h3.25" stroke="currentColor" stroke-width="1.35" stroke-linejoin="round" />
		</svg>
	);
}

export function AlertIcon(props: { size?: number }) {
	const sz = String(props.size ?? 13);
	return (
		<svg width={sz} height={sz} viewBox="0 0 16 16" fill="none">
			<path d="M8 2.25L14 13a.75.75 0 0 1-.66 1.1H2.66A.75.75 0 0 1 2 13L8 2.25z" stroke="currentColor" stroke-width="1.4" stroke-linejoin="round" />
			<path d="M8 6.25v3.25M8 11.5v.25" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" />
		</svg>
	);
}

export function DevToolsIcon() {
	return (
		<svg width="12" height="12" viewBox="0 0 16 16" fill="none">
			<path d="M5.5 4.25L2 8l3.5 3.75M10.5 4.25L14 8l-3.5 3.75M9 3L7 13" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" />
		</svg>
	);
}

export function ScriptIcon() {
	return (
		<svg width="11" height="11" viewBox="0 0 16 16" fill="none">
			<path d="M9.25 2.25L4 9h4l-1.25 4.75L12 7H8l1.25-4.75z" stroke="currentColor" stroke-width="1.4" stroke-linejoin="round" />
		</svg>
	);
}

export function EphemeralIcon() {
	return (
		<svg width="11" height="11" viewBox="0 0 16 16" fill="none">
			<circle cx="8" cy="8" r="5.5" stroke="currentColor" stroke-width="1.45" stroke-dasharray="2.4 1.8" />
			<path d="M8 5.25v3l2 1.25" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round" />
		</svg>
	);
}

export function SavedIcon() {
	return (
		<svg width="11" height="11" viewBox="0 0 16 16" fill="none">
			<circle cx="8" cy="8" r="6" fill="currentColor" />
			<path d="M5.25 8.15L7.1 10l3.7-3.85" stroke="#ffffff" stroke-width="1.65" stroke-linecap="round" stroke-linejoin="round" />
		</svg>
	);
}

export function MinimizeIcon() {
	return (
		<svg width="10" height="10" viewBox="0 0 10 10" fill="none">
			<path d="M0 5.5h10" stroke="currentColor" stroke-width="1" />
		</svg>
	);
}

export function MaximizeIcon(props: { maximized: boolean }) {
	return props.maximized ? (
		<svg width="10" height="10" viewBox="0 0 10 10" fill="none">
			<rect x="0.5" y="2.5" width="7" height="7" rx="0.8" stroke="currentColor" stroke-width="1" />
			<path d="M2.5 2.5V1.3a.8.8 0 0 1 .8-.8H8.7a.8.8 0 0 1 .8.8V6.7a.8.8 0 0 1-.8.8H7.5" stroke="currentColor" stroke-width="1" />
		</svg>
	) : (
		<svg width="10" height="10" viewBox="0 0 10 10" fill="none">
			<rect x="0.5" y="0.5" width="9" height="9" rx="1" stroke="currentColor" stroke-width="1" />
		</svg>
	);
}

export function WinCloseIcon() {
	return (
		<svg width="10" height="10" viewBox="0 0 10 10" fill="none">
			<path d="M0.5 0.5l9 9M9.5 0.5l-9 9" stroke="currentColor" stroke-width="1" />
		</svg>
	);
}
