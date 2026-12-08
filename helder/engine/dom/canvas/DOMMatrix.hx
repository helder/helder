package helder.engine.dom.canvas;

// The browser's DOMMatrix (Geometry Interfaces Level 1 §5): full 2D + 3D 4×4
// column-major matrix (m11..m44, with 2D aliases a..f and is2D flag). What
// Canvas2D getTransform/setTransform/Path2D/CanvasPattern and Geometry APIs share.
// The *Self methods mutate in place and return this; the others return a new DOMMatrix.
@:typescript
class DOMMatrix {
	// (its script object, once made: a script sees one object for it)
	@:noCompletion public var script:Dynamic = null;
	@:noCompletion public var _is2D:Bool = true;
	@:noCompletion public var _readonly:Bool = false;

	public var m11:Float;
	public var m12:Float;
	public var m13:Float;
	public var m14:Float;
	public var m21:Float;
	public var m22:Float;
	public var m23:Float;
	public var m24:Float;
	public var m31:Float;
	public var m32:Float;
	public var m33:Float;
	public var m34:Float;
	public var m41:Float;
	public var m42:Float;
	public var m43:Float;
	public var m44:Float;

	public var a(get, set):Float;
	public var b(get, set):Float;
	public var c(get, set):Float;
	public var d(get, set):Float;
	public var e(get, set):Float;
	public var f(get, set):Float;
	public var is2D(get, never):Bool;
	public var isIdentity(get, never):Bool;

	// (none: 2D identity; 6 numbers: 2D a..f; 16 numbers: 3D m11..m44)
	public function new(?init:Array<Float>) {
		if (init != null && init.length == 16) {
			m11 = init[0];  m12 = init[1];  m13 = init[2];  m14 = init[3];
			m21 = init[4];  m22 = init[5];  m23 = init[6];  m24 = init[7];
			m31 = init[8];  m32 = init[9];  m33 = init[10]; m34 = init[11];
			m41 = init[12]; m42 = init[13]; m43 = init[14]; m44 = init[15];
			_is2D = false;
		} else if (init != null && init.length >= 6) {
			m11 = init[0]; m12 = init[1]; m13 = 0; m14 = 0;
			m21 = init[2]; m22 = init[3]; m23 = 0; m24 = 0;
			m31 = 0;       m32 = 0;       m33 = 1; m34 = 0;
			m41 = init[4]; m42 = init[5]; m43 = 0; m44 = 1;
			_is2D = true;
		} else {
			m11 = 1; m12 = 0; m13 = 0; m14 = 0;
			m21 = 0; m22 = 1; m23 = 0; m24 = 0;
			m31 = 0; m32 = 0; m33 = 1; m34 = 0;
			m41 = 0; m42 = 0; m43 = 0; m44 = 1;
			_is2D = true;
		}
	}

	@:noCompletion public static function of(m:helder.engine.canvas.Matrix):DOMMatrix
		return new DOMMatrix([m.a, m.b, m.c, m.d, m.e, m.f]);

	@:noCompletion public function into(m:helder.engine.canvas.Matrix):helder.engine.canvas.Matrix
		return m.set(m11, m12, m21, m22, m41, m42);

	inline function get_a() return m11;
	inline function set_a(v) return m11 = v;
	inline function get_b() return m12;
	inline function set_b(v) return m12 = v;
	inline function get_c() return m21;
	inline function set_c(v) return m21 = v;
	inline function get_d() return m22;
	inline function set_d(v) return m22 = v;
	inline function get_e() return m41;
	inline function set_e(v) return m41 = v;
	inline function get_f() return m42;
	inline function set_f(v) return m42 = v;

	inline function get_is2D() return _is2D;

	function get_isIdentity():Bool {
		if (_is2D) return m11 == 1 && m12 == 0 && m21 == 0 && m22 == 1 && m41 == 0 && m42 == 0;
		return m11 == 1 && m12 == 0 && m13 == 0 && m14 == 0
			&& m21 == 0 && m22 == 1 && m23 == 0 && m24 == 0
			&& m31 == 0 && m32 == 0 && m33 == 1 && m34 == 0
			&& m41 == 0 && m42 == 0 && m43 == 0 && m44 == 1;
	}

