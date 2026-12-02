// The restructure's rename (2026-12-02, the user's): helder's libraries in one
// top-level helder/ folder, each library a folder of its own, every Haxe
// package named by its library (helder.ui.Page -> helder.engine.ui.Page,
// helder.asset.Asset -> helder.app.asset.Asset), one class path (the
// checkout's: package.json's haxe.classPath ["."]). Files moved with git mv,
// then every text file's names and paths rewritten from one table:
//
//   a package that is its library already keeps its name: helder.gfx,
//   helder.pdf, helder.scene, helder.platform.<target>
//   helder.typescript.js and helder.native are helder.js
//   scene's other packages are scene's: helder.scene.physics, .sprite, .parallel
//   core's lone classes at its top: helder.core.Bitmap, helder.core.Color
//   pdf's canvas.doc is helder.pdf.doc
//   the rest: helder.<package> in library <lib> -> helder.<lib>.<package>
//
// Re-run it on work made before the rename (a branch, a stash applied, a
// tag checked out): it reads the tree as it is, so it maps what that work
// adds too, then the build says what is left. It runs in a checkout from
// before the rename (the table is made from the old tree's folders): copy
// this file there first.
//
//   node rename.mjs [--dry]
//   node rename.mjs --map            the table, printed
//   node rename.mjs --files a b ...  only these files' text, the tree left as it is (a program outside
//                                    the checkout: its imports and helder.* names)
import { execFileSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";

const args = process.argv.slice(2);
const dry = args.includes("--dry");
const only = args.includes("--files") ? args.slice(args.indexOf("--files") + 1) : null;
const repo = process.cwd();

// the libraries' roots before the rename, by library
const ROOTS = {
	"src/core": "core", "src/web": "web", "src/gfx": "gfx", "src/engine": "engine", "src/app": "app", "src/pdf": "pdf", "src/js": "js",
	"src/platform/apple": "platform/apple", "src/platform/windows": "platform/windows", "src/platform/linux": "platform/linux",
	"src/platform/android": "platform/android", "src/platform/web": "platform/web", "src/platform/headless": "platform/headless",
	"scene": "scene", "tools": "tools",
};

// an old package's (dotted, below helder) new one, in library lib
function newPackage(lib, pkg) {
	const parts = pkg.split(".");
	if (lib.startsWith("platform/")) return pkg; // platform.apple...: already its library's
	if (lib === "js") {
		if (pkg === "typescript" || pkg === "native") return "js";
		if (pkg.startsWith("typescript.js")) return "js" + pkg.slice("typescript.js".length);
		if (pkg.startsWith("native.")) return "js." + pkg.slice("native.".length);
		if (pkg.startsWith("typescript.")) return "js." + pkg.slice("typescript.".length);
	}
	if (lib === "pdf" && (pkg === "canvas.doc" || pkg.startsWith("canvas.doc."))) return "pdf.doc" + pkg.slice("canvas.doc".length);
	if (parts[0] === lib) return pkg; // gfx, pdf, scene
	if (lib === "scene") return "scene." + pkg;
	return lib + "." + pkg;
}

// a module's (dotted, below helder) new one: core's lone classes at its top
function newModule(lib, pkg, name) {
	if (lib === "core" && pkg === "canvas" && name === "Bitmap") return "core.Bitmap";
	if (lib === "core" && pkg === "gfx" && name === "Color") return "core.Color";
	return newPackage(lib, pkg) + "." + name;
}

const exists = (p) => fs.existsSync(path.join(repo, p));
const walk = (dir, out = []) => {
	for (const n of fs.readdirSync(path.join(repo, dir), { withFileTypes: true })) {
		const p = path.posix.join(dir, n.name);
		if (n.isDirectory()) walk(p, out); else out.push(p);
	}
	return out;
};

// ---- the table: every file under each root's helder/, its new path; the modules' names
const moves = []; // [old path, new path]
const modules = new Map(); // old dotted module (helder.x.Y) -> new
const packages = new Map(); // old dotted package -> its new ones, their modules counted (two where a package is split)
for (const [root, lib] of Object.entries(ROOTS)) {
	if (!exists(root)) continue;
	const base = path.posix.join(root, "helder");
	if (exists(base)) for (const f of walk(base)) {
		const rel = f.slice(base.length + 1); // ui/box/BoxTree.hx
		const dir = path.posix.dirname(rel) === "." ? "" : path.posix.dirname(rel);
		const pkg = dir.split("/").join(".");
		let target;
		if (f.endsWith(".hx")) {
			const name = path.posix.basename(rel).replace(/\.hx$/, "");
			const stem = name.replace(/\.test$/, "");
			const nm = newModule(lib, pkg, stem);
			const newPkg = nm.slice(0, nm.lastIndexOf("."));
			target = path.posix.join("helder", newPkg.split(".").join("/"), path.posix.basename(rel));
			if (!name.endsWith(".test")) modules.set(`helder.${pkg}.${name}`, `helder.${nm}`);
			if (!packages.has(`helder.${pkg}`)) packages.set(`helder.${pkg}`, new Map());
			const counts = packages.get(`helder.${pkg}`);
			counts.set(`helder.${newPkg}`, (counts.get(`helder.${newPkg}`) ?? 0) + 1);
		} else {
			// (a non-Haxe file: with its directory's package; helder/typescript's own files at js's top)
			const newPkg = dir === "" ? lib.split("/").join(".") : newPackage(lib, pkg);
			target = path.posix.join("helder", newPkg.split(".").join("/"), path.posix.basename(rel));
		}
		moves.push([f, target]);
	}
	// (the root's own files, beside its helder/: index.ts, library.json, index.helder...)
	for (const n of fs.readdirSync(path.join(repo, root), { withFileTypes: true }))
		if (n.isFile()) moves.push([path.posix.join(root, n.name), path.posix.join("helder", lib, n.name)]);
}

// two files moved to one place: the root's and its package's (gfx's index.ts, scene's...): the root's merged in
const seen = new Map();
const merges = [];
for (const m of moves) {
	if (seen.has(m[1])) { merges.push([m[0], m[1]]); m[1] = null; } else seen.set(m[1], m[0]);
}

if (args.includes("--map")) {
	for (const [o, n] of [...modules].sort()) console.log(`${o} -> ${n}`);
	process.exit(0);
}

// ---- paths: an old file's or directory's new one (longest first)
const dirMap = new Map();
for (const [o, n] of moves) if (n) {
	let od = path.posix.dirname(o), nd = path.posix.dirname(n);
	// (a file's directory, then its parents while they keep their names: src/engine/helder/ui/box ->
	// helder/engine/ui/box, then ui; never a parent whose name changes, src/js/helder/typescript -> helder)
	for (let first = true; od !== "." && nd !== "." && !dirMap.has(od); first = false) {
		if (!first && path.posix.basename(od) !== path.posix.basename(nd)) break;
		dirMap.set(od, nd);
		od = path.posix.dirname(od);
		nd = path.posix.dirname(nd);
	}
}
for (const [root, lib] of Object.entries(ROOTS)) { dirMap.set(root, path.posix.join("helder", lib)); dirMap.set(root + "/helder", path.posix.join("helder", lib)); }
const fileMap = new Map(moves.filter((m) => m[1]).map((m) => [m[0], m[1]]));
for (const [o, n] of merges) fileMap.set(o, n);
function newPath(p) {
	if (fileMap.has(p)) return fileMap.get(p);
	let best = null;
	for (const [o, n] of dirMap) if ((p === o || p.startsWith(o + "/")) && (!best || o.length > best[0].length)) best = [o, n];
	return best ? best[1] + p.slice(best[0].length) : null;
}

// ---- the moves
const git = (...a) => execFileSync("git", a, { cwd: repo, stdio: ["ignore", "pipe", "inherit"] }).toString();
if (!only && !dry) {
	for (const [o, n] of moves) {
		if (!n) continue;
		fs.mkdirSync(path.join(repo, path.posix.dirname(n)), { recursive: true });
		const tracked = execFileSync("git", ["ls-files", "--error-unmatch", o], { cwd: repo, stdio: ["ignore", "pipe", "ignore"] }).toString().length > 0;
		if (tracked) git("mv", o, n); else fs.renameSync(path.join(repo, o), path.join(repo, n));
	}
	for (const [o, n] of merges) {
		const text = fs.readFileSync(path.join(repo, o), "utf8");
		fs.appendFileSync(path.join(repo, n), "\n// (the library's root's own index, merged by the rename)\n" + text);
		git("rm", "-q", o);
	}
	for (const root of Object.keys(ROOTS)) if (exists(root)) fs.rmSync(path.join(repo, root), { recursive: true, force: true });
	if (exists("src") && fs.readdirSync(path.join(repo, "src")).length === 0) fs.rmSync(path.join(repo, "src"), { recursive: true });
}

// ---- the text: every tracked text file (or the ones given)
const TEXT = /\.(hx|helder|ts|tsx|mts|js|mjs|cjs|json|md|hxml|sh|yml|yaml|css|html|txt|toml|xml|plist|gradle|kt|java|swift|m|c|h|cpp|py)$|(^|\/)(Makefile|Dockerfile)$/;
const files = only ?? git("ls-files").split("\n").filter((f) => f && TEXT.test(f) && f !== "tests/restructure/rename.mjs" && exists(f));

// (marks the passes leave in a file's text for a moment: private-use characters, none in the tree's text)
const MARK = "\uF8F0", DROP = "\uF8F1";
const esc = (s) => s.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
// (dotted names, longest first: a module, then a package; the underscore forms hxmc's symbols have)
const names = [];
for (const [o, n] of modules) names.push([o, n]);
const split = new Map();
// (a split package's halves, the one with the most modules first: what a name alone in prose most likely means)
for (const [o, counts] of packages) {
	const list = [...counts].sort((a, b) => b[1] - a[1]).map(([n]) => n);
	if (list.length === 1) names.push([o, list[0]]); else split.set(o, list);
}
// (helder/typescript's and helder/native's own package names, as code names them: helder.js; the define helder.typescript kept, isDefine)
for (const o of ["helder.typescript", "helder.native"]) if (!names.some((x) => x[0] === o)) names.push([o, "helder.js"]);
names.sort((a, b) => b[0].length - a[0].length);
// (after a string's escape too: '\t\thelder.test.Runner')
const dotted = new RegExp("(?:(?<![A-Za-z0-9_])|(?<=\\\\[tnr]))helder(?:\\.[A-Za-z_][A-Za-z0-9_]*)+", "g");
const table = new Map(names);
function rename(full, lib) {
	// (the longest known prefix of a dotted name: a module, or a package, then the rest kept; a split
	// package's alone, the half in the naming file's library (lib: helder.engine...), else its first)
	const parts = full.split(".");
	for (let k = parts.length; k >= 2; k--) {
		const head = parts.slice(0, k).join(".");
		const rest = k < parts.length ? "." + parts.slice(k).join(".") : "";
		if (table.has(head)) return table.get(head) + rest;
		if (split.has(head)) {
			const list = split.get(head);
			return (list.find((n) => lib && (n === lib || n.startsWith(lib + "."))) ?? list[0]) + rest;
		}
	}
	return null;
}
const symbols = new Map(names.map(([o, n]) => [o.split(".").join("_"), n.split(".").join("_")]));
// (a split package's too, helder_canvas_LinearGradient: its half as a dotted name's, by the file's library)
const splitSymbols = new Map([...split.keys()].map((o) => [o.split(".").join("_"), o]));
const symbolKeys = [...symbols.keys(), ...splitSymbols.keys()].sort((a, b) => b.length - a.length);
const symbolRe = new RegExp("\\b(" + symbolKeys.map(esc).join("|") + ")(?=_|\\b)", "g");

// TypeScript's module specifiers (package.json's exports): never paths of the tree
const specifiers = new Set(["helder/core", "helder/web", "helder/gfx", "helder/engine", "helder/app", "helder/pdf", "helder/js", "helder/js/platform", "helder/scene", "helder/test"]);
// (a path in text: src/<root>/..., scene/..., tools/..., or helder/<old package path>/... that the old tree has)
const pathRe = /(?<![A-Za-z0-9_@.-])((?:\.\.\/)*(?:src\/[A-Za-z0-9_/.-]+|scene\/[A-Za-z0-9_/.-]*|tools\/[A-Za-z0-9_/.-]*|helder\/[A-Za-z0-9_/.-]+))/g;
const oldRoots = Object.keys(ROOTS);
function renamePath(p, context) {
	const up = p.match(/^(?:\.\.\/)*/)[0], bare = p.slice(up.length);
	if (specifiers.has(bare.replace(/\/$/, ""))) return p;
	let n = newPath(bare.replace(/\/$/, ""));
	if (n == null && bare.startsWith("helder/")) {
		// (a package-relative path: helder/ui/box/..., as one of the old roots had it)
		for (const r of oldRoots) {
			const candidate = path.posix.join(r, bare.replace(/\/$/, ""));
			if (exists(candidate) || [...fileMap.keys()].some((k) => k === candidate || k.startsWith(candidate + "/"))) {
				n = newPath(candidate);
				break;
			}
		}
	}
	if (n == null) return p;
	return up + n + (bare.endsWith("/") ? "/" : "");
}

// Compiler defines, every helder.* one the tree had (#if, -D, defined(...),
// name=): kept where they are used as defines (after -D, in #if, given a
// value, a string of their own). Elsewhere they are packages and are renamed
// (import, @:allow, prose: "helder.os's windows").
const DEFINES = new Set([
	"helder.android.classes",
	"helder.apple.frameworks",
	"helder.asset.keep",
	"helder.asset.out",
	"helder.debugdraw",
	"helder.declarations",
	"helder.declarations.out",
	"helder.fullscreen",
	"helder.gfx.shaders",
	"helder.headless",
	"helder.ios.usage",
	"helder.links",
	"helder.literals",
	"helder.markup",
	"helder.name",
	"helder.os",
	"helder.parallel.print",
	"helder.phases",
	"helder.play.license",
	"helder.release",
	"helder.root",
	"helder.scenarios",
	"helder.scene.out",
	"helder.soft",
	"helder.soft.exact",
	"helder.soft.print",
	"helder.soft.reference",
	"helder.src",
	"helder.text.engine",
	"helder.text.smoothing",
	"helder.typescript",
	"helder.typescript.deps",
	"helder.ui"
]);
function isDefine(name, all, offset) {
	if (!DEFINES.has(name)) return false;
	const lineStart = all.lastIndexOf("\n", offset - 1) + 1;
	const line = all.slice(lineStart, all.indexOf("\n", offset) < 0 ? all.length : all.indexOf("\n", offset));
	const before = all.slice(lineStart, offset);
	if (/^\s*(import|using|package)\b/.test(line) || /@:(allow|access)\([^)]*$/.test(before)) return false;
	// (a define where it is one: after -D, in #if, given a value, or a string of its own ("helder.os"); prose
	// naming the package, "helder.os's windows", renamed)
	const after = all.slice(offset + name.length);
	return /(-D\s*|#(?:else)?if\b[^\n]*)$/.test(before) || /^\s*[=!]/.test(after) || /["'`]$/.test(before) && /^["'`](?!\w)/.test(after);
}

const report = [];
let changed = 0;
for (const f of files) {
	const file = path.resolve(repo, f);
	let text = fs.readFileSync(file, "utf8");
	if (text.includes(MARK)) throw new Error(`${f}: has rename.mjs's mark`);
	const before = text;
	const isHx = f.endsWith(".hx");
	// (a Haxe file's own package, as its new path says)
	if (isHx) {
		const pk = path.posix.dirname(f).split("/");
		const at = pk.indexOf("helder");
		if (at >= 0) text = text.replace(/^package\s+helder(\.[\w.]*)?\s*;/m, `package ${pk.slice(at).join(".")};`);
	}
	// (a split package's wildcard import, @:allow or @:access: each of its new packages)
	// (new names behind a mark the passes below don't read: helder.gfx is an old name and a new one)
	const mark = (n) => n.replace(/^helder/, MARK);
	for (const [o, list] of split) {
		text = text.replace(new RegExp("^(\\s*)import\\s+" + esc(o) + "\\.\\*\\s*;", "gm"), (_, sp) => list.map((n) => `${sp}import ${mark(n)}.*;`).join("\n"));
		text = text.replace(new RegExp("(@:(?:allow|access)\\()" + esc(o) + "(\\))", "g"), (_, a, b) => list.map((n) => a + mark(n) + b).join(" "));
	}
	// (the file's library, as its new path has it: helder/engine/... -> helder.engine)
	const lib = f.startsWith("helder/") ? "helder." + (f.split("/")[1] === "platform" ? "platform." + f.split("/")[2] : f.split("/")[1]) : null;
	text = text.replace(dotted, (m, offset, all) => isDefine(m, all, offset) ? m : rename(m, lib) ?? m);
	// (a name in a regular expression, its dots escaped: /^helder\.dev: /)
	text = text.replace(/(?<![\w.])helder((?:\\\.[a-z][A-Za-z0-9_]*)+)/g, (m, rest) => {
		const n = rename("helder" + rest.split("\\.").join("."), lib);
		return n == null ? m : n.split(".").join("\\.");
	});
	// (a package as an array of its names: ["helder", "css", "themes", name], its leading run of lower-case ones)
	text = text.replace(/\[(\s*)"helder"((?:\s*,\s*"[a-z][A-Za-z0-9_]*")*)/g, (m, sp, rest) => {
		const names = [...rest.matchAll(/"([a-z][A-Za-z0-9_]*)"/g)].map((x) => x[1]);
		if (names.length === 0) return m;
		const n = rename(["helder", ...names].join("."), lib);
		return n == null ? m : "[" + sp + n.split(".").map((x) => JSON.stringify(x)).join(", ");
	});
	text = text.replace(symbolRe, (m) => symbols.get(m) ?? (splitSymbols.has(m) ? rename(splitSymbols.get(m), lib).split(".").join("_") : m));
	text = text.replace(pathRe, (m, p, offset, all) => {
		// (a TypeScript import's specifier: a package's or a relative one, not the tree's)
		const before = all.slice(Math.max(0, offset - 12), offset);
		if (/(from\s*|import\s*\(|require\s*\()["']$/.test(before)) return m;
		// (a project's own src/ under another folder: bin/cli/project/src/app/Hello.hx)
		if (p.startsWith("src/") && /[A-Za-z0-9_-]\/$/.test(before)) return m;
		// (a Haxe string's interpolated variable: '$src/helder')
		if (/\$$/.test(before)) return m;
		return renamePath(p);
	});
	text = text.replaceAll(MARK, "helder");
	// (a split package named alone elsewhere: reported)
	for (const [o] of split) if (new RegExp("\\b" + esc(o) + "\\b(?!\\.)").test(text)) report.push(`${f}: names ${o}, split into ${split.get(o).join(", ")}`);
	if (text !== before) {
		changed++;
		if (!dry) fs.writeFileSync(file, text);
	}
}

// ---- relative imports between files that moved (TypeScript's and JavaScript's)
if (!only) {
	const rel = /(\b(?:from|import|require)\s*\(?\s*["']|\/\/\/\s*<reference\s+path=["'])(\.{1,2}\/[^"']+)(["'])/g;
	const inverse = new Map(moves.filter((m) => m[1]).map(([o, n]) => [n, o]));
	const MERGED = "\n// (the library's root's own index, merged by the rename)\n";
	const mergedFrom = new Map(merges.map(([o, n]) => [n, o]));
	for (const f of files) {
		if (!/\.(ts|tsx|mts|js|mjs|cjs)$/.test(f)) continue;
		const now = fileMap.get(f) ?? f;
		const file = path.join(repo, now);
		if (!fs.existsSync(file)) continue;
		const before = fs.readFileSync(file, "utf8");
		if (before.includes(DROP)) throw new Error(`${now}: has rename.mjs's mark`);
		// (a merged file's parts, each from where it was)
		const at = mergedFrom.has(now) ? before.indexOf(MERGED) : -1;
		const parts = at < 0 ? [[before, inverse.get(now) ?? now]] : [[before.slice(0, at), inverse.get(now) ?? now], [before.slice(at), mergedFrom.get(now)]];
		const text = parts.map(([t, was]) => t.replace(rel, (m, a, spec, z, offset, all) => {
			const comment = /^\s*(\/\/|\*)/.test(all.slice(all.lastIndexOf("\n", offset) + 1, offset));
			const target = path.posix.normalize(path.posix.join(path.posix.dirname(was), spec));
			let moved = null;
			for (const ext of ["", ".ts", ".tsx", ".d.ts", ".mjs", ".js", "/index.ts"]) {
				const t = target + ext;
				if (fileMap.has(t)) { moved = fileMap.get(t).slice(0, fileMap.get(t).length - ext.length); break; }
			}
			if (moved == null && fileMap.has(target)) moved = fileMap.get(target);
			if (moved == null) {
				const d = newPath(target);
				if (d == null || d === target) {
					// (unmoved target, from a moved file: the same target, from its new place)
					if (now === was) return m;
					moved = target;
				} else moved = d;
			}
			let r = path.posix.relative(path.posix.dirname(now), moved);
			if (!r.startsWith(".")) r = "./" + r;
			// (the file itself now, the root's index re-exporting its package's: dropped below)
			if (moved.replace(/\.(ts|tsx|mjs|js)$/, "") === now.replace(/\.(ts|tsx|mjs|js)$/, "")) return comment ? m : DROP;
			return a + r + z;
		}).split("\n").filter((l) => !l.includes(DROP)).join("\n")).join("");
		if (text !== before) {
			changed++;
			if (!dry) fs.writeFileSync(file, text);
		}
	}
}

// ---- a split package's halves: each file of one importing what it names of the other (they were one
// package: what it named it named without an import), helder.core's lone classes where their packages had them
if (!dry) {
	const SIBLINGS = {
		"helder/engine/css": ["helder/core/css"], "helder/core/css": ["helder/engine/css"],
		"helder/engine/canvas": ["helder/core", "helder/pdf/doc"], "helder/pdf/doc": ["helder/engine/canvas", "helder/core"],
		"helder/gfx": ["helder/core"], "helder/engine/ui": ["helder/app/ui"], "helder/app/ui": ["helder/engine/ui"],
		"helder/app/dev": ["helder/tools/dev"], "helder/tools/dev": ["helder/app/dev"],
		"helder/core/compiler": ["helder/tools/compiler"], "helder/tools/compiler": ["helder/core/compiler"],
		"helder/web/media": ["helder/engine/media"], "helder/engine/media": ["helder/web/media"],
	};
	const LONE = new Set(["Bitmap", "Color"]);
	const declared = (dir) => {
		const out = new Map();
		if (!exists(dir)) return out;
		for (const f of fs.readdirSync(path.join(repo, dir))) {
			if (!f.endsWith(".hx") || f.endsWith(".test.hx")) continue;
			const mod = f.slice(0, -3), text = fs.readFileSync(path.join(repo, dir, f), "utf8");
			for (const m of text.matchAll(/^\s*(?:@:[^\n]*\s+)*(?:extern\s+)?(?:final\s+)?(?:class|interface|enum abstract|enum|typedef|abstract)\s+([A-Z]\w*)/gm))
				if (!new RegExp("^\\s*private\\s+(?:class|typedef|enum|abstract|interface)\\s+" + m[1] + "\\b", "m").test(text)) out.set(m[1], mod);
		}
		return out;
	};
	// (one pass, so a // inside a string or a quote inside a comment is read as what it is in; a Haxe
	// '...' string's ${...} kept, code)
	const strip = (t) => t.replace(/\/\*[\s\S]*?\*\/|\/\/[^\n]*|"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'/g, (m) => m[0] === "/" ? "" : m[0] === "'" ? " " + [...m.matchAll(/\$\{([^}]*)\}|\$(\w+)/g)].map((x) => x[1] ?? x[2]).join(" ") + " " : m[0] + m[0]);
	let imports = 0;
	const below = (d) => [d, ...fs.readdirSync(path.join(repo, d), { withFileTypes: true }).filter((e) => e.isDirectory()).flatMap((e) => below(`${d}/${e.name}`))];
	// (a package sees its parents' types: a split package's sub-packages each, its parents' half kept)
	for (const [top, sibs] of Object.entries(SIBLINGS)) {
		if (!exists(top)) continue;
		const others = [...sibs, ...(sibs.includes("helder/core") ? [] : ["helder/core"])];
		for (const dir of below(top)) {
			if (dir !== top && SIBLINGS[dir]) continue;
			const own = new Set();
			for (let d = dir; ; d = path.posix.dirname(d)) {
				for (const n of declared(d).keys()) own.add(n);
				if (d === top) break;
			}
			for (const f of fs.readdirSync(path.join(repo, dir))) {
				if (!f.endsWith(".hx")) continue;
				const file = path.join(repo, dir, f);
				let text = fs.readFileSync(file, "utf8");
				const code = strip(text), adds = new Set();
				// (what the file's imports give it already: a type by name, a package's every one)
				const given = new Set();
				for (const m of text.matchAll(/^\s*import\s+([\w.]+?)(\.\*)?(?:\s+(?:as|in)\s+(\w+))?\s*;/gm)) {
					if (m[2]) for (const n of declared(m[1].split(".").join("/")).keys()) given.add(n);
					else given.add(m[3] ?? m[1].split(".").pop());
				}
				for (const c of others) {
					const pkg = c.split("/").join(".");
					for (const [name, mod] of declared(c)) {
						if (c === "helder/core" && !LONE.has(name)) continue;
						if (own.has(name)) continue;
						// (a module's sub-type by its module, Blend.Blender: the parent package found it, an import of
						// the module doesn't; the sub-type imported, named alone)
						const sub = new RegExp("(?<![\\w.])" + mod + "\\." + name + "\\b", "g");
						if (mod !== name && sub.test(code)) {
							text = text.replace(sub, name);
							if (!given.has(name)) adds.add(`import ${pkg}.${mod}.${name};`);
							continue;
						}
						if (given.has(name) || !new RegExp("(?<![\\w.])" + name + "\\b").test(code)) continue;
						adds.add(`import ${mod === name ? `${pkg}.${mod}` : `${pkg}.${mod}.${name}`};`);
					}
				}
				if (adds.size === 0) continue;
				const pm = text.match(/^package [^;]*;\n/m);
				const at = pm ? pm.index + pm[0].length : 0;
				text = text.slice(0, at) + "\n" + [...adds].sort().join("\n") + "\n" + text.slice(at);
				fs.writeFileSync(file, text);
				imports += adds.size;
			}
		}
	}
	console.log(`rename: ${imports} imports added between split packages' halves`);
}

console.log(`rename: ${moves.filter((m) => m[1]).length} files moved, ${merges.length} merged, ${changed} rewritten, ${modules.size} modules renamed`);
for (const r of [...new Set(report)].slice(0, 200)) console.log("rename: check " + r);
