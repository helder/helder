package helder.js.dom;

import helder.js.Promises;
import helder.js.eval.Eval;
import helder.js.eval.Scripts;
import helder.tools.test.Test;

private function run(script:String):String {
	Promises.eventHost = null;
	Scripts.load('<!doctype html><script>var log = []; (() => {\n$script\n})();</script>', "https://site.test/", _ -> null);
	Promises.runEventLoop();
	return Eval.run("log.join('|')");
}

function tests() {
	describe("OffscreenCanvas and toBlob", () -> {
		var host = null;
		beforeEach(() -> host = Promises.eventHost);
		afterEach(() -> {
			Promises.eventHost = host;
			Dom.adopt(new helder.engine.dom.DOMImplementation().createHTMLDocument());
		});

		test("OffscreenCanvas 2D drawing, resize, transferToImageBitmap and convertToBlob", () -> {
			equals(run("
				const oc = new OffscreenCanvas(20, 10);
				log.push(oc instanceof EventTarget, oc.width, oc.height);
				const ctx = oc.getContext('2d');
				log.push(ctx instanceof OffscreenCanvasRenderingContext2D, ctx instanceof CanvasRenderingContext2D, ctx.canvas === oc);
				ctx.fillStyle = '#0f0';
				ctx.fillRect(0, 0, 20, 10);
				const px = ctx.getImageData(5, 5, 1, 1).data;
				log.push(px[0], px[1], px[2], px[3]);
				const bmp = oc.transferToImageBitmap();
				log.push(bmp.width, bmp.height, ctx.getImageData(5, 5, 1, 1).data[3]);
				ctx.fillStyle = '#00f';
				ctx.fillRect(0, 0, 20, 10);
				oc.convertToBlob({type: 'image/png'}).then(b => log.push(b instanceof Blob, b.type, b.size > 0));
			"), "true|20|10|true|false|true|0|255|0|255|20|10|0|true|image/png|true");
		});

		test("OffscreenCanvas enforces non-negative dimensions and 0x0 errors", () -> {
			equals(run("
				let err1 = '';
				try { new OffscreenCanvas(-1, 5); } catch (e) { err1 = e.name; }
				const zero = new OffscreenCanvas(0, 0);
				let err2 = '';
				try { zero.transferToImageBitmap(); } catch (e) { err2 = e.name; }
				log.push(err1, zero.width, zero.height, err2);
				zero.convertToBlob().catch(e => log.push(e.name));
			"), "TypeError|0|0|InvalidStateError|IndexSizeError");
		});

		test("HTMLCanvasElement toBlob and transferControlToOffscreen", () -> {
			equals(run("
				const c = document.createElement('canvas');
				c.width = 8; c.height = 4;
				c.getContext('2d').fillRect(0, 0, 8, 4);
				c.toBlob(b => log.push('blob', b instanceof Blob, b.type, b.size > 0), 'image/png');
				const c2 = document.createElement('canvas');
				c2.width = 12; c2.height = 6;
				const oc = c2.transferControlToOffscreen();
				let dup = '';
				try { c2.transferControlToOffscreen(); } catch (e) { dup = e.name; }
				log.push(oc instanceof OffscreenCanvas, oc.width, oc.height, dup);
			"), "true|12|6|InvalidStateError|blob|true|image/png|true");
		});
	});
}
