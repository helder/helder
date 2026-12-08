package helder.engine.ui.controls;

import helder.engine.css.CssCascade;
import helder.engine.dom.Dom;
import helder.engine.dom.Element;
import helder.engine.dom.HTMLInputElement;
import helder.engine.dom.HTMLSelectElement;
import helder.engine.dom.HTMLTextAreaElement;
import helder.engine.dom.KeyboardEvent;
import helder.engine.dom.MouseEvent;
import helder.engine.dom.PointerEvent;
import helder.engine.ui.HtmlOpen;
import helder.engine.ui.Key;
import helder.engine.ui.Page;
import helder.engine.ui.box.Box;
import helder.engine.ui.box.BoxTree;
import helder.engine.ui.box.DocumentView;
import helder.engine.ui.box.ReplacedContent;
import helder.engine.ui.controls.ControlPlatform.ControlKind;
import helder.tools.test.Test;

using StringTools;

function tests() {
	describe("Platform-native UA Shadow DOM Form Controls", () -> {
		test("all 5 platforms produce distinct authentic styles & geometries (light and dark)", () -> {
			var expectedCheckWidth = [
				ControlPlatform.MacOS => "14px",
				ControlPlatform.Windows => "16px",
				ControlPlatform.Linux => "16px",
				ControlPlatform.IOS => "20px",
				ControlPlatform.Android => "18px"
			];
			var expectedCheckRadius = [
				ControlPlatform.MacOS => "3.5px",
				ControlPlatform.Windows => "3px",
				ControlPlatform.Linux => "4px",
				ControlPlatform.IOS => "6px",
				ControlPlatform.Android => "2px"
			];
			var expectedAccentRgb = [
				ControlPlatform.MacOS => "rgb(10, 132, 255)",
				ControlPlatform.Windows => "rgb(0, 103, 192)",
				ControlPlatform.Linux => "rgb(53, 132, 228)",
				ControlPlatform.IOS => "rgb(0, 122, 255)",
				ControlPlatform.Android => "rgb(103, 80, 164)"
			];
			var expectedThumbSize = [
				ControlPlatform.MacOS => "16px",
				ControlPlatform.Windows => "18px",
				ControlPlatform.Linux => "18px",
				ControlPlatform.IOS => "24px",
				ControlPlatform.Android => "20px"
			];

			for (p in ControlPlatform.ALL) {
				var doc = Dom.parse('<!doctype html><input id=cb type=checkbox checked><input id=rd type=radio checked><input id=rg type=range value=50><input id=tx type=text>');
				ControlPlatform.setForDocument(doc, p);
				PlatformControls.attach(doc);

				var cb:HTMLInputElement = cast doc.getElementById("cb");
				var rd:HTMLInputElement = cast doc.getElementById("rd");
				var rg:HTMLInputElement = cast doc.getElementById("rg");
				var tx:HTMLInputElement = cast doc.getElementById("tx");

				var lightStyles = CssCascade.styles(doc, {media: {type: "screen", width: 800, height: 600, resolution: 1, color: 8, scheme: "light"}});
				equals(lightStyles.computed(cb).text("width"), expectedCheckWidth.get(p));
				equals(lightStyles.computed(cb).text("height"), expectedCheckWidth.get(p));

				var cbBox = findClass(cb.userAgentShadow(), "ua-box");
				assert(cbBox != null);
				equals(lightStyles.computed(cbBox).text("border-top-left-radius"), expectedCheckRadius.get(p));
				equals(lightStyles.computed(cbBox).text("background-color"), expectedAccentRgb.get(p));

				// Radio: Android Material 3 is ring+dot (transparent fill + accent border), others filled accent
				var rdBox = findClass(rd.userAgentShadow(), "ua-box");
				var rdDot = findClass(rd.userAgentShadow(), "ua-dot");
				assert(rdBox != null && rdDot != null);
				equals(lightStyles.computed(rdDot).text("display"), "block");
				if (p == Android) {
					equals(lightStyles.computed(rdBox).text("background-color"), "rgba(0, 0, 0, 0)");
					equals(lightStyles.computed(rdBox).text("border-top-color"), expectedAccentRgb.get(p));
					equals(lightStyles.computed(rdDot).text("background-color"), expectedAccentRgb.get(p));
				} else {
					equals(lightStyles.computed(rdBox).text("background-color"), expectedAccentRgb.get(p));
					equals(lightStyles.computed(rdDot).text("background-color"), "rgb(255, 255, 255)");
				}

				// Range thumb geometry & Windows Fluent inner accent dot
				var thumb = findClass(rg.userAgentShadow(), "ua-thumb");
				var thumbInner = findClass(rg.userAgentShadow(), "ua-thumb-inner");
				assert(thumb != null && thumbInner != null);
				equals(lightStyles.computed(thumb).text("width"), expectedThumbSize.get(p));
				equals(lightStyles.computed(thumbInner).text("display"), p == Windows ? "block" : "none");

				// Windows Fluent bottom-accent focus indicator on text inputs
				tx.focus();
				var focusStyles = CssCascade.styles(doc, {media: {type: "screen", width: 800, height: 600, resolution: 1, color: 8, scheme: "light"}});
				if (p == Windows) {
					equals(focusStyles.computed(tx).text("border-bottom-width"), "2px");
					equals(focusStyles.computed(tx).text("border-bottom-color"), "rgb(0, 103, 192)");
				}

				// Dark mode via @media (prefers-color-scheme: dark)
				var darkStyles = CssCascade.styles(doc, {media: {type: "screen", width: 800, height: 600, resolution: 1, color: 8, scheme: "dark"}});
				var darkSurface = darkStyles.computed(tx).text("background-color");
				var lightSurface = lightStyles.computed(tx).text("background-color");
				assert(darkSurface != lightSurface);
				if (p == Windows) equals(darkStyles.computed(cbBox).text("background-color"), "rgb(76, 194, 255)");
				if (p == Android) equals(darkStyles.computed(cbBox).text("background-color"), "rgb(208, 188, 255)");

				// Verify BoxTree renders cleanly for every platform
				var bt = buildDoc(doc);
				assert(bt.root != null);
			}
		});

		test("author encapsulation: closed UA shadow, light DOM untouched, zero cost on plain docs", () -> {
			var plain = Dom.parse('<!doctype html><div><p>Hello world</p></div>');
			equals(PlatformControls.attach(plain), false);
			equals(PlatformControls.controlsOf(plain).length, 0);

			var doc = Dom.parse('<!doctype html>'
				+ '<input id=cb type=checkbox>'
				+ '<input id=rd type=radio>'
				+ '<input id=rg type=range>'
				+ '<input id=bt type=submit>'
				+ '<input id=cl type=color>'
				+ '<input id=fl type=file>'
				+ '<input id=tx type=text>'
				+ '<textarea id=ta>hi</textarea>'
				+ '<select id=sl><option>A</option></select>'
				+ '<progress id=pr value=0.5></progress>'
				+ '<meter id=mt value=0.6></meter>'
				+ '<details id=dt><summary>S</summary><p>Body</p></details>');
			equals(PlatformControls.attach(doc), true);

			for (id in ["cb", "rd", "rg", "bt", "cl", "fl", "tx", "ta", "sl", "pr", "mt", "dt"]) {
				var el:Element = cast doc.getElementById(id);
				equals(el.shadowRoot, null);
				var ua = el.userAgentShadow();
				assert(ua != null);
				equals(ua.isUserAgent, true);
				equals(ua.mode, "closed");
			}
			// Void inputs keep light DOM completely empty
			for (id in ["cb", "rd", "rg", "bt", "cl", "fl", "tx"]) {
				var el:Element = cast doc.getElementById(id);
				equals(el.childNodes.length, 0);
				equals(el.innerHTML, "");
			}
			// Non-void elements preserve their original light DOM
			equals(doc.getElementById("ta").textContent, "hi");
			equals(doc.getElementById("sl").children.length, 1);
			equals(doc.getElementById("dt").children.length, 2);
		});

		test("shared immutable StyleSheetData identity across 100+ controls and multiple documents", () -> {
			var buf = new StringBuf();
			buf.add('<!doctype html>');
			for (i in 0...120) buf.add('<input type=checkbox>');
			var doc1 = Dom.parse(buf.toString());
			var doc2 = Dom.parse('<!doctype html><input id=c type=checkbox>');
			ControlPlatform.setForDocument(doc1, Linux);
			ControlPlatform.setForDocument(doc2, Linux);
			PlatformControls.attach(doc1);
			PlatformControls.attach(doc2);

			var inputs = doc1.getElementsByTagName("input");
			equals(inputs.length, 120);
			var firstSheet = inputs.item(0).userAgentShadow().adoptedStyleSheets[0];
			assert(firstSheet != null);
			for (i in 1...inputs.length) {
				equals(inputs.item(i).userAgentShadow().adoptedStyleSheets[0], firstSheet);
			}
			// Exact same cached StyleSheetData across documents on the same platform
			var otherSheet = doc2.getElementById("c").userAgentShadow().adoptedStyleSheets[0];
			equals(otherSheet, firstSheet);
			// Different platform gets its own distinct cached sheet
			var winSheet = ControlPlatform.sheet(Windows, Checkbox);
			assert(winSheet != firstSheet);
		});

		test("checkbox & radio states (:checked, :indeterminate, :disabled) and activation", () -> {
			var doc = Dom.parse('<!doctype html><input id=c type=checkbox><input id=r1 type=radio name=g><input id=r2 type=radio name=g>');
			ControlPlatform.setForDocument(doc, MacOS);
			PlatformControls.attach(doc);
			var c:HTMLInputElement = cast doc.getElementById("c");
			var r1:HTMLInputElement = cast doc.getElementById("r1");
			var r2:HTMLInputElement = cast doc.getElementById("r2");

			var checkMark = findClass(c.userAgentShadow(), "ua-check");
			var dashMark = findClass(c.userAgentShadow(), "ua-dash");

			// Initially unchecked: neither checkmark nor dash shown
			var s = CssCascade.styles(doc);
			equals(s.computed(checkMark).text("display"), "none");
			equals(s.computed(dashMark).text("display"), "none");

			// Indeterminate: dash shown, checkmark hidden
			c.indeterminate = true;
			s = CssCascade.styles(doc);
			equals(s.computed(checkMark).text("display"), "none");
			equals(s.computed(dashMark).text("display"), "block");

			// Clicking clears indeterminate and checks the box
			c.dispatchEvent(new MouseEvent("click", {bubbles: true, cancelable: true, composed: true}));
			equals(c.checked, true);
			equals(c.indeterminate, false);
			s = CssCascade.styles(doc);
			equals(s.computed(checkMark).text("display"), "block");
			equals(s.computed(dashMark).text("display"), "none");

			// Disabled dims the host
			c.disabled = true;
			s = CssCascade.styles(doc);
			equals(s.computed(c).text("opacity"), "0.45");

			// Radio group mutual exclusion
			r1.checked = true;
			equals([r1.checked, r2.checked], [true, false]);
			r2.checked = true;
			equals([r1.checked, r2.checked], [false, true]);
			s = CssCascade.styles(doc);
			equals(s.computed(findClass(r1.userAgentShadow(), "ua-dot")).text("display"), "none");
			equals(s.computed(findClass(r2.userAgentShadow(), "ua-dot")).text("display"), "block");
		});

		test("range slider: track/fill/thumb sync, keyboard stepping, pointer drag, input & change events", () -> {
			var page = new Page(400, 200, null, null, @:privateAccess HtmlOpen.cascade);
			var doc = page.document;
			ControlPlatform.setForDocument(doc, IOS);
			doc.body.setAttribute("style", "margin:0");
			doc.body.innerHTML = '<input id=r type=range min=0 max=100 step=10 value=20 style="display:block;width:200px;height:28px;margin:0">';
			page.update();

			var r:HTMLInputElement = cast doc.getElementById("r");
			var fill = findClass(r.userAgentShadow(), "ua-fill");
			var thumb = findClass(r.userAgentShadow(), "ua-thumb");
			equals(fill.getAttribute("style"), "width: 20%;");
			equals(thumb.getAttribute("style"), "left: 20%;");

			var inputs = 0, changes = 0;
			r.addEventListener("input", _ -> inputs++);
			r.addEventListener("change", _ -> changes++);

			// Keyboard navigation: Right (+10), Up (+10), Left (-10), PageUp (+10), End (100), Home (0)
			r.focus();
			page.keyDown(Key.RIGHT, 0);
			equals(r.value, "30");
			equals(fill.getAttribute("style"), "width: 30%;");
			page.keyDown(Key.UP, 0);
			equals(r.value, "40");
			page.keyDown(Key.LEFT, 0);
			equals(r.value, "30");
			page.keyDown(Key.END, 0);
			equals(r.value, "100");
			equals(thumb.getAttribute("style"), "left: 100%;");
			page.keyDown(Key.HOME, 0);
			equals(r.value, "0");
			equals(inputs, 5);
			equals(changes, 5);

			// Pointer drag across the 200px slider: down at x=100 (50%), move to x=160 (80%), up
			var changesBeforeDrag = changes;
			var inputsBeforeDrag = inputs;
			page.pointerDown(100, 14, 1);
			equals(r.value, "50");
			page.pointerMove(160, 14);
			equals(r.value, "80");
			equals(fill.getAttribute("style"), "width: 80%;");
			equals(changes, changesBeforeDrag); // change fires on release, not mid-drag
			page.pointerUp(160, 14, 1);
			equals(changes, changesBeforeDrag + 1);
			assert(inputs >= inputsBeforeDrag + 2);
		});

		test("button/submit/reset, color swatch, and file inputs", () -> {
			var doc = Dom.parse('<!doctype html>'
				+ '<input id=sub type=submit>'
				+ '<input id=rst type=reset>'
				+ '<input id=btn type=button value="Save">'
				+ '<input id=col type=color value="#ff3366">'
				+ '<input id=coldef type=color>'
				+ '<input id=fil type=file>'
				+ '<input id=film type=file multiple>');
			PlatformControls.attach(doc, MacOS);

			equals(findClass(doc.getElementById("sub").userAgentShadow(), "ua-label").textContent, "Submit");
			equals(findClass(doc.getElementById("rst").userAgentShadow(), "ua-label").textContent, "Reset");
			equals(findClass(doc.getElementById("btn").userAgentShadow(), "ua-label").textContent, "Save");

			// Reactive value update on submit button
			var sub:HTMLInputElement = cast doc.getElementById("sub");
			sub.value = "Go";
			equals(findClass(sub.userAgentShadow(), "ua-label").textContent, "Go");

			// Color swatch
			var col:HTMLInputElement = cast doc.getElementById("col");
			var colDef:HTMLInputElement = cast doc.getElementById("coldef");
			equals(findClass(col.userAgentShadow(), "ua-swatch").getAttribute("style"), "background-color: #ff3366;");
			equals(findClass(colDef.userAgentShadow(), "ua-swatch").getAttribute("style"), "background-color: #000000;");
			col.value = "#00cc88";
			equals(findClass(col.userAgentShadow(), "ua-swatch").getAttribute("style"), "background-color: #00cc88;");

			// File input button + status text
			var fil:HTMLInputElement = cast doc.getElementById("fil");
			var film:HTMLInputElement = cast doc.getElementById("film");
			equals(findClass(fil.userAgentShadow(), "ua-file-btn").textContent, "Choose File");
			equals(findClass(fil.userAgentShadow(), "ua-file-name").textContent, "No file chosen");
			equals(findClass(film.userAgentShadow(), "ua-file-btn").textContent, "Choose Files");
			ControlShadow.of(fil).setFileName("report.pdf");
			equals(findClass(fil.userAgentShadow(), "ua-file-name").textContent, "report.pdf");
		});

		test("progress (determinate & indeterminate) and meter (optimum / suboptimum / even-less-good)", () -> {
			var doc = Dom.parse('<!doctype html>'
				+ '<progress id=pdet value=30 max=100></progress>'
				+ '<progress id=pind></progress>'
				+ '<meter id=mopt min=0 max=100 low=30 high=70 optimum=50 value=50></meter>'
				+ '<meter id=msub min=0 max=100 low=30 high=70 optimum=50 value=20></meter>'
				+ '<meter id=mbad min=0 max=100 low=30 high=70 optimum=20 value=90></meter>');
			PlatformControls.attach(doc, Linux);

			var pdet:Element = cast doc.getElementById("pdet");
			var pind:Element = cast doc.getElementById("pind");
			var pdetBar = findClass(pdet.userAgentShadow(), "ua-bar");
			var pindBar = findClass(pind.userAgentShadow(), "ua-bar");
			equals(pdetBar.getAttribute("style"), "width: 30%;");
			equals(pindBar.hasAttribute("style"), false);

			var styles = CssCascade.styles(doc);
			// Indeterminate progress matches :host(:indeterminate) .ua-bar
			equals(styles.computed(pindBar).text("width"), "35%");

			// Meter regions & colors
			var moptBar = findClass(doc.getElementById("mopt").userAgentShadow(), "ua-bar");
			var msubBar = findClass(doc.getElementById("msub").userAgentShadow(), "ua-bar");
			var mbadBar = findClass(doc.getElementById("mbad").userAgentShadow(), "ua-bar");
			equals(moptBar.getAttribute("data-meter-state"), "optimum");
			equals(msubBar.getAttribute("data-meter-state"), "suboptimum");
			equals(mbadBar.getAttribute("data-meter-state"), "even-less-good");
			equals(moptBar.getAttribute("style"), "width: 50%;");
			equals(mbadBar.getAttribute("style"), "width: 90%;");
			// Distinct colors per meter region
			var cOpt = styles.computed(moptBar).text("background-color");
			var cSub = styles.computed(msubBar).text("background-color");
			var cBad = styles.computed(mbadBar).text("background-color");
			assert(cOpt != cSub && cSub != cBad && cOpt != cBad);
		});

		test("details & summary: two-slot UA shadow DOM, default Details fallback, open/close toggle", () -> {
			var doc = Dom.parse('<!doctype html>'
				+ '<details id=d1><summary id=s1>Custom</summary><p id=b1>HiddenBody</p></details>'
				+ '<details id=d2><p id=b2>FallbackBody</p></details>');
			PlatformControls.attach(doc, MacOS);

			var d1:Element = cast doc.getElementById("d1");
			var s1:Element = cast doc.getElementById("s1");
			var d2:Element = cast doc.getElementById("d2");

			// Closed state: only summaries visible (d1 shows Custom, d2 shows fallback "Details")
			var btClosed = buildDoc(doc);
			var textClosed = allText(btClosed.root);
			assert(textClosed.indexOf("Custom") >= 0);
			assert(textClosed.indexOf("HiddenBody") < 0);
			assert(textClosed.indexOf("Details") >= 0);
			assert(textClosed.indexOf("FallbackBody") < 0);

			// Clicking author <summary> opens d1 and dispatches toggle
			var toggles1 = 0;
			d1.addEventListener("toggle", _ -> toggles1++);
			s1.dispatchEvent(new MouseEvent("click", {bubbles: true, cancelable: true, composed: true}));
			equals(d1.hasAttribute("open"), true);
			equals(toggles1, 1);

			// Clicking fallback <summary> inside d2's UA shadow root opens d2 and dispatches toggle
			var toggles2 = 0;
			d2.addEventListener("toggle", _ -> toggles2++);
			var fallbackSum = findClass(d2.userAgentShadow(), "ua-default-summary");
			assert(fallbackSum != null);
			fallbackSum.dispatchEvent(new MouseEvent("click", {bubbles: true, cancelable: true, composed: true}));
			equals(d2.hasAttribute("open"), true);
			equals(toggles2, 1);

			// Open state: both bodies now render via flat tree
			var btOpen = buildDoc(doc);
			var textOpen = allText(btOpen.root);
			assert(textOpen.indexOf("HiddenBody") >= 0);
			assert(textOpen.indexOf("FallbackBody") >= 0);
		});

		test("dynamic input.type switching updates UA shadow DOM and ReplacedContent cleanly", () -> {
			var doc = Dom.parse('<!doctype html><input id=dyn type=text value="hello">');
			PlatformControls.attach(doc, Windows);
			var inp:HTMLInputElement = cast doc.getElementById("dyn");

			equals(ControlShadow.of(inp).kind, ControlKind.Text);
			assert(TextControl.of(inp) != null);
			equals(inp.shadowRoot, null);

			// Switch text -> checkbox
			inp.type = "checkbox";
			equals(ControlShadow.of(inp).kind, ControlKind.Checkbox);
			equals(TextControl.of(inp), null);
			equals(ReplacedContent.of(inp), null);
			assert(findClass(inp.userAgentShadow(), "ua-check") != null);

			// Switch checkbox -> range
			inp.type = "range";
			equals(ControlShadow.of(inp).kind, ControlKind.Range);
			assert(findClass(inp.userAgentShadow(), "ua-thumb") != null);

			// Switch range -> color
			inp.type = "color";
			equals(ControlShadow.of(inp).kind, ControlKind.Color);
			assert(findClass(inp.userAgentShadow(), "ua-swatch") != null);

			// Switch color -> submit
			inp.type = "submit";
			equals(ControlShadow.of(inp).kind, ControlKind.Button);
			assert(findClass(inp.userAgentShadow(), "ua-label") != null);

			// Switch submit -> text (TextControl restored)
			inp.type = "text";
			equals(ControlShadow.of(inp).kind, ControlKind.Text);
			assert(TextControl.of(inp) != null);
			equals(inp.shadowRoot, null);
		});

		test("author accent-color override and appearance: none respected cleanly", () -> {
			var doc = Dom.parse('<!doctype html><style>'
				+ '#acc { accent-color: rgb(225, 29, 72); }'
				+ '#none { appearance: none; width: 28px; height: 28px; border: 2px solid rgb(0, 128, 0); background-color: rgb(255, 255, 0); }'
				+ '</style>'
				+ '<input id=acc type=checkbox checked>'
				+ '<input id=none type=checkbox checked>');
			PlatformControls.attach(doc, MacOS);
			var styles = CssCascade.styles(doc);
			PlatformControls.syncDocument(doc, styles);

			var acc:HTMLInputElement = cast doc.getElementById("acc");
			var none:HTMLInputElement = cast doc.getElementById("none");

			// Re-resolve after syncing computed accent-color & appearance
			styles = CssCascade.styles(doc);
			var accBox = findClass(acc.userAgentShadow(), "ua-box");
			equals(styles.computed(accBox).text("background-color"), "rgb(225, 29, 72)");

			// appearance: none hides UA shadow root wrapper and lets author styles control the host
			var noneRoot = findClass(none.userAgentShadow(), "ua-root");
			equals(styles.computed(noneRoot).text("display"), "none");
			equals(styles.computed(none).text("width"), "28px");
			equals(styles.computed(none).text("background-color"), "rgb(255, 255, 0)");
			// Light DOM host was NOT mutated with any extra attributes
			equals(none.hasAttribute("data-appearance"), false);
			equals(acc.hasAttribute("style"), false);
		});

		test("TextControl & SelectControl backwards compatibility with UA Shadow DOM", () -> {
			var page = new Page(300, 200, null, null, @:privateAccess HtmlOpen.cascade);
			var doc = page.document;
			ControlPlatform.setForDocument(doc, Android);
			doc.body.innerHTML = '<input id=t type=text><textarea id=a>abc</textarea><select id=s><option>One</option><option>Two</option></select>';
			page.update();

			var t:HTMLInputElement = cast doc.getElementById("t");
			var a:HTMLTextAreaElement = cast doc.getElementById("a");
			var s:HTMLSelectElement = cast doc.getElementById("s");

			assert(TextControl.of(t) != null);
			assert(TextControl.of(a) != null);
			assert(SelectControl.of(s) != null);
			assert(ReplacedContent.of(s) != null);
			assert(t.userAgentShadow() != null && t.shadowRoot == null);
			assert(a.userAgentShadow() != null && a.shadowRoot == null);
			assert(s.userAgentShadow() != null && s.shadowRoot == null);

			// Select popup still opens, highlights with platform accent, chooses option, and closes
			s.focus();
			page.keyDown(Key.SPACE, 0);
			var popup = SelectControl.of(s).popup;
			assert(popup != null);
			equals(popup.childNodes.length, 2);
			page.keyDown(Key.DOWN, 0);
			page.keyDown(Key.ENTER, 0);
			equals(s.value, "Two");
			equals(SelectControl.of(s).popup, null);
		});

		test("global ControlPlatform.current override & reset + live PlatformControls.setPlatform switch", () -> {
			var prev = ControlPlatform.current;
			ControlPlatform.current = Android;
			equals(ControlPlatform.current, Android);
			var doc = Dom.parse('<!doctype html><input id=cb type=checkbox>');
			PlatformControls.attach(doc);
			equals(ControlShadow.of(cast doc.getElementById("cb")).platform, Android);
			// Live switch to IOS updates adopted stylesheet immediately
			PlatformControls.setPlatform(doc, IOS);
			equals(ControlShadow.of(cast doc.getElementById("cb")).platform, IOS);
			equals(doc.getElementById("cb").userAgentShadow().adoptedStyleSheets[0], ControlPlatform.sheet(IOS, Checkbox));
			ControlPlatform.reset();
			equals(ControlPlatform.current, ControlPlatform.detect());
			ControlPlatform.current = prev;
			ControlPlatform.reset();
		});

		test("controls inserted restyle nothing else: no rule indexed again, no style let go", () -> {
			HtmlOpen.use();
			var doc = Dom.parse("<!doctype html><style>b { color: red }</style><b id=b>x</b><ul id=list></ul>");
			var page = new Page(300, 200, doc, null, @:privateAccess HtmlOpen.cascade);
			page.update();
			var css = (cast page.view.styles : helder.engine.ui.box.CascadeStyles).css, b = doc.getElementById("b"), list = doc.getElementById("list");
			list.innerHTML = "<li><input type=checkbox><button>x</button></li>";
			page.update();
			var indexed = css.reindexed, style = css.cached(b);
			assert(style != null);
			for (i in 0...3) {
				list.innerHTML = [for (_ in 0...i + 2) "<li><input type=checkbox><button>x</button></li>"].join("");
				page.update();
				equals(css.reindexed, indexed);
				equals(css.cached(b) == style, true);
			}
			equals(page.view.boxesOf(list.getElementsByTagName("button").item(0)).length, 1);
			list.getElementsByTagName("button").item(0).textContent = "more";
			page.update();
			equals(allText(page.view.boxesOf(list.getElementsByTagName("button").item(0))[0]), "more");
			page.dispose();
		});

		test("what a button holds inherits from it", () -> {
			HtmlOpen.use();
			var doc = Dom.parse('<!doctype html><button style="display: flex; border-radius: 9px"><span id=a style="display: inherit; border-radius: inherit">x</span></button>');
			var page = new Page(300, 200, doc, null, @:privateAccess HtmlOpen.cascade), a = doc.getElementById("a");
			page.update();
			var css = (cast page.view.styles : helder.engine.ui.box.CascadeStyles).css;
			equals([css.computed(a).text("display"), css.computed(a).text("border-top-left-radius")], ["flex", "9px"]);
			a.parentElement.setAttribute("style", "border-radius: 7px");
			page.update();
			equals([css.computed(a).text("display"), css.computed(a).text("border-top-left-radius")], ["inline-block", "7px"]);
			page.dispose();
		});
	});
}

private function findClass(root:helder.engine.dom.Node, cls:String):Null<Element> {
	if (root == null) return null;
	var n = root.firstChild;
	while (n != null) {
		if (n.nodeType == helder.engine.dom.Node.ELEMENT_NODE) {
			var e:Element = cast n;
			var c = e.getAttribute("class");
			if (c != null && (" " + c + " ").indexOf(" " + cls + " ") >= 0) return e;
			var inner = findClass(e, cls);
			if (inner != null) return inner;
		}
		n = n.nextSibling;
	}
	return null;
}

private function buildDoc(doc:helder.engine.dom.Document):BoxTree
	return BoxTree.build(doc, CssCascade.styles(doc), {contexts: helder.engine.ui.flow.Contexts.all(), counters: s -> new helder.engine.css.CssCounters(s)});

private function allText(b:Null<Box>):String {
	if (b == null) return "";
	var out = new StringBuf();
	function walk(x:Box) {
		if (x.kind == Text && x.text != null) out.add(x.text);
		for (c in x.children()) walk(c);
	}
	walk(b);
	return out.toString();
}
