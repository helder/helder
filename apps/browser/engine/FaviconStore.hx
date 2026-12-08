package engine;

import haxe.crypto.Base64;
import haxe.io.Bytes;
import helder.core.async.Async;
import helder.web.image.png.PngEncoder;
import helder.web.storage.Storage;

using StringTools;

// Browser-process favicon fetcher, ICO/DIB decoder, and persistent cache.
// Normalizes website favicons (PNG, ICO, SVG, JPEG, WebP, GIF, inline data: URIs)
// into compact data:image/... URIs so chrome <img> tags render crisp real site icons
// across tabs, Bookmarks Desk, Settings, and Command Bar with zero layout blocking.
@:typescript
class FaviconStore {
	static inline var MAX_INLINE_BYTES = 131072; // 128 KB max raw icon payload
	static inline var MAX_DISK_CHARS = 49152; // 48 KB max persisted data URI

	static var store:Null<Storage> = null;
	static final cache = new Map<String, String>(); // host -> data:image/... URI ("" = checked, unavailable)
	static final inFlight = new Map<String, String>(); // host -> the page's own icon, asked for meanwhile ("": none)
	static final triedUrls = new Map<String, Bool>();
	static final listeners:Array<String->Void> = [];

	static function storage():Storage {
		if (store == null) store = Storage.open("helder-browser-favicons");
		return store;
	}

	static function normalizeHost(raw:String):String {
		if (raw == null) return "";
		var h = raw.trim().toLowerCase();
		if (h.startsWith("www.")) h = h.substr(4);
		return h;
	}

	static function isLocalHost(host:String):Bool {
		if (host == "" || host == "local") return true;
		var bare = host;
		var colon = bare.indexOf(":");
		if (colon >= 0) bare = bare.substr(0, colon);
		return bare == "localhost" || bare == "127.0.0.1" || bare == "::1" || bare.startsWith("127.");
	}

	static function notify(host:String):Void {
		for (cb in listeners.copy()) {
			try cb(host) catch (_:Dynamic) {}
		}
	}

	@:typescript public static function onChange(cb:String->Void):Void {
		listeners.push(cb);
	}

	@:typescript public static function get(host:String):Null<String> {
		var h = normalizeHost(host);
		if (h == "" || h == "local") return null;
		if (cache.exists(h)) {
			var v = cache.get(h);
			return (v != null && v != "") ? v : null;
		}
		if (!isLocalHost(h)) {
			try {
				var saved = storage().getItem("v1:" + h);
				if (saved != null && saved.startsWith("data:image/")) {
					cache.set(h, saved);
					return saved;
				}
			} catch (_:Dynamic) {}
		}
		return null;
	}

	@:typescript public static function request(host:String, ?iconUrl:String):Void {
		var h = normalizeHost(host);
		if (h == "" || h == "local") return;
		var explicit = iconUrl != null ? iconUrl.trim() : "";

		// Inline data: URI from <link rel="icon" href="data:image/...">
		if (explicit.startsWith("data:image/") && explicit.length <= MAX_INLINE_BYTES) {
			var prev = cache.get(h);
			if (prev != explicit) {
				save(h, explicit);
				notify(h);
			}
			return;
		}

		var existing = get(h);
		if (existing != null && explicit == "") return;
		if (explicit != "" && triedUrls.exists(h + "|" + explicit)) return;
		if (explicit == "" && cache.exists(h)) return;
		if (inFlight.exists(h)) {
			if (explicit != "") inFlight.set(h, explicit);
			return;
		}

		inFlight.set(h, "");
		if (explicit != "") triedUrls.set(h + "|" + explicit, true);

		Async.launch(_ -> {
			try {
				var candidates:Array<String> = [];
				if (explicit.startsWith("http://") || explicit.startsWith("https://")) {
					candidates.push(explicit);
				}
				if (existing == null) {
					var scheme = isLocalHost(h) ? "http://" : "https://";
					var fallback = scheme + h + "/favicon.ico";
					if (candidates.indexOf(fallback) < 0) candidates.push(fallback);
				}

				var found:Null<String> = null;
				for (u in candidates) {
					var res = SitePool.shared.network.fetchAsync(u, "Image", false);
					if (res != null && res.ok && res.bytes != null && res.bytes.length > 0 && res.bytes.length <= MAX_INLINE_BYTES) {
						found = toDataUri(res.bytes, res.ct);
						if (found != null) break;
					}
				}

				if (found != null) {
					var prev = cache.get(h);
					save(h, found);
					if (prev != found) notify(h);
				} else if (!cache.exists(h)) {
					cache.set(h, "");
				}
			} catch (_:Dynamic) {
				if (!cache.exists(h)) cache.set(h, "");
			}
			var next = inFlight.get(h);
			inFlight.remove(h);
			if (next != "") request(h, next);
		});
	}

