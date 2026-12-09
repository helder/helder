package helder.js.dom;

import haxe.ds.ObjectMap;
import helder.core.url.Url;
import helder.engine.dom.CustomHooks;
import helder.engine.dom.DOMException;
import helder.engine.dom.Document;
import helder.engine.dom.Element;
import helder.engine.dom.Event;
import helder.engine.dom.MutationObserver;
import helder.engine.dom.Node;
import helder.engine.dom.Policies;
import helder.engine.dom.Tags;
import helder.engine.dom.TreeBuilder;
import helder.engine.dom.Window;
import helder.js.Lib.*;
import helder.js.Values;
import helder.js.dom.Bind.*;
import helder.js.dom.Bind.JsDom;
import helder.web.csp.Csp.HeaderList;
import helder.web.encoding.TextDecoder;
import helder.web.file.ObjectUrl;

// Nested browsing contexts (HTML 7.3): each connected iframe's window and
// document, and a window's parent, top, frames, length and frameElement.
// An iframe shows about:blank, its srcdoc, a blob: URL or, where `fetch` is
// given, a page of its parent's origin. Its scripts run where FrameScripts is
// linked, in a realm of their own: its globals its own, the built-in
// prototypes the program's. That is no boundary against hostile code, so a
// frame of another origin (a URL's, a sandbox's without allow-same-origin)
// never runs here: its window is the few members HTML shows across origins.
@:access(helder.js.Builtins)
@:access(helder.engine.dom.Event)
@:access(helder.engine.dom.EventTarget)
@:access(helder.engine.dom.Document)
@:access(helder.engine.dom.Element)
@:access(helder.engine.dom.Node)
class Iframes {
	// a same-origin page's source and response headers by its URL, given when it is there (never: it stays unloaded)
	public static var fetch:Null<(String, (String, HeaderList) -> Void) -> Void> = null;
	// (a frame's document shown or written: its scripts, then its load; its global made: FrameScripts)
	public static var run:Null<(FrameWindow, Bool) -> Void> = null;
	public static var made:Null<(FrameWindow, JsDom) -> Void> = null;
	// (a frame's customElements: CustomElements)
	public static var elements:Null<FrameWindow->Dynamic> = null;
	// (same-origin iframe/frame view notifications: FrameView)
	public static var onDocument:Null<(Element, Document) -> Void> = null;
	public static var onDisconnected:Null<Element -> Void> = null;
	public static var onAttributes:Null<Element -> Void> = null;
	// (a link followed in a frame, for the history of what shows the page: the element, its new URL, the one before)
	public static var onNavigate:Null<(Element, String, String) -> Void> = null;

	public static inline function isFrame(e:Element):Bool
		return e.isHTML(Tags.IFRAME) || e.isHTML(Tags.FRAME);

	public static function documentOf(el:Element):Null<Document> {
		var w = windows.get(el);
		return w == null || w.foreign ? null : w.document;
	}

	public static function windowOf(doc:Document):Null<FrameWindow>
		return Std.isOfType(doc.defaultView, FrameWindow) ? cast doc.defaultView : null;

	public static function loadHtml(el:Element, url:String, html:String, headers:HeaderList):Void {
		var w = windows.get(el);
		if (w != null && !w.closed) show(w, url, html, headers);
	}

	// a link followed in el's document
	public static function follow(el:Element, href:String) {
		var w = windows.get(el);
		if (w != null && !w.foreign) Locations.follow(w.place, href);
	}

	// back and forward: no link's, so not told to onNavigate
	public static function navigateSilent(el:Element, url:String):Void {
		var w = windows.get(el);
		if (w != null) navigate(w, url);
	}

	// a link followed in a frame (a script's navigations, an ad's, are no step of the history)
	public static function link(w:FrameWindow, url:Url, source:Element):Void {
		var from = w.place.url(), same = url.fragment != null && url.href(true) == from.href(true);
		if (!w.closed && !w.initial && !same && url.scheme != "javascript" && url.href() != from.href() && onNavigate != null)
			onNavigate(w.element, url.href(), w.document.url);
		Locations.navigatePlace(w.place, url, from, false, source);
	}

