package helder.engine.ui;

#if macro
import haxe.macro.Context;
import haxe.macro.Expr;
import haxe.macro.Type;

using haxe.macro.Tools;
using StringTools;

// The closed world's build layer: what a program can do to its documents,
// as the compiler learns it, and what that links. Producers (HtmlRenderer's
// and HtmlTags' macros, CssModule, the TypeScript frontend's markup; later
// compiled JS scanned, other compilers' CSS, a Vite plugin) give facts, each
// with its source position (fact); the engine marks what decides the link:
// a function that links a feature (@:world.links("table layout")) and one
// that opens the world, linking the cascade and every tag
// (@:world.opens("innerHTML of a run-time string")). Once the program is
// typed, the code it can run is found from main (a rapid type analysis over
// the typed AST: static calls, constructors, methods by their names on the
// classes made: what -dce full and hxmc's Reach keep, or a little more),
// and the report is short: the features linked ("helder: linked: table
// layout, markers"), and a warning at each place in live code that calls
// an opener (an opener's own calls are its own). Facts keep their positions
// for a verbose report later.
class World {
	// a producer's fact: a stylesheet, a tag, a class or class set, a literal
	// style, a constant HTML string, an opener (kind), its value, where
	public static function fact(kind:String, value:String, pos:Position) {
		facts.push({kind: kind, value: value, pos: pos});
		watch();
	}

	public static final facts:Array<{kind:String, value:String, pos:Position}> = [];

	static var watching = false;

	// (the report registered, once a compilation)
	public static function watch() {
		if (watching) return;
		watching = true;
		Context.onGenerate(report, false);
	}

	// (a place in the program's own files: not helder's, not a library's or
	// the standard library's, nor a macro's; warnings only there, or nowhere)
	static function own(pos:Position):Bool {
		var file = Context.getPosInfos(pos).file;
		if (file == "" || file.charAt(0) == "?") return false;
		var path = haxe.io.Path.normalize(sys.FileSystem.fullPath(file));
		var helder = haxe.io.Path.normalize(sys.FileSystem.fullPath(Context.getPosInfos((macro null).pos).file));
		var root = helder.substr(0, helder.length - "helder/engine/ui/World.hx".length);
		return !path.startsWith(root + "helder/") && path.indexOf("/node_modules/") < 0 && path.indexOf("/std/") < 0;
	}

	static function report(types:Array<Type>) {
		final warned = new Map<String, Bool>();
		watching = false;
		facts.resize(0);
		// (a dev build keeps every function, so what it links says nothing; the walk was 1.8 s of a
		// hello world's 2.8 s rebuild under helder dev: helder build and run report it)
		if (Context.defined("hxmc.dev")) return;
		var r = new Reach();
		var main = Context.getMainExpr();
		if (main == null) return;
		r.visit(main, false);
		for (t in types) switch t {
			case TInst(c, _):
				var cl = c.get();
				if (cl.meta.has(":keep")) r.classInit(cl);
				for (f in cl.statics.get()) if (f.meta.has(":keep")) r.reach(cl, f, true);
			case _:
		}
		r.run();
		var linked = [];
		for (s in r.sites) {
			var links = s.callee.meta.extract(":world.links");
			for (m in links) for (p in m.params) {
				var name = p.getValue();
				if (linked.indexOf(name) < 0) linked.push(name);
			}
			if (s.inOpener || !own(s.pos)) continue;
			for (m in s.callee.meta.extract(":world.opens")) {
				var why = s.detail ?? (m.params.length > 0 ? m.params[0].getValue() : "this");
				var text = s.detail != null ? '$why: the whole DOM and cascade linked' : '$why links the whole DOM and cascade';
				// (a place called from several live functions: once)
				var key = Std.string(s.pos) + text;
				if (warned.exists(key)) continue;
				warned.set(key, true);
				Context.warning(text, s.pos);
			}
		}
		linked.sort((a, b) -> a < b ? -1 : a > b ? 1 : 0);
		// (a TypeScript program's line is its frontend's, from hxmc's reach: helder.tools.tsc.Linked)
		if (Context.defined("helder.installs")) return;
		Sys.println('helder: linked: ${linked.length == 0 ? "no features" : linked.join(", ")}');
	}
}

// (what a program can run, from main: its calls to the functions the world marks)
private class Reach {
	public final sites:Array<{callee:ClassField, pos:Position, inOpener:Bool, ?detail:String}> = [];

