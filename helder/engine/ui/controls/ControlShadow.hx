package helder.engine.ui.controls;

import helder.engine.css.CssStyles;
import helder.engine.dom.Document;
import helder.engine.dom.Element;
import helder.engine.dom.Event;
import helder.engine.dom.HTMLInputElement;
import helder.engine.dom.HTMLSelectElement;
import helder.engine.dom.HTMLTextAreaElement;
import helder.engine.dom.HtmlActivation;
import helder.engine.dom.InputEvent;
import helder.engine.dom.KeyboardEvent;
import helder.engine.dom.MouseEvent;
import helder.engine.dom.MutationObserver;
import helder.engine.dom.Node;
import helder.engine.dom.PointerEvent;
import helder.engine.dom.ShadowRoot;
import helder.engine.dom.Slots;
import helder.engine.ui.box.DomInput;
import helder.engine.ui.box.ReplacedContent;
import helder.engine.ui.controls.ControlPlatform.ControlKind;

using StringTools;

// Manages the internal user-agent Shadow DOM tree, shared platform stylesheet,
// reactive state synchronization, and user interaction (keyboard + pointer) for
// an HTML form control (<input>, <textarea>, <select>, <button>, <progress>,
// <meter>, <details>).
//
// All UA shadow roots are closed with `isUserAgent = true`, so `el.shadowRoot`
// remains null to author JS, light DOM is untouched, and BoxTree renders them
// natively via the flat tree.
class ControlShadow {
	public final host:Element;
	public final shadow:ShadowRoot;
	public var platform(default, null):ControlPlatform;
	public var kind(default, null):Null<ControlKind> = null;
	public var darkMode(default, null):Null<Bool> = null;

	// Internal shadow elements (never exposed to author DOM)
	var rootEl:Null<Element> = null;
	var primaryEl:Null<Element> = null;
	var secondaryEl:Null<Element> = null;
	var summarySlot:Null<Element> = null;
	var contentSlot:Null<Element> = null;

	// Range drag state
	var dragging = false;
	var dragStartValue = "";

	// Optional file display label (settable by hosts/tests for <input type=file>)
	var fileName:Null<String> = null;

	// Observer for plain Elements (<progress>, <meter>, <details>)
	var observer:Null<MutationObserver> = null;

	// Guard against re-entrant sync
	var syncing = false;
	var listenersBound = false;

	public static function of(el:Null<Element>):Null<ControlShadow>
		return el?.userAgentShadow()?.control;

	public static function isControlElement(el:Element):Bool {
		if (el.namespaceURI != "http://www.w3.org/1999/xhtml") return false;
		return switch el.localName {
			case "input" | "textarea" | "select" | "button" | "progress" | "meter" | "details": true;
			case _: false;
		}
	}

	public static function attach(el:Element, ?platform:ControlPlatform, ?darkMode:Bool):Null<ControlShadow> {
		if (!isControlElement(el)) return null;
		var existing = of(el);
		var p = platform ?? ControlPlatform.forDocument(el.ownerDocument);
		if (existing != null) {
			if (existing.platform != p || existing.darkMode != darkMode) existing.setTheme(p, darkMode);
			existing.sync();
			return existing;
		}
		// If the element already has a non-UA shadow root, leave it alone.
		var ua = el.userAgentShadow();
		if (ua == null && el.shadowRoot != null) return null;
		var ctrl = new ControlShadow(el, p, darkMode, ua);
		ctrl.shadow.control = ctrl;
		return ctrl;
	}

	function new(el:Element, platform:ControlPlatform, darkMode:Null<Bool>, existingUa:Null<ShadowRoot>) {
		this.host = el;
		this.platform = platform;
		this.darkMode = darkMode;
		var isDetails = el.localName == "details";
		this.shadow = existingUa ?? el.attachUserAgentShadow(false, isDetails ? "manual" : "named");
		HtmlActivation.use();
		bindHooks();
		rebuildKind(kindForHost());
	}

