import { For, Show } from "helder/view";
import styles from "../browser.module.css";
import {
	favColor,
	favLetter,
	formatBytes,
	SEARCH_ENGINES,
	type SettingsSection,
	type StartupPref,
	type ThemePref
} from "../types";
import { MinusIcon, PlusIcon, UpDownIcon } from "./Icons";

export interface SettingsProps {
	hasMacControls: boolean;
	section: () => SettingsSection;
	startup: () => StartupPref;
	engineIndex: () => number;
	theme: () => ThemePref;
	zoomPercent: () => number;
	showFullAddress: () => boolean;
	jsEnabled: () => boolean;
	canOpenDevtools: () => boolean;
	clearOnClose: () => boolean;
	trustedSites: () => Array<{ host: string; bytes: number }>;
	onSection: (s: SettingsSection) => void;
	onStartup: (s: StartupPref) => void;
	onCycleEngine: () => void;
	onTheme: (t: ThemePref) => void;
	onZoomDelta: (delta: number) => void;
	onToggleFullAddress: () => void;
	onToggleJs: () => void;
	onOpenDevtools: () => void;
	onToggleClearOnClose: () => void;
	onForgetSite: (host: string) => void;
}

export function Settings(props: SettingsProps) {
	const mod = props.hasMacControls ? "⌘" : "Ctrl";
	const engineName = () => SEARCH_ENGINES[props.engineIndex() % SEARCH_ENGINES.length]?.name ?? "DuckDuckGo";

	return (
		<div id="settings-view" class={styles.settings}>
			<div class={styles.snav}>
				<button
					class={props.section() === "general" ? `${styles.snavBtn} ${styles.snavBtnOn}` : styles.snavBtn}
					onClick={() => props.onSection("general")}
				>
					General
				</button>
				<button
					class={props.section() === "privacy" ? `${styles.snavBtn} ${styles.snavBtnOn}` : styles.snavBtn}
					onClick={() => props.onSection("privacy")}
				>
					Privacy
				</button>
				<button
					class={props.section() === "appearance" ? `${styles.snavBtn} ${styles.snavBtnOn}` : styles.snavBtn}
					onClick={() => props.onSection("appearance")}
				>
					Appearance
				</button>
				<button
					class={props.section() === "shortcuts" ? `${styles.snavBtn} ${styles.snavBtnOn}` : styles.snavBtn}
					onClick={() => props.onSection("shortcuts")}
				>
					Shortcuts
				</button>
			</div>

			<div class={styles.sbody}>
				<Show when={props.section() === "general"}>
					<div>
						<h2 class={styles.sHeading}>General</h2>

						<div class={styles.row}>
							<div class={styles.rowText}>
								<div class={styles.rowLabel}>Open at startup</div>
							</div>
							<div class={styles.seg}>
								<button
									class={props.startup() === "bookmarks" ? `${styles.segBtn} ${styles.segBtnOn}` : styles.segBtn}
									onClick={() => props.onStartup("bookmarks")}
								>
									Bookmarks
								</button>
								<button
									class={props.startup() === "last" ? `${styles.segBtn} ${styles.segBtnOn}` : styles.segBtn}
									onClick={() => props.onStartup("last")}
								>
									Last tabs
								</button>
							</div>
						</div>

						<div class={styles.row}>
							<div class={styles.rowText}>
								<div class={styles.rowLabel}>Search with</div>
							</div>
							<button class={styles.btn} onClick={props.onCycleEngine}>
								<span>{engineName()}</span>
								<UpDownIcon size={12} />
							</button>
						</div>

						<div class={styles.row}>
							<div class={styles.rowText}>
								<div class={styles.rowLabel}>Page zoom</div>
							</div>
							<div class={styles.step}>
								<button class={styles.stepBtn} aria-label="Zoom out" onClick={() => props.onZoomDelta(-10)}>
									<MinusIcon size={12} />
								</button>
								<span class={styles.stepVal}>{`${props.zoomPercent()}%`}</span>
								<button class={styles.stepBtn} aria-label="Zoom in" onClick={() => props.onZoomDelta(10)}>
									<PlusIcon size={12} />
								</button>
							</div>
						</div>

						<div class={styles.row}>
							<div class={styles.rowText}>
								<div class={styles.rowLabel}>Show full address</div>
								<div class={styles.rowSub}>Show the whole address, not just the site name.</div>
							</div>
							<button
								class={props.showFullAddress() ? `${styles.sw} ${styles.swOn}` : styles.sw}
								role="switch"
								aria-label="Show full address"
								onClick={props.onToggleFullAddress}
							>
								<span class={styles.swKnob} />
							</button>
						</div>

						<div class={styles.row}>
							<div class={styles.rowText}>
								<div class={styles.rowLabel}>JavaScript</div>
								<div class={styles.rowSub}>Allow pages to run scripts in the active tab.</div>
							</div>
							<button
								id="settings-js-toggle"
								class={props.jsEnabled() ? `${styles.sw} ${styles.swOn}` : styles.sw}
								role="switch"
								aria-label="JavaScript"
								onClick={props.onToggleJs}
							>
								<span class={styles.swKnob} />
							</button>
						</div>

						<div class={styles.row}>
							<div class={styles.rowText}>
								<div class={styles.rowLabel}>Developer Tools</div>
								<div class={styles.rowSub}>Inspect DOM, console, and network for the active tab.</div>
							</div>
							<button
								class={props.canOpenDevtools() ? styles.btn : `${styles.btn} ${styles.btnDisabled}`}
								onClick={props.onOpenDevtools}
							>
								Open DevTools
							</button>
						</div>
					</div>
				</Show>

				<Show when={props.section() === "privacy"}>
					<div>
						<h2 class={styles.sHeading}>Privacy</h2>

						<div class={styles.row}>
							<div class={styles.rowText}>
								<div class={styles.rowLabel}>Clear data when a site closes</div>
								<div class={styles.rowSub}>
									Sign-ins and site data are removed unless you keep them for that site.
								</div>
							</div>
							<button
								class={props.clearOnClose() ? `${styles.sw} ${styles.swOn}` : styles.sw}
								role="switch"
								aria-label="Clear data when a site closes"
								onClick={props.onToggleClearOnClose}
							>
								<span class={styles.swKnob} />
							</button>
						</div>

						<div class={styles.row}>
							<div class={styles.rowText}>
								<div class={styles.rowLabel}>Site isolation</div>
								<div class={styles.rowSub}>
									Each site runs in its own sandboxed process with partitioned storage.
								</div>
							</div>
							<button class={`${styles.sw} ${styles.swOn}`} role="switch" aria-label="Site isolation">
								<span class={styles.swKnob} />
							</button>
						</div>

						<h3 class={styles.sSubHeading}>Saved sites</h3>

						<Show
							when={props.trustedSites().length > 0}
							fallback={
								<div class={styles.sNone}>
									No saved sites. Every site clears its data when you close it.
								</div>
							}
						>
							<div>
								<For each={props.trustedSites}>
									{entry => (
										<div class={styles.srow}>
											<span class={styles.fav} style={`background:${favColor(entry().host)}`}>
												{favLetter(entry().host)}
											</span>
											<span class={styles.srowName}>{entry().host}</span>
											<span class={styles.srowSize}>{formatBytes(entry().bytes)}</span>
											<button
												class={`${styles.tbtn} ${styles.tbtnDanger}`}
												onClick={() => props.onForgetSite(entry().host)}
											>
												Forget
											</button>
										</div>
									)}
								</For>
							</div>
						</Show>
					</div>
				</Show>

				<Show when={props.section() === "appearance"}>
					<div>
						<h2 class={styles.sHeading}>Appearance</h2>

						<div class={styles.row}>
							<div class={styles.rowText}>
								<div class={styles.rowLabel}>Theme</div>
							</div>
							<div class={styles.seg}>
								<button
									class={props.theme() === "system" ? `${styles.segBtn} ${styles.segBtnOn}` : styles.segBtn}
									onClick={() => props.onTheme("system")}
								>
									System
								</button>
								<button
									class={props.theme() === "light" ? `${styles.segBtn} ${styles.segBtnOn}` : styles.segBtn}
									onClick={() => props.onTheme("light")}
								>
									Light
								</button>
								<button
									class={props.theme() === "dark" ? `${styles.segBtn} ${styles.segBtnOn}` : styles.segBtn}
									onClick={() => props.onTheme("dark")}
								>
									Dark
								</button>
							</div>
						</div>

						<div class={styles.row}>
							<div class={styles.rowText}>
								<div class={styles.rowLabel}>Page zoom</div>
							</div>
							<div class={styles.step}>
								<button class={styles.stepBtn} aria-label="Zoom out" onClick={() => props.onZoomDelta(-10)}>
									<MinusIcon size={12} />
								</button>
								<span class={styles.stepVal}>{`${props.zoomPercent()}%`}</span>
								<button class={styles.stepBtn} aria-label="Zoom in" onClick={() => props.onZoomDelta(10)}>
									<PlusIcon size={12} />
								</button>
							</div>
						</div>

						<div class={styles.row}>
							<div class={styles.rowText}>
								<div class={styles.rowLabel}>Show full address</div>
								<div class={styles.rowSub}>Show the whole address, not just the site name.</div>
							</div>
							<button
								class={props.showFullAddress() ? `${styles.sw} ${styles.swOn}` : styles.sw}
								role="switch"
								aria-label="Show full address"
								onClick={props.onToggleFullAddress}
							>
								<span class={styles.swKnob} />
							</button>
						</div>
					</div>
				</Show>

				<Show when={props.section() === "shortcuts"}>
					<div>
						<h2 class={styles.sHeading}>Shortcuts</h2>

						<div class={`${styles.row} ${styles.rowSlim}`}>
							<div class={styles.rowText}>Command bar</div>
							<div class={styles.keys}>
								<span class={styles.kbd}>{mod}</span>
								<span class={styles.kbd}>K</span>
							</div>
						</div>
						<div class={`${styles.row} ${styles.rowSlim}`}>
							<div class={styles.rowText}>New tab</div>
							<div class={styles.keys}>
								<span class={styles.kbd}>{mod}</span>
								<span class={styles.kbd}>T</span>
							</div>
						</div>
						<div class={`${styles.row} ${styles.rowSlim}`}>
							<div class={styles.rowText}>Close tab</div>
							<div class={styles.keys}>
								<span class={styles.kbd}>{mod}</span>
								<span class={styles.kbd}>W</span>
							</div>
						</div>
						<div class={`${styles.row} ${styles.rowSlim}`}>
							<div class={styles.rowText}>Address bar</div>
							<div class={styles.keys}>
								<span class={styles.kbd}>{mod}</span>
								<span class={styles.kbd}>L</span>
							</div>
						</div>
						<div class={`${styles.row} ${styles.rowSlim}`}>
							<div class={styles.rowText}>Reload page</div>
							<div class={styles.keys}>
								<span class={styles.kbd}>{mod}</span>
								<span class={styles.kbd}>R</span>
							</div>
						</div>
						<div class={`${styles.row} ${styles.rowSlim}`}>
							<div class={styles.rowText}>Bookmarks</div>
							<div class={styles.keys}>
								<span class={styles.kbd}>{mod}</span>
								<span class={styles.kbd}>B</span>
							</div>
						</div>
						<div class={`${styles.row} ${styles.rowSlim}`}>
							<div class={styles.rowText}>Add bookmark</div>
							<div class={styles.keys}>
								<span class={styles.kbd}>{mod}</span>
								<span class={styles.kbd}>D</span>
							</div>
						</div>
						<div class={`${styles.row} ${styles.rowSlim}`}>
							<div class={styles.rowText}>Settings</div>
							<div class={styles.keys}>
								<span class={styles.kbd}>{mod}</span>
								<span class={styles.kbd}>,</span>
							</div>
						</div>
						<div class={`${styles.row} ${styles.rowSlim}`}>
							<div class={styles.rowText}>Zoom in / out</div>
							<div class={styles.keys}>
								<span class={styles.kbd}>{mod}</span>
								<span class={styles.kbd}>+</span>
								<span class={styles.kbd}>-</span>
							</div>
						</div>
					</div>
				</Show>
			</div>
		</div>
	);
}
