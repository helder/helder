package helder.app.ui;

import haxe.crypto.Base64;
import helder.core.dev.Agent;
import helder.engine.ui.access.AccessNode;
import helder.engine.ui.access.Role;

// The devtools' Page, Input, Accessibility and Emulation domains for a
// program's windows: each UiWindow a target (a page, its frame's id the
// target's), its screenshot from the frame it draws, its accessibility tree
// (Page.accessTree) as CDP's AX nodes, and Input's mouse, keys and text
// through the page's own entry points (pointerDown, keyDown, textInput). A
// window that shows pages it loads (a browser) says so: navigate and reload
// (Page.navigate, reload), then navigated, contentLoaded and loaded as it
// goes (Page.frameNavigated, domContentEventFired, loadEventFired and their
// lifecycle events). In programs with devtools (UiWindow).
@:access(helder.app.ui.UiWindow)
@:access(helder.engine.ui.Page)
class PageAgent {
	static var installed = false;
	static var nextLoader = 1;

	// a window as a target
	public static function add(w:UiWindow) {
		install();
		var t = Agent.target("page", w.window.title ?? "", "about:blank", w);
		t.document = w.document;
		t.close = () -> w.close();
		targets.set(w, t);
		loaders.set(t, "loader-" + nextLoader++);
	}

	public static function remove(w:UiWindow) {
		var t = targets.get(w);
		if (t == null) return;
		targets.remove(w);
		Agent.removed(t);
	}

	// a headless Page as a target (WebView's isolated content process)
	public static function addPage(p:helder.engine.ui.Page, navigate:String->Void, ?reload:Void->Void, ?capture:Void->Null<helder.core.Bitmap>, ?close:Void->Void):String {
		install();
		var h = new HeadlessTarget(p, navigate, reload, capture);
		var t = Agent.target("page", p.document.title ?? "", "about:blank", h);
		t.document = p.document;
		t.close = close;
		pageTargets.set(p, t);
		loaders.set(t, "loader-" + nextLoader++);
		return t.id;
	}

	public static function removePage(p:helder.engine.ui.Page) {
		var t = pageTargets.get(p);
		if (t == null) return;
		pageTargets.remove(p);
		Agent.removed(t);
	}

	public static function pageNavigated(p:helder.engine.ui.Page, url:String, ?title:String) {
		var t = pageTargets.get(p);
		if (t == null) return;
		t.url = url;
		t.title = title != null && title != "" ? title : url;
		t.document = p.document;
		loaders.set(t, "loader-" + nextLoader++);
		Agent.changed(t);
		Agent.event("Page.frameStartedLoading", {frameId: t.id}, t);
		lifecycle(t, "init");
		Agent.event("Page.frameNavigated", {frame: frame(t), type: "Navigation"}, t);
		lifecycle(t, "commit");
	}

	public static function pageContentLoaded(p:helder.engine.ui.Page) {
		var t = pageTargets.get(p);
		if (t == null) return;
		Agent.event("Page.domContentEventFired", {timestamp: haxe.Timer.stamp()}, t);
		lifecycle(t, "DOMContentLoaded");
	}

	public static function pageLoaded(p:helder.engine.ui.Page, ?title:String) {
		var t = pageTargets.get(p);
		if (t == null) return;
		if (title != null && title != "") t.title = title;
		Agent.changed(t);
		Agent.event("Page.loadEventFired", {timestamp: haxe.Timer.stamp()}, t);
		for (n in "load networkAlmostIdle networkIdle firstPaint firstContentfulPaint firstMeaningfulPaint".split(" ")) lifecycle(t, n);
		Agent.event("Page.frameStoppedLoading", {frameId: t.id}, t);
	}

	// a window's page now shows url (its document new, before its scripts run)
	public static function navigated(w:UiWindow, url:String) {
		var t = targets.get(w);
		if (t == null) return;
		t.url = url;
		t.title = w.window.title ?? url;
		t.document = w.document;
		loaders.set(t, "loader-" + nextLoader++);
		Agent.changed(t);
		Agent.event("Page.frameStartedLoading", {frameId: t.id}, t);
		lifecycle(t, "init");
		Agent.event("Page.frameNavigated", {frame: frame(t), type: "Navigation"}, t);
		lifecycle(t, "commit");
	}