	@:noCompletion public function copy():DOMMatrix {
		var r = new DOMMatrix();
		r.copyFrom(this);
		return r;
	}

	@:noCompletion public function copyFrom(o:DOMMatrix) {
		m11 = o.m11; m12 = o.m12; m13 = o.m13; m14 = o.m14;
		m21 = o.m21; m22 = o.m22; m23 = o.m23; m24 = o.m24;
		m31 = o.m31; m32 = o.m32; m33 = o.m33; m34 = o.m34;
		m41 = o.m41; m42 = o.m42; m43 = o.m43; m44 = o.m44;
		_is2D = o._is2D;
	}

	public function multiplySelf(o:DOMMatrix):DOMMatrix {
		if (_is2D && o._is2D) {
			var na = m11 * o.m11 + m21 * o.m12;
			var nb = m12 * o.m11 + m22 * o.m12;
			var nc = m11 * o.m21 + m21 * o.m22;
			var nd = m12 * o.m21 + m22 * o.m22;
			var ne = m11 * o.m41 + m21 * o.m42 + m41;
			var nf = m12 * o.m41 + m22 * o.m42 + m42;
			m11 = na; m12 = nb; m21 = nc; m22 = nd; m41 = ne; m42 = nf;
			return this;
		}
		var n11 = m11 * o.m11 + m21 * o.m12 + m31 * o.m13 + m41 * o.m14;
		var n12 = m12 * o.m11 + m22 * o.m12 + m32 * o.m13 + m42 * o.m14;
		var n13 = m13 * o.m11 + m23 * o.m12 + m33 * o.m13 + m43 * o.m14;
		var n14 = m14 * o.m11 + m24 * o.m12 + m34 * o.m13 + m44 * o.m14;

		var n21 = m11 * o.m21 + m21 * o.m22 + m31 * o.m23 + m41 * o.m24;
		var n22 = m12 * o.m21 + m22 * o.m22 + m32 * o.m23 + m42 * o.m24;
		var n23 = m13 * o.m21 + m23 * o.m22 + m33 * o.m23 + m43 * o.m24;
		var n24 = m14 * o.m21 + m24 * o.m22 + m34 * o.m23 + m44 * o.m24;

		var n31 = m11 * o.m31 + m21 * o.m32 + m31 * o.m33 + m41 * o.m34;
		var n32 = m12 * o.m31 + m22 * o.m32 + m32 * o.m33 + m42 * o.m34;
		var n33 = m13 * o.m31 + m23 * o.m32 + m33 * o.m33 + m43 * o.m34;
		var n34 = m14 * o.m31 + m24 * o.m32 + m34 * o.m33 + m44 * o.m34;

		var n41 = m11 * o.m41 + m21 * o.m42 + m31 * o.m43 + m41 * o.m44;
		var n42 = m12 * o.m41 + m22 * o.m42 + m32 * o.m43 + m42 * o.m44;
		var n43 = m13 * o.m41 + m23 * o.m42 + m33 * o.m43 + m43 * o.m44;
		var n44 = m14 * o.m41 + m24 * o.m42 + m34 * o.m43 + m44 * o.m44;

		m11 = n11; m12 = n12; m13 = n13; m14 = n14;
		m21 = n21; m22 = n22; m23 = n23; m24 = n24;
		m31 = n31; m32 = n32; m33 = n33; m34 = n34;
		m41 = n41; m42 = n42; m43 = n43; m44 = n44;
		_is2D = false;
		return this;
	}

	public function preMultiplySelf(o:DOMMatrix):DOMMatrix {
		var m = o.copy().multiplySelf(this);
		copyFrom(m);
		return this;
	}

