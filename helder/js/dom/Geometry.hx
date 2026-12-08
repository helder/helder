package helder.js.dom;

import helder.engine.dom.DOMException;
import helder.engine.dom.canvas.DOMMatrix;
import helder.js.Lib.*;
import helder.js.TypedArrays;
import helder.js.TypedArrays.JsTypedArray;
import helder.js.Values;
import helder.js.dom.Bind.*;
import helder.js.dom.Bind.JsDom;

using StringTools;

// (DOMPointReadOnly's and DOMPoint's)
class DomPoint {
	public var x:Float;
	public var y:Float;
	public var z:Float;
	public var w:Float;
	public final writable:Bool;

	public function new(x:Float, y:Float, z:Float, w:Float, writable:Bool) {
		this.x = x;
		this.y = y;
		this.z = z;
		this.w = w;
		this.writable = writable;
	}
}

// (DOMRectReadOnly's and DOMRect's)
class DomRect {
	public var x:Float;
	public var y:Float;
	public var width:Float;
	public var height:Float;
	public final writable:Bool;

	public function new(x:Float, y:Float, width:Float, height:Float, writable:Bool) {
		this.x = x;
		this.y = y;
		this.width = width;
		this.height = height;
		this.writable = writable;
	}
}

// (DOMRectList's)
class DomRectList {
	public final rects:Array<DomRect>;
	final wrappers:Array<Dynamic> = [];

	public function new(rects:Array<DomRect>)
		this.rects = rects;

	public function getWrapper(i:Int):Dynamic {
		if (i < 0 || i >= rects.length) return null;
		var w = wrappers[i];
		if (w == null) wrappers[i] = w = Geometry.wrapRect(rects[i]);
		return w;
	}
}

// (DOMQuad's: four live writable DOMPoint wrappers)
class DomQuad {
	public final p1:DomPoint;
	public final p2:DomPoint;
	public final p3:DomPoint;
	public final p4:DomPoint;
	public var w1:Dynamic;
	public var w2:Dynamic;
	public var w3:Dynamic;
	public var w4:Dynamic;

	public function new(p1:DomPoint, p2:DomPoint, p3:DomPoint, p4:DomPoint) {
		this.p1 = p1;
		this.p2 = p2;
		this.p3 = p3;
		this.p4 = p4;
	}
}

// Geometry Interfaces Module Level 1 (https://drafts.fxtf.org/geometry/):
// DOMPointReadOnly, DOMPoint, DOMRectReadOnly, DOMRect, DOMRectList,
// DOMQuad, DOMMatrixReadOnly, DOMMatrix (and legacy alias WebKitCSSMatrix).
// Zero dependency on helder.core.css so closed-world tree-shaking never leaks
// the CSS parser into Frames.setup() or Canvases.setup().
@:access(helder.js.Builtins)
@:access(helder.engine.dom.canvas.DOMMatrix)
class Geometry {
	static var made = false;
	static var madeMatrix = false;

	static var cloneRegistered = false;

	public static function setup() {
		if (made) return;
		made = true;
		setupPoints();
		setupRects();
		setupQuads();
		setupMatrix();
		registerCloneHook();
	}

	static function registerCloneHook() {
		if (cloneRegistered) return;
		cloneRegistered = true;
		var hook = (v:Dynamic, seen:haxe.ds.ObjectMap<Dynamic, Dynamic>, _:Null<haxe.ds.ObjectMap<Dynamic, Dynamic>>) -> cloneGeometry(v, seen);
		Messages.hostCloneHooks.push(hook);
		if (helder.js.Globals.cloneHost == null) helder.js.Globals.cloneHost = hook;
	}

	static function cloneGeometry(v:Dynamic, seen:haxe.ds.ObjectMap<Dynamic, Dynamic>):Dynamic {
		if (!Std.isOfType(v, JsDom)) return undef();
		var target = (cast v : JsDom).target;
		if (Std.isOfType(target, DomPoint)) {
			var p:DomPoint = cast target;
			var copy = makePoint(p.x, p.y, p.z, p.w, p.writable);
			seen.set(v, copy);
			return copy;
		}
		if (Std.isOfType(target, DomRect)) {
			var r:DomRect = cast target;
			var copy = makeRect(r.x, r.y, r.width, r.height, r.writable);
			seen.set(v, copy);
			return copy;
		}
		if (Std.isOfType(target, DomQuad)) {
			var q:DomQuad = cast target;
			var copy = wrapQuad(new DomQuad(
				new DomPoint(q.p1.x, q.p1.y, q.p1.z, q.p1.w, true),
				new DomPoint(q.p2.x, q.p2.y, q.p2.z, q.p2.w, true),
				new DomPoint(q.p3.x, q.p3.y, q.p3.z, q.p3.w, true),
				new DomPoint(q.p4.x, q.p4.y, q.p4.z, q.p4.w, true)
			), proto("DOMQuad"));
			seen.set(v, copy);
			return copy;
		}
		if (Std.isOfType(target, DOMMatrix)) {
			var m:DOMMatrix = cast target;
			var cloned = m._is2D
				? new DOMMatrix([m.m11, m.m12, m.m21, m.m22, m.m41, m.m42])
				: new DOMMatrix([
					m.m11, m.m12, m.m13, m.m14,
					m.m21, m.m22, m.m23, m.m24,
					m.m31, m.m32, m.m33, m.m34,
					m.m41, m.m42, m.m43, m.m44
				]);
			cloned._readonly = m._readonly;
			var copy = cloned.script = new JsDom(proto(m._readonly ? "DOMMatrixReadOnly" : "DOMMatrix"), cloned);
			seen.set(v, copy);
			return copy;
		}
		return undef();
	}