	public function setTheme(platform:ControlPlatform, ?darkMode:Bool) {
		this.platform = platform;
		this.darkMode = darkMode;
		applySheet();
		sync();
	}

	public function setFileName(name:Null<String>) {
		fileName = name;
		if (kind == File) syncFile();
	}

	function kindForHost():Null<ControlKind> {
		return switch host.localName {
			case "input":
				var inp:HTMLInputElement = cast host;
				switch inp.type {
					case "checkbox": Checkbox;
					case "radio": Radio;
					case "range": Range;
					case "button" | "submit" | "reset": Button;
					case "color": Color;
					case "file": File;
					case "hidden": null;
					case _: Text;
				}
			case "textarea": Textarea;
			case "select": Select;
			case "button": Button;
			case "progress": Progress;
			case "meter": Meter;
			case "details": Details;
			case _: null;
		}
	}

	function bindHooks() {
		if (listenersBound) return;
		listenersBound = true;

		if (Std.isOfType(host, HTMLInputElement)) {
			var inp:HTMLInputElement = cast host;
			var prevAttr = inp.onAttrChange;
			inp.onAttrChange = (name, old, val) -> {
				if (prevAttr != null) prevAttr(name, old, val);
				if (name == "type") {
					var nextKind = kindForHost();
					if (nextKind != kind) rebuildKind(nextKind) else sync();
				} else {
					sync();
				}
			};
			bindShownInput(inp);

			// Pointer focus & range dragging on shadow root and host
			shadow.addEventListener("pointerdown", onPointerDown);
			shadow.addEventListener("pointermove", onPointerMove);
			shadow.addEventListener("pointerup", onPointerUp);
			shadow.addEventListener("pointercancel", onPointerUp);
			host.addEventListener("pointerdown", onHostPointerDown);
			host.addEventListener("pointermove", onPointerMove);
			host.addEventListener("pointerup", onPointerUp);
			host.addEventListener("pointercancel", onPointerUp);
			host.addEventListener("keydown", onInputKeyDown);
		} else if (Std.isOfType(host, HTMLTextAreaElement)) {
			var ta:HTMLTextAreaElement = cast host;
			var prevAttr = ta.onAttrChange;
			ta.onAttrChange = (name, old, val) -> {
				if (prevAttr != null) prevAttr(name, old, val);
				syncInlineStyles();
			};
		} else if (Std.isOfType(host, HTMLSelectElement)) {
			var sel:HTMLSelectElement = cast host;
			var prevAttr = sel.onAttrChange;
			sel.onAttrChange = (name, old, val) -> {
				if (prevAttr != null) prevAttr(name, old, val);
				if (name == "multiple") syncSelectReplaced();
				syncInlineStyles();
			};
		} else if (host.localName == "progress" || host.localName == "meter") {
			observer = new MutationObserver((_, _) -> sync());
			observer.observe(host, {
				attributes: true,
				attributeFilter: host.localName == "progress" ? ["value", "max", "style"] : ["value", "min", "max", "low", "high", "optimum", "style"]
			});
		} else if (host.localName == "details") {
			observer = new MutationObserver((_, _) -> syncDetails());
			observer.observe(host, {childList: true, attributes: true, attributeFilter: ["open", "style"]});
		}
	}

	function bindShownInput(inp:HTMLInputElement) {
		var prevShown = inp.shown;
		inp.shown = () -> {
			if (prevShown != null) prevShown();
			if (!syncing) sync();
		};
	}

	function applySheet() {
		if (kind == null) {
			shadow.adoptedStyleSheets = [];
		} else {
			shadow.adoptedStyleSheets = [ControlPlatform.sheet(platform, kind, darkMode)];
		}
	}

	function clearShadow() {
		while (shadow.firstChild != null) shadow.removeChild(shadow.firstChild);
		rootEl = null;
		primaryEl = null;
		secondaryEl = null;
		summarySlot = null;
		contentSlot = null;
	}

