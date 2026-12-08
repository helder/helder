// Web Worker over Messages and isolated realms: classic and module scripts,
// structured clone + ArrayBuffer transfer, realm isolation, importScripts,
// onerror, id/name, terminate(), and self.close().
const log: string[] = [];

const helperUrl = "data:text/javascript,var MULT = 3;";
const classicScript = [
	`importScripts(${JSON.stringify(helperUrl)});`,
	"self.onmessage = function(e) {",
	"  if (e.data && e.data.kind === 'echo') {",
	"    postMessage({ val: e.data.n * MULT, name: self.name, win: typeof window, doc: typeof document });",
	"  } else if (e.data instanceof ArrayBuffer) {",
	"    var u = new Uint8Array(e.data);",
	"    u[0] = u[0] + 5;",
	"    postMessage(e.data, [e.data]);",
	"  } else if (e.data === 'fail') {",
	"    throw new Error('boom');",
	"  } else if (e.data === 'close') {",
	"    postMessage('bye');",
	"    close();",
	"  }",
	"};"
].join("\n");

const w = new Worker("data:text/javascript," + encodeURIComponent(classicScript), {name: "classic-one"});
const meta = w as unknown as {id: number; name: string};
log.push(`created ${meta.id > 0} ${meta.name} ${w instanceof Worker}`);

w.onerror = e => {
	log.push(`error ${e instanceof ErrorEvent} ${e.message}`);
	e.preventDefault();
	w.postMessage("close");
	w.postMessage("after-close");
};

w.onmessage = e => {
	if (e.data instanceof ArrayBuffer) {
		const view = new Uint8Array(e.data);
		log.push(`buf ${view.length} ${view[0]}`);
		w.postMessage("fail");
	} else if (typeof e.data === "object" && e.data !== null) {
		log.push(`echo ${e.data.val} ${e.data.name} ${e.data.win} ${e.data.doc}`);
	} else {
		log.push(`msg ${e.data}`);
		const modDep = "data:text/javascript," + encodeURIComponent("export const base = 100;");
		const modScript = `import { base } from ${JSON.stringify(modDep)}; self.addEventListener("message", e => self.postMessage(base + e.data));`;
		const mw = new Worker("data:text/javascript," + encodeURIComponent(modScript), {type: "module", name: "mod-one"});
		const mmeta = mw as unknown as {id: number; name: string};
		mw.addEventListener("message", me => {
			log.push(`mod ${me.data} ${mmeta.id > meta.id} ${mmeta.name}`);
			mw.terminate();
			mw.postMessage(1);
			setTimeout(() => console.log(log.join("\n")), 10);
		});
		mw.postMessage(23);
	}
};

const payload = {kind: "echo", n: 7};
w.postMessage(payload);
payload.n = 999;

const buf = new ArrayBuffer(4);
new Uint8Array(buf)[0] = 10;
w.postMessage(buf, [buf]);
log.push(`detached ${buf.byteLength}`);
