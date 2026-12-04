package helder.js.eval;

import helder.tools.test.Test;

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
					var closed = document.close();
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
						closed === undefined,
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
	});
}
