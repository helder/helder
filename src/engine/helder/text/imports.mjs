// The JavaScript side of helder.text in the browser, loaded by
// src/app/helder/os/browser.mjs: the imports of the module "hxmc_text"
// (src/engine/helder/text/WebFonts.hx). A browser gives a WebAssembly module no font
// files: run's option fonts lists the ones it may use (URLs, or
// ArrayBuffers), fetched before the module starts; SystemFonts adds them
// as its fonts.
export default async function text(host) {
	const fonts = [];
	for (const f of host.options.fonts ?? []) {
		const b = f instanceof ArrayBuffer ? f : await (await fetch(f)).arrayBuffer();
		fonts.push(new Uint8Array(b));
	}
	const faces = new Map();
	const hxmc_text = {
		font_count: () => fonts.length,
		font_size: (i) => fonts[i].length,
		// (into a span: its address and length; no more than the length)
		font_read: (i, p, n) => host.bytes(p, Math.min(n, fonts[i].length)).set(fonts[i].subarray(0, n)),
		// (a font the program added, or replaced: the page's FontFace too, so
		// its text fields are set in it by the family's name)
		font_face: (family, weight, italic, p, n) => {
			if (!globalThis.document?.fonts) return;
			const name = host.string(family), style = italic ? 'italic' : 'normal', key = `${name}|${weight}|${style}`;
			const old = faces.get(key);
			const face = new FontFace(name, host.bytes(p, n).slice(), { weight: String(weight), style });
			faces.set(key, face);
			if (face.status === 'error') return;
			document.fonts.add(face);
			if (old) document.fonts.delete(old);
		},
	};
	// (the program in a worker: the page's FontFace)
	if (host.page) hxmc_text.font_face = host.page.forward('hxmc_text', 'font_face', 'snnb');
	return { hxmc_text };
}

// the page half of a program in a worker: its fonts' faces
export const page = (host) => text({ ...host, options: { ...host.options, fonts: [] } });
