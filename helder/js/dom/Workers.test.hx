package helder.js.dom;

import helder.js.Builtins;
import helder.js.Inspect;
import helder.js.Promises;
import helder.js.eval.Eval;
import helder.tools.test.Test;

function tests() {
	describe("Workers (JS/WebBind)", () -> {
		test("runs classic & module workers over Messages with isolated realms, transfer, importScripts, errors, and id/name", () -> {
			var prevHost = Promises.eventHost;
			Promises.eventHost = null;
			Workers.install();
			var prevFetch = Workers.fetch;
			Workers.fetch = url -> switch url {
				case "https://worker.test/helper.js":
					"var HELPER_MUL = 10;";
				case "https://worker.test/classic.js":
					"importScripts('./helper.js');\n"
					+ "self.onmessage = function(e) {\n"
					+ "  if (e.data === 'info') {\n"
					+ "    postMessage({ name: self.name, hasWindow: typeof window !== 'undefined', hasDoc: typeof document !== 'undefined', mul: HELPER_MUL, href: location.href });\n"
					+ "  } else if (e.data instanceof ArrayBuffer) {\n"
					+ "    var u = new Uint8Array(e.data);\n"
					+ "    u[0] = u[0] + 1;\n"
					+ "    postMessage(e.data, [e.data]);\n"
					+ "  } else if (e.data === 'boom') {\n"
					+ "    throw new Error('worker-crash');\n"
					+ "  } else if (e.data === 'bye') {\n"
					+ "    postMessage('closing');\n"
					+ "    close();\n"
					+ "  }\n"
					+ "};\n";
				case "https://worker.test/dep.mjs":
					"export const factor = 7;";
				case "https://worker.test/mod.mjs":
					"import { factor } from './dep.mjs';\n"
					+ "self.onmessage = (e) => { self.postMessage(e.data * factor); };\n";
				case _: null;
			};
			try {
				Eval.script("
					var __workerTestLog = [];
					var w = new Worker('https://worker.test/classic.js', { name: 'calc' });
					__workerTestLog.push('meta:' + (w.id > 0) + ':' + w.name + ':' + (w instanceof Worker) + ':' + (w instanceof EventTarget));
					w.onerror = function(e) {
						__workerTestLog.push('err:' + (e instanceof ErrorEvent) + ':' + e.message + ':' + e.filename);
						e.preventDefault();
						w.postMessage('bye');
						w.postMessage('ignored-after-close');
					};
					w.onmessage = function(e) {
						if (e.data instanceof ArrayBuffer) {
							var v = new Uint8Array(e.data);
							__workerTestLog.push('buf:' + v.length + ':' + v[0]);
							w.postMessage('boom');
						} else if (typeof e.data === 'object') {
							__workerTestLog.push('info:' + e.data.name + ':' + e.data.hasWindow + ':' + e.data.hasDoc + ':' + e.data.mul + ':' + e.data.href);
						} else {
							__workerTestLog.push('msg:' + e.data);
							var mw = new Worker('https://worker.test/mod.mjs', { type: 'module', name: 'modw' });
							mw.onmessage = function(me) {
								__workerTestLog.push('mod:' + me.data + ':' + (mw.id > w.id));
								mw.terminate();
							};
							mw.postMessage(6);
						}
					};
					w.postMessage('info');
					var ab = new ArrayBuffer(3);
					new Uint8Array(ab)[0] = 41;
					w.postMessage(ab, [ab]);
					__workerTestLog.push('detached:' + ab.byteLength);
				");
				Promises.runEventLoop();
				var log:String = Eval.run("__workerTestLog.join('|')");
				equals(log,
					"meta:true:calc:true:true|detached:0|info:calc:false:false:10:https://worker.test/classic.js|buf:3:42|err:true:Uncaught Error: worker-crash:https://worker.test/classic.js|msg:closing|mod:42:true");
				equals(Workers.active().length, 0);
			} catch (e:Dynamic) {
				Workers.fetch = prevFetch;
				Promises.eventHost = prevHost;
				throw e;
			}
			Workers.fetch = prevFetch;
			Promises.eventHost = prevHost;
		});

		test("Fetch & FileAPI integrate with ReadableStream (Blob.stream, Response.body, Request.body, clone, disturbed/locked)", () -> {
			Workers.install();
			Builtins.installFetch();
			Builtins.installFile();
			Builtins.installStreams();
			Builtins.installWebGlobals();
			@:privateAccess Builtins.publish();
			Eval.script("
				var __streamFetchResult = null;
				(async () => {
					var out = [];
					// 1. Blob.prototype.stream() + TextDecoderStream + CompressionStream/DecompressionStream
					var blob = new Blob(['hello streams!'], { type: 'text/plain' });
					var bStream = blob.stream();
					out.push('blobRS:' + (bStream instanceof ReadableStream));
					var tdReader = bStream.pipeThrough(new TextDecoderStream()).getReader();
					var decoded = '';
					while (true) {
						var step = await tdReader.read();
						if (step.done) break;
						decoded += step.value;
					}
					out.push('decoded:' + decoded);

					var compressed = blob.stream().pipeThrough(new CompressionStream('gzip'));
					var roundTrip = await new Response(compressed.pipeThrough(new DecompressionStream('gzip'))).text();
					out.push('gzip:' + roundTrip);

					// 2. Response.body null vs ReadableStream, reader marks bodyUsed, disturbed/locked rejects
					var emptyRes = new Response(null, { status: 204 });
					out.push('emptyBody:' + (emptyRes.body === null));

					var res = new Response('abc');
					out.push('resBody:' + (res.body instanceof ReadableStream) + ':' + res.bodyUsed);
					var reader = res.body.getReader();
					var chunk = await reader.read();
					out.push('read:' + chunk.done + ':' + new TextDecoder().decode(chunk.value) + ':' + res.bodyUsed);
					var done = await reader.read();
					out.push('done:' + done.done);
					var disturbedErr = '';
					try { await res.text(); } catch (e) { disturbedErr = e.name; }
					out.push('disturbed:' + disturbedErr);

					// 3. new Response(ReadableStream) + clone() teeing
					var src = new ReadableStream({
						start(c) {
							c.enqueue(new TextEncoder().encode('foo'));
							c.enqueue(new TextEncoder().encode('bar'));
							c.close();
						}
					});
					var r1 = new Response(src);
					var r2 = r1.clone();
					out.push('cloned:' + (await r1.text()) + '+' + (await r2.text()));

					// 4. Request with ReadableStream requires duplex: 'half' and supports clone()
					var noDuplexErr = '';
					try {
						new Request('https://example.test/up', { method: 'POST', body: new ReadableStream() });
					} catch (e) { noDuplexErr = e.name; }
					out.push('noDuplex:' + noDuplexErr);

					var reqStream = new ReadableStream({
						start(c) { c.enqueue(new TextEncoder().encode('payload')); c.close(); }
					});
					var req1 = new Request('https://example.test/up', { method: 'POST', body: reqStream, duplex: 'half' });
					var req2 = req1.clone();
					out.push('reqBody:' + (req1.body instanceof ReadableStream) + ':' + (await req1.text()) + '+' + (await req2.text()));

					// 5. Bad (non-Uint8Array) chunk rejects body consumption with TypeError
					var badRes = new Response(new ReadableStream({
						start(c) { c.enqueue('not-a-uint8array'); c.close(); }
					}));
					var badChunkErr = '';
					try { await badRes.text(); } catch (e) { badChunkErr = e.name; }
					out.push('badChunk:' + badChunkErr);

					__streamFetchResult = out.join('|');
				})();
			");
			Promises.runEventLoop();
			var res:String = Eval.run("__streamFetchResult");
			equals(res,
				"blobRS:true|decoded:hello streams!|gzip:hello streams!|emptyBody:true|resBody:true:false|read:false:abc:true|done:true|disturbed:TypeError|cloned:foobar+foobar|noDuplex:TypeError|reqBody:true:payload+payload|badChunk:TypeError");
		});

		test("WHATWG console namespace, formatting, assert, count, group, time, and table", () -> {
			Workers.install();
			var recorded:Array<String> = [];
			var prevConsole = Inspect.console;
			Inspect.console = (kind, args) -> {
				recorded.push(kind + ":" + Inspect.format(args));
			};
			try {
				Eval.script("
					var __consoleMeta = [
						Object.prototype.toString.call(console),
						Object.getPrototypeOf(console) === Object.prototype,
						typeof console.log,
						typeof console.info,
						typeof console.debug,
						typeof console.warn,
						typeof console.error,
						typeof console.trace,
						typeof console.dir,
						typeof console.dirxml,
						typeof console.table,
						typeof console.clear,
						typeof console.assert,
						typeof console.count,
						typeof console.countReset,
						typeof console.group,
						typeof console.groupCollapsed,
						typeof console.groupEnd,
						typeof console.time,
						typeof console.timeLog,
						typeof console.timeEnd
					].join(',');
					console.log('hi %s %d %i %f %%', 'world', '42', '3.9px', '1.5');
					console.log('sym %s %d %f', Symbol('s'), Symbol('n'), Symbol('f'));
					var tricky = { get x() { throw new Error('boom'); } };
					console.log('obj %o', tricky);
					console.assert(true, 'should not log');
					console.assert(false);
					console.assert(false, 'bad %d', 7);
					console.count('hits');
					console.count('hits');
					console.countReset('hits');
					console.count('hits');
					console.group('outer');
					console.log('inside');
					console.groupEnd();
					console.time('t1');
					console.timeLog('t1', 'mid');
					console.timeEnd('t1');
					console.table([{ a: 1 }, { a: 2 }]);
				");
				var meta:String = Eval.run("__consoleMeta");
				equals(meta, "[object console],true,function,function,function,function,function,function,function,function,function,function,function,function,function,function,function,function,function,function,function");
				equals(recorded[0], "log:hi world 42 3 1.5 %");
				equals(recorded[1], "log:sym Symbol(s) NaN NaN");
				equals(StringTools.startsWith(recorded[2], "log:obj "), true);
				equals(recorded[3], "assert:Assertion failed");
				equals(recorded[4], "assert:Assertion failed: bad 7");
				equals(recorded[5], "count:hits: 1");
				equals(recorded[6], "count:hits: 2");
				equals(recorded[7], "count:hits: 1");
				equals(recorded[8], "startGroup:outer");
				equals(recorded[9], "log:inside");
				equals(recorded[10], "endGroup:");
				equals(StringTools.startsWith(recorded[11], "log:t1: ") && StringTools.endsWith(recorded[11], "ms mid"), true);
				equals(StringTools.startsWith(recorded[12], "timeEnd:t1: ") && StringTools.endsWith(recorded[12], "ms"), true);
				equals(StringTools.startsWith(recorded[13], "table:"), true);
			} catch (e:Dynamic) {
				Inspect.console = prevConsole;
				throw e;
			}
			Inspect.console = prevConsole;
		});

		test("Workers (blob:, data:, WorkerLocation, WorkerNavigator, onerror cancellation, parse error) & Web Messaging (MessagePort, BroadcastChannel)", () -> {
			var prevHost = Promises.eventHost;
			Promises.eventHost = null;
			try {
				Workers.install();
				Builtins.installFile();
				Builtins.installWebUrl();
				@:privateAccess Builtins.publish();
				Eval.script("
				var __wmLog = [];
				// 1. data: URL worker with '+' preserved and WorkerLocation/WorkerNavigator checks
				var dw = new Worker('data:text/javascript,var x=\"a\";x+=\"b\";postMessage([x,location.protocol,typeof navigator.userAgent,navigator.onLine,navigator.hardwareConcurrency>0]);');
				dw.onmessage = function(e) {
					__wmLog.push('data:' + e.data.join(','));
					dw.terminate();
				};

				// 2. blob: URL worker with immediate URL.revokeObjectURL + self.onerror 5-arg cancellation
				var bUrl = URL.createObjectURL(new Blob([
					'self.onerror = function(msg, file, line, col, err) { postMessage(\"handled:\" + (err instanceof Error)); return true; };\\n' +
					'setTimeout(function() { throw new Error(\"inner\"); }, 0);\\n'
				]));
				var bw = new Worker(bUrl);
				URL.revokeObjectURL(bUrl);
				bw.onerror = function() { __wmLog.push('blob:UNEXPECTED_PARENT_ERR'); };
				bw.onmessage = function(e) {
					__wmLog.push('blob:' + e.data);
					bw.terminate();
				};

				// 3. Classic worker parse error dispatches plain Event (not ErrorEvent)
				var pw = new Worker('data:text/javascript,function( {');
				pw.onerror = function(e) {
					__wmLog.push('parse:' + (e.constructor === Event) + ':' + (e instanceof ErrorEvent));
				};

				// 4. MessagePort transferables, frozen cached MessageEvent.ports, closed port DataCloneError
				var c1 = new MessageChannel();
				var c2 = new MessageChannel();
				c1.port1.onmessage = function(e) {
					var frozen = Object.isFrozen(e.ports);
					var cached = e.ports === e.ports;
					e.ports[0].onmessage = function(e2) {
						__wmLog.push('port:' + frozen + ':' + cached + ':' + e2.data);
					};
					c2.port2.postMessage('via-transferred');
				};
				c1.port2.postMessage('handoff', [c2.port1]);
				var closedErr = '';
				var c3 = new MessageChannel();
				c3.port1.close();
				try { c1.port2.postMessage('x', [c3.port1]); } catch (e) { closedErr = e.name; }
				__wmLog.push('closedTransfer:' + closedErr);

				// 5. BroadcastChannel multi-recipient delivery & InvalidStateError after close
				var bc1 = new BroadcastChannel('room-1');
				var bc2 = new BroadcastChannel('room-1');
				var bc3 = new BroadcastChannel('room-2');
				bc1.onmessage = function() { __wmLog.push('bc:self-unexpected'); };
				bc2.onmessage = function(e) { __wmLog.push('bc:' + e.data + ':' + bc2.name); };
				bc3.onmessage = function() { __wmLog.push('bc:other-unexpected'); };
				bc1.postMessage('ping');
				bc1.close();
				var bcClosedErr = '';
				try { bc1.postMessage(Symbol('uncloneable')); } catch (e) { bcClosedErr = e.name; }
				__wmLog.push('bcClosed:' + bcClosedErr);
			");
				Promises.runEventLoop();
				var items:Array<String> = cast Eval.run("__wmLog.slice().sort().join('|')").split("|");
				equals(items.join("|"),
					"bc:ping:room-1|bcClosed:InvalidStateError|blob:handled:true|closedTransfer:DataCloneError|data:ab,data:,string,true,true|parse:true:false|port:true:true:via-transferred");
			} catch (e:Dynamic) {
				Promises.eventHost = prevHost;
				throw e;
			}
			Promises.eventHost = prevHost;
		});

		test("SharedWorker connects ports, reuses by (url, name), and rejects mismatched options", () -> {
			var prevHost = Promises.eventHost;
			var prevUrl = Dom.document != null ? Dom.document.url : null;
			Promises.eventHost = null;
			try {
				Workers.install();
				Builtins.installFile();
				Builtins.installWebUrl();
				@:privateAccess Builtins.publish();
				if (Dom.document != null) Dom.document.url = "https://example.test/page.html";
				Eval.script("
				var __swLog = [];
				var swCode = 'var count = 0; onconnect = function(e) { var p = e.ports[0]; count++; p.onmessage = function(ev) { p.postMessage(self.name + \":\" + count + \":\" + ev.data); }; p.postMessage(\"ready:\" + count); };';
				var swUrl = URL.createObjectURL(new Blob([swCode], { type: 'text/javascript' }));
				var sw1 = new SharedWorker(swUrl, 'alpha');
				var sw2 = new SharedWorker(swUrl, { name: 'alpha' });
				var sw3 = new SharedWorker(swUrl, 'beta');
				sw1.port.onmessage = function(e) {
					__swLog.push('1:' + e.data);
					if (e.data === 'ready:1') sw1.port.postMessage('hi');
				};
				sw2.port.onmessage = function(e) {
					__swLog.push('2:' + e.data);
				};
				sw3.port.onmessage = function(e) {
					__swLog.push('3:' + e.data);
				};
				sw1.port.start();
				sw2.port.start();
				sw3.port.start();
				// Different type for same (url, name) should fire error event
				var swBad = new SharedWorker(swUrl, { name: 'alpha', type: 'module' });
				swBad.onerror = function(e) { __swLog.push('bad:' + e.type); };
			");
				Promises.runEventLoop();
				var got:String = Eval.run("__swLog.slice().sort().join('|')");
				equals(got, "1:alpha:2:hi|1:ready:1|2:ready:2|3:ready:1|bad:error");
				for (w in Workers.active()) try w.terminate() catch (_:Dynamic) {}
			} catch (e:Dynamic) {
				if (Dom.document != null && prevUrl != null) Dom.document.url = prevUrl;
				Promises.eventHost = prevHost;
				throw e;
			}
			if (Dom.document != null && prevUrl != null) Dom.document.url = prevUrl;
			Promises.eventHost = prevHost;
		});
	});
}