	public function translateSelf(tx = 0.0, ty = 0.0, tz = 0.0):DOMMatrix {
		if (tz == 0 && !Math.isNaN(tz)) {
			if (tx == 0 && ty == 0) return this;
			if (_is2D) {
				m41 += m11 * tx + m21 * ty;
				m42 += m12 * tx + m22 * ty;
				return this;
			}
			m41 += m11 * tx + m21 * ty;
			m42 += m12 * tx + m22 * ty;
			m43 += m13 * tx + m23 * ty;
			m44 += m14 * tx + m24 * ty;
			return this;
		}
		var t = new DOMMatrix([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, tx, ty, tz, 1]);
		return multiplySelf(t);
	}

	public function scaleSelf(sx = 1.0, ?sy:Float, sz = 1.0, ox = 0.0, oy = 0.0, oz = 0.0):DOMMatrix {
		var scaleY = sy ?? sx;
		translateSelf(ox, oy, oz);
		if (sz == 1 && oz == 0 && !Math.isNaN(sz) && !Math.isNaN(oz)) {
			var s = new DOMMatrix([sx, 0, 0, scaleY, 0, 0]);
			multiplySelf(s);
		} else {
			var s = new DOMMatrix([sx, 0, 0, 0, 0, scaleY, 0, 0, 0, 0, sz, 0, 0, 0, 0, 1]);
			multiplySelf(s);
		}
		translateSelf(-ox, -oy, -oz);
		return this;
	}

	public function scale3dSelf(scale = 1.0, ox = 0.0, oy = 0.0, oz = 0.0):DOMMatrix {
		translateSelf(ox, oy, oz);
		if (scale == 1 && !Math.isNaN(scale)) {
			// keeps is2D unless oz != 0 already flipped it
		} else {
			var s = new DOMMatrix([scale, 0, 0, 0, 0, scale, 0, 0, 0, 0, scale, 0, 0, 0, 0, 1]);
			multiplySelf(s);
		}
		translateSelf(-ox, -oy, -oz);
		return this;
	}

	// (degrees, as the browser's: 1-arg rotates around Z; 2/3-arg rotates Z then Y then X)
	public function rotateSelf(rotX = 0.0, ?rotY:Float, ?rotZ:Float):DOMMatrix {
		var rx = rotX, ry:Float, rz:Float;
		if (rotY == null && rotZ == null) {
			rz = rx;
			rx = 0;
			ry = 0;
		} else {
			ry = rotY ?? 0;
			rz = rotZ ?? 0;
		}
		if (rx != 0 || ry != 0 || Math.isNaN(rx) || Math.isNaN(ry)) _is2D = false;
		if (rz != 0 || Math.isNaN(rz)) {
			var r = rz * Math.PI / 180;
			var cs = Math.cos(r), sn = Math.sin(r);
			multiplySelf(new DOMMatrix([cs, sn, -sn, cs, 0, 0]));
		}
		if (ry != 0 || Math.isNaN(ry)) {
			var r = ry * Math.PI / 180;
			var cs = Math.cos(r), sn = Math.sin(r);
			multiplySelf(new DOMMatrix([cs, 0, -sn, 0, 0, 1, 0, 0, sn, 0, cs, 0, 0, 0, 0, 1]));
		}
		if (rx != 0 || Math.isNaN(rx)) {
			var r = rx * Math.PI / 180;
			var cs = Math.cos(r), sn = Math.sin(r);
			multiplySelf(new DOMMatrix([1, 0, 0, 0, 0, cs, sn, 0, 0, -sn, cs, 0, 0, 0, 0, 1]));
		}
		return this;
	}

	public function rotateFromVectorSelf(x = 0.0, y = 0.0):DOMMatrix {
		if (x == 0 && y == 0) return this;
		var r = Math.atan2(y, x);
		var cs = Math.cos(r), sn = Math.sin(r);
		return multiplySelf(new DOMMatrix([cs, sn, -sn, cs, 0, 0]));
	}