	// HTML 7.1.5: find a non-closed nested browsing context by name (active subtree first, then top tree order)
	public static function findNamed(name:String, ?from:FrameWindow):Null<FrameWindow> {
		if (name == "") return null;
		if (from != null) {
			var sub = searchNamed(from, name);
			if (sub != null) return sub;
		}
		return searchNamed(Dom.window, name);
	}

	static function searchNamed(root:Window, name:String):Null<FrameWindow> {
		for (c in children(root)) {
			if (!c.closed && frameName(c) == name) return c;
			var sub = searchNamed(c, name);
			if (sub != null) return sub;
		}
		return null;
	}

	static function frameName(w:FrameWindow):String {
		if (w.script != null) {
			var g:JsObject = w.script;
			var v:Dynamic = g.getOwn("name");
			if (Std.isOfType(v, String)) return cast v;
		}
		return w.element.getAttribute("name") ?? "";
	}

	// deterministic slash-separated tree-order index path of a frame from the top document
	public static function keyOf(el:Element):String {
		var parts:Array<String> = [];
		var cur:Null<Element> = el;
		while (cur != null) {
			var doc = cur.ownerDocument;
			if (doc == null) break;
			var idx = 0, found = -1;
			var n = doc.firstChild;
			while (n != null) {
				if (n.nodeType == Node.ELEMENT_NODE) {
					var e:Element = cast n;
					if (isFrame(e)) {
						if (e == cur) {
							found = idx;
							break;
						}
						idx++;
					}
				}
				n = Node.following(n, doc);
			}
			if (found < 0) return "";
			parts.unshift(Std.string(found));
			var pw = windowOf(doc);
			cur = pw == null ? null : pw.element;
		}
		return parts.join("/");
	}

	public static function byKey(doc:Document, key:String):Null<Element> {
		if (key == "") return null;
		var segs = key.split("/");
		var curDoc:Null<Document> = doc;
		var el:Null<Element> = null;
		for (s in segs) {
			var want = Std.parseInt(s);
			if (want == null || want < 0 || curDoc == null) return null;
			var idx = 0;
			el = null;
			var n = curDoc.firstChild;
			while (n != null) {
				if (n.nodeType == Node.ELEMENT_NODE) {
					var e:Element = cast n;
					if (isFrame(e)) {
						if (idx == want) {
							el = e;
							break;
						}
						idx++;
					}
				}
				n = Node.following(n, curDoc);
			}
			if (el == null) return null;
			curDoc = documentOf(el);
		}
		return el;
	}

	static inline var DEPTH = 16;

	static final windows = new ObjectMap<Element, FrameWindow>();
	// (a window's own properties for its frames: window[0], window.name)
	static final members = new ObjectMap<Window, Map<String, Accessor>>();
	static var root:Null<Window> = null;

	public static function setup() {
		Element.custom = new FrameHooks(Element.custom);
		Dom.adopted = adopted;
		Nodes.writing = writing;
		Nodes.written = written;
		for (name in ["HTMLIFrameElement", "HTMLFrameElement"]) {
			var p = proto(name);
			attr(p, "contentWindow", t -> wrap(windows.get(self(t, Element))));
			attr(p, "contentDocument", t -> {
				var w = windows.get(self(t, Element));
				return w == null || w.foreign ? null : wrap(w.document);
			});
		}
		register(x -> if (!Std.isOfType(x, FrameWindow)) null else {
			var w:FrameWindow = cast x;
			w.foreign ? w.remote ?? (w.remote = remote(w)) : w.script ?? global(w);
		});
		adopted(Dom.document);
	}