	public static function contentLoaded(w:UiWindow) {
		var t = targets.get(w);
		if (t == null) return;
		Agent.event("Page.domContentEventFired", {timestamp: haxe.Timer.stamp()}, t);
		lifecycle(t, "DOMContentLoaded");
	}

	public static function loaded(w:UiWindow) {
		var t = targets.get(w);
		if (t == null) return;
		t.title = w.window.title ?? t.url;
		Agent.changed(t);
		Agent.event("Page.loadEventFired", {timestamp: haxe.Timer.stamp()}, t);
		for (n in "load networkAlmostIdle networkIdle firstPaint firstContentfulPaint firstMeaningfulPaint".split(" ")) lifecycle(t, n);
		Agent.event("Page.frameStoppedLoading", {frameId: t.id}, t);
	}

	// what a window that loads pages does for Page.navigate and reload
	public static final hosts = new Map<UiWindow, {navigate:String->Void, ?reload:Void->Void}>();

	static final targets = new Map<UiWindow, Target>();
	static final pageTargets = new Map<helder.engine.ui.Page, Target>();
	static final loaders = new Map<Target, String>();

	static function lifecycle(t:Target, name:String)
		Agent.event("Page.lifecycleEvent", {frameId: t.id, loaderId: loaders.get(t), name: name, timestamp: haxe.Timer.stamp()}, t);

	static function frame(t:Target):Dynamic {
		var m = ~/^([a-z][a-z0-9+.-]*:\/\/[^\/]*)/i;
		return {id: t.id, loaderId: loaders.get(t), url: t.url, domainAndRegistry: "", securityOrigin: m.match(t.url) ? m.matched(1) : "://",
			mimeType: "text/html", secureContextType: "Secure", crossOriginIsolatedContextType: "NotIsolated", gatedAPIFeatures: []};
	}

	static function targetOf(s:Session):PageTarget {
		var t = s.target ?? Agent.list()[0];
		if (t != null) {
			var w:Null<UiWindow> = Std.downcast(t.host, UiWindow);
			if (w != null) return {target: t, page: w.page, window: w, headless: null};
			var h:Null<HeadlessTarget> = Std.downcast(t.host, HeadlessTarget);
			if (h != null) return {target: t, page: h.page, window: null, headless: h};
		}
		throw new RpcError(-32000, "No page for this target");
	}

