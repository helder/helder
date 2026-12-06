import haxe.Json;
import haxe.crypto.Base64;
import haxe.io.Bytes;
import haxe.io.BytesInput;
import helder.app.ui.PageAgent;
import helder.core.async.Loop;
import helder.core.dev.Agent;
import helder.engine.ui.Clock;
import helder.web.devtools.DevtoolsServer;

// One live page served to DevTools clients (Puppeteer, Playwright, raw CDP).
// What a client asks that loads or draws is done between the loop's turns.
@:access(helder.engine.ui.Page)
@:access(helder.app.ui.PageAgent)
class Cdp {
	static inline var FRAME = 1 / 60;

	final io:Stdio;
	final shared = new Shared();
	final tab:Tab;
	final jobs:Array<Void->Void> = [];
	final streams = new Map<String, BytesInput>();
	var nextStream = 1;
	var width = 1280.0;
	var height = 720.0;
	var js = true;
	var asked = 0;

	public function new(io:Stdio) {
		this.io = io;
		tab = new Tab(shared, true);
	}

	public function run(port:Int, url:Null<String>)
		tab.context.run(() -> {
			helder.js.dom.DomAgent.install();
			helder.js.eval.Inspector.install();
			tab.open({html: "", width: width, height: height});
			tab.page.onLink = (url, _) -> navigate(url);
			var id = target();
			install();
			var at = try DevtoolsServer.listen(port) catch (e:haxe.Exception) {
				Sys.stderr().writeString('Could not listen on port $port: ${e.message}\n');
				Sys.exit(1);
				0;
			}
			var host = 'ws://127.0.0.1:$at/devtools';
			io.write(Json.stringify({t: "ready", port: at, wsUrl: '$host/browser/helder', pageWsUrl: '$host/page/$id'}));
			if (url != null) navigate(url);
			while (true) turn();
		});

	function turn() {
		while (jobs.length > 0) jobs.shift()();
		var page = tab.page, now = haxe.Timer.stamp();
		Clock.tick(now);
		if (page.needsFrame || page.mutated()) {
			page.update();
			// (nobody sees a frame: drawn when one is asked for)
			page.needsFrame = false;
			tab.fetch();
		}
		Script.turn();
		if (jobs.length > 0) return;
		var busy = Clock.active || page.needsFrame || page.mutated();
		Loop.current().turn(Math.max(0, now + (busy ? FRAME : 0.05) - haxe.Timer.stamp()));
	}

	function target():String
		return PageAgent.addPage(tab.page, url -> navigate(url), () -> navigate(tab.url), null, () -> {
			// (a page closed: a blank one in its place)
			PageAgent.removePage(tab.page);
			target();
			navigate("about:blank");
		});

	function navigate(url:String, ?html:String) {
		var mine = ++asked;
		jobs.push(() -> if (mine == asked) load(url, html, mine));
	}

	function load(url:String, html:Null<String>, mine:Int) {
		function current()
			return mine == asked;
		function committed()
			PageAgent.pageNavigated(tab.page, tab.url, tab.page.document.title);
		function parsed()
			PageAgent.pageContentLoaded(tab.page);
		try tab.open({url: url, html: html, js: js}, current, committed, parsed) catch (e:Dynamic) {
			if (!current()) return;
			var text = StringTools.htmlEscape(Script.message(e));
			tab.open({html: '<!doctype html><title>Could not load</title><p>$text</p>', url: url, js: js}, current, committed, parsed);
		}
		if (current()) PageAgent.pageLoaded(tab.page, tab.page.document.title);
	}

	// f's result, made between turns
	function later(f:Void->Dynamic):Later {
		var l = Agent.later();
		jobs.push(() -> try l.resolve(f()) catch (e:Dynamic) l.fail(Script.message(e)));
		return l;
	}

	function install() {
		Agent.product = "headless";
		// (one page: a new one is this one, shown anew)
		Agent.create = url -> {
			navigate(url);
			return Agent.list()[0];
		}
		// (PageAgent's wait on haxe.Timer, which nothing turns here)
		Agent.handle("Page.navigate", (p, s) -> {
			navigate(p.url);
			return {frameId: s.target?.id ?? Agent.list()[0].id, loaderId: "loader-" + PageAgent.nextLoader};
		});
		Agent.handle("Page.reload", (_, _) -> {
			navigate(tab.url);
			return Agent.ok();
		});
		Agent.handle("Page.setDocumentContent", (p, _) -> {
			navigate(tab.url, p.html);
			return Agent.ok();
		});
		Agent.handle("Page.captureScreenshot", (p, _) -> later(() -> {data: Base64.encode(screenshot(p))}));
		Agent.handle("Page.printToPDF", (p, _) -> later(() -> {
			var bytes = Print.pdf(tab, sheet(p)).bytes;
			if (p.transferMode != "ReturnAsStream") return ({data: Base64.encode(bytes)} : Dynamic);
			var handle = Std.string(nextStream++);
			streams.set(handle, new BytesInput(bytes));
			return {data: "", stream: handle};
		}));
		Agent.handle("IO.read", (p, _) -> {
			var s = streams.get(p.handle);
			if (s == null) throw new RpcError(-32602, "No stream " + p.handle);
			var left = s.length - s.position, size:Null<Int> = p.size, n = size != null && size > 0 && size < left ? size : left;
			return {base64Encoded: true, data: Base64.encode(s.read(n)), eof: n == left};
		});
		Agent.handle("IO.close", (p, _) -> {
			streams.remove(p.handle);
			return Agent.ok();
		});
		Agent.handle("Emulation.setDeviceMetricsOverride", (p, _) -> later(() -> size(p.width, p.height, p.deviceScaleFactor)));
		Agent.handle("Emulation.clearDeviceMetricsOverride", (_, _) -> later(() -> size(0, 0, 0)));
		Agent.handle("Emulation.setScriptExecutionDisabled", (p, _) -> {
			js = p.value != true;
			return Agent.ok();
		});
		Agent.handle("Emulation.setEmulatedMedia", (p, _) -> {
			var features:Array<{name:String, value:String}> = p.features ?? [];
			for (f in features) if (f.name == "prefers-color-scheme") tab.page.dark = tab.dark = f.value == "dark";
			return Agent.ok();
		});
	}

	function size(w:Float, h:Float, scale:Null<Float>):Dynamic {
		tab.page.resize(w > 0 ? w : width, h > 0 ? h : height);
		tab.page.scale = scale != null && scale > 0 ? scale : 1;
		tab.layout();
		return Agent.ok();
	}

	function screenshot(p:Dynamic):Bytes {
		if (p.format != null && p.format != "png") throw 'Only png screenshots, not ${p.format}';
		var c = p.clip, page = tab.page;
		if (c == null) return tab.png(p.captureBeyondViewport == true).bytes;
		// (a clip is in the document; what is past the viewport drawn where it is asked for)
		var full = p.captureBeyondViewport == true || c.y + c.height > page.scrollY + page.height || c.y < page.scrollY;
		return tab.png(full, [c.x - page.scrollX, full ? c.y : c.y - page.scrollY, c.width, c.height]).bytes;
	}

	static function sheet(p:Dynamic):Print.Sheet {
		function inches(v:Null<Float>, or:Float):String
			return (v ?? or) + "in";
		return {
			width: inches(p.paperWidth, 8.5),
			height: inches(p.paperHeight, 11),
			landscape: p.landscape,
			printBackground: p.printBackground == true,
			margin: {top: inches(p.marginTop, 0.4), right: inches(p.marginRight, 0.4), bottom: inches(p.marginBottom, 0.4), left: inches(p.marginLeft, 0.4)}
		};
	}
}
