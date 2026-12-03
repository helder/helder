package helder.web;

import haxe.io.Bytes;
import helder.core.async.Async;
import helder.core.async.Loop;
import helder.core.jobs.Jobs;
import helder.tools.test.Test;
import helder.web.Worker;
import hxmc.Buffer;

function tests() {
	describe("Worker", () -> {
		test("spawns with unique id, name, active tracking, and bidirectional postMessage", async(() -> {
			var received:Array<Dynamic> = [];
			var ranOnWorker = false;
			var w = Worker.spawn(scope -> {
				#if (target.threaded && hxmc.target != "wasm32-wasi")
				ranOnWorker = Jobs.onWorker();
				#end
				scope.onmessage = e -> {
					var msg:Dynamic = e.data;
					scope.postMessage({
						reply: msg.n * 2,
						workerName: scope.name,
						workerId: scope.id
					});
				};
			}, {name: "doubler"});

			assert(w.id > 0, "worker has positive id");
			equals(w.name, "doubler");
			assert(Worker.active().indexOf(w) >= 0, "worker listed in active()");

			var done = false;
			w.onmessage = e -> {
				received.push(e.data);
				if (received.length == 3) done = true;
			};

			// Mutate source object after postMessage to verify structured clone isolation.
			var first = {n: 1};
			w.postMessage(first);
			first.n = 999;
			w.postMessage({n: 2});
			w.postMessage({n: 3});

			var waited = 0;
			while (!done && waited++ < 200) Async.delay(0.005);

			equals(received.length, 3);
			equals(received[0].reply, 2);
			equals(received[1].reply, 4);
			equals(received[2].reply, 6);
			equals(received[0].workerName, "doubler");
			equals(received[0].workerId, w.id);
			#if (target.threaded && hxmc.target != "wasm32-wasi")
			if (Jobs.workers > 0) assert(ranOnWorker, "worker ran on jobs pool thread");
			#end

			w.terminate();
			assert(w.terminated, "worker marked terminated");
			assert(Worker.active().indexOf(w) < 0, "terminated worker removed from active()");
		}));

		test("structured clones cycles, Bytes, and transfers hxmc.Buffer", async(() -> {
			var gotBytes:Null<Bytes> = null;
			var gotBufLen = -1;
			var gotBufFirst = -1;
			var gotCycle = false;
			var done = false;

			var w = Worker.spawn(scope -> {
				scope.onmessage = e -> {
					var d:Dynamic = e.data;
					if (d.kind == "cycle") {
						var ok = d.node.self == d.node && d.node.label == "loop";
						var b:Bytes = d.bytes;
						scope.postMessage({kind: "cycle-reply", ok: ok, text: b.toString()});
					} else if (d.kind == "buf") {
						var buf:Buffer = d.buf;
						buf.set(0, 77);
						scope.postMessage({kind: "buf-reply", buf: buf}, [buf]);
					}
				};
			});

			w.addEventListener("message", e -> {
				var d:Dynamic = e.data;
				if (d.kind == "cycle-reply") {
					gotCycle = d.ok;
					gotBytes = Bytes.ofString(d.text);
				} else if (d.kind == "buf-reply") {
					var buf:Buffer = d.buf;
					gotBufLen = buf.length;
					gotBufFirst = buf.get(0);
					buf.close();
					done = true;
				}
			});

			var node:Dynamic = {label: "loop"};
			node.self = node;
			var srcBytes = Bytes.ofString("hello");
			w.postMessage({kind: "cycle", node: node, bytes: srcBytes});
			srcBytes.set(0, "X".code); // Mutate after postMessage; worker must see "hello".

			var buf = new Buffer(4);
			for (i in 0...4) buf.set(i, i + 10);
			w.postMessage({kind: "buf", buf: buf}, [buf]);
			assert(buf.closed, "transferred hxmc.Buffer detached on sender");

			var waited = 0;
			while (!done && waited++ < 200) Async.delay(0.005);

			assert(gotCycle, "cyclic object graph preserved across structured clone");
			equals(gotBytes != null ? gotBytes.toString() : "", "hello");
			equals(gotBufLen, 4);
			equals(gotBufFirst, 77);

			// DataCloneError on non-cloneable closure and duplicate transfer entry.
			var cloneFailed = false;
			try {
				w.postMessage(() -> 1);
			} catch (e:DataCloneError) {
				cloneFailed = true;
			}
			assert(cloneFailed, "non-cloneable function throws DataCloneError");

			var dup = new Buffer(2);
			var dupFailed = false;
			try {
				w.postMessage(dup, [dup, dup]);
			} catch (e:DataCloneError) {
				dupFailed = true;
			}
			dup.close();
			assert(dupFailed, "duplicate transfer entry throws DataCloneError");

			w.terminate();
		}));

		test("propagates startup and handler errors to onerror", async(() -> {
			var errors:Array<String> = [];
			var w1 = Worker.spawn(_ -> {
				throw "startup boom";
			});
			w1.onerror = e -> {
				errors.push(e.message);
				e.preventDefault();
			};

			var w2 = Worker.spawn(scope -> {
				scope.onmessage = _ -> {
					throw "handler boom";
				};
			});
			w2.addEventListener("error", e -> {
				errors.push((cast e : WorkerErrorEvent).message);
			});
			w2.postMessage("trigger");

			var waited = 0;
			while (errors.length < 2 && waited++ < 200) Async.delay(0.005);

			assert(errors.indexOf("startup boom") >= 0, "received startup error");
			assert(errors.indexOf("handler boom") >= 0, "received handler error");
			w1.terminate();
			w2.terminate();
		}));

		test("supports scope.close(), removeEventListener, and Jobs.workers = 0 fallback", async(() -> {
			var prev = Jobs.workers;
			Jobs.workers = 0;
			try {
				var count = 0;
				var listener = (e:WorkerMessageEvent) -> count++;
				var w = Worker.spawn(scope -> {
					scope.onmessage = e -> {
						scope.postMessage(e.data);
						scope.close();
					};
				});
				w.addEventListener("message", listener);
				w.removeEventListener("message", listener);

				var got:Null<String> = null;
				w.onmessage = e -> got = e.data;
				w.postMessage("ping");

				var waited = 0;
				while ((!w.terminated || got == null) && waited++ < 200) Async.delay(0.005);

				equals(got, "ping");
				equals(count, 0);
				assert(w.terminated, "scope.close() marks worker terminated");
				assert(Worker.active().indexOf(w) < 0, "closed worker removed from active()");
			} catch (e:Dynamic) {
				Jobs.workers = prev;
				throw e;
			}
			Jobs.workers = prev;
		}));

		test("decodes data URLs (plain and base64)", () -> {
			equals(Worker.decodeDataUrl("data:text/javascript,postMessage(1%20%2B%202)"), "postMessage(1 + 2)");
			equals(Worker.decodeDataUrl("data:text/javascript;base64,cG9zdE1lc3NhZ2UoNDIp"), "postMessage(42)");
			equals(Worker.decodeDataUrl("https://example.com/w.js"), null);
		});
	});
}
