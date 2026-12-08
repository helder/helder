package helder.engine.css;

import helder.engine.dom.Dom;
import helder.engine.dom.Element;
import helder.engine.dom.ElementState;
import helder.engine.dom.ShadowRoot;
import helder.engine.dom.ShadowRoot.StyleSheetData;
import helder.tools.test.Test;

// CSS Scoping Level 1, Shadow DOM styles, encapsulation cascade context,
// focus delegation, activeElement retargeting, and UA Shadow Root groundwork.
function tests() {
	describe("CSS Scoping Level 1", () -> {
		test("tree-scoped <style> encapsulation and UA rules", () -> {
			var doc = Dom.parse('<!doctype html><style>p { color: rgb(255, 0, 0); }</style><p id=light>L</p><div id=host></div>');
			var host:Element = cast doc.getElementById("host");
			var sr = host.attachShadow({mode: "open"});
			sr.innerHTML = '<style>p { color: rgb(0, 128, 0); }</style><p id=in>S</p><slot id=sl></slot>';
			var styles = CssCascade.styles(doc);
			var light:Element = cast doc.getElementById("light");
			var inside:Element = cast sr.getElementById("in");
			var slotEl:Element = cast sr.getElementById("sl");
			equals(styles.computed(light).text("color"), "rgb(255, 0, 0)");
			// shadow rule applies inside shadow, document rule does NOT leak in
			equals(styles.computed(inside).text("color"), "rgb(0, 128, 0)");
			// UA rules apply inside shadow (p is block, slot is contents)
			equals(styles.computed(inside).text("display"), "block");
			equals(styles.computed(slotEl).text("display"), "contents");

			// sibling shadow root does not receive first shadow root's rules
			var host2 = doc.createElement("div");
			doc.body.appendChild(host2);
			var sr2 = host2.attachShadow({mode: "open"});
			sr2.innerHTML = '<p id=in2>S2</p>';
			var inside2:Element = cast sr2.getElementById("in2");
			// neither red (document) nor green (sr1) — inherits default black
			equals(styles.computed(inside2).text("color"), "rgb(0, 0, 0)");
		});

		test("a featureless host: :not() of what may match it, :has() beside :host", () -> {
			function matched(selector:String):Bool {
				var doc = Dom.parse("<!doctype html><div id=host class=h></div>"), host = doc.getElementById("host");
				host.attachShadow({mode: "open"}).innerHTML = '<style>$selector { z-index: 1 }</style><p class=in></p>';
				return CssCascade.styles(doc).computed(host).text("z-index") == "1";
			}
			equals([":not(:not(:host))", ":not(:host(.nope))", ":host:has(> .in)"].map(matched), [true, true, true]);
			equals([":not(div)", ":not(:host(.h))", ":has(.in)", ":host:has(.out)"].map(matched), [false, false, false, false]);
			equals(["@namespace url(x); :host", "@namespace url(x); :is(:host)"].map(matched), [true, false]);
		});

		test("flat-tree inheritance across shadow root and slot", () -> {
			var doc = Dom.parse('<!doctype html><style>#host { color: rgb(10, 20, 30); }</style><div id=host><span id=slotted>hi</span></div>');
			var host:Element = cast doc.getElementById("host");
			var sr = host.attachShadow({mode: "open"});
			sr.innerHTML = '<style>slot { color: rgb(40, 50, 60); }</style><div id=direct>D</div><slot></slot>';
			var styles = CssCascade.styles(doc);
			var direct:Element = cast sr.getElementById("direct");
			var slotted:Element = cast doc.getElementById("slotted");
			// direct child of shadow root inherits from host
			equals(styles.computed(direct).text("color"), "rgb(10, 20, 30)");
			// slotted element inherits from its assigned <slot>, not directly from host
			equals(styles.computed(slotted).text("color"), "rgb(40, 50, 60)");
		});

		test(":host, :host(<compound>), :host-context(<compound>) and featureless host", () -> {
			var doc = Dom.parse('<!doctype html><div class=theme><div id=h1 class=active></div><div id=h2></div></div>');
			var h1:Element = cast doc.getElementById("h1");
			var h2:Element = cast doc.getElementById("h2");
			for (h in [h1, h2]) {
				var sr = h.attachShadow({mode: "open"});
				sr.innerHTML = '<style>'
					+ 'div { background-color: rgb(255, 0, 0); }'
					+ ':host { color: rgb(1, 2, 3); }'
					+ ':host(.active) { color: rgb(4, 5, 6); }'
					+ ':host-context(.theme) { border-top-color: rgb(7, 8, 9); }'
					+ ':host(.active) span { color: rgb(10, 11, 12); }'
					+ '</style><span id=child>x</span>';
			}
			var styles = CssCascade.styles(doc);
			// featureless host: `div` inside shadow does NOT match host
			equals(styles.computed(h1).text("background-color"), "rgba(0, 0, 0, 0)");
			equals(styles.computed(h1).text("color"), "rgb(4, 5, 6)");
			equals(styles.computed(h2).text("color"), "rgb(1, 2, 3)");
			equals(styles.computed(h1).text("border-top-color"), "rgb(7, 8, 9)");
			equals(styles.computed(h2).text("border-top-color"), "rgb(7, 8, 9)");
			// descendant combinator from :host(.active)
			equals(styles.computed(cast h1.shadowRoot.getElementById("child")).text("color"), "rgb(10, 11, 12)");
			equals(styles.computed(cast h2.shadowRoot.getElementById("child")).text("color"), "rgb(1, 2, 3)");
		});

		test("::slotted(<compound>), nested slots, fallback exclusion, and sub-pseudo", () -> {
			var doc = Dom.parse('<!doctype html><div id=outer><span id=a class=hi>A</span><em id=b>B</em></div>');
			var outer:Element = cast doc.getElementById("outer");
			var sr1 = outer.attachShadow({mode: "open"});
			sr1.innerHTML = '<style>'
				+ '::slotted(.hi) { color: rgb(0, 0, 255); }'
				+ '::slotted(.hi)::before { content: "["; color: rgb(255, 0, 0); }'
				+ 'slot[name=empty]::slotted(*) { color: rgb(123, 123, 123); }'
				+ '</style>'
				+ '<div id=inner><slot id=s1></slot></div>'
				+ '<slot name=empty><b id=fb>fallback</b></slot>';
			var inner:Element = cast sr1.getElementById("inner");
			var sr2 = inner.attachShadow({mode: "open"});
			sr2.innerHTML = '<style>::slotted(em) { color: rgb(0, 128, 0); }</style><slot id=s2></slot>';

			var styles = CssCascade.styles(doc);
			var a:Element = cast doc.getElementById("a");
			var b:Element = cast doc.getElementById("b");
			var fb:Element = cast sr1.getElementById("fb");
			equals(styles.computed(a).text("color"), "rgb(0, 0, 255)");
			equals(styles.generates(a, "before"), true);
			equals(styles.computed(a, "before").text("color"), "rgb(255, 0, 0)");
			// nested slot: b is flattened through s1 into s2
			equals(styles.computed(b).text("color"), "rgb(0, 128, 0)");
			// fallback content of empty slot does NOT match its own slot's ::slotted(*)
			equals(styles.computed(fb).text("color"), "rgb(0, 0, 0)");
		});

		test("::part() matching, multiple parts, trailing pseudo-classes, and exportparts", () -> {
			var doc = Dom.parse('<!doctype html><style>'
				+ '#outer::part(btn) { color: rgb(10, 20, 30); }'
				+ '#outer::part(btn primary) { background-color: rgb(40, 50, 60); }'
				+ '#outer::part(btn):hover { color: rgb(70, 80, 90); }'
				+ '#outer::part(exported) { color: rgb(100, 110, 120); }'
				+ '#outer::part(hidden) { color: rgb(200, 0, 0); }'
				+ '</style><div id=outer></div>');
			var outer:Element = cast doc.getElementById("outer");
			var sr1 = outer.attachShadow({mode: "open"});
			sr1.innerHTML = '<button id=b1 part="btn primary">OK</button><div id=inner exportparts="deep: exported"></div>';
			var inner:Element = cast sr1.getElementById("inner");
			var sr2 = inner.attachShadow({mode: "open"});
			sr2.innerHTML = '<span id=d1 part="deep">D1</span><span id=d2 part="hidden">D2</span>';

			var styles = CssCascade.styles(doc);
			var b1:Element = cast sr1.getElementById("b1");
			var d1:Element = cast sr2.getElementById("d1");
			var d2:Element = cast sr2.getElementById("d2");
			equals(styles.computed(b1).text("color"), "rgb(10, 20, 30)");
			equals(styles.computed(b1).text("background-color"), "rgb(40, 50, 60)");
			// trailing :hover on ::part(btn)
			b1.setState(ElementState.HOVER, true);
			styles.forget([b1]);
			equals(styles.computed(b1).text("color"), "rgb(70, 80, 90)");
			// exportparts forwarding across nested shadow root
			equals(styles.computed(d1).text("color"), "rgb(100, 110, 120)");
			// unexported part does NOT match outer ::part()
			equals(styles.computed(d2).text("color"), "rgb(0, 0, 0)");
		});

		test("encapsulation cascade context (CSS Cascade 5 §6.1): normal vs !important", () -> {
			var doc = Dom.parse('<!doctype html><style>'
				+ '#host { color: rgb(1, 0, 0); background-color: rgb(2, 0, 0) !important; }'
				+ '#slotted { color: rgb(3, 0, 0); background-color: rgb(4, 0, 0) !important; }'
				+ '#host::part(p) { color: rgb(5, 0, 0); background-color: rgb(6, 0, 0) !important; }'
				+ '</style><div id=host><span id=slotted>S</span></div>');
			var host:Element = cast doc.getElementById("host");
			var sr = host.attachShadow({mode: "open"});
			sr.innerHTML = '<style>'
				+ ':host(#host) { color: rgb(0, 1, 0); background-color: rgb(0, 2, 0) !important; }'
				+ '::slotted(#slotted) { color: rgb(0, 3, 0); background-color: rgb(0, 4, 0) !important; }'
				+ '#part { color: rgb(0, 5, 0); background-color: rgb(0, 6, 0) !important; }'
				+ '</style><slot></slot><div id=part part=p style="color: rgb(0, 0, 9)">P</div>';

			var styles = CssCascade.styles(doc);
			var slotted:Element = cast doc.getElementById("slotted");
			var partEl:Element = cast sr.getElementById("part");

			// :host: outer normal beats inner :host normal; inner :host !important beats outer !important
			equals(styles.computed(host).text("color"), "rgb(1, 0, 0)");
			equals(styles.computed(host).text("background-color"), "rgb(0, 2, 0)");

			// ::slotted(): outer normal beats inner ::slotted() normal; inner ::slotted() !important beats outer !important
			equals(styles.computed(slotted).text("color"), "rgb(3, 0, 0)");
			equals(styles.computed(slotted).text("background-color"), "rgb(0, 4, 0)");

			// ::part(): outer ::part() normal beats inner normal AND inner inline style; inner !important beats outer ::part() !important
			equals(styles.computed(partEl).text("color"), "rgb(5, 0, 0)");
			equals(styles.computed(partEl).text("background-color"), "rgb(0, 6, 0)");
		});

		test("adoptedStyleSheets on ShadowRoot and Document, replace() and disabled", () -> {
			var doc = Dom.parse('<!doctype html><div id=host></div><p id=docp>D</p>');
			var host:Element = cast doc.getElementById("host");
			var sr = host.attachShadow({mode: "open"});
			sr.innerHTML = '<p id=sp>S</p>';

			var docSheet = new StyleSheetData();
			docSheet.replace('p { color: rgb(11, 22, 33); }');
			doc.adoptedStyleSheets = [docSheet];

			var srSheet = new StyleSheetData();
			srSheet.replace('p { color: rgb(44, 55, 66); }');
			sr.adoptedStyleSheets = [srSheet];

			var styles = CssCascade.styles(doc);
			var docP:Element = cast doc.getElementById("docp");
			var srP:Element = cast sr.getElementById("sp");
			equals(styles.computed(docP).text("color"), "rgb(11, 22, 33)");
			equals(styles.computed(srP).text("color"), "rgb(44, 55, 66)");

			// live replace() updates styles automatically
			srSheet.replace('p { color: rgb(77, 88, 99); }');
			equals(styles.computed(srP).text("color"), "rgb(77, 88, 99)");

			// disabled sheet stops applying
			srSheet.setDisabled(true);
			equals(styles.computed(srP).text("color"), "rgb(0, 0, 0)");
		});

		test("style sharing does not bleed across shadow roots or slot assignments", () -> {
			var doc = Dom.parse('<!doctype html><div id=h><span id=s1 slot=a>1</span><span id=s2 slot=b>2</span></div>');
			var h:Element = cast doc.getElementById("h");
			var sr = h.attachShadow({mode: "open"});
			sr.innerHTML = '<style>slot[name=a] { color: rgb(255, 0, 0); } slot[name=b] { color: rgb(0, 0, 255); }</style><slot name=a></slot><slot name=b></slot>';
			var styles = CssCascade.styles(doc);
			equals(styles.computed(cast doc.getElementById("s1")).text("color"), "rgb(255, 0, 0)");
			equals(styles.computed(cast doc.getElementById("s2")).text("color"), "rgb(0, 0, 255)");
		});
	});

	describe("Shadow DOM focus delegation & UA Shadow Root", () -> {
		test("delegatesFocus, activeElement retargeting, :focus on host, :focus-within", () -> {
			var doc = Dom.parse('<!doctype html><div id=wrap><div id=host></div></div>');
			var wrap:Element = cast doc.getElementById("wrap");
			var host:Element = cast doc.getElementById("host");
			var sr = host.attachShadow({mode: "open", delegatesFocus: true});
			sr.innerHTML = '<div id=inner><input id=inp><button id=btn>B</button></div>';
			var inner:Element = cast sr.getElementById("inner");
			var inp:Element = cast sr.getElementById("inp");
			var btn:Element = cast sr.getElementById("btn");

			host.focus();
			// delegatesFocus focuses first focusable descendant in flat tree
			equals(sr.activeElement, inp);
			// document.activeElement retargets to host
			equals(doc.activeElement, host);
			// :focus matches both the focused element and ancestor shadow host
			assert((inp.state & ElementState.FOCUS) != 0);
			assert((host.state & ElementState.FOCUS) != 0);
			// :focus-within matches flat-tree ancestors
			assert((inner.state & ElementState.FOCUS_WITHIN) != 0);
			assert((wrap.state & ElementState.FOCUS_WITHIN) != 0);

			// calling host.focus() while already focused inside shadow tree keeps current focus (btn)
			btn.focus();
			equals(sr.activeElement, btn);
			host.focus();
			equals(sr.activeElement, btn);

			// host.blur() blurs focus inside shadow tree
			host.blur();
			equals(sr.activeElement, null);
			equals(doc.activeElement, doc.body);
			equals(host.state & ElementState.FOCUS, 0);
			equals(wrap.state & ElementState.FOCUS_WITHIN, 0);

			// removing shadow host while focused inside shadow tree clears focus
			inp.focus();
			equals(sr.activeElement, inp);
			host.remove();
			equals(sr.activeElement, null);
			equals(doc.activeElement, doc.body);
		});

		test("UA Shadow Root is hidden from JS APIs, blocks attachShadow, and renders/styles internally", () -> {
			var doc = Dom.parse('<!doctype html><style>span { color: rgb(255, 0, 0); }</style><div id=ctrl></div>');
			var ctrl:Element = cast doc.getElementById("ctrl");
			var ua = ctrl.attachUserAgentShadow();
			assert(ua.isUserAgent);
			equals(ua.mode, "closed");
			equals(ctrl.userAgentShadow(), ua);
			// NOT exposed via Element.shadowRoot
			equals(ctrl.shadowRoot, null);
			// author attachShadow throws NotSupportedError
			var threw = false;
			try {
				ctrl.attachShadow({mode: "open"});
			} catch (_:Dynamic) {
				threw = true;
			}
			assert(threw);
			// UA shadow styles are isolated from document author rules
			ua.innerHTML = '<style>:host { display: inline-block; } span { color: rgb(0, 128, 0); }</style><span id=label>ok</span>';
			var styles = CssCascade.styles(doc);
			equals(styles.computed(ctrl).text("display"), "inline-block");
			equals(styles.computed(cast ua.getElementById("label")).text("color"), "rgb(0, 128, 0)");
			// NOT cloned by cloneNode(true)
			var copy:Element = cast ctrl.cloneNode(true);
			equals(copy.userAgentShadow(), null);
		});
	});
}