	function rebuildKind(nextKind:Null<ControlKind>) {
		kind = nextKind;
		clearShadow();
		shadow.bare = host.localName == "button";
		var doc = host.ownerDocument;

		// Ensure ReplacedContent state matches the active kind:
		// - Text / Textarea use TextControl (preserving TextControl.of(el))
		// - Non-multiple Select uses SelectControl (preserving SelectControl.of(el))
		// - All other controls (Checkbox, Radio, Range, Button, Color, File, Progress, Meter, Details, Hidden)
		//   render directly via UA Shadow DOM flat-tree boxes (no ReplacedContent).
		if (host.localName == "input") {
			var inp:HTMLInputElement = cast host;
			if (kind == Text) {
				if (TextControl.of(inp) == null) {
					ReplacedContent.set(inp, @:privateAccess new TextControl(inp));
					bindShownInput(inp);
				} else {
					var tc = TextControl.of(inp);
					tc.edit.secret = inp.type == "password";
					tc.edit.readOnly = inp.readOnly;
				}
			} else if (ReplacedContent.of(inp) != null) {
				ReplacedContent.set(inp, null);
				inp.shown = () -> if (!syncing) sync();
			}
		} else if (host.localName == "textarea") {
			if (TextControl.of(host) == null) ReplacedContent.set(host, @:privateAccess new TextControl(host));
		} else if (host.localName == "select") {
			syncSelectReplaced();
		}

		applySheet();

		if (kind == null) return;

		switch kind {
			case Checkbox:
				var root = el(doc, "div", "ua-root", "control");
				var box = el(doc, "div", "ua-box", "box");
				var check = el(doc, "span", "ua-check", "checkmark");
				var dash = el(doc, "span", "ua-dash", "indeterminate");
				box.appendChild(check);
				box.appendChild(dash);
				root.appendChild(box);
				shadow.appendChild(root);
				rootEl = root;
				primaryEl = box;

			case Radio:
				var root = el(doc, "div", "ua-root", "control");
				var box = el(doc, "div", "ua-box", "box");
				var dot = el(doc, "span", "ua-dot", "dot");
				box.appendChild(dot);
				root.appendChild(box);
				shadow.appendChild(root);
				rootEl = root;
				primaryEl = box;

			case Range:
				var root = el(doc, "div", "ua-root", "control");
				var track = el(doc, "div", "ua-track", "track");
				var fill = el(doc, "div", "ua-fill", "fill");
				var thumb = el(doc, "div", "ua-thumb", "thumb");
				var thumbInner = el(doc, "div", "ua-thumb-inner", null);
				track.appendChild(fill);
				thumb.appendChild(thumbInner);
				root.appendChild(track);
				root.appendChild(thumb);
				shadow.appendChild(root);
				rootEl = root;
				primaryEl = fill;
				secondaryEl = thumb;

			case Button:
				if (host.localName != "button") {
					var root = el(doc, "div", "ua-root", "control");
					var label = el(doc, "span", "ua-label", "label");
					root.appendChild(label);
					shadow.appendChild(root);
					rootEl = root;
					primaryEl = label;
				}

			case Color:
				var root = el(doc, "div", "ua-root", "control");
				var swatch = el(doc, "div", "ua-swatch", "swatch");
				root.appendChild(swatch);
				shadow.appendChild(root);
				rootEl = root;
				primaryEl = swatch;

			case File:
				var root = el(doc, "div", "ua-root", "control");
				var btn = el(doc, "span", "ua-file-btn", "file-selector-button");
				var nameSpan = el(doc, "span", "ua-file-name", "file-name");
				root.appendChild(btn);
				root.appendChild(nameSpan);
				shadow.appendChild(root);
				rootEl = root;
				primaryEl = btn;
				secondaryEl = nameSpan;

			case Progress | Meter:
				var root = el(doc, "div", "ua-root", "control");
				var track = el(doc, "div", "ua-track", "track");
				var bar = el(doc, "div", "ua-bar", "bar");
				track.appendChild(bar);
				root.appendChild(track);
				shadow.appendChild(root);
				rootEl = root;
				primaryEl = bar;

			case Details:
				var sSlot = doc.createElement("slot");
				sSlot.setAttribute("name", "summary");
				var fallback = doc.createElement("summary");
				fallback.setAttribute("class", "ua-default-summary");
				fallback.setAttribute("part", "summary");
				fallback.textContent = "Details";
				sSlot.appendChild(fallback);

				var contentWrap = el(doc, "div", "ua-details-content", "details-content");
				var cSlot = doc.createElement("slot");
				cSlot.setAttribute("name", "content");
				contentWrap.appendChild(cSlot);

				shadow.appendChild(sSlot);
				shadow.appendChild(contentWrap);
				summarySlot = sSlot;
				contentSlot = cSlot;
				rootEl = contentWrap;

			case Text | Textarea | Select:
				// Host styling is driven by the shared platform stylesheet's :host rules,
				// while ReplacedContent (TextControl / SelectControl) handles content painting & editing.
		}

		sync();
	}

