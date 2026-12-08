package helder.engine.ui.controls;

import haxe.ds.IntMap;
import haxe.ds.ObjectMap;
import helder.engine.dom.Document;
import helder.engine.dom.ShadowRoot.StyleSheetData;

enum abstract ControlKind(Int) to Int {
	var Checkbox = 0;
	var Radio = 1;
	var Range = 2;
	var Button = 3;
	var Color = 4;
	var File = 5;
	var Text = 6;
	var Textarea = 7;
	var Select = 8;
	var Progress = 9;
	var Meter = 10;
	var Details = 11;
}

@:structInit
class PlatformPalette {
	public var accent:String;
	public var onAccent:String;
	public var surface:String;
	public var surfaceAlt:String;
	public var surfaceHover:String;
	public var surfaceActive:String;
	public var border:String;
	public var borderStrong:String;
	public var text:String;
	public var muted:String;
	public var track:String;
	public var focusRing:String;
	public var thumbBg:String;
	public var thumbBorder:String;
	public var thumbShadow:String;
	public var meterGood:String;
	public var meterWarn:String;
	public var meterBad:String;
	// ARGB packed ints for canvas/control helpers (TextControl selection, SelectControl popup/accent, CheckControl fallback)
	public var accentColor:Int;
	public var selectionColor:Int;
	public var borderColor:Int;
}

@:structInit
class PlatformMetrics {
	public var checkSize:Float;
	public var checkRadius:Float;
	public var checkBorder:Float;
	public var radioSize:Float;
	public var radioDot:Float;
	public var radioBorder:Float;
	public var radioRingOnly:Bool;
	public var rangeWidth:Float;
	public var rangeHeight:Float;
	public var trackHeight:Float;
	public var trackRadius:Float;
	public var thumbSize:Float;
	public var thumbRadius:Float;
	public var thumbBorderWidth:Float;
	public var thumbAccentFill:Bool;
	public var thumbInnerDot:Float;
	public var buttonRadius:Float;
	public var buttonPadV:Float;
	public var buttonPadH:Float;
	public var inputRadius:Float;
	public var inputPadV:Float;
	public var inputPadH:Float;
	public var inputBottomFocus:Bool;
	public var selectRadius:Float;
	public var popupRadius:Float;
	public var progressWidth:Float;
	public var progressHeight:Float;
	public var progressRadius:Float;
	public var meterWidth:Float;
	public var meterHeight:Float;
	public var meterRadius:Float;
	public var colorWidth:Float;
	public var colorHeight:Float;
	public var colorRadius:Float;
	public var fontFamily:String;
	public var fontSize:Float;
}

@:structInit
class PlatformTheme {
	public var light:PlatformPalette;
	public var dark:PlatformPalette;
	public var metrics:PlatformMetrics;
}

// Per-platform native form control styling (macOS Aqua/Sonoma, Windows Fluent/WinUI 3,
// Linux Adwaita/GTK4, iOS UIKit/SwiftUI, Android Material 3).
// Provides compile-time/runtime detection, global and per-document overrides for testing
// and headless/WASM targets, visual tokens, and shared immutable StyleSheetData instances
// cached once per (platform, controlKind, darkMode).
enum abstract ControlPlatform(Int) to Int {
	var MacOS = 0;
	var Windows = 1;
	var Linux = 2;
	var IOS = 3;
	var Android = 4;

	public static final ALL:Array<ControlPlatform> = [MacOS, Windows, Linux, IOS, Android];

	static var hasOverride = false;
	static var overrideValue:ControlPlatform = MacOS;
	static final docOverrides = new ObjectMap<Document, Int>();
	static final sheetCache = new IntMap<StyleSheetData>();
	static var themes:Null<Array<PlatformTheme>> = null;

	public static var current(get, set):ControlPlatform;

	static function get_current():ControlPlatform
		return hasOverride ? overrideValue : detect();

	static function set_current(p:ControlPlatform):ControlPlatform {
		hasOverride = true;
		overrideValue = p;
		return p;
	}

	// Clears any global platform override back to automatic target detection.
	public static function reset() {
		hasOverride = false;
	}

	// Automatic compile-time / runtime platform detection (100% wasm32-wasi portable).
	public static function detect():ControlPlatform {
		#if (helder.os == "ios")
		return IOS;
		#elseif (helder.os == "android")
		return Android;
		#elseif (helder.os == "windows")
		return Windows;
		#elseif (helder.os == "linux")
		return Linux;
		#elseif (helder.os == "macos")
		return MacOS;
		#elseif (target.name == "hxmc")
		if (hxmc.Platform.target() >= 9) return Android;
		return switch hxmc.Platform.os() {
			case hxmc.Platform.WINDOWS: Windows;
			case hxmc.Platform.LINUX: Linux;
			case hxmc.Platform.MACOS: hxmc.Platform.apple() > 0 ? IOS : MacOS;
			case _: MacOS;
		}
		#else
		return MacOS;
		#end
	}

	// Per-document platform override so tests and multi-platform previews can render
	// multiple platforms side by side in the same process.
	public static function setForDocument(doc:Document, platform:Null<ControlPlatform>) {
		if (platform == null) docOverrides.remove(doc) else docOverrides.set(doc, (platform : Int));
	}