	static function adopted(doc:Document) {
		for (w in [for (w in windows) w]) discard(w);
		if (root != null) for (k => a in members.get(root) ?? new Map()) drop(Dom.global, k, a);
		members.clear();
		root = Dom.window;
		describe(Dom.global, Dom.window);
		// (its frames load before its load event: the window's first listener)
		Dom.window.listen("load", _ -> flush(), doc, {once: true});
		Node.eachShadowIncluding(doc, e -> if (isFrame(e)) connected(e));
	}

	public static function connected(el:Element, atOnce = false) {
		var parent = el.ownerDocument.defaultView;
		if (parent == null || windows.exists(el) || !el.isConnected) return;
		var w = new FrameWindow(el, parent, blank(el.ownerDocument));
		w.place.go = url -> navigate(w, url);
		windows.set(el, w);
		locate(w);
		process(w);
		sync(parent);
		if (onDocument != null && !w.foreign) onDocument(w.element, w.document);
		// (a script's insertion of a blank frame loads it at once, HTML's initial insertion: a listener added after hears the next load)
		if (atOnce && w.pending && isBlank(el)) w.loading();
	}

	static function isBlank(el:Element):Bool {
		var src = StringTools.trim(el.getAttribute("src") ?? "");
		var hasSrcdoc = el.isHTML(Tags.IFRAME) && el.hasAttribute("srcdoc");
		return !hasSrcdoc && (src == "" || src == "about:blank");
	}

	public static function disconnected(el:Element) {
		var w = windows.get(el);
		if (w == null) return;
		discard(w);
		sync(w.parent);
	}

	public static function changed(el:Element, name:String) {
		var w = windows.get(el);
		if (w == null) return;
		switch name {
			case "name": sync(w.parent);
			case "srcdoc": if (el.isHTML(Tags.IFRAME)) process(w);
			case "src": if (!el.isHTML(Tags.IFRAME) || !el.hasAttribute("srcdoc")) process(w);
			case "marginwidth" | "marginheight" | "scrolling": if (onAttributes != null) onAttributes(el);
			case _:
		}
	}

	static function discard(w:FrameWindow) {
		w.closed = w.place.discarded = true;
		w.epoch++;
		w.pending = false;
		windows.remove(w.element);
		members.remove(w);
		if (onDisconnected != null) onDisconnected(w.element);
		Dom.unload(w);
		MutationObserver.forget(w.document);
		for (c in [for (c in windows) if (c.parent == w) c]) discard(c);
	}

	// what the element's attributes say it shows
	static function process(w:FrameWindow) {
		var srcdoc = w.element.isHTML(Tags.IFRAME) ? w.element.getAttribute("srcdoc") : null;
		if (srcdoc != null) return load(w, "about:srcdoc", false, done -> done(srcdoc, []));
		var src = StringTools.trim(w.element.getAttribute("src") ?? "");
		var url = src == "" ? null : Url.parse(src, Url.parse(w.element.ownerDocument.baseUrl()));
		navigate(w, url == null ? "about:blank" : url.href());
	}

	static function navigate(w:FrameWindow, href:String) {
		if (w.closed) return;
		var url = Url.parse(href), own = Messages.originOf(w.parent);
		// (frame-src, the parent's policies: blocked, a network error's document, opaque to the parent)
		var scheme = url == null ? "about" : url.scheme;
		if (scheme != "about" && scheme != "javascript" && Policies.request(w.element.ownerDocument, w.element, w.element.localName == "frame" ? "frame" : "iframe", href))
			return load(w, href, true, done -> done("", []));
		switch scheme {
			case "about": load(w, href, false, done -> done("", []));
			case "javascript": load(w, w.document.url, false, null);
			case "data": load(w, href, true, done -> done("", []));
			case "blob":
				// (read now: a page revokes its URL right after)
				var blob = ObjectUrl.resolve(href);
				load(w, href, Messages.originOfUrl(href) != own, done -> done(blob == null ? "" : new TextDecoder().decode(blob.data), []));
			case _:
				var foreign = url.origin() != own || own == "null";
				load(w, href, foreign, done -> if (!foreign && fetch != null && !nested(w, href)) fetch(href, done));
		}
	}