	public function rotateAxisAngleSelf(x = 0.0, y = 0.0, z = 0.0, angle = 0.0):DOMMatrix {
		var len = Math.sqrt(x * x + y * y + z * z);
		if (len == 0) return this;
		var nx = x / len, ny = y / len, nz = z / len;
		var half = angle * Math.PI / 360;
		var sn = Math.sin(half), cs = Math.cos(half);
		var sc = sn * cs, sq = sn * sn;
		if (nx == 0 && ny == 0 && !Math.isNaN(nx) && !Math.isNaN(ny)) {
			// Pure Z-axis rotation preserves is2D
			var s = nz < 0 ? -2 * sc : 2 * sc;
			var c = 1 - 2 * sq;
			return multiplySelf(new DOMMatrix([c, s, -s, c, 0, 0]));
		}
		var rot = new DOMMatrix([
			1 - 2 * (ny * ny + nz * nz) * sq, 2 * (nx * ny * sq + nz * sc),     2 * (nx * nz * sq - ny * sc),     0,
			2 * (nx * ny * sq - nz * sc),     1 - 2 * (nx * nx + nz * nz) * sq, 2 * (ny * nz * sq + nx * sc),     0,
			2 * (nx * nz * sq + ny * sc),     2 * (ny * nz * sq - nx * sc),     1 - 2 * (nx * nx + ny * ny) * sq, 0,
			0,                                0,                                0,                                1
		]);
		return multiplySelf(rot);
	}

	public function skewXSelf(deg = 0.0):DOMMatrix {
		if (deg == 0) return this;
		return multiplySelf(new DOMMatrix([1, 0, Math.tan(deg * Math.PI / 180), 1, 0, 0]));
	}

	public function skewYSelf(deg = 0.0):DOMMatrix {
		if (deg == 0) return this;
		return multiplySelf(new DOMMatrix([1, Math.tan(deg * Math.PI / 180), 0, 1, 0, 0]));
	}

	public function invertSelf():DOMMatrix {
		if (_is2D) {
			var det = m11 * m22 - m12 * m21;
			if (det == 0 || !Math.isFinite(det)) {
				setAllNaN();
				return this;
			}
			var na = m22 / det;
			var nb = -m12 / det;
			var nc = -m21 / det;
			var nd = m11 / det;
			var ne = (m21 * m42 - m22 * m41) / det;
			var nf = (m12 * m41 - m11 * m42) / det;
			m11 = na; m12 = nb; m21 = nc; m22 = nd; m41 = ne; m42 = nf;
			return this;
		}
		var s0 = m11 * m22 - m12 * m21;
		var s1 = m11 * m23 - m13 * m21;
		var s2 = m11 * m24 - m14 * m21;
		var s3 = m12 * m23 - m13 * m22;
		var s4 = m12 * m24 - m14 * m22;
		var s5 = m13 * m24 - m14 * m23;

		var c5 = m33 * m44 - m34 * m43;
		var c4 = m32 * m44 - m34 * m42;
		var c3 = m32 * m43 - m33 * m42;
		var c2 = m31 * m44 - m34 * m41;
		var c1 = m31 * m43 - m33 * m41;
		var c0 = m31 * m42 - m32 * m41;

		var det = s0 * c5 - s1 * c4 + s2 * c3 + s3 * c2 - s4 * c1 + s5 * c0;
		if (det == 0 || !Math.isFinite(det)) {
			setAllNaN();
			return this;
		}
		var inv = 1.0 / det;
		var n11 = ( m22 * c5 - m23 * c4 + m24 * c3) * inv;
		var n12 = (-m12 * c5 + m13 * c4 - m14 * c3) * inv;
		var n13 = ( m42 * s5 - m43 * s4 + m44 * s3) * inv;
		var n14 = (-m32 * s5 + m33 * s4 - m34 * s3) * inv;

		var n21 = (-m21 * c5 + m23 * c2 - m24 * c1) * inv;
		var n22 = ( m11 * c5 - m13 * c2 + m14 * c1) * inv;
		var n23 = (-m41 * s5 + m43 * s2 - m44 * s1) * inv;
		var n24 = ( m31 * s5 - m33 * s2 + m34 * s1) * inv;

		var n31 = ( m21 * c4 - m22 * c2 + m24 * c0) * inv;
		var n32 = (-m11 * c4 + m12 * c2 - m14 * c0) * inv;
		var n33 = ( m41 * s4 - m42 * s2 + m44 * s0) * inv;
		var n34 = (-m31 * s4 + m32 * s2 - m34 * s0) * inv;

		var n41 = (-m21 * c3 + m22 * c1 - m23 * c0) * inv;
		var n42 = ( m11 * c3 - m12 * c1 + m13 * c0) * inv;
		var n43 = (-m41 * s3 + m42 * s1 - m43 * s0) * inv;
		var n44 = ( m31 * s3 - m32 * s1 + m33 * s0) * inv;

		m11 = n11; m12 = n12; m13 = n13; m14 = n14;
		m21 = n21; m22 = n22; m23 = n23; m24 = n24;
		m31 = n31; m32 = n32; m33 = n33; m34 = n34;
		m41 = n41; m42 = n42; m43 = n43; m44 = n44;
		return this;
	}