	public static function forDocument(doc:Null<Document>):ControlPlatform {
		if (doc != null && docOverrides.exists(doc)) return cast docOverrides.get(doc);
		return current;
	}

	public static function name(p:ControlPlatform):String
		return switch p {
			case MacOS: "macos";
			case Windows: "windows";
			case Linux: "linux";
			case IOS: "ios";
			case Android: "android";
		}

	public static function theme(p:ControlPlatform):PlatformTheme {
		if (themes == null) themes = buildThemes();
		return themes[(p : Int)];
	}

	// Shared immutable StyleSheetData cached once per (platform, controlKind, darkMode).
	// darkMode == null (default) embeds both light rules and `@media (prefers-color-scheme: dark)`
	// in a single shared stylesheet; passing true/false caches an explicit dark or light variant.
	public static function sheet(platform:ControlPlatform, kind:ControlKind, ?darkMode:Bool):StyleSheetData {
		var mode = darkMode == null ? 0 : (darkMode ? 2 : 1);
		var key = ((platform : Int) << 8) | ((kind : Int) << 2) | mode;
		var cached = sheetCache.get(key);
		if (cached != null) return cached;
		var data = new StyleSheetData();
		data.replace(buildCss(platform, kind, darkMode));
		sheetCache.set(key, data);
		return data;
	}

