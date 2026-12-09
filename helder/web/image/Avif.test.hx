package helder.web.image;

import haxe.crypto.Base64;
import haxe.io.Bytes;
import helder.tools.test.Test;

// AVIF detection (ISOBMFF ftyp avif/avis major & compatible brands), header
// size parsing (ispe), and native OS decoding via Image.decode() and
// Image.decodeBitmap().
function tests() {
	// 4x4 lossless opaque AVIF: TL red (255,0,0), TR green (0,255,0), BL blue (0,0,255), BR white (255,255,255)
	var opaqueAvif = Base64.decode(
		"AAAAIGZ0eXBhdmlmAAAAAGF2aWZtaWYxbWlhZk1BMUEAAADrbWV0YQAAAAAAAAAhaGRscgAAAAAAAAAAcGljdAAAAAAAAAAAAAAAAAAAAAAOcGl0bQAAAAAAAQAAAB5pbG9jAAAAAEQAAAEAAQAAAAEAAAETAAAANAAAAChpaW5mAAAAAAABAAAAGmluZmUCAAAAAAEAAGF2MDFDb2xvcgAAAABqaXBycAAAAEtpcGNvAAAAFGlzcGUAAAAAAAAABAAAAAQAAAAQcGl4aQAAAAADCAgIAAAADGF2MUOBIAAAAAAAE2NvbHJuY2x4AAEADQAAgAAAABdpcG1hAAAAAAAAAAEAAQQBAoMEAAAAPG1kYXQSAAoFOAR9gkAyKRAAAAATQ7y8XIxekAsDXDa/P72ttQ25Z0MFWCZSZWO3gvesNhSoIW2A"
	);
	// 4x4 lossless translucent AVIF: uniform RGBA (200, 100, 50, 128)
	var alphaAvif = Base64.decode(
		"AAAAIGZ0eXBhdmlmAAAAAGF2aWZtaWYxbWlhZk1BMUEAAAGGbWV0YQAAAAAAAAAhaGRscgAAAAAAAAAAcGljdAAAAAAAAAAAAAAAAAAAAAAOcGl0bQAAAAAAAQAAACxpbG9jAAAAAEQAAAIAAQAAAAEAAAG8AAAAHgACAAAAAQAAAa4AAAAOAAAAQmlpbmYAAAAAAAIAAAAaaW5mZQIAAAAAAQAAYXYwMUNvbG9yAAAAABppbmZlAgAAAAACAABhdjAxQWxwaGEAAAAAGmlyZWYAAAAAAAAADmF1eGwAAgABAAEAAADDaXBycAAAAJ1pcGNvAAAAFGlzcGUAAAAAAAAABAAAAAQAAAAQcGl4aQAAAAADCAgIAAAADGF2MUOBIAAAAAAAE2NvbHJuY2x4AAEADQAAgAAAAA5waXhpAAAAAAEIAAAADGF2MUOBABwAAAAAOGF1eEMAAAAAdXJuOm1wZWc6bXBlZ0I6Y2ljcDpzeXN0ZW1zOmF1eGlsaWFyeTphbHBoYQAAAAAeaXBtYQAAAAAAAAACAAEEAQKDBAACBAEFhgcAAAA0bWRhdBIACgUYBH2FQDIDEAAMEgAKBTgEfYJAMhMQAABGZ60c2A4aaQ7Wn62gGq1w"
	);

	describe("Avif", () -> {
		test("detects avif and avis in ISOBMFF ftyp major and compatible brands", () -> {
			equals(Image.typeOf(opaqueAvif), "avif");
			equals(AvifDecoder.is(opaqueAvif), true);
			equals(AvifDecoder.is(alphaAvif), true);

			// Synthetic ftyp with major brand mif1 and compatible brand avis
			var avis = Bytes.alloc(24);
			avis.set(3, 24);
			avis.blit(4, Bytes.ofString("ftyp"), 0, 4);
			avis.blit(8, Bytes.ofString("mif1"), 0, 4);
			avis.blit(16, Bytes.ofString("miaf"), 0, 4);
			avis.blit(20, Bytes.ofString("avis"), 0, 4);
			equals(AvifDecoder.is(avis), true);
			equals(Image.typeOf(avis), "avif");

			// Non-AVIF ISOBMFF (heic) is not misdetected as AVIF
			var heic = Bytes.alloc(20);
			heic.set(3, 20);
			heic.blit(4, Bytes.ofString("ftyp"), 0, 4);
			heic.blit(8, Bytes.ofString("heic"), 0, 4);
			heic.blit(16, Bytes.ofString("mif1"), 0, 4);
			equals(AvifDecoder.is(heic), false);
		});

		test("Image.size reads dimensions from AVIF ispe box", () -> {
			var s = Image.size(opaqueAvif);
			assert(s != null);
			equals(s.width, 4);
			equals(s.height, 4);
		});

		// (decoded by the OS's codecs: none on wasm)
		#if (hxmc.target != "wasm32-wasi")
		test("Image.decode and Image.decodeBitmap decode opaque 4x4 AVIF accurately", () -> {
			var img = Image.decode(opaqueAvif);
			equals(img.width, 4);
			equals(img.height, 4);
			equals(img.source.type, "avif");
			var px = img.pixels;
			inline function at(x:Int, y:Int, r:Int, g:Int, b:Int, a:Int) {
				var o = (y * 4 + x) * 4;
				assert(Math.abs(px.get(o) - r) <= 2, 'R at ($x,$y): ${px.get(o)} != $r');
				assert(Math.abs(px.get(o + 1) - g) <= 2, 'G at ($x,$y): ${px.get(o + 1)} != $g');
				assert(Math.abs(px.get(o + 2) - b) <= 2, 'B at ($x,$y): ${px.get(o + 2)} != $b');
				equals(px.get(o + 3), a);
			}
			at(0, 0, 255, 0, 0, 255);
			at(3, 0, 0, 255, 0, 255);
			at(0, 3, 0, 0, 255, 255);
			at(3, 3, 255, 255, 255, 255);

			var bmp = Image.decodeBitmap(opaqueAvif);
			equals(bmp.width, 4);
			equals(bmp.height, 4);
			equals(bmp.pixels.length, 4 * 4 * 4);
			for (i in 0...bmp.pixels.length)
				assert(Math.abs(bmp.pixels.get(i) - px.get(i)) <= 1);
		});

		test("Image.decode and Image.decodeBitmap preserve alpha in translucent 4x4 AVIF", () -> {
			var img = Image.decode(alphaAvif);
			equals(img.width, 4);
			equals(img.height, 4);
			var bmp = Image.decodeBitmap(alphaAvif);
			equals(bmp.width, 4);
			equals(bmp.height, 4);
			// Premultiplied expected: R ~ 200*128/255 = 100, G ~ 50, B ~ 25, A = 128
			assert(Math.abs(bmp.pixels.get(0) - 100) <= 3, 'preR=${bmp.pixels.get(0)}');
			assert(Math.abs(bmp.pixels.get(1) - 50) <= 3, 'preG=${bmp.pixels.get(1)}');
			assert(Math.abs(bmp.pixels.get(2) - 25) <= 3, 'preB=${bmp.pixels.get(2)}');
			assert(Math.abs(bmp.pixels.get(3) - 128) <= 2, 'preA=${bmp.pixels.get(3)}');

			// Straight pixels read from img.pixels should unpremultiply back to ~(200, 100, 50, 128)
			var px = img.pixels;
			assert(Math.abs(px.get(0) - 200) <= 4, 'straightR=${px.get(0)}');
			assert(Math.abs(px.get(1) - 100) <= 4, 'straightG=${px.get(1)}');
			assert(Math.abs(px.get(2) - 50) <= 4, 'straightB=${px.get(2)}');
			assert(Math.abs(px.get(3) - 128) <= 2, 'straightA=${px.get(3)}');
		});
		#end
	});
}