	// Shared between Geometry.setup() (dom.frames) and Canvases.setup() (canvas)
	public static function setupMatrix() {
		if (madeMatrix) return;
		madeMatrix = true;
		if (!made) setupPoints();

		var ro = iface("DOMMatrixReadOnly", null, 0, (a, nt) -> {
			var m = parseMatrixInit(arg(a, 0));
			m._readonly = true;
			return m.script = new JsDom(protoFor(nt, "DOMMatrixReadOnly"), m);
		});
		var roCtor:JsObject = ro.getOwn("constructor");
		roCtor.setOwn("fromMatrix", Builtins.native("fromMatrix", 0, (_, a, _) -> guard(() -> {
			var m = validateAndFixup(arg(a, 0));
			m._readonly = true;
			return m.script = new JsDom(proto("DOMMatrixReadOnly"), m);
		})), 0);
		roCtor.setOwn("fromFloat32Array", Builtins.native("fromFloat32Array", 1, (_, a, _) -> guard(() -> {
			if (a.length < 1) return error("TypeError", "Failed to execute 'fromFloat32Array' on 'DOMMatrixReadOnly': 1 argument required, but only 0 present.");
			var m = fromTypedArray(a[0], TypedArrays.FLOAT32, "Float32Array");
			m._readonly = true;
			return m.script = new JsDom(proto("DOMMatrixReadOnly"), m);
		})), 0);
		roCtor.setOwn("fromFloat64Array", Builtins.native("fromFloat64Array", 1, (_, a, _) -> guard(() -> {
			if (a.length < 1) return error("TypeError", "Failed to execute 'fromFloat64Array' on 'DOMMatrixReadOnly': 1 argument required, but only 0 present.");
			var m = fromTypedArray(a[0], TypedArrays.FLOAT64, "Float64Array");
			m._readonly = true;
			return m.script = new JsDom(proto("DOMMatrixReadOnly"), m);
		})), 0);

		inline function mat(t:Dynamic):DOMMatrix return self(t, DOMMatrix);
		function mutMat(t:Dynamic):DOMMatrix {
			var m = self(t, DOMMatrix);
			if (m._readonly) return error("TypeError", "Illegal invocation");
			return m;
		}

		attr(ro, "a", t -> mat(t).m11);
		attr(ro, "b", t -> mat(t).m12);
		attr(ro, "c", t -> mat(t).m21);
		attr(ro, "d", t -> mat(t).m22);
		attr(ro, "e", t -> mat(t).m41);
		attr(ro, "f", t -> mat(t).m42);
		attr(ro, "m11", t -> mat(t).m11);
		attr(ro, "m12", t -> mat(t).m12);
		attr(ro, "m13", t -> mat(t).m13);
		attr(ro, "m14", t -> mat(t).m14);
		attr(ro, "m21", t -> mat(t).m21);
		attr(ro, "m22", t -> mat(t).m22);
		attr(ro, "m23", t -> mat(t).m23);
		attr(ro, "m24", t -> mat(t).m24);
		attr(ro, "m31", t -> mat(t).m31);
		attr(ro, "m32", t -> mat(t).m32);
		attr(ro, "m33", t -> mat(t).m33);
		attr(ro, "m34", t -> mat(t).m34);
		attr(ro, "m41", t -> mat(t).m41);
		attr(ro, "m42", t -> mat(t).m42);
		attr(ro, "m43", t -> mat(t).m43);
		attr(ro, "m44", t -> mat(t).m44);
		attr(ro, "is2D", t -> mat(t)._is2D);
		attr(ro, "isIdentity", t -> mat(t).isIdentity);

		op(ro, "translate", 0, (t, a) -> {
			var r = mat(t).copy();
			r.translateSelf(optNum(a, 0, 0), optNum(a, 1, 0), optNum(a, 2, 0));
			return wrapMatrix(r);
		});
		op(ro, "scale", 0, (t, a) -> {
			var r = mat(t).copy();
			var sx = optNum(a, 0, 1);
			var sy = absent(arg(a, 1)) ? sx : num(a[1]);
			r.scaleSelf(sx, sy, optNum(a, 2, 1), optNum(a, 3, 0), optNum(a, 4, 0), optNum(a, 5, 0));
			return wrapMatrix(r);
		});
		op(ro, "scaleNonUniform", 0, (t, a) -> {
			var r = mat(t).copy();
			r.scaleSelf(optNum(a, 0, 1), optNum(a, 1, 1), 1, 0, 0, 0);
			return wrapMatrix(r);
		});
		op(ro, "scale3d", 0, (t, a) -> {
			var r = mat(t).copy();
			r.scale3dSelf(optNum(a, 0, 1), optNum(a, 1, 0), optNum(a, 2, 0), optNum(a, 3, 0));
			return wrapMatrix(r);
		});
		op(ro, "rotate", 0, (t, a) -> {
			var r = mat(t).copy();
			applyRotate(r, a);
			return wrapMatrix(r);
		});
		op(ro, "rotateFromVector", 0, (t, a) -> {
			var r = mat(t).copy();
			r.rotateFromVectorSelf(optNum(a, 0, 0), optNum(a, 1, 0));
			return wrapMatrix(r);
		});
		op(ro, "rotateAxisAngle", 0, (t, a) -> {
			var r = mat(t).copy();
			r.rotateAxisAngleSelf(optNum(a, 0, 0), optNum(a, 1, 0), optNum(a, 2, 0), optNum(a, 3, 0));
			return wrapMatrix(r);
		});
		op(ro, "skewX", 0, (t, a) -> {
			var r = mat(t).copy();
			r.skewXSelf(optNum(a, 0, 0));
			return wrapMatrix(r);
		});
		op(ro, "skewY", 0, (t, a) -> {
			var r = mat(t).copy();
			r.skewYSelf(optNum(a, 0, 0));
			return wrapMatrix(r);
		});
		op(ro, "multiply", 0, (t, a) -> {
			var r = mat(t).copy();
			var o = validateAndFixup(arg(a, 0));
			r.multiplySelf(o);
			return wrapMatrix(r);
		});
		op(ro, "flipX", 0, (t, _) -> wrapMatrix(mat(t).flipX()));
		op(ro, "flipY", 0, (t, _) -> wrapMatrix(mat(t).flipY()));
		op(ro, "inverse", 0, (t, _) -> wrapMatrix(mat(t).inverse()));
		op(ro, "transformPoint", 0, (t, a) -> {
			var m = mat(t);
			var p = readPointInit(arg(a, 0));
			var res = m.transformPoint4(p.x, p.y, p.z, p.w);
			return makePoint(res[0], res[1], res[2], res[3], true);
		});
		op(ro, "toFloat32Array", 0, (t, _) -> {
			Builtins.installTypedArrays();
			var m = mat(t);
			return TypedArrays.of(TypedArrays.FLOAT32, cast m.toFloat64Array());
		});
		op(ro, "toFloat64Array", 0, (t, _) -> {
			Builtins.installTypedArrays();
			var m = mat(t);
			return TypedArrays.of(TypedArrays.FLOAT64, cast m.toFloat64Array());
		});
		op(ro, "toString", 0, (t, _) -> matrixToString(mat(t)));
		op(ro, "toJSON", 0, (t, _) -> {
			var m = mat(t);
			return object([
				"a", "b", "c", "d", "e", "f",
				"m11", "m12", "m13", "m14",
				"m21", "m22", "m23", "m24",
				"m31", "m32", "m33", "m34",
				"m41", "m42", "m43", "m44",
				"is2D", "isIdentity"
			], [
				m.m11, m.m12, m.m21, m.m22, m.m41, m.m42,
				m.m11, m.m12, m.m13, m.m14,
				m.m21, m.m22, m.m23, m.m24,
				m.m31, m.m32, m.m33, m.m34,
				m.m41, m.m42, m.m43, m.m44,
				m._is2D, m.isIdentity
			]);
		});

		// DOMMatrix (mutable subclass)
		var rw = iface("DOMMatrix", "DOMMatrixReadOnly", 0, (a, nt) -> {
			var m = parseMatrixInit(arg(a, 0));
			m._readonly = false;
			return m.script = new JsDom(protoFor(nt, "DOMMatrix"), m);
		});
		var rwCtor:JsObject = rw.getOwn("constructor");
		rwCtor.setOwn("fromMatrix", Builtins.native("fromMatrix", 0, (_, a, _) -> guard(() -> {
			var m = validateAndFixup(arg(a, 0));
			m._readonly = false;
			return m.script = new JsDom(proto("DOMMatrix"), m);
		})), 0);
		rwCtor.setOwn("fromFloat32Array", Builtins.native("fromFloat32Array", 1, (_, a, _) -> guard(() -> {
			if (a.length < 1) return error("TypeError", "Failed to execute 'fromFloat32Array' on 'DOMMatrix': 1 argument required, but only 0 present.");
			var m = fromTypedArray(a[0], TypedArrays.FLOAT32, "Float32Array");
			m._readonly = false;
			return m.script = new JsDom(proto("DOMMatrix"), m);
		})), 0);
		rwCtor.setOwn("fromFloat64Array", Builtins.native("fromFloat64Array", 1, (_, a, _) -> guard(() -> {
			if (a.length < 1) return error("TypeError", "Failed to execute 'fromFloat64Array' on 'DOMMatrix': 1 argument required, but only 0 present.");
			var m = fromTypedArray(a[0], TypedArrays.FLOAT64, "Float64Array");
			m._readonly = false;
			return m.script = new JsDom(proto("DOMMatrix"), m);
		})), 0);

		// LegacyWindowAlias: WebKitCSSMatrix === DOMMatrix
		Builtins.globals.set("WebKitCSSMatrix", rwCtor);

		inline function set3dZero(m:DOMMatrix, v:Float):Float {
			if (v != 0) m._is2D = false; // note: NaN != 0 is true, -0 != 0 is false
			return v;
		}
		inline function set3dOne(m:DOMMatrix, v:Float):Float {
			if (v != 1) m._is2D = false; // note: NaN != 1 is true
			return v;
		}

		attr(rw, "a", t -> mutMat(t).m11, (t, v) -> mutMat(t).m11 = num(v));
		attr(rw, "b", t -> mutMat(t).m12, (t, v) -> mutMat(t).m12 = num(v));
		attr(rw, "c", t -> mutMat(t).m21, (t, v) -> mutMat(t).m21 = num(v));
		attr(rw, "d", t -> mutMat(t).m22, (t, v) -> mutMat(t).m22 = num(v));
		attr(rw, "e", t -> mutMat(t).m41, (t, v) -> mutMat(t).m41 = num(v));
		attr(rw, "f", t -> mutMat(t).m42, (t, v) -> mutMat(t).m42 = num(v));
		attr(rw, "m11", t -> mutMat(t).m11, (t, v) -> mutMat(t).m11 = num(v));
		attr(rw, "m12", t -> mutMat(t).m12, (t, v) -> mutMat(t).m12 = num(v));
		attr(rw, "m13", t -> mutMat(t).m13, (t, v) -> { var m = mutMat(t); m.m13 = set3dZero(m, num(v)); });
		attr(rw, "m14", t -> mutMat(t).m14, (t, v) -> { var m = mutMat(t); m.m14 = set3dZero(m, num(v)); });
		attr(rw, "m21", t -> mutMat(t).m21, (t, v) -> mutMat(t).m21 = num(v));
		attr(rw, "m22", t -> mutMat(t).m22, (t, v) -> mutMat(t).m22 = num(v));
		attr(rw, "m23", t -> mutMat(t).m23, (t, v) -> { var m = mutMat(t); m.m23 = set3dZero(m, num(v)); });
		attr(rw, "m24", t -> mutMat(t).m24, (t, v) -> { var m = mutMat(t); m.m24 = set3dZero(m, num(v)); });
		attr(rw, "m31", t -> mutMat(t).m31, (t, v) -> { var m = mutMat(t); m.m31 = set3dZero(m, num(v)); });
		attr(rw, "m32", t -> mutMat(t).m32, (t, v) -> { var m = mutMat(t); m.m32 = set3dZero(m, num(v)); });
		attr(rw, "m33", t -> mutMat(t).m33, (t, v) -> { var m = mutMat(t); m.m33 = set3dOne(m, num(v)); });
		attr(rw, "m34", t -> mutMat(t).m34, (t, v) -> { var m = mutMat(t); m.m34 = set3dZero(m, num(v)); });
		attr(rw, "m41", t -> mutMat(t).m41, (t, v) -> mutMat(t).m41 = num(v));
		attr(rw, "m42", t -> mutMat(t).m42, (t, v) -> mutMat(t).m42 = num(v));
		attr(rw, "m43", t -> mutMat(t).m43, (t, v) -> { var m = mutMat(t); m.m43 = set3dZero(m, num(v)); });
		attr(rw, "m44", t -> mutMat(t).m44, (t, v) -> { var m = mutMat(t); m.m44 = set3dOne(m, num(v)); });

		op(rw, "multiplySelf", 0, (t, a) -> {
			var m = mutMat(t);
			m.multiplySelf(validateAndFixup(arg(a, 0)));
			return t;
		});
		op(rw, "preMultiplySelf", 0, (t, a) -> {
			var m = mutMat(t);
			m.preMultiplySelf(validateAndFixup(arg(a, 0)));
			return t;
		});
		op(rw, "translateSelf", 0, (t, a) -> {
			mutMat(t).translateSelf(optNum(a, 0, 0), optNum(a, 1, 0), optNum(a, 2, 0));
			return t;
		});
		op(rw, "scaleSelf", 0, (t, a) -> {
			var sx = optNum(a, 0, 1);
			var sy = absent(arg(a, 1)) ? sx : num(a[1]);
			mutMat(t).scaleSelf(sx, sy, optNum(a, 2, 1), optNum(a, 3, 0), optNum(a, 4, 0), optNum(a, 5, 0));
			return t;
		});
		op(rw, "scale3dSelf", 0, (t, a) -> {
			mutMat(t).scale3dSelf(optNum(a, 0, 1), optNum(a, 1, 0), optNum(a, 2, 0), optNum(a, 3, 0));
			return t;
		});
		op(rw, "rotateSelf", 0, (t, a) -> {
			applyRotate(mutMat(t), a);
			return t;
		});
		op(rw, "rotateFromVectorSelf", 0, (t, a) -> {
			mutMat(t).rotateFromVectorSelf(optNum(a, 0, 0), optNum(a, 1, 0));
			return t;
		});
		op(rw, "rotateAxisAngleSelf", 0, (t, a) -> {
			mutMat(t).rotateAxisAngleSelf(optNum(a, 0, 0), optNum(a, 1, 0), optNum(a, 2, 0), optNum(a, 3, 0));
			return t;
		});
		op(rw, "skewXSelf", 0, (t, a) -> {
			mutMat(t).skewXSelf(optNum(a, 0, 0));
			return t;
		});
		op(rw, "skewYSelf", 0, (t, a) -> {
			mutMat(t).skewYSelf(optNum(a, 0, 0));
			return t;
		});
		op(rw, "invertSelf", 0, (t, _) -> {
			mutMat(t).invertSelf();
			return t;
		});
		op(rw, "setMatrixValue", 1, (t, a) -> {
			var m = mutMat(t);
			var parsed = parseTransformList(str(a[0]));
			m.copyFrom(parsed);
			return t;
		});

		// Register DOMMatrix wrapper for Interop / Canvas getTransform()
		Bind.register(x -> {
			if (!Std.isOfType(x, DOMMatrix)) return null;
			var m:DOMMatrix = cast x;
			return m.script ?? (m.script = new JsDom(proto(m._readonly ? "DOMMatrixReadOnly" : "DOMMatrix"), m));
		});
	}

