package helder.engine.ui.flow;

import helder.engine.ui.box.FontMatch;
import helder.tools.test.Test;

function tests() {
	describe("FontSets", () -> {
		test("documents without faces of their own share their words, one with them has its own", () -> {
			var a = new FontMatch(), b = new FontMatch(), c = new FontMatch();
			equals(a.inlines.shaper == b.inlines.shaper, true);
			c.faces.add("Mine", c.system.match("sans-serif", 400, false));
			equals(c.inlines.shaper == a.inlines.shaper, false);
			c.faces.truncate(0);
			equals(c.inlines.shaper == a.inlines.shaper, true);
		});
	});
}