	static function install() {
		if (installed) return;
		installed = true;
		// (Network there before the first request: a client enables it on a blank page)
		helder.web.devtools.NetworkAgent.install();
		for (m in ("Page.setLifecycleEventsEnabled Page.bringToFront Page.setBypassCSP Page.setInterceptFileChooserDialog"
			+ " Page.setAdBlockingEnabled Page.stopLoading Page.setFontFamilies Page.setFontSizes Page.setDownloadBehavior"
			+ " Page.setPrerenderingAllowed Page.setWebLifecycleState Emulation.setDeviceMetricsOverride"
			+ " Emulation.clearDeviceMetricsOverride Emulation.setTouchEmulationEnabled Emulation.setEmulatedMedia"
			+ " Emulation.setFocusEmulationEnabled Emulation.setDefaultBackgroundColorOverride Emulation.setScriptExecutionDisabled"
			+ " Emulation.setEmitTouchEventsForMouse Emulation.setUserAgentOverride Emulation.setLocaleOverride"
			+ " Emulation.setTimezoneOverride Emulation.setEmulatedVisionDeficiency Emulation.setAutoDarkModeOverride"
			+ " Emulation.setGeolocationOverride Emulation.setIdleOverride Emulation.setCPUThrottlingRate Input.setIgnoreInputEvents"
			+ " Input.setInterceptDrags Accessibility.enable Accessibility.disable").split(" "))
			Agent.handle(m, (_, _) -> Agent.ok());
		Agent.handle("Page.enable", (_, _) -> Agent.ok());
		Agent.handle("Page.getFrameTree", (_, s) -> {frameTree: {frame: frame(s.target ?? Agent.list()[0]), childFrames: []}});
		Agent.handle("Page.getResourceTree", (_, s) -> {frameTree: {frame: frame(s.target ?? Agent.list()[0]), childFrames: [], resources: []}});
		Agent.handle("Page.getNavigationHistory", (_, s) -> {
			var t = s.target ?? Agent.list()[0];
			return {currentIndex: 0, entries: [{id: 0, url: t.url, userTypedURL: t.url, title: t.title, transitionType: "typed"}]};
		});
		Agent.handle("Page.navigate", (p, s) -> {
			var info = targetOf(s), nav:Null<String->Void> = info.window != null ? hosts.get(info.window)?.navigate : info.headless?.navigate;
			if (nav == null) throw new RpcError(-32000, "Page.navigate: this target loads no pages");
			var url:String = p.url;
			// (answered first, then loaded: its events after the answer, as Chrome's)
			haxe.Timer.delay(() -> nav(url), 0);
			return {frameId: info.target.id, loaderId: "loader-" + nextLoader};
		});
		Agent.handle("Page.reload", (_, s) -> {
			var info = targetOf(s), h = info.window != null ? hosts.get(info.window) : null;
			var nav:Null<String->Void> = h != null ? h.navigate : info.headless?.navigate;
			var rel:Null<Void->Void> = h != null ? h.reload : info.headless?.reload;
			if (nav == null && rel == null) throw new RpcError(-32000, "Page.reload: this target loads no pages");
			haxe.Timer.delay(() -> rel != null ? rel() : nav(info.target.url), 0);
			return Agent.ok();
		});
		Agent.handle("Page.getLayoutMetrics", (_, s) -> {
			var p = targetOf(s).page;
			var view = {pageX: p.scrollX, pageY: p.scrollY, clientWidth: p.width, clientHeight: p.height};
			var visual = {offsetX: 0, offsetY: 0, pageX: p.scrollX, pageY: p.scrollY, clientWidth: p.width, clientHeight: p.height, scale: 1, zoom: 1};
			var size = {x: 0, y: 0, width: p.width, height: Math.max(p.height, @:privateAccess p.docHeight)};
			return {layoutViewport: view, visualViewport: visual, contentSize: size, cssLayoutViewport: view, cssVisualViewport: visual, cssContentSize: size};
		});
		Agent.handle("Page.captureScreenshot", (p, s) -> {
			var info = targetOf(s);
			return info.window != null ? screenshot(info.window, p) : screenshotHeadless(info.headless, p);
		});
		Agent.handle("Input.dispatchMouseEvent", (p, s) -> {
			mouse(targetOf(s).page, p);
			return Agent.ok();
		});
		Agent.handle("Input.dispatchKeyEvent", (p, s) -> {
			key(targetOf(s).page, p);
			return Agent.ok();
		});
		Agent.handle("Input.insertText", (p, s) -> {
			targetOf(s).page.textInput(p.text);
			return Agent.ok();
		});
		Agent.handle("Accessibility.getFullAXTree", (p, s) -> {
			var info = targetOf(s);
			return {nodes: ax(info.page, info.target, null)};
		});
		Agent.handle("Accessibility.getRootAXNode", (p, s) -> {
			var info = targetOf(s);
			return {node: ax(info.page, info.target, null)[0]};
		});
		Agent.handle("Accessibility.getPartialAXTree", (p, s) -> {
			var info = targetOf(s), el:Dynamic = p.nodeId != null ? Agent.node(p.nodeId) : p.backendNodeId != null ? Agent.node(p.backendNodeId) : null;
			if (el == null) throw new RpcError(-32000, "Accessibility.getPartialAXTree: a nodeId or backendNodeId");
			return {nodes: ax(info.page, info.target, el)};
		});
	}

	// ---- seeing