	static function buildThemes():Array<PlatformTheme> {
		// 0: MacOS (Aqua / Sonoma)
		var mac:PlatformTheme = {
			light: {
				accent: "#0A84FF",
				onAccent: "#FFFFFF",
				surface: "#FFFFFF",
				surfaceAlt: "#F2F2F7",
				surfaceHover: "#E5E5EA",
				surfaceActive: "#D1D1D6",
				border: "#C7C7CC",
				borderStrong: "#8E8E93",
				text: "#1D1D1F",
				muted: "#8E8E93",
				track: "#E5E5EA",
				focusRing: "rgba(10, 132, 255, 0.45)",
				thumbBg: "#FFFFFF",
				thumbBorder: "#C7C7CC",
				thumbShadow: "0 1px 2px rgba(0, 0, 0, 0.2)",
				meterGood: "#34C759",
				meterWarn: "#FFCC00",
				meterBad: "#FF3B30",
				accentColor: 0xFF0A84FF,
				selectionColor: 0x4D0A84FF,
				borderColor: 0xFFC7C7CC
			},
			dark: {
				accent: "#0A84FF",
				onAccent: "#FFFFFF",
				surface: "#2C2C2E",
				surfaceAlt: "#3A3A3C",
				surfaceHover: "#48484A",
				surfaceActive: "#545458",
				border: "#545458",
				borderStrong: "#8E8E93",
				text: "#F5F5F7",
				muted: "#98989D",
				track: "#3A3A3C",
				focusRing: "rgba(10, 132, 255, 0.55)",
				thumbBg: "#E5E5EA",
				thumbBorder: "#636366",
				thumbShadow: "0 1px 3px rgba(0, 0, 0, 0.45)",
				meterGood: "#30D158",
				meterWarn: "#FFD60A",
				meterBad: "#FF453A",
				accentColor: 0xFF0A84FF,
				selectionColor: 0x660A84FF,
				borderColor: 0xFF545458
			},
			metrics: {
				checkSize: 14,
				checkRadius: 3.5,
				checkBorder: 1,
				radioSize: 14,
				radioDot: 5,
				radioBorder: 1,
				radioRingOnly: false,
				rangeWidth: 130,
				rangeHeight: 20,
				trackHeight: 4,
				trackRadius: 999,
				thumbSize: 16,
				thumbRadius: 999,
				thumbBorderWidth: 1,
				thumbAccentFill: false,
				thumbInnerDot: 0,
				buttonRadius: 5,
				buttonPadV: 3,
				buttonPadH: 10,
				inputRadius: 5,
				inputPadV: 3,
				inputPadH: 6,
				inputBottomFocus: false,
				selectRadius: 5,
				popupRadius: 6,
				progressWidth: 160,
				progressHeight: 6,
				progressRadius: 3,
				meterWidth: 80,
				meterHeight: 12,
				meterRadius: 3,
				colorWidth: 44,
				colorHeight: 23,
				colorRadius: 5,
				fontFamily: "system-ui, -apple-system, sans-serif",
				fontSize: 13
			}
		};

		// 1: Windows (Fluent / WinUI 3)
		var win:PlatformTheme = {
			light: {
				accent: "#0067C0",
				onAccent: "#FFFFFF",
				surface: "#FFFFFF",
				surfaceAlt: "#FBFBFB",
				surfaceHover: "#F3F3F3",
				surfaceActive: "#E5E5E5",
				border: "#8A8A8A",
				borderStrong: "#616161",
				text: "#1A1A1A",
				muted: "#5C5C5C",
				track: "#D6D6D6",
				focusRing: "#0067C0",
				thumbBg: "#FFFFFF",
				thumbBorder: "#CCCCCC",
				thumbShadow: "0 1px 2px rgba(0, 0, 0, 0.18)",
				meterGood: "#0F7B0F",
				meterWarn: "#9D5D00",
				meterBad: "#C42B1C",
				accentColor: 0xFF0067C0,
				selectionColor: 0x4D0067C0,
				borderColor: 0xFF8A8A8A
			},
			dark: {
				accent: "#4CC2FF",
				onAccent: "#000000",
				surface: "#2B2B2B",
				surfaceAlt: "#333333",
				surfaceHover: "#3D3D3D",
				surfaceActive: "#474747",
				border: "#6E6E6E",
				borderStrong: "#9A9A9A",
				text: "#FFFFFF",
				muted: "#C5C5C5",
				track: "#4D4D4D",
				focusRing: "#4CC2FF",
				thumbBg: "#454545",
				thumbBorder: "#666666",
				thumbShadow: "0 1px 3px rgba(0, 0, 0, 0.45)",
				meterGood: "#6CCB5F",
				meterWarn: "#FCE100",
				meterBad: "#FF99A4",
				accentColor: 0xFF4CC2FF,
				selectionColor: 0x664CC2FF,
				borderColor: 0xFF6E6E6E
			},
			metrics: {
				checkSize: 16,
				checkRadius: 3,
				checkBorder: 1,
				radioSize: 16,
				radioDot: 6,
				radioBorder: 1,
				radioRingOnly: false,
				rangeWidth: 130,
				rangeHeight: 22,
				trackHeight: 4,
				trackRadius: 2,
				thumbSize: 18,
				thumbRadius: 999,
				thumbBorderWidth: 1,
				thumbAccentFill: false,
				thumbInnerDot: 10,
				buttonRadius: 4,
				buttonPadV: 4,
				buttonPadH: 12,
				inputRadius: 4,
				inputPadV: 4,
				inputPadH: 8,
				inputBottomFocus: true,
				selectRadius: 4,
				popupRadius: 8,
				progressWidth: 160,
				progressHeight: 4,
				progressRadius: 2,
				meterWidth: 80,
				meterHeight: 12,
				meterRadius: 2,
				colorWidth: 44,
				colorHeight: 24,
				colorRadius: 4,
				fontFamily: "Segoe UI, system-ui, sans-serif",
				fontSize: 13.333
			}
		};

		// 2: Linux (Adwaita / GTK4)
		var linux:PlatformTheme = {
			light: {
				accent: "#3584E4",
				onAccent: "#FFFFFF",
				surface: "#FFFFFF",
				surfaceAlt: "#EBEBEB",
				surfaceHover: "#E0E0E0",
				surfaceActive: "#D0D0D0",
				border: "#BDBDBD",
				borderStrong: "#8A8A8A",
				text: "#2E3436",
				muted: "#77767B",
				track: "#DEDDDA",
				focusRing: "rgba(53, 132, 228, 0.5)",
				thumbBg: "#FFFFFF",
				thumbBorder: "#BDBDBD",
				thumbShadow: "0 1px 2px rgba(0, 0, 0, 0.16)",
				meterGood: "#2EC27E",
				meterWarn: "#E5A50A",
				meterBad: "#E01B24",
				accentColor: 0xFF3584E4,
				selectionColor: 0x4D3584E4,
				borderColor: 0xFFBDBDBD
			},
			dark: {
				accent: "#78AEED",
				onAccent: "#1E1E1E",
				surface: "#242424",
				surfaceAlt: "#383838",
				surfaceHover: "#424242",
				surfaceActive: "#4E4E4E",
				border: "#505050",
				borderStrong: "#7A7A7A",
				text: "#EEEEEC",
				muted: "#9A9996",
				track: "#454545",
				focusRing: "rgba(120, 174, 237, 0.55)",
				thumbBg: "#E6E6E6",
				thumbBorder: "#5E5E5E",
				thumbShadow: "0 1px 3px rgba(0, 0, 0, 0.4)",
				meterGood: "#57E389",
				meterWarn: "#F8E45C",
				meterBad: "#F66151",
				accentColor: 0xFF78AEED,
				selectionColor: 0x6678AEED,
				borderColor: 0xFF505050
			},
			metrics: {
				checkSize: 16,
				checkRadius: 4,
				checkBorder: 1,
				radioSize: 16,
				radioDot: 6,
				radioBorder: 1,
				radioRingOnly: false,
				rangeWidth: 130,
				rangeHeight: 22,
				trackHeight: 4,
				trackRadius: 2,
				thumbSize: 18,
				thumbRadius: 999,
				thumbBorderWidth: 1,
				thumbAccentFill: false,
				thumbInnerDot: 0,
				buttonRadius: 6,
				buttonPadV: 4,
				buttonPadH: 12,
				inputRadius: 6,
				inputPadV: 4,
				inputPadH: 8,
				inputBottomFocus: false,
				selectRadius: 6,
				popupRadius: 8,
				progressWidth: 160,
				progressHeight: 6,
				progressRadius: 3,
				meterWidth: 80,
				meterHeight: 12,
				meterRadius: 3,
				colorWidth: 44,
				colorHeight: 24,
				colorRadius: 6,
				fontFamily: "Cantarell, system-ui, sans-serif",
				fontSize: 13.333
			}
		};

		// 3: iOS (UIKit / SwiftUI)
		var ios:PlatformTheme = {
			light: {
				accent: "#007AFF",
				onAccent: "#FFFFFF",
				surface: "#FFFFFF",
				surfaceAlt: "#E5E5EA",
				surfaceHover: "#D8D8DF",
				surfaceActive: "#C7C7CC",
				border: "#C6C6C8",
				borderStrong: "#8E8E93",
				text: "#000000",
				muted: "#8E8E93",
				track: "#E5E5EA",
				focusRing: "rgba(0, 122, 255, 0.4)",
				thumbBg: "#FFFFFF",
				thumbBorder: "#D1D1D6",
				thumbShadow: "0 2px 6px rgba(0, 0, 0, 0.22)",
				meterGood: "#34C759",
				meterWarn: "#FF9500",
				meterBad: "#FF3B30",
				accentColor: 0xFF007AFF,
				selectionColor: 0x4D007AFF,
				borderColor: 0xFFC6C6C8
			},
			dark: {
				accent: "#0A84FF",
				onAccent: "#FFFFFF",
				surface: "#1C1C1E",
				surfaceAlt: "#2C2C2E",
				surfaceHover: "#3A3A3C",
				surfaceActive: "#48484A",
				border: "#38383A",
				borderStrong: "#636366",
				text: "#FFFFFF",
				muted: "#8E8E93",
				track: "#38383A",
				focusRing: "rgba(10, 132, 255, 0.5)",
				thumbBg: "#FFFFFF",
				thumbBorder: "#48484A",
				thumbShadow: "0 2px 6px rgba(0, 0, 0, 0.45)",
				meterGood: "#30D158",
				meterWarn: "#FF9F0A",
				meterBad: "#FF453A",
				accentColor: 0xFF0A84FF,
				selectionColor: 0x660A84FF,
				borderColor: 0xFF38383A
			},
			metrics: {
				checkSize: 20,
				checkRadius: 6,
				checkBorder: 1.5,
				radioSize: 20,
				radioDot: 8,
				radioBorder: 1.5,
				radioRingOnly: false,
				rangeWidth: 160,
				rangeHeight: 28,
				trackHeight: 4,
				trackRadius: 999,
				thumbSize: 24,
				thumbRadius: 999,
				thumbBorderWidth: 0.5,
				thumbAccentFill: false,
				thumbInnerDot: 0,
				buttonRadius: 10,
				buttonPadV: 6,
				buttonPadH: 14,
				inputRadius: 10,
				inputPadV: 6,
				inputPadH: 10,
				inputBottomFocus: false,
				selectRadius: 10,
				popupRadius: 12,
				progressWidth: 160,
				progressHeight: 4,
				progressRadius: 999,
				meterWidth: 96,
				meterHeight: 12,
				meterRadius: 999,
				colorWidth: 48,
				colorHeight: 28,
				colorRadius: 10,
				fontFamily: "-apple-system, system-ui, sans-serif",
				fontSize: 15
			}
		};

		// 4: Android (Material 3)
		var android:PlatformTheme = {
			light: {
				accent: "#6750A4",
				onAccent: "#FFFFFF",
				surface: "#FEF7FF",
				surfaceAlt: "#EADDFF",
				surfaceHover: "#DDD0F5",
				surfaceActive: "#D0BCFF",
				border: "#79747E",
				borderStrong: "#49454F",
				text: "#1D1B20",
				muted: "#49454F",
				track: "#E6E0E9",
				focusRing: "rgba(103, 80, 164, 0.4)",
				thumbBg: "#6750A4",
				thumbBorder: "#6750A4",
				thumbShadow: "0 2px 4px rgba(0, 0, 0, 0.25)",
				meterGood: "#146C2E",
				meterWarn: "#B06000",
				meterBad: "#B3261E",
				accentColor: 0xFF6750A4,
				selectionColor: 0x4D6750A4,
				borderColor: 0xFF79747E
			},
			dark: {
				accent: "#D0BCFF",
				onAccent: "#381E72",
				surface: "#141218",
				surfaceAlt: "#4F378B",
				surfaceHover: "#5B439A",
				surfaceActive: "#6750A4",
				border: "#938F99",
				borderStrong: "#CAC4D0",
				text: "#E6E0E9",
				muted: "#CAC4D0",
				track: "#49454F",
				focusRing: "rgba(208, 188, 255, 0.5)",
				thumbBg: "#D0BCFF",
				thumbBorder: "#D0BCFF",
				thumbShadow: "0 2px 5px rgba(0, 0, 0, 0.5)",
				meterGood: "#6DD58C",
				meterWarn: "#FFB951",
				meterBad: "#F2B8B5",
				accentColor: 0xFFD0BCFF,
				selectionColor: 0x66D0BCFF,
				borderColor: 0xFF938F99
			},
			metrics: {
				checkSize: 18,
				checkRadius: 2,
				checkBorder: 2,
				radioSize: 18,
				radioDot: 8,
				radioBorder: 2,
				radioRingOnly: true,
				rangeWidth: 160,
				rangeHeight: 26,
				trackHeight: 6,
				trackRadius: 999,
				thumbSize: 20,
				thumbRadius: 999,
				thumbBorderWidth: 0,
				thumbAccentFill: true,
				thumbInnerDot: 0,
				buttonRadius: 999,
				buttonPadV: 6,
				buttonPadH: 16,
				inputRadius: 4,
				inputPadV: 6,
				inputPadH: 10,
				inputBottomFocus: false,
				selectRadius: 4,
				popupRadius: 8,
				progressWidth: 160,
				progressHeight: 6,
				progressRadius: 999,
				meterWidth: 96,
				meterHeight: 10,
				meterRadius: 999,
				colorWidth: 48,
				colorHeight: 28,
				colorRadius: 8,
				fontFamily: "Roboto, system-ui, sans-serif",
				fontSize: 14
			}
		};

		return [mac, win, linux, ios, android];
	}

