import haxe.io.Bytes;
import helder.core.async.Async;
import helder.web.async.http.Client;
import helder.engine.css.CssUrl;
import helder.app.ui.UiWindow;
import helder.app.ui.PageAgent;

// The devtools lane's browser (tests/devtools/clients.mjs): one window that
// loads a page, its subresources fetched first and its scripts run by the
// interpreter, as the helder browser does (its Main.hx, without the toolbar
// and footer: a page as served), and says what it does to the devtools
// (PageAgent: navigate and reload, navigated, contentLoaded, loaded). Built
// with -D helder.devtools: --remote-debugging-port=<port> serves the protocol.
//   Browser [--remote-debugging-port=<port>] [url or file]
class Browser {
	static var view:UiWindow;
	static var current = "about:blank";
	static final cache = new Map<String, Null<Bytes>>();
	static var js = false;

	static function main() {
		helder.engine.ui.HtmlOpen.use();
		view = UiWindow.open(null, {title: "helder", width: 1000, height: 700, ref: w -> w.page.onLink = (url, _) -> show(url)});
		PageAgent.hosts.set(view, {navigate: show, reload: () -> {
			cache.clear();
			show(current);
		}});
		var first = Lambda.find(Sys.args(), a -> !StringTools.startsWith(a, "--"));
		show(first == null ? "about:blank" : address(first));
		UiWindow.loop();
	}

	static function address(s:String):String {
		s = StringTools.trim(s);
		if (~/^[a-z][a-z0-9+.-]*:/i.match(s)) return s;
		if (StringTools.startsWith(s, "/") || StringTools.startsWith(s, ".") || sys.FileSystem.exists(s))
			return "file://" + sys.FileSystem.absolutePath(s);
		return "https://" + s;
	}