	static function screenshotHeadless(h:HeadlessTarget, p:Dynamic):Dynamic {
		var bmp = h.capture == null ? null : h.capture();
		if (bmp == null || bmp.width <= 0 || bmp.height <= 0) throw new RpcError(-32000, "Unable to capture screenshot: no frame available");
		var width = bmp.width, height = bmp.height, pixels = bmp.pixels, clip = p.clip, scale = h.page.scale;
		var x = 0, y = 0, cw = width, ch = height;
		if (clip != null) {
			x = Std.int(Math.max(0, clip.x * scale));
			y = Std.int(Math.max(0, clip.y * scale));
			cw = Std.int(Math.min(width - x, clip.width * scale));
			ch = Std.int(Math.min(height - y, clip.height * scale));
		}
		var out = pixels;
		if (x != 0 || y != 0 || cw != width || ch != height) {
			out = haxe.io.Bytes.alloc(cw * ch * 4);
			for (r in 0...ch) out.blit(r * cw * 4, pixels, ((y + r) * width + x) * 4, cw * 4);
		}
		var png = helder.web.image.png.PngEncoder.encode(out, cw, ch, true, true);
		return {data: Base64.encode(png)};
	}

	// (the next frame's pixels read as it is drawn, then a PNG or JPEG)
	static function screenshot(w:UiWindow, p:Dynamic):Dynamic {
		var later = Agent.later(), width = w.window.width, height = w.window.height;
		if (width <= 0 || height <= 0) throw new RpcError(-32000, "Unable to capture screenshot: the window has no size");
		var pixels = haxe.io.Bytes.alloc(width * height * 4);
		w.capture = pixels;
		w.redraw = true;
		var waited = 0;
		function check() {
			if (w.capture != null && waited++ < 300) {
				haxe.Timer.delay(check, 16);
				return;
			}
			if (w.capture != null) {
				w.capture = null;
				later.fail("Unable to capture screenshot: no frame was drawn");
				return;
			}
			var clip = p.clip, scale = w.scale;
			var x = 0, y = 0, cw = width, ch = height;
			if (clip != null) {
				x = Std.int(Math.max(0, clip.x * scale));
				y = Std.int(Math.max(0, clip.y * scale));
				cw = Std.int(Math.min(width - x, clip.width * scale));
				ch = Std.int(Math.min(height - y, clip.height * scale));
			}
			var out = pixels;
			if (x != 0 || y != 0 || cw != width || ch != height) {
				out = haxe.io.Bytes.alloc(cw * ch * 4);
				for (r in 0...ch) out.blit(r * cw * 4, pixels, ((y + r) * width + x) * 4, cw * 4);
			}
			var png = helder.web.image.png.PngEncoder.encode(out, cw, ch, true, true);
			later.resolve({data: Base64.encode(png)});
		}
		haxe.Timer.delay(check, 16);
		return later;
	}

	// a page's accessibility tree as AX nodes (from: the subtree of the node for that element)
	static function ax(page:helder.engine.ui.Page, t:Null<Target>, from:Null<Dynamic>):Array<Dynamic> {
		var tree = page.accessTree(), access = page.accessible;
		var parents = tree.parents(), out:Array<Dynamic> = [];
		var root = tree.root;
		if (from != null && access != null) {
			var id = access.idOf(from);
			if (tree.nodes.exists(id)) root = id;
		}
		function add(id:Int) {
			var n = tree.nodes.get(id);
			if (n == null) return;
			var el = access?.element(id);
			var o:Dynamic = {nodeId: Std.string(id), ignored: false, role: {type: "role", value: id == tree.root ? "RootWebArea" : role(n.role)},
				name: {type: "computedString", value: id == tree.root ? (page.document.title ?? "") : n.name}, childIds: [for (c in n.children) Std.string(c)],
				properties: properties(n, tree.focus == id)};
			// (the document's root focusable, as Chrome's: what clients keep of a tree starts there)
			if (id == tree.root) o.properties.unshift({name: "focusable", value: {type: "booleanOrUndefined", value: true}});
			if (t != null) o.frameId = t.id;
			if (parents.exists(id)) o.parentId = Std.string(parents.get(id));
			if (el != null) o.backendDOMNodeId = Agent.nodeId(el);
			else if (id == tree.root) o.backendDOMNodeId = Agent.nodeId(page.document);
			if (n.description != null) o.description = {type: "computedString", value: n.description};
			if (n.value != null) o.value = {type: "string", value: n.value};
			out.push(o);
			for (c in n.children) add(c);
		}
		add(root);
		return out;
	}