	static function setupPoints() {
		if (protos.exists("DOMPointReadOnly")) return;
		var pro = iface("DOMPointReadOnly", null, 0, (a, nt) -> {
			var p = new DomPoint(optNum(a, 0, 0), optNum(a, 1, 0), optNum(a, 2, 0), optNum(a, 3, 1), false);
			return new JsDom(protoFor(nt, "DOMPointReadOnly"), p);
		});
		var proCtor:JsObject = pro.getOwn("constructor");
		proCtor.setOwn("fromPoint", Builtins.native("fromPoint", 0, (_, a, _) -> guard(() -> {
			var p = readPointInit(arg(a, 0));
			return makePoint(p.x, p.y, p.z, p.w, false);
		})), 0);
		inline function pt(t:Dynamic):DomPoint return self(t, DomPoint);
		function mutPt(t:Dynamic):DomPoint {
			var p = self(t, DomPoint);
			if (!p.writable) return error("TypeError", "Illegal invocation");
			return p;
		}
		attr(pro, "x", t -> pt(t).x);
		attr(pro, "y", t -> pt(t).y);
		attr(pro, "z", t -> pt(t).z);
		attr(pro, "w", t -> pt(t).w);
		op(pro, "matrixTransform", 0, (t, a) -> {
			var p = pt(t);
			var m = validateAndFixup(arg(a, 0));
			var res = m.transformPoint4(p.x, p.y, p.z, p.w);
			return makePoint(res[0], res[1], res[2], res[3], true);
		});
		op(pro, "toJSON", 0, (t, _) -> {
			var p = pt(t);
			return object(["x", "y", "z", "w"], [p.x, p.y, p.z, p.w]);
		});

		var pw = iface("DOMPoint", "DOMPointReadOnly", 0, (a, nt) -> {
			var p = new DomPoint(optNum(a, 0, 0), optNum(a, 1, 0), optNum(a, 2, 0), optNum(a, 3, 1), true);
			return new JsDom(protoFor(nt, "DOMPoint"), p);
		});
		var pwCtor:JsObject = pw.getOwn("constructor");
		pwCtor.setOwn("fromPoint", Builtins.native("fromPoint", 0, (_, a, _) -> guard(() -> {
			var p = readPointInit(arg(a, 0));
			return makePoint(p.x, p.y, p.z, p.w, true);
		})), 0);
		attr(pw, "x", t -> mutPt(t).x, (t, v) -> mutPt(t).x = num(v));
		attr(pw, "y", t -> mutPt(t).y, (t, v) -> mutPt(t).y = num(v));
		attr(pw, "z", t -> mutPt(t).z, (t, v) -> mutPt(t).z = num(v));
		attr(pw, "w", t -> mutPt(t).w, (t, v) -> mutPt(t).w = num(v));
	}