	static function save(host:String, uri:String):Void {
		cache.set(host, uri);
		if (!isLocalHost(host) && uri.length <= MAX_DISK_CHARS) {
			try storage().setItem("v1:" + host, uri) catch (_:Dynamic) {}
		}
	}

	// ---- Format detection & ICO -> PNG normalization ----

	public static function toDataUri(bytes:Bytes, ct:String):Null<String> {
		if (bytes == null || bytes.length < 6) return null;
		var b0 = bytes.get(0), b1 = bytes.get(1), b2 = bytes.get(2), b3 = bytes.get(3);

		// PNG
		if (b0 == 0x89 && b1 == 0x50 && b2 == 0x4E && b3 == 0x47) {
			return "data:image/png;base64," + Base64.encode(bytes);
		}
		// ICO (00 00 01 00)
		if (b0 == 0x00 && b1 == 0x00 && b2 == 0x01 && b3 == 0x00) {
			var png = decodeIcoToPng(bytes);
			return png != null ? "data:image/png;base64," + Base64.encode(png) : null;
		}
		// JPEG
		if (b0 == 0xFF && b1 == 0xD8 && b2 == 0xFF) {
			return "data:image/jpeg;base64," + Base64.encode(bytes);
		}
		// GIF
		if (b0 == 0x47 && b1 == 0x49 && b2 == 0x46 && b3 == 0x38) {
			return "data:image/gif;base64," + Base64.encode(bytes);
		}
		// WebP (RIFF....WEBP)
		if (bytes.length >= 12 && b0 == 0x52 && b1 == 0x49 && b2 == 0x46 && b3 == 0x46
			&& bytes.get(8) == 0x57 && bytes.get(9) == 0x45 && bytes.get(10) == 0x42 && bytes.get(11) == 0x50) {
			return "data:image/webp;base64," + Base64.encode(bytes);
		}
		// SVG
		var lowerCt = ct != null ? ct.toLowerCase() : "";
		if (lowerCt.indexOf("svg") >= 0 || looksLikeSvg(bytes)) {
			return "data:image/svg+xml;base64," + Base64.encode(bytes);
		}
		return null;
	}

	static function looksLikeSvg(bytes:Bytes):Bool {
		var headLen = bytes.length < 256 ? bytes.length : 256;
		var s = bytes.getString(0, headLen).trim().toLowerCase();
		return s.startsWith("<svg") || (s.startsWith("<?xml") && s.indexOf("<svg") >= 0);
	}

	static inline function u16(b:Bytes, off:Int):Int {
		return b.get(off) | (b.get(off + 1) << 8);
	}

	static inline function u32(b:Bytes, off:Int):Int {
		return b.get(off) | (b.get(off + 1) << 8) | (b.get(off + 2) << 16) | (b.get(off + 3) << 24);
	}

	// Extracts the best icon frame from a Windows .ico container and returns PNG bytes.
	public static function decodeIcoToPng(ico:Bytes):Null<Bytes> {
		if (ico.length < 22) return null;
		var count = u16(ico, 4);
		if (count <= 0 || count > 64) return null;

		var bestScore = -1000000;
		var bestOff = 0;
		var bestSize = 0;
		var bestW = 0;
		var bestH = 0;

		for (i in 0...count) {
			var e = 6 + i * 16;
			if (e + 16 > ico.length) break;
			var w = ico.get(e);
			var h = ico.get(e + 1);
			if (w == 0) w = 256;
			if (h == 0) h = 256;
			var bpp = u16(ico, e + 6);
			var size = u32(ico, e + 8);
			var off = u32(ico, e + 12);
			if (off < 6 || size <= 0 || off + size > ico.length) continue;

			var isPng = size >= 8 && ico.get(off) == 0x89 && ico.get(off + 1) == 0x50 && ico.get(off + 2) == 0x4E && ico.get(off + 3) == 0x47;
			// Prefer 32x32 or 48x48 or 64x64 for crisp 2x Retina 15px display
			var targetDiff = Math.abs(w - 32);
			var score = 1000 - Std.int(targetDiff * 3) + (bpp >= 32 ? 80 : bpp) + (isPng ? 40 : 0);
			if (w < 16) score -= 200;
			if (score > bestScore) {
				bestScore = score;
				bestOff = off;
				bestSize = size;
				bestW = w;
				bestH = h;
			}
		}

		if (bestSize <= 0) return null;
		// PNG-in-ICO: return payload directly
		if (bestSize >= 8 && ico.get(bestOff) == 0x89 && ico.get(bestOff + 1) == 0x50 && ico.get(bestOff + 2) == 0x4E && ico.get(bestOff + 3) == 0x47) {
			return ico.sub(bestOff, bestSize);
		}
		// DIB BMP-in-ICO
		return decodeDibToPng(ico, bestOff, bestSize, bestW, bestH);
	}

