import haxe.io.Bytes;
import helder.core.Bitmap;
import helder.core.Color;
import helder.core.async.Loop;
import helder.core.graph.Atoms;
import helder.engine.css.CssUrl;
import helder.engine.dom.Document;
import helder.engine.dom.Element;
import helder.engine.ui.Clock;
import helder.engine.ui.Page;
import helder.engine.ui.ScreenContext;
import helder.engine.ui.box.CascadeStyles;
import helder.engine.ui.box.DocumentView.DocumentViewOptions;

using StringTools;

// A document as it is asked for, html or a url's
typedef Source = {
	?html:String,
	?url:String,
	?baseUrl:String,
	?width:Float,
	?height:Float,
	?scale:Float,
	?js:Bool,
	?dark:Bool,
	?waitMs:Float,
	?css:String
}

typedef Picture = {width:Int, height:Int, bytes:Bytes}

// A page without a window. A worker's has a clock of its own that only
// advance moves (timers, frames, Date and animations with it; it stands
// still while a reply is awaited); a live one (Cdp's) the system's.
@:access(helder.engine.ui.Page)
@:access(helder.engine.ui.box.DocumentView)
class Tab {
	static inline var FRAME = 1 / 60;
	static inline var PIXELS = 1 << 28;
	// seconds a page's replies are waited for, and those of one with a stream open
	static inline var REPLIES = 10.0;
	static inline var STREAMS = 0.5;

	public final shared:Shared;
	public final context:ScreenContext;
	public final live:Bool;
	public var page(default, null):Null<Page> = null;
	public var url(default, null) = "about:blank";
	public var base(default, null) = "about:blank";
	public var dark = false;

	// what was asked for and not there: fetched together, then shown
	final missing:Array<{url:String, kind:String}> = [];
	var fontsDue = false;
	// (the base of the document shown)
	var shown = "";

	public function new(shared:Shared, live = false) {
		this.shared = shared;
		this.live = live;
		// (no store: timers on the loop's clock)
		context = new ScreenContext("page", true, live ? null : new Atoms("page"));
		@:privateAccess context.now = 0.0;
		if (!live) context.epoch = Date.now().getTime();
		Page.now = live ? haxe.Timer.stamp : () -> context.now;
		Script.clock = live ? null : () -> context.now;
	}

	// a document reads files only where it is one
	public static function allowed(url:String, base:String):Bool
		return !url.startsWith("file:") || base.startsWith("file:");

	// Its document parsed, styled, its resources loaded and its scripts run
	// (stages: what a live one tells its clients; current: false once another is asked for).
	public function open(s:Source, ?current:Void->Bool, ?committed:Void->Void, ?parsed:Void->Void) {
		var is = current ?? () -> true, html = s.html;
		url = s.url ?? s.baseUrl ?? "about:blank";
		if (html == null) {
			if (s.url == null) throw "html or url is needed";
			if (url == "about:blank") html = "" else {
				if (!Net.remote(url)) throw 'Not an http, https or file URL: $url';
				var r = shared.net.document(url), hash = url.indexOf("#");
				url = r.url.indexOf("#") < 0 && hash >= 0 ? r.url + url.substr(hash) : r.url;
				html = Net.decode(r.bytes, r.charset);
			}
		}
		if (!is()) return;
		var doc = helder.engine.dom.Dom.parse(html);
		base = baseOf(doc, url.split("#")[0]);
		doc.url = url;
		if (s.css != null && s.css != "") {
			var style = doc.createElement("style");
			style.textContent = s.css;
			(doc.head ?? doc.documentElement).appendChild(style);
		}
		var js = s.js != false;
		prefetch(doc, js);
		if (!is()) return;
		Script.reset();
		mount(doc, s);
		if (committed != null) committed();
		if (js) {
			Script.adopt(page.document, shared.net);
			// (what they measure: its images and fonts there)
			if (elements(page.document, "script").length > 0) layout();
			Script.run(page.document, base, shared.net, is, parsed ?? () -> {});
		} else if (parsed != null) parsed();
		if (!is()) return;
		settle();
		if (s.waitMs != null && s.waitMs > 0) advance(s.waitMs / 1000);
	}

	static function baseOf(doc:Document, url:String):String {
		for (b in elements(doc, "base")) if (b.hasAttribute("href")) return CssUrl.resolve(url, b.getAttribute("href"));
		return url;
	}