	static function setupRects() {
		if (protos.exists("DOMRectReadOnly")) return;
		var ro = iface("DOMRectReadOnly", null, 0, (a, nt) -> {
			var r = new DomRect(optNum(a, 0, 0), optNum(a, 1, 0), optNum(a, 2, 0), optNum(a, 3, 0), false);
			return new JsDom(protoFor(nt, "DOMRectReadOnly"), r);
		});
		var roCtor:JsObject = ro.getOwn("constructor");
		roCtor.setOwn("fromRect", Builtins.native("fromRect", 0, (_, a, _) -> guard(() -> {
			var d = readRectInit(arg(a, 0));
			return makeRect(d.x, d.y, d.width, d.height, false);
		})), 0);
		inline function r(t:Dynamic):DomRect return self(t, DomRect);
		function mutR(t:Dynamic):DomRect {
			var x = self(t, DomRect);
			if (!x.writable) return error("TypeError", "Illegal invocation");
			return x;
		}
		attr(ro, "x", t -> r(t).x);
		attr(ro, "y", t -> r(t).y);
		attr(ro, "width", t -> r(t).width);
		attr(ro, "height", t -> r(t).height);
		attr(ro, "top", t -> {
			var x = r(t);
			return ieeeMin(x.y, x.y + x.height);
		});
		attr(ro, "left", t -> {
			var x = r(t);
			return ieeeMin(x.x, x.x + x.width);
		});
		attr(ro, "bottom", t -> {
			var x = r(t);
			return ieeeMax(x.y, x.y + x.height);
		});
		attr(ro, "right", t -> {
			var x = r(t);
			return ieeeMax(x.x, x.x + x.width);
		});
		op(ro, "toJSON", 0, (t, _) -> {
			var x = r(t);
			return object(["x", "y", "width", "height", "top", "right", "bottom", "left"], [
				x.x, x.y, x.width, x.height,
				ieeeMin(x.y, x.y + x.height),
				ieeeMax(x.x, x.x + x.width),
				ieeeMax(x.y, x.y + x.height),
				ieeeMin(x.x, x.x + x.width)
			]);
		});

		var rw = iface("DOMRect", "DOMRectReadOnly", 0, (a, nt) -> {
			var x = new DomRect(optNum(a, 0, 0), optNum(a, 1, 0), optNum(a, 2, 0), optNum(a, 3, 0), true);
			return new JsDom(protoFor(nt, "DOMRect"), x);
		});
		var rwCtor:JsObject = rw.getOwn("constructor");
		rwCtor.setOwn("fromRect", Builtins.native("fromRect", 0, (_, a, _) -> guard(() -> {
			var d = readRectInit(arg(a, 0));
			return makeRect(d.x, d.y, d.width, d.height, true);
		})), 0);
		attr(rw, "x", t -> mutR(t).x, (t, v) -> mutR(t).x = num(v));
		attr(rw, "y", t -> mutR(t).y, (t, v) -> mutR(t).y = num(v));
		attr(rw, "width", t -> mutR(t).width, (t, v) -> mutR(t).width = num(v));
		attr(rw, "height", t -> mutR(t).height, (t, v) -> mutR(t).height = num(v));

		// DOMRectList
		var rl = iface("DOMRectList", null);
		attr(rl, "length", t -> int(self(t, DomRectList).rects.length));
		op(rl, "item", 1, (t, a) -> {
			var list = self(t, DomRectList);
			var i = ulong(a[0]);
			return list.getWrapper(i);
		});
		rl.setOwn(Symbols.iterator, Builtins.ArrayProto.getOwn(Symbols.iterator), Attr.HIDDEN);
		Dom.indexed.push(x -> Std.isOfType(x, DomRectList) ? {
			length: (cast x : DomRectList).rects.length,
			item: i -> {
				var list:DomRectList = cast x;
				i >= 0 && i < list.rects.length ? list.getWrapper(i) : undef();
			}
		} : null);
	}

	static function setupQuads() {
		if (protos.exists("DOMQuad")) return;
		var q = iface("DOMQuad", null, 0, (a, nt) -> {
			var p1 = readPointInit(arg(a, 0));
			var p2 = readPointInit(arg(a, 1));
			var p3 = readPointInit(arg(a, 2));
			var p4 = readPointInit(arg(a, 3));
			return wrapQuad(new DomQuad(p1, p2, p3, p4), protoFor(nt, "DOMQuad"));
		});
		var qCtor:JsObject = q.getOwn("constructor");
		qCtor.setOwn("fromRect", Builtins.native("fromRect", 0, (_, a, _) -> guard(() -> {
			var d = readRectInit(arg(a, 0));
			var p1 = new DomPoint(d.x, d.y, 0, 1, true);
			var p2 = new DomPoint(d.x + d.width, d.y, 0, 1, true);
			var p3 = new DomPoint(d.x + d.width, d.y + d.height, 0, 1, true);
			var p4 = new DomPoint(d.x, d.y + d.height, 0, 1, true);
			return wrapQuad(new DomQuad(p1, p2, p3, p4), proto("DOMQuad"));
		})), 0);
		qCtor.setOwn("fromQuad", Builtins.native("fromQuad", 0, (_, a, _) -> guard(() -> {
			var d = dict(arg(a, 0));
			var p1 = readPointInit(member(d, "p1"));
			var p2 = readPointInit(member(d, "p2"));
			var p3 = readPointInit(member(d, "p3"));
			var p4 = readPointInit(member(d, "p4"));
			return wrapQuad(new DomQuad(p1, p2, p3, p4), proto("DOMQuad"));
		})), 0);

		inline function qd(t:Dynamic):DomQuad return self(t, DomQuad);
		attr(q, "p1", t -> qd(t).w1);
		attr(q, "p2", t -> qd(t).w2);
		attr(q, "p3", t -> qd(t).w3);
		attr(q, "p4", t -> qd(t).w4);
		op(q, "getBounds", 0, (t, _) -> {
			var x = qd(t);
			var left = ieeeMin(ieeeMin(x.p1.x, x.p2.x), ieeeMin(x.p3.x, x.p4.x));
			var top = ieeeMin(ieeeMin(x.p1.y, x.p2.y), ieeeMin(x.p3.y, x.p4.y));
			var right = ieeeMax(ieeeMax(x.p1.x, x.p2.x), ieeeMax(x.p3.x, x.p4.x));
			var bottom = ieeeMax(ieeeMax(x.p1.y, x.p2.y), ieeeMax(x.p3.y, x.p4.y));
			return makeRect(left, top, right - left, bottom - top, true);
		});
		op(q, "toJSON", 0, (t, _) -> {
			var x = qd(t);
			return object(["p1", "p2", "p3", "p4"], [x.w1, x.w2, x.w3, x.w4]);
		});
	}

	// ---- Public helpers for Frames.hx and Canvases.hx

	public static function makePoint(x:Float, y:Float, z:Float, w:Float, writable:Bool):Dynamic
		return new JsDom(proto(writable ? "DOMPoint" : "DOMPointReadOnly"), new DomPoint(x, y, z, w, writable));

