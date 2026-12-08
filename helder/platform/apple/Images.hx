package helder.platform.apple;

#if (hxmc.target == "macos-arm64" || hxmc.target == "macos-x86_64" || hxmc.target == "ios-arm64" || hxmc.target == "ios-sim-arm64" || (!hxmc.target && helder.os == "macos"))
import haxe.io.Bytes;
import helder.core.async.Errors;
import helder.platform.apple.objc.CGRect;
import helder.platform.apple.objc.Runtime;
import helder.web.image.ImageError;
import helder.web.image.ImageLimits;
import hxmc.unsafe.Arena;
import hxmc.unsafe.IoBuffer;
import hxmc.unsafe.Mem;
import hxmc.unsafe.Posix;
import hxmc.unsafe.Ptr;

// macOS / iOS native image decoding via ImageIO (CGImageSourceCreateWithData):
// hardware-accelerated AVIF (macOS 13+ / iOS 16+) and other OS-supported
// formats decoded directly to premultiplied sRGB RGBA8 with EXIF orientation
// applied. All CoreFoundation objects are released deterministically inside an
// autorelease pool so background/job threads never leak.
@:hxmc.unsafe(gc)
class Images {
	public static inline function available():Bool
		return #if (hxmc.target == "ios-arm64" || hxmc.target == "ios-sim-arm64") true #else hxmc.Platform.apple() == 0 #end;

	// Decodes `bytes` directly to premultiplied RGBA8 (sRGB, upright).
	public static function decodePremultiplied(bytes:Bytes):{width:Int, height:Int, rgba:Bytes} {
		if (!available()) throw ImageError.unsupported("Images: Apple ImageIO not available");
		var copy = IoBuffer.alloc(bytes.length);
		copy.view().blit(0, bytes, 0, bytes.length);
		var pool = Runtime.objc_autoreleasePoolPush();
		try {
			var out = decodePtr(copy.ptr, bytes.length);
			Runtime.objc_autoreleasePoolPop(pool);
			copy.free();
			return out;
		} catch (e:haxe.Exception) {
			Runtime.objc_autoreleasePoolPop(pool);
			copy.free();
			throw Errors.kept(e);
		}
	}

	static inline function constant(name:String):Ptr {
		var p:Ptr<Ptr> = cast Posix.dlsym(Ptr.ofI64(-2), Mem.cstr(name));
		return p.isNull() ? Ptr.nil() : p.value;
	}

	static inline function address(name:String):Ptr
		return Posix.dlsym(Ptr.ofI64(-2), Mem.cstr(name));

