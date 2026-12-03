package helder.js.dom;

import helder.js.Builtins;
import helder.js.Promises;
import helder.js.eval.Eval;
import helder.tools.test.Test;

function tests() {
	describe("Workers (JS/WebBind)", () -> {
		test("runs classic & module workers over Messages with isolated realms, transfer, importScripts, errors, and id/name", () -> {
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
				var out = Eval.script("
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
					"meta:true:calc:true:true|detached:0|info:calc:false:false:10:https://worker.test/classic.js|buf:3:42|err:true:worker-crash:https://worker.test/classic.js|msg:closing|mod:42:true");
				equals(Workers.active().length, 0);
			} catch (e:Dynamic) {
				Workers.fetch = prevFetch;
				throw e;
			}
			Workers.fetch = prevFetch;
		});
	});
}
