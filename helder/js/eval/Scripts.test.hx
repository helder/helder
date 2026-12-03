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
	});
}
