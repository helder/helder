package helder.tools.tsc.api;

#if macro
import haxe.macro.Context;
import haxe.macro.Type;
import helder.tools.tsc.api.Modules;
import helder.tools.tsc.api.dts.DefinitionEmitter;
import helder.tools.tsc.api.dts.TypeEmitter;

// helder's TypeScript declaration files, generated from its Haxe types
// (typescript's README): each module's (Modules: helder/view, helder/engine/ui,
// helder/web), beside its declaration class (helder/view/index.d.ts...).
// An init macro, run by helder's compiler (helder.tools.tsc.Generator: its
// `--declarations` form, api/declarations.mjs, every TypeScript build):
//
//   write(["helder.view.TypeScript", ...])        // the files written
//   write([...], true)                            // checked: an error when one differs
//   write(["frames.FramesTypeScript"], true, [...])  // helder's modules (known) naming what they declare
//
// A file declares the module's classes (`declare class`, each the Haxe class
// `__haxe` names), its functions (`function f`, the static `__haxe` names), its
// interfaces and type aliases (abstracts: Signal, Read; enum abstracts:
// Load), and its part of JSX: helder/view's namespace (Element, a
// renderer's elements as any tag), the neutral elements' attributes and
// events where ui's module says so (jsx(neutral): MarkupMacro.NEUTRAL_EVENTS'
// handlers typed). What it names from another module is imported.
class Declarations {
	// (the math types TypeScript has as helder/core/math's classes: lower/Haxe.hx's MATH)
	static final MATH = [
		"helder.core.math.Vec2" => "Vec2",
		"helder.core.math.Vec3" => "Vec3",
		"helder.core.math.Vec4" => "Vec4",
		"helder.core.math.Mat4" => "Mat4",
		"helder.core.math.Quat" => "Quat"
	];

	// (known: modules typed, not written, so that what they declare is named
	// and imported as when they are written too: a few modules' files are
	// then the same as all of helder's)
	public static function write(decls:Array<String>, check = false, ?known:Array<String>)
		Context.onAfterInitMacros(() -> run(decls, check, known ?? []));

	static function run(decls:Array<String>, check:Bool, known:Array<String>) {
		// (helder's libraries whose root this install has: scene's ships later)
		Libraries.install();
		Libraries.allow([for (d in decls) if (StringTools.startsWith(d, Libraries.HX + ".")) d.substr(Libraries.HX.length + 1)]);
		// (helder's modules whose root this build's class path has: scene's ships later)
		// (a program's own modules: the known modules their declarations name,
		// and those these name in turn, not all of helder's, typed: a type is
		// named through its own module's declarations only, so the rest name
		// nothing they print: the browser example's module made in 0.8 s, not 2.4)
		var lazy = !Lambda.exists(decls, d -> known.contains(d));
		if (!lazy) known = [for (k in known) if (exists(k)) k];
		var used = lazy ? [] : known;
		var api:Api;
		// (the declarations' texts and mappings of the last pass: one that found no typedef has them as written)
		var texts = new Map<String, {text:String, mappings:() -> Array<Array<Int>>}>();
		while (true) {
			asked = new Map();
			api = Modules.of(used.concat([for (d in decls) if (used.indexOf(d) < 0) d]));
			typedefs = new Map();
			// (the typedefs of the modules' packages their declarations name:
			// printed until no new one turns up; the known modules' too, so that
			// helder's module's are the same whichever are written, each found
			// there of a known module's package only)
			var helder = [for (m in api.modules) if (used.indexOf(m.decl) >= 0) m];
			var found = -1;
			while (found != Lambda.count(typedefs)) {
				found = Lambda.count(typedefs);
				for (m in api.modules) {
					final written = decls.indexOf(m.decl) >= 0;
					owners = written ? null : helder;
					final text = module(api, m);
					if (written) texts.set(m.decl, {text: text, mappings: mappings});
				}
				owners = null;
			}
			if (!lazy) break;
			var more = [for (k in known) if (used.indexOf(k) < 0 && asked.exists(k) && exists(k)) k];
			if (more.length == 0) break;
			used = [for (k in known) if (used.indexOf(k) >= 0 || more.indexOf(k) >= 0) k];
		}
		var stale = [];
		for (m in api.modules) {
			if (decls.indexOf(m.decl) < 0) continue;
			// (a Haxe module's: in the out directory (helder's cache, Generator.dir; a program's module's, Mapper's),
			// <its path with _>.d.ts, where builds and the content mapper read it)
			var hx = StringTools.startsWith(m.decl, Libraries.HX + ".");
			if (hx && check) continue;
			var text = texts.get(m.decl).text, spansOf = texts.get(m.decl).mappings();
			var file = hx ? haxe.io.Path.join([Context.definedValue("helder.declarations.out"), m.decl.split(".").slice(3).join("_") + ".d.ts"]) : haxe.io.Path.join([m.dir, m.file]);
			var library = hx;
			if (library) sys.FileSystem.createDirectory(haxe.io.Path.directory(file));
			// (its declarations' names in the .hx, beside it: what the content mapper gives as mappings;
			// written on their own, an edit above a declaration moves them, not the text)
			if (hx && !check) {
				var json = haxe.Json.stringify(spansOf), map = file + ".mappings.json";
				if (readSafe(map) != json) writeAtomic(map, json);
			}
			var old = readSafe(file);
			if (old == text) continue;
			if (check) stale.push(file) else writeAtomic(file, text);
		}
		if (stale.length > 0)
			Context.fatalError("helder.js: " + stale.join(", ") + " differ from helder's Haxe types: write them again (node helder/tools/tsc/api/declarations.mjs)",
				Context.currentPos());
	}

