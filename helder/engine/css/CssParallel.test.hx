package helder.engine.css;

import helder.engine.dom.Document;
import helder.engine.dom.Dom;
import helder.engine.dom.Element;
import helder.engine.dom.ElementState;
import helder.tools.test.Test;

// Parallel selector matching and 64-bit ancestor Bloom filter:
// bit-for-bit identical computed styles to serial matching on 2,000+ element trees,
// plus Shadow DOM isolation and DOM mutation invalidation.
function tests() {
	describe("CssParallel", () -> {
		test("2,400+ element tree: bit-for-bit identical computed styles (parallel vs serial)", () -> {
			var html = buildLargeDocument(260);
			var docPar = Dom.parse(html);
			var docSer = Dom.parse(html);

			var par = CssCascade.styles(docPar, {parallel: true, share: false});
			var ser = CssCascade.styles(docSer, {parallel: false, share: false});

			var elsPar = allElements(docPar);
			var elsSer = allElements(docSer);
			equals(elsPar.length, elsSer.length);
			equals(elsPar.length >= 2000, true);

			// Trigger parallel prematch via normal computed() path
			var checkProps = [
				"display", "color", "background-color", "border-left-color", "border-left-width",
				"font-weight", "font-size", "letter-spacing", "margin-top", "padding-left", "opacity"
			];
			for (k in 0...elsPar.length) {
				var sp = par.computed(elsPar[k]);
				var ss = ser.computed(elsSer[k]);
				for (prop in checkProps) {
					var vp = sp.text(prop);
					var vs = ss.text(prop);
					if (vp != vs) fail('element #$k <${elsPar[k].localName} class="${elsPar[k].className}"> $prop: parallel="$vp" serial="$vs"');
				}
			}
			#if (target.threaded && hxmc.target != "wasm32-wasi")
			if (CssParallel.workerCount() > 1) {
				equals(par.parallelMatched >= 2000, true);
			}
			#end
		});

		test("matchBatch: identical matched rule lists in cascade order (parallel vs serial)", () -> {
			var html = buildLargeDocument(260);
			var doc = Dom.parse(html);
			var elements = allElements(doc);
			equals(elements.length >= 2000, true);

			var index = new CssRuleIndex<Int>();
			var selectors = [
				".content .cards .card .card-head .badge",
				".card[data-priority=high]",
				".card[data-group^=g1] > .card-meta > .tag",
				".sidebar li:nth-child(odd)",
				".sidebar li:first-child + li",
				".card-meta .tag ~ .author",
				".card:has(.badge[data-status=blocked])",
				".card:not(.theme-0) .card-title",
				":is(h3, p).card-body",
				"#cards > article:nth-child(3n+1) .badge",
				".nonexistent .deep .ancestor .badge",
				"nav > a[href]"
			];
			for (i in 0...selectors.length) {
				for (s in require(CssSelector.parse(selectors[i]))) index.add(s, i);
			}

			var par = CssParallel.matchBatch(index, elements, true);
			var ser = CssParallel.matchBatch(index, elements, false);
			equals(par.length, ser.length);
			for (i in 0...elements.length) {
				var a = par[i], b = ser[i];
				if (a.length != b.length) fail('element #$i matched count: parallel=${a.length} serial=${b.length}');
				for (j in 0...a.length) {
					if (a[j].order != b[j].order || a[j].value != b[j].value) {
						fail('element #$i match #$j: parallel=(${a[j].order},${a[j].value}) serial=(${b[j].order},${b[j].value})');
					}
				}
			}
		});

		test("Shadow DOM + large light DOM: parallel matches light DOM and preserves shadow scoping", () -> {
			var parts = ['<!doctype html><style>'];
			parts.push('p { color: rgb(10, 20, 30); }');
			parts.push('.grid .item p { color: rgb(40, 50, 60); }');
			parts.push('</style><div class="grid">');
			for (i in 0...300) {
				parts.push('<div class="item"><p>item $i</p></div>');
			}
			parts.push('<div id="host"><span class="slotted">hello</span></div></div>');
			var html = parts.join("");

			function setup(doc:Document) {
				var host = doc.getElementById("host");
				var sr = host.attachShadow({mode: "open"});
				var st = doc.createElement("style");
				st.textContent = ':host { color: rgb(1, 2, 3); } ::slotted(.slotted) { color: rgb(7, 8, 9); } p { color: rgb(200, 100, 50); }';
				var inner = doc.createElement("p");
				inner.textContent = "shadow";
				var slot = doc.createElement("slot");
				sr.appendChild(st);
				sr.appendChild(inner);
				sr.appendChild(slot);
				return {host: host, inner: inner, slotted: host.firstElementChild};
			}

			var docPar = Dom.parse(html);
			var docSer = Dom.parse(html);
			var rPar = setup(docPar);
			var rSer = setup(docSer);

			var par = CssCascade.styles(docPar, {parallel: true});
			var ser = CssCascade.styles(docSer, {parallel: false});

			equals(par.computed(rPar.host).text("color"), ser.computed(rSer.host).text("color"));
			equals(par.computed(rPar.host).text("color"), "rgb(1, 2, 3)");
			equals(par.computed(rPar.inner).text("color"), ser.computed(rSer.inner).text("color"));
			equals(par.computed(rPar.inner).text("color"), "rgb(200, 100, 50)");
			equals(par.computed(rPar.slotted).text("color"), ser.computed(rSer.slotted).text("color"));
			equals(par.computed(rPar.slotted).text("color"), "rgb(7, 8, 9)");

			var itemsPar = docPar.getElementsByTagName("p");
			var itemsSer = docSer.getElementsByTagName("p");
			equals(itemsPar.length, 300);
			for (i in 0...itemsPar.length) {
				equals(par.computed(cast itemsPar.item(i)).text("color"), ser.computed(cast itemsSer.item(i)).text("color"));
			}
		});

		test("DOM mutation and :hover state invalidate prematched cache", () -> {
			var parts = ['<!doctype html><style>'];
			parts.push('.row { color: rgb(0, 0, 0); }');
			parts.push('.row.active { color: rgb(0, 128, 0); }');
			parts.push('.row:hover { color: rgb(255, 0, 0); }');
			parts.push('</style><div class="list">');
			for (i in 0...300) parts.push('<div class="row" id="r$i">$i</div>');
			parts.push('</div>');

			var doc = Dom.parse(parts.join(""));
			var styles = CssCascade.styles(doc, {parallel: true});
			var r0 = doc.getElementById("r0");
			var r150 = doc.getElementById("r150");
			equals(styles.computed(r0).text("color"), "rgb(0, 0, 0)");

			// Mutate class on an uncomputed element after parallel prematch ran
			r150.setAttribute("class", "row active");
			equals(styles.computed(r150).text("color"), "rgb(0, 128, 0)");

			// Mutate :hover state + forget
			r150.setState(ElementState.HOVER, true);
			styles.forget([r150]);
			equals(styles.computed(r150).text("color"), "rgb(255, 0, 0)");
		});

		test("64-bit Bloom fast-reject mask rejects missing ancestors and restores on pop", () -> {
			var doc = Dom.parse("<!doctype html><div id=root class='alpha beta'><section class=mid><p class=leaf></p></section></div>");
			var p:Element = cast doc.getElementsByTagName("p").item(0);
			var bloom = CssBloom.of(p);

			var hitSel = require(CssSelector.parse("#root .mid p"))[0];
			var missSel = require(CssSelector.parse(".never-present .mid p"))[0];
			equals(hitSel.maskLo != 0 || hitSel.maskHi != 0, true);
			equals(bloom.mightMatch(hitSel), true);
			equals(bloom.mightMatch(missSel), false);

			// Pop all ancestors -> mask must clear completely so ancestor selectors reject
			while (bloom.depth > 0) bloom.pop();
			equals(bloom.mightMatch(hitSel), false);
		});
	});
}

