package helder.js.dom;

import helder.js.Builtins;
import helder.js.eval.Eval;
import helder.tools.test.Test;

private function run(svg:String, script:String):String {
	Builtins.init();
	Builtins.installPromise();
	Builtins.installDom();
	Builtins.installDomFrames();
	Builtins.installDomStyle();
	Dom.adopt(helder.engine.dom.Dom.parse('<!doctype html><body style="margin: 0"><svg id=s width=200 height=100 viewBox="0 0 100 50" style="display: block">$svg</svg>'));
	return Eval.run('{ let r = e => [e.x, e.y, e.width, e.height].join(), x = document.getElementById("x"), s = document.getElementById("s"); $script }');
}

function tests() {
	describe("svg elements", () -> {
		test("a group's box: its shapes', transformed, in its units and the window's", () -> {
			equals(run("<g id=x transform='translate(10 0)'><rect width=10 height=5 /><circle cx=20 cy=10 r=5 transform='scale(2)' /></g>",
				"[r(x.getBBox()), r(x.getBoundingClientRect()), x.getScreenCTM().e, x.ownerSVGElement === s].join('|')"), "0,0,50,30|20,0,100,60|20|true");
		});

		test("a path's length and points, an open and a closed one", () -> {
			equals(run("<path id=x d='M0 0H30V40' />", "let p = x.getPointAtLength(40), a = x.getTotalLength(); x.setAttribute('d', 'M0 0H30V40Z'); [a, p.x, p.y, x.getTotalLength(), x instanceof SVGPathElement].join()"),
				"70,30,10,120,true");
		});

		test("animated lengths: read in user units, written to the attribute", () -> {
			equals(run("<rect id=x width='50%' height='1in' />",
				"let w = x.width.baseVal, h = x.height.baseVal, was = [w.value, h.value, h.valueInSpecifiedUnits]; w.value = 20; was.concat(x.getAttribute('width'), x.width === x.width, s.viewBox.baseVal.width, x.className.baseVal).join()"),
				"50,96,1,20%,true,100,");
		});

		test("a transform list's one matrix", () -> {
			equals(run("<g id=x transform='translate(5) scale(2)' />", "let l = x.transform.baseVal, n = l.numberOfItems, m = l.consolidate().matrix; [n, m.a, m.e, x.getAttribute('transform')].join('|')"), "2|2|5|matrix(2 0 0 2 5 0)");
		});

		test("the shape under a point, by its paint and pointer-events", () -> {
			equals(run("<rect id=a width=50 height=50 /><rect id=x width=50 height=50 fill=none stroke=red stroke-width=4 />", "
				let at = (x, y) => document.elementFromPoint(x, y).id, was = [at(50, 50), at(2, 50), at(150, 50)];
				x.setAttribute('pointer-events', 'fill');
				was.concat(at(50, 50)).join()"), "a,x,s,x");
		});
	});
}