	static function readSafe(path:String):Null<String> {
		for (attempt in 0...6) {
			if (!sys.FileSystem.exists(path)) return null;
			try {
				return sys.io.File.getContent(path);
			} catch (_:Dynamic) {
				if (attempt == 5) return null;
				Sys.sleep(0.015);
			}
		}
		return null;
	}

	static function writeAtomic(path:String, content:String):Void {
		// (whole or not at all: builds write them at once, helder.tools.tsc.Generator;
		// on Windows FileSystem.rename fails if the target already exists or another
		// worker is replacing it concurrently, so verify and retry cleanly)
		var tmp = path + "." + Std.random(0x7fffffff) + ".tmp";
		sys.io.File.saveContent(tmp, content);
		for (attempt in 0...8) {
			try {
				sys.FileSystem.rename(tmp, path);
				return;
			} catch (e:Dynamic) {
				if (readSafe(path) == content) {
					try if (sys.FileSystem.exists(tmp)) sys.FileSystem.deleteFile(tmp) catch (_:Dynamic) {}
					return;
				}
				try if (sys.FileSystem.exists(path)) sys.FileSystem.deleteFile(path) catch (_:Dynamic) {}
				try {
					sys.FileSystem.rename(tmp, path);
					return;
				} catch (_:Dynamic) {
					if (readSafe(path) == content) {
						try if (sys.FileSystem.exists(tmp)) sys.FileSystem.deleteFile(tmp) catch (_:Dynamic) {}
						return;
					}
					if (attempt == 7) {
						try if (sys.FileSystem.exists(tmp)) sys.FileSystem.deleteFile(tmp) catch (_:Dynamic) {}
						sys.io.File.saveContent(path, content);
						return;
					}
					Sys.sleep(0.015 * (attempt + 1));
				}
			}
		}
	}

	// (the last module's mappings, spans: made when it is written)
	static var mappings:() -> Array<Array<Int>> = () -> [];

	// (each mark as a content mapper's mappings take it: [the text's start, its
	// length, the .hx's start, its length, 1 (an atom: the name as a whole)],
	// in UTF-8 bytes; the marks of the module's own .hx only, a span map
	// pointing into the file it maps)
	static function spans(text:String, base:Int, marks:Array<{at:Int, name:String, haxe:String, pos:haxe.macro.Expr.Position}>, file:String):Array<Array<Int>> {
		var source = try sys.io.File.getBytes(file) catch (_:Dynamic) return [];
		var full = try absolute(file) catch (_:Dynamic) return [];
		var out = [];
		// (the text's UTF-8 length up to an index, from the last one asked when it is past it: marks come in order)
		var last = 0, bytes = 0;
		function utf8(index:Int):Int {
			if (index < last) last = bytes = 0;
			bytes += haxe.io.Bytes.ofString(text.substring(last, index)).length;
			last = index;
			return bytes;
		}
		for (k in marks) {
			var info = Context.getPosInfos(k.pos);
			var where = try absolute(info.file) catch (_:Dynamic) "";
			if (where != full) continue;
			var name = haxe.io.Bytes.ofString(k.haxe), o = find(source, name, info.min, info.max);
			if (o < 0) continue;
			out.push([utf8(base + k.at), haxe.io.Bytes.ofString(k.name).length, o, name.length, 1]);
		}
		return out;
	}