	// The controls of any page: dark where their own color-scheme is, not where the user prefers dark (the
	// page may have none). Set before the first is made.
	public static var schemes = false;

	static function both(a:PlatformPalette, b:PlatformPalette):PlatformPalette {
		inline function of(l:String, d:String):String
			return l == d ? l : 'light-dark($l, $d)';
		return {
			accent: of(a.accent, b.accent),
			onAccent: of(a.onAccent, b.onAccent),
			surface: of(a.surface, b.surface),
			surfaceAlt: of(a.surfaceAlt, b.surfaceAlt),
			surfaceHover: of(a.surfaceHover, b.surfaceHover),
			surfaceActive: of(a.surfaceActive, b.surfaceActive),
			border: of(a.border, b.border),
			borderStrong: of(a.borderStrong, b.borderStrong),
			text: of(a.text, b.text),
			muted: of(a.muted, b.muted),
			track: of(a.track, b.track),
			focusRing: of(a.focusRing, b.focusRing),
			thumbBg: of(a.thumbBg, b.thumbBg),
			thumbBorder: of(a.thumbBorder, b.thumbBorder),
			meterGood: of(a.meterGood, b.meterGood),
			meterWarn: of(a.meterWarn, b.meterWarn),
			meterBad: of(a.meterBad, b.meterBad),
			thumbShadow: a.thumbShadow,
			accentColor: a.accentColor,
			selectionColor: a.selectionColor,
			borderColor: a.borderColor
		};
	}