	// (a page inside itself, or frames too deep: not loaded)
	static function nested(w:FrameWindow, href:String):Bool {
		var p = w.parent, depth = 0;
		while (Std.isOfType(p, FrameWindow)) {
			var f:FrameWindow = cast p;
			if (f.document.url == href || ++depth == DEPTH) return true;
			p = f.parent;
		}
		return Dom.document.url == href;
	}

	// (content null: the document stays; else it gives the document's source, at once or later)
	static function load(w:FrameWindow, url:String, foreign:Bool, content:Null<((String, HeaderList) -> Void) -> Void>) {
		var tokens = w.element.getAttribute("sandbox")?.toLowerCase().split(" ");
		var opaque = tokens != null && !tokens.contains("allow-same-origin");
		w.scripted = tokens == null || tokens.contains("allow-scripts");
		w.foreign = foreign || opaque;
		if (w.foreign && !w.initial) {
			end(w, w.document);
			for (c in [for (c in windows) if (c.parent == w) c]) discard(c);
			w.initial = true;
			w.show(blank(w.element.ownerDocument));
			w.script = null;
			locate(w);
		}
		w.origin = opaque ? "null" : Messages.originOfUrl(url);
		w.pending = true;
		var epoch = ++w.epoch;
		function loaded(html:String, headers:HeaderList) {
			if (w.closed || w.epoch != epoch) return;
			if (!w.foreign && content != null && !(w.initial && html == "")) show(w, url, html, headers) else if (!w.foreign && run != null) run(w, true);
			if (w.closed || w.epoch != epoch) return;
			var e = new Event("load");
			e.isTrusted = true;
			w.firing = true;
			Dom.within(w.parent, () -> w.element.dispatch(e));
			w.firing = false;
		}
		w.loading = () -> {
			w.pending = false;
			if (w.closed || w.epoch != epoch) return;
			if (content == null) loaded("", []) else content(loaded);
		};
		later(() -> if (w.pending && w.epoch == epoch) w.loading());
	}

	static function later(f:() -> Void)
		call(Builtins.globals.get("setImmediate"), undef(), [Builtins.native("", 0, (_, _, _) -> {
			f();
			return undef();
		})]);

	static function flush()
		while (true) {
			var waiting = [for (w in windows) if (w.pending) w];
			if (waiting.length == 0) return;
			for (w in waiting) if (w.pending) w.loading();
		}

	static function show(w:FrameWindow, url:String, html:String, headers:HeaderList) {
		for (c in [for (c in windows) if (c.parent == w) c]) discard(c);
		var doc = html == "" ? blank(w.element.ownerDocument) : helder.engine.dom.Dom.parse(html, null, true, w.element.ownerDocument.scripting);
		var was = w.document;
		doc.url = url;
		// (a local document's policies its parent's, HTML's policy container inherited; else its response's)
		if (local(url)) Policies.inherit(doc, w.element.ownerDocument) else {
			Policies.deliver(doc, url, headers);
			// (frame-ancestors, the response's own: blocked, the navigation's result an error document, opaque)
			if (Policies.ancestors(doc, url, ancestors(w))) {
				w.foreign = true;
				w.origin = "null";
				doc = blank(w.element.ownerDocument);
				doc.url = url;
			}
			// (sandbox: HTML's CSP-derived sandboxing flags, with the element's: no scripts, an opaque origin)
			var flags = doc.csp?.sandbox();
			if (flags != null) {
				if (!flags.contains("allow-scripts")) w.scripted = false;
				if (!flags.contains("allow-same-origin")) {
					w.foreign = true;
					w.origin = "null";
				}
			}
		}
		Policies.parsed(doc);
		if (StringTools.startsWith(url, "about:")) doc.fallbackBaseUrl = w.element.ownerDocument.baseUrl();
		w.show(doc);
		locate(w);
		if (onDocument != null && !w.foreign) onDocument(w.element, doc);
		// (the first document's window is the next one's too; later ones get a clean one, the same object to others)
		if (!w.initial) end(w, was);
		if (w.script != null) fill(w, w.script);
		w.initial = false;
		Node.eachShadowIncluding(doc, e -> if (isFrame(e)) connected(e));
		if (run != null) run(w, true);
	}