	static function properties(n:AccessNode, focused:Bool):Array<Dynamic> {
		var a:Array<Dynamic> = [];
		inline function bool(name:String, v:Bool)
			a.push({name: name, value: {type: "booleanOrUndefined", value: v}});
		if (n.focusable) bool("focusable", true);
		if (focused) bool("focused", true);
		if (n.disabled) bool("disabled", true);
		if (n.required) bool("required", true);
		if (n.invalid) a.push({name: "invalid", value: {type: "token", value: "true"}});
		if (n.modal) bool("modal", true);
		if (n.readOnly) bool("readonly", true);
		if (n.multiselectable) bool("multiselectable", true);
		if (n.checked != null || n.mixed) a.push({name: "checked", value: {type: "tristate", value: n.mixed ? "mixed" : n.checked ? "true" : "false"}});
		if (n.selected != null) bool("selected", n.selected);
		if (n.expanded != null) bool("expanded", n.expanded);
		if (n.level != null) a.push({name: "level", value: {type: "integer", value: n.level}});
		if (n.valueNow != null) a.push({name: "valuenow", value: {type: "number", value: n.valueNow}});
		if (n.valueMin != null) a.push({name: "valuemin", value: {type: "number", value: n.valueMin}});
		if (n.valueMax != null) a.push({name: "valuemax", value: {type: "number", value: n.valueMax}});
		if (n.valueText != null) a.push({name: "valuetext", value: {type: "string", value: n.valueText}});
		if (n.href != null) a.push({name: "url", value: {type: "string", value: n.href}});
		return a;
	}

	// (helder's roles by ARIA's names, as Chrome's AX tree gives them)
	static function role(r:Role):String
		return switch r {
			case Group | ScrollView: "generic";
			case Button: "button";
			case CheckBox: "checkbox";
			case Switch: "switch";
			case RadioGroup: "radiogroup";
			case RadioButton: "radio";
			case Slider: "slider";
			case ProgressIndicator: "progressbar";
			case TextInput | MultilineTextInput: "textbox";
			case Label: "StaticText";
			case Image: "image";
			case TabList: "tablist";
			case Tab: "tab";
			case TabPanel: "tabpanel";
			case List: "list";
			case ListItem: "listitem";
			case Heading: "heading";
			case Link: "link";
			case Dialog: "dialog";
			case AlertDialog: "alertdialog";
			case Menu: "menu";
			case MenuItem: "menuitem";
			case MenuItemCheckBox: "menuitemcheckbox";
			case MenuItemRadio: "menuitemradio";
			case ListBox: "listbox";
			case ListBoxOption: "option";
			case ComboBox: "combobox";
			case Tooltip: "tooltip";
			case Table: "table";
			case Row: "row";
			case Cell: "cell";
			case ColumnHeader: "columnheader";
			case Tree: "tree";
			case TreeItem: "treeitem";
			case Separator: "separator";
			case SpinButton: "spinbutton";
			case MenuBar: "menubar";
			case Toolbar: "toolbar";
			case Navigation: "navigation";
			case _: "generic";
		}

	// ---- driving

	// (CDP's modifiers: Alt 1, Control 2, Meta 4, Shift 8; helder's: Shift 1, Control 2, Alt 4, Meta 8)
	static function mods(m:Null<Int>):Int {
		var c = m ?? 0;
		return (c & 1 != 0 ? 4 : 0) | (c & 2 != 0 ? 2 : 0) | (c & 4 != 0 ? 8 : 0) | (c & 8 != 0 ? 1 : 0);
	}