	static function buildCss(platform:ControlPlatform, kind:ControlKind, darkMode:Null<Bool>):String {
		var t = theme(platform);
		var m = t.metrics;
		var basePal = darkMode == true ? t.dark : t.light;
		if (schemes && darkMode == null) {
			var p = both(t.light, t.dark);
			return filled(cssForKind(kind, p, m), p, m);
		}
		var base = filled(cssForKind(kind, basePal, m), basePal, m);
		if (darkMode != null) return base;
		var darkOverrides = filled(darkCssForKind(kind, t.dark, m), t.dark, m);
		if (darkOverrides == "") return base;
		return base + "\n@media (prefers-color-scheme: dark) {\n" + darkOverrides + "\n}";
	}

	// (a sheet's {p.accent} and {m.fontSize}: the palette's and the metrics' values)
	static function filled(css:String, p:PlatformPalette, m:PlatformMetrics):String {
		var out = new StringBuf(), at = 0;
		while (true) {
			var i = css.indexOf("{", at);
			if (i < 0) break;
			var from = css.charAt(i + 1);
			if (css.charAt(i + 2) != ".") {
				out.addSub(css, at, i + 1 - at);
				at = i + 1;
				continue;
			}
			var end = css.indexOf("}", i), name = css.substring(i + 3, end);
			out.addSub(css, at, i - at);
			out.add(Std.string(from == "p" ? Reflect.field(p, name) : Reflect.field(m, name)));
			at = end + 1;
		}
		out.addSub(css, at);
		return out.toString();
	}