	function syncSelectReplaced() {
		var sel = Std.downcast(host, HTMLSelectElement);
		if (sel == null) return;
		if (sel.hasAttribute("multiple")) {
			if (SelectControl.of(sel) != null) ReplacedContent.set(sel, null);
		} else {
			if (SelectControl.of(sel) == null) SelectControl.attach(sel);
		}
	}

	static function el(doc:Document, tag:String, cls:String, part:Null<String>):Element {
		var e = doc.createElement(tag);
		e.setAttribute("class", cls);
		if (part != null) e.setAttribute("part", part);
		return e;
	}

	// Synchronize UA shadow internals with host DOM state/attributes.
	public function sync() {
		if (syncing) return;
		syncing = true;
		try {
			if (host.localName == "input") {
				var desired = kindForHost();
				if (desired != kind) {
					syncing = false;
					rebuildKind(desired);
					return;
				}
			}
			switch kind {
				case Checkbox | Radio:
					// State handled via :host(:checked), :host(:indeterminate), :host(:disabled)
				case Range:
					syncRange();
				case Button:
					if (host.localName == "input") syncButton();
				case Color:
					syncColor();
				case File:
					syncFile();
				case Progress:
					syncProgress();
				case Meter:
					syncMeter();
				case Details:
					syncDetails();
				case Text:
					var tc = TextControl.of(host);
					var inp:HTMLInputElement = cast host;
					if (tc != null) {
						tc.edit.secret = inp.type == "password";
						tc.edit.readOnly = inp.readOnly;
					}
				case Textarea:
					var tc = TextControl.of(host);
					var ta:HTMLTextAreaElement = cast host;
					if (tc != null) tc.edit.readOnly = ta.readOnly;
				case Select | null:
			}
			syncInlineStyles();
		} catch (e:Dynamic) {
			syncing = false;
			throw e;
		}
		syncing = false;
	}

	// Sync author `appearance: none` and `accent-color` from a computed CssStyles cascade
	// into the closed UA shadow root (never mutating any attribute on the light-DOM host).
	public function syncComputed(styles:CssStyles) {
		if (rootEl == null || kind == Details) return;
		if (!styles.authorAppearance && !styles.authorAccentColor) {
			var st = host.getAttribute("style");
			if (st == null || st == "") {
				applyAppearanceAndAccent(false, "auto");
				return;
			}
		}
		var cs = styles.computed(host);
		var appNone = cs.keyword(Appearance) == "none";
		var accKw = cs.keyword(AccentColor);
		var accent = accKw == "auto" ? "auto" : cs.text("accent-color");
		applyAppearanceAndAccent(appNone, accent);
	}