	static function decodePtr(file:Ptr, length:Int):{width:Int, height:Int, rgba:Bytes} {
		var made:Array<Ptr> = [];
		inline function keep(p:Ptr):Ptr {
			if (!p.isNull()) made.push(p);
			return p;
		}
		function release() {
			for (p in made) CF.CFRelease(p);
			made = [];
		}
		try {
			var data = keep(CF.CFDataCreateWithBytesNoCopy(Ptr.nil(), file, length, constant("kCFAllocatorNull")));
			var src = keep(IO.CGImageSourceCreateWithData(data, Ptr.nil()));
			if (src.isNull()) throw ImageError.unsupported("Images: not an image ImageIO reads");
			var props = keep(IO.CGImageSourceCopyPropertiesAtIndex(src, 0, Ptr.nil()));
			if (props.isNull()) throw ImageError.corrupt("Images: no image in it");
			function propInt(key:Ptr):Int {
				var v = CF.CFDictionaryGetValue(props, key);
				if (v.isNull()) return 0;
				return Arena.scopedValue(a -> {
					var n:Ptr<hxmc.I64> = cast a.alloc(8);
					// kCFNumberSInt64Type = 4
					CF.CFNumberGetValue(v, 4, n) ? n.value.toInt() : 0;
				});
			}
			var w = propInt(constant("kCGImagePropertyPixelWidth"));
			var h = propInt(constant("kCGImagePropertyPixelHeight"));
			if (w <= 0 || h <= 0) throw ImageError.corrupt("Images: no size");
			ImageLimits.check("Images", w, h, 4);
			var opts = keep(CF.CFDictionaryCreateMutable(Ptr.nil(), 0, address("kCFTypeDictionaryKeyCallBacks"), address("kCFTypeDictionaryValueCallBacks")));
			var yes = constant("kCFBooleanTrue");
			CF.CFDictionarySetValue(opts, constant("kCGImageSourceShouldCacheImmediately"), yes);
			var o = propInt(constant("kCGImagePropertyOrientation"));
			if (o > 1) {
				CF.CFDictionarySetValue(opts, constant("kCGImageSourceCreateThumbnailFromImageAlways"), yes);
				CF.CFDictionarySetValue(opts, constant("kCGImageSourceCreateThumbnailWithTransform"), yes);
				var side = Arena.scopedValue(a -> {
					var n:Ptr<hxmc.I64> = cast a.alloc(8);
					n.value = w > h ? w : h;
					CF.CFNumberCreate(Ptr.nil(), 4, n);
				});
				CF.CFDictionarySetValue(opts, constant("kCGImageSourceThumbnailMaxPixelSize"), keep(side));
			}
			var img = keep(o > 1 ? IO.CGImageSourceCreateThumbnailAtIndex(src, 0, opts) : IO.CGImageSourceCreateImageAtIndex(src, 0, opts));
			if (img.isNull()) throw ImageError.corrupt("Images: ImageIO cannot decode it");
			var pw = CG.CGImageGetWidth(img).toInt(), ph = CG.CGImageGetHeight(img).toInt();
			if (pw <= 0 || ph <= 0) throw ImageError.corrupt("Images: empty decoded image");
			ImageLimits.check("Images", pw, ph, 4);
			var n = pw * ph * 4;
			var pixels = IoBuffer.alloc(n);
			var space = keep(CG.CGColorSpaceCreateWithName(constant("kCGColorSpaceSRGB")));
			// kCGImageAlphaPremultipliedLast (1): premultiplied R G B A
			var ctx = keep(CG.CGBitmapContextCreate(pixels.ptr, pw, ph, 8, pw * 4, space, 1));
			if (ctx.isNull()) {
				pixels.free();
				throw ImageError.unsupported("Images: no bitmap context");
			}
			Arena.scoped(a -> {
				var r = a.make(CGRect);
				r.value.origin.x = 0;
				r.value.origin.y = 0;
				r.value.size.width = pw;
				r.value.size.height = ph;
				CG.CGContextDrawImage(ctx, r.value, img);
			});
			var rgba = Bytes.alloc(n);
			rgba.blit(0, pixels.view(), 0, n);
			pixels.free();
			release();
			return {width: pw, height: ph, rgba: rgba};
		} catch (e:haxe.Exception) {
			release();
			throw Errors.kept(e);
		}
	}
}

@:hxmc.c @:hxmc.lib("/System/Library/Frameworks/ImageIO.framework/ImageIO") private extern class IO {
	static function CGImageSourceCreateWithData(data:Ptr, options:Ptr):Ptr;
	static function CGImageSourceCopyPropertiesAtIndex(src:Ptr, index:hxmc.I64, options:Ptr):Ptr;
	static function CGImageSourceCreateImageAtIndex(src:Ptr, index:hxmc.I64, options:Ptr):Ptr;
	static function CGImageSourceCreateThumbnailAtIndex(src:Ptr, index:hxmc.I64, options:Ptr):Ptr;
}

@:hxmc.c @:hxmc.lib("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation") private extern class CF {
	static function CFRelease(o:Ptr):Void;
	static function CFDataCreateWithBytesNoCopy(alloc:Ptr, bytes:Ptr, length:hxmc.I64, deallocator:Ptr):Ptr;
	static function CFDictionaryGetValue(d:Ptr, key:Ptr):Ptr;
	static function CFDictionaryCreateMutable(alloc:Ptr, capacity:hxmc.I64, keys:Ptr, values:Ptr):Ptr;
	static function CFDictionarySetValue(d:Ptr, key:Ptr, value:Ptr):Void;
	static function CFNumberGetValue(n:Ptr, type:hxmc.I64, out:Ptr):Bool;
	static function CFNumberCreate(alloc:Ptr, type:hxmc.I64, value:Ptr):Ptr;
}

@:hxmc.c @:hxmc.lib("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics") private extern class CG {
	static function CGImageGetWidth(img:Ptr):hxmc.I64;
	static function CGImageGetHeight(img:Ptr):hxmc.I64;
	static function CGColorSpaceCreateWithName(name:Ptr):Ptr;
	static function CGBitmapContextCreate(data:Ptr, w:hxmc.I64, h:hxmc.I64, bits:hxmc.I64, stride:hxmc.I64, space:Ptr, info:Int):Ptr;
	static function CGContextDrawImage(ctx:Ptr, rect:CGRect, img:Ptr):Void;
}
#end
