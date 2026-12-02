// Canvas 2D through the DOM, as a page's script reaches it: a <canvas>
// found in the document, its context untyped and typed (one object), what
// it draws read back, Path2D, the wrong element's getContext a TypeError,
// a width set clearing it. (The page showing it: helder.engine.ui's Page tests;
// no page here, so it runs on wasm too, which has no fonts to lay out with.)
document.body.innerHTML = `<canvas id="c" width="20" height="10"></canvas><div id="d"></div>`;
const el: any = document.getElementById("c");
const ctx = el.getContext("2d");
console.log(el.getContext("2") === null, el.getContext("2d") === ctx, ctx.canvas === el, ctx instanceof CanvasRenderingContext2D);
ctx.fillStyle = "#ff0000";
ctx.fillRect(0, 0, 20, 10);
console.log(Array.from(ctx.getImageData(0, 0, 1, 1).data).join(","));
const typed = (document.getElementById("c") as HTMLCanvasElement).getContext("2d")!;
typed.fillStyle = "rgb(0 0 255)";
typed.fillRect(0, 0, 10, 10);
console.log(Array.from(typed.getImageData(0, 0, 1, 1).data).join(","), typed === ctx);
const p = new Path2D("M0 0 L20 0 L20 10 Z");
console.log(ctx.isPointInPath(p, 15, 2), ctx.isPointInPath(p, 2, 8), el.width, el.height);
try {
	(document.getElementById("d") as HTMLCanvasElement).getContext("2d");
} catch (e) {
	console.log((e as Error).name);
}
el.width = 30;
console.log(el.width, el.getAttribute("width"), Array.from(ctx.getImageData(0, 0, 1, 1).data).join(","));