	// (name's first offset in source between from and to as a whole word, -1 when none)
	static function find(source:haxe.io.Bytes, name:haxe.io.Bytes, from:Int, to:Int):Int {
		inline function word(c:Int):Bool
			return c >= "a".code && c <= "z".code || c >= "A".code && c <= "Z".code || c >= "0".code && c <= "9".code || c == "_".code || c == "$".code;
		var end = Std.int(Math.min(to, source.length)) - name.length;
		var i = Std.int(Math.max(0, from));
		while (i <= end) {
			var j = 0;
			while (j < name.length && source.get(i + j) == name.get(j)) j++;
			if (j == name.length && (i == 0 || !word(source.get(i - 1))) && (i + j >= source.length || !word(source.get(i + j)))) return i;
			i++;
		}
		return -1;
	}

	// (where each type is declared: its module and name)
	static function index(api:Api):Map<String, {module:ApiModule, name:String}> {
		var out = new Map();
		for (m in api.modules) {
			for (c in m.classes)
				if (c.only == null) out.set(key(c.cls), {module: m, name: c.cls.name});
			for (t in m.types) {
				var b = base(t);
				if (b != null) out.set(key(b), {module: m, name: b.name});
			}
		}
		return out;
	}

	// A typedef of a module's package (the longest of their packages its
	// own is or is under) that a declaration names: declared by that module
	// as `export type` and named where no other type of the module has its
	// name; one whose text differs taken and given (an @:typescript.input or
	// output in it: a ViewOf<R>, a props' children) is declared as taken,
	// named where it is (an argument: props) and written out where given.
	static var typedefs:Map<String, {module:ApiModule, name:String, type:DefType, named:Bool, takenOnly:Bool}> = new Map();

	// (the modules a typedef found may be of: null, any)
	static var owners:Null<Array<ApiModule>> = null;

	// (the declaration classes of the modules of the types the declarations name)
	static var asked:Map<String, Bool> = new Map();

	static function owner(api:Api, b:BaseType):Null<ApiModule> {
		var best:Null<ApiModule> = null, length = -1;
		var pack = b.pack.join(".");
		// (a Haxe module's: the module that has it, where that is one of these)
		for (m in owners ?? api.modules)
			if (m.decl == Libraries.HX + "." + b.module) return m;
		for (m in owners ?? api.modules) {
			if (StringTools.startsWith(m.decl, Libraries.HX + ".")) continue;
			var parts = m.decl.split(".");
			parts.pop();
			var p = parts.join(".");
			if ((pack == p || StringTools.startsWith(pack, p + ".")) && p.length > length) {
				best = m;
				length = p.length;
			}
		}
		return best;
	}

	static function typedefFound(api:Api, where:Map<String, {module:ApiModule, name:String}>, dt:DefType, declared:BaseType->Null<String>):Null<{module:ApiModule, name:String}> {
		var k = key(dt);
		var t = typedefs.get(k);
		if (t == null) {
			var m = owner(api, dt);
			if (m == null || dt.meta.has(":typescript.type")) return null;
			var taken = false;
			for (other in where) if (other.module == m && other.name == dt.name) taken = true;
			for (other in typedefs) if (other.module == m && other.name == dt.name) taken = true;
			typedefs.set(k, t = {module: m, name: dt.name, type: dt, named: false, takenOnly: false});
			if (!taken) {
				var writer:TypeWriter = {write: _ -> {}, declared: declared};
				var before = TypeEmitter.output;
				TypeEmitter.output = false;
				var input = TypeEmitter.toString(writer, dt.type);
				TypeEmitter.output = true;
				var output = TypeEmitter.toString(writer, dt.type);
				TypeEmitter.output = before;
				t.named = true;
				t.takenOnly = input != output;
			}
		}
		return t.named && !(t.takenOnly && TypeEmitter.output) ? {module: t.module, name: t.name} : null;
	}