	static function mouse(page:helder.engine.ui.Page, p:Dynamic) {
		var x:Float = p.x, y:Float = p.y, m = mods(p.modifiers);
		var button = switch (p.button : Null<String>) {
			case "right": 3;
			case "middle": 2;
			case _: 1;
		}
		switch (p.type : String) {
			case "mousePressed":
				page.pointerMove(x, y);
				page.pointerDown(x, y, button, 0, Mouse, 1.0, -1.0, m);
			case "mouseReleased":
				page.pointerUp(x, y, button);
			case "mouseMoved":
				page.pointerMove(x, y);
			case "mouseWheel":
				page.wheel(x, y, p.deltaX ?? 0, p.deltaY ?? 0, false, m);
			case t:
				throw new RpcError(-32602, 'Input.dispatchMouseEvent: no type $t');
		}
		page.update();
	}

	static function key(page:helder.engine.ui.Page, p:Dynamic) {
		var m = mods(p.modifiers), text:Null<String> = p.text;
		var k = keyOf(p.key, p.code, p.windowsVirtualKeyCode);
		switch (p.type : String) {
			case "keyDown" | "rawKeyDown":
				if (k != 0) page.keyDown(k, m);
				// (a key's text typed, as the system's input sends it after the key)
				if (p.type == "keyDown" && text != null && text != "" && text != "\r" && m & (2 | 8) == 0) page.textInput(text);
			case "keyUp":
				if (k != 0) page.keyUp(k, m);
			case "char":
				if (text != null && text != "") page.textInput(text);
			case t:
				throw new RpcError(-32602, 'Input.dispatchKeyEvent: no type $t');
		}
		page.update();
	}

	// (a DOM key name, else its code, else Windows' virtual key code, as helder's key: X11's KeySyms)
	@:allow(helder.app.ui) static function keyOf(key:Null<String>, code:Null<String>, vk:Null<Int>):Int {
		var K = helder.engine.ui.Key;
		switch key {
			case "Backspace": return K.BACKSPACE;
			case "Tab": return K.TAB;
			case "Enter": return K.ENTER;
			case "Escape": return K.ESCAPE;
			case "Home": return K.HOME;
			case "End": return K.END;
			case "ArrowLeft": return K.LEFT;
			case "ArrowUp": return K.UP;
			case "ArrowRight": return K.RIGHT;
			case "ArrowDown": return K.DOWN;
			case "PageUp": return K.PAGE_UP;
			case "PageDown": return K.PAGE_DOWN;
			case "Insert": return K.INSERT;
			case "Delete": return K.DELETE;
			case "Shift": return K.SHIFT;
			case "Control": return K.CONTROL;
			case "Alt": return K.ALT;
			case "Meta": return K.META;
			case " ": return K.SPACE;
			case null:
			case k if (k.length == 1): return k.toLowerCase().charCodeAt(0);
			case _:
		}
		if (code != null && StringTools.startsWith(code, "Key") && code.length == 4) return code.toLowerCase().charCodeAt(3);
		if (code != null && StringTools.startsWith(code, "Digit") && code.length == 6) return code.charCodeAt(5);
		if (vk != null && vk >= 65 && vk <= 90) return vk + 32;
		if (vk != null && vk >= 48 && vk <= 57) return vk;
		return 0;
	}
}

private class HeadlessTarget {
	public final page:helder.engine.ui.Page;
	public final navigate:String->Void;
	public final reload:Null<Void->Void>;
	public final capture:Null<Void->Null<helder.core.Bitmap>>;

	public function new(page:helder.engine.ui.Page, navigate:String->Void, ?reload:Void->Void, ?capture:Void->Null<helder.core.Bitmap>) {
		this.page = page;
		this.navigate = navigate;
		this.reload = reload;
		this.capture = capture;
	}
}

@:structInit
private class PageTarget {
	public var target:Target;
	public var page:helder.engine.ui.Page;
	public var window:Null<UiWindow>;
	public var headless:Null<HeadlessTarget>;
}