	function mount(doc:Document, s:Source) {
		missing.resize(0);
		fontsDue = false;
		if (page != null) Leftovers.clear(page.document, shown);
		shown = base;
		Leftovers.give(elements(doc, "style"), base);
		var p = page;
		if (p == null || !live) {
			var o:DocumentViewOptions = {
				url: base,
				fonts: shared.fonts,
				load: load,
				image: image,
				font: font,
				resolution: s.scale ?? 1.0,
				scheme: s.dark == true ? "dark" : "light",
				prefs: {pointer: "fine", anyPointer: "fine", hover: "hover", anyHover: "hover", reducedMotion: false, contrast: "no-preference", forcedColors: false, invertedColors: false}
			};
			p = page = new Page(s.width ?? 1280, s.height ?? 720, doc, o);
			doc.url = url;
			doc.host = new Host(p);
			p.scale = s.scale ?? 1.0;
			p.dark = dark = s.dark == true;
			// (no scrollbars drawn)
			p.nativeBars = true;
			p.view.spare = shared.inlined();
			shared.lend(p.painter);
			return;
		}
		// (a live page's clients hold on to it: its document's content swapped, its listeners let go)
		var d = p.document;
		p.options.url = base;
		@:privateAccess d.mode = doc.mode;
		d.url = url;
		@:privateAccess d.listeners = null;
		p.view.navigated();
		d.documentElement.replaceWith(d.adoptNode(doc.documentElement));
		relayout();
		p.scrollTo(0, 0);
	}

	// ---- resources

	function prefetch(doc:Document, js:Bool) {
		var sheets = [], scripts = [], images = [];
		function add(to:Array<String>, href:Null<String>) {
			if (href == null || href.trim() == "") return;
			var u = CssUrl.resolve(base, href.trim());
			if (Net.remote(u) && allowed(u, url)) to.push(u);
		}
		for (el in elements(doc, "link")) {
			var rel = (el.getAttribute("rel") ?? "").toLowerCase();
			if (rel.indexOf("stylesheet") >= 0) add(sheets, el.getAttribute("href"));
			else if (js && rel == "modulepreload") add(scripts, el.getAttribute("href"));
		}
		if (js) for (el in elements(doc, "script")) add(scripts, el.getAttribute("src"));
		for (el in elements(doc, "img")) if (el.getAttribute("loading") != "lazy" && !el.hasAttribute("srcset")) add(images, el.getAttribute("src"));
		shared.net.all(sheets.concat(scripts).concat(images), "Other");
	}

	static function elements(doc:Document, tag:String):Array<Element> {
		var list = doc.getElementsByTagName(tag);
		return [for (i in 0...list.length) list.item(i)];
	}

	function load(u:String):Null<String> {
		if (!Net.remote(u) || !allowed(u, url)) return null;
		// (an SVG image's; a sheet the cascade can't do without)
		if (u.split("#")[0].split("?")[0].toLowerCase().endsWith(".svg") && !shared.net.has(u)) return miss(u, "Image");
		return shared.net.text(u, "Stylesheet");
	}

	function image(u:String):Null<Bitmap> {
		if (!Net.remote(u) || !allowed(u, url)) return null;
		if (!shared.net.has(u)) return miss(u, "Image");
		var b = shared.net.peek(u);
		return b == null ? null : shared.image(u, b);
	}

	function font(u:String):Null<Bytes> {
		if (!Net.remote(u) || !allowed(u, url)) return null;
		if (!shared.net.has(u)) fontsDue = true;
		return shared.net.peek(u);
	}

	function miss<T>(u:String, kind:String):Null<T> {
		missing.push({url: u, kind: kind});
		return null;
	}

	// what the last layout and paint missed fetched; whether there is anything new to show
	public function fetch():Bool {
		var any = false;
		if (fontsDue) {
			fontsDue = false;
			var styles = Std.downcast(page.view.styles, CascadeStyles);
			var due = styles == null ? [] : due(styles.css.fontFaces);
			if (due.length > 0) {
				shared.net.all(due, "Font");
				fontsDue = false;
				page.view.reloadFonts();
				// (what is still not there is not wanted)
				fontsDue = false;
				relayout();
				any = true;
			}
		}
		if (missing.length == 0) return any;
		var all = missing.splice(0, missing.length);
		shared.net.all([for (m in all) m.url], "Image");
		for (m in all) {
			page.view.loaded.remove(m.url);
			page.view.svgs.remove(m.url);
		}
		if (page.view.styles != null) page.view.recascade(page.view.cascade);
		relayout();
		return true;
	}

	function due(rules:Array<helder.engine.css.CssSheet.CssFontFace>):Array<String>
		return [for (u in Fonts.wanted(rules, () -> page.document.documentElement.textContent + ASCII)) if (Net.remote(u) && allowed(u, url) && !shared.net.has(u)) u];

	static inline var ASCII = " 0123456789•…“”";