	public static function makeRect(x:Float, y:Float, width:Float, height:Float, writable:Bool):Dynamic
		return wrapRect(new DomRect(x, y, width, height, writable));

	public static function wrapRect(r:DomRect):Dynamic
		return new JsDom(proto(r.writable ? "DOMRect" : "DOMRectReadOnly"), r);

	public static function makeRectList(rects:Array<DomRect>):Dynamic
		return new JsDom(proto("DOMRectList"), new DomRectList(rects), true);

	public static function wrapMatrix(m:DOMMatrix):Dynamic {
		m._readonly = false;
		return m.script = new JsDom(proto("DOMMatrix"), m);
	}

	static function wrapQuad(q:DomQuad, p:JsObject):Dynamic {
		q.w1 = new JsDom(proto("DOMPoint"), q.p1);
		q.w2 = new JsDom(proto("DOMPoint"), q.p2);
		q.w3 = new JsDom(proto("DOMPoint"), q.p3);
		q.w4 = new JsDom(proto("DOMPoint"), q.p4);
		return new JsDom(p, q);
	}

	// ---- Dictionary reading & Geometry §5.1 validate and fixup

	static function optNum(a:Array<Dynamic>, i:Int, def:Float):Float {
		var v = arg(a, i);
		return absent(v) ? def : num(v);
	}

	static function dictNum(d:Dynamic, name:String, def:Float):Float {
		if (d == null) return def;
		var v = getNamed(d, name);
		return absent(v) ? def : num(v);
	}

	static function readPointInit(v:Dynamic):DomPoint {
		var d = dict(v);
		return new DomPoint(dictNum(d, "x", 0), dictNum(d, "y", 0), dictNum(d, "z", 0), dictNum(d, "w", 1), true);
	}

	static function readRectInit(v:Dynamic):RectInit {
		var d = dict(v);
		return {
			x: dictNum(d, "x", 0),
			y: dictNum(d, "y", 0),
			width: dictNum(d, "width", 0),
			height: dictNum(d, "height", 0)
		};
	}

	// SameValueZero equality for DOMMatrix2DInit alias check: NaN == NaN, -0 == +0
	static inline function sameValueZero(a:Float, b:Float):Bool
		return (a == b) || (Math.isNaN(a) && Math.isNaN(b));

	static function readPair(d:Dynamic, shortName:String, longName:String, def:Float):Float {
		if (d == null) return def;
		var v1 = getNamed(d, shortName);
		var v2 = getNamed(d, longName);
		var has1 = !absent(v1);
		var has2 = !absent(v2);
		var n1 = has1 ? num(v1) : def;
		var n2 = has2 ? num(v2) : def;
		if (has1 && has2 && !sameValueZero(n1, n2))
			return error("TypeError", 'DOMMatrixInit: conflicting values for "$shortName" and "$longName".');
		return has1 ? n1 : (has2 ? n2 : def);
	}

	// Geometry Interfaces §5.1: validate and fixup (2D) — also used by Canvas2D setTransform/addPath
	public static function validateAndFixup2D(v:Dynamic):DOMMatrix {
		var d = dict(v);
		var m11 = readPair(d, "a", "m11", 1);
		var m12 = readPair(d, "b", "m12", 0);
		var m21 = readPair(d, "c", "m21", 0);
		var m22 = readPair(d, "d", "m22", 1);
		var m41 = readPair(d, "e", "m41", 0);
		var m42 = readPair(d, "f", "m42", 0);
		return new DOMMatrix([m11, m12, m21, m22, m41, m42]);
	}

	// Geometry Interfaces §5.1: validate and fixup (full 2D+3D DOMMatrixInit)
	public static function validateAndFixup(v:Dynamic):DOMMatrix {
		var d = dict(v);
		// WebIDL dictionary member evaluation order is lexicographical:
		// a, b, c, d, e, f, is2D, m11..m44 — read all members first in order
		var a = d == null ? undef() : getNamed(d, "a");
		var b = d == null ? undef() : getNamed(d, "b");
		var c = d == null ? undef() : getNamed(d, "c");
		var dd = d == null ? undef() : getNamed(d, "d");
		var e = d == null ? undef() : getNamed(d, "e");
		var f = d == null ? undef() : getNamed(d, "f");
		var is2DRaw = d == null ? undef() : getNamed(d, "is2D");
		var m11Raw = d == null ? undef() : getNamed(d, "m11");
		var m12Raw = d == null ? undef() : getNamed(d, "m12");
		var m13Raw = d == null ? undef() : getNamed(d, "m13");
		var m14Raw = d == null ? undef() : getNamed(d, "m14");
		var m21Raw = d == null ? undef() : getNamed(d, "m21");
		var m22Raw = d == null ? undef() : getNamed(d, "m22");
		var m23Raw = d == null ? undef() : getNamed(d, "m23");
		var m24Raw = d == null ? undef() : getNamed(d, "m24");
		var m31Raw = d == null ? undef() : getNamed(d, "m31");
		var m32Raw = d == null ? undef() : getNamed(d, "m32");
		var m33Raw = d == null ? undef() : getNamed(d, "m33");
		var m34Raw = d == null ? undef() : getNamed(d, "m34");
		var m41Raw = d == null ? undef() : getNamed(d, "m41");
		var m42Raw = d == null ? undef() : getNamed(d, "m42");
		var m43Raw = d == null ? undef() : getNamed(d, "m43");
		var m44Raw = d == null ? undef() : getNamed(d, "m44");

		var hasA = !absent(a), na = hasA ? num(a) : 1.0;
		var hasB = !absent(b), nb = hasB ? num(b) : 0.0;
		var hasC = !absent(c), nc = hasC ? num(c) : 0.0;
		var hasD = !absent(dd), nd = hasD ? num(dd) : 1.0;
		var hasE = !absent(e), ne = hasE ? num(e) : 0.0;
		var hasF = !absent(f), nf = hasF ? num(f) : 0.0;
		var hasIs2D = !absent(is2DRaw), is2DVal = hasIs2D ? bool(is2DRaw) : true;
		var hasM11 = !absent(m11Raw), nm11 = hasM11 ? num(m11Raw) : 1.0;
		var hasM12 = !absent(m12Raw), nm12 = hasM12 ? num(m12Raw) : 0.0;
		var m13 = absent(m13Raw) ? 0.0 : num(m13Raw);
		var m14 = absent(m14Raw) ? 0.0 : num(m14Raw);
		var hasM21 = !absent(m21Raw), nm21 = hasM21 ? num(m21Raw) : 0.0;
		var hasM22 = !absent(m22Raw), nm22 = hasM22 ? num(m22Raw) : 1.0;
		var m23 = absent(m23Raw) ? 0.0 : num(m23Raw);
		var m24 = absent(m24Raw) ? 0.0 : num(m24Raw);
		var m31 = absent(m31Raw) ? 0.0 : num(m31Raw);
		var m32 = absent(m32Raw) ? 0.0 : num(m32Raw);
		var m33 = absent(m33Raw) ? 1.0 : num(m33Raw);
		var m34 = absent(m34Raw) ? 0.0 : num(m34Raw);
		var hasM41 = !absent(m41Raw), nm41 = hasM41 ? num(m41Raw) : 0.0;
		var hasM42 = !absent(m42Raw), nm42 = hasM42 ? num(m42Raw) : 0.0;
		var m43 = absent(m43Raw) ? 0.0 : num(m43Raw);
		var m44 = absent(m44Raw) ? 1.0 : num(m44Raw);

		if (hasA && hasM11 && !sameValueZero(na, nm11)) return error("TypeError", "DOMMatrixInit: 'a' and 'm11' must match.");
		if (hasB && hasM12 && !sameValueZero(nb, nm12)) return error("TypeError", "DOMMatrixInit: 'b' and 'm12' must match.");
		if (hasC && hasM21 && !sameValueZero(nc, nm21)) return error("TypeError", "DOMMatrixInit: 'c' and 'm21' must match.");
		if (hasD && hasM22 && !sameValueZero(nd, nm22)) return error("TypeError", "DOMMatrixInit: 'd' and 'm22' must match.");
		if (hasE && hasM41 && !sameValueZero(ne, nm41)) return error("TypeError", "DOMMatrixInit: 'e' and 'm41' must match.");
		if (hasF && hasM42 && !sameValueZero(nf, nm42)) return error("TypeError", "DOMMatrixInit: 'f' and 'm42' must match.");

		var m11 = hasM11 ? nm11 : na;
		var m12 = hasM12 ? nm12 : nb;
		var m21 = hasM21 ? nm21 : nc;
		var m22 = hasM22 ? nm22 : nd;
		var m41 = hasM41 ? nm41 : ne;
		var m42 = hasM42 ? nm42 : nf;

		var non2D = m13 != 0 || m14 != 0 || m23 != 0 || m24 != 0 || m31 != 0 || m32 != 0 || m33 != 1 || m34 != 0 || m43 != 0 || m44 != 1;
		if (hasIs2D && is2DVal && non2D)
			return error("TypeError", "DOMMatrixInit: is2D cannot be true when 3D components are set.");

		var res = new DOMMatrix([m11, m12, m13, m14, m21, m22, m23, m24, m31, m32, m33, m34, m41, m42, m43, m44]);
		res._is2D = hasIs2D ? is2DVal : !non2D;
		return res;
	}