	function syncInlineStyles() {
		if (rootEl == null || kind == Details) return;
		var style = host.getAttribute("style");
		if (style == null || style == "") {
			// Clear inline-derived flags only if not already synced via stylesheet
			return;
		}
		var lower = style.toLowerCase();
		var hasAppNone = extractInlineProp(lower, "appearance") == "none" || extractInlineProp(lower, "-webkit-appearance") == "none";
		var accent = extractInlineProp(lower, "accent-color");
		if (hasAppNone || accent != null) applyAppearanceAndAccent(hasAppNone, accent ?? "auto");
	}

	function applyAppearanceAndAccent(appearanceNone:Bool, accentColor:String) {
		var r = rootEl;
		if (r == null) return;
		if (appearanceNone) {
			if (r.getAttribute("data-appearance") != "none") r.setAttribute("data-appearance", "none");
		} else if (r.hasAttribute("data-appearance")) {
			r.removeAttribute("data-appearance");
		}
		var hasAccent = accentColor != "" && accentColor != "auto";
		var nextStyle = hasAccent ? '--ua-accent: $accentColor;' : null;
		if (nextStyle == null) {
			if (r.hasAttribute("style")) r.removeAttribute("style");
		} else if (r.getAttribute("style") != nextStyle) {
			r.setAttribute("style", nextStyle);
		}
	}

	static function extractInlineProp(lowerStyle:String, prop:String):Null<String> {
		var needle = prop + ":";
		var i = 0;
		var found:Null<String> = null;
		while ((i = lowerStyle.indexOf(needle, i)) >= 0) {
			if (i == 0 || !isIdentChar(lowerStyle.fastCodeAt(i - 1))) {
				var start = i + needle.length;
				var end = lowerStyle.indexOf(";", start);
				if (end < 0) end = lowerStyle.length;
				found = lowerStyle.substring(start, end).trim();
				// strip !important if present
				if (found.endsWith("!important")) found = found.substring(0, found.length - 10).trim();
			}
			i += needle.length;
		}
		return found;
	}

	static inline function isIdentChar(c:Int):Bool
		return (c >= "a".code && c <= "z".code) || (c >= "0".code && c <= "9".code) || c == "-".code || c == "_".code;

	// ---- Range control logic ----

	public static function rangeMin(el:Element):Float {
		var s = el.getAttribute("min");
		if (s == null || s.trim() == "") return 0.0;
		var v = Std.parseFloat(s);
		return Math.isNaN(v) ? 0.0 : v;
	}

	public static function rangeMax(el:Element):Float {
		var min = rangeMin(el);
		var s = el.getAttribute("max");
		if (s == null || s.trim() == "") return min > 100.0 ? min : 100.0;
		var v = Std.parseFloat(s);
		if (Math.isNaN(v)) return min > 100.0 ? min : 100.0;
		return v < min ? min : v;
	}

	// Returns NaN for step="any", otherwise a positive finite step (default 1.0).
	public static function rangeStep(el:Element):Float {
		var s = el.getAttribute("step");
		if (s == null || s.trim() == "") return 1.0;
		var t = s.trim().toLowerCase();
		if (t == "any") return Math.NaN;
		var v = Std.parseFloat(t);
		return Math.isNaN(v) || v <= 0 ? 1.0 : v;
	}

	public static function rangeNumericValue(el:HTMLInputElement):Float {
		var min = rangeMin(el), max = rangeMax(el), step = rangeStep(el);
		var raw = el.value;
		var v = (raw == null || raw.trim() == "") ? (min + (max - min) * 0.5) : Std.parseFloat(raw);
		if (Math.isNaN(v)) v = min + (max - min) * 0.5;
		return clampRange(v, min, max, step);
	}

