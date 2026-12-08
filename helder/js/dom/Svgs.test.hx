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

		test("lists: their items kept as the attribute changes, written to it as they do", () -> {
			equals(run("<polyline id=x points='1,2 3,4' /><text id=t x='1 2'>ab</text>", "
				let l = x.points, p = l.getItem(0), was = p.x; x.setAttribute('points', '5 6 7 8 9 10'); p.y = 0.5;
				let t = document.getElementById('t').x.baseVal, n = s.createSVGLength(); n.valueAsString = '3px'; t.appendItem(n);
				[was, p.x, l.length, l[2].x, x.getAttribute('points'), l.getItem(0) === p, document.getElementById('t').getAttribute('x')].join('|')"),
				"1|5|3|9|5 0.5 7 8 9 10|true|1 2 3px");
		});

		test("enumerations, pairs of numbers and preserveAspectRatio", () -> {
			equals(run("<linearGradient id=x spreadMethod=reflect /><feGaussianBlur id=b stdDeviation='2 3' />", "
				let b = document.getElementById('b'), was = x.spreadMethod.baseVal; x.spreadMethod.baseVal = 3; b.stdDeviationX.baseVal = 0.5; s.preserveAspectRatio.baseVal.align = 2; s.viewBox.baseVal.width = 80;
				[was, x.getAttribute('spreadMethod'), SVGGradientElement.SVG_SPREADMETHOD_PAD, b.getAttribute('stdDeviation'), s.getAttribute('preserveAspectRatio'), s.getAttribute('viewBox')].join('|')"),
				"2|repeat|1|0.5 3|xMinYMin meet|0 0 80 50");
		});

		test("a text's characters: their places, its anchor, along a path", () -> {
			equals(run("<text id=x x='10 50' y=20 font-size=10>a b</text><text id=m x=50 text-anchor=middle font-size=10>wide</text><path id=p d='M0 10H100' /><text id=t><textPath href='#p' startOffset='50%'>a</textPath></text>", "
				let at = id => document.getElementById(id), w = at('m').getComputedTextLength(), m = at('m').getStartPositionOfChar(0).x, p = at('t').getStartPositionOfChar(0);
				[x.getNumberOfChars(), x.getStartPositionOfChar(0).x, x.getStartPositionOfChar(1).x, w > 10, Math.abs(m + w / 2 - 50) < 0.01, p.x, p.y].join()"), "3,10,50,true,true,50,10");
		});

		test("the shape under a point, by its paint and pointer-events", () -> {
			equals(run("<rect id=a width=50 height=50 /><rect id=x width=50 height=50 fill=none stroke=red stroke-width=4 />", "
				let at = (x, y) => document.elementFromPoint(x, y).id, was = [at(50, 50), at(2, 50), at(150, 50)];
				x.setAttribute('pointer-events', 'fill');
				was.concat(at(50, 50)).join()"), "a,x,s,x");
		});
	});
}
