package helder.app.ui;

import haxe.CallStack;
import haxe.Json;
import haxe.io.Bytes;
import helder.core.Bitmap;
import helder.core.Color;
import helder.core.async.Async;
import helder.core.async.Process;
import helder.core.async.Reader;
import helder.core.async.Task;
import helder.engine.css.CssUrl;
import helder.engine.dom.Element;
import helder.engine.ui.Page;
import helder.engine.ui.draw.soft.SoftCanvas;
import helder.web.async.http.Client;

using StringTools;

// Isolated content renderer process for WebView (--helder-web-content).
// Runs HTML/CSS layout, SoftCanvas rasterization, async resource loading,
// JS execution, and a per-tab CDP DevTools server over JSON-line stdin/stdout.
@:noCompletion
class WebViewContent {
	#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
	public static function start(frameDir:String, width:Float, height:Float, scale:Float, jsEnabled:Bool, dark:Bool) {
		var runner = new WebViewContent(frameDir, width, height, scale, jsEnabled, dark);
		runner.run();
	}

	final frameDir:String;
	var width:Float;
	var height:Float;
	var scale:Float;
	var jsEnabled:Bool;
	var dark:Bool;

	var page:Page;
	var soft:SoftCanvas;
	var lastFrame:Null<Bitmap> = null;
	var frameSeq = 0;
	var dirty = true;
	var hasDocument = false;
	var running = true;

	var currentUrl = "about:blank";
	var currentTitle = "New Tab";
	var stage = "idle";
	var activeScript = "";
	var loading = false;
	var progress = 0.0;
	var loadMs = 0;
	var resources = 0;
	var missing = 0;
	var scriptsRun = 0;
	var scriptErrors = 0;

	final cache = new Map<String, Null<Bytes>>();
	var loadGen = 0;
	var loadTask:Null<Task<Void>> = null;
	final pendingImages:Array<Task<Void>> = [];

	#if helder.eval
	var jsBooted = false;
	var initialGlobals:Null<Map<String, Bool>> = null;
	#end

	function new(frameDir:String, width:Float, height:Float, scale:Float, jsEnabled:Bool, dark:Bool) {
		this.frameDir = frameDir;
		this.width = width;
		this.height = height;
		this.scale = scale;
		this.jsEnabled = jsEnabled;
		this.dark = dark;
	}

	function emit(obj:Dynamic) {
		var line = Json.stringify(obj) + "\n";
		Sys.stdout().writeString(line);
		Sys.stdout().flush();
	}

	function emitState() {
		var els = try page.document.getElementsByTagName("*").length catch (_:Dynamic) 0;
		var heapMb = Math.round(hxmc.GcStats.liveBytes() / 1e5) / 10.0;
		emit({
			t: "state",
			url: currentUrl,
			title: currentTitle,
			loading: loading,
			progress: progress,
			stage: stage,
			js: jsEnabled,
			loadMs: loadMs,
			res: resources,
			miss: missing,
			scripts: scriptsRun,
			errs: scriptErrors,
			els: els,
			heapMb: heapMb,
			script: activeScript
		});
	}

	function setStage(s:String, p:Float) {
		stage = s;
		progress = p;
		loading = s != "idle";
		emitState();
	}

	function run() {
		helder.engine.ui.HtmlOpen.use();
		page = new Page(width, height);
		page.scale = scale;
		page.dark = dark;
		page.onLink = (url, _) -> emit({t: "link", url: url});

		soft = new SoftCanvas();
		soft.groups = true;
		soft.steps = true;

		Async.run(_ -> mainLoop());
	}

	@:coroutine function mainLoop() {
		#if helder.devtools
		#if helder.eval
		helder.js.dom.DomAgent.install();
		helder.js.eval.Inspector.install();
		#end
		var targetId = PageAgent.addPage(page, url -> startLoad(url), () -> {
			cache.clear();
			startLoad(currentUrl);
		}, () -> {
			renderFrame(true);
			return lastFrame;
		}, () -> running = false);
		var port = try helder.web.devtools.DevtoolsServer.listen(0) catch (_:Dynamic) 0;
		if (port > 0) emit({t: "devtools", port: port, targetId: targetId});
		#end

		// Render loop (60 fps max, only paints when Page needs a frame or resized)
		var renderTask = Async.launch(_ -> {
			while (running) {
				renderFrame(false);
				Async.delay(0.016);
			}
		});

		// Heartbeat loop (400 ms) so parent watchdog detects any hang
		var hbTask = Async.launch(_ -> {
			while (running) {
				emit({t: "hb", stage: stage});
				Async.delay(0.4);
			}
		});

		// Stdin command reader: exits cleanly when parent closes stdin
		var reader = new Reader(Process.input());
		var line:Null<String>;
		while (running && (line = try reader.readLine() catch (_:Dynamic) null) != null) {
			handleCommand(line);
		}
		running = false;
		cancelLoad();
		try renderTask.cancel() catch (_:Dynamic) {}
		try hbTask.cancel() catch (_:Dynamic) {}
		#if helder.devtools
		PageAgent.removePage(page);
		helder.web.devtools.DevtoolsServer.close();
		#end
	}