	static function key(b:BaseType):String
		return b.module + ":" + b.name;

	static function base(t:Type):Null<BaseType>
		return switch t {
			case TInst(c, _): c.get();
			case TAbstract(a, _): a.get();
			case TType(d, _): d.get();
			case TEnum(e, _): e.get();
			case _: null;
		}

	static function module(api:Api, m:ApiModule):String {
		var where = index(api);
		var imports = new Map<String, Array<String>>();
		function declared(b:BaseType):Null<String> {
			asked.set(Libraries.HX + "." + b.module, true);
			// (helder.core.math's types: helder/core/math's
			// classes, the TypeScript program's, by value: lower/Haxe.hx's MATH)
			var math = MATH.get(b.pack.concat([b.name]).join("."));
			if (math != null) {
				var names = imports.get("helder/core");
				if (names == null) imports.set("helder/core", names = []);
				if (names.indexOf(math) < 0) names.push(math);
				return math;
			}
			// (helder.scene's Node, a handle: helder/scene's class, its id the
			// handle: lower/Haxe.hx's NODE)
			if (b.pack.concat([b.name]).join(".") == "helder.scene.Node") {
				var names = imports.get("helder/scene");
				if (names == null) imports.set("helder/scene", names = []);
				if (names.indexOf("Node") < 0) names.push("Node");
				return "Node";
			}
			var d = where.get(key(b));
			if (d == null) {
				var path = StringTools.endsWith(b.module, "." + b.name) || b.module == b.name ? b.module : b.module + "." + b.name;
				d = switch (try Context.getType(path) catch (_:Dynamic) null) {
					case TType(r, _) if (key(r.get()) == key(b)): typedefFound(api, where, r.get(), declared);
					case _: null;
				}
			}
			if (d == null) return null;
			if (d.module != m && !exported(d.module, d.name)) return null;
			if (d.module != m) {
				var specifier = d.module.name;
				// (a Haxe module's: its .hx file, relative to this one's; one of
				// helder's named from a program's module, by its library's package)
				if (StringTools.endsWith(specifier, ".hx")) specifier = library(m, d.module) ?? relativeTo(m, specifier);
				// A library type reference can use the runtime declaration directly.
				// Going through its public .ts module would also load that module's code.
				if (StringTools.startsWith(m.name, "helder/")
					&& d.module.file == "runtime.d.ts") {
					var up = [for (_ in 1...m.name.split("/").length) ".."];
					var down = specifier.split("/").slice(1);
					specifier = up.concat(down).concat(["runtime"]).join("/");
				}
				var names = imports.get(specifier);
				if (names == null) imports.set(specifier, names = []);
				if (names.indexOf(d.name) < 0) names.push(d.name);
			}
			return d.name;
		}
		var e = new DefinitionEmitter(declared);
		var decl = switch Context.getType(m.decl) {
			case TInst(c, _): c.get();
			case _: throw "unreachable";
		}
		// (the declarations first: their imports are known after)
		var haxeNames = [for (c in m.opaque.concat(m.classes)) if (c.only == null)
			c.cls.name + ": " + haxe.Json.stringify(c.type)];
		for (f in m.functions)
			haxeNames.push(f.alias + ": " + haxe.Json.stringify(f.cls.type + "." + f.field));
		haxeNames.push("__module: " + haxe.Json.stringify(m.decl));
		e.line('declare const __haxe: {' + haxeNames.join(", ") + '};');
		for (t in m.types) {
			e.line();
			switch t {
				case TAbstract(a, _): e.emitAbstract(a.get().name, a.get());
				case TInst(c, _): e.emitOpaque(c.get().name, c.get());
				case TEnum(en, _): e.emitOpaque(en.get().name, en.get());
				case TType(d, _): e.emitTypedef(d.get().name, d.get());
				case _:
			}
		}
		var own = [for (t in typedefs) if (t.named && t.module == m) t];
		own.sort((a, b) -> Reflect.compare(a.name, b.name));
		for (t in own) {
			e.line();
			e.emitTypedef(t.name, t.type);
		}
		for (c in m.classes) {
			var open = exported(m, c.cls.name);
			if (c.only == null) {
				e.line();
				e.emitClass(c.cls.name, c.cls, open ? c.statics : [], c.members, c.ctor, open);
			}
			var fs = [for (f in m.functions) if (f.cls == c) f];
			if (fs.length > 0) e.line();
			for (f in fs)
				e.emitFunction(f.alias, [for (x in c.cls.statics.get()) if (x.name == f.field) x][0]);
		}
		for (j in m.jsx) {
			e.line();
			switch j {
				case "base": jsxBase(e, declared, e.from);
				case _: Context.error("helder.js: @:typescript.jsx is base", decl.pos);
			}
		}
		var head = [for (r in m.references) '/// <reference path="./$r" />'];
		head = head.concat([for (l in Docs.of(decl.meta.extract(":typescript")[0].pos)) "//" + (l == "" ? "" : " " + l)]);
		head.push("//");
		head.push("// Generated from helder's Haxe types (helder.tools.tsc.api.Declarations: node");
		head.push("// helder/tools/tsc/api/declarations.mjs); edit the Haxe, not this file.");
		for (k in m.imports)
			head.push('import ' + haxe.Json.stringify(k) + ';');
		var names = [for (k in imports.keys()) k];
		names.sort(Reflect.compare);
		for (k in names) {
			var list = imports.get(k);
			list.sort(Reflect.compare);
			head.push('import type {' + list.join(", ") + '} from ' + haxe.Json.stringify(k) + ';');
		}
		var text = head.join("\n") + "\n\n" + e.toString() + "\nexport {};\n";
		final base = head.join("\n").length + 2, marks = e.marks;
		mappings = StringTools.endsWith(m.name, ".hx") ? () -> spans(text, base, marks, m.name) : () -> [];
		return text;
	}