private function allElements(doc:Document):Array<Element>
	return CssMatcher.query(CssSelector.parse("*") ?? [], doc);

private function buildLargeDocument(cardCount:Int):String {
	var priorities = ["high", "med", "low"];
	var statuses = ["open", "review", "blocked"];
	var tags = ["engine", "css", "layout", "js", "gfx", "dom", "perf", "net"];

	var css = [
		'@layer base, theme;',
		'@layer base { .card { border-left: 1px solid rgb(200, 200, 200); color: rgb(30, 30, 30); } }',
		'@layer theme { .card[data-priority="high"] { border-left: 3px solid rgb(207, 34, 46); } }',
		':root { --ink: rgb(31, 35, 40); --muted: rgb(101, 109, 118); --ok: rgb(26, 127, 55); --warn: rgb(154, 103, 0); }',
		'body { color: var(--ink); font-size: 14px; }',
		'.sidebar li:nth-child(odd) { background-color: rgb(246, 248, 250); }',
		'.sidebar li:first-child + li { font-weight: 700; }',
		'.content .cards .card .card-head .badge { letter-spacing: 0.5px; padding-left: 8px; }',
		'.badge[data-status="open"] { color: var(--ok); }',
		'.badge[data-status="review"] { color: var(--warn); }',
		'.card:has(.badge[data-status="blocked"]) { opacity: 0.85; }',
		'.card:not(.theme-0) .card-title { margin-top: 2px; }',
		'.card-meta .tag ~ .author { font-weight: 600; color: var(--ink); }',
		':is(h3, p).card-body { color: var(--muted); }'
	];
	for (i in 0...40) {
		css.push('.content .cards .card.theme-$i .card-head .badge { letter-spacing: ${1 + (i % 3)}px; }');
		css.push('.card[data-group="g$i"] > .card-meta > .tag.t-$i { font-weight: 700; }');
	}

	var out = new StringBuf();
	out.add('<!doctype html><html><head><style>');
	out.add(css.join("\n"));
	out.add('</style></head><body><aside class="sidebar"><ul>');
	for (i in 0...24) out.add('<li><span>Filter $i</span><span class="count">$i</span></li>');
	out.add('</ul></aside><main class="content"><section class="cards" id="cards">');
	for (i in 0...cardCount) {
		var prio = priorities[i % priorities.length];
		var status = statuses[i % statuses.length];
		var t1 = tags[i % tags.length];
		var t2 = tags[(i + 3) % tags.length];
		var inlineAttr = i % 17 == 0 ? ' style="padding-left: 12px"' : '';
		out.add('<article class="card theme-${i % 40}" data-priority="$prio" data-group="g${i % 40}"$inlineAttr>');
		out.add('<div class="card-head"><h3 class="card-title">Item $i</h3><span class="badge" data-status="$status">$status</span></div>');
		out.add('<p class="card-body">Body $i</p>');
		out.add('<div class="card-meta"><span class="tag t-${i % 40}">$t1</span><span class="tag">$t2</span><span class="author">@u$i</span></div>');
		out.add('</article>');
	}
	out.add('</section></main></body></html>');
	return out.toString();
}
