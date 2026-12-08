package helder.web.image;

import helder.web.image.png.PngCore;
import helder.core.async.*;
import helder.web.image.*;
import hxmc.Buffer;
import helder.tools.test.Test;

// helder.web.image's PNGs decoded as GC-free jobs (ImageJobs: PngCore's)
// against the pixels tests/image/png-cases.mjs wrote, as ImageCheck checks
// PngDecoder's: natively and on wasm32-wasi (`bun run helder test
// helder/web/image --target host,wasm`).
function tests() {
	describe("ImageJobs", () -> {
		var dir = "tests/image/png";
		var names = [for (f in sys.FileSystem.readDirectory(dir)) if (StringTools.endsWith(f, ".png")) f.substr(0, f.length - 4)];
		names.sort(Reflect.compare);
		test("every case, through the job", async(() -> {
			assert(names.length >= 20, '${names.length} cases');
			for (n in names) {
				var file = sys.io.File.getBytes('$dir/$n.png'), want = sys.io.File.getBytes('$dir/$n.rgba');
				var p = ImageJobs.pixels(bufferOf(file));
				equals({w: p.width, h: p.height}, {w: 13, h: 11}, n);
				var got = p.rgba.getBytes(0, p.rgba.length);
				p.rgba.close();
				equals(got.toHex(), want.toHex(), n);
			}
		}));
		test("every case at once, on several workers (each thread's own tables)", async(() -> {
			var files = [for (n in names) sys.io.File.getBytes('$dir/$n.png')];
			var got = Async.scope(task -> Async.all([for (k in 0...3) for (f in files) task.async(_ -> {
				var p = ImageJobs.pixels(bufferOf(f));
				var b = p.rgba.getBytes(0, p.rgba.length);
				p.rgba.close();
				b.toHex();
			})]));
			for (k in 0...got.length)
				equals(got[k], sys.io.File.getBytes('$dir/${names[k % names.length]}.rgba').toHex(), names[k % names.length]);
		}));
		test("decode: an Image over the job's pixels", async(() -> {
			var file = sys.io.File.getBytes('$dir/${names[names.length - 1]}.png');
			var image = ImageJobs.decode(file);
			equals(image.pixels.toHex(), Image.decode(file).pixels.toHex());
			equals(image.source.type, "png");
		}));
		test("decode: its pixels dropped once uploaded, decoded again from the file", async(() -> {
			var file = sys.io.File.getBytes('$dir/${names[names.length - 1]}.png');
			var image = ImageJobs.decode(file), want = Image.decode(file).pixels.toHex();
			assert(image.hasPixels, "held");
			image.premultiplied(_ -> {});
			image.uploaded();
			assert(!image.hasPixels, "dropped");
			equals(image.pixels.toHex(), want);
		}));
		test("replace: another's held pixels moved into it", async(() -> {
			var file = sys.io.File.getBytes('$dir/${names[names.length - 1]}.png');
			var image = new Image(1, 1), other = ImageJobs.decode(file);
			image.replace(other);
			equals({w: image.width, h: image.height}, {w: 13, h: 11});
			equals(image.pixels.toHex(), Image.decode(file).pixels.toHex());
		}));
		slow("images never uploaded: their held pixels freed when collected", async(() -> {
			var file = sys.io.File.getBytes('$dir/${names[names.length - 1]}.png');
			for (i in 0...50)
				assert(ImageJobs.decode(file).hasPixels);
			hxmc.NativeGc.collect(true);
			hxmc.NativeGc.runFinalisers();
			equals(ImageJobs.decode(file).pixels.toHex(), Image.decode(file).pixels.toHex());
		}));
		test("a broken file: the job's error", async(() -> {
			// (the image data's first bytes after zlib's header garbled)
			var file = sys.io.File.getBytes('$dir/${names[0]}.png');
			var at = file.toString().indexOf("IDAT") + 6;
			for (i in 0...6)
				file.set(at + i, 0xFF);
			var e:helder.core.jobs.JobError = throwsAsync(() -> ImageJobs.pixels(bufferOf(file)));
			assert(e.code == PngCore.ERR_DATA || e.code == PngCore.ERR_SHORT, 'code ${e.code}');
			assert(StringTools.startsWith(e.message, "PngDecoder: "), e.message);
		}));
	});
}

// (a file's bytes in a Buffer, for the job)
private function bufferOf(b:haxe.io.Bytes):Buffer {
	var r = new Buffer(b.length);
	r.blitFromBytes(0, b, 0, b.length);
	return r;
}
