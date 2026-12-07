package helder.js.dom;

import helder.js.Builtins;
import helder.js.eval.Eval;
import helder.tools.test.Test;

function initFrames() {
	Builtins.init();
	Builtins.installPromise();
	Builtins.installDom();
	Builtins.installDomFrames();
	Builtins.installDomStyle();
	Builtins.installDomShadow();
}

function tests() {
	describe("CSSOM View (JS/DOM)", () -> {
		test("Window viewport, Screen, scroll/scrollTo/scrollBy, and matchMedia / MediaQueryListEvent", () -> {
			initFrames();
			var res:String = Eval.script("
				(function() {
					if (window.innerWidth !== 800 || window.innerHeight !== 600) return 'viewport:' + innerWidth + 'x' + innerHeight;
					if (window.outerWidth !== 800 || window.outerHeight !== 600) return 'outer';
					if (window.devicePixelRatio !== 1) return 'dpr';
					if (!(window.screen instanceof Screen) || screen.width !== 800 || screen.height !== 600 || screen.colorDepth !== 24 || screen.pixelDepth !== 24) return 'screen';
					if (!screen.orientation || typeof screen.orientation.type !== 'string') return 'orientation';

					var mql = window.matchMedia('(min-width: 500px)');
					if (!(mql instanceof MediaQueryList) || !(mql instanceof EventTarget) || !mql.matches) return 'mql-match';
					var mql2 = window.matchMedia('(min-width: 2000px)');
					if (mql2.matches) return 'mql-nomatch';

					var ev = new MediaQueryListEvent('change', {media: '(min-width: 500px)', matches: true, bubbles: true, cancelable: true});
					if (ev.media !== '(min-width: 500px)' || !ev.matches || !ev.bubbles || !ev.cancelable) return 'mqle';

					var called = false;
					var fn = function() { called = true; };
					mql.addListener(fn);
					mql.dispatchEvent(ev);
					if (!called) return 'addListener';
					called = false;
					mql.removeListener(fn);
					mql.dispatchEvent(ev);
					if (called) return 'removeListener';
					return 'ok';
				})()
			");
			equals(res, "ok");
		});

		test("Headless layout rects, client*/offset*/scroll* metrics, negative margins, and scrollParent()", () -> {
			initFrames();
			var res:String = Eval.script("
				(function() {
					var style = document.createElement('style');
					style.textContent = [
						'body { margin: 0; }',
						'#box { position: relative; width: 200px; height: 100px; padding: 10px; border: 5px solid black; overflow: auto; }',
						'#child { width: 500px; height: 400px; margin-left: 20px; margin-top: 15px; }',
						'#neg { width: 90px; border: 10px solid black; overflow: hidden; }',
						'#negin { width: 100px; height: 100px; margin: -10px; }',
						'#zparent { zoom: 2; }',
						'#zchild { zoom: 1.5; }'
					].join('\\n');
					document.head.appendChild(style);
					document.body.innerHTML = '<div id=\"box\"><div id=\"child\"></div></div><div id=\"neg\"><div id=\"negin\"></div></div><div id=\"zparent\"><div id=\"zchild\"></div></div><details id=\"det\"><summary>S</summary><div id=\"hiddenInDet\">H</div></details>';

					var box = document.getElementById('box');
					var child = document.getElementById('child');
					var r = box.getBoundingClientRect();
					if (r.width !== 230 || r.height !== 130) return 'rect:' + r.width + 'x' + r.height;
					if (box.clientLeft !== 5 || box.clientTop !== 5 || box.clientWidth !== 220 || box.clientHeight !== 120)
						return 'client:' + box.clientLeft + ',' + box.clientTop + ',' + box.clientWidth + ',' + box.clientHeight;
					if (box.offsetWidth !== 230 || box.offsetHeight !== 130) return 'offset:' + box.offsetWidth + 'x' + box.offsetHeight;
					if (document.body.offsetParent !== null) return 'body-offsetParent';
					if (child.offsetParent !== box) return 'child-offsetParent';
					if (child.scrollParent() !== box) return 'scrollParent';

					// Element scrolling & clamping
					box.scrollTo({left: 50, top: 40});
					if (box.scrollLeft !== 50 || box.scrollTop !== 40) return 'scrollTo:' + box.scrollLeft + ',' + box.scrollTop;
					box.scrollBy(10, 20);
					if (box.scrollLeft !== 60 || box.scrollTop !== 60) return 'scrollBy:' + box.scrollLeft + ',' + box.scrollTop;

					// Unreachable negative-margin overflow excluded from scrollWidth
					var neg = document.getElementById('neg');
					if (neg.scrollWidth !== 90) return 'neg-scrollWidth:' + neg.scrollWidth;

					// currentCSSZoom multiplies ancestor zoom factors
					var zc = document.getElementById('zchild');
					if (zc.currentCSSZoom !== 3) return 'zoom:' + zc.currentCSSZoom;

					// checkVisibility on closed <details>
					var hid = document.getElementById('hiddenInDet');
					if (hid.checkVisibility() !== false) return 'details-closed';
					document.getElementById('det').setAttribute('open', '');
					if (hid.checkVisibility() !== true) return 'details-open';
					style.remove();
					document.body.innerHTML = '';
					return 'ok';
				})()
			");
			equals(res, "ok");
		});

		test("scrollIntoView with scroll-margin, scroll-padding, RTL, and vertical-rl writing-mode", () -> {
			initFrames();
			var res:String = Eval.script("
				(function() {
					var style = document.createElement('style');
					style.textContent = [
						'body { margin: 0; }',
						'#s1 { width: 200px; height: 200px; overflow: scroll; scroll-padding-top: 20px; }',
						'#t1 { margin-top: 300px; width: 50px; height: 50px; scroll-margin-top: 10px; }',
						'#s2 { writing-mode: vertical-rl; overflow: scroll; width: 300px; height: 300px; }',
						'#c2 { width: 600px; height: 600px; }',
						'.b2 { float: left; width: 200px; height: 200px; }'
					].join('\\n');
					document.head.appendChild(style);
					document.body.innerHTML = '<div id=\"s1\"><div id=\"t1\"></div><div style=\"height:500px\"></div></div>'
						+ '<div id=\"s2\"><div id=\"c2\">'
						+ '<div class=\"b2\"></div><div class=\"b2\"></div><div class=\"b2\"></div>'
						+ '<div class=\"b2\"></div><div class=\"b2\" id=\"t2\"></div><div class=\"b2\"></div>'
						+ '<div class=\"b2\"></div><div class=\"b2\"></div><div class=\"b2\"></div>'
						+ '</div></div>';

					var s1 = document.getElementById('s1');
					var t1 = document.getElementById('t1');
					t1.scrollIntoView({block: 'start', inline: 'start'});
					if (s1.scrollTop !== 270) return 'margin-padding:' + s1.scrollTop;

					var s2 = document.getElementById('s2');
					var t2 = document.getElementById('t2');
					t2.scrollIntoView({block: 'start', inline: 'start'});
					var ok = (s2.scrollLeft === -200 && s2.scrollTop === 200);
					var msg = 'vrl:' + s2.scrollLeft + ',' + s2.scrollTop;
					style.remove();
					document.body.innerHTML = '';
					if (!ok) return msg;
					return 'ok';
				})()
			");
			equals(res, "ok");
		});

		test("elementFromPoint, elementsFromPoint, caretPositionFromPoint, Range rects, and GeometryUtils", () -> {
			initFrames();
			var res:String = Eval.script("
				(function() {
					var style = document.createElement('style');
					style.textContent = 'body { margin: 0; } #hit { width: 120px; height: 60px; padding: 10px; border: 5px solid black; } #none { display: none; }';
					document.head.appendChild(style);
					document.body.innerHTML = '<div id=\"hit\">Hello world</div><div id=\"none\">Hidden</div>';

					// Parameter validation: missing or non-finite args throw TypeError
					var te1 = false, te2 = false;
					try { document.elementFromPoint(1); } catch (e) { te1 = e instanceof TypeError; }
					try { document.elementFromPoint(NaN, 5); } catch (e) { te2 = e instanceof TypeError; }
					if (!te1 || !te2) return 'efp-args';

					var hit = document.getElementById('hit');
					if (document.elementFromPoint(20, 20) !== hit) return 'efp';
					var stack = document.elementsFromPoint(20, 20);
					if (!Array.isArray(stack) || stack[0] !== hit) return 'esfp';

					var cp = document.caretPositionFromPoint(20, 20);
					if (!cp || !cp.offsetNode || cp.offset < 0) return 'caret';

					var range = document.createRange();
					range.selectNodeContents(hit);
					var rr = range.getBoundingClientRect();
					if (!(rr instanceof DOMRect) || rr.width <= 0) return 'range-rect:' + rr.width;

					var quads = hit.getBoxQuads({box: 'padding'});
					if (quads.length !== 1 || quads[0].p1.x !== 5 || quads[0].p1.y !== 5) return 'quads';
					var pt = document.convertPointFromNode({x: 0, y: 0}, hit, {fromBox: 'content'});
					if (pt.x !== 15 || pt.y !== 15) return 'convertPt:' + pt.x + ',' + pt.y;

					// display:none throws NotFoundError
					var nfe = false;
					try { document.convertPointFromNode({x: 0, y: 0}, document.getElementById('none')); } catch (e) { nfe = e.name === 'NotFoundError'; }
					style.remove();
					document.body.innerHTML = '';
					if (!nfe) return 'notfound';
					return 'ok';
				})()
			");
			equals(res, "ok");
		});

		test("Scroll promises, table wrapper metrics, flex reverse scrollWidth/Height, auto-margin getBoxQuads, z-index hit testing, and dynamic zoom", () -> {
			initFrames();
			var res:String = Eval.script("
				(function() {
					var style = document.createElement('style');
					style.textContent = [
						'body { margin: 0; }',
						'#sc { width: 100px; height: 100px; overflow: scroll; }',
						'#sc > div { width: 500px; height: 500px; }',
						'#fl { display: flex; flex-direction: row-reverse; flex-wrap: wrap-reverse; width: 80px; height: 80px; padding: 1px 4px 8px 16px; border-width: 1px 50px 40px 4px; border-style: solid; overflow: hidden; }',
						'#fl > div { margin: -100px; width: 300px; height: 300px; }',
						'#mc { width: 100px; height: 50px; }',
						'#mi { display: block; width: 14px; height: 4px; border: 3px solid blue; margin: auto; }',
						'#zback { position: absolute; left: 0; top: 0; width: 50px; height: 50px; z-index: -1; }',
						'#zfront { position: absolute; left: 0; top: 0; width: 50px; height: 50px; z-index: 10; }',
						'#znorm { position: absolute; left: 0; top: 0; width: 50px; height: 50px; }'
					].join('\\n');
					document.head.appendChild(style);
					document.body.innerHTML = [
						'<div id=\"sc\"><div></div></div>',
						'<div id=\"fl\"><div></div></div>',
						'<table id=\"tbl\" style=\"width:20px;height:30px\"><caption style=\"width:40px;height:20px\"></caption></table>',
						'<div id=\"mc\"><span id=\"mi\"></span></div>',
						'<div id=\"zfront\"></div><div id=\"znorm\"></div><div id=\"zback\"></div>',
						'<div id=\"zp\" style=\"zoom:2\"><div id=\"zh\" style=\"display:none\"></div></div>',
						'<div id=\"zd\"></div>'
					].join('');

					var sc = document.getElementById('sc');
					var p1 = sc.scrollTo({top: 50, behavior: 'instant'});
					if (!(p1 instanceof Promise)) return 'scroll-promise';
					if (sc.scrollTop !== 50) return 'scroll-instant:' + sc.scrollTop;
					var pSmooth = sc.scrollTo({top: 200, behavior: 'smooth'});
					if (!(pSmooth instanceof Promise)) return 'smooth-promise';
					if (sc.scrollTop >= 200) return 'smooth-not-immediate:' + sc.scrollTop;
					sc.scrollTo({top: 0, behavior: 'instant'});
					if (typeof document.body.animate !== 'function') return 'animate-missing';
					var anim = document.body.animate({opacity: [0, 1]}, {duration: 1});
					if (!(anim.finished instanceof Promise)) return 'animate-finished';
					anim.finish();

					var fl = document.getElementById('fl');
					if (fl.scrollWidth !== 184 || fl.scrollHeight !== 208) return 'flex-scroll:' + fl.scrollWidth + 'x' + fl.scrollHeight;

					var tbl = document.getElementById('tbl');
					if (tbl.clientLeft !== 0 || tbl.clientTop !== 0 || tbl.clientWidth !== 40 || tbl.clientHeight !== 50)
						return 'table-client:' + tbl.clientLeft + ',' + tbl.clientTop + ',' + tbl.clientWidth + 'x' + tbl.clientHeight;

					var mi = document.getElementById('mi');
					if (mi.getBoxQuads({box: 'margin'})[0].getBounds().width !== 100) return 'auto-margin-quad';

					var topHit = document.elementFromPoint(10, 10);
					if (topHit.id !== 'zfront') return 'z-hit:' + (topHit ? topHit.id : 'null');

					var zh = document.getElementById('zh');
					if (zh.currentCSSZoom !== 1) return 'zoom-hidden:' + zh.currentCSSZoom;
					var zd = document.getElementById('zd');
					zd.style.zoom = 2;
					if (zd.currentCSSZoom !== 2) return 'zoom-dyn:' + zd.currentCSSZoom;

					style.remove();
					document.body.innerHTML = '';
					return 'ok';
				})()
			");
			equals(res, "ok");
		});

		test("requestAnimationFrame timestamp aligns with performance.now() on real-clock ticks", () -> {
			initFrames();
			Builtins.installWebGlobals();
			var res:String = Eval.script("
				(function() {
					window.__t0 = performance.now();
					window.__s1 = -1;
					window.__s2 = -1;
					requestAnimationFrame(function(s) {
						window.__s1 = s;
						requestAnimationFrame(function(s2) {
							window.__s2 = s2;
						});
					});
					return 'scheduled';
				})()
			");
			equals(res, "scheduled");
			// Simulate real wall-clock ticks (as ContentProcess / UiWindow pass haxe.Timer.stamp() >= 1e7)
			var now = haxe.Timer.stamp();
			helder.engine.ui.Clock.tick(now);
			helder.engine.ui.Clock.tick(now + 1 / 60);
			var check:String = Eval.script("
				(function() {
					if (window.__s1 < 0 || window.__s2 < 0) return 'unfired:' + window.__s1 + ',' + window.__s2;
					if (window.__s1 < window.__t0) return 'negative-delta:' + window.__s1 + '<' + window.__t0;
					if (window.__s2 < window.__s1) return 'non-monotonic:' + window.__s2 + '<' + window.__s1;
					return 'ok';
				})()
			");
			equals(check, "ok");
		});
	});
}