	// (the origins of the documents a frame is in, nearest first: CSP's frame-ancestors)
	static function ancestors(w:FrameWindow):Array<String> {
		var frames = [], doc = w.element.ownerDocument, f = windowOf(doc);
		while (f != null) {
			frames.push(f);
			doc = f.element.ownerDocument;
			f = windowOf(doc);
		}
		// (the top's, doc now; a frame's its own where it is foreign, else the top's: only same-origin frames load)
		var top = Messages.originOfUrl(doc.url);
		return [for (f in frames) f.foreign ? f.origin : top].concat([top]);
	}

	// (a document's program over: its listeners, globals and timers gone)
	static function end(w:FrameWindow, doc:Document) {
		Dom.unload(w);
		MutationObserver.forget(doc);
		w.listeners = null;
		w.scope = null;
		w.registry = null;
		var g:JsDom = w.script;
		if (g == null) return;
		for (k in Objects.ownPropertyKeys(g)) g.removeOwn(k);
		g.handlers = null;
	}

	static function blank(owner:Document):Document {
		var doc = Document.html();
		for (name in ["head", "body"]) (doc.documentElement ?? doc.appendChild(doc.createElement("html"))).appendChild(doc.createElement(name));
		doc.fallbackBaseUrl = owner.baseUrl();
		Policies.inherit(doc, owner);
		return doc;
	}

	// (Fetch's local schemes)
	static function local(url:String):Bool {
		var scheme = Url.parse(url)?.scheme;
		return scheme == null || scheme == "about" || scheme == "blob" || scheme == "data";
	}

	static function locate(w:FrameWindow)
		(wrap(w.document) : JsObject).setOwn("location", new Accessor(Builtins.native("get location", 0,
			(t, _, _) -> w.closed || t != w.document.script ? null : call(w.location.getter, undef(), [])), w.location.setter), Attr.LOCKED);

	// (open(), or a write() to a document whose parser is done: emptied first, what was to load dropped)
	static function writing(doc:Document):Null<TreeBuilder> {
		var w = frameOf(doc);
		if (w == null || w.writer != null) return w?.writer;
		w.pending = false;
		w.epoch++;
		while (doc.firstChild != null) doc.removeChild(doc.firstChild);
		return w.writer = TreeBuilder.writer(doc);
	}

	static function written(doc:Document) {
		var w = frameOf(doc);
		if (w == null || w.writer == null) return;
		w.writer.close();
		w.writer = null;
		w.initial = false;
		if (onDocument != null && !w.foreign) onDocument(w.element, doc);
		var epoch = w.epoch;
		if (run != null) run(w, w.firing);
		// (written by its load's listener: no other load, HTML's mute iframe load)
		if (!w.firing && !w.closed && w.epoch == epoch) load(w, doc.url, false, null);
	}

	static function frameOf(doc:Document):Null<FrameWindow>
		return Std.isOfType(doc.defaultView, FrameWindow) ? cast doc.defaultView : null;

	// --- a window's members

	static function global(w:FrameWindow):JsDom {
		var g = new JsDom(proto("Window"), w);
		w.script = g;
		fill(w, g);
		return g;
	}