	function handleCommand(line:String) {
		if (!line.startsWith("{")) return;
		var cmd:Dynamic = try Json.parse(line) catch (_:Dynamic) return;
		switch (cmd.t : String) {
			case "nav":
				var u:String = cmd.url ?? "";
				if (u != "") startLoad(u);
			case "reload":
				cache.clear();
				if (currentUrl != "") startLoad(currentUrl);
			case "stop":
				cancelLoad();
				setStage("idle", 0);
			case "js":
				jsEnabled = cmd.on == true;
				emitState();
			case "dark":
				dark = cmd.on == true;
				page.dark = dark;
				dirty = true;
			case "resize":
				var w:Float = cmd.w ?? width;
				var h:Float = cmd.h ?? height;
				var s:Float = cmd.s ?? scale;
				if (w >= 64 && h >= 64) {
					width = w;
					height = h;
					scale = s > 0 ? s : 1.0;
					page.resize(width, height);
					page.scale = scale;
					dirty = true;
				}
			case "pmove":
				page.pointerMove(cmd.x ?? 0.0, cmd.y ?? 0.0);
			case "pdown":
				page.pointerDown(cmd.x ?? 0.0, cmd.y ?? 0.0, cmd.b ?? 1, 0, Mouse, 1.0, -1.0, cmd.m ?? 0);
			case "pup":
				page.pointerUp(cmd.x ?? 0.0, cmd.y ?? 0.0, cmd.b ?? 1);
			case "wheel":
				page.wheel(cmd.x ?? 0.0, cmd.y ?? 0.0, cmd.dx ?? 0.0, cmd.dy ?? 0.0, false, cmd.m ?? 0);
			case "kdown":
				var k = PageAgent.keyOf(cmd.key, cmd.code, null);
				if (k != 0) page.keyDown(k, cmd.m ?? 0);
			case "kup":
				var k = PageAgent.keyOf(cmd.key, cmd.code, null);
				if (k != 0) page.keyUp(k, cmd.m ?? 0);
			case "text":
				var txt:String = cmd.text ?? "";
				if (txt != "") page.textInput(txt);
			case "quit":
				running = false;
			case _:
		}
	}

	function renderFrame(force:Bool) {
		// Don't emit blank placeholder frames while the initial navigation is still fetching
		if (!force && !hasDocument && (stage == "fetch" || stage == "prefetch")) return;
		page.resize(width, height);
		page.scale = scale;
		page.update();
		if (!force && !dirty && !page.needsFrame) return;
		dirty = false;
		var pw = Std.int(Math.max(1, Math.round(width * scale)));
		var ph = Std.int(Math.max(1, Math.round(height * scale)));
		soft.scale = scale;
		soft.begin(pw, ph, dark ? Color.rgb(0x14161A) : Color.rgb(0xFFFFFF));
		page.paint(soft);
		if (soft.again) dirty = true;
		var bmp = soft.frame;
		lastFrame = bmp;
		if (frameDir != "" && bmp.width > 0 && bmp.height > 0) {
			var seq = ++frameSeq;
			var tmp = '$frameDir/frame-$seq.tmp';
			var path = '$frameDir/frame-$seq.rgba';
			try {
				sys.io.File.saveBytes(tmp, bmp.pixels);
				sys.FileSystem.rename(tmp, path);
				emit({t: "frame", seq: seq, w: bmp.width, h: bmp.height, s: scale, cursor: Std.string(page.cursor)});
			} catch (_:Dynamic) {
				try sys.FileSystem.deleteFile(tmp) catch (_:Dynamic) {}
			}
		}
	}