	static function fromTypedArray(v:Dynamic, expectedKind:Int, typeName:String):DOMMatrix {
		if (!Std.isOfType(v, JsTypedArray) || (cast v : JsTypedArray).kind != expectedKind)
			return error("TypeError", 'The provided value is not of type \'$typeName\'.');
		var ta:JsTypedArray = cast v;
		var len = ta.length();
		if (len != 6 && len != 16)
			return error("TypeError", 'Failed to create DOMMatrix from $typeName: expected 6 or 16 elements, got $len.');
		var nums = [for (i in 0...len) TypedArrays.read(ta, i)];
		return new DOMMatrix(nums);
	}

	static function parseMatrixInit(init:Dynamic):DOMMatrix {
		if (absent(init)) return new DOMMatrix();
		if (Std.isOfType(init, String)) return parseTransformList((init : String));
		if (isObject(init)) {
			var iterMethod = get(init, Symbols.iterator);
			if (iterMethod != null && !absent(iterMethod)) {
				var vals = [for (x in sequence(init)) num(x)];
				if (vals.length == 6 || vals.length == 16) return new DOMMatrix(vals);
				return error("TypeError", 'Failed to construct \'DOMMatrix\': sequence must have 6 or 16 elements, got ${vals.length}.');
			}
		}
		return parseTransformList(str(init));
	}

	static function applyRotate(m:DOMMatrix, a:Array<Dynamic>) {
		var rx = optNum(a, 0, 0);
		var hasY = !absent(arg(a, 1));
		var hasZ = !absent(arg(a, 2));
		if (!hasY && !hasZ) m.rotateSelf(rx)
		else m.rotateSelf(rx, hasY ? num(a[1]) : 0.0, hasZ ? num(a[2]) : 0.0);
	}

	static function matrixToString(m:DOMMatrix):String {
		if (m._is2D) {
			if (!Math.isFinite(m.m11) || !Math.isFinite(m.m12) || !Math.isFinite(m.m21) || !Math.isFinite(m.m22) || !Math.isFinite(m.m41) || !Math.isFinite(m.m42))
				throw new DOMException("DOMMatrix contains non-finite values and cannot be serialized.", "InvalidStateError");
			return 'matrix(${fmtNum(m.m11)}, ${fmtNum(m.m12)}, ${fmtNum(m.m21)}, ${fmtNum(m.m22)}, ${fmtNum(m.m41)}, ${fmtNum(m.m42)})';
		}
		var vals = m.toFloat64Array();
		for (v in vals)
			if (!Math.isFinite(v))
				throw new DOMException("DOMMatrix contains non-finite values and cannot be serialized.", "InvalidStateError");
		return 'matrix3d(${[for (v in vals) fmtNum(v)].join(", ")})';
	}

	static inline function fmtNum(v:Float):String
		return str(v == 0 ? 0.0 : v);

	static inline function ieeeMin(a:Float, b:Float):Float
		return Math.isNaN(a) || Math.isNaN(b) ? Math.NaN : (a < b ? a : b);

	static inline function ieeeMax(a:Float, b:Float):Float
		return Math.isNaN(a) || Math.isNaN(b) ? Math.NaN : (a > b ? a : b);

	// ---- Lightweight CSS transform-list parser (Geometry §5.1 "parse a string into an abstract matrix")
	// Zero dependency on helder.core.css so closed-world tree-shaking stays intact.

	static function syntaxErr(msg:String):Dynamic
		throw new DOMException(msg, "SyntaxError");

	public static function parseTransformList(raw:String):DOMMatrix {
		// Geometry §5.1: literal empty string "" produces 2D identity; whitespace-only or comment-only strings are SyntaxError
		if (raw == "") return new DOMMatrix();
		// Strip CSS comments (/* ... */) — unclosed comment consumes to EOF per CSS Syntax 3
		var s = stripComments(raw);
		var pos = skipWs(s, 0);
		if (pos >= s.length) return syntaxErr("Invalid transform string: empty after stripping whitespace/comments.");

		// Check single keyword "none"
		var startIdent = pos;
		while (pos < s.length && isIdentChar(s.fastCodeAt(pos))) pos++;
		var word = s.substr(startIdent, pos - startIdent).toLowerCase();
		if (word == "none") {
			pos = skipWs(s, pos);
			if (pos >= s.length) return new DOMMatrix();
			return syntaxErr("Invalid transform string: unexpected tokens after 'none'.");
		}

		// Reset and parse sequence of <transform-function>+
		pos = skipWs(s, 0);
		var result = new DOMMatrix();
		var count = 0;
		while (pos < s.length) {
			var fnStart = pos;
			while (pos < s.length && isIdentChar(s.fastCodeAt(pos))) pos++;
			if (pos == fnStart || pos >= s.length || s.fastCodeAt(pos) != "(".code)
				return syntaxErr("Invalid transform string: expected transform function.");
			var fn = s.substr(fnStart, pos - fnStart).toLowerCase();
			pos++; // skip '('
			// Find matching ')'
			var argStart = pos;
			var depth = 1;
			while (pos < s.length && depth > 0) {
				var c = s.fastCodeAt(pos);
				if (c == "(".code) depth++;
				else if (c == ")".code) depth--;
				if (depth > 0) pos++;
			}
			if (depth != 0) return syntaxErr("Invalid transform string: unclosed parenthesis.");
			var argStr = s.substr(argStart, pos - argStart);
			pos++; // skip ')'
			applyTransformFn(result, fn, argStr);
			count++;
			pos = skipWs(s, pos);
		}
		if (count == 0) return syntaxErr("Invalid transform string.");
		return result;
	}