	static function cssForKind(kind:ControlKind, p:PlatformPalette, m:PlatformMetrics):String {
		var appearanceReset = '.ua-root[data-appearance="none"] { display: none; }\n';
		return switch kind {
			case Checkbox:
				':host { display: inline-block; width: {m.checkSize}px; height: {m.checkSize}px; margin: 3px 3px 3px 4px; padding: 0; border: none; background-color: transparent; vertical-align: middle; box-sizing: border-box; cursor: default; }\n'
				+ ':host(:disabled) { opacity: 0.45; }\n'
				+ '.ua-root { width: 100%; height: 100%; display: flex; align-items: center; justify-content: center; box-sizing: border-box; }\n'
				+ appearanceReset
				+ '.ua-box { width: 100%; height: 100%; box-sizing: border-box; display: flex; align-items: center; justify-content: center; border-radius: {m.checkRadius}px; border: {m.checkBorder}px solid {p.border}; background-color: {p.surface}; }\n'
				+ ':host(:checked) .ua-box, :host(:indeterminate) .ua-box { background-color: var(--ua-accent, {p.accent}); border-color: var(--ua-accent, {p.accent}); }\n'
				+ ':host(:focus-visible) .ua-box, :host(:focus) .ua-box { outline: 2px solid {p.focusRing}; outline-offset: 1px; }\n'
				+ '.ua-check { display: none; width: 32%; height: 58%; border-right: 2px solid {p.onAccent}; border-bottom: 2px solid {p.onAccent}; transform: rotate(45deg); margin-top: -12%; box-sizing: border-box; }\n'
				+ ':host(:checked:not(:indeterminate)) .ua-check { display: block; }\n'
				+ '.ua-dash { display: none; width: 58%; height: 2px; border-radius: 1px; background-color: {p.onAccent}; }\n'
				+ ':host(:indeterminate) .ua-dash { display: block; }\n';

			case Radio:
				var checkedBox = m.radioRingOnly
					? 'background-color: transparent; border-color: var(--ua-accent, {p.accent});'
					: 'background-color: var(--ua-accent, {p.accent}); border-color: var(--ua-accent, {p.accent});';
				var dotColor = m.radioRingOnly ? 'var(--ua-accent, {p.accent})' : p.onAccent;
				':host { display: inline-block; width: {m.radioSize}px; height: {m.radioSize}px; margin: 3px 3px 3px 4px; padding: 0; border: none; background-color: transparent; vertical-align: middle; box-sizing: border-box; cursor: default; }\n'
				+ ':host(:disabled) { opacity: 0.45; }\n'
				+ '.ua-root { width: 100%; height: 100%; display: flex; align-items: center; justify-content: center; box-sizing: border-box; }\n'
				+ appearanceReset
				+ '.ua-box { width: 100%; height: 100%; box-sizing: border-box; display: flex; align-items: center; justify-content: center; border-radius: 50%; border: {m.radioBorder}px solid {p.border}; background-color: {p.surface}; }\n'
				+ ':host(:checked) .ua-box { $checkedBox }\n'
				+ ':host(:focus-visible) .ua-box, :host(:focus) .ua-box { outline: 2px solid {p.focusRing}; outline-offset: 1px; }\n'
				+ '.ua-dot { display: none; width: {m.radioDot}px; height: {m.radioDot}px; border-radius: 50%; background-color: $dotColor; }\n'
				+ ':host(:checked) .ua-dot { display: block; }\n';

			case Range:
				var thumbBg = m.thumbAccentFill ? 'var(--ua-accent, {p.accent})' : p.thumbBg;
				var thumbBorder = m.thumbBorderWidth > 0 ? '{m.thumbBorderWidth}px solid {p.thumbBorder}' : 'none';
				var innerDotCss = m.thumbInnerDot > 0
					? '.ua-thumb-inner { display: block; width: {m.thumbInnerDot}px; height: {m.thumbInnerDot}px; border-radius: 50%; background-color: var(--ua-accent, {p.accent}); }\n'
					: '.ua-thumb-inner { display: none; }\n';
				':host { display: inline-block; width: {m.rangeWidth}px; height: {m.rangeHeight}px; margin: 2px; padding: 0; border: none; background-color: transparent; vertical-align: middle; box-sizing: border-box; cursor: default; user-select: none; }\n'
				+ ':host(:disabled) { opacity: 0.45; }\n'
				+ '.ua-root { position: relative; width: 100%; height: 100%; display: flex; align-items: center; box-sizing: border-box; }\n'
				+ appearanceReset
				+ '.ua-track { position: relative; width: 100%; height: {m.trackHeight}px; border-radius: {m.trackRadius}px; background-color: {p.track}; overflow: hidden; }\n'
				+ '.ua-fill { position: absolute; left: 0; top: 0; height: 100%; width: 50%; background-color: var(--ua-accent, {p.accent}); border-radius: {m.trackRadius}px; }\n'
				+ '.ua-thumb { position: absolute; top: 50%; left: 50%; width: {m.thumbSize}px; height: {m.thumbSize}px; border-radius: {m.thumbRadius}px; background-color: $thumbBg; border: $thumbBorder; box-shadow: {p.thumbShadow}; transform: translate(-50%, -50%); display: flex; align-items: center; justify-content: center; box-sizing: border-box; }\n'
				+ innerDotCss
				+ ':host(:focus-visible) .ua-thumb, :host(:focus) .ua-thumb { outline: 2px solid {p.focusRing}; outline-offset: 1px; }\n';

			case Button:
				':host { display: inline-block; text-align: center; font-weight: 400; font-style: normal; letter-spacing: normal; word-spacing: normal; text-transform: none; text-indent: 0; text-shadow: none; width: auto; padding: {m.buttonPadV}px {m.buttonPadH}px; border: 1px solid {p.border}; border-radius: {m.buttonRadius}px; background-color: {p.surfaceAlt}; color: {p.text}; font-family: {m.fontFamily}; font-size: {m.fontSize}px; line-height: 1.2; box-sizing: border-box; cursor: default; user-select: none; }\n'
				+ ':host(:hover) { background-color: {p.surfaceHover}; }\n'
				+ ':host(:active) { background-color: {p.surfaceActive}; }\n'
				+ ':host(:disabled) { opacity: 0.45; }\n'
				+ ':host(:focus-visible), :host(:focus) { outline: 2px solid {p.focusRing}; outline-offset: 1px; }\n'
				+ '.ua-root, .ua-label { display: inline; white-space: pre; }\n';

			case Color:
				':host { display: inline-block; width: {m.colorWidth}px; height: {m.colorHeight}px; padding: 3px; border: 1px solid {p.border}; border-radius: {m.colorRadius}px; background-color: {p.surfaceAlt}; box-sizing: border-box; vertical-align: middle; cursor: default; }\n'
				+ ':host(:disabled) { opacity: 0.45; }\n'
				+ ':host(:focus-visible), :host(:focus) { outline: 2px solid {p.focusRing}; outline-offset: 1px; }\n'
				+ '.ua-root { width: 100%; height: 100%; box-sizing: border-box; display: flex; }\n'
				+ appearanceReset
				+ '.ua-swatch { width: 100%; height: 100%; border-radius: ${Math.max(1, m.colorRadius - 2)}px; background-color: #000000; border: 1px solid rgba(0, 0, 0, 0.12); box-sizing: border-box; }\n';

			case File:
				':host { display: inline-flex; align-items: center; width: auto; padding: 0; border: none; background-color: transparent; color: {p.text}; font-family: {m.fontFamily}; font-size: {m.fontSize}px; vertical-align: middle; box-sizing: border-box; }\n'
				+ ':host(:disabled) { opacity: 0.45; }\n'
				+ '.ua-root { display: inline-flex; align-items: center; gap: 6px; }\n'
				+ '.ua-file-btn { display: inline-flex; align-items: center; padding: {m.buttonPadV}px {m.buttonPadH}px; border: 1px solid {p.border}; border-radius: {m.buttonRadius}px; background-color: {p.surfaceAlt}; color: {p.text}; cursor: default; user-select: none; white-space: nowrap; }\n'
				+ ':host(:focus-visible) .ua-file-btn, :host(:focus) .ua-file-btn { outline: 2px solid {p.focusRing}; outline-offset: 1px; }\n'
				+ '.ua-file-name { display: inline-block; color: {p.muted}; white-space: nowrap; }\n';

			case Text:
				var focusCss = m.inputBottomFocus
					? ':host(:focus) { outline: none; border-bottom-width: 2px; border-bottom-color: var(--ua-accent, {p.accent}); }\n'
					: ':host(:focus) { outline: 2px solid {p.focusRing}; outline-offset: -1px; border-color: var(--ua-accent, {p.accent}); }\n';
				':host { display: inline-block; width: 150px; padding: {m.inputPadV}px {m.inputPadH}px; border: 1px solid {p.border}; border-radius: {m.inputRadius}px; background-color: {p.surface}; color: {p.text}; font-family: {m.fontFamily}; font-size: {m.fontSize}px; box-sizing: border-box; }\n'
				+ focusCss
				+ ':host(:disabled) { opacity: 0.45; background-color: {p.surfaceAlt}; }\n';

			case Textarea:
				var focusCss = m.inputBottomFocus
					? ':host(:focus) { outline: none; border-bottom-width: 2px; border-bottom-color: var(--ua-accent, {p.accent}); }\n'
					: ':host(:focus) { outline: 2px solid {p.focusRing}; outline-offset: -1px; border-color: var(--ua-accent, {p.accent}); }\n';
				':host { display: inline-block; width: 180px; height: 42px; padding: {m.inputPadV}px {m.inputPadH}px; border: 1px solid {p.border}; border-radius: {m.inputRadius}px; background-color: {p.surface}; color: {p.text}; font-family: monospace; font-size: {m.fontSize}px; box-sizing: border-box; }\n'
				+ focusCss
				+ ':host(:disabled) { opacity: 0.45; background-color: {p.surfaceAlt}; }\n';

			case Select:
				':host { display: inline-block; width: auto; padding: {m.buttonPadV}px {m.buttonPadH}px; border: 1px solid {p.border}; border-radius: {m.selectRadius}px; background-color: {p.surfaceAlt}; color: {p.text}; font-family: {m.fontFamily}; font-size: {m.fontSize}px; box-sizing: border-box; }\n'
				+ ':host(:hover) { background-color: {p.surfaceHover}; }\n'
				+ ':host(:focus-visible), :host(:focus) { outline: 2px solid {p.focusRing}; outline-offset: 1px; }\n'
				+ ':host(:disabled) { opacity: 0.45; }\n';

			case Progress:
				':host { display: inline-block; width: {m.progressWidth}px; height: {m.progressHeight}px; vertical-align: middle; box-sizing: border-box; }\n'
				+ '.ua-root { width: 100%; height: 100%; display: flex; align-items: center; }\n'
				+ appearanceReset
				+ '.ua-track { position: relative; width: 100%; height: 100%; border-radius: {m.progressRadius}px; background-color: {p.track}; overflow: hidden; }\n'
				+ '.ua-bar { height: 100%; width: 0%; border-radius: {m.progressRadius}px; background-color: var(--ua-accent, {p.accent}); }\n'
				+ ':host(:indeterminate) .ua-bar { width: 35%; margin-left: 32%; }\n';

			case Meter:
				':host { display: inline-block; width: {m.meterWidth}px; height: {m.meterHeight}px; vertical-align: middle; box-sizing: border-box; }\n'
				+ '.ua-root { width: 100%; height: 100%; display: flex; align-items: center; }\n'
				+ appearanceReset
				+ '.ua-track { position: relative; width: 100%; height: 100%; border-radius: {m.meterRadius}px; background-color: {p.track}; border: 1px solid {p.border}; overflow: hidden; box-sizing: border-box; }\n'
				+ '.ua-bar { height: 100%; width: 0%; border-radius: {m.meterRadius}px; background-color: {p.meterGood}; }\n'
				+ '.ua-bar[data-meter-state="optimum"] { background-color: {p.meterGood}; }\n'
				+ '.ua-bar[data-meter-state="suboptimum"] { background-color: {p.meterWarn}; }\n'
				+ '.ua-bar[data-meter-state="even-less-good"] { background-color: {p.meterBad}; }\n';

			case Details:
				':host { display: block; }\n'
				+ 'summary.ua-default-summary { display: list-item; list-style: disclosure-closed inside; cursor: default; font-family: {m.fontFamily}; color: {p.text}; }\n'
				+ ':host([open]) summary.ua-default-summary { list-style-type: disclosure-open; }\n'
				+ '::slotted(summary) { cursor: default; }\n'
				+ '.ua-details-content { display: block; }\n'
				+ ':host(:not([open])) .ua-details-content { display: none; }\n';
		}
	}

