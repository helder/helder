package helder.web.crypto;

import haxe.io.Bytes;

// Random bytes from the system's source, for keys (the Android debug key's
// scalar and its certificate's serial: helder.tools.pack.android.DebugKey):
// Windows' BCryptGenRandom (the system's preferred generator), WASI's
// random_get, Apple's arc4random_buf (a page asks for a UUID's bytes a thousand times: no file opened for
// each), elsewhere /dev/urandom (hxmc's static Linux runtime links no getrandom or getentropy). Never a weaker fallback: without a source it
// throws.
@:hxmc.unsafe(gc)
class Entropy {
	public static function bytes(n:Int):Bytes {
		#if (target.name == "hxmc")
		// (Platform.os() is the target's: the other branch is not compiled in)
		if (hxmc.Platform.os() == 2) {
			var out = Bytes.alloc(n);
			var ok = hxmc.unsafe.Arena.scopedValue(a -> {
				var p = a.alloc(n < 1 ? 1 : n, 1);
				// (BCRYPT_USE_SYSTEM_PREFERRED_RNG: no algorithm handle; STATUS_SUCCESS is 0)
				var r = Bcrypt.BCryptGenRandom(hxmc.unsafe.Ptr.nil(), p, n, 2);
				if (r == 0) hxmc.unsafe.BytesPtr.copyIn(out, 0, p, n);
				r == 0;
			});
			if (ok) return out;
			throw "no random source: BCryptGenRandom failed";
		}
		if (hxmc.Platform.os() == 1) {
			var out = Bytes.alloc(n);
			hxmc.unsafe.Arena.scoped(a -> {
				var p = a.alloc(n < 1 ? 1 : n, 1);
				Apple.arc4random_buf(p, n);
				hxmc.unsafe.BytesPtr.copyIn(out, 0, p, n);
			});
			return out;
		}
		#end
		#if (hxmc.target == "wasm32-wasi")
		// (WASI's random_get: the host's source, as hxmc.rt.Random seeds from)
		var out = Bytes.alloc(n);
		var ok = hxmc.unsafe.Arena.scopedValue(a -> {
			var p = a.alloc(n < 1 ? 1 : n, 1);
			var r = hxmc.rt.wasm.WasiApi.random_get(hxmc.rt.wasm.Wasi.a32(p), n);
			if (r == 0) hxmc.unsafe.BytesPtr.copyIn(out, 0, p, n);
			r == 0;
		});
		if (ok) return out;
		throw "no random source: WASI's random_get failed";
		#else
		var f = try sys.io.File.read("/dev/urandom", true) catch (_:Dynamic) throw "no random source: no /dev/urandom";
		var b = try f.read(n) catch (e:Dynamic) {
			f.close();
			throw "no random source: /dev/urandom: " + e;
		}
		f.close();
		if (b.length != n) throw "no random source: /dev/urandom gave " + b.length + " bytes";
		return b;
		#end
	}
}

#if (target.name == "hxmc")
// (@:hxmc.fast as hxmc's own declaration of it, hxmc.rt.Random's: one C function, one way)
@:hxmc.c @:hxmc.fast @:hxmc.lib("bcrypt") private extern class Bcrypt {
	static function BCryptGenRandom(alg:hxmc.unsafe.Ptr, buf:hxmc.unsafe.Ptr, n:Int, flags:Int):Int;
}

@:hxmc.c @:hxmc.fast private extern class Apple {
	static function arc4random_buf(buf:hxmc.unsafe.Ptr, n:haxe.Int64):Void;
}
#end
