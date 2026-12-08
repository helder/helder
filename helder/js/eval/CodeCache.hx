package helder.js.eval;

import haxe.ds.Vector;
import helder.js.Values;
import helder.js.eval.Def;

private class Unit {
	public final src:String;
	public final code:Code;
	public final def:Null<ModuleDef>;
	public var used = 0;

	public function new(src:String, code:Code, def:Null<ModuleDef>) {
		this.src = src;
		this.code = code;
		this.def = def;
	}
}

// What a page's frames and workers compiled, for one loaded again: a script's
// or a module's code is never run itself, each load has a copy of it, its
// functions copied as they are first called (Resolve.ensureCompiled). Copies
// share what does not change (operations, numbers, names) and have their own
// of what does: sites, template objects, compiled code. Dropped with the page.
class CodeCache {
	// (characters of source kept)
	static inline var MAX = 8 << 20;
	static final units = new Map<String, Unit>();
	static var size = 0;
	static var clock = 0;

	public static function clear():Void {
		units.clear();
		size = 0;
	}

	// a module's definition goes with its code (`module`, called with it)
	public static function get(src:String, kind:Int, url:String, ?etag:String, ?module:ModuleDef->Void):Code {
		// (a page's scripts differ in length where they share its URL)
		var key = kind + ":" + src.length + ":" + url, u = units.get(key), known = u != null && u.src == src;
		if (!known) {
			if (u != null) drop(key);
			u = kind == Parser.MODULE ? parsed(src, url) : new Unit(src, Eval.code(src, kind, url, etag), null);
			if (src.length <= MAX) {
				size += src.length;
				units.set(key, u);
				while (size > MAX) drop(oldest(key));
			}
		} else if (Resolve.parsed != null) Resolve.parsed(u.code.text);
		u.used = ++clock;
		if (module != null) module(u.def.copy());
		var c = copy(u.code);
		fill(c);
		return c;
	}

	static function parsed(src:String, url:String):Unit {
		var fd = Parser.program(src, Parser.MODULE);
		fd.url = url;
		var def = fd.module;
		return new Unit(src, Resolve.create(fd, src), def);
	}

	static function drop(key:String):Void {
		size -= units.get(key).src.length;
		units.remove(key);
	}

	static function oldest(but:String):String {
		var out:String = null;
		for (key => u in units) if (key != but && (out == null || u.used < units.get(out).used)) out = key;
		return out;
	}

	static function copy(from:Code):Code {
		var c = new Code();
		c.origin = from;
		c.consts = from.consts;
		share(c, from);
		return c;
	}

	static function share(c:Code, from:Code):Void {
		c.numConsts = from.numConsts;
		c.argCount = from.argCount;
		c.localCount = from.localCount;
		c.definedArgCount = from.definedArgCount;
		c.closureVars = from.closureVars;
		c.name = from.name;
		c.funcKind = from.funcKind;
		c.strict = from.strict;
		c.maxStack = from.maxStack;
		c.needArgs = from.needArgs;
		c.hasPrototype = from.hasPrototype;
		c.isConstructor = from.isConstructor;
		c.isClassConstructor = from.isClassConstructor;
		c.isDerivedClassConstructor = from.isDerivedClassConstructor;
		c.isArrow = from.isArrow;
		c.needHomeObject = from.needHomeObject;
		c.names = from.names;
		c.sourceStart = from.sourceStart;
		c.sourceEnd = from.sourceEnd;
		c.url = from.url;
		c.functions = from.functions;
		c.positions = from.positions;
		c.text = from.text;
		c.callees = from.callees;
	}

	// a copy's operations and constants, from what it is a copy of
	public static function fill(c:Code):Void {
		var from = c.origin;
		Resolve.ensureCompiled(from);
		share(c, from);
		var n = from.consts.length, consts = new Vector<Dynamic>(n);
		for (i in 0...n) {
			var v:Dynamic = from.consts[i];
			if (Std.isOfType(v, Code)) consts[i] = copy(v);
			else if (Std.isOfType(v, Resolve.GlobalCache)) consts[i] = global(from.consts, i);
			else if (Std.isOfType(v, Sites.Site)) consts[i] = new Sites.Site((v : Sites.Site).key);
			else if (Std.isOfType(v, JsArray)) consts[i] = template(v);
			else consts[i] = v;
		}
		c.consts = consts;
		c.code = from.code;
	}

	// (the page's cache of a global name; kept here, one of its own, which holds nothing of a page)
	static function global(consts:Vector<Dynamic>, i:Int):Resolve.GlobalCache {
		var name = (consts[i] : Resolve.GlobalCache).name, page = Resolve.globalCache(name);
		if (consts[i] == page) consts[i] = new Resolve.GlobalCache(name);
		return page;
	}

	// (frozen: its elements properties)
	static function template(a:JsArray):Dynamic {
		var list = (o:Dynamic) -> [for (i in 0...Std.int(a.length)) Lib.get(o, i)];
		return Globals.templateObject(list(a), list(a.getOwn("raw")));
	}
}
