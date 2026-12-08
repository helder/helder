package helder.web.streams;

import haxe.io.Bytes;
import haxe.io.BytesBuffer;
import helder.core.compress.Deflate as CoreDeflate;
import helder.core.compress.Inflate as CoreInflate;
import helder.js.Builtins;
import helder.js.Promises;
import helder.js.eval.Eval;
import helder.tools.test.Test;
import helder.web.streams.Compression;
import helder.web.streams.Streams;

private function runJsAsync(code:String):String {
	Builtins.init();
	Builtins.installAll();
	Builtins.installDom();
	Builtins.installStreams();
	Eval.script("
		var __compTestResult = null;
		var __compTestError = null;
		(async function() {
			try {
				__compTestResult = await (async function() { " + code + " })();
			} catch (e) {
				__compTestError = (e && e.name ? e.name + ': ' + e.message : String(e));
			}
		})();
	");
	Promises.runEventLoop();
	var err:Dynamic = Eval.run("__compTestError");
	if (err != null) throw "JS async error: " + Std.string(err);
	var r:Dynamic = Eval.run("__compTestResult");
	return Std.string(r);
}

private function decompressByOneByte(fmt:CompressionFormat, compressed:Bytes):Bytes {
	var d = new Decompressor(fmt);
	var out = new BytesBuffer();
	for (i in 0...compressed.length) {
		var piece = d.write(compressed, i, 1);
		if (piece.length > 0) out.addBytes(piece, 0, piece.length);
	}
	var tail = d.finish();
	if (tail.length > 0) out.addBytes(tail, 0, tail.length);
	return out.getBytes();
}

private function bytesEqual(a:Bytes, b:Bytes):Bool {
	if (a.length != b.length) return false;
	for (i in 0...a.length) if (a.get(i) != b.get(i)) return false;
	return true;
}

function tests() {
	describe("Compression (Haxe streaming engine)", () -> {
		test("round-trips empty, small, large (>64KB), and binary data across gzip, deflate, deflate-raw", () -> {
			// Build a 100KB payload with both repeated runs and pseudo-random bytes to exercise sliding window wrap
			var big = Bytes.alloc(100000);
			var seed = 0x12345678;
			for (i in 0...big.length) {
				if ((i % 500) < 350) {
					big.set(i, (i % 13) + 65);
				} else {
					seed = (seed * 1103515245 + 12345) & 0x7FFFFFFF;
					big.set(i, (seed >>> 16) & 0xFF);
				}
			}

			var payloads = [
				Bytes.alloc(0),
				Bytes.ofString("Hello, Compression Streams!"),
				Bytes.ofString("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"),
				big
			];

			for (fmt in [Gzip, Deflate, DeflateRaw]) {
				for (p in payloads) {
					var compressed = Compression.compress(fmt, p);
					var decompressed = Compression.decompress(fmt, compressed);
					assert(bytesEqual(p, decompressed));

					// Also verify helder.core.compress.Inflate interop for deflate & deflate-raw
					if (fmt == Deflate || fmt == DeflateRaw) {
						var viaCore = CoreInflate.exact(compressed, p.length, fmt == Deflate);
						assert(bytesEqual(p, viaCore));
					}
				}
			}

			// Verify our Decompressor decodes helder.core.compress.Deflate output
			var sample = Bytes.ofString("The quick brown fox jumps over the lazy dog. ".substr(0) + "The quick brown fox jumps over the lazy dog.");
			assert(bytesEqual(Compression.decompress(Deflate, CoreDeflate.zlib(sample)), sample));
			assert(bytesEqual(Compression.decompress(DeflateRaw, CoreDeflate.raw(sample)), sample));
		});

		test("1-byte-at-a-time split-chunk decompression and multi-chunk compression", () -> {
			var text = "Streaming compression across many small chunks! " + [for (_ in 0...40) "chunk-data-0123456789 "].join("");
			var src = Bytes.ofString(text);

			for (fmt in [Gzip, Deflate, DeflateRaw]) {
				// Compress in small 17-byte chunks
				var comp = new Compressor(fmt);
				var compBuf = new BytesBuffer();
				var pos = 0;
				while (pos < src.length) {
					var len = src.length - pos < 17 ? src.length - pos : 17;
					var out = comp.write(src, pos, len);
					if (out.length > 0) compBuf.addBytes(out, 0, out.length);
					pos += len;
				}
				var end = comp.finish();
				if (end.length > 0) compBuf.addBytes(end, 0, end.length);
				var compressed = compBuf.getBytes();

				// Decompress 1 byte at a time
				var decoded = decompressByOneByte(fmt, compressed);
				assert(bytesEqual(decoded, src));
			}
		});

		test("decodes stored blocks and gzip optional header fields (FEXTRA, FNAME, FCOMMENT, FHCRC)", () -> {
			// Build a gzip stream with FEXTRA + FNAME + FCOMMENT + FHCRC and a stored DEFLATE block ("Hi!")
			var hdr = new BytesBuffer();
			hdr.addByte(0x1F);
			hdr.addByte(0x8B);
			hdr.addByte(0x08);
			hdr.addByte(0x1E); // FHCRC | FEXTRA | FNAME | FCOMMENT
			for (_ in 0...6) hdr.addByte(0x00);
			// FEXTRA: 3 bytes
			hdr.addByte(3);
			hdr.addByte(0);
			hdr.addByte(1);
			hdr.addByte(2);
			hdr.addByte(3);
			// FNAME: "test.txt\0"
			hdr.addString("test.txt");
			hdr.addByte(0);
			// FCOMMENT: "comment\0"
			hdr.addString("comment");
			hdr.addByte(0);
			var hdrBytes = hdr.getBytes();
			var hcrc = (Compression.crcUpdate(-1, hdrBytes, 0, hdrBytes.length) ^ -1) & 0xFFFF;

			var full = new BytesBuffer();
			full.addBytes(hdrBytes, 0, hdrBytes.length);
			full.addByte(hcrc & 0xFF);
			full.addByte((hcrc >>> 8) & 0xFF);
			// Stored block: BFINAL=1, BTYPE=00 -> 0x01, LEN=3, NLEN=0xFFFC, "Hi!"
			full.addByte(0x01);
			full.addByte(0x03);
			full.addByte(0x00);
			full.addByte(0xFC);
			full.addByte(0xFF);
			full.addString("Hi!");
			var payload = Bytes.ofString("Hi!");
			var crc = Compression.crcUpdate(-1, payload, 0, payload.length) ^ -1;
			full.addByte(crc & 0xFF);
			full.addByte((crc >>> 8) & 0xFF);
			full.addByte((crc >>> 16) & 0xFF);
			full.addByte((crc >>> 24) & 0xFF);
			full.addByte(3);
			full.addByte(0);
			full.addByte(0);
			full.addByte(0);

			var decoded = decompressByOneByte(Gzip, full.getBytes());
			equals(decoded.toString(), "Hi!");
		});

		test("decodes dynamic Huffman blocks (BTYPE=2 with >9-bit codes) whole and 1-byte-at-a-time", () -> {
			var expected = new BytesBuffer();
			var seed = 12345;
			for (_ in 0...600) {
				seed = ((seed * 1664525) + 1013904223) | 0;
				var u = seed < 0 ? (seed + 4294967296.0) : (seed * 1.0);
				expected.addByte(65 + Std.int(u % 4));
			}
			for (_ in 0...120) {
				seed = ((seed * 1664525) + 1013904223) | 0;
				var u = seed < 0 ? (seed + 4294967296.0) : (seed * 1.0);
				expected.addByte(70 + Std.int(u % 12));
			}
			for (i in 0...256) expected.addByte(i);
			var raw = expected.getBytes();

			var gzHex = "1f8b080000000000021305c10300c3860245d1d9b66ddb7aefbe25699bb4cdecedcfb66ddbb66d7b7fb66ddbe6390a56b082"
				+ "15ac60052b58c10a56b08215ac60052b58c10a56b08215ac60052b58c10a56b08215ac60052b58c10a56b08215ac60052b58"
				+ "c10a56b08215ac60052b58c10a56b08215ac60052b58c10a56b08215ac60052b58c10a56b08215ac60052b58c10a56b08215"
				+ "ac60052b58c10a56b08215ac60052b58c10a56b08215ac60052b58c10a56b08215ac60052b58c10a56b08215ac60052b58c1"
				+ "0a56b08215ac60052b58c10a56b08215ac60052b58c10a56b08215ac60052b58c10a56b08215ac60052b58c10a56b08215ac"
				+ "6005773bc3b2dbd665d1a90645a7eef5db61d96fab41bfa97addb62afb9d7a5034c3b2df54837ea72ebb6d5df6dbba57b4c3"
				+ "5eb71d0efa9de1a068ea5eb7a906456758769be1a0df0ccba233ec154dd52bdabad76faab2e85465d156836e53f7ba6d3d18"
				+ "61c491461e65d4d1461f63ccb1c61e67dcf1c69f60c289269e64d2c9269f62caa9a69e66dae9a69f61c699669e65d6d9669f"
				+ "63ceb9e69e67def9e65f60c185165e64d1c5165f62c9a5965e66d9e5965f41262b1665d5e9f6eaa63f18b62badbccaaaabad"
				+ "bec69a6badbdcebaebadbfc1ff36dc68e34d36dd6cf32db6dc6aeb6db6dd6efb1d76dc69e75d76dd6df73df6dc6bef7df6dd"
				+ "6fff030e3ce8e0430e3decf0238e3ceae8638e3deef8134e3ce9e4534e3dedf433ce3cebec73ce3deffc0b2ebce8e24b2ebd"
				+ "ecf22baebceaea6baebdeefa1b6ebce9e65b6ebdedf63beebcebee7beebdeffe071e7ce8ff0f3ff2e8638f3ff1e4534f3ff3"
				+ "ec73cfbff0e24b2fbff2ea6bafbff1e65b6fbff3ee7bef7ff0e1471f7ff2e9679f7ff1e5575f7ff3ed77dffff0e34f3ffff2"
				+ "eb6fbffff1e75f7ffff3ef7fe9ec8d5ed0030000";
			var gz = Bytes.ofHex(gzHex);
			equals((gz.get(10) >> 1) & 3, 2); // Confirm BTYPE=2 (dynamic Huffman)
			assert(bytesEqual(Compression.decompress(Gzip, gz), raw));
			assert(bytesEqual(decompressByOneByte(Gzip, gz), raw));
		});

		test("rejects unknown formats, truncated input, corrupt checksums, and trailing garbage", () -> {
			throws(() -> Compression.parseFormat("br"));
			throws(() -> Compression.parseFormat("GZIP"));
			throws(() -> Compression.parseFormat(""));

			var payload = Bytes.ofString("verify strict error checking for compression streams");
			for (fmt in [Gzip, Deflate, DeflateRaw]) {
				var compressed = Compression.compress(fmt, payload);

				// Every truncation length 0..compressed.length-1 must fail
				for (cut in 0...compressed.length) {
					var failed = false;
					try Compression.decompress(fmt, compressed.sub(0, cut)) catch (_:CompressionError) failed = true;
					assert(failed, 'expected failure on $fmt truncated at $cut');
				}

				// Trailing garbage byte in same chunk must fail
				var withExtra = Bytes.alloc(compressed.length + 1);
				withExtra.blit(0, compressed, 0, compressed.length);
				withExtra.set(compressed.length, 0x00);
				var extraFailed = false;
				try Compression.decompress(fmt, withExtra) catch (_:CompressionError) extraFailed = true;
				assert(extraFailed, 'expected failure on $fmt trailing garbage');

				// Trailing garbage in subsequent chunk must fail
				var d = new Decompressor(fmt);
				d.write(compressed);
				var nextChunkFailed = false;
				try d.write(Bytes.ofHex("00")) catch (_:CompressionError) nextChunkFailed = true;
				assert(nextChunkFailed, 'expected failure on $fmt trailing chunk');

				// Corrupt last byte (checksum for gzip/deflate)
				if (fmt != DeflateRaw) {
					var badCsum = compressed.sub(0, compressed.length);
					badCsum.set(badCsum.length - 1, badCsum.get(badCsum.length - 1) ^ 0xFF);
					var csumFailed = false;
					try Compression.decompress(fmt, badCsum) catch (_:CompressionError) csumFailed = true;
					assert(csumFailed, 'expected failure on $fmt corrupt checksum');
				}
			}
		});
	});

	describe("CompressionStream & DecompressionStream (JS/Eval)", () -> {
		test("constructor validation and full pipeline for gzip, deflate, deflate-raw, brotli", () -> {
			var res = runJsAsync("
				const ctorErrs = [];
				try { new CompressionStream(); } catch (e) { ctorErrs.push(e.name); }
				try { new CompressionStream('zstd'); } catch (e) { ctorErrs.push(e.name); }
				try { new CompressionStream('GZIP'); } catch (e) { ctorErrs.push(e.name); }
				try { new DecompressionStream('invalid'); } catch (e) { ctorErrs.push(e.name); }
				try { CompressionStream('gzip'); } catch (e) { ctorErrs.push(e.name); }

				const msg = 'Hello W3C Compression Streams! '.repeat(50);
				const results = [];
				for (const fmt of ['gzip', 'deflate', 'deflate-raw', 'brotli']) {
					const cs = new CompressionStream(fmt);
					const ds = new DecompressionStream(fmt);
					const out = [];
					await ReadableStream.from([msg])
						.pipeThrough(new TextEncoderStream())
						.pipeThrough(cs)
						.pipeThrough(ds)
						.pipeThrough(new TextDecoderStream())
						.pipeTo(new WritableStream({ write(s) { out.push(s); } }));
					results.push(out.join('') === msg);
				}

				// BufferSource variants: sub-slice Uint8Array, DataView, ArrayBuffer, empty chunk
				const full = new Uint8Array([0, 65, 66, 67, 68, 0]);
				const sub = full.subarray(1, 5); // 'ABCD'
				const dv = new DataView(full.buffer, 1, 4); // 'ABCD'
				const ab = new Uint8Array([69, 70]).buffer; // 'EF'
				const dec2 = [];
				await ReadableStream.from([new Uint8Array(0), sub, dv, ab])
					.pipeThrough(new CompressionStream('gzip'))
					.pipeThrough(new DecompressionStream('gzip'))
					.pipeThrough(new TextDecoderStream())
					.pipeTo(new WritableStream({ write(s) { dec2.push(s); } }));

				return [ctorErrs.join(','), results.join(','), dec2.join('')].join('|');
			");
			equals(res, "TypeError,TypeError,TypeError,TypeError,TypeError|true,true,true,true|ABCDABCDEF");
		});

		test("split-chunk decompression and error rejection on corrupt, truncated, trailing, and bad chunks", () -> {
			var res = runJsAsync("
				// Compress then feed 1 byte at a time to DecompressionStream
				const compressedChunks = [];
				await ReadableStream.from(['Split chunk test with UTF-8 \u2603!'])
					.pipeThrough(new TextEncoderStream())
					.pipeThrough(new CompressionStream('gzip'))
					.pipeTo(new WritableStream({ write(c) { compressedChunks.push(c); } }));
				const total = compressedChunks.reduce((s, c) => s + c.byteLength, 0);
				const all = new Uint8Array(total);
				let off = 0;
				for (const c of compressedChunks) { all.set(c, off); off += c.byteLength; }

				const oneByOne = Array.from(all).map(b => new Uint8Array([b]));
				const dec = [];
				await ReadableStream.from(oneByOne)
					.pipeThrough(new DecompressionStream('gzip'))
					.pipeThrough(new TextDecoderStream())
					.pipeTo(new WritableStream({ write(s) { dec.push(s); } }));

				// Corrupt input -> TypeError
				let corruptErr = '';
				try {
					await ReadableStream.from([new Uint8Array([0x1f, 0x8b, 0x08, 0x00, 0x99, 0x88])])
						.pipeThrough(new DecompressionStream('gzip'))
						.pipeTo(new WritableStream({}));
				} catch (e) { corruptErr = e.name; }

				// Trailing junk -> TypeError
				const withJunk = new Uint8Array(all.byteLength + 2);
				withJunk.set(all, 0);
				withJunk[all.byteLength] = 0xAA;
				withJunk[all.byteLength + 1] = 0xBB;
				let junkErr = '';
				try {
					await ReadableStream.from([withJunk])
						.pipeThrough(new DecompressionStream('gzip'))
						.pipeTo(new WritableStream({}));
				} catch (e) { junkErr = e.name; }

				// Non-BufferSource chunk -> TypeError
				let badChunkErr = '';
				try {
					await ReadableStream.from(['not-bytes'])
						.pipeThrough(new CompressionStream('deflate'))
						.pipeTo(new WritableStream({}));
				} catch (e) { badChunkErr = e.name; }

				// Empty stream to DecompressionStream -> TypeError
				let emptyErr = '';
				try {
					await ReadableStream.from([])
						.pipeThrough(new DecompressionStream('deflate-raw'))
						.pipeTo(new WritableStream({}));
				} catch (e) { emptyErr = e.name; }

				return [dec.join(''), corruptErr, junkErr, badChunkErr, emptyErr].join('|');
			");
			equals(res, "Split chunk test with UTF-8 \u2603!|TypeError|TypeError|TypeError|TypeError");
		});
	});
}
