package helder.web.streams;

import haxe.io.Bytes;
import helder.js.Builtins;
import helder.js.Promises;
import helder.js.eval.Eval;
import helder.tools.test.Test;
import helder.web.streams.Streams;

private function runJs(code:String):Dynamic {
	Builtins.init();
	Builtins.installAll();
	Builtins.installDom();
	Builtins.installStreams();
	var res = Eval.run(code);
	Promises.runEventLoop();
	return res;
}

private function runJsAsync(code:String):String {
	Builtins.init();
	Builtins.installAll();
	Builtins.installDom();
	Builtins.installStreams();
	Eval.script("
		var __streamTestResult = null;
		var __streamTestError = null;
		(async function() {
			try {
				__streamTestResult = await (async function() { " + code + " })();
			} catch (e) {
				__streamTestError = (e && e.name ? e.name + ': ' + e.message : String(e));
			}
		})();
	");
	Promises.runEventLoop();
	var err:Dynamic = Eval.run("__streamTestError");
	if (err != null) throw "JS async error: " + Std.string(err);
	var r:Dynamic = Eval.run("__streamTestResult");
	return Std.string(r);
}

function tests() {
	describe("StreamQueue (Haxe)", () -> {
		test("FIFO ordering, totalSize, compaction, and reset", () -> {
			var q = new StreamQueue<Int>();
			assert(q.isEmpty());
			equals(q.length, 0);
			equals(q.totalSize, 0.0);

			for (i in 0...200) q.enqueue(i, 2.5);
			equals(q.length, 200);
			equals(q.totalSize, 500.0);
			equals(q.peek(), 0);

			for (i in 0...150) equals(q.dequeue(), i);
			equals(q.length, 50);
			equals(q.totalSize, 125.0);
			equals(q.peek(), 150);

			for (i in 150...200) equals(q.dequeue(), i);
			assert(q.isEmpty());
			equals(q.totalSize, 0.0);

			q.enqueue(42, 3.0);
			q.reset();
			assert(q.isEmpty());
			equals(q.totalSize, 0.0);
		});
	});

	describe("Streams (Haxe neutral API)", () -> {
		test("ReadableStream, WritableStream, TransformStream, and Encoding streams", () -> {
			var idx = 0;
			var hi = String.fromCharCode(0xD83D);
			var lo = String.fromCharCode(0xDE00);
			var items = ["hello ", hi, lo, " world"];
			var rs = new ReadableStream<String>({
				pull: c -> {
					if (idx < items.length) c.enqueue(items[idx++]) else c.close();
				}
			});
			var out = rs.pipeThrough(new TextEncoderStream()).pipeThrough(new TextDecoderStream()).collect();
			equals(out.join(""), "hello " + hi + lo + " world");

			// Lone high surrogate at EOF -> U+FFFD
			var enc = new Encoding.Utf8StreamEncoder();
			equals(enc.encode(hi), null);
			equals(enc.encode(""), null);
			var flushed = enc.flush();
			assert(flushed != null);
			equals(flushed.length, 3);
			equals(flushed.get(0), 0xEF);
			equals(flushed.get(1), 0xBF);
			equals(flushed.get(2), 0xBD);
		});
	});

	describe("Streams (WHATWG JS/Eval)", () -> {
		test("Queuing strategies: CountQueuingStrategy & ByteLengthQueuingStrategy", () -> {
			var res = runJsAsync("
				const cs = new CountQueuingStrategy({ highWaterMark: 4 });
				const bs = new ByteLengthQueuingStrategy({ highWaterMark: 16 });
				let errs = [];
				try { new CountQueuingStrategy(); } catch (e) { errs.push(e.name); }
				try { new CountQueuingStrategy({}); } catch (e) { errs.push(e.name); }
				try { new ByteLengthQueuingStrategy(null); } catch (e) { errs.push(e.name); }
				try { new ReadableStream({}, { highWaterMark: -1 }); } catch (e) { errs.push(e.name); }
				try { new ReadableStream({}, { highWaterMark: NaN }); } catch (e) { errs.push(e.name); }
				const sameSizeFn = cs.size === new CountQueuingStrategy({ highWaterMark: 1 }).size;
				return [
					cs.highWaterMark,
					cs.size('anything'),
					bs.highWaterMark,
					bs.size(new Uint8Array(7)),
					sameSizeFn,
					errs.join(',')
				].join('|');
			");
			equals(res, "4|1|16|7|true|TypeError,TypeError,TypeError,RangeError,RangeError");
		});

		test("ReadableStream default: start, pull, cancel, backpressure, lock, error", () -> {
			var res = runJsAsync("
				let pulled = 0;
				let canceledReason = null;
				const rs = new ReadableStream({
					start(c) { c.enqueue('a'); },
					pull(c) {
						pulled++;
						if (pulled === 1) c.enqueue('b');
						else if (pulled === 2) { c.enqueue('c'); c.close(); }
					},
					cancel(r) { canceledReason = r; }
				});
				const r = rs.getReader();
				const locked1 = rs.locked;
				let lockErr = '';
				try { rs.getReader(); } catch (e) { lockErr = e.name; }
				const out = [];
				while (true) {
					const { value, done } = await r.read();
					if (done) break;
					out.push(value);
				}
				await r.closed;
				r.releaseLock();
				const locked2 = rs.locked;

				// Cancel test
				const rs2 = new ReadableStream({
					pull(c) { c.enqueue(1); },
					cancel(reason) { canceledReason = reason; }
				});
				await rs2.cancel('stop');

				// Error test
				const rs3 = new ReadableStream({
					start(c) { c.error(new Error('boom')); }
				});
				let readErr = '';
				try { await rs3.getReader().read(); } catch (e) { readErr = e.message; }

				return [out.join(','), locked1, lockErr, locked2, canceledReason, readErr].join('|');
			");
			equals(res, "a,b,c|true|TypeError|false|stop|boom");
		});

		test("ReadableStream byte streams & BYOB reader (enqueue, byobRequest, autoAllocate, min)", () -> {
			var res = runJsAsync("
				// 1. BYOB with respond()
				let step = 0;
				const bs1 = new ReadableStream({
					type: 'bytes',
					pull(c) {
						const req = c.byobRequest;
						if (step === 0) {
							req.view[0] = 10;
							req.view[1] = 20;
							req.view[2] = 30;
							req.respond(3);
							step++;
						} else if (step === 1) {
							req.view[0] = 40;
							req.view[1] = 50;
							req.respond(2);
							step++;
						} else {
							c.close();
							c.byobRequest.respond(0);
						}
					}
				});
				const br = bs1.getReader({ mode: 'byob' });
				const ab = new ArrayBuffer(4);
				const r1 = await br.read(new Uint8Array(ab));
				const detachedAfterRead = ab.byteLength === 0;
				const v1 = Array.from(r1.value).join(',');
				const r2 = await br.read(new Uint8Array(r1.value.buffer));
				const v2 = Array.from(r2.value).join(',');
				const r3 = await br.read(new Uint8Array(r2.value.buffer));

				// 2. Byte stream with enqueue() + BYOB read with min & Uint16Array
				let enqIdx = 0;
				const bs2 = new ReadableStream({
					type: 'bytes',
					pull(c) {
						if (enqIdx < 3) {
							c.enqueue(new Uint8Array([enqIdx * 2 + 1, enqIdx * 2 + 2]));
							enqIdx++;
						} else {
							c.close();
						}
					}
				});
				const br2 = bs2.getReader({ mode: 'byob' });
				const u16 = await br2.read(new Uint16Array(3), { min: 2 });

				// 3. autoAllocateChunkSize with default reader & respondWithNewView
				let autoPulls = 0;
				const bs3 = new ReadableStream({
					type: 'bytes',
					autoAllocateChunkSize: 4,
					pull(c) {
						if (autoPulls === 0) {
							const v = c.byobRequest.view;
							v[0] = 65; v[1] = 66;
							c.byobRequest.respond(2);
							autoPulls++;
						} else if (autoPulls === 1) {
							const nv = new Uint8Array(4);
							nv[0] = 67;
							c.byobRequest.respondWithNewView(new Uint8Array(nv.buffer, 0, 1));
							autoPulls++;
						} else {
							c.close();
						}
					}
				});
				const dr = bs3.getReader();
				const d1 = await dr.read();
				const d2 = await dr.read();
				const d3 = await dr.read();

				return [
					v1,
					detachedAfterRead,
					v2,
					r3.done + ':' + r3.value.byteLength,
					u16.value.constructor.name + ':' + u16.value.length + ':' + u16.value[0] + ',' + u16.value[1],
					Array.from(d1.value).join(',') + ':' + Array.from(d2.value).join(',') + ':' + d3.done
				].join('|');
			");
			equals(res, "10,20,30|true|40,50|true:0|Uint16Array:2:513,1027|65,66:67:true");
		});

		test("ReadableStream tee(), values() / async iteration, and ReadableStream.from()", () -> {
			var res = runJsAsync("
				// ReadableStream.from sync array & async generator
				const fromArr = ReadableStream.from([1, 2, 3]);
				const got1 = [];
				for await (const x of fromArr) got1.push(x);

				let retCalled = false;
				async function* gen() {
					try {
						yield 'x';
						yield 'y';
						yield 'z';
					} finally {
						retCalled = true;
					}
				}
				const fromGen = ReadableStream.from(gen());
				const got2 = [];
				for await (const x of fromGen) {
					got2.push(x);
					if (x === 'y') break;
				}

				// preventCancel: true leaves stream readable after early break
				const rsKeep = ReadableStream.from([10, 20, 30]);
				for await (const x of rsKeep.values({ preventCancel: true })) {
					if (x === 10) break;
				}
				const rest = [];
				for await (const x of rsKeep) rest.push(x);

				// tee()
				let teeCancel = null;
				const src = new ReadableStream({
					start(c) { c.enqueue('p'); c.enqueue('q'); c.close(); },
					cancel(r) { teeCancel = r; }
				});
				const [b1, b2] = src.tee();
				const a1 = [], a2 = [];
				for await (const x of b1) a1.push(x);
				for await (const x of b2) a2.push(x);

				// tee() cancel both branches passes [r1, r2]
				const src2 = new ReadableStream({
					pull() {},
					cancel(r) { teeCancel = r; }
				});
				const [t1, t2] = src2.tee();
				const p1 = t1.cancel('r1');
				const p2 = t2.cancel('r2');
				await Promise.all([p1, p2]);

				const sameIter = ReadableStream.prototype[Symbol.asyncIterator] === ReadableStream.prototype.values;
				return [
					got1.join(','),
					got2.join(',') + ':' + retCalled,
					rest.join(','),
					a1.join(',') + '=' + a2.join(','),
					Array.isArray(teeCancel) ? teeCancel.join(',') : String(teeCancel),
					sameIter
				].join('|');
			");
			equals(res, "1,2,3|x,y:true|20,30|p,q=p,q|r1,r2|true");
		});

		test("WritableStream: write, backpressure, close, abort, signal, controller.error", () -> {
			var res = runJsAsync("
				const written = [];
				let closed = false;
				const ws = new WritableStream({
					write(chunk) { written.push(chunk); },
					close() { closed = true; }
				}, new CountQueuingStrategy({ highWaterMark: 2 }));
				const w = ws.getWriter();
				const ds0 = w.desiredSize;
				await w.ready;
				const p1 = w.write('a');
				const p2 = w.write('b');
				const p3 = w.write('c');
				await Promise.all([p1, p2, p3]);
				await w.close();
				await w.closed;
				w.releaseLock();

				// Abort + controller.signal
				let sigAborted = false;
				let sigReason = null;
				let abortReason = null;
				const ws2 = new WritableStream({
					start(c) {
						c.signal.addEventListener('abort', () => {
							sigAborted = c.signal.aborted;
							sigReason = c.signal.reason;
						});
					},
					abort(r) { abortReason = r; }
				});
				await ws2.abort('cancel-now');

				// controller.error while write in-flight
				let errCaught = null;
				let ctrl = null;
				const ws3 = new WritableStream({
					start(c) { ctrl = c; },
					write() {
						return new Promise(res => queueMicrotask(() => {
							ctrl.error(new Error('sink-fail'));
							res();
						}));
					}
				});
				const w3 = ws3.getWriter();
				await w3.write(1);
				try { await w3.write(2); } catch (e) { errCaught = e.message; }

				return [written.join(','), closed, ds0, sigAborted, sigReason, abortReason, errCaught].join('|');
			");
			equals(res, "a,b,c|true|2|true|cancel-now|cancel-now|sink-fail");
		});

		test("TransformStream, pipeTo, pipeThrough, and AbortSignal cancellation", () -> {
			var res = runJsAsync("
				// Custom TransformStream with transform + flush
				const upper = new TransformStream({
					transform(chunk, ctrl) { ctrl.enqueue(chunk.toUpperCase()); },
					flush(ctrl) { ctrl.enqueue('!'); }
				});
				const out = [];
				const dest = new WritableStream({ write(c) { out.push(c); } });
				await ReadableStream.from(['hi', 'there']).pipeThrough(upper).pipeTo(dest);

				// Identity TransformStream
				const id = new TransformStream();
				const idOut = [];
				await ReadableStream.from([1, 2, 3]).pipeThrough(id).pipeTo(new WritableStream({ write(c) { idOut.push(c); } }));

				// pipeTo with AbortSignal
				const ac = new AbortController();
				let srcCanceled = false, dstAborted = false;
				let n = 0;
				const slowSrc = new ReadableStream({
					pull(c) {
						n++;
						if (n === 1) c.enqueue('first');
						else if (n === 2) {
							ac.abort('user-abort');
						}
					},
					cancel() { srcCanceled = true; }
				});
				const slowDst = new WritableStream({
					write() {},
					abort() { dstAborted = true; }
				});
				let pipeErr = null;
				try {
					await slowSrc.pipeTo(slowDst, { signal: ac.signal });
				} catch (e) {
					pipeErr = e;
				}

				// pipeTo with preventClose
				let closed2 = false;
				const d2 = new WritableStream({ close() { closed2 = true; } });
				await ReadableStream.from(['a']).pipeTo(d2, { preventClose: true });

				// TransformStream terminate()
				const tsTerm = new TransformStream({
					transform(chunk, ctrl) {
						if (chunk === 'stop') ctrl.terminate();
						else ctrl.enqueue(chunk);
					}
				});
				const wTerm = tsTerm.writable.getWriter();
				const rTerm = tsTerm.readable.getReader();
				const wP1 = wTerm.write('ok');
				const rV1 = await rTerm.read();
				await wP1;
				const wP2 = wTerm.write('stop');
				const rV2 = await rTerm.read();
				await wP2;
				let termWriteErr = '';
				try { await wTerm.write('after'); } catch (e) { termWriteErr = e.name; }

				return [
					out.join(','),
					idOut.join(','),
					pipeErr + ':' + srcCanceled + ':' + dstAborted,
					closed2,
					rV1.value + ':' + rV2.done + ':' + termWriteErr
				].join('|');
			");
			equals(res, "HI,THERE,!|1,2,3|user-abort:true:true|false|ok:true:TypeError");
		});

		test("TextEncoderStream & TextDecoderStream: split surrogates, multi-byte UTF-8, legacy encodings, fatal", () -> {
			var res = runJsAsync("
				// 1. TextEncoderStream with split surrogate pair & empty chunk between them
				const te = new TextEncoderStream();
				const chunks = [];
				await ReadableStream.from(['A', '\\uD83D', '', '\\uDE80', 'Z'])
					.pipeThrough(te)
					.pipeTo(new WritableStream({ write(c) { chunks.push(c); } }));
				// Concatenate bytes
				const total = chunks.reduce((s, c) => s + c.byteLength, 0);
				const joined = new Uint8Array(total);
				let off = 0;
				for (const c of chunks) { joined.set(c, off); off += c.byteLength; }

				// 2. Decode byte-by-byte through TextDecoderStream
				const byteChunks = Array.from(joined).map(b => new Uint8Array([b]));
				const decoded = [];
				await ReadableStream.from(byteChunks)
					.pipeThrough(new TextDecoderStream())
					.pipeTo(new WritableStream({ write(s) { decoded.push(s); } }));

				// 3. Lone trailing high surrogate in TextEncoderStream -> U+FFFD
				const loneOut = [];
				await ReadableStream.from(['ok\\uD83D'])
					.pipeThrough(new TextEncoderStream())
					.pipeThrough(new TextDecoderStream())
					.pipeTo(new WritableStream({ write(s) { loneOut.push(s); } }));

				// 4. Legacy encoding windows-1252 & UTF-8 BOM handling
				const w1252 = new TextDecoderStream('windows-1252');
				const w1252Out = [];
				await ReadableStream.from([new Uint8Array([0x80, 0xE9])])
					.pipeThrough(w1252)
					.pipeTo(new WritableStream({ write(s) { w1252Out.push(s); } }));

				// 5. fatal: true throws TypeError on invalid UTF-8
				let fatalErr = '';
				try {
					await ReadableStream.from([new Uint8Array([0xFF, 0xFE])])
						.pipeThrough(new TextDecoderStream('utf-8', { fatal: true }))
						.pipeTo(new WritableStream({}));
				} catch (e) {
					fatalErr = e.name;
				}

				// 6. Invalid label -> RangeError
				let labelErr = '';
				try { new TextDecoderStream('not-an-encoding'); } catch (e) { labelErr = e.name; }

				return [
					te.encoding,
					joined.byteLength,
					decoded.join(''),
					loneOut.join(''),
					w1252.encoding + ':' + w1252Out.join(''),
					fatalErr,
					labelErr
				].join('|');
			");
			var rocket = String.fromCharCode(0xD83D) + String.fromCharCode(0xDE80);
			equals(res, "utf-8|6|A" + rocket + "Z|ok\uFFFD|windows-1252:\u20AC\u00E9|TypeError|RangeError");
		});

		test("Standalone lazy installStreams() without DOM, TransformStream cancel, and TextDecoderStream ignoreBOM/DataView", () -> {
			Builtins.init();
			Builtins.installAll();
			Builtins.installStreams();
			Eval.script("
				var __streamStandaloneRes = null;
				var __streamStandaloneErr = null;
				(async function() {
					try {
						// WritableStream controller.signal works even without installDom()
						let sig = null;
						const ws = new WritableStream({ start(c) { sig = c.signal; } });
						const before = sig.aborted;
						await ws.abort('no-dom-abort');
						const after = sig.aborted + ':' + sig.reason;

						// TransformStream cancel callback
						let cancelReason = null;
						const ts = new TransformStream({ cancel(r) { cancelReason = r; } });
						await ts.readable.cancel('stop-please');

						// TextDecoderStream ignoreBOM + sliced DataView
						const bomBytes = new Uint8Array([0x00, 0xEF, 0xBB, 0xBF, 0x68, 0x69, 0x00]);
						const dv = new DataView(bomBytes.buffer, 1, 5);
						const stripOut = [];
						await ReadableStream.from([dv])
							.pipeThrough(new TextDecoderStream('utf-8', { ignoreBOM: false }))
							.pipeTo(new WritableStream({ write(s) { stripOut.push(s); } }));
						const keepOut = [];
						await ReadableStream.from([dv])
							.pipeThrough(new TextDecoderStream('utf-8', { ignoreBOM: true }))
							.pipeTo(new WritableStream({ write(s) { keepOut.push(s); } }));

						__streamStandaloneRes = [
							before,
							after,
							cancelReason,
							stripOut.join(''),
							keepOut.join('').charCodeAt(0) + ':' + keepOut.join('').slice(1)
						].join('|');
					} catch (e) {
						__streamStandaloneErr = (e && e.name ? e.name + ': ' + e.message : String(e));
					}
				})();
			");
			Promises.runEventLoop();
			var err:Dynamic = Eval.run("__streamStandaloneErr");
			if (err != null) throw "JS standalone error: " + Std.string(err);
			equals(Std.string(Eval.run("__streamStandaloneRes")), "false|true:no-dom-abort|stop-please|hi|65279:hi");
		});
	});
}