	static function clampRange(v:Float, min:Float, max:Float, step:Float):Float {
		if (v < min) v = min;
		if (v > max) v = max;
		if (!Math.isNaN(step) && step > 0) {
			var steps = Math.round((v - min) / step);
			v = min + steps * step;
			if (v > max) v = min + Math.floor((max - min) / step) * step;
			if (v < min) v = min;
		}
		return v;
	}

	static function formatNumber(v:Float):String {
		var r = Math.round(v);
		if (Math.abs(v - r) < 1e-9) return Std.string(r);
		return Std.string(Math.round(v * 1e6) / 1e6);
	}

	function syncRange() {
		if (primaryEl == null || secondaryEl == null) return;
		var inp:HTMLInputElement = cast host;
		var min = rangeMin(inp), max = rangeMax(inp);
		var val = rangeNumericValue(inp);
		var pct = max > min ? ((val - min) / (max - min)) * 100.0 : 0.0;
		if (pct < 0) pct = 0;
		if (pct > 100) pct = 100;
		var pctStr = formatNumber(pct);
		var fillStyle = 'width: $pctStr%;';
		var thumbStyle = 'left: $pctStr%;';
		if (primaryEl.getAttribute("style") != fillStyle) primaryEl.setAttribute("style", fillStyle);
		if (secondaryEl.getAttribute("style") != thumbStyle) secondaryEl.setAttribute("style", thumbStyle);
	}

	// Sets range value from a normalized ratio [0..1], returning true if value changed.
	public function setRangeRatio(ratio:Float, fireInput = true, fireChange = false):Bool {
		if (kind != Range || !Std.isOfType(host, HTMLInputElement)) return false;
		var inp:HTMLInputElement = cast host;
		if (inp.disabled) return false;
		if (ratio < 0) ratio = 0;
		if (ratio > 1) ratio = 1;
		var min = rangeMin(inp), max = rangeMax(inp), step = rangeStep(inp);
		var next = clampRange(min + ratio * (max - min), min, max, step);
		var nextStr = formatNumber(next);
		var prevStr = formatNumber(rangeNumericValue(inp));
		var changed = nextStr != prevStr || inp.value != nextStr;
		inp.value = nextStr;
		syncRange();
		if (changed) {
			if (fireInput) DomInput.fire(inp, new InputEvent("input", {bubbles: true, composed: true}));
			if (fireChange) DomInput.fire(inp, new Event("change", {bubbles: true}));
		}
		return changed;
	}

	function rangeRect():{x:Float, width:Float} {
		var page = Page.of(host.ownerDocument);
		if (page != null) {
			var boxes = page.view.boxesOf(host);
			if (boxes.length > 0) {
				var id = page.view.fragmentOf(boxes[0]);
				if (id >= 0) {
					var at = page.view.fragments.absolute(id);
					var w = page.view.fragments.width(id);
					if (w > 0) return {x: at.x, width: w};
				}
			}
		}
		return {x: 0.0, width: ControlPlatform.theme(platform).metrics.rangeWidth};
	}

	function onHostPointerDown(e:Event) {
		if (e.target != host) return;
		onPointerDown(e);
	}

	function onPointerDown(e:Event) {
		if (!Std.isOfType(host, HTMLInputElement)) return;
		var inp:HTMLInputElement = cast host;
		if (inp.disabled) return;
		if (kind == Range) {
			var pe = Std.downcast(e, MouseEvent);
			if (pe != null && pe.button > 0) return;
			e.preventDefault();
			inp.focus();
			dragging = true;
			dragStartValue = inp.value;
			if (pe != null) {
				var r = rangeRect();
				setRangeRatio((pe.clientX - r.x) / r.width, true, false);
			}
		} else if (kind == Checkbox || kind == Radio || kind == Button || kind == Color || kind == File) {
			inp.focus();
		}
	}

	function onPointerMove(e:Event) {
		if (!dragging || kind != Range) return;
		var pe = Std.downcast(e, MouseEvent);
		if (pe == null) return;
		var r = rangeRect();
		setRangeRatio((pe.clientX - r.x) / r.width, true, false);
	}