	static function decodeDibToPng(buf:Bytes, off:Int, size:Int, entryW:Int, entryH:Int):Null<Bytes> {
		if (size < 40) return null;
		var hdrSize = u32(buf, off);
		if (hdrSize < 40 || off + hdrSize > buf.length) return null;
		var w = u32(buf, off + 4);
		var rawH = u32(buf, off + 8);
		var bpp = u16(buf, off + 14);
		var comp = u32(buf, off + 16);
		var colorsUsed = u32(buf, off + 32);
		if (comp != 0) return null; // uncompressed BI_RGB only
		if (w <= 0) w = entryW;
		var h = rawH > 0 ? Std.int(rawH / 2) : entryH;
		if (w <= 0 || h <= 0 || w > 256 || h > 256) return null;

		var paletteOff = off + hdrSize;
		var paletteColors = if (bpp <= 8) (colorsUsed > 0 ? colorsUsed : (1 << bpp)) else 0;
		var xorOff = paletteOff + paletteColors * 4;
		var rowStride = ((w * bpp + 31) >> 5) << 2;
		var maskStride = ((w + 31) >> 5) << 2;
		var maskOff = xorOff + rowStride * h;
		if (xorOff + rowStride * h > off + size) return null;
		var hasMask = maskOff + maskStride * h <= off + size;

		var rgba = Bytes.alloc(w * h * 4);
		var anyAlpha = false;
		if (bpp == 32) {
			for (y in 0...h) {
				var row = xorOff + y * rowStride;
				for (x in 0...w) {
					if (buf.get(row + x * 4 + 3) != 0) {
						anyAlpha = true;
						break;
					}
				}
				if (anyAlpha) break;
			}
		}

		for (y in 0...h) {
			var srcY = h - 1 - y; // BMP is bottom-up
			var srcRow = xorOff + srcY * rowStride;
			var mRow = maskOff + srcY * maskStride;
			for (x in 0...w) {
				var r = 0, g = 0, b = 0, a = 255;
				if (bpp == 32) {
					var p = srcRow + x * 4;
					b = buf.get(p);
					g = buf.get(p + 1);
					r = buf.get(p + 2);
					a = anyAlpha ? buf.get(p + 3) : 255;
				} else if (bpp == 24) {
					var p = srcRow + x * 3;
					b = buf.get(p);
					g = buf.get(p + 1);
					r = buf.get(p + 2);
				} else if (bpp == 8 || bpp == 4 || bpp == 1) {
					var idx = if (bpp == 8) buf.get(srcRow + x)
						else if (bpp == 4) ((buf.get(srcRow + (x >> 1)) >> ((x & 1) == 0 ? 4 : 0)) & 0xF)
						else ((buf.get(srcRow + (x >> 3)) >> (7 - (x & 7))) & 1);
					if (idx < paletteColors) {
						var pe = paletteOff + idx * 4;
						b = buf.get(pe);
						g = buf.get(pe + 1);
						r = buf.get(pe + 2);
					}
				} else {
					return null;
				}
				if (hasMask && !(bpp == 32 && anyAlpha)) {
					var bit = (buf.get(mRow + (x >> 3)) >> (7 - (x & 7))) & 1;
					if (bit == 1) a = 0;
				}
				var dst = (y * w + x) * 4;
				rgba.set(dst, r);
				rgba.set(dst + 1, g);
				rgba.set(dst + 2, b);
				rgba.set(dst + 3, a);
			}
		}

		return PngEncoder.encode(rgba, w, h, false, true);
	}
}
