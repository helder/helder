package helder.js.eval;

import helder.tools.test.Test;

// (a page with policies left as the scripts' document would hold them over later tests)
function clean()
	helder.js.dom.Dom.adopt(helder.engine.dom.Dom.parse(""));

function tests() {
	describe("Scripts", () -> {
		test("a page's scripts, handlers and modules run", () -> {
			var files = [
				"/site/lib.js" => "var fromSrc = 'src'; document.getElementById('a').textContent += ' src';",
				"/site/util.mjs" => "export let count = 1; export function bump() { count++ } export default 'util';",
				"/site/main.mjs" => "import util, {count, bump} from './util.mjs'; bump(); document.getElementById('a').textContent += ' module ' + util + ' ' + count;"
			];
			var html = '<!doctype html><html><body>
				<p id="a">start</p>
				<button id="b" onclick="this.textContent = \'clicked \' + event.type + \' \' + fromSrc + \' \' + typeof inlineVar">go</button>
				<script>var inlineVar = 1; document.getElementById("a").textContent += " inline";</script>
				<script src="lib.js"></script>
				<script type="module" src="main.mjs"></script>
				<script type="module">const {count} = await import("./util.mjs"); document.getElementById("a").textContent += " dynamic " + count;</script>
				<script>addEventListener("load", () => document.getElementById("a").textContent += " load")</script>
			</body></html>';
			var doc = Scripts.load(html, "/site/index.html", url -> files.get(url));
			helder.js.Promises.runEventLoop();
			var a = doc.getElementById("a"), b = doc.getElementById("b");
			equals(a.textContent, "start inline src module util 2 load dynamic 2");
			helder.js.dom.Dom.click(cast b);
			equals(b.textContent, "clicked click src number");
		});

		test("a page's content security policy and integrity", () -> {
			var files = [
				"https://a.test/ok.js" => "out('src');",
				"https://b.test/no.js" => "out('foreign');",
				"https://a.test/sri.js" => "out('tampered');",
				"https://a.test/m.mjs" => "out('module');"
			];
			var html = '<!doctype html><html><head>
				<meta http-equiv="content-security-policy" content="script-src \'nonce-n\' https://a.test/ok.js https://a.test/sri.js https://a.test/m.mjs">
				<script nonce="n">var log = []; function out(s) { log.push(s); document.getElementById("a").textContent = log.join(" ") }</script>
				</head><body><p id="a"></p>
				<script>out("inline")</script>
				<script src="ok.js"></script>
				<script src="https://b.test/no.js"></script>
				<script src="sri.js" integrity="sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="></script>
				<script type="module" src="m.mjs"></script>
				<script nonce="n">out(document.scripts[0].getAttribute("nonce") === "" ? "hidden" : "shown")</script>
			</body></html>';
			var doc = Scripts.load(html, "https://a.test/index.html", url -> files.get(url));
			helder.js.Promises.runEventLoop();
			equals(doc.getElementById("a").textContent, "src shown module");
			clean();
		});

		test("a violation's securitypolicyviolation event", () -> {
			var html = '<!doctype html><html><head>
				<meta http-equiv="content-security-policy" content="script-src \'nonce-n\' \'report-sample\'">
				<script nonce="n">
					var seen = [];
					document.addEventListener("securitypolicyviolation", e => document.getElementById("a").textContent = [e.target.id, e.blockedURI,
						e.effectiveDirective, e.violatedDirective, e.disposition, e.sample, e.bubbles, e.composed, e.isTrusted,
						e instanceof SecurityPolicyViolationEvent].join());
				</script>
				</head><body><p id="a"></p>
				<script id="s">out("inline")</script>
			</body></html>';
			var doc = Scripts.load(html, "https://a.test/index.html", _ -> null);
			helder.js.Promises.runEventLoop();
			equals(doc.getElementById("a").textContent, "s,inline,script-src-elem,script-src-elem,enforce,out(\"inline\"),true,true,true,true");
			clean();
		});

		test("eval, Function and string timers wait on 'unsafe-eval'", () -> {
			var page = csp -> '<!doctype html><html><head>
				<meta http-equiv="content-security-policy" content="$csp">
				</head><body><p id="a"></p>
				<script nonce="n">
					var out = [];
					function attempt(f) { try { out.push(f()) } catch (e) { out.push(e.name) } }
					attempt(() => eval("1 + 1"));
					attempt(() => (0, eval)("2 + 2"));
					attempt(() => new Function("return 3")());
					setTimeout("out.push(4)");
					setTimeout(() => document.getElementById("a").textContent = out.join());
				</script>
			</body></html>';
			var blocked = Scripts.load(page("script-src \'nonce-n\'"), "https://a.test/", _ -> null);
			helder.js.Promises.runEventLoop();
			equals(blocked.getElementById("a").textContent, "EvalError,EvalError,EvalError");
			var allowed = Scripts.load(page("script-src \'nonce-n\' \'unsafe-eval\'"), "https://a.test/", _ -> null);
			helder.js.Promises.runEventLoop();
			equals(allowed.getElementById("a").textContent, "2,4,3,4");
			clean();
		});

		test("style-src: a style element's nonce", () -> {
			var html = '<!doctype html><html><head>
				<meta http-equiv="content-security-policy" content="style-src \'nonce-n\'">
				<style>#a { color: rgb(255, 0, 0) }</style>
				<style nonce="n">#b { color: rgb(0, 128, 0) }</style>
				</head><body><p id="a"></p><p id="b"></p>
				<script>
					var a = document.getElementById("a"), b = document.getElementById("b");
					a.textContent = getComputedStyle(a).color + " " + getComputedStyle(b).color;
				</script>
			</body></html>';
			var doc = Scripts.load(html, "https://a.test/", _ -> null);
			helder.js.Promises.runEventLoop();
			equals(doc.getElementById("a").textContent, "rgb(0, 0, 0) rgb(0, 128, 0)");
			clean();
		});

		test("connect-src: fetch and XMLHttpRequest", () -> {
			var html = '<!doctype html><html><head>
				<meta http-equiv="content-security-policy" content="connect-src \'none\'">
				</head><body><p id="a"></p>
				<script>
					var out = document.getElementById("a"), x = new XMLHttpRequest();
					x.open("GET", "data:text/plain,x", false);
					try { x.send() } catch (e) { out.textContent += e.name + " " }
					fetch("data:text/plain,x").then(() => out.textContent += "fetched", e => out.textContent += e.name);
				</script>
			</body></html>';
			var doc = Scripts.load(html, "https://a.test/", _ -> null);
			helder.js.Promises.runEventLoop();
			equals(doc.getElementById("a").textContent, "NetworkError TypeError");
			clean();
		});

		test("script-src-attr and style-src-attr: handlers and style attributes", () -> {
			var html = '<!doctype html><html><head>
				<meta http-equiv="content-security-policy" content="script-src \'nonce-n\'; style-src \'self\'">
				</head><body><p id="a" style="color: rgb(255, 0, 0)" onclick="this.title = \'clicked\'"></p><p id="b"></p>
				<script nonce="n">
					var a = document.getElementById("a"), b = document.getElementById("b");
					a.click();
					b.style.color = "rgb(0, 128, 0)";
					a.textContent = [a.title, a.onclick, getComputedStyle(a).color, a.style.color, getComputedStyle(b).color].join();
				</script>
			</body></html>';
			var doc = Scripts.load(html, "https://a.test/", _ -> null);
			helder.js.Promises.runEventLoop();
			equals(doc.getElementById("a").textContent, ",,rgb(0, 0, 0),,rgb(0, 128, 0)");
			clean();
		});

		test("base-uri and form-action", () -> {
			var html = '<!doctype html><html><head>
				<meta http-equiv="content-security-policy" content="base-uri \'self\'; form-action \'none\'">
				<base href="https://b.test/">
				</head><body><p id="a"></p><form action="/go"><button>go</button></form>
				<script>
					var seen = [];
					document.addEventListener("securitypolicyviolation", e => {
						seen.push(e.effectiveDirective);
						document.getElementById("a").textContent = document.baseURI + " " + seen.join();
					});
					document.baseURI;
					document.querySelector("button").click();
				</script>
			</body></html>';
			var submitted = false, was = helder.engine.dom.Forms.onSubmit;
			helder.engine.dom.Forms.onSubmit = (_, _) -> submitted = true;
			var doc = Scripts.load(html, "https://a.test/page", _ -> null);
			helder.js.Promises.runEventLoop();
			helder.engine.dom.Forms.onSubmit = was;
			equals(doc.getElementById("a").textContent, "https://a.test/page base-uri,form-action");
			equals(submitted, false);
			clean();
		});

		test("a page's scripts can use fetch, Headers, Request, and Response", () -> {
			var html = '<!doctype html><html><body>
				<p id="out"></p>
				<script type="module">
					const h = new Headers({ "X-A": "1" });
					h.append("x-a", "2");
					const req = new Request("data:text/plain,hello-eval", { headers: h });
					const res = await fetch(req);
					const local = Response.json({ ok: res.ok, body: await res.text(), hdr: h.get("x-a") });
					const data = await local.json();
					document.getElementById("out").textContent = data.ok + ":" + data.body + ":" + data.hdr;
				</script>
			</body></html>';
			var doc = Scripts.load(html, "/site/index.html", _ -> null);
			helder.js.Promises.runEventLoop();
			equals(doc.getElementById("out").textContent, "true:hello-eval:1, 2");
		});
		test("a page's scripts see every group (Groups.installEvery): location, style, forms, selection, cookies, URL, MessageChannel", () -> {
			var html = '<!doctype html><html><body><p id="a"></p><input id="i" value="v">
				<script>document.getElementById("a").textContent = [typeof location, typeof document.body.style, document.getElementById("i").value,
					typeof getSelection, typeof document.cookie, typeof URL, typeof MessageChannel, typeof performance.mark, typeof customElements].join(" ")</script>
			</body></html>';
			var doc = Scripts.load(html, "https://site.example/", _ -> null);
			equals(doc.getElementById("a").textContent, "object object v function string function function function object");
		});
		test("document.currentScript while a classic script runs, the page's URL and base for URL", () -> {
			var html = '<!doctype html><html><head><base href="/docs/"></head><body><p id="a"></p>
				<script id="s1">document.getElementById("a").textContent = [document.currentScript && document.currentScript.id, document.URL,
					document.baseURI, new URL("x.js", document.baseURI).href, new URL("y", location).href].join(" ")</script>
			</body></html>';
			var doc = Scripts.load(html, "https://site.example/a/page", _ -> null);
			equals(doc.getElementById("a").textContent,
				"s1 https://site.example/a/page https://site.example/docs/ https://site.example/docs/x.js https://site.example/a/y");
			equals(helder.js.dom.Dom.currentScript, null);
		});
		test("document.write, document.writeln, document.open, and document.close", () -> {
			var html = '<!doctype html><html><body>
				<div id="before">before</div>
				<script id="s">
					document.write("<span id=\\"w1\\">", "hello", "</span>");
					document.writeln("<span id=\\"w2\\">world</span>");
					document.write();
					document.write("");
				</script>
				<div id="after">after</div>
				<p id="res"></p>
				<script>
					var opened = document.open();
					var ended = document.close();
					var xmlErr = "";
					try {
						new Document().write("x");
					} catch (e) {
						xmlErr = e.name;
					}
					var other = document.implementation.createHTMLDocument("t");
					other.write("<b id=\\"o1\\">ok</b>");
					document.getElementById("res").textContent = [
						opened === document,
						ended === undefined,
						xmlErr,
						other.getElementById("o1").textContent,
						document.getElementById("w1").textContent,
						document.getElementById("w2").textContent,
						document.getElementById("w1").nextSibling.id,
						document.getElementById("w2").nextSibling.nodeValue === "\\n",
						document.getElementById("w2").nextSibling.nextSibling.id
					].join("|");
				</script>
			</body></html>';
			var doc = Scripts.load(html, "https://site.example/", _ -> null);
			equals(doc.getElementById("res").textContent, "true|true|InvalidStateError|ok|hello|world|w2|true|s");
		});
		test("iframe.contentDocument.write creates body (jQuery defaultDisplay pattern) while XML documents still throw", () -> {
			var html = '<!doctype html><html><body>
				<p id="res"></p>
				<script>
					var iframe = document.createElement("iframe");
					document.body.appendChild(iframe);
					var idoc = (iframe.contentWindow || iframe.contentDocument).document;
					idoc.write("<!doctype html><html><body>");
					idoc.close();
					var probe = idoc.body.appendChild(idoc.createElement("div"));
					probe.textContent = "ok";
					var xmlDoc = document.implementation.createDocument(null, "root");
					var parsedXml = new DOMParser().parseFromString("<r/>", "application/xml");
					function errName(fn) {
						try { fn(); return "none"; } catch (e) { return e.name; }
					}
					document.getElementById("res").textContent = [
						idoc.contentType,
						probe.tagName,
						probe.textContent,
						errName(() => xmlDoc.write("x")),
						errName(() => xmlDoc.open()),
						errName(() => xmlDoc.close()),
						errName(() => parsedXml.writeln("x"))
					].join("|");
				</script>
			</body></html>';
			var doc = Scripts.load(html, "https://site.example/", _ -> null);
			equals(doc.getElementById("res").textContent, "text/html|DIV|ok|InvalidStateError|InvalidStateError|InvalidStateError|InvalidStateError");
		});
		test("document.all: undefined to typeof, == and a condition, not to ===", () -> {
			var doc = Scripts.load('<!doctype html><p id="out"></p><script>
				const all = document.all
				const run = v => [typeof v, v == null, v == undefined, !v, v ? 1 : 0, v === undefined, v === null, v === document.all, v ?? 1].slice(0, 8)
				let truths = 0
				for (let i = 0; i < 2000; i++) if (i % 2 ? all : {}) truths++
				document.getElementById("out").textContent = [...run(all), truths, all.length > 3, all.out.id, all[0].tagName, all.item(1).tagName].join()
			</script>', "https://site.example/", _ -> null);
			equals(doc.getElementById("out").textContent, "undefined,true,true,true,0,false,false,true,1000,true,out,HTML,HEAD");
		});
		test("a <link> inserted, or given another rel or href, is the host's to load", () -> {
			var asked = [];
			Scripts.linked = (el, url, kind) -> {
				asked.push(url + " " + kind);
				el.dispatchEvent(new helder.engine.dom.Event("load"));
			};
			var doc = Scripts.load('<!doctype html><base href="/b/"><p id="out"></p><script>
				let loads = 0
				const link = (rel, href, as = "") => Object.assign(document.createElement("link"), {rel, href, as, onload: () => loads++})
				const sheet = link("preload", "a", "style")
				document.head.append(sheet, link("icon", "i"), link("preload", "f", "font"))
				sheet.rel = "stylesheet"
				sheet.media = "print"
				document.getElementById("out").textContent = loads
			</script>', "https://site.example/", _ -> null);
			Scripts.linked = null;
			equals(asked.join(","), "https://site.example/b/a Stylesheet,https://site.example/b/a Stylesheet");
			equals(doc.getElementById("out").textContent, "2");
		});
		test("dynamically inserted <script> elements execute (classic, module, data:, onload/onerror, innerHTML suppression)", () -> {
			var files = [
				"https://site.example/ext.js" => "window.log.push('ext:' + (document.currentScript && document.currentScript.id));",
				"https://site.example/mod.mjs" => "window.log.push('mod');"
			];
			var html = '<!doctype html><html><body>
				<div id="box"></div>
				<p id="out"></p>
				<script>
					window.log = [];
					// 1. Dynamic inline classic script via .text
					var s1 = document.createElement("script");
					s1.text = "window.log.push(\'inline\');";
					document.head.appendChild(s1);
					// 2. Dynamic external classic script with onload
					var s2 = document.createElement("script");
					s2.id = "s2";
					s2.onload = () => window.log.push("s2-load");
					s2.src = "/ext.js";
					document.head.appendChild(s2);
					// 3. Dynamic external script missing -> onerror
					var s3 = document.createElement("script");
					s3.onerror = () => window.log.push("s3-err");
					s3.src = "/missing.js";
					document.head.appendChild(s3);
					// 4. Dynamic module script
					var s4 = document.createElement("script");
					s4.type = "module";
					s4.onload = () => window.log.push("s4-load");
					s4.src = "/mod.mjs";
					document.head.appendChild(s4);
					// 5. Dynamic data: URL script
					var s5 = document.createElement("script");
					s5.src = "data:text/javascript,window.log.push(\'data\')";
					document.head.appendChild(s5);
					// 6. innerHTML MUST NOT execute scripts (HTML spec)
					document.getElementById("box").innerHTML = "<script>window.log.push(\'innerHTML-bad\')</scr" + "ipt>";
					// 7. HTMLScriptElement.supports()
					window.log.push("sup:" + HTMLScriptElement.supports("classic") + "," + HTMLScriptElement.supports("module") + "," + HTMLScriptElement.supports("importmap") + "," + HTMLScriptElement.supports("bogus"));
					document.getElementById("out").textContent = window.log.join("|");
				</script>
			</body></html>';
			var doc = Scripts.load(html, "https://site.example/", url -> files.get(url));
			helder.js.Promises.runEventLoop();
			equals(doc.getElementById("out").textContent, "inline|ext:s2|s2-load|s3-err|mod|s4-load|data|sup:true,true,true,false");
		});
		test("inserted scripts with async false run in insertion order, fetched in any", () -> {
			var files = [for (n in ["a", "b", "c"]) 'https://site.example/$n.js' => 'document.getElementById("out").textContent += "$n"'];
			var waiting = new Map<String, Void->Void>(), was = Scripts.prefetch;
			Scripts.prefetch = (url, run, _) -> {
				waiting.set(url, run);
				return true;
			};
			try {
				var html = '<!doctype html><html><body><p id="out"></p><p id="async"></p><script>
					const flags = [];
					for (const [n, async] of [["a", false], ["b", false], ["c", true]]) {
						const s = document.createElement("script");
						flags.push(s.async);
						s.async = async;
						flags.push(s.async);
						s.src = n + ".js";
						document.head.appendChild(s);
					}
					document.getElementById("async").textContent = flags.join();
				</script></body></html>';
				var doc = Scripts.load(html, "https://site.example/", url -> files.get(url));
				var out = doc.getElementById("out");
				waiting["https://site.example/b.js"]();
				waiting["https://site.example/c.js"]();
				equals(out.textContent, "c");
				waiting["https://site.example/a.js"]();
				equals(out.textContent, "cab");
				equals(doc.getElementById("async").textContent, "true,false,true,false,true,true");
				Scripts.prefetch = was;
			} catch (e:Dynamic) {
				Scripts.prefetch = was;
				throw e;
			}
		});
		test("inserted scripts with async false keep their order when one's fetch lets the next ones in", () -> {
			var files = [for (n in ["a", "b", "c"]) 'https://site.example/$n.js' => 'document.getElementById("out").textContent += "$n"'];
			var waiting = new Map<String, Void->Void>(), was = Scripts.prefetch;
			Scripts.prefetch = (url, run, _) -> {
				waiting.set(url, run);
				return true;
			};
			// (a's source waited for in a nested loop, as Resources.sync does, where c comes)
			function fetch(url:String) {
				if (StringTools.endsWith(url, "a.js")) waiting["https://site.example/c.js"]();
				return files.get(url);
			}
			try {
				var html = '<!doctype html><html><head></head><body><p id="out"></p><script>
					for (const n of ["a", "b", "c"]) {
						const s = document.createElement("script");
						s.src = n + ".js";
						s.async = false;
						document.head.insertBefore(s, document.head.firstChild);
					}
				</script></body></html>';
				var doc = Scripts.load(html, "https://site.example/", fetch);
				var out = doc.getElementById("out");
				waiting["https://site.example/b.js"]();
				waiting["https://site.example/a.js"]();
				equals(out.textContent, "abc");
				Scripts.prefetch = was;
			} catch (e:Dynamic) {
				Scripts.prefetch = was;
				throw e;
			}
		});
		test("an exception a script threw, told as a line: what it is and where", () -> {
			var lines = [], was = helder.js.dom.Dom.uncaught;
			helder.js.dom.Dom.uncaught = line -> lines.push(line);
			try {
				Scripts.load('<!doctype html><script>\nfunction f() { null.x }\nf()</script>', "https://site.example/", _ -> null);
				helder.js.dom.Dom.uncaught = was;
			} catch (e:Dynamic) {
				helder.js.dom.Dom.uncaught = was;
				throw e;
			}
			equals(lines, ["Uncaught TypeError: Cannot read properties of null (reading 'x') (at f (https://site.example/:2:16))"]);
		});
		test("WPT Document collections (scripts, images, links, embeds, plugins, anchors) and attributes (referrer, visibilityState, hidden)", () -> {
			var html = '<!doctype html><html><body>
				<img id="i1" src="a.png">
				<a id="a1" href="/x">x</a>
				<a id="a2" name="n">n</a>
				<embed id="e1">
				<p id="out"></p>
				<script>
					var same = (document.scripts === document.scripts)
						&& (document.images === document.images)
						&& (document.links === document.links)
						&& (document.embeds === document.embeds)
						&& (document.embeds === document.plugins)
						&& (document.anchors === document.anchors);
					var counts = [
						document.scripts.length,
						document.images.length,
						document.links.length,
						document.embeds.length,
						document.anchors.length,
						Array.from(document.scripts).length
					].join(",");
					var attrs = [
						typeof document.referrer,
						document.referrer === "",
						document.visibilityState,
						document.hidden,
						typeof document.lastModified
					].join(",");
					document.getElementById("out").textContent = same + "|" + counts + "|" + attrs;
				</script>
			</body></html>';
			var doc = Scripts.load(html, "https://site.example/", _ -> null);
			equals(doc.getElementById("out").textContent, "true|1,1,1,1,1,1|string,true,visible,false,string");
		});
	});
}
