package helder.js.dom;

import helder.core.Bitmap;
import helder.core.css.Css;
import helder.core.css.CssColorSpace;
import helder.core.css.CssColors;
import helder.core.url.Url;
import helder.engine.dom.Element;
import helder.engine.dom.HTMLCanvasElement;
import helder.engine.dom.canvas.Canvas;
import helder.engine.dom.canvas.CanvasGradient;
import helder.engine.dom.canvas.CanvasPattern;
import helder.engine.dom.canvas.CanvasRenderingContext2D;
import helder.engine.dom.canvas.Image;
import helder.engine.dom.canvas.ImageData;
import helder.engine.dom.canvas.Path2D;
import helder.engine.dom.canvas.TextMetrics;
import helder.engine.dom.DOMException as DomErr;
import helder.engine.ui.box.BoxImages;
import helder.engine.ui.svg.Svg;
import helder.js.Builtins;
import helder.js.Lib.*;
import helder.js.Promises;
import helder.js.Promises.JsPromise;
import helder.js.TypedArrays;
import helder.js.TypedArrays.JsTypedArray;
import helder.js.Values;
import helder.js.dom.Bind.*;
import helder.js.dom.Bind.JsDom;
import helder.web.file.Blob;

private class ImageBitmapData {
	public var bitmap:Null<Bitmap>;
	// (premultiplyAlpha: "none")
	public final straight:Null<haxe.io.Bytes>;

	public function new(bm:Bitmap, ?straight:haxe.io.Bytes) {
		this.bitmap = bm;
		this.straight = straight;
	}
}

class OffscreenPixelCanvas extends PixelCanvas {
	public var owner:Null<JsDom> = null;
	public var logicalWidth:Int;
	public var logicalHeight:Int;
	public var ctxWrapper:Null<JsDom> = null;

	public function new(w:Int, h:Int) {
		logicalWidth = w;
		logicalHeight = h;
		super(w, h);
	}

	override function make(w:Int, h:Int):helder.engine.canvas.Painter
		return Canvas.backend(w, h);

	public function setLogicalSize(w:Int, h:Int) {
		logicalWidth = w;
		logicalHeight = h;
		sized(w, h);
	}
}

class OffscreenCanvasTarget extends helder.engine.dom.EventTarget {
	public final canvas:OffscreenPixelCanvas;
	// (WebGL's)
	public var surface:Null<helder.engine.ui.box.TextureSurface> = null;

	public function new(w:Int, h:Int) {
		super();
		canvas = new OffscreenPixelCanvas(w, h);
	}

	public function sized(w:Int, h:Int) {
		canvas.setLogicalSize(w, h);
		if (surface != null) surface.sized(w, h);
	}

	public function snapshot():Bitmap {
		var b = surface == null ? canvas.core.snapshot() : surface.snapshot();
		if (b == null) return new Bitmap(canvas.logicalWidth, canvas.logicalHeight);
		return surface != null ? b : new Bitmap(b.width, b.height, b.pixels.sub(0, b.pixels.length));
	}
}

private class CtxStyleState extends JsObject {
	public var fill:Null<String> = null;
	public var stroke:Null<String> = null;
	public final stack:Array<Array<Null<String>>> = [];

	public function new()
		super(null);
}

@:structInit
private class ParsedCanvasColor {
	public var argb:Int;
	public var rgba:Null<String>;
	public var modern:Null<String>;
}