	function cancelLoad() {
		loadGen++;
		if (loadTask != null) {
			var t = loadTask;
			loadTask = null;
			try t.cancel() catch (_:Dynamic) {}
		}
		while (pendingImages.length > 0) {
			var t = pendingImages.pop();
			try t.cancel() catch (_:Dynamic) {}
		}
	}

	function startLoad(url:String) {
		cancelLoad();
		#if helder.eval
		resetJsPageState();
		#end
		var gen = ++loadGen;
		currentUrl = url;
		loadMs = 0;
		resources = 0;
		missing = 0;
		scriptsRun = 0;
		scriptErrors = 0;
		activeScript = "";
		setStage("fetch", 0.12);
		loadTask = Async.launch(_ -> {
			try {
				loadAsync(url, gen);
			} catch (e:haxe.exceptions.CancellationException) {
				// Expected on stop or new navigation
			} catch (e:Dynamic) {
				var msg = formatError(e);
				emit({t: "err", msg: 'load($url): $msg'});
			}
			if (gen == loadGen) {
				loadTask = null;
				setStage("idle", 1.0);
			}
		});
	}

	@:coroutine function loadAsync(url:String, gen:Int) {
		var pageUrl = url.split("#")[0];
		var fragment = url.indexOf("#") >= 0 ? url.substr(url.indexOf("#") + 1) : null;
		var t0 = haxe.Timer.stamp();
		var html = pageUrl == "about:blank"
			? '<!doctype html><title>New Tab</title><body style="margin:0;background:${dark ? "#14161a" : "#ffffff"}"></body>'
			: (textAsync(pageUrl, "Document") ?? errorHtml(pageUrl));
		if (gen != loadGen) return;

		var base = pageUrl;
		var b = ~/<base\s[^>]*href=["']?([^"' >]+)/i;
		if (b.match(html)) base = CssUrl.resolve(pageUrl, b.matched(1));

		if (pageUrl != "about:blank") {
			setStage("prefetch", 0.35);
			prefetchAsync(html, base, gen);
			if (gen != loadGen) return;
		}

		setStage("parse", 0.65);
		var o:Dynamic = @:privateAccess page.view.options;
		o.url = base;
		o.load = (u:String) -> textSync(u, "Stylesheet");
		o.image = (u:String) -> {
			var bytes = cache.exists(u) ? cache.get(u) : null;
			bytes == null ? null : try helder.web.image.Image.decode(bytes).toBitmap() catch (_:Dynamic) null;
		};
		o.imageLater = (u:String, done:Null<Bitmap>->Void) -> {
			if (u.startsWith("data:")) return null;
			if (cache.exists(u)) {
				var bytes = cache.get(u);
				return bytes == null ? null : helder.engine.ui.box.ImageDecodes.start(bytes, bmp -> {
					dirty = true;
					done(bmp);
				});
			}
			var holder = new Bitmap(1, 1);
			var imgGen = gen;
			var t:Task<Void> = null;
			t = Async.launch(_ -> {
				var bytes = try getAsync(u, "Image") catch (_:Dynamic) null;
				if (t != null) pendingImages.remove(t);
				if (imgGen != loadGen) return;
				if (bytes == null) {
					done(null);
					return;
				}
				helder.engine.ui.box.ImageDecodes.start(bytes, bmp -> {
					if (imgGen == loadGen) {
						dirty = true;
						done(bmp);
					}
				});
			});
			pendingImages.push(t);
			return holder;
		};
		o.font = (u:String) -> getSync(u, "Font");

		var doc = page.document;
		var parsed = helder.engine.dom.Dom.parse(html);
		if (gen != loadGen) return;
		@:privateAccess doc.mode = parsed.mode;
		@:privateAccess doc.url = url;
		doc.documentElement.replaceWith(doc.adoptNode(parsed.documentElement));
		var title = parsed.title;
		currentTitle = title != null && title != "" ? title : (pageUrl == "about:blank" ? "New Tab" : pageUrl);
		page.scrollTo(0, 0);
		hasDocument = true;
		dirty = true;
		#if helder.devtools
		PageAgent.pageNavigated(page, url, currentTitle);
		#end
		if (!jsEnabled || pageUrl == "about:blank") renderFrame(true);
		Async.yield();
		if (gen != loadGen) return;

		#if helder.eval
		if (jsEnabled && pageUrl != "about:blank") {
			setStage("scripts", 0.8);
			scriptsAsync(base, gen);
			if (gen != loadGen) return;
		} else {
			scriptsRun = 0;
			scriptErrors = 0;
			#if helder.devtools
			PageAgent.pageContentLoaded(page);
			PageAgent.pageLoaded(page, currentTitle);
			#end
		}
		#else
		scriptsRun = 0;
		scriptErrors = 0;
		#if helder.devtools
		PageAgent.pageContentLoaded(page);
		PageAgent.pageLoaded(page, currentTitle);
		#end
		#end

		if (fragment != null) {
			var target = page.document.getElementById(fragment);
			if (target != null) target.scrollIntoView();
		}
		var newTitle = page.document.title;
		if (newTitle != null && newTitle != "") currentTitle = newTitle;
		loadMs = Math.round((haxe.Timer.stamp() - t0) * 1000);
		resources = [for (k => v in cache) if (v != null) k].length;
		missing = [for (k => v in cache) if (v == null) k].length;
		dirty = true;
		renderFrame(true);
		emitState();
	}

	#if helder.eval
	function resetJsPageState() {
		if (!jsBooted) return;
		@:privateAccess {
			for (id => cancel in helder.js.Promises.hostTimers) {
				try cancel() catch (_:Dynamic) {}
			}
			helder.js.Promises.hostTimers.clear();
			helder.js.Promises.timers = [];
			helder.js.Promises.immediates = [];
		}
		helder.js.eval.Run.resetLexicals();
		helder.js.eval.Modules.reset();
		@:privateAccess {
			var reg = helder.js.dom.CustomElements.globalRegistry;
			if (reg != null) {
				reg.byName.clear();
				reg.byCtor.clear();
				reg.waiting.clear();
			}
		}
		if (initialGlobals != null) {
			var g = helder.js.dom.Dom.global;
			if (g != null) {
				var keys = helder.js.Objects.ownPropertyKeys(g);
				for (k in keys) {
					if (!initialGlobals.exists(k)) {
						try g.removeOwn(k) catch (_:Dynamic) {}
					}
				}
			}
		}
	}

	@:coroutine function scriptsAsync(base:String, gen:Int) {
		scriptsRun = 0;
		scriptErrors = 0;
		if (!jsBooted) {
			jsBooted = true;
			helder.js.Seed.libInit();
			helder.js.Interop.hostLoop();
			helder.js.Groups.installEvery();
			helder.js.eval.Eval.install();
			helder.js.eval.Modules.install();
			helder.js.eval.Modules.fetch = u -> try textSync(u, "Script") catch (_:Dynamic) null;
			@:privateAccess helder.engine.dom.Document.pending = null;
			initialGlobals = new Map();
			var g = helder.js.dom.Dom.global;
			if (g != null) {
				for (k in helder.js.Objects.ownPropertyKeys(g)) initialGlobals.set(k, true);
			}
		}
		var doc = page.document;
		helder.js.dom.Dom.adopt(doc);
		var els = [];
		@:privateAccess helder.js.eval.Scripts.walk(doc, els);
		for (el in els) @:privateAccess helder.js.eval.Scripts.handlers(doc, el);
		var deferred = [], modules = [];

		@:coroutine function runEl(el:Element) {
			if (gen != loadGen) return;
			var src = el.getAttribute("src");
			var url = src == null ? base + "#inline" : @:privateAccess helder.js.eval.Scripts.resolve(src, base);
			var code = src == null ? el.textContent ?? "" : (try textAsync(url, "Script") catch (_:Dynamic) null);
			if (gen != loadGen) return;
			if (code == null || code.trim() == "") return;
			scriptsRun++;
			activeScript = url;
			emitState();
			var was = helder.js.dom.Dom.currentScript;
			helder.js.dom.Dom.currentScript = el;
			try helder.js.eval.Eval.script(code, url) catch (e:Dynamic) {
				scriptErrors++;
				helder.js.dom.Dom.report(e);
				emit({t: "err", msg: 'script($url): ${formatError(e)}'});
			}
			helder.js.dom.Dom.currentScript = was;
			activeScript = "";
			if (src != null) el.dispatchEvent(new helder.engine.dom.Event("load"));
			dirty = true;
			Async.delay(0.001);
		}

		for (el in els) {
			if (gen != loadGen) return;
			if (el.localName != "script") continue;
			var type = (el.getAttribute("type") ?? "").trim().toLowerCase();
			if (type == "importmap") {
				try helder.js.eval.Modules.importMap(el.textContent ?? "", base) catch (e:Dynamic) {
					scriptErrors++;
					emit({t: "err", msg: 'importmap: ${formatError(e)}'});
				}
			} else if (type == "module") modules.push(el);
			else if (!@:privateAccess helder.js.eval.Scripts.classic(type) || el.hasAttribute("nomodule")) continue;
			else if (el.getAttribute("src") != null && (el.hasAttribute("defer") || el.hasAttribute("async"))) deferred.push(el);
			else runEl(el);
		}
		for (el in deferred) {
			if (gen != loadGen) return;
			runEl(el);
		}
		var n = 0;
		for (el in modules) {
			if (gen != loadGen) return;
			var src = el.getAttribute("src");
			var mUrl = src != null ? @:privateAccess helder.js.eval.Scripts.resolve(src, base) : base + "#module" + n++;
			scriptsRun++;
			activeScript = mUrl;
			emitState();
			try {
				var M = helder.js.eval.Modules;
				if (src != null && !cache.exists(mUrl)) textAsync(mUrl, "Script");
				if (gen != loadGen) return;
				var m = src != null ? M.load(mUrl) : M.compile(mUrl, el.textContent ?? "");
				M.link(m);
				M.evaluate(m);
			} catch (e:Dynamic) {
				scriptErrors++;
				helder.js.Inspect.report(e, false);
				emit({t: "err", msg: 'module($mUrl): ${formatError(e)}'});
			}
			activeScript = "";
			dirty = true;
			Async.delay(0.001);
		}
		if (gen != loadGen) return;
		activeScript = base + "#DOMContentLoaded";
		doc.dispatchEvent(new helder.engine.dom.Event("DOMContentLoaded", {bubbles: true}));
		#if helder.devtools
		PageAgent.pageContentLoaded(page);
		#end
		Async.delay(0.001);
		if (gen != loadGen) return;
		activeScript = base + "#load";
		helder.js.dom.Dom.window.dispatchEvent(new helder.engine.dom.Event("load"));
		activeScript = "";
		#if helder.devtools
		PageAgent.pageLoaded(page, page.document.title);
		#end
	}
	#end

	@:coroutine function prefetchAsync(html:String, base:String, gen:Int) {
		var sheets = [], others = [];
		var seenSheets = new Map<String, Bool>();
		var link = ~/<link\b[^>]*>/gi;
		var img = ~/<img\b[^>]*\bsrc=["']?([^"' >]+)/gi;
		var scriptSrc = ~/<script\b[^>]*\bsrc=["']?([^"' >]+)/gi;
		link.map(html, m -> {
			var tag = m.matched(0), href = ~/\bhref=["']?([^"' >]+)/i;
			if (~/rel=["']?[^"'>]*stylesheet/i.match(tag) && href.match(tag)) {
				var u = CssUrl.resolve(base, StringTools.htmlUnescape(href.matched(1)));
				if (!seenSheets.exists(u)) {
					seenSheets.set(u, true);
					sheets.push(u);
				}
			}
			return "";
		});
		img.map(html, m -> {
			others.push(CssUrl.resolve(base, StringTools.htmlUnescape(m.matched(1))));
			return "";
		});
		if (jsEnabled) {
			scriptSrc.map(html, m -> {
				others.push(CssUrl.resolve(base, StringTools.htmlUnescape(m.matched(1))));
				return "";
			});
		}
		var i = 0;
		while (i < sheets.length && i < 64) {
			if (gen != loadGen) return;
			var u = sheets[i++], css = textAsync(u, "Stylesheet");
			if (css == null) continue;
			~/@import\s+(?:url\()?["']?([^"')\s;]+)/gi.map(css, m -> {
				var sub = CssUrl.resolve(u, m.matched(1));
				if (!seenSheets.exists(sub)) {
					seenSheets.set(sub, true);
					sheets.push(sub);
				}
				return "";
			});
			~/url\(\s*["']?([^"')]+)["']?\s*\)/gi.map(css, m -> {
				if (!m.matched(1).startsWith("data:")) others.push(CssUrl.resolve(u, m.matched(1)));
				return "";
			});
		}
		var seenOther = new Map<String, Bool>();
		var todo = [];
		for (u in others) {
			if (!cache.exists(u) && !seenOther.exists(u) && !u.startsWith("data:")) {
				seenOther.set(u, true);
				todo.push(u);
			}
		}
		var total = todo.length;
		var done = 0;
		while (todo.length > 0) {
			if (gen != loadGen) return;
			var batch = todo.splice(0, 8);
			var got = Async.all([for (u in batch) Async.launch(_ -> fetchWithTimeout(u, "Other", 8.0))]);
			for (k in 0...batch.length) cache.set(batch[k], got[k]);
			done += batch.length;
			if (total > 0) {
				progress = 0.35 + 0.28 * (done / total);
				emitState();
			}
		}
	}

	@:coroutine function textAsync(url:String, kind:String):Null<String> {
		var b = getAsync(url, kind);
		return b == null ? null : b.toString();
	}

	@:coroutine function getAsync(url:String, kind:String):Null<Bytes> {
		if (url.startsWith("data:")) return null;
		if (cache.exists(url)) return cache.get(url);
		var b = fetchWithTimeout(url, kind, kind == "Document" ? 12.0 : 8.0);
		cache.set(url, b);
		return b;
	}

	function textSync(url:String, kind:String):Null<String> {
		var b = getSync(url, kind);
		return b == null ? null : b.toString();
	}

	function getSync(url:String, kind:String):Null<Bytes> {
		if (url.startsWith("data:")) return null;
		if (cache.exists(url)) return cache.get(url);
		var b = try Async.run(_ -> fetchWithTimeout(url, kind, 5.0)) catch (_:Dynamic) null;
		cache.set(url, b);
		return b;
	}

	@:coroutine function fetchWithTimeout(url:String, kind:String, secs:Float):Null<Bytes> {
		return try Async.timeout(secs, _ -> fetch(url, kind)) catch (e:haxe.exceptions.CancellationException) {
			throw e;
		} catch (_:Dynamic) {
			null;
		}
	}

	@:coroutine function fetch(url:String, kind:String):Null<Bytes> {
		var b:Null<Bytes> = null;
		try {
			if (url.startsWith("file://")) b = sys.io.File.getBytes(StringTools.urlDecode(url.substr(7)));
			else {
				var u = url;
				for (_ in 0...5) {
					var r = Client.request(u, {kind: kind});
					var loc = r.headers.get("location") ?? r.headers.get("Location");
					if (r.status >= 300 && r.status < 400 && loc != null) {
						u = CssUrl.resolve(u, loc);
						continue;
					}
					if (r.status < 400) b = r.body;
					break;
				}
			}
		} catch (e:haxe.exceptions.CancellationException) {
			throw e;
		} catch (_:Dynamic) {}
		return b;
	}

	static function errorHtml(pageUrl:String):String {
		var esc = StringTools.htmlEscape(pageUrl);
		return '<!doctype html><title>Could not load</title><body style="margin:0;padding:48px 36px;font:15px/1.55 system-ui,-apple-system,sans-serif;color:#1f2937;background:#fafafa">'
			+ '<h2 style="margin:0 0 8px;font-weight:600">Could not load page</h2>'
			+ '<p style="margin:0 0 18px;color:#6b7280"><code style="background:#f3f4f6;padding:2px 6px;border-radius:4px">$esc</code></p>'
			+ '<p><a href="$esc" style="color:#2563eb;text-decoration:none;font-weight:500">Try again</a></p></body>';
	}

	static function formatError(e:Dynamic):String {
		if (e == null) return "null";
		#if helder.eval
		try {
			if (helder.js.Lib.isObject(e)) {
				var name = try helder.js.Seed.text(helder.js.Lib.get(e, "name")) catch (_:Dynamic) "";
				var msg = try helder.js.Seed.text(helder.js.Lib.get(e, "message")) catch (_:Dynamic) "";
				var stack = try helder.js.Seed.text(helder.js.Lib.get(e, "stack")) catch (_:Dynamic) "";
				var head = (name != "" && name != "undefined") ? (msg != "" && msg != "undefined" ? '$name: $msg' : name) : "";
				if (stack != "" && stack != "undefined") {
					if (head != "" && !stack.startsWith(head)) return head + "\n" + stack;
					return stack;
				}
				if (head != "") return head;
				return helder.js.Inspect.inspect(e, 2);
			}
		} catch (_:Dynamic) {}
		#end
		var st = CallStack.toString(CallStack.exceptionStack());
		return Std.string(e) + (st != "" ? "\n" + st : "");
	}
	#end
}
