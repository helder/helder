package helder.js.dom;

import helder.js.Builtins;
import helder.js.eval.Eval;
import helder.tools.test.Test;

function initGeometry() {
	Builtins.init();
	Builtins.installJson();
	Builtins.installTypedArrays();
	Builtins.installDom();
	Builtins.installDomFrames();
}

function tests() {
	describe("Geometry Interfaces Level 1 (JS/DOM)", () -> {
		test("DOMPointReadOnly and DOMPoint constructors, fromPoint, toJSON, and matrixTransform", () -> {
			initGeometry();
			var res:String = Eval.script("
				(function() {
					var pr = new DOMPointReadOnly(1, 2, 3, 4);
					if (pr.x !== 1 || pr.y !== 2 || pr.z !== 3 || pr.w !== 4) return 'pr-init';
					pr.x = 99;
					if (pr.x !== 1) return 'pr-readonly';
					var p0 = new DOMPoint();
					if (p0.x !== 0 || p0.y !== 0 || p0.z !== 0 || p0.w !== 1) return 'p-default';
					var p = DOMPoint.fromPoint({x: 3, y: 4});
					if (!(p instanceof DOMPoint) || !(p instanceof DOMPointReadOnly)) return 'p-proto';
					if (p.z !== 0 || p.w !== 1) return 'p-fromPoint';
					p.x = 5;
					if (p.x !== 5) return 'p-writable';
					var j = JSON.stringify(p.toJSON());
					if (j !== '{\"x\":5,\"y\":4,\"z\":0,\"w\":1}') return 'p-json:' + j;
					var tp = p.matrixTransform({a: 2, d: 3, e: 10, f: 20});
					if (!(tp instanceof DOMPoint) || tp.x !== 20 || tp.y !== 32 || tp.z !== 0 || tp.w !== 1) return 'p-xform:' + tp.x + ',' + tp.y;
					return 'ok';
				})()
			");
			equals(res, "ok");
		});

		test("DOMRectReadOnly, DOMRect (negative width/height), DOMRectList, and DOMQuad", () -> {
			initGeometry();
			var res:String = Eval.script("
				(function() {
					var r = new DOMRect(10, 20, -4, -6);
					if (r.left !== 6 || r.right !== 10 || r.top !== 14 || r.bottom !== 20) return 'neg-edges';
					var rr = DOMRectReadOnly.fromRect({x: 1, y: 2, width: 3, height: 4});
					if (!(rr instanceof DOMRectReadOnly) || rr instanceof DOMRect) return 'rr-proto';
					if (rr.top !== 2 || rr.right !== 4 || rr.bottom !== 6 || rr.left !== 1) return 'rr-edges';
					var q = DOMQuad.fromRect({x: 10, y: 20, width: 30, height: 40});
					if (!(q instanceof DOMQuad)) return 'q-proto';
					if (q.p1.x !== 10 || q.p1.y !== 20 || q.p2.x !== 40 || q.p2.y !== 20 || q.p3.x !== 40 || q.p3.y !== 60 || q.p4.x !== 10 || q.p4.y !== 60) return 'q-pts';
					var b = q.getBounds();
					if (!(b instanceof DOMRect) || b.x !== 10 || b.y !== 20 || b.width !== 30 || b.height !== 40) return 'q-bounds';
					var q2 = DOMQuad.fromQuad(q);
					if (q2.p3.x !== 40 || q2.p3.y !== 60) return 'q-fromQuad';
					var div = document.createElement('div');
					var rl = div.getClientRects();
					if (!(rl instanceof DOMRectList) || rl.length !== 0 || rl.item(0) !== null) return 'rectlist';
					return 'ok';
				})()
			");
			equals(res, "ok");
		});

		test("DOMMatrixReadOnly and DOMMatrix 2D/3D math, CSS transform parsing, and WebKitCSSMatrix alias", () -> {
			initGeometry();
			var res:String = Eval.script("
				(function() {
					if (WebKitCSSMatrix !== DOMMatrix) return 'alias';
					var id = new DOMMatrix();
					if (!id.is2D || !id.isIdentity || id.m11 !== 1 || id.m44 !== 1) return 'id';

					var m2 = new DOMMatrix([2, 0, 0, 3, 10, 20]);
					if (!m2.is2D || m2.isIdentity || m2.a !== 2 || m2.d !== 3 || m2.e !== 10 || m2.f !== 20) return 'm2-arr';
					if (m2.toString() !== 'matrix(2, 0, 0, 3, 10, 20)') return 'm2-str:' + m2.toString();

					var inv = m2.inverse();
					var prod = m2.multiply(inv);
					if (Math.abs(prod.a - 1) > 1e-9 || Math.abs(prod.d - 1) > 1e-9 || Math.abs(prod.e) > 1e-9 || Math.abs(prod.f) > 1e-9) return 'inv';

					var m3 = new DOMMatrix().translate(1, 2, 3).scale(2, 3, 4);
					if (m3.is2D || m3.m41 !== 1 || m3.m42 !== 2 || m3.m43 !== 3 || m3.m11 !== 2 || m3.m22 !== 3 || m3.m33 !== 4) return 'm3-3d';
					var pt = m3.transformPoint({x: 1, y: 1, z: 1, w: 1});
					if (pt.x !== 3 || pt.y !== 5 || pt.z !== 7 || pt.w !== 1) return 'm3-pt:' + pt.x + ',' + pt.y + ',' + pt.z;
					var m3u = new DOMMatrix().scale3d(2);
					if (m3u.is2D || m3u.m11 !== 2 || m3u.m22 !== 2 || m3u.m33 !== 2) return 'm3-scale3d';

					var mCss = new DOMMatrix('translate(10px, calc(5px + 15px)) scale(2)');
					if (!mCss.is2D || mCss.a !== 2 || mCss.d !== 2 || mCss.e !== 10 || mCss.f !== 20) return 'css-parse:' + mCss.toString();

					var mRot = new DOMMatrix('rotate(90deg)');
					if (Math.abs(mRot.a) > 1e-9 || Math.abs(mRot.b - 1) > 1e-9 || Math.abs(mRot.c + 1) > 1e-9 || Math.abs(mRot.d) > 1e-9) return 'css-rot';

					var ro = DOMMatrixReadOnly.fromMatrix({a: 1, b: 0, c: 0, d: 1, e: 5, f: 6});
					if (!(ro instanceof DOMMatrixReadOnly) || ro instanceof DOMMatrix || ro.e !== 5 || ro.f !== 6) return 'ro-from';
					var f64 = ro.toFloat64Array();
					if (f64.length !== 16 || f64[12] !== 5 || f64[13] !== 6) return 'f64';
					var fromF32 = DOMMatrix.fromFloat32Array(new Float32Array([1,0,0,0, 0,1,0,0, 0,0,1,0, 7,8,9,1]));
					if (fromF32.is2D || fromF32.m41 !== 7 || fromF32.m42 !== 8 || fromF32.m43 !== 9) return 'fromF32';

					var threw = false;
					try { new DOMMatrix('not-a-transform(1)'); } catch (e) { threw = e.name === 'SyntaxError'; }
					if (!threw) return 'syntax-err';

					var threwFixup = false;
					try { DOMMatrix.fromMatrix({a: 2, m11: 3}); } catch (e) { threwFixup = e instanceof TypeError; }
					if (!threwFixup) return 'fixup-err';

					return 'ok';
				})()
			");
			equals(res, "ok");
		});

		test("structuredClone for DOMPoint/DOMRect/DOMQuad/DOMMatrix and DOMRectList wrapper caching", () -> {
			Builtins.init();
			Builtins.installJson();
			Builtins.installTypedArrays();
			Builtins.installStructuredClone();
			Builtins.installDom();
			Builtins.installDomMessaging();
			Builtins.installDomFrames();
			Builtins.installDomStyle();
			var res:String = Eval.script("
				(function() {
					var p = new DOMPoint(1, 2, 3, 4);
					var pc = structuredClone(p);
					if (!(pc instanceof DOMPoint) || pc === p || pc.x !== 1 || pc.y !== 2 || pc.z !== 3 || pc.w !== 4) return 'pt';
					var pr = new DOMPointReadOnly(5, 6, 7, 8);
					var prc = structuredClone(pr);
					if (!(prc instanceof DOMPointReadOnly) || prc instanceof DOMPoint || prc.x !== 5) return 'ptro';

					var r = new DOMRect(1, 2, 3, 4);
					var rc = structuredClone(r);
					if (!(rc instanceof DOMRect) || rc === r || rc.width !== 3 || rc.height !== 4) return 'rect';

					var q = DOMQuad.fromRect({x: 1, y: 2, width: 3, height: 4});
					var qc = structuredClone(q);
					if (!(qc instanceof DOMQuad) || qc === q || qc.p3.x !== 4 || qc.p3.y !== 6) return 'quad';

					var m = new DOMMatrix([2, 0, 0, 3, 10, 20]);
					var mc = structuredClone(m);
					if (!(mc instanceof DOMMatrix) || mc === m || !mc.is2D || mc.a !== 2 || mc.e !== 10 || mc.f !== 20) return 'mat2d';
					var m3 = new DOMMatrix().translate(1, 2, 3);
					var m3c = structuredClone(m3);
					if (m3c.is2D || m3c.m41 !== 1 || m3c.m42 !== 2 || m3c.m43 !== 3) return 'mat3d';

					var div = document.createElement('div');
					div.style.cssText = 'width: 40px; height: 20px;';
					document.body.appendChild(div);
					var rl = div.getClientRects();
					var ok = (rl.length === 1 && rl[0] === rl.item(0) && rl[0] === rl[0]);
					div.remove();
					if (!ok) return 'rectlist-cache';
					return 'ok';
				})()
			");
			equals(res, "ok");
		});
	});
}