	static function show(url:String) {
		current = url;
		var page = url.split("#")[0];
		var t0 = haxe.Timer.stamp();
		var html = page == "about:blank" ? "<!doctype html><title>helder</title>" : text(page, "Document") ?? '<!doctype html><title>Not loaded</title><p>Could not load <code>${StringTools.htmlEscape(page)}</code>';
		var base = page, b = ~/<base\s[^>]*href=["']?([^"' >]+)/i;
		if (b.match(html)) base = CssUrl.resolve(page, b.matched(1));
		prefetch(html, base);
		var o:Dynamic = @:privateAccess view.page.view.options;
		o.url = base;
		o.load = (u:String) -> text(u, "Stylesheet");
		o.image = (u:String) -> {
			var bytes = get(u, "Image");
			bytes == null ? null : try helder.web.image.Image.decode(bytes).toBitmap() catch (_:Dynamic) null;
		};
		o.font = (u:String) -> get(u, "Font");
		var doc = view.document, parsed = helder.engine.dom.Dom.parse(html);
		@:privateAccess doc.mode = parsed.mode;
		doc.documentElement.replaceWith(doc.adoptNode(parsed.documentElement));
		var title = parsed.title;
		view.window.title = title != null && title != "" ? title : page;
		view.page.scrollTo(0, 0);
		PageAgent.navigated(view, url);
		scripts(base);
		Sys.println('${Math.round((haxe.Timer.stamp() - t0) * 1000)} ms  $url');
	}

	// (a page's classic scripts and modules, in document order after it is parsed, then its events)
	static function scripts(base:String) {
		if (!js) {
			js = true;
			helder.js.Seed.libInit();
			// (the scripts' timers and promises on helder.core.async's loop, which the window's turns)
			helder.js.Interop.hostLoop();
			helder.js.Seed.libInstallAll();
			helder.js.Seed.libInstallDom();
			helder.js.Seed.libInstallDomFrames();
			helder.js.Seed.libInstallDomOpen();
			helder.js.Seed.libInstallDomClipboard();
			helder.js.Seed.libInstallDomCanvas();
			helder.js.Seed.libInstallDomMessaging();
			helder.js.Seed.libInstallDomStyle();
			helder.js.Seed.libInstallDomForms();
			helder.js.Seed.libInstallWebUrl();
			helder.js.Seed.libInstallDomLocation();
			helder.js.Seed.libInstallDomCookie();
			helder.js.Seed.libInstallDomSelection();
			helder.js.eval.Eval.install();
			helder.js.eval.Modules.install();
			helder.js.eval.Modules.fetch = u -> try text(u, "Script") catch (_:Dynamic) null;
			@:privateAccess helder.engine.dom.Document.pending = null;
		}
		var doc = view.document;
		helder.js.dom.Dom.adopt(doc);
		var elements = [];
		@:privateAccess helder.js.eval.Scripts.walk(doc, elements);
		for (el in elements) @:privateAccess helder.js.eval.Scripts.handlers(doc, el);
		var deferred = [], modules = [];
		function run(el:helder.engine.dom.Element) {
			var src = el.getAttribute("src");
			var url = src == null ? base : @:privateAccess helder.js.eval.Scripts.resolve(src, base);
			var code = src == null ? el.textContent ?? "" : (try text(url, "Script") catch (_:Dynamic) null);
			if (code == null) return;
			try helder.js.eval.Eval.script(code, url) catch (_:Dynamic) {};
		}
		for (el in elements) {
			if (el.localName != "script") continue;
			var type = StringTools.trim((el.getAttribute("type") ?? "").toLowerCase());
			if (type == "importmap") try helder.js.eval.Modules.importMap(el.textContent ?? "", base) catch (_:Dynamic) {}
			else if (type == "module") modules.push(el);
			else if (!@:privateAccess helder.js.eval.Scripts.classic(type) || el.hasAttribute("nomodule")) continue;
			else if (el.getAttribute("src") != null && (el.hasAttribute("defer") || el.hasAttribute("async"))) deferred.push(el);
			else run(el);
		}
		for (el in deferred) run(el);
		var n = 0;
		for (el in modules) {
			var src = el.getAttribute("src");
			try {
				var M = helder.js.eval.Modules;
				var m = src != null ? M.load(@:privateAccess helder.js.eval.Scripts.resolve(src, base)) : M.compile(base + "#module" + n++, el.textContent ?? "");
				M.link(m);
				M.evaluate(m);
			} catch (e:Dynamic) helder.js.Inspect.report(e, false);
		}
		doc.dispatchEvent(new helder.engine.dom.Event("DOMContentLoaded", {bubbles: true}));
		PageAgent.contentLoaded(view);
		helder.js.dom.Dom.window.dispatchEvent(new helder.engine.dom.Event("load"));
		PageAgent.loaded(view);
	}

	// (the stylesheets and images a page names, fetched before it is shown: the engine reads them as it lays out)
	static function prefetch(html:String, base:String) {
		var sheets = [], others = [];
		var link = ~/<link\b[^>]*>/gi, img = ~/<img\b[^>]*\bsrc=["']?([^"' >]+)/gi;
		link.map(html, m -> {
			var tag = m.matched(0), href = ~/\bhref=["']?([^"' >]+)/i;
			if (~/rel=["']?[^"'>]*stylesheet/i.match(tag) && href.match(tag)) sheets.push(CssUrl.resolve(base, StringTools.htmlUnescape(href.matched(1))));
			return "";
		});
		img.map(html, m -> {
			others.push(CssUrl.resolve(base, StringTools.htmlUnescape(m.matched(1))));
			return "";
		});
		for (u in sheets) text(u, "Stylesheet");
		var todo = [for (u in others) if (!cache.exists(u) && !StringTools.startsWith(u, "data:")) u];
		while (todo.length > 0) {
			var batch = todo.splice(0, 8);
			var got = Async.run(_ -> Async.all([for (u in batch) Async.launch(_ -> fetch(u, "Image"))]));
			for (k in 0...batch.length) cache.set(batch[k], got[k]);
		}
	}

	static function text(url:String, kind:String):Null<String> {
		var b = get(url, kind);
		return b == null ? null : b.toString();
	}

	static function get(url:String, kind:String):Null<Bytes> {
		if (StringTools.startsWith(url, "data:")) return null;
		if (cache.exists(url)) return cache.get(url);
		var b = Async.run(_ -> fetch(url, kind));
		cache.set(url, b);
		return b;
	}

	@:coroutine static function fetch(url:String, kind:String):Null<Bytes> {
		var b:Null<Bytes> = null;
		try {
			if (StringTools.startsWith(url, "file://")) b = sys.io.File.getBytes(StringTools.urlDecode(url.substr(7)));
			else {
				var u = url;
				for (_ in 0...5) {
					var r = Client.request(u, {kind: kind});
					var loc = r.headers.get("location");
					if (r.status >= 300 && r.status < 400 && loc != null) {
						u = CssUrl.resolve(u, loc);
						continue;
					}
					if (r.status < 400) b = r.body;
					break;
				}
			}
		} catch (e:Dynamic) {}
		return b;
	}
}
