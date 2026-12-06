package helder.engine.ui.box;

import helder.engine.css.CssCascade;
import helder.engine.css.CssSheet;
import helder.engine.dom.Dom;
import helder.tools.test.Test;

function tests() {
	describe("CascadeStyles", () -> {
		test("pseudo-element skipping, dynamic class toggle, and on-demand computed styles", () -> {
			var doc = Dom.parse('<!doctype html><div id=a class=plain>hi</div><div id=b class=with-before>yo</div>');
			var sheet = CssSheet.parse(
				'*, *::before, *::after { box-sizing: border-box; color: rgb(10, 20, 30); } '
				+ '.with-before::before { content: "hi"; color: rgb(255, 0, 0); }',
				Author
			);
			var css = CssCascade.styles(doc, {author: [sheet]});
			var styles = new CascadeStyles(css);
			var a = doc.getElementById("a");
			var b = doc.getElementById("b");

			// Element matching only reset *::before does not generate a pseudo box or generated text
			equals(css.hasPseudo(a, "before"), true);
			equals(css.generates(a, "before"), false);
			equals(styles.pseudo(a, "before") == null, true);
			equals(styles.generated(a, "before"), "");
			equals(styles.counted(a, 10), false);

			// Element with content generates a pseudo box and generated text
			equals(css.generates(b, "before"), true);
			var pb = styles.pseudo(b, "before");
			equals(pb != null, true);
			equals(styles.generated(b, "before"), "hi");
			// Shared BoxStyle caching for pseudo-elements
			equals(styles.pseudo(b, "before") == pb, true);

			// On-demand computed style still works even when no content is set (getComputedStyle parity)
			var caBefore = css.computed(a, "before");
			equals(caBefore.text("content"), "none");
			equals(caBefore.text("box-sizing"), "border-box");
			equals(caBefore.text("color"), "rgb(10, 20, 30)");

			// Dynamic class toggle adding ::before content
			a.setAttribute("class", "with-before");
			styles.forget([a]);
			equals(css.generates(a, "before"), true);
			equals(styles.pseudo(a, "before") != null, true);
			equals(styles.generated(a, "before"), "hi");
			equals(css.computed(a, "before").text("content"), '"hi"');
			equals(css.computed(a, "before").text("color"), "rgb(255, 0, 0)");

			// Dynamic class toggle removing ::before content
			a.setAttribute("class", "plain");
			styles.forget([a]);
			equals(css.generates(a, "before"), false);
			equals(styles.pseudo(a, "before") == null, true);
			equals(styles.generated(a, "before"), "");
			equals(css.computed(a, "before").text("content"), "none");
		});
	});
}
