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
	});
}
