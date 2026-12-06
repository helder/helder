import haxe.Json;
import haxe.io.Bytes;
import helder.web.host.Realm;
import helder.web.host.Tree;

typedef Request = Tab.Source & {
	?id:Dynamic,
	?op:String,
	?fullPage:Bool,
	?fps:Float,
	?duration:Float,
	?count:Int,
	?expression:String
}

// Requests by lines on stdin, one at a time: each a JSON header on stdout,
// its bytes after it
class Worker {
	// (bytes allocated between collections, made after an answer, not during one)
	static inline var GARBAGE = 128 * 1024 * 1024;

	final io:Stdio;
	final shared = new Shared();
	final started = haxe.Timer.stamp();
	var renders = 0;
	var collected = 0.0;

	public function new(io:Stdio)
		this.io = io;

	public function run() {
		var line;
		while ((line = io.line()) != null) {
			if (StringTools.trim(line) == "") continue;
			var id:Dynamic = null;
			try {
				var r:Request = Json.parse(line);
				id = r.id;
				if (r.op == "close") {
					reply(id, {});
					return Sys.exit(0);
				}
				answer(r);
			} catch (e:Dynamic) {
				io.write(Json.stringify({id: id, ok: false, bytes: 0, error: Realm.message(e)}));
			}
			var now = hxmc.GcStats.bytesAllocated();
			if (now - collected > GARBAGE) {
				hxmc.NativeGc.collect(true);
				collected = hxmc.GcStats.bytesAllocated();
			}
		}
		Sys.exit(0);
	}

	function answer(r:Request) {
		var t0 = haxe.Timer.stamp();
		function done(o:Dynamic, ?body:Bytes) {
			o.ms = Math.round((haxe.Timer.stamp() - t0) * 100000) / 100;
			o.jsErrors = Script.errors;
			reply(r.id, o, body);
		}
		switch r.op {
			case "png":
				render(r, tab -> {
					var p = tab.png(r.fullPage == true);
					done({width: p.width, height: p.height}, p.bytes);
				});
			case "pdf":
				// (laid out for its scripts at a page's width; its own width and height are the sheet's)
				render({html: r.html, url: r.url, baseUrl: r.baseUrl, js: r.js, waitMs: r.waitMs, css: r.css, width: 794, height: 1123}, tab -> {
					var p = Print.pdf(tab, (r : Dynamic));
					done({pages: p.pages}, p.bytes);
				});
			case "tree":
				render(r, tab -> {
					tab.layout();
					var page = tab.page, nodes = Tree.of(page, tab.base);
					done({data: {title: page.document.title ?? "", url: tab.url, viewport: [page.width, page.height], scrollHeight: tab.height, nodes: nodes}});
				});
			case "frames":
				render(r, tab -> {
					var n = frames(tab, r);
					done({done: true, frames: n});
				});
			case "eval":
				if (r.expression == null) throw "expression is needed";
				render(r, tab -> {
					if (r.js == false) Script.adopt(tab.page.document, shared.net);
					var left = 60 * 30;
					var json = Script.eval(r.expression, () -> {
						tab.advance(1 / 60);
						return left-- > 0;
					});
					done({data: Json.parse(json)});
				});
			case "stats":
				reply(r.id, {data: {renders: renders, heapMb: Math.round(hxmc.GcStats.liveBytes() / 1e4) / 100, uptimeMs: Math.round((haxe.Timer.stamp() - started) * 1000)}});
			case op:
				throw 'Unknown op: $op';
		}
	}

	function frames(tab:Tab, r:Request):Int {
		var fps = r.fps ?? 60.0, n = r.count ?? Math.round((r.duration ?? 1.0) * fps);
		if (!(fps > 0) || n < 1) throw "frames: an fps and a duration above 0";
		var start = tab.context.now;
		for (i in 0...n) {
			tab.to(start + i / fps);
			var p = tab.png(r.fullPage == true);
			reply(r.id, {frame: i, count: n, t: i / fps, width: p.width, height: p.height}, p.bytes);
		}
		return n;
	}

	function render(r:Tab.Source, f:Tab->Void) {
		var tab = new Tab(shared);
		renders++;
		try tab.context.run(() -> {
			tab.open(r);
			f(tab);
		}) catch (e:Dynamic) {
			tab.close();
			throw e;
		}
		tab.close();
	}

	function reply(id:Dynamic, o:Dynamic, ?body:Bytes) {
		o.id = id;
		o.ok = true;
		o.bytes = body == null ? 0 : body.length;
		io.write(Json.stringify(o), body);
	}
}