	static function fill(w:FrameWindow, g:JsDom) {
		for (k => v in Builtins.globals) g.setOwn(k, v, Attr.HIDDEN);
		var constants:Map<String, Dynamic> = ["undefined" => undef(), "NaN" => Math.NaN, "Infinity" => Math.POSITIVE_INFINITY];
		for (k => v in constants) g.setOwn(k, v, Attr.HIDDEN | Attr.READONLY | Attr.LOCKED);
		for (k in ["globalThis", "self"]) g.setOwn(k, g, Attr.HIDDEN);
		g.setOwn("window", g, Attr.READONLY | Attr.LOCKED);
		g.setOwn("document", wrap(w.document), Attr.READONLY | Attr.LOCKED);
		g.setOwn("location", w.location, Attr.LOCKED);
		g.setOwn("name", w.element.getAttribute("name") ?? "");
		g.setOwn("history", new Accessor(Builtins.native("get history", 0, (_, _, _) -> w.history ??= Locations.historyOf(w.place)), null));
		if (elements != null) g.setOwn("customElements", new Accessor(Builtins.native("get customElements", 0, (_, _, _) -> elements(w)), null));
		// (the program's selection is not a frame's)
		g.removeOwn("getSelection");
		g.setOwn("event", Dom.global.getOwn("event"));
		for (k in ["devicePixelRatio", "screen"]) if (Dom.global.hasOwn(k)) g.setOwn(k, Dom.global.getOwn(k));
		replaceable(g, "innerWidth", () -> getNamed(wrap(w.element), "clientWidth"));
		replaceable(g, "innerHeight", () -> getNamed(wrap(w.element), "clientHeight"));
		for (k in "scrollX scrollY pageXOffset pageYOffset".split(" ")) replaceable(g, k, () -> 0.0);
		for (k in ["scroll", "scrollTo", "scrollBy"]) g.setOwn(k, Builtins.native(k, 0, (_, _, _) -> undef()));
		describe(g, w);
		members.remove(w);
		sync(w);
		if (made != null) made(w, g);
	}

	static function describe(g:JsObject, w:Window) {
		var f:Null<FrameWindow> = Std.isOfType(w, FrameWindow) ? cast w : null;
		replaceable(g, "parent", () -> f == null ? g : f.closed ? null : wrap(f.parent));
		replaceable(g, "frames", () -> g);
		replaceable(g, "length", () -> int(children(w).length));
		replaceable(g, "origin", () -> Messages.originOf(w));
		g.setOwn("closed", new Accessor(Builtins.native("get closed", 0, (_, _, _) -> f != null && f.closed), null));
		g.setOwn("frameElement", new Accessor(Builtins.native("get frameElement", 0, (_, _, _) -> f == null || f.closed ? null : wrap(f.element)), null));
		g.setOwn("top", new Accessor(Builtins.native("get top", 0, (_, _, _) -> f != null && f.closed ? null : Dom.global), null), Attr.LOCKED);
	}

	// ([Replaceable]: a script's own value of that name takes its place)
	static function replaceable(g:JsObject, name:String, get:() -> Dynamic):Accessor {
		var a = new Accessor(Builtins.native("get " + name, 0, (_, _, _) -> get()), Builtins.native("set " + name, 1, (_, a, _) -> {
			g.setOwn(name, arg(a, 0));
			return undef();
		}));
		g.setOwn(name, a);
		return a;
	}

	// (in tree order, a shadow tree's left out)
	static function children(w:Window):Array<FrameWindow> {
		var doc = Std.isOfType(w, FrameWindow) ? (cast w : FrameWindow).document : Dom.document;
		// (a frameset is its document's body)
		var list = doc.getElementsByTagName(doc.body != null && doc.body.isHTML(Tags.FRAMESET) ? "frame" : "iframe");
		return [for (i in 0...list.length) {
			var c = windows.get(list.item(i));
			if (c != null) c;
		}];
	}

	static function sync(w:Window) {
		var g:Null<JsObject> = w == Dom.window ? Dom.global : w.script;
		if (g == null || Std.isOfType(w, FrameWindow) && (cast w : FrameWindow).closed) return;
		for (k => a in members.get(w) ?? new Map()) drop(g, k, a);
		var now = new Map<String, Accessor>();
		for (i => c in children(w)) for (k in [Std.string(i), c.element.getAttribute("name") ?? ""])
			if (k != "" && !g.hasOwn(k)) {
				now.set(k, replaceable(g, k, () -> wrap(c)));
				g.setOwn(k, now.get(k), Attr.HIDDEN);
			}
		members.set(w, now);
	}

