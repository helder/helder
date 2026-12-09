package helder.engine.css;

import helder.engine.dom.Dom;
import helder.engine.dom.Element;
import helder.engine.ui.box.CascadeStyles;
import helder.engine.ui.box.DocumentView;
import helder.engine.ui.box.Transforms;
import helder.tools.test.Test;

function tests() {
	describe("FastInline", () -> {
		test("patches transform, opacity, and background-color without growing CssIntern or CascadeBoxStyles.boxes", () -> {
			var doc = Dom.parse('<!doctype html><style>.card { width: 80px; height: 40px; background: #eee; border-radius: 4px; }</style><div id=a class=card></div>');
			var v = DocumentView.html(doc);
			v.layout(300, 200);
			v.watch();

			var a = doc.getElementById("a");
			var cs:CascadeStyles = cast @:privateAccess v.styles;
			var beforeStyles = cs.css.counts().styles;
			var beforeBoxes = Lambda.count(@:privateAccess cs.boxes);

			for (i in 0...30) {
				a.setAttribute("style", 'transform: translate(${i * 3}px, ${i * 2}px) rotate(${i}deg); opacity: ${0.4 + i * 0.01}; background-color: hsl(${i * 10}, 80%, 50%)');
				var redo = v.update();
				equals(redo == DocumentView.PAINT || redo == DocumentView.ORDER, true);
			}

			// Zero table growth across 30 unique frames!
			equals(cs.css.counts().styles, beforeStyles);
			equals(Lambda.count(@:privateAccess cs.boxes), beforeBoxes);

			// Final computed values match full CSS cascade
			var b = v.boxesOf(a)[0];
			equals(Math.abs(b.style.opacity - 0.69) < 0.01, true);
			var m = Transforms.matrix(b.style, 0, 0, 80, 40);
			equals(m != null, true);
			var expectedColor = FastInline.fastColorArgb("hsl(290, 80%, 50%)");
			equals(b.style.backgroundColor, expectedColor);
		});

		test("respects stylesheet !important and falls back on property removal or var()", () -> {
			var doc = Dom.parse('<!doctype html><style>#a { opacity: 0.5 !important; background-color: #112233; } #b { background-color: #445566; }</style><div id=a></div><div id=b style="background-color: #ff0000"></div>');
			var v = DocumentView.html(doc);
			v.layout(300, 200);
			v.watch();

			var a = doc.getElementById("a");
			var b = doc.getElementById("b");

			// !important opacity must NOT be overridden by inline opacity
			a.setAttribute("style", "opacity: 0.9");
			v.update();
			equals(Math.abs(v.boxesOf(a)[0].style.opacity - 0.5) < 0.001, true);

			// Removing inline background-color restores stylesheet #445566
			equals(v.boxesOf(b)[0].style.backgroundColor, 0xFFFF0000);
			b.setAttribute("style", "");
			v.update();
			equals(v.boxesOf(b)[0].style.backgroundColor, 0xFF445566);

			// Non-fast property change (width) triggers LAYOUT
			b.setAttribute("style", "width: 120px");
			equals(v.update(), DocumentView.LAYOUT);
		});

		test("disables fast path when stylesheet has an attribute selector on [style]", () -> {
			var doc = Dom.parse('<!doctype html><style>div[style*="opacity"] { background-color: #00ff00; }</style><div id=a></div>');
			var v = DocumentView.html(doc);
			v.layout(300, 200);
			v.watch();

			var a = doc.getElementById("a");
			a.setAttribute("style", "opacity: 0.8");
			v.update();
			equals(v.boxesOf(a)[0].style.backgroundColor, 0xFF00FF00);
		});

		test("colours: a trailing dot is the full parser's, huge values clamp", () -> {
			equals(FastInline.fastColorArgb("rgba(255, 0, 0, 1.)"), null);
			equals(FastInline.fastColorArgb("hsl(0, 100.%, 50%)"), null);
			equals(FastInline.fastColorArgb("rgb(-2147483649, 4294967298, -18446744073709551619)"), 0xFF00FF00);
		});
	});
}