	static function darkCssForKind(kind:ControlKind, p:PlatformPalette, m:PlatformMetrics):String {
		return switch kind {
			case Checkbox:
				'.ua-box { border-color: {p.border}; background-color: {p.surface}; }\n'
				+ ':host(:checked) .ua-box, :host(:indeterminate) .ua-box { background-color: var(--ua-accent, {p.accent}); border-color: var(--ua-accent, {p.accent}); }\n'
				+ ':host(:focus-visible) .ua-box, :host(:focus) .ua-box { outline-color: {p.focusRing}; }\n'
				+ '.ua-check { border-right-color: {p.onAccent}; border-bottom-color: {p.onAccent}; }\n'
				+ '.ua-dash { background-color: {p.onAccent}; }\n';

			case Radio:
				var checkedBox = m.radioRingOnly
					? 'background-color: transparent; border-color: var(--ua-accent, {p.accent});'
					: 'background-color: var(--ua-accent, {p.accent}); border-color: var(--ua-accent, {p.accent});';
				var dotColor = m.radioRingOnly ? 'var(--ua-accent, {p.accent})' : p.onAccent;
				'.ua-box { border-color: {p.border}; background-color: {p.surface}; }\n'
				+ ':host(:checked) .ua-box { $checkedBox }\n'
				+ ':host(:focus-visible) .ua-box, :host(:focus) .ua-box { outline-color: {p.focusRing}; }\n'
				+ '.ua-dot { background-color: $dotColor; }\n';

			case Range:
				var thumbBg = m.thumbAccentFill ? 'var(--ua-accent, {p.accent})' : p.thumbBg;
				var innerDot = m.thumbInnerDot > 0 ? '.ua-thumb-inner { background-color: var(--ua-accent, {p.accent}); }\n' : '';
				'.ua-track { background-color: {p.track}; }\n'
				+ '.ua-fill { background-color: var(--ua-accent, {p.accent}); }\n'
				+ '.ua-thumb { background-color: $thumbBg; border-color: {p.thumbBorder}; box-shadow: {p.thumbShadow}; }\n'
				+ innerDot
				+ ':host(:focus-visible) .ua-thumb, :host(:focus) .ua-thumb { outline-color: {p.focusRing}; }\n';

			case Button:
				':host { border-color: {p.border}; background-color: {p.surfaceAlt}; color: {p.text}; }\n'
				+ ':host(:hover) { background-color: {p.surfaceHover}; }\n'
				+ ':host(:active) { background-color: {p.surfaceActive}; }\n'
				+ ':host(:focus-visible), :host(:focus) { outline-color: {p.focusRing}; }\n';

			case Color:
				':host { border-color: {p.border}; background-color: {p.surfaceAlt}; }\n'
				+ ':host(:focus-visible), :host(:focus) { outline-color: {p.focusRing}; }\n';

			case File:
				':host { color: {p.text}; }\n'
				+ '.ua-file-btn { border-color: {p.border}; background-color: {p.surfaceAlt}; color: {p.text}; }\n'
				+ ':host(:focus-visible) .ua-file-btn, :host(:focus) .ua-file-btn { outline-color: {p.focusRing}; }\n'
				+ '.ua-file-name { color: {p.muted}; }\n';

			case Text | Textarea:
				var focusCss = m.inputBottomFocus
					? ':host(:focus) { border-bottom-color: var(--ua-accent, {p.accent}); }\n'
					: ':host(:focus) { outline-color: {p.focusRing}; border-color: var(--ua-accent, {p.accent}); }\n';
				':host { border-color: {p.border}; background-color: {p.surface}; color: {p.text}; }\n'
				+ focusCss
				+ ':host(:disabled) { background-color: {p.surfaceAlt}; }\n';

			case Select:
				':host { border-color: {p.border}; background-color: {p.surfaceAlt}; color: {p.text}; }\n'
				+ ':host(:hover) { background-color: {p.surfaceHover}; }\n'
				+ ':host(:focus-visible), :host(:focus) { outline-color: {p.focusRing}; }\n';

			case Progress:
				'.ua-track { background-color: {p.track}; }\n'
				+ '.ua-bar { background-color: var(--ua-accent, {p.accent}); }\n';

			case Meter:
				'.ua-track { background-color: {p.track}; border-color: {p.border}; }\n'
				+ '.ua-bar { background-color: {p.meterGood}; }\n'
				+ '.ua-bar[data-meter-state="optimum"] { background-color: {p.meterGood}; }\n'
				+ '.ua-bar[data-meter-state="suboptimum"] { background-color: {p.meterWarn}; }\n'
				+ '.ua-bar[data-meter-state="even-less-good"] { background-color: {p.meterBad}; }\n';

			case Details:
				'summary.ua-default-summary { color: {p.text}; }\n';
		}
	}
}