	// (helder's module d as a program's module m names it: its library's package,
	// helder/gfx; null: m is helder's own, or no library re-exports d)
	static function library(m:ApiModule, d:ApiModule):Null<String> {
		final own = Libraries.HX + ".helder.";
		if (StringTools.startsWith(m.decl, own) || !StringTools.startsWith(d.decl, own)) return null;
		final parts = d.decl.substr(own.length).split(".");
		final file = try sys.io.File.getContent(d.name) catch (_:Dynamic) "";
		if (~/^[ \t]*@:typescript\.internal\b/m.match(file)) return null;
		return switch parts[0] {
			case "core" | "web" | "gfx" | "engine" | "view" | "app" | "pdf" | "js" | "scene": "helder/" + parts[0];
			case "tools" if (parts[1] == "test"): "helder/test";
			case _: null;
		}
	}

	// (a module's .hx file as m imports it: relative to m's own file's directory, ./ first)
	static function relativeTo(m:ApiModule, file:String):String {
		var from = StringTools.endsWith(m.name, ".hx") ? haxe.io.Path.directory(m.name) : m.dir;
		var a = absolute(from).split("/"), b = absolute(file).split("/");
		var i = 0;
		while (i < a.length && i < b.length - 1 && a[i] == b[i]) i++;
		var up = [for (_ in i...a.length) ".."];
		var rel = up.concat(b.slice(i)).join("/");
		return StringTools.startsWith(rel, "../") ? rel : "./" + rel;
	}

	// (a file's full path, normalized: once per file)
	static final paths = new Map<String, String>();

	static function absolute(file:String):String {
		var p = paths.get(file);
		if (p == null) paths.set(file, p = haxe.io.Path.normalize(sys.FileSystem.fullPath(file)));
		return p;
	}

	// (a Haxe module the class path has)
	static function exists(decl:String):Bool
		return !StringTools.startsWith(decl, Libraries.HX + ".") || (try Context.getModule(decl.substr(Libraries.HX.length + 1)).length > 0 catch (_:Dynamic) false);

	// (a class its module exports: not a function's host, not internal)
	static function exported(m:ApiModule, name:String):Bool
		return m.internal.indexOf(name) < 0
			&& !Lambda.exists(m.classes, c -> c.cls.name == name && c.only != null && !m.opaque.contains(c));

