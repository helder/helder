package helder.web.image;

import haxe.io.Bytes;
import helder.core.Bitmap;
import helder.web.image.jpeg.JpegEncoder;
import helder.web.image.png.PngEncoder;
import helder.tools.test.Test;

// Direct-to-GPU premultiplied RGBA decoding and zero-copy Bitmap <-> Image handoff:
// opaque formats skip premultiplication, translucent formats premultiply in-place,
// and Image.ofBitmap passes premultiplied pixels directly to premultiplied() while
// lazily unpremultiplying on .pixels reads without mutating the source Bitmap.
function tests() {
	describe("Premultiply", () -> {
		test("decodeBitmap matches decode().toBitmap() for opaque and translucent PNGs", () -> {
			var w = 16, h = 16, rgba = Bytes.alloc(w * h * 4);
			for (i in 0...w * h) {
				var o = i * 4;
				rgba.set(o, (i * 17) & 255);
				rgba.set(o + 1, (i * 53 + 31) & 255);
				rgba.set(o + 2, (i * 97 + 7) & 255);
				// include a=0, a=255, and full range of intermediate alphas
				rgba.set(o + 3, i % 7 == 0 ? 0 : i % 5 == 0 ? 255 : (i * 13 + 1) & 255);
			}
			for (opaque in [true, false]) {
				var file = PngEncoder.encode(rgba, w, h, opaque, false);
				var direct = Image.decodeBitmap(file);
				var viaImage = Image.decode(file);
				var ref = Bitmap.fromStraight(w, h, viaImage.pixels);
				equals([direct.width, direct.height], [w, h]);
				equals(direct.pixels.toHex(), ref.pixels.toHex());
				equals(viaImage.toBitmap().pixels.toHex(), ref.pixels.toHex());
				// opaque PNGs pass their pixel buffer directly without copying on premultiplied()
				var sameBuf = false;
				viaImage.premultiplied(p -> sameBuf = (p == @:privateAccess viaImage.data));
				equals(sameBuf, opaque);
			}
		});

		test("decodeBitmap matches decode().toBitmap() for opaque JPEG with zero-copy upload", () -> {
			var w = 16, h = 16, rgba = Bytes.alloc(w * h * 4);
			for (y in 0...h) for (x in 0...w) {
				var o = (y * w + x) * 4;
				rgba.set(o, x * 16);
				rgba.set(o + 1, y * 16);
				rgba.set(o + 2, 128);
				rgba.set(o + 3, 255);
			}
			var file = JpegEncoder.encode(rgba, w, h, 90);
			var direct = Image.decodeBitmap(file);
			var viaImage = Image.decode(file);
			equals([direct.width, direct.height], [w, h]);
			equals(direct.pixels.toHex(), viaImage.toBitmap().pixels.toHex());
			var sameBuf = false;
			viaImage.premultiplied(p -> sameBuf = (p == @:privateAccess viaImage.data));
			equals(sameBuf, true);
		});

		test("Image.ofBitmap uploads premultiplied pixels directly and unpremultiplies lazily", () -> {
			var straight = Bytes.alloc(4 * 4);
			// pixel 0: fully transparent (non-zero RGB in straight should become 0 in premultiplied)
			straight.set(0, 200); straight.set(1, 100); straight.set(2, 50); straight.set(3, 0);
			// pixel 1: translucent
			straight.set(4, 200); straight.set(5, 100); straight.set(6, 50); straight.set(7, 128);
			// pixel 2: opaque
			straight.set(8, 12); straight.set(9, 34); straight.set(10, 56); straight.set(11, 255);
			// pixel 3: low alpha
			straight.set(12, 255); straight.set(13, 128); straight.set(14, 1); straight.set(15, 17);

			var bmp = Bitmap.fromStraight(2, 2, straight);
			var origHex = bmp.pixels.toHex();
			var img = Image.ofBitmap(bmp);

			// premultiplied() must hand back bmp.pixels directly (zero copy, zero re-premultiply)
			var sameBuf = false, preHex = "";
			img.premultiplied(p -> {
				sameBuf = (p == bmp.pixels);
				preHex = p.toHex();
			});
			equals(sameBuf, true);
			equals(preHex, origHex);
			equals(img.toBitmap().pixels.toHex(), origHex);

			// reading .pixels must lazily unpremultiply to match bmp.straight() without mutating bmp.pixels
			var read = img.pixels;
			equals(read.toHex(), bmp.straight().toHex());
			equals(bmp.pixels.toHex(), origHex);
			assert(read != bmp.pixels, "lazy unpremultiply must not mutate source Bitmap");
		});
	});
}