	function relayout() {
		page.laidWidth = page.laidHeight = Math.NaN;
		page.stale = true;
		page.pending = null;
		page.requestFrame();
	}

	// laid out whole, with what it shows
	public function layout() {
		for (_ in 0...4) {
			page.update();
			page.view.finish();
			page.measure();
			if (!fetch()) break;
		}
	}

	// ---- time

	// what is due now run: replies awaited, timers of no delay, two frames' callbacks
	function settle() {
		layout();
		if (!live) for (_ in 0...2) {
			replies();
			due0();
			Clock.tick(context.now);
			page.update();
		}
	}

	// (setTimeout's least delay is 1 ms: those, and what they set in turn, up to a frame's worth)
	function due0() {
		var start = context.now;
		run(start + 0.004);
		@:privateAccess context.now = start;
	}

	// the clock moved on, its timers and frames on the way
	public function advance(seconds:Float)
		to(context.now + seconds);

	public function to(end:Float) {
		while (context.now < end - 1e-9) {
			var next = Math.min(end, context.now + FRAME);
			run(next);
			Clock.tick(next);
			replies();
			page.update();
		}
	}

	// (the timers due by end, each at its time)
	function run(end:Float) {
		var count = 0;
		while (count++ < 10000) {
			var at = context.nextTimer();
			if (at > end) break;
			@:privateAccess context.now = Math.max(context.now, at);
			try @:privateAccess Clock.timers(context, context.now) catch (e:Dynamic) helder.js.dom.Dom.report(e);
			replies();
		}
		@:privateAccess context.now = Math.max(context.now, end);
	}

	// (requests in flight awaited, the clock standing still)
	function replies() {
		Script.turn();
		var loop = Loop.current(), since = haxe.Timer.stamp();
		while (loop.alive() && haxe.Timer.stamp() - since < (Script.streaming() ? STREAMS : REPLIES)) {
			loop.turn(0.01);
			Script.turn();
		}
	}

	// ---- output

	public var height(get, never):Float;

	function get_height():Float
		return Math.max(page.height, Math.ceil(page.docHeight - 0.01));

	// drawn as a PNG: the viewport, or the document whole, or a rectangle of either (x, y, width, height)
	public function png(full = false, ?clip:Array<Float>):Picture {
		layout();
		var size = paint(full);
		for (_ in 0...4) {
			if (!fetch()) break;
			layout();
			size = paint(full);
		}
		var x = 0, y = 0, w = size.width, h = size.height;
		if (clip != null) {
			x = within(clip[0], w);
			y = within(clip[1], h);
			w = within(clip[0] + clip[2], w) - x;
			h = within(clip[1] + clip[3], h) - y;
			if (w < 1 || h < 1) throw "Nothing of the page is in the clip";
		}
		return {width: w, height: h, bytes: Png.encode(shared.canvas, x, y, w, h)};
	}

	function within(v:Float, max:Int):Int
		return Std.int(Math.max(0, Math.min(Math.round(v * page.scale), max)));

	// (scrolled, what is drawn whole starts at the document's top)
	function paint(full:Bool):{width:Int, height:Int} {
		var tall = page.height;
		// (the viewport's layout kept, vh and fixed boxes with it: only what is drawn is taller)
		var sy = page.scrollY;
		if (full) {
			page.scrollY = 0;
			view(height);
		}
		var w = Math.round(page.width * page.scale), h = Math.round(page.height * page.scale);
		if (w < 1 || h < 1 || w * (h : Float) > PIXELS) {
			page.scrollY = sy;
			view(tall);
			throw 'Too large to draw: $w by $h pixels';
		}
		var c = shared.canvas;
		c.scale = page.scale;
		Tiles.match(page.view.tree?.root);
		c.begin(w, h, dark ? Color.rgb(0x121212) : Color.WHITE);
		page.paint(c);
		// (glyphs the atlas had no room for)
		if (c.again) {
			c.begin(w, h, dark ? Color.rgb(0x121212) : Color.WHITE);
			page.paint(c);
		}
		if (full) {
			page.scrollY = sy;
			view(tall);
		}
		return {width: w, height: h};
	}

	function view(h:Float) {
		if (h == page.height) return;
		page.height = page.laidHeight = h;
		page.stale = true;
		page.pending = null;
	}

	public function close() {
		context.run(release);
		if (context.atoms != null) context.atoms.dispose();
	}

	function release() {
		Script.reset();
		if (page == null) return;
		for (u => b in page.view.loaded) if (b != null && u.startsWith("data:")) shared.keep(u, null, b);
		shared.take(page.painter);
		page.dispose();
		page.view.navigated();
		Leftovers.clear(page.document, shown);
		page = null;
		shared.trim();
	}
}