// Canvas 2D as a script sees it: a <canvas> element's width, height,
// getContext and toDataURL, CanvasRenderingContext2D, Path2D, ImageData,
// ImageBitmap, createImageBitmap, DOMMatrix, CanvasGradient, CanvasPattern
// and TextMetrics, each made from its helder.engine.dom class (WebBind)
@:access(helder.js.Builtins)
@:access(helder.core.css.CssColorSpace)
@:access(helder.engine.dom.Element)
@:access(helder.engine.dom.canvas.CanvasRenderingContext2D)
class Canvases {
	@:world.links("canvas")
	public static function setup() {
		// Map helder.engine.dom.canvas.Path2D.DOMException globally for all WebBind Canvas/Path2D/ImageData/Gradient ops
		Bind.errorMappers.push(e -> {
			if (Std.isOfType(e, helder.engine.dom.canvas.Path2D.DOMException)) {
				var de:helder.engine.dom.canvas.Path2D.DOMException = cast e;
				if (de.name == "TypeError" || de.name == "RangeError") return Builtins.makeError(de.name, de.message);
				return toError(new DomErr(de.message, de.name));
			}
			var s = Std.string(e);
			if (s.indexOf("Invalid NativeArray length") >= 0) return Builtins.makeError("RangeError", s);
			return null;
		});

		var canvasProto = proto("HTMLCanvasElement");
		WebBind.members(canvasProto, HTMLCanvasElement);
		// HTML §2.3.4.2 non-negative integer parsing for canvas width/height (decimal only, never 0x hex)
		for (side in ["width", "height"]) {
			var def = side == "width" ? 300 : 150;
			attr(canvasProto, side, t -> int(parseNonNegInt(self(t, HTMLCanvasElement).getAttribute(side), def)), (t, v) -> {
				var el = self(t, HTMLCanvasElement);
				var n = num(v);
				var iv = Math.isFinite(n) ? Std.int(n) : 0;
				if (iv < 0) iv = def;
				el.setAttribute(side, Std.string(iv));
			});
		}
		op(canvasProto, "getContext", 1, (t, a) -> {
			var el = self(t, HTMLCanvasElement);
			var kind = str(a[0]);
			if (kind == "webgpu") return WebGpu.getCanvasContext(el);
			#if (!helder.soft && target.name == "hxmc" && hxmc.target != "wasm32-wasi" && (helder.os != "linux" || hxmc.libc == "glibc"))
			if (kind == "webgl" || kind == "experimental-webgl") return WebGl.getCanvasContext(el, 1, a.length > 1 ? a[1] : null);
			if (kind == "webgl2") return WebGl.getCanvasContext(el, 2, a.length > 1 ? a[1] : null);
			#end
			// (a canvas has one kind of context)
			if (WebGpu.drawsOn(el) #if (!helder.soft && target.name == "hxmc" && hxmc.target != "wasm32-wasi" && (helder.os != "linux" || hxmc.libc == "glibc")) || WebGl.drawsOn(el) #end) return null;
			var ctx = el.getContext(kind, a.length > 1 ? a[1] : null);
			return ctx == null ? null : wrap(ctx);
		});
		op(canvasProto, "toDataURL", 0, (t, a) -> {
			var el = self(t, HTMLCanvasElement);
			var type = a.length > 0 && !absent(a[0]) ? str(a[0]) : "image/png";
			var quality:Null<Float> = a.length > 1 && !absent(a[1]) ? num(a[1]) : null;
			var enc = encodeElement(el, type, quality);
			return "data:" + enc.mime + ";base64," + haxe.crypto.Base64.encode(enc.bytes);
		});
		op(canvasProto, "toBlob", 1, (t, a) -> {
			var el = self(t, HTMLCanvasElement);
			var cb:Dynamic = arg(a, 0);
			if (!isCallable(cb)) return error("TypeError", "Failed to execute 'toBlob' on 'HTMLCanvasElement': parameter 1 is not of type 'BlobCallback'.");
			var type = a.length > 1 && !absent(a[1]) ? str(a[1]) : "image/png";
			var quality:Null<Float> = a.length > 2 && !absent(a[2]) ? num(a[2]) : null;
			var w = parseNonNegInt(el.getAttribute("width"), 300), h = parseNonNegInt(el.getAttribute("height"), 150);
			var result:Dynamic = if (w <= 0 || h <= 0) null else {
				var enc = encodeElement(el, type, quality);
				wrap(Blob.fromBytes(enc.bytes, enc.mime, false));
			};
			Promises.enqueue(() -> call(cb, undef(), [result]));
			return undef();
		});
		// (no transferControlToOffscreen: what is drawn on one is not shown on its element yet, and a page that finds it uses it)
		WebGpu.setup();
		#if (!helder.soft && target.name == "hxmc" && hxmc.target != "wasm32-wasi" && (helder.os != "linux" || hxmc.libc == "glibc"))
		WebGl.setup();
		#end
		// (an element's or OffscreenCanvas's context's canvas)
		Dom.register(x -> Std.isOfType(x, OffscreenPixelCanvas) ? (x : OffscreenPixelCanvas).owner
			: Std.isOfType(x, PixelCanvas) ? wrap((x : PixelCanvas).element) : null);
		Geometry.setupMatrix();
		var path2d = WebBind.iface("Path2D", null, Path2D);
		var imgDataProto = WebBind.iface("ImageData", null, ImageData);
		var gradProto = WebBind.iface("CanvasGradient", null, CanvasGradient);
		var pattern = WebBind.iface("CanvasPattern", null, CanvasPattern);
		WebBind.iface("TextMetrics", null, TextMetrics);
		var ctx2d = WebBind.iface("CanvasRenderingContext2D", null, CanvasRenderingContext2D);

		// ImageBitmap interface & global createImageBitmap()
		var ibProto = iface("ImageBitmap", null);
		attr(ibProto, "width", t -> {
			var b = self(t, ImageBitmapData).bitmap;
			return int(b == null ? 0 : b.width);
		});
		attr(ibProto, "height", t -> {
			var b = self(t, ImageBitmapData).bitmap;
			return int(b == null ? 0 : b.height);
		});
		op(ibProto, "close", 0, (t, _) -> {
			self(t, ImageBitmapData).bitmap = null;
			return undef();
		});
		Builtins.globals.set("createImageBitmap", Builtins.native("createImageBitmap", 1, (_, a, _) -> {
			var p = new JsPromise(Promises.PromiseProto);
			try {
				if (a.length == 0 || absent(a[0]) || a[0] == null) {
					Promises.reject(p, toError(error("TypeError", "Failed to execute 'createImageBitmap': 1 argument required.")));
					return p;
				}
				var options:Dynamic = a.length >= 5 ? arg(a, 5) : arg(a, 1);
				function option(name:String):Null<String> {
					var v:Dynamic = isObject(options) ? get(options, name) : null;
					return v == null || absent(v) ? null : str(v);
				}
				var keep = option("premultiplyAlpha") == "none", plain = keep ? straight(a[0]) : null;
				// (its colours as they are, cut, turned and scaled as a bitmap's are)
				var bm = plain != null ? new Bitmap(plain.width, plain.height, plain.data) : decodeBitmap(a[0]);
				if (bm == null || bm.width <= 0 || bm.height <= 0) {
					Promises.reject(p, toError(new DomErr("The source image could not be decoded.", "InvalidStateError")));
					return p;
				}
				// Optional crop rect: createImageBitmap(image, sx, sy, sw, sh, ?options)
				if (a.length >= 5) {
					var sx = Std.int(num(a[1])), sy = Std.int(num(a[2])), sw = Std.int(num(a[3])), sh = Std.int(num(a[4]));
					if (sw == 0 || sh == 0) {
						Promises.reject(p, toError(new DomErr("The crop rect has zero width or height.", "RangeError")));
						return p;
					}
					if (sw < 0) { sx += sw; sw = -sw; }
					if (sh < 0) { sy += sh; sh = -sh; }
					bm = cropBitmap(bm, sx, sy, sw, sh);
				}
				if (keep && plain == null) {
					plain = {width: bm.width, height: bm.height, data: bm.straight()};
					bm = new Bitmap(bm.width, bm.height, plain.data);
				}
				var rw = option("resizeWidth"), rh = option("resizeHeight");
				if (rw != null || rh != null) {
					var w = rw == null ? 0 : Std.int(num(rw)), h = rh == null ? 0 : Std.int(num(rh));
					if (rw != null && w <= 0 || rh != null && h <= 0) {
						Promises.reject(p, toError(new DomErr("The size to resize to is zero.", "InvalidStateError")));
						return p;
					}
					if (rw == null) w = Math.ceil(bm.width * h / bm.height);
					if (rh == null) h = Math.ceil(bm.height * w / bm.width);
					bm = resized(bm, w, h, option("resizeQuality") != "pixelated");
				}
				if (option("imageOrientation") == "flipY") {
					var out = haxe.io.Bytes.alloc(bm.width * bm.height * 4), row = bm.width * 4;
					for (y in 0...bm.height) out.blit(y * row, bm.pixels, (bm.height - 1 - y) * row, row);
					bm = new Bitmap(bm.width, bm.height, out);
				}
				Promises.resolve(p, new JsDom(ibProto, plain == null ? new ImageBitmapData(bm) : new ImageBitmapData(Bitmap.fromStraight(bm.width, bm.height, bm.pixels), bm.pixels)));
			} catch (e:Dynamic) {
				Promises.reject(p, toError(e));
			}
			return p;
		}));

		// ---- CanvasGradient error wrapping & CSS Color 4/5 normalization
		op(gradProto, "addColorStop", 2, (t, a) -> {
			var g = self(t, CanvasGradient), off = finite(arg(a, 0)), col = str(arg(a, 1));
			return guard(() -> {
				var parsed = parseCanvasColor(null, col);
				if (parsed == null) throw new DomErr("The string did not match the expected pattern.", "SyntaxError");
				var rgba = parsed.rgba;
				if (rgba == null) rgba = parsed.rgba = helder.engine.dom.canvas.Colors.serialize(parsed.argb);
				g.addColorStop(off, rgba);
				return undef();
			});
		});

		// ---- Path2D error wrapping & DOMMatrix2DInit validation
		op(path2d, "addPath", 1, (t, a) -> {
			var p = self(t, Path2D);
			var other = of(a[0], Path2D, "Path2D");
			if (a.length < 2 || absent(a[1]) || a[1] == null) p.addPath(other)
			else p.addPath(other, Geometry.validateAndFixup2D(a[1]));
			return undef();
		});
		op(path2d, "arc", 5, (t, a) -> guard(() -> {
			self(t, Path2D).arc(num(a[0]), num(a[1]), num(a[2]), num(a[3]), num(a[4]), a.length > 5 ? bool(a[5]) : false);
			return undef();
		}));
		op(path2d, "arcTo", 5, (t, a) -> guard(() -> {
			self(t, Path2D).arcTo(num(a[0]), num(a[1]), num(a[2]), num(a[3]), num(a[4]));
			return undef();
		}));
		op(path2d, "ellipse", 7, (t, a) -> guard(() -> {
			self(t, Path2D).ellipse(num(a[0]), num(a[1]), num(a[2]), num(a[3]), num(a[4]), num(a[5]), num(a[6]), a.length > 7 ? bool(a[7]) : false);
			return undef();
		}));
		op(path2d, "roundRect", 4, (t, a) -> guard(() -> {
			self(t, Path2D).roundRect(num(a[0]), num(a[1]), num(a[2]), num(a[3]), a.length > 4 ? unwrapRadii(a[4]) : null);
			return undef();
		}));

		// ---- CanvasPattern setTransform
		op(pattern, "setTransform", 0, (t, a) -> {
			var p = self(t, CanvasPattern);
			if (a.length == 0 || absent(a[0]) || a[0] == null) p.setTransform()
			else p.setTransform(Geometry.validateAndFixup2D(a[0]));
			return undef();
		});

		// ---- CanvasRenderingContext2D overrides: error translation, CanvasImageSource unwrapping, currentColor, validation
		op(ctx2d, "setTransform", 0, (t, a) -> {
			var ctx = self(t, CanvasRenderingContext2D);
			if (a.length == 0 || (a.length == 1 && (absent(a[0]) || a[0] == null))) {
				ctx.setTransform();
			} else if (a.length >= 6 || (!isObject(a[0]) && a.length > 1)) {
				if (a.length < 6) return error("TypeError", "Failed to execute 'setTransform' on 'CanvasRenderingContext2D': 6 arguments required, but only " + a.length + " present.");
				ctx.setTransform(num(a[0]), num(a[1]), num(a[2]), num(a[3]), num(a[4]), num(a[5]));
			} else {
				var m = Geometry.validateAndFixup2D(a[0]);
				ctx.setTransform(m);
			}
			return undef();
		});

		op(ctx2d, "save", 0, (t, _) -> {
			var ctx = self(t, CanvasRenderingContext2D);
			var st = styleState(t, false);
			if (st != null) st.stack.push([st.fill, st.stroke]);
			ctx.save();
			return undef();
		});
		op(ctx2d, "restore", 0, (t, _) -> {
			var ctx = self(t, CanvasRenderingContext2D);
			var st = styleState(t, false);
			if (st != null && st.stack.length > 0) {
				var prev = st.stack.pop();
				st.fill = prev[0];
				st.stroke = prev[1];
			}
			ctx.restore();
			return undef();
		});
		op(ctx2d, "reset", 0, (t, _) -> {
			var ctx = self(t, CanvasRenderingContext2D);
			var st = styleState(t, false);
			if (st != null) {
				st.fill = null;
				st.stroke = null;
				st.stack.resize(0);
			}
			ctx.reset();
			return undef();
		});

		for (prop in ["fillStyle", "strokeStyle"]) {
			var isFill = prop == "fillStyle";
			attr(ctx2d, prop, t -> {
				var ctx = self(t, CanvasRenderingContext2D);
				var st = styleState(t, false);
				if (st != null) {
					var mod = isFill ? st.fill : st.stroke;
					if (mod != null) return mod;
				}
				var v:Dynamic = isFill ? ctx.fillStyle : ctx.strokeStyle;
				return Std.isOfType(v, CanvasGradient) || Std.isOfType(v, CanvasPattern) ? wrap(v) : v;
			}, (t, v) -> {
				var ctx = self(t, CanvasRenderingContext2D);
				if (Std.isOfType(v, JsDom)) {
					var target:Dynamic = (v : JsDom).target;
					if (Std.isOfType(target, CanvasGradient) || Std.isOfType(target, CanvasPattern)) {
						var st = styleState(t, false);
						if (st != null) {
							if (isFill) st.fill = null else st.stroke = null;
						}
						if (isFill) ctx.fillStyle = target else ctx.strokeStyle = target;
						return;
					}
				}
				var parsed = parseCanvasColor(ctx, str(v));
				if (parsed == null) return;
				if (isFill) ctx.s.fill.setColor(parsed.argb) else ctx.s.stroke.setColor(parsed.argb);
				if (parsed.modern != null) {
					var st = styleState(t, true);
					if (isFill) st.fill = parsed.modern else st.stroke = parsed.modern;
				} else {
					var st = styleState(t, false);
					if (st != null) {
						if (isFill) st.fill = null else st.stroke = null;
					}
				}
			});
		}
		attr(ctx2d, "shadowColor", t -> self(t, CanvasRenderingContext2D).shadowColor, (t, v) -> {
			var ctx = self(t, CanvasRenderingContext2D);
			var parsed = parseCanvasColor(ctx, str(v));
			if (parsed != null) ctx.s.shadowColor = parsed.argb;
		});

		op(ctx2d, "createLinearGradient", 4, (t, a) -> guard(() -> wrap(self(t, CanvasRenderingContext2D).createLinearGradient(num(a[0]), num(a[1]), num(a[2]), num(a[3])))));
		op(ctx2d, "createRadialGradient", 6, (t, a) -> guard(() -> wrap(self(t, CanvasRenderingContext2D).createRadialGradient(num(a[0]), num(a[1]), num(a[2]), num(a[3]), num(a[4]), num(a[5])))));
		op(ctx2d, "createConicGradient", 3, (t, a) -> guard(() -> wrap(self(t, CanvasRenderingContext2D).createConicGradient(num(a[0]), num(a[1]), num(a[2])))));

		op(ctx2d, "createPattern", 2, (t, a) -> guard(() -> {
			var ctx = self(t, CanvasRenderingContext2D);
			if (a.length < 2) error("TypeError", "Failed to execute 'createPattern': 2 arguments required.");
			var repArg:Dynamic = a[1];
			// HTML spec: [LegacyNullToEmptyString] DOMString repetition
			var rep:String = repArg == null ? "" : str(repArg);
			var src = resolveSource(a[0], true);
			if (src == null) {
				// Still validate repetition syntax even when image is incomplete/zero-size
				switch rep {
					case "" | "repeat" | "repeat-x" | "repeat-y" | "no-repeat": return null;
					case _: throw new DomErr("The provided type ('" + rep + "') is not one of 'repeat', 'no-repeat', 'repeat-x', or 'repeat-y'.", "SyntaxError");
				}
			}
			var pat = ctx.createPattern(src, rep);
			return pat == null ? null : wrap(pat);
		}));

		op(ctx2d, "drawImage", 3, (t, a) -> guard(() -> {
			var ctx = self(t, CanvasRenderingContext2D);
			if (a.length < 3 || (a.length != 3 && a.length != 5 && a.length < 9)) {
				if (a.length < 3) error("TypeError", "Failed to execute 'drawImage': 3 arguments required.");
			}
			var src = resolveSource(a[0], false);
			if (src == null) return undef();
			if (a.length >= 9) {
				ctx.drawImage(src, num(a[1]), num(a[2]), num(a[3]), num(a[4]), num(a[5]), num(a[6]), num(a[7]), num(a[8]));
			} else if (a.length >= 5) {
				ctx.drawImage(src, num(a[1]), num(a[2]), num(a[3]), num(a[4]));
			} else {
				ctx.drawImage(src, num(a[1]), num(a[2]));
			}
			return undef();
		}));

		op(ctx2d, "arc", 5, (t, a) -> guard(() -> {
			self(t, CanvasRenderingContext2D).arc(num(a[0]), num(a[1]), num(a[2]), num(a[3]), num(a[4]), a.length > 5 ? bool(a[5]) : false);
			return undef();
		}));
		op(ctx2d, "arcTo", 5, (t, a) -> guard(() -> {
			self(t, CanvasRenderingContext2D).arcTo(num(a[0]), num(a[1]), num(a[2]), num(a[3]), num(a[4]));
			return undef();
		}));
		op(ctx2d, "ellipse", 7, (t, a) -> guard(() -> {
			self(t, CanvasRenderingContext2D).ellipse(num(a[0]), num(a[1]), num(a[2]), num(a[3]), num(a[4]), num(a[5]), num(a[6]), a.length > 7 ? bool(a[7]) : false);
			return undef();
		}));
		op(ctx2d, "roundRect", 4, (t, a) -> guard(() -> {
			self(t, CanvasRenderingContext2D).roundRect(num(a[0]), num(a[1]), num(a[2]), num(a[3]), a.length > 4 ? unwrapRadii(a[4]) : null);
			return undef();
		}));

		op(ctx2d, "getImageData", 4, (t, a) -> guard(() -> {
			var ctx = self(t, CanvasRenderingContext2D);
			if (a.length < 4) error("TypeError", "Failed to execute 'getImageData': 4 arguments required.");
			var sx = finiteInt(a[0]), sy = finiteInt(a[1]), sw = finiteInt(a[2]), sh = finiteInt(a[3]);
			return wrap(ctx.getImageData(sx, sy, sw, sh));
		}));
		op(ctx2d, "createImageData", 1, (t, a) -> guard(() -> {
			var ctx = self(t, CanvasRenderingContext2D);
			if (a.length == 0) error("TypeError", "Failed to execute 'createImageData': 1 argument required.");
			var first:Dynamic = a[0];
			if (Std.isOfType(first, JsDom) && Std.isOfType((first : JsDom).target, ImageData)) {
				return wrap(ctx.createImageData((first : JsDom).target));
			}
			if (a.length < 2) error("TypeError", "Failed to execute 'createImageData': 2 arguments required.");
			return wrap(ctx.createImageData(finiteInt(a[0]), finiteInt(a[1])));
		}));
		op(ctx2d, "putImageData", 3, (t, a) -> guard(() -> {
			var ctx = self(t, CanvasRenderingContext2D);
			if (a.length < 3) error("TypeError", "Failed to execute 'putImageData': 3 arguments required.");
			var id = of(a[0], ImageData, "ImageData");
			var dx = finiteInt(a[1]), dy = finiteInt(a[2]);
			if (a.length >= 7) {
				ctx.putImageData(id, dx, dy, finiteInt(a[3]), finiteInt(a[4]), finiteInt(a[5]), finiteInt(a[6]));
			} else if (a.length > 3) {
				error("TypeError", "Failed to execute 'putImageData': 3 or 7 arguments required.");
			} else {
				ctx.putImageData(id, dx, dy);
			}
			return undef();
		}));
		for (name in ["isPointInPath", "isPointInStroke"]) {
			var isFill = name == "isPointInPath";
			op(ctx2d, name, 2, (t, a) -> guard(() -> {
				var ctx = self(t, CanvasRenderingContext2D);
				if (a.length < 2) error("TypeError", "Failed to execute '" + name + "': 2 arguments required.");
				var first:Dynamic = a[0];
				if (Std.isOfType(first, JsDom) && Std.isOfType((first : JsDom).target, Path2D)) {
					if (a.length < 3) error("TypeError", "Failed to execute '" + name + "': 3 arguments required.");
					var x = num(a[1]), y = num(a[2]);
					if (!isFill) return ctx.isPointInStroke((first : JsDom).target, x, y);
					var rule = a.length > 3 && !absent(a[3]) ? checkFillRule(a[3]) : "nonzero";
					return ctx.isPointInPath((first : JsDom).target, x, y, rule);
				}
				var x = num(a[0]), y = num(a[1]);
				if (!isFill) return ctx.isPointInStroke(x, y);
				var rule = a.length > 2 && !absent(a[2]) ? checkFillRule(a[2]) : "nonzero";
				return ctx.isPointInPath(x, y, rule);
			}));
		}

		// ImageData constructor (WebIDL overload resolution + error types + [SameObject] data)
		Builtins.constructor("ImageData", 2, imgDataProto, (_, a, nt) -> {
			if (same(nt, undef())) return error("TypeError", "Failed to construct 'ImageData': Please use the 'new' operator.");
			if (a.length < 2) return error("TypeError", "Failed to construct 'ImageData': 2 arguments required, but only " + a.length + " present.");
			return guard(() -> {
				var first:Dynamic = a[0];
				if (Std.isOfType(first, JsTypedArray) && (first : JsTypedArray).kind == TypedArrays.UINT8C) {
					var ta:JsTypedArray = cast first;
					if (ta.outside()) throw new DomErr("The source data is detached.", "InvalidStateError");
					var len = ta.length();
					if (len == 0 || len % 4 != 0) throw new DomErr("The input data byte length is not a multiple of 4.", "InvalidStateError");
					var sw = toUnsignedLong(a[1]);
					if (sw == 0) throw new DomErr("The source width is zero or not a number.", "IndexSizeError");
					var pixels:Float = len / 4.0;
					if (pixels % sw != 0) throw new DomErr("The input data length is not a multiple of (4 * width).", "IndexSizeError");
					var sh = pixels / sw;
					if (a.length >= 3 && !absent(a[2])) {
						var givenH = toUnsignedLong(a[2]);
						if (givenH == 0 || givenH != sh) throw new DomErr("The input data length is not equal to (4 * width * height).", "IndexSizeError");
					}
					var buf = ta.buffer.data;
					var bytes = ta.offset == 0 && len == buf.length ? buf : buf.sub(ta.offset, len);
					var id = ImageData.of(Std.int(sw), Std.int(sh), bytes);
					var obj = new JsDom(protoFrom(nt, imgDataProto), id);
					id.script = obj;
					obj.animated = ["data" => ta];
					return obj;
				}
				// 3+ args with non-object 3rd arg matches (data, sw, sh): reject invalid data type with TypeError
				if (a.length >= 3 && !absent(a[2]) && !isObject(a[2])) {
					return error("TypeError", "Failed to construct 'ImageData': parameter 1 is not of type 'Uint8ClampedArray'.");
				}
				var sw = toUnsignedLong(a[0]), sh = toUnsignedLong(a[1]);
				if (sw == 0 || sh == 0) throw new DomErr("The source width or height is zero.", "IndexSizeError");
				var byteLen = sw * sh * 4.0;
				if (byteLen > 2147483647.0) return error("RangeError", "Invalid ImageData size.");
				var id = ImageData.of(Std.int(sw), Std.int(sh), haxe.io.Bytes.alloc(Std.int(byteLen)));
				var obj = new JsDom(protoFrom(nt, imgDataProto), id);
				id.script = obj;
				return obj;
			});
		});
		attr(imgDataProto, "data", t -> {
			var id = self(t, ImageData);
			var d:JsDom = cast t;
			if (d.animated != null) {
				var cached = d.animated.get("data");
				if (cached != null) return cached;
			}
			var ta = TypedArrays.ofBytes(id.bytes, TypedArrays.UINT8C);
			if (d.animated == null) d.animated = new Map();
			d.animated.set("data", ta);
			return ta;
		});
		attr(imgDataProto, "pixelFormat", t -> {
			self(t, ImageData);
			return "rgba-unorm8";
		});

		// OffscreenCanvasRenderingContext2D shares CanvasRenderingContext2D's implementation on its own interface prototype
		var offscreenCtxProto = iface("OffscreenCanvasRenderingContext2D", null);
		for (k in ctx2d.ownNames()) {
			if (k != "constructor" && !Symbols.isSymbolKey(k)) offscreenCtxProto.setOwn(k, ctx2d.getOwn(k), ctx2d.attr(k));
		}

		var offscreenProto = iface("OffscreenCanvas", "EventTarget", 2, (a, nt) -> {
			var w = enforceNonNegLong(a[0]), h = enforceNonNegLong(a[1]);
			var target = new OffscreenCanvasTarget(w, h);
			var obj = new JsDom(protoFor(nt, "OffscreenCanvas"), target);
			target.canvas.owner = obj;
			return obj;
		});
		attr(offscreenProto, "width", t -> int(self(t, OffscreenCanvasTarget).canvas.logicalWidth), (t, v) -> {
			var target = self(t, OffscreenCanvasTarget), oc = target.canvas;
			target.sized(enforceNonNegLong(v), oc.logicalHeight);
			resetCtxStyle(oc.ctxWrapper);
		});
		attr(offscreenProto, "height", t -> int(self(t, OffscreenCanvasTarget).canvas.logicalHeight), (t, v) -> {
			var target = self(t, OffscreenCanvasTarget), oc = target.canvas;
			target.sized(oc.logicalWidth, enforceNonNegLong(v));
			resetCtxStyle(oc.ctxWrapper);
		});
		op(offscreenProto, "getContext", 1, (t, a) -> {
			var oc = self(t, OffscreenCanvasTarget).canvas;
			if (a.length < 1) return error("TypeError", "Failed to execute 'getContext' on 'OffscreenCanvas': 1 argument required.");
			var kind = str(a[0]);
			#if (!helder.soft && target.name == "hxmc" && hxmc.target != "wasm32-wasi" && (helder.os != "linux" || hxmc.libc == "glibc"))
			if (kind == "webgl" || kind == "experimental-webgl" || kind == "webgl2")
				return oc.ctxWrapper != null ? null : WebGl.getOffscreenContext(self(t, OffscreenCanvasTarget), kind == "webgl2" ? 2 : 1, a.length > 1 ? a[1] : null);
			#end
			if (kind != "2d" || self(t, OffscreenCanvasTarget).surface != null) return null;
			if (oc.ctxWrapper == null) {
				var ctx = oc.getContext("2d", a.length > 1 ? a[1] : null);
				if (ctx == null) return null;
				oc.ctxWrapper = new JsDom(offscreenCtxProto, ctx);
			}
			return oc.ctxWrapper;
		});
		op(offscreenProto, "transferToImageBitmap", 0, (t, _) -> guard(() -> {
			var target = self(t, OffscreenCanvasTarget), oc = target.canvas;
			if (oc.logicalWidth <= 0 || oc.logicalHeight <= 0) throw new DomErr("The canvas has a width or height of 0.", "InvalidStateError");
			var copy = target.snapshot();
			// (its drawing buffer a new one)
			if (target.surface != null) target.surface.taken();
			else oc.sized(oc.logicalWidth, oc.logicalHeight);
			resetCtxStyle(oc.ctxWrapper);
			return new JsDom(ibProto, new ImageBitmapData(copy));
		}));
		op(offscreenProto, "convertToBlob", 0, (t, a) -> {
			var p = new JsPromise(Promises.PromiseProto);
			try {
				var oc = self(t, OffscreenCanvasTarget).canvas;
				if (oc.logicalWidth <= 0 || oc.logicalHeight <= 0) {
					Promises.reject(p, toError(new DomErr("The canvas has a width or height of 0.", "IndexSizeError")));
					return p;
				}
				var type = "image/png";
				var quality:Null<Float> = null;
				var opts:Dynamic = a.length > 0 ? a[0] : null;
				if (isObject(opts)) {
					var tv:Dynamic = get(opts, "type");
					if (!absent(tv) && tv != null) type = str(tv);
					var qv:Dynamic = get(opts, "quality");
					if (!absent(qv) && qv != null) quality = num(qv);
				}
				var enc = encodeBitmap(self(t, OffscreenCanvasTarget).snapshot(), type, quality);
				Promises.resolve(p, wrap(Blob.fromBytes(enc.bytes, enc.mime, false)));
			} catch (e:Dynamic) {
				Promises.reject(p, toError(e));
			}
			return p;
		});

		Builtins.publish();
	}

	static function resetCtxStyle(wrapper:Null<JsDom>) {
		if (wrapper == null) return;
		var st = styleState(wrapper, false);
		if (st != null) {
			st.fill = null;
			st.stroke = null;
			st.stack.resize(0);
		}
	}

	static function enforceNonNegLong(v:Dynamic):Int {
		var n = num(v);
		if (!Math.isFinite(n)) error("TypeError", "Value is outside the 'unsigned long long' value range.");
		var t = n < 0 ? Math.ceil(n) : Math.floor(n);
		if (t < 0 || t > 2147483647.0) error("TypeError", "Value is outside the 'unsigned long long' value range.");
		return Std.int(t);
	}

	static function encodeBitmap(bmp:Bitmap, type:String, quality:Null<Float>, ?straight:haxe.io.Bytes):{mime:String, bytes:haxe.io.Bytes} {
		var f = type.toLowerCase();
		if (f == "image/jpeg" || f == "image/jpg") {
			var q = quality != null && Math.isFinite(quality) && quality >= 0 && quality <= 1 ? quality : 0.92;
			return {mime: "image/jpeg", bytes: helder.web.image.jpeg.JpegEncoder.encode(bmp.straight(), bmp.width, bmp.height, Std.int(Math.round(q * 100)))};
		}
		return {mime: "image/png", bytes: helder.web.image.png.PngEncoder.encode(straight ?? bmp.straight(), bmp.width, bmp.height)};
	}

	static function encodeElement(el:HTMLCanvasElement, type:String, quality:Null<Float>):{mime:String, bytes:haxe.io.Bytes} {
		var ts = Std.downcast(@:privateAccess el.surface, helder.engine.ui.box.TextureSurface);
		if (ts != null) {
			var bmp = ts.snapshot();
			if (bmp != null) return encodeBitmap(bmp, type, quality, unmultiplied(ts));
		}
		var pc = el.pixelCanvas();
		if (pc != null) return encodeBitmap(pc.core.snapshot(), type, quality);
		var w = parseNonNegInt(el.getAttribute("width"), 300), h = parseNonNegInt(el.getAttribute("height"), 150);
		var bw = w < 1 ? 1 : w, bh = h < 1 ? 1 : h;
		return encodeBitmap(new Bitmap(bw, bh, haxe.io.Bytes.alloc(bw * bh * 4)), type, quality);
	}

	// what WebGL drew with colours not multiplied by alpha, as it is
	static function unmultiplied(s:Null<helder.engine.ui.box.TextureSurface>):Null<haxe.io.Bytes> {
		#if (!helder.soft && target.name == "hxmc" && hxmc.target != "wasm32-wasi" && (helder.os != "linux" || hxmc.libc == "glibc"))
		var c = Std.downcast(s, WebGlContext);
		if (c != null && !c.premultiplied) return c.drawing();
		#end
		return null;
	}

	// an image's colours as they are in its file or canvas, where alpha
	// hides some (null: not kept, or all of them are in its bitmap)
	static function straight(v:Dynamic):Null<{width:Int, height:Int, data:haxe.io.Bytes}> {
		var t:Dynamic = Std.isOfType(v, JsDom) ? (v : JsDom).target : null;
		if (Std.isOfType(t, ImageData)) return {width: (t : ImageData).width, height: (t : ImageData).height, data: (t : ImageData).bytes};
		if (Std.isOfType(t, ImageBitmapData)) {
			var b:ImageBitmapData = t;
			return b.bitmap == null || b.straight == null ? null : {width: b.bitmap.width, height: b.bitmap.height, data: b.straight};
		}
		var file = Std.isOfType(t, Blob) ? (t : Blob).data : null;
		if (Std.isOfType(t, HTMLCanvasElement)) {
			var s = Std.downcast(@:privateAccess (t : HTMLCanvasElement).surface, helder.engine.ui.box.TextureSurface), data = unmultiplied(s), b = data == null ? null : s.snapshot();
			return b == null ? null : {width: b.width, height: b.height, data: data};
		}
		if (Std.isOfType(t, Element) && (t : Element).localName == "img") {
			var l = ImageLoad.of(t);
			if (l == null || l.bitmap != null && solid(l.bitmap)) return null;
			file = l.bytes;
		}
		if (file == null || file.length == 0 || helder.web.image.Image.size(file) == null) return null;
		var i = try helder.web.image.Image.decode(file) catch (_:Dynamic) null;
		return i == null ? null : {width: i.width, height: i.height, data: i.pixels};
	}

	static function solid(b:Bitmap):Bool {
		for (i in 0...b.width * b.height) if (b.pixels.get(i * 4 + 3) != 255) return false;
		return true;
	}

	public static function resized(b:Bitmap, w:Int, h:Int, smooth:Bool):Bitmap {
		var out = haxe.io.Bytes.alloc(w * h * 4), px = b.pixels;
		inline function edge(v:Int, n:Int):Int
			return v < 0 ? 0 : v >= n ? n - 1 : v;
		for (y in 0...h) {
			var v = (y + 0.5) * b.height / h - (smooth ? 0.5 : 0), y0 = Math.floor(v), fy = smooth ? v - y0 : 0.0;
			for (x in 0...w) {
				var u = (x + 0.5) * b.width / w - (smooth ? 0.5 : 0), x0 = Math.floor(u), fx = smooth ? u - x0 : 0.0;
				var l = edge(x0, b.width) * 4, r = edge(x0 + 1, b.width) * 4, t = edge(y0, b.height) * b.width * 4, d = edge(y0 + 1, b.height) * b.width * 4;
				for (c in 0...4)
					out.set((y * w + x) * 4 + c, Std.int((px.get(t + l + c) * (1 - fx) + px.get(t + r + c) * fx) * (1 - fy) + (px.get(d + l + c) * (1 - fx) + px.get(d + r + c) * fx) * fy + 0.5));
			}
		}
		return new Bitmap(w, h, out);
	}

	static function parseNonNegInt(raw:Null<String>, def:Int):Int {
		if (raw == null) return def;
		var i = 0, n = raw.length;
		while (i < n && (raw.charCodeAt(i) == 32 || raw.charCodeAt(i) == 9 || raw.charCodeAt(i) == 10 || raw.charCodeAt(i) == 12 || raw.charCodeAt(i) == 13)) i++;
		if (i < n && raw.charCodeAt(i) == "+".code) i++;
		var start = i, val = 0.0;
		while (i < n && raw.charCodeAt(i) >= "0".code && raw.charCodeAt(i) <= "9".code) {
			val = val * 10 + (raw.charCodeAt(i) - "0".code);
			i++;
		}
		if (i == start || val > 2147483647) return def;
		return Std.int(val);
	}

	static function checkFillRule(v:Dynamic):String {
		var s = str(v);
		if (s != "nonzero" && s != "evenodd") error("TypeError", "The provided value '" + s + "' is not a valid enum value of type CanvasFillRule.");
		return s;
	}

	static function finite(v:Dynamic):Float {
		var n = num(v);
		if (!Math.isFinite(n)) error("TypeError", "The provided double value is non-finite.");
		return n;
	}

	static function finiteInt(v:Dynamic):Int {
		var n = num(v);
		if (!Math.isFinite(n)) error("TypeError", "The provided double value is non-finite.");
		return Std.int(n);
	}

	static function guard<T>(f:() -> T):T {
		try {
			return f();
		} catch (e:Dynamic) {
			if (Std.isOfType(e, helder.engine.dom.canvas.Path2D.DOMException)) {
				var de:helder.engine.dom.canvas.Path2D.DOMException = e;
				if (de.name == "TypeError" || de.name == "RangeError") error(de.name, de.message);
				throw new DomErr(de.message, de.name);
			}
			var s = Std.string(e);
			if (s.indexOf("Invalid NativeArray length") >= 0) error("RangeError", s);
			throw e;
		}
	}

	static function unwrapRadii(v:Dynamic):Dynamic {
		if (absent(v) || v == null) return null;
		if (Std.isOfType(v, JsArray)) {
			var a:JsArray = cast v;
			return [for (k in 0...Std.int(a.length)) unwrapRadii(get(a, Std.string(k)))];
		}
		if (isObject(v)) {
			var xv:Dynamic = get(v, "x"), yv:Dynamic = get(v, "y");
			if (!absent(xv) || !absent(yv)) return {x: absent(xv) ? 0.0 : num(xv), y: absent(yv) ? 0.0 : num(yv)};
		}
		return num(v);
	}

	static function toUnsignedLong(v:Dynamic):Float {
		var n = num(v);
		if (!Math.isFinite(n) || n == 0) return 0.0;
		var u = Math.ffloor(Math.abs(n)) % 4294967296.0;
		if (n < 0 && u != 0) u = 4294967296.0 - u;
		return u;
	}

	static function styleState(t:Dynamic, create:Bool):Null<CtxStyleState> {
		var d:JsDom = cast t;
		if (d.animated != null) {
			var s = d.animated.get("style");
			if (s != null) return cast s;
		}
		if (!create) return null;
		var st = new CtxStyleState();
		if (d.animated == null) d.animated = new Map();
		d.animated.set("style", st);
		return st;
	}

	static function currentColorOf(ctx:Null<CanvasRenderingContext2D>):String {
		if (ctx == null) return "rgb(0, 0, 0)";
		var pc = Std.downcast(ctx.canvas, PixelCanvas);
		var el:Null<Element> = pc == null ? null : pc.element;
		if (el != null && el.isConnected && el.ownerDocument != null && Animations.ensureStylesHook != null) {
			var c = Animations.ensureStylesHook(el.ownerDocument).computed(el).text("color");
			if (c != null && c != "") return c;
		}
		return "rgb(0, 0, 0)";
	}

	static inline var COLOR_CACHE_MAX = 1024;
	static var colorCacheCur = new Map<String, ParsedCanvasColor>();
	static var colorCachePrev = new Map<String, ParsedCanvasColor>();
	static var colorCacheCount = 0;

	static function hasCurrentColor(s:String):Bool {
		var n = s.length;
		if (n < 12) return false;
		// ASCII case-insensitive search for "currentcolor"
		var i = 0, limit = n - 12;
		while (i <= limit) {
			var c0 = StringTools.fastCodeAt(s, i) | 32;
			if (c0 == "c".code
				&& (StringTools.fastCodeAt(s, i + 1) | 32) == "u".code
				&& (StringTools.fastCodeAt(s, i + 2) | 32) == "r".code
				&& (StringTools.fastCodeAt(s, i + 3) | 32) == "r".code
				&& (StringTools.fastCodeAt(s, i + 4) | 32) == "e".code
				&& (StringTools.fastCodeAt(s, i + 5) | 32) == "n".code
				&& (StringTools.fastCodeAt(s, i + 6) | 32) == "t".code
				&& (StringTools.fastCodeAt(s, i + 7) | 32) == "c".code
				&& (StringTools.fastCodeAt(s, i + 8) | 32) == "o".code
				&& (StringTools.fastCodeAt(s, i + 9) | 32) == "l".code
				&& (StringTools.fastCodeAt(s, i + 10) | 32) == "o".code
				&& (StringTools.fastCodeAt(s, i + 11) | 32) == "r".code) return true;
			i++;
		}
		return false;
	}

	static inline function cacheCanvasColor(raw:String, res:ParsedCanvasColor):ParsedCanvasColor {
		if (colorCacheCount >= COLOR_CACHE_MAX) {
			colorCachePrev = colorCacheCur;
			colorCacheCur = new Map();
			colorCacheCount = 0;
		}
		colorCacheCur.set(raw, res);
		colorCacheCount++;
		return res;
	}

	static function parseCanvasColor(ctx:Null<CanvasRenderingContext2D>, raw:String):Null<ParsedCanvasColor> {
		var hit = colorCacheCur.get(raw);
		if (hit != null) return hit;
		hit = colorCachePrev.get(raw);
		if (hit != null) return cacheCanvasColor(raw, hit);
		var fast = helder.engine.css.FastInline.fastColorArgb(raw);
		if (fast != null) {
			return cacheCanvasColor(raw, {argb: fast, rgba: null, modern: null});
		}
		var v = Css.value(raw);
		if (v == null) return null;
		var c = CssColors.parse(v);
		if (c == null) return null;
		var cur:Null<CssColorValue> = null;
		var curStr:Null<String> = null;
		var isCurrent = hasCurrentColor(raw);
		if (isCurrent) {
			curStr = currentColorOf(ctx);
			var cv = Css.value(curStr);
			cur = cv == null ? null : CssColors.parse(cv);
			if (cur == null) cur = {space: "rgb", c: [0, 0, 0], alpha: 1};
		}
		var abs = CssColors.absolute(c, cur);
		if (abs == null || abs.c.length != 3) return null;
		var rgb = CssColorSpace.srgb(abs);
		inline function byte(x:Float):Int
			return Math.round(Math.isNaN(x) ? 0 : x < 0 ? 0 : x > 1 ? 255 : x * 255);
		var r = byte(rgb[0]), g = byte(rgb[1]), b = byte(rgb[2]);
		var a = Math.isNaN(abs.alpha) ? 0.0 : abs.alpha < 0 ? 0.0 : abs.alpha > 1 ? 1.0 : abs.alpha;
		var ab = Math.round(a * 255);
		var argb = (ab << 24) | (r << 16) | (g << 8) | b;
		var hasNone = Math.isNaN(c.alpha);
		if (!hasNone) for (ch in c.c) if (Math.isNaN(ch)) { hasNone = true; break; }
		var isModern = c.from != null || c.mix != null || hasNone || (c.space != "rgb" && c.space != "hsl" && c.space != "hwb");
		var modern = isModern ? CssColors.computed(c, curStr, null, cur) : null;
		var res:ParsedCanvasColor = {argb: argb, rgba: null, modern: modern};
		return isCurrent ? res : cacheCanvasColor(raw, res);
	}

	// a <video>'s picture (Media's)
	public static var video:Null<Element->Null<Bitmap>> = null;

	static function resolveSource(v:Dynamic, forPattern:Bool):Null<Dynamic> {
		if (absent(v) || v == null) error("TypeError", "The provided value is not of type '(CanvasImageSource)'.");
		if (Std.isOfType(v, JsDom)) {
			var target:Dynamic = (v : JsDom).target;
			if (Std.isOfType(target, ImageBitmapData)) {
				var bm = (target : ImageBitmapData).bitmap;
				if (bm == null) throw new DomErr("The image source is detached.", "InvalidStateError");
				return Image.ofBitmap(bm);
			}
			if (Std.isOfType(target, OffscreenCanvasTarget)) {
				var oc = (target : OffscreenCanvasTarget).canvas;
				if (oc.logicalWidth <= 0 || oc.logicalHeight <= 0) throw new DomErr("The OffscreenCanvas has a width or height of 0.", "InvalidStateError");
				return (target : OffscreenCanvasTarget).surface == null ? oc : Image.ofBitmap((target : OffscreenCanvasTarget).snapshot());
			}
			if (Std.isOfType(target, HTMLCanvasElement)) {
				var el:HTMLCanvasElement = cast target;
				var w = parseNonNegInt(el.getAttribute("width"), 300), h = parseNonNegInt(el.getAttribute("height"), 150);
				if (w <= 0 || h <= 0) throw new DomErr("The canvas element has a width or height of 0.", "InvalidStateError");
				var pc = el.pixelCanvas();
				if (pc != null) return pc;
				var ts = Std.downcast(@:privateAccess el.surface, helder.engine.ui.box.TextureSurface);
				if (ts != null) {
					var bmp = ts.snapshot();
					if (bmp != null) return Image.ofBitmap(bmp);
				}
				return Image.ofBitmap(new Bitmap(w, h, haxe.io.Bytes.alloc(w * h * 4)));
			}
			if (Std.isOfType(target, Element)) {
				var el:Element = cast target;
				if (video != null && el.localName == "video" && el.ns == Element.HTML) {
					var shown = video(el);
					return shown == null ? null : Image.ofBitmap(shown);
				}
				var isHtmlImg = el.localName == "img" && el.ns == Element.HTML;
				var isSvgImg = el.localName == "image" && el.ns == Element.SVG;
				if (isHtmlImg || isSvgImg) {
					var l = ImageLoad.of(el);
					if (l != null) {
						var pixels = Images.pixels(l);
						return pixels == null ? null : Image.ofBitmap(pixels);
					}
					var src = isSvgImg ? (el.getAttribute("href") ?? el.getAttributeNS("http://www.w3.org/1999/xlink", "href")) : el.getAttribute("src");
					if (src == null || StringTools.trim(src) == "") return null;
					var doc = el.ownerDocument;
					var base = doc == null ? null : Url.parse(Locations.base(doc));
					var url = Url.parse(src, base)?.href();
					if (url == null) {
						if (!el.isConnected) return null;
						throw new DomErr("The image element is in the 'broken' state.", "InvalidStateError");
					}
					var svg = BoxImages.svg(url, Styles.load);
					if (svg != null) {
						if (svg.width <= 0 || svg.height <= 0) return null;
						return Image.ofBitmap(svg.render().toBitmap());
					}
					var bm = BoxImages.raster(url) ?? (Styles.image != null ? Styles.image(url) : null);
					if (bm == null) {
						if (!el.isConnected) return null;
						throw new DomErr("The image element is in the 'broken' state.", "InvalidStateError");
					}
					if (bm.width <= 0 || bm.height <= 0) return null;
					return Image.ofBitmap(bm);
				}
			}
			if (Std.isOfType(target, Image) || Std.isOfType(target, Canvas) || Std.isOfType(target, ImageData)) return target;
		}
		error("TypeError", "The provided value is not of type '(CanvasImageSource)'.");
		return null;
	}

	static function isImageBitmap(v:Dynamic):Bool
		return Std.isOfType(v, JsDom) && Std.isOfType((v : JsDom).target, ImageBitmapData);

	static function decodeBitmap(v:Dynamic):Null<Bitmap> {
		if (Std.isOfType(v, JsDom)) {
			var target:Dynamic = (v : JsDom).target;
			if (Std.isOfType(target, Blob)) {
				var bytes = (target : Blob).data;
				if (bytes == null || bytes.length == 0) return null;
				var decoded = try helder.web.image.Image.decode(bytes) catch (_:Dynamic) null;
				if (decoded != null) return decoded.toBitmap();
				var text = bytes.toString();
				if (text.indexOf("<svg") >= 0) {
					var svg = try Svg.read(text) catch (_:Dynamic) null;
					if (svg != null && svg.width > 0 && svg.height > 0) return svg.render().toBitmap();
				}
				return null;
			}
			if (Std.isOfType(target, ImageData)) {
				var d:ImageData = cast target;
				return Bitmap.fromStraight(d.width, d.height, d.bytes);
			}
		}
		var src = resolveSource(v, false);
		if (src == null) return null;
		if (Std.isOfType(src, Image)) return (src : Image).bitmap;
		if (Std.isOfType(src, Canvas)) {
			var b = (src : Canvas).core.snapshot();
			return new Bitmap(b.width, b.height, b.pixels.sub(0, b.pixels.length));
		}
		return null;
	}

	static function cropBitmap(bm:Bitmap, sx:Int, sy:Int, sw:Int, sh:Int):Bitmap {
		var out = haxe.io.Bytes.alloc(sw * sh * 4);
		for (y in 0...sh) {
			var srcY = sy + y;
			if (srcY < 0 || srcY >= bm.height) continue;
			for (x in 0...sw) {
				var srcX = sx + x;
				if (srcX < 0 || srcX >= bm.width) continue;
				var si = (srcY * bm.width + srcX) * 4;
				var di = (y * sw + x) * 4;
				out.set(di, bm.pixels.get(si));
				out.set(di + 1, bm.pixels.get(si + 1));
				out.set(di + 2, bm.pixels.get(si + 2));
				out.set(di + 3, bm.pixels.get(si + 3));
			}
		}
		return new Bitmap(sw, sh, out);
	}
}