	static function drop(g:JsObject, k:String, a:Accessor)
		if (g.hasOwn(k) && g.getOwn(k) == a) g.removeOwn(k);

	// --- another origin's window (HTML 7.2.1.3)

	static function remote(w:FrameWindow):Dynamic {
		var target = new JsDom(proto("Window"), w);
		var proxy:Dynamic = null;
		function denied():Dynamic
			return throw wrap(new DOMException("Blocked a frame with origin \"" + Messages.mainOrigin() + "\" from accessing a cross-origin frame.", "SecurityError"));
		function go(url:Dynamic):Dynamic
			return call(w.location.setter, undef(), [url]);
		var nothing = Builtins.native("", 0, (_, _, _) -> undef());
		var post = Builtins.native("postMessage", 1, (_, a, _) -> call(getNamed(proto("Window"), "postMessage"), target, a));
		var location = guarded(denied, k -> switch k {
			case "replace": Builtins.native("replace", 1, (_, a, _) -> go(arg(a, 0)));
			case "then": undef();
			case _: denied();
		}, (k, v) -> k == "href" ? go(v) : denied());
		return proxy = guarded(denied, k -> switch k {
			case "window" | "self" | "frames": proxy;
			case "parent": w.closed ? null : wrap(w.parent);
			case "top": w.closed ? null : wrap(Dom.window);
			case "opener": null;
			case "length": (0.0 : Dynamic);
			case "closed": (w.closed : Dynamic);
			case "location": location;
			case "postMessage": post;
			case "focus" | "blur" | "close": nothing;
			case "then": undef();
			case _: denied();
		}, (k, v) -> k == "location" ? go(v) : denied());
	}

	// (a symbol read is undefined: printing one, comparing it)
	static function guarded(denied:() -> Dynamic, get:String->Dynamic, set:(String, Dynamic) -> Dynamic):Dynamic {
		var handler = new JsObject(Builtins.ObjectProto);
		function trap(name:String, f:Array<Dynamic>->Dynamic)
			handler.setOwn(name, Builtins.native(name, 0, (_, a, _) -> f(a)));
		trap("get", a -> Std.isOfType(a[1], String) ? get(a[1]) : undef());
		trap("set", a -> {
			set(Std.isOfType(a[1], String) ? a[1] : "", a[2]);
			return true;
		});
		trap("getPrototypeOf", _ -> null);
		trap("setPrototypeOf", a -> a[1] == null);
		trap("preventExtensions", _ -> false);
		trap("ownKeys", _ -> array([]));
		for (name in "has deleteProperty defineProperty getOwnPropertyDescriptor".split(" ")) trap(name, _ -> denied());
		var proxy = Builtins.globals.get("Proxy");
		return construct(proxy, [new JsObject(null), handler], proxy);
	}
}

// (the DOM's changes, as custom elements hear them: an iframe's here, every element's on to the registry)
@:access(helder.engine.dom.Element)
class FrameHooks implements CustomHooks {
	public var next:Null<CustomHooks>;

	public function new(next:Null<CustomHooks>)
		this.next = next;

	public function connected(el:Element) {
		if (Iframes.isFrame(el)) Iframes.connected(el, true);
		if (next != null) next.connected(el);
	}

	public function disconnected(el:Element) {
		if (Iframes.isFrame(el)) Iframes.disconnected(el);
		if (next != null) next.disconnected(el);
	}

	public function adopted(el:Element, old:Document, now:Document)
		if (next != null) next.adopted(el, old, now);

	public function attributeChanged(el:Element, name:String, old:Null<String>, value:Null<String>, namespace:Null<String>) {
		if (namespace == null && Iframes.isFrame(el)) Iframes.changed(el, name);
		if (next != null) next.attributeChanged(el, name, old, value, namespace);
	}

	public function shadowDisabled(el:Element):Bool
		return next != null && next.shadowDisabled(el);
}