	function onPointerUp(e:Event) {
		if (!dragging) return;
		dragging = false;
		if (kind != Range || !Std.isOfType(host, HTMLInputElement)) return;
		var inp:HTMLInputElement = cast host;
		if (inp.value != dragStartValue) {
			DomInput.fire(inp, new Event("change", {bubbles: true}));
		}
	}

	function onInputKeyDown(e:Event) {
		if (e.defaultPrevented || !Std.isOfType(host, HTMLInputElement)) return;
		var inp:HTMLInputElement = cast host;
		if (inp.disabled) return;
		var ke = Std.downcast(e, KeyboardEvent);
		if (ke == null) return;

		if (kind == Range) {
			var min = rangeMin(inp), max = rangeMax(inp), step = rangeStep(inp);
			var cur = rangeNumericValue(inp);
			var delta = Math.isNaN(step) ? (max > min ? (max - min) / 100.0 : 1.0) : step;
			var pageDelta = Math.max(delta, (max - min) / 10.0);
			var next = switch ke.key {
				case "ArrowRight" | "ArrowUp": cur + delta;
				case "ArrowLeft" | "ArrowDown": cur - delta;
				case "PageUp": cur + pageDelta;
				case "PageDown": cur - pageDelta;
				case "Home": min;
				case "End": max;
				case _: Math.NaN;
			}
			if (Math.isNaN(next)) return;
			e.preventDefault();
			var snapped = clampRange(next, min, max, step);
			var nextStr = formatNumber(snapped);
			var curStr = formatNumber(cur);
			if (nextStr != curStr || inp.value != nextStr) {
				inp.value = nextStr;
				syncRange();
				DomInput.fire(inp, new InputEvent("input", {bubbles: true, composed: true}));
				DomInput.fire(inp, new Event("change", {bubbles: true}));
			}
		} else if (ke.key == " " && ReplacedContent.of(inp) == null && (kind == Checkbox || kind == Radio || kind == Button)) {
			// Page.keyDown only dispatches click on Space when ReplacedContent != null or tag is button/summary.
			e.preventDefault();
			DomInput.fire(inp, new MouseEvent("click", {bubbles: true, cancelable: true, composed: true, detail: 1}));
		}
	}

	// ---- Button / Color / File / Progress / Meter / Details sync ----

	function syncButton() {
		if (primaryEl == null) return;
		var inp:HTMLInputElement = cast host;
		var attrVal = inp.getAttribute("value");
		var label = attrVal != null ? attrVal : switch inp.type {
			case "submit": "Submit";
			case "reset": "Reset";
			case _: "";
		}
		if (primaryEl.textContent != label) primaryEl.textContent = label;
	}

	function syncColor() {
		if (primaryEl == null) return;
		var inp:HTMLInputElement = cast host;
		var color = normalizeColor(inp.value);
		var style = 'background-color: $color;';
		if (primaryEl.getAttribute("style") != style) primaryEl.setAttribute("style", style);
	}

	static function normalizeColor(v:Null<String>):String {
		if (v == null || v.length != 7 || v.fastCodeAt(0) != "#".code) return "#000000";
		for (i in 1...7) {
			var c = v.fastCodeAt(i);
			var hex = (c >= "0".code && c <= "9".code) || (c >= "a".code && c <= "f".code) || (c >= "A".code && c <= "F".code);
			if (!hex) return "#000000";
		}
		return v.toLowerCase();
	}

	function syncFile() {
		if (primaryEl == null || secondaryEl == null) return;
		var btnText = host.hasAttribute("multiple") ? "Choose Files" : "Choose File";
		if (primaryEl.textContent != btnText) primaryEl.textContent = btnText;
		var shown = (fileName != null && fileName != "") ? fileName : "No file chosen";
		if (secondaryEl.textContent != shown) secondaryEl.textContent = shown;
	}