	// helder/view's JSX: TSX's values are Views, a component any function of
	// its props, a prop of a type made from other values (Read) taking them at
	// a TSX site (LibraryManagedAttributes: a constant, a signal, a function),
	// a renderer's elements any tag (checked when compiled)
	static function jsxBase(e:DefinitionEmitter, declared:BaseType->Null<String>, from:Array<String>) {
		var view = switch Context.getType("helder.view.View") {
			case TInst(c, _): declared(c.get());
			case _: null;
		}
		e.line('declare global {');
		e.line('\tnamespace JSX {');
		e.line('\t\ttype Element = ' + (view ?? "unknown") + ';');
		e.line('\t\t// components may return any content');
		e.line('\t\ttype ElementType = string | ((props: any) => unknown);');
		e.line('\t\tinterface ElementChildrenAttribute {');
		e.line('\t\t\tchildren: {};');
		e.line('\t\t}');
		if (from.length > 0) {
			e.line('\t\t// a component\'s props: ' + from.join(", ") + ' as what makes one');
			var t = "P[K]";
			for (f in from)
				t = 'NonNullable<P[K]> extends ' + f + '<infer T> ? ' + f + 'From<T> | Extract<P[K], undefined> : ' + t;
			e.line('\t\ttype LibraryManagedAttributes<C, P> = {[K in keyof P]: ' + t + '};');
		}
		e.line('\t\t// HTML\'s and SVG\'s elements: each handler given its event, as lib.dom types it (onClick, onPointerDown),');
		e.line('\t\t// the element its currentTarget; other attributes (and other renderers\' elements) the renderer\'s to check');
		e.line('\t\ttype Handlers<E> = {[K in keyof HTMLElementEventMap as `on$${Capitalize<K>}` | `on$${EventNames[K & keyof EventNames]}`]?: (event: HTMLElementEventMap[K] & {currentTarget: E}) => void};');
		e.line('\t\ttype Attributes<E> = Handlers<E> & {[attribute: string]: unknown};');
		e.line('\t\ttype Tags = {[K in keyof HTMLElementTagNameMap]: Attributes<HTMLElementTagNameMap[K]>} & {[K in Exclude<keyof SVGElementTagNameMap, keyof HTMLElementTagNameMap>]: Attributes<SVGElementTagNameMap[K]>};');
		e.line('\t\t// (the events whose names are two words: their camelCase handler)');
		e.line('\t\ttype EventNames = {pointerdown: "PointerDown"; pointerup: "PointerUp"; pointermove: "PointerMove"; pointerenter: "PointerEnter"; pointerleave: "PointerLeave"; pointerover: "PointerOver"; pointerout: "PointerOut"; pointercancel: "PointerCancel"; gotpointercapture: "GotPointerCapture"; lostpointercapture: "LostPointerCapture"; mousedown: "MouseDown"; mouseup: "MouseUp"; mousemove: "MouseMove"; mouseenter: "MouseEnter"; mouseleave: "MouseLeave"; mouseover: "MouseOver"; mouseout: "MouseOut"; keydown: "KeyDown"; keyup: "KeyUp"; keypress: "KeyPress"; focusin: "FocusIn"; focusout: "FocusOut"; dblclick: "DoubleClick"; auxclick: "AuxClick"; contextmenu: "ContextMenu"; beforeinput: "BeforeInput"; touchstart: "TouchStart"; touchend: "TouchEnd"; touchmove: "TouchMove"; touchcancel: "TouchCancel"; dragstart: "DragStart"; dragend: "DragEnd"; dragenter: "DragEnter"; dragleave: "DragLeave"; dragover: "DragOver"; animationstart: "AnimationStart"; animationend: "AnimationEnd"; animationiteration: "AnimationIteration"; transitionend: "TransitionEnd"; transitionstart: "TransitionStart"; compositionstart: "CompositionStart"; compositionend: "CompositionEnd"; scrollend: "ScrollEnd"};');
		e.line('\t\tinterface IntrinsicElements extends Tags {');
		e.line('\t\t\t[tag: string]: {[attribute: string]: unknown};');
		e.line('\t\t}');
		e.line('\t}');
		e.line('}');
	}

}
#end