	final seen = new Map<String, Bool>();
	final inits = new Map<String, Bool>();
	final made = new Map<String, ClassType>();
	final names = new Map<String, Bool>();
	final queue:Array<{c:ClassType, f:ClassField, statics:Bool}> = [];
	final pending = new Map<String, Array<{c:ClassType, f:ClassField}>>();
	// (static initializers to walk: no opener's)
	final exprs:Array<TypedExpr> = [];
	var opener = false;

	public function new() {}

	static inline function key(c:ClassType, f:ClassField, statics:Bool):String
		return c.pack.join(".") + "." + c.name + (statics ? "::" : ":") + f.name;

	public function reach(c:ClassType, f:ClassField, statics:Bool) {
		var k = key(c, f, statics);
		if (seen.exists(k)) return;
		seen.set(k, true);
		queue.push({c: c, f: f, statics: statics});
	}

	public function classInit(c:ClassType) {
		var k = c.pack.join(".") + "." + c.name;
		if (inits.exists(k)) return;
		inits.set(k, true);
		if (c.init != null) exprs.push(c.init);
		for (f in c.statics.get()) if (f.kind.match(FVar(_, _))) {
			var e = f.expr();
			if (e != null) exprs.push(e);
		}
	}

	// (c made: its constructor, its methods by the names called on instances, its superclasses')
	function make(c:ClassType) {
		var k = c.pack.join(".") + "." + c.name;
		if (made.exists(k)) return;
		made.set(k, c);
		classInit(c);
		if (c.constructor != null) reach(c, c.constructor.get(), false);
		for (f in c.fields.get()) {
			if (names.exists(f.name)) reach(c, f, false) else {
				var p = pending.get(f.name);
				if (p == null) pending.set(f.name, p = []);
				p.push({c: c, f: f});
			}
		}
		if (c.superClass != null) make(c.superClass.t.get());
	}

	// (a method called by name on an instance: those of the classes made, now and later)
	function name(n:String) {
		if (names.exists(n)) return;
		names.set(n, true);
		var p = pending.get(n);
		if (p == null) return;
		pending.remove(n);
		for (x in p) reach(x.c, x.f, false);
	}

	// (a marked function met; an opener called with a constant string first: that its reason)
	function site(f:ClassField, pos:Position, ?detail:String)
		if (f.meta.has(":world.links") || f.meta.has(":world.opens")) sites.push({callee: f, pos: pos, inOpener: opener, detail: detail});

	public function run()
		while (queue.length > 0 || exprs.length > 0) {
			if (exprs.length > 0) {
				visit(exprs.pop(), false);
				continue;
			}
			var q = queue.pop();
			if (q.statics) classInit(q.c);
			var e = q.f.expr();
			if (e != null) visit(e, q.f.meta.has(":world.opens"));
		}

	public function visit(e:TypedExpr, inOpener:Bool) {
		opener = inOpener;
		walk(e);
	}

	// (helder.installs: the TypeScript frontend's, each group's installer; all, without it)
	static function installs():Array<String> {
		var v = Context.definedValue("helder.installs");
		return v == null ? [for (g in helder.js.Groups.list) g.installer] : v.split(",");
	}

	function walk(e:TypedExpr) {
		switch e.expr {
			case TCall({expr: TField(_, FStatic(c, f))}, [{expr: TConst(TString(why))}]) if (f.get().meta.has(":world.opens")):
				var cf = f.get();
				site(cf, e.pos, why);
				reach(c.get(), cf, true);
				return;
			case TField(_, FStatic(c, f)):
				var cl = c.get(), cf = f.get();
				// (a TypeScript program's runtime: Seed.main calls every installer, the program those of the groups it installs)
				if (cl.module == "helder.js.Seed" && StringTools.startsWith(cf.name, "libInstall") && !installs().contains(cf.name.substr("libInstall".length)))
					return;
				site(cf, e.pos);
				reach(cl, cf, true);
			case TField(x, FInstance(c, _, f)):
				var cf = f.get();
				site(cf, e.pos);
				// (a super call, or a final method: that one)
				if (x.expr.match(TConst(TSuper))) reach(c.get(), cf, false);
				name(cf.name);
			case TField(_, FClosure(_, f) | FAnon(f)):
				name(f.get().name);
			case TField(_, FDynamic(n)):
				name(n);
			case TNew(c, _, _):
				make(c.get());
			case TTypeExpr(TClassDecl(c)):
				classInit(c.get());
			case _:
		}
		e.iter(walk);
	}
}
#end