	function syncProgress() {
		if (primaryEl == null) return;
		var valAttr = host.getAttribute("value");
		if (valAttr == null) {
			// Indeterminate progress bar: styled via :host(:indeterminate) .ua-bar
			if (primaryEl.hasAttribute("style")) primaryEl.removeAttribute("style");
			return;
		}
		var maxAttr = host.getAttribute("max");
		var max = maxAttr == null ? 1.0 : Std.parseFloat(maxAttr);
		if (Math.isNaN(max) || max <= 0) max = 1.0;
		var val = Std.parseFloat(valAttr);
		if (Math.isNaN(val) || val < 0) val = 0.0;
		if (val > max) val = max;
		var pct = formatNumber((val / max) * 100.0);
		var style = 'width: $pct%;';
		if (primaryEl.getAttribute("style") != style) primaryEl.setAttribute("style", style);
	}

	// HTML §4.10.14 <meter> region computation (optimum, suboptimum, even-less-good).
	public static function meterState(el:Element):{ratio:Float, state:String} {
		var min = parseAttrFloat(el, "min", 0.0);
		var max = parseAttrFloat(el, "max", 1.0);
		if (max < min) max = min;
		var val = parseAttrFloat(el, "value", 0.0);
		if (val < min) val = min;
		if (val > max) val = max;
		var low = parseAttrFloat(el, "low", min);
		if (low < min) low = min;
		if (low > max) low = max;
		var high = parseAttrFloat(el, "high", max);
		if (high < low) high = low;
		if (high > max) high = max;
		var optimum = parseAttrFloat(el, "optimum", (min + max) * 0.5);
		if (optimum < min) optimum = min;
		if (optimum > max) optimum = max;

		var state = if (optimum < low) {
			val < low ? "optimum" : (val <= high ? "suboptimum" : "even-less-good");
		} else if (optimum > high) {
			val > high ? "optimum" : (val >= low ? "suboptimum" : "even-less-good");
		} else {
			(val >= low && val <= high) ? "optimum" : "suboptimum";
		};

		var ratio = max > min ? (val - min) / (max - min) : 0.0;
		return {ratio: ratio, state: state};
	}

	static function parseAttrFloat(el:Element, name:String, fallback:Float):Float {
		var s = el.getAttribute(name);
		if (s == null || s.trim() == "") return fallback;
		var v = Std.parseFloat(s);
		return Math.isNaN(v) ? fallback : v;
	}

	function syncMeter() {
		if (primaryEl == null) return;
		var m = meterState(host);
		var pct = formatNumber(m.ratio * 100.0);
		var style = 'width: $pct%;';
		if (primaryEl.getAttribute("style") != style) primaryEl.setAttribute("style", style);
		if (primaryEl.getAttribute("data-meter-state") != m.state) primaryEl.setAttribute("data-meter-state", m.state);
	}

	// HTML §15.3.10 manual slot assignment for <details>:
	// First direct <summary> child -> summarySlot (else fallback "Details" renders),
	// all remaining slottable direct children -> contentSlot (hidden when :not([open])).
	public function syncDetails() {
		if (kind != Details || summarySlot == null || contentSlot == null) return;
		var firstSum:Null<Element> = null;
		var rest:Array<Node> = [];
		var c = host.firstChild;
		while (c != null) {
			if (c.nodeType == Node.ELEMENT_NODE) {
				var e:Element = cast c;
				if (firstSum == null && e.namespaceURI == "http://www.w3.org/1999/xhtml" && e.localName == "summary") {
					firstSum = e;
				} else {
					rest.push(c);
				}
			} else if (c.nodeType == Node.TEXT_NODE) {
				rest.push(c);
			}
			c = c.nextSibling;
		}
		Slots.assignManually(summarySlot, firstSum != null ? [firstSum] : []);
		Slots.assignManually(contentSlot, rest);
	}
}