	static function applyTransformFn(m:DOMMatrix, fn:String, argStr:String) {
		var parts = splitArgs(argStr);
		switch fn {
			case "matrix":
				if (parts.length != 6) syntaxErr("matrix() requires 6 arguments");
				var ns = [for (p in parts) parseNumber(p)];
				m.multiplySelf(new DOMMatrix(ns));
			case "matrix3d":
				if (parts.length != 16) syntaxErr("matrix3d() requires 16 arguments");
				var ns = [for (p in parts) parseNumber(p)];
				m.multiplySelf(new DOMMatrix(ns));
			case "translate":
				if (parts.length < 1 || parts.length > 2) syntaxErr("translate() requires 1 or 2 arguments");
				var tx = parseLength(parts[0]);
				var ty = parts.length == 2 ? parseLength(parts[1]) : 0.0;
				m.translateSelf(tx, ty, 0);
			case "translatex":
				if (parts.length != 1) syntaxErr("translateX() requires 1 argument");
				m.translateSelf(parseLength(parts[0]), 0, 0);
			case "translatey":
				if (parts.length != 1) syntaxErr("translateY() requires 1 argument");
				m.translateSelf(0, parseLength(parts[0]), 0);
			case "translatez":
				if (parts.length != 1) syntaxErr("translateZ() requires 1 argument");
				var tz = parseLength(parts[0]);
				m._is2D = false;
				m.translateSelf(0, 0, tz);
			case "translate3d":
				if (parts.length != 3) syntaxErr("translate3d() requires 3 arguments");
				var tx = parseLength(parts[0]);
				var ty = parseLength(parts[1]);
				var tz = parseLength(parts[2]);
				m._is2D = false;
				m.translateSelf(tx, ty, tz);
			case "scale":
				if (parts.length < 1 || parts.length > 2) syntaxErr("scale() requires 1 or 2 arguments");
				var sx = parseNumberOrPercent(parts[0]);
				var sy = parts.length == 2 ? parseNumberOrPercent(parts[1]) : sx;
				m.scaleSelf(sx, sy, 1, 0, 0, 0);
			case "scalex":
				if (parts.length != 1) syntaxErr("scaleX() requires 1 argument");
				m.scaleSelf(parseNumberOrPercent(parts[0]), 1, 1, 0, 0, 0);
			case "scaley":
				if (parts.length != 1) syntaxErr("scaleY() requires 1 argument");
				m.scaleSelf(1, parseNumberOrPercent(parts[0]), 1, 0, 0, 0);
			case "scalez":
				if (parts.length != 1) syntaxErr("scaleZ() requires 1 argument");
				var sz = parseNumberOrPercent(parts[0]);
				m._is2D = false;
				m.scaleSelf(1, 1, sz, 0, 0, 0);
			case "scale3d":
				if (parts.length != 3) syntaxErr("scale3d() requires 3 arguments");
				var sx = parseNumberOrPercent(parts[0]);
				var sy = parseNumberOrPercent(parts[1]);
				var sz = parseNumberOrPercent(parts[2]);
				m._is2D = false;
				m.scaleSelf(sx, sy, sz, 0, 0, 0);
			case "rotate":
				if (parts.length != 1) syntaxErr("rotate() requires 1 argument");
				m.rotateSelf(parseAngleDeg(parts[0]));
			case "rotatex":
				if (parts.length != 1) syntaxErr("rotateX() requires 1 argument");
				m._is2D = false;
				m.rotateAxisAngleSelf(1, 0, 0, parseAngleDeg(parts[0]));
			case "rotatey":
				if (parts.length != 1) syntaxErr("rotateY() requires 1 argument");
				m._is2D = false;
				m.rotateAxisAngleSelf(0, 1, 0, parseAngleDeg(parts[0]));
			case "rotatez":
				if (parts.length != 1) syntaxErr("rotateZ() requires 1 argument");
				m._is2D = false;
				m.rotateAxisAngleSelf(0, 0, 1, parseAngleDeg(parts[0]));
			case "rotate3d":
				if (parts.length != 4) syntaxErr("rotate3d() requires 4 arguments");
				var x = parseNumber(parts[0]);
				var y = parseNumber(parts[1]);
				var z = parseNumber(parts[2]);
				var deg = parseAngleDeg(parts[3]);
				m._is2D = false;
				m.rotateAxisAngleSelf(x, y, z, deg);
			case "skew":
				if (parts.length < 1 || parts.length > 2) syntaxErr("skew() requires 1 or 2 arguments");
				var ax = parseAngleDeg(parts[0]);
				var ay = parts.length == 2 ? parseAngleDeg(parts[1]) : 0.0;
				var tx = Math.tan(ax * Math.PI / 180);
				var ty = Math.tan(ay * Math.PI / 180);
				m.multiplySelf(new DOMMatrix([1, ty, tx, 1, 0, 0]));
			case "skewx":
				if (parts.length != 1) syntaxErr("skewX() requires 1 argument");
				m.skewXSelf(parseAngleDeg(parts[0]));
			case "skewy":
				if (parts.length != 1) syntaxErr("skewY() requires 1 argument");
				m.skewYSelf(parseAngleDeg(parts[0]));
			case "perspective":
				if (parts.length != 1) syntaxErr("perspective() requires 1 argument");
				var p = parts[0].trim();
				if (p.toLowerCase() == "none") {
					m._is2D = false;
				} else {
					var d = parseLength(p);
					if (d < 0) syntaxErr("perspective() length must be non-negative");
					m._is2D = false;
					if (d > 0) {
						var pm = new DOMMatrix([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, -1.0 / d, 0, 0, 0, 1]);
						m.multiplySelf(pm);
					}
				}
			case _:
				syntaxErr('Unknown transform function "$fn".');
		}
	}

	static function splitArgs(s:String):Array<String> {
		var trimmed = trimCss(s);
		if (trimmed == "") return [];
		var out = [];
		var start = 0;
		var depth = 0;
		for (i in 0...s.length) {
			var c = s.fastCodeAt(i);
			if (c == "(".code) depth++;
			else if (c == ")".code) depth--;
			else if (c == ",".code && depth == 0) {
				var part = trimCss(s.substr(start, i - start));
				if (part == "") syntaxErr("Empty transform argument");
				out.push(part);
				start = i + 1;
			}
		}
		var last = trimCss(s.substr(start));
		if (last == "") syntaxErr("Trailing comma in transform argument list");
		out.push(last);
		return out;
	}