	function setAllNaN() {
		m11 = m12 = m13 = m14 = Math.NaN;
		m21 = m22 = m23 = m24 = Math.NaN;
		m31 = m32 = m33 = m34 = Math.NaN;
		m41 = m42 = m43 = m44 = Math.NaN;
		_is2D = false;
	}

	public function multiply(o:DOMMatrix):DOMMatrix
		return copy().multiplySelf(o);

	public function translate(tx = 0.0, ty = 0.0, tz = 0.0):DOMMatrix
		return copy().translateSelf(tx, ty, tz);

	public function scale(sx = 1.0, ?sy:Float, sz = 1.0, ox = 0.0, oy = 0.0, oz = 0.0):DOMMatrix
		return copy().scaleSelf(sx, sy, sz, ox, oy, oz);

	public function scaleNonUniform(sx = 1.0, sy = 1.0):DOMMatrix
		return copy().scaleSelf(sx, sy, 1, 0, 0, 0);

	public function scale3d(scale = 1.0, ox = 0.0, oy = 0.0, oz = 0.0):DOMMatrix
		return copy().scale3dSelf(scale, ox, oy, oz);

	public function rotate(rotX = 0.0, ?rotY:Float, ?rotZ:Float):DOMMatrix
		return copy().rotateSelf(rotX, rotY, rotZ);

	public function rotateFromVector(x = 0.0, y = 0.0):DOMMatrix
		return copy().rotateFromVectorSelf(x, y);

	public function rotateAxisAngle(x = 0.0, y = 0.0, z = 0.0, angle = 0.0):DOMMatrix
		return copy().rotateAxisAngleSelf(x, y, z, angle);

	public function skewX(deg = 0.0):DOMMatrix
		return copy().skewXSelf(deg);

	public function skewY(deg = 0.0):DOMMatrix
		return copy().skewYSelf(deg);

	public function flipX():DOMMatrix
		return copy().multiplySelf(new DOMMatrix([-1, 0, 0, 1, 0, 0]));

	public function flipY():DOMMatrix
		return copy().multiplySelf(new DOMMatrix([1, 0, 0, -1, 0, 0]));

	public function inverse():DOMMatrix
		return copy().invertSelf();

	// a point's x and y through it, as [x, y] (Canvas / Haxe API compatibility)
	public function transformPoint(x = 0.0, y = 0.0):Array<Float>
		return [m11 * x + m21 * y + m41, m12 * x + m22 * y + m42];

	@:noCompletion public function transformPoint4(x:Float, y:Float, z:Float, w:Float):Array<Float>
		return [
			m11 * x + m21 * y + m31 * z + m41 * w,
			m12 * x + m22 * y + m32 * z + m42 * w,
			m13 * x + m23 * y + m33 * z + m43 * w,
			m14 * x + m24 * y + m34 * z + m44 * w
		];

	public function toFloat64Array():Array<Float>
		return [m11, m12, m13, m14, m21, m22, m23, m24, m31, m32, m33, m34, m41, m42, m43, m44];

	public function toString():String
		return _is2D ? 'matrix($m11, $m12, $m21, $m22, $m41, $m42)'
			: 'matrix3d($m11, $m12, $m13, $m14, $m21, $m22, $m23, $m24, $m31, $m32, $m33, $m34, $m41, $m42, $m43, $m44)';
}