	// Evaluate calc(...) for expected dimension kind: 0 = number, 1 = length(px), 2 = angle(deg), 3 = number-or-percent
	static function evalCalc(s:String, kind:Int):Float {
		var lower = s.toLowerCase();
		if (!lower.startsWith("calc(") || !s.endsWith(")")) syntaxErr('Invalid expression "$s"');
		var inner = s.substr(5, s.length - 6);
		var pos = 0;
		var n = inner.length;
		inline function ws() while (pos < n && isCssWs(inner.fastCodeAt(pos))) pos++;
		var parseExpr:Void->Dimension = null;
		function parseFactor():Dimension {
			ws();
			if (pos >= n) syntaxErr("Unexpected end of calc()");
			if (inner.fastCodeAt(pos) == "(".code) {
				pos++;
				var r = parseExpr();
				ws();
				if (pos >= n || inner.fastCodeAt(pos) != ")".code) syntaxErr("Unclosed '(' in calc()");
				pos++;
				return r;
			}
			var start = pos;
			if (inner.fastCodeAt(pos) == "+".code || inner.fastCodeAt(pos) == "-".code) pos++;
			while (pos < n && (isDigit(inner.fastCodeAt(pos)) || inner.fastCodeAt(pos) == ".".code)) pos++;
			if (pos < n && (inner.fastCodeAt(pos) == "e".code || inner.fastCodeAt(pos) == "E".code)) {
				var ep = pos + 1;
				if (ep < n && (inner.fastCodeAt(ep) == "+".code || inner.fastCodeAt(ep) == "-".code)) ep++;
				var ed = 0;
				while (ep < n && isDigit(inner.fastCodeAt(ep))) { ep++; ed++; }
				if (ed > 0) pos = ep;
			}
			while (pos < n && (isIdentChar(inner.fastCodeAt(pos)) || inner.fastCodeAt(pos) == "%".code)) pos++;
			var tok = inner.substr(start, pos - start);
			var nt = parseNumToken(tok);
			if (nt.unit == "") return {v: nt.val, dim: 0};
			if (nt.unit == "%") {
				if (kind == 3) return {v: nt.val / 100.0, dim: 0};
				syntaxErr("Percentages not allowed in DOMMatrix length calc()");
			}
			var len = unitToPx(nt.val, nt.unit);
			if (len != null) return {v: len, dim: 1};
			var ang = unitToDeg(nt.val, nt.unit);
			if (ang != null) return {v: ang, dim: 2};
			return syntaxErr('Unsupported unit "${nt.unit}" in calc()');
		}
		function parseTerm():Dimension {
			var left = parseFactor();
			while (true) {
				var saved = pos;
				ws();
				if (pos >= n) { pos = saved; break; }
				var c = inner.fastCodeAt(pos);
				if (c == "*".code || c == "/".code) {
					pos++;
					var right = parseFactor();
					if (c == "*".code) {
						if (left.dim != 0 && right.dim != 0) syntaxErr("Cannot multiply two dimensions in calc()");
						left = {v: left.v * right.v, dim: left.dim != 0 ? left.dim : right.dim};
					} else {
						if (right.dim != 0) syntaxErr("Cannot divide by dimension in calc()");
						left = {v: left.v / right.v, dim: left.dim};
					}
				} else {
					pos = saved;
					break;
				}
			}
			return left;
		}
		parseExpr = () -> {
			var left = parseTerm();
			while (true) {
				var before = pos;
				ws();
				if (pos >= n) break;
				var c = inner.fastCodeAt(pos);
				// CSS calc requires whitespace around '+' and '-'
				if ((c == "+".code || c == "-".code) && pos > before && pos + 1 < n && isCssWs(inner.fastCodeAt(pos + 1))) {
					pos++;
					var right = parseTerm();
					if (left.dim != right.dim) syntaxErr("Incompatible units in calc()");
					left = {v: c == "+".code ? left.v + right.v : left.v - right.v, dim: left.dim};
				} else break;
			}
			return left;
		};
		var res = parseExpr();
		ws();
		if (pos < n) syntaxErr("Trailing tokens in calc()");
		if (kind == 0 && res.dim != 0) syntaxErr("Expected unitless number from calc()");
		if (kind == 1 && res.dim != 1) syntaxErr("Expected length from calc()");
		if (kind == 2 && res.dim != 2) syntaxErr("Expected angle from calc()");
		if (kind == 3 && res.dim != 0) syntaxErr("Expected number from calc()");
		return res.v;
	}

	static function unitToPx(val:Float, unit:String):Null<Float>
		return switch unit {
			case "px": val;
			case "in": val * 96.0;
			case "cm": val * 96.0 / 2.54;
			case "mm": val * 96.0 / 25.4;
			case "q":  val * 96.0 / 101.6;
			case "pt": val * 96.0 / 72.0;
			case "pc": val * 16.0;
			case _: null;
		}

	static function unitToDeg(val:Float, unit:String):Null<Float>
		return switch unit {
			case "deg":  val;
			case "rad":  val * 180.0 / Math.PI;
			case "grad": val * 0.9;
			case "turn": val * 360.0;
			case _: null;
		}

	static function parseNumToken(s:String):NumToken {
		var i = 0, n = s.length;
		if (n == 0) syntaxErr("Empty numeric value");
		if (s.fastCodeAt(i) == "+".code || s.fastCodeAt(i) == "-".code) i++;
		var digits = 0;
		while (i < n && isDigit(s.fastCodeAt(i))) { i++; digits++; }
		if (i < n && s.fastCodeAt(i) == ".".code) {
			if (i + 1 < n && isDigit(s.fastCodeAt(i + 1))) {
				i++;
				while (i < n && isDigit(s.fastCodeAt(i))) { i++; digits++; }
			}
		}
		if (digits == 0) syntaxErr('Invalid number "$s"');
		if (i < n && (s.fastCodeAt(i) == "e".code || s.fastCodeAt(i) == "E".code)) {
			var ePos = i + 1;
			if (ePos < n && (s.fastCodeAt(ePos) == "+".code || s.fastCodeAt(ePos) == "-".code)) ePos++;
			var eDigits = 0;
			while (ePos < n && isDigit(s.fastCodeAt(ePos))) { ePos++; eDigits++; }
			if (eDigits > 0) i = ePos;
		}
		var numStr = s.substr(0, i);
		var unit = s.substr(i);
		var val = Std.parseFloat(numStr);
		if (Math.isNaN(val)) syntaxErr('Invalid number "$s"');
		return {val: val, unit: unit.toLowerCase()};
	}

	static function parseNumber(s:String):Float {
		if (s.toLowerCase().startsWith("calc(")) return evalCalc(s, 0);
		var t = parseNumToken(s);
		if (t.unit != "") syntaxErr('Expected unitless number, got "$s"');
		return t.val;
	}

	static function parseNumberOrPercent(s:String):Float {
		if (s.toLowerCase().startsWith("calc(")) return evalCalc(s, 3);
		var t = parseNumToken(s);
		if (t.unit == "") return t.val;
		if (t.unit == "%") return t.val / 100.0;
		return syntaxErr('Expected number or percentage, got "$s"');
	}

	static function parseLength(s:String):Float {
		if (s.toLowerCase().startsWith("calc(")) return evalCalc(s, 1);
		var t = parseNumToken(s);
		if (t.unit == "") {
			if (t.val == 0) return 0.0;
			return syntaxErr('Unitless non-zero length "$s" is invalid');
		}
		var px = unitToPx(t.val, t.unit);
		if (px != null) return px;
		return syntaxErr('Unsupported or relative length unit "${t.unit}" in DOMMatrix');
	}

	static function parseAngleDeg(s:String):Float {
		if (s.toLowerCase().startsWith("calc(")) return evalCalc(s, 2);
		var t = parseNumToken(s);
		if (t.unit == "") {
			if (t.val == 0) return 0.0;
			return syntaxErr('Unitless non-zero angle "$s" is invalid');
		}
		var deg = unitToDeg(t.val, t.unit);
		if (deg != null) return deg;
		return syntaxErr('Invalid angle unit "${t.unit}"');
	}

	static function stripComments(s:String):String {
		if (s.indexOf("/*") < 0) return s;
		var b = new StringBuf();
		var i = 0, n = s.length;
		while (i < n) {
			if (i + 1 < n && s.fastCodeAt(i) == "/".code && s.fastCodeAt(i + 1) == "*".code) {
				i += 2;
				while (i + 1 < n && !(s.fastCodeAt(i) == "*".code && s.fastCodeAt(i + 1) == "/".code)) i++;
				if (i + 1 < n) i += 2 else i = n;
			} else {
				b.addChar(s.fastCodeAt(i++));
			}
		}
		return b.toString();
	}

	static inline function isCssWs(c:Int):Bool
		return c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D || c == 0x0C;

	static inline function isDigit(c:Int):Bool
		return c >= "0".code && c <= "9".code;

	static inline function isIdentChar(c:Int):Bool
		return (c >= "a".code && c <= "z".code) || (c >= "A".code && c <= "Z".code) || (c >= "0".code && c <= "9".code) || c == "-".code || c == "_".code;

	static function skipWs(s:String, i:Int):Int {
		while (i < s.length && isCssWs(s.fastCodeAt(i))) i++;
		return i;
	}

	static function trimCss(s:String):String {
		var a = 0, b = s.length;
		while (a < b && isCssWs(s.fastCodeAt(a))) a++;
		while (b > a && isCssWs(s.fastCodeAt(b - 1))) b--;
		return s.substr(a, b - a);
	}
}

@:structInit
private class Dimension {
	public var v:Float;
	public var dim:Int;
}

@:structInit
private class NumToken {
	public var val:Float;
	public var unit:String;
}

@:structInit private class RectInit {
	public var x:Float;
	public var y:Float;
	public var width:Float;
	public var height:Float;
}
