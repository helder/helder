package helder.tools.tsc.api;

#if macro
import haxe.macro.Context;
import haxe.macro.Expr;
import haxe.macro.Type;
import helder.tools.tsc.api.Modules;

using haxe.macro.TypeTools;

// The manifest of helder's API for TypeScript programs (typescript's README),
// made from the Haxe types while the build is typed: for each module (a
// declaration class, Modules: helder.app.view.TypeScript...), its classes'
// members and their types, and the contracts of the renderers it reaches
// (@:rendered nodes and ViewOf<R> in its types, those it names in
// @:typescript.renderers). The lowering reads it, calling helder's Haxe
// functions directly (helder.tools.tsc.lower.Api, Haxe); Declarations
// writes the .d.ts files from the same types.
//
// The declaration class's build macro (`build`): the manifest is its
// metadata (@:helder.manifest, JSON), and keeps name every function it
// lists, each a class's __init__ under a condition never true (the class
// @:keep, its __init__ with it under -dce full): the module's own (its
// renderers' contracts and runtimes, what the lowering itself calls), and
// one per class of the module (<declaration class>_<its type path>, made
// with it). hxmc lowers what code names, from main and the classes'
// __init__s, so each is in the program's IR for the TypeScript lowering to
// call; the frontend drops those __init__s after, and what the program does
// not call is left out of the executable. Nothing in it depends on the
// program: a module typed once is cached as any (hxmc's module cache, a
// compilation server's); a build adds the declaration classes the program's
// declaration files name (`__module`), and hxmc lowers the keeps of the
// classes it names only (the frontend leaves the others out of the types
// it generates, @:helder.keep: a program of helder/engine/ui's Key alone lowers no
// window).
//
// The format (version 1), one per module, merged by the frontend:
//
//   {version, module, keeps: [ident], classes: {path: Class}, renderers: {path: Renderer}, neutralEvents: {name: Type}}
//   Class: {ident (hxmc's symbol prefix), type (its Haxe type path), params, rendered (R or null),
//     limits ({only: [R], other: {R: class path}} or null: @:renderer), interface,
//     statics: {name: Member}, members: {name: Member}, ctor: Type (a function's) or null}
//   Member: {kind: "method" | "var" | "const", type: Type, value (a const's), get, set (accessors' names, or null),
//     readonly, mount (true: Render.render's kind, @:typescript.mount), neutral (@:neutral)}
//   Renderer: {id, node (its nodes' class path), runtime (its ViewRuntime_ class path), runtimeFunctions,
//     elements ([tag] or null), events ({name: Type} or null), neutral, native, markEnds,
//     functions (its statics: name -> "function" | "macro" | "const"), setters ({names: {attribute: function path},
//     prefixes: {prefix: function path}, fallback: function path, values: {attribute: {type, keys}}: an enum
//     attribute's, a literal value checked by its keys, helder.engine.ui.view.AttrNames} or null)}
//   Type: "Int" | "Float" | "Bool" | "String" | "Void" | "Dynamic" | {null: Type} | {array: Type}
//     | {bytes: "Uint8Array" | "Uint8ClampedArray" | "Int8Array"} (haxe.io.Bytes)
//     | {fn: [{name, opt, t}], ret: Type} | {anon: [{name, opt, t}]} | {class: path, params: [Type]}
//     | {read: Type} | {view: R} | {abstract: path, params, under: Type, values ([String], an enum abstract's)}
//     | {enum: path} | {param: name}
class Manifest {
	// (the metadata it is on its module's declaration class)
	public static inline final META = ":helder.manifest";
	// (a class's keep's: the frontend leaves those of the classes a program does not name out of the program)
	public static inline final KEEP = ":helder.keep";

	// a module's declaration class's build macro: its manifest, its keeps (its
	// own: its renderers', the lowering's helpers; a class of its own per
	// class of the module, Keep: added to a build that names that class)
	public static function build():Array<Field> {
		// (the declarations' generator reads the declaration classes, not their manifest: helder.tools.tsc.Generator)
		if (Context.defined("helder.declarations")) return null;
		var t0 = haxe.Timer.stamp();
		var fields = Context.getBuildFields();
		var local = Context.getLocalClass();
		var api = new Api();
		var m = Modules.module(api, local.get());
		var classes:Dynamic = {};
		var keep:Array<Expr> = [];
		var keeps = [local.get().pack.concat([local.get().name]).join("_")];
		var t = new Types();
		for (c in api.classes) {
			var own:Array<Expr> = [], wrappers:Array<Field> = [];
			// (one per class, none of its functions a macro's or not: the frontend names it by convention)
			var name = keepName(local.get().name, c.type);
			var keepIdent = local.get().pack.concat([name]).join("_");
			Reflect.setField(classes, c.path, describe(c, t, own, wrappers, keepIdent, local.get().pos));
			keeps.push(keepIdent);
			try Context.defineType({
				pack: local.get().pack,
				name: name,
				pos: local.get().pos,
				meta: [{name: ":noCompletion", pos: local.get().pos}, {name: ":keep", pos: local.get().pos}, {name: KEEP, pos: local.get().pos}],
				kind: TDClass(),
				fields: keepFields(own).concat(wrappers)
			}) catch (e:haxe.macro.Expr.Error) if (!StringTools.startsWith(e.message, "Cannot redefine module")) throw e;
		}
		var renderers:Dynamic = {};
		for (r in api.renderers(t.views.concat(m.renderers)))
			Reflect.setField(renderers, r, renderer(r, t, keep));
		// (what the TypeScript lowering builds itself: Views, its runtime's helpers)
		keep.push(macro keep.push(helder.app.view.View.new));
		keep.push(macro keep.push(helder.app.view.Render.pass));
		// (dev builds and headless runs: the source map's, helder.app.view.Source)
		if (Context.defined("hxmc.dev") || Context.defined("helder.headless")) {
			keep.push(macro keep.push(helder.app.view.Sources.span));
			keep.push(macro keep.push(helder.app.view.Sources.element));
			keep.push(macro keep.push(helder.app.view.Sources.enter));
		}
		switch Context.getType("helder.js.Interop") {
			case TInst(c, _):
				for (f in c.get().statics.get())
					if (f.isPublic && f.kind.match(FMethod(MethNormal | MethInline)) && f.params.length == 0 && f.name != "keeping") {
						var n = f.name;
						keep.push(macro keep.push(helder.js.Interop.$n));
					}
			case _:
		}
		var json = haxe.Json.stringify({
			version: 1,
			module: m.name,
			keeps: keeps,
			classes: classes,
			renderers: renderers
		});
		var pos = Context.currentPos();
		local.get().meta.add(META, [macro $v{json}], pos);
		local.get().meta.add(":keep", [], pos);
		if (Sys.getEnv("HELDER_TS_TIMES") == "1") Sys.stderr().writeString("manifest " + m.name + ": " + Math.round((haxe.Timer.stamp() - t0) * 1000) + "ms\n");
		return fields.concat(keepFields(keep));
	}

	// the class keeping a class of a module: <declaration class>_<its type path, _ for .>
	public static function keepName(module:String, type:String):String
		return module + "_" + type.split(".").join("_");

	// (a keep's __init__: what it names, under a condition never true)
	static function keepFields(keep:Array<Expr>):Array<Field>
		return (macro class {
			static function __init__()
				if (helder.js.Interop.keeping()) {
					var keep:Array<Dynamic> = [];
					$b{keep};
				}
		}).fields;

	// a class's members, and the keep's expressions naming them
	// (wrappers: the keep class's statics starting its coroutines, Coroutines;
	// a coroutine's member names its wrapper, via: <keep class>_<wrapper>)
	static function describe(c:ApiClass, t:Types, keep:Array<Expr>, wrappers:Array<Field>, keepIdent:String, pos:Position):Dynamic {
		var cls = c.cls;
		// (a module's functions: named through the module, their class private)
		var tpath = (cls.kind.match(KModuleFields(_)) ? cls.module : c.type).split(".");
		var statics:Dynamic = {}, members:Dynamic = {};
		var self:ComplexType = TPath({
			pack: cls.pack,
			name: cls.module.split(".").pop(),
			sub: cls.module.split(".").pop() == cls.name ? null : cls.name,
			params: [for (_ in cls.params) TPType(macro :Dynamic)]
		});
		// (a coroutine: a method whose call starts it, its promise the program's)
		function coroutine(f:ClassField, into:Dynamic, isStatic:Bool):Bool {
			var promised = Coroutines.promised(f);
			if (promised == null) return false;
			var w = try Coroutines.wrapper(f, tpath, isStatic ? null : self, pos) catch (_:Dynamic) null;
			if (w == null) return true;
			wrappers.push(w);
			var wn = w.name;
			keep.push(macro keep.push($i{wn}));
			var m:Dynamic = {kind: "method", type: t.of(promised), via: keepIdent + "_" + wn};
			Reflect.setField(into, f.name, m);
			return true;
		}
		// (a property whose getter is inline: hxmc makes no function of it, so a
		// wrapper of the keep class reads it, getVia: <keep class>_<wrapper>)
		function inlineGetter(f:ClassField, m:Dynamic, isStatic:Bool) {
			if (m.get == null) return;
			var getter = Lambda.find(isStatic ? cls.statics.get() : cls.fields.get(), g -> g.name == m.get);
			if (getter == null || !getter.kind.match(FMethod(MethInline))) return;
			var name = "__get_" + f.name, n = f.name;
			var ret = try Context.toComplexType(f.type) catch (_:Dynamic) null;
			var fun:Function = isStatic ? {args: [], ret: ret, expr: macro return @:privateAccess $p{tpath}.$n} : {
				args: [{name: "self", type: self}],
				ret: ret,
				expr: macro return @:privateAccess self.$n
			};
			wrappers.push({name: name, access: [APublic, AStatic], kind: FFun(fun), pos: pos});
			keep.push(macro keep.push($i{name}));
			m.getVia = keepIdent + "_" + name;
		}
		// (an inline method: under full DCE hxmc makes no function of it, every
		// call inlined, so a wrapper of the keep class calls it, via: <keep
		// class>_<wrapper>; a generic one's types are its own: left as it is)
		function inlineMethod(f:ClassField, m:Dynamic, isStatic:Bool):Bool {
			if (m.kind != "method" || !f.kind.match(FMethod(MethInline)) || f.params.length > 0 || (!isStatic && cls.params.length > 0)) return false;
			var params = switch Context.follow(f.type) {
				case TFun(a, r): {args: a, ret: r};
				case _: return false;
			}
			var args:Array<FunctionArg> = isStatic ? [] : [{name: "self", type: self}], call:Array<Expr> = [];
			for (i in 0...params.args.length) {
				var a = params.args[i], n = "a" + i;
				args.push({name: n, opt: a.opt, type: Context.toComplexType(a.t)});
				call.push(macro $i{n});
			}
			var n = f.name, name = "__inline_" + f.name;
			var target = isStatic ? macro @:privateAccess $p{tpath}.$n : macro @:privateAccess self.$n;
			var none = switch Context.follow(params.ret) {
				case TAbstract(_.get() => {name: "Void", pack: []}, _): true;
				case _: false;
			}
			var body = none ? macro $target($a{call}) : macro return $target($a{call});
			wrappers.push({name: name, access: [APublic, AStatic], kind: FFun({args: args, ret: Context.toComplexType(params.ret), expr: body}), pos: pos});
			// (named by a call never run: a struct can be no value of the keep's array)
			var nulls = [for (_ in 0...args.length) macro cast(null : Dynamic)];
			keep.push(none || !struct(params.ret) ? macro $i{name}($a{nulls}) : {
				var ret = Context.toComplexType(params.ret);
				macro {
					var result:$ret = $i{name}($a{nulls});
				};
			});
			m.via = keepIdent + "_" + name;
			return true;
		}
		for (f in c.statics) {
			if (coroutine(f, statics, true)) continue;
			var m = member(f, t);
			if (m == null) continue;
			defaults(f, m.type);
			inlineGetter(f, m, true);
			Reflect.setField(statics, f.name, m);
			var n = f.name;
			if (m.kind != "const" && m.mount != true && !inlineMethod(f, m, true)) keep.push(named(macro @:privateAccess $p{tpath}.$n, f));
			// (a static property's setter: written, never run)
			if (m.set != null) keep.push(macro @:privateAccess $p{tpath}.$n = cast(null : Dynamic));
		}
		var any = false;
		for (f in c.members) {
			if (coroutine(f, members, false)) continue;
			var m = member(f, t);
			if (m == null) continue;
			defaults(f, m.type);
			inlineGetter(f, m, false);
			Reflect.setField(members, f.name, m);
			var n = f.name;
			if (inlineMethod(f, m, false)) {
			} else if (m.kind == "method" || m.get != null) {
				keep.push(m.kind == "method" ? named(macro @:privateAccess o.$n, f, self, n) : macro keep.push(@:privateAccess o.$n));
				any = true;
			} else {
				// (a plain field the program reads: full DCE keeps what is read)
				keep.push(macro {
					var value = @:privateAccess o.$n;
				});
				any = true;
			}
			if (m.set != null) {
				// (any type: the setter given what the getter gives, never run)
				keep.push(macro @:privateAccess o.$n = cast(null : Dynamic));
				any = true;
			}
		}
		// (never run: references that keep the members, typed as the class)
		if (any) keep.unshift(macro var o:$self = cast null);
		var ctor:Dynamic = null;
		if (c.ctor != null) {
			ctor = t.of(c.ctor.type);
			defaults(c.ctor, ctor);
			keep.push(structs(c.ctor.type) ? {
				var tp:TypePath = {pack: cls.pack, name: cls.module.split(".").pop(), sub: cls.module.split(".").pop() == cls.name ? null : cls.name};
				var args = [for (_ in 0...arity(c.ctor.type)) macro cast(null : Dynamic)];
				macro @:privateAccess new $tp($a{args});
			} : macro keep.push(@:privateAccess $p{tpath}.new));
		}
		var rendered = helder.app.view.HostMacro.rendered(TInst(c.ref, []));
		if (rendered != null) t.views.push(rendered);
		var limits = helder.app.view.MarkupMacro.limits(cls.meta);
		return {
			ident: cls.pack.concat([cls.name]).join("_"),
			type: c.type,
			params: [for (p in cls.params) p.name],
			rendered: rendered,
			limits: limits == null ? null : {
				only: limits.only,
				other: {
					var o:Dynamic = {};
					for (r => e in limits.other)
						Reflect.setField(o, r, helder.app.view.HostMacro.resolve(e));
					o;
				}
			},
			"interface": cls.isInterface,
			// (its superclasses, nearest first: the lowering gives a subclass the members of those the API declares)
			sups: {
				var out = [], s = cls.superClass;
				while (s != null) {
					var k = s.t.get();
					out.push(k.pack.concat([k.name]).join("."));
					s = k.superClass;
				}
				out;
			},
			statics: statics,
			members: members,
			ctor: ctor
		};
	}

	// (a keep's naming of a function: as a value; one taking or returning a
	// struct value (helder's math types), which cannot be one, called, its
	// arguments nulls of Dynamic: never run; a member's on a receiver of its
	// own and a struct result in a local of its own, each in a block of its
	// own: hxmc lowers a struct result of a method on a receiver shared with
	// another's as the other's struct)
	static function named(e:Expr, f:ClassField, ?self:ComplexType, ?member:String):Expr {
		if (!structs(f.type)) return macro keep.push($e);
		var args = [for (_ in 0...arity(f.type)) macro cast(null : Dynamic)];
		var call = self == null ? macro $e($a{args}) : macro @:privateAccess receiver.$member($a{args});
		var ret = switch Context.follow(f.type) {
			case TFun(_, r) if (struct(r)): Context.toComplexType(r);
			case _: null;
		}
		var body = ret == null ? call : macro var result:$ret = $call;
		return self == null ? macro {
			$body;
		} : macro {
			var receiver:$self = null;
			$body;
		};
	}

	static function arity(t:Type):Int
		return switch Context.follow(t) {
			case TFun(args, _): args.length;
			case _: 0;
		}

	// (a function type with a struct value among its arguments or its result)
	static function structs(t:Type):Bool
		return switch Context.follow(t) {
			case TFun(args, ret): Lambda.exists(args, a -> struct(a.t)) || struct(ret);
			case _: false;
		}

	static function struct(t:Type):Bool {
		for (_ in 0...8)
			switch t {
				case TAbstract(_.get() => a, ps) if (!a.meta.has(":coreType")):
					t = a.type.applyTypeParameters(a.params, ps);
				case TType(_, _) | TLazy(_) | TMono(_):
					t = Context.follow(t, true);
				case TInst(_.get() => c, _):
					return c.meta.has(":hxmc.struct");
				case _:
					return false;
			}
		return false;
	}

	// a field as the manifest lists it (null: one a program cannot reach, a macro)
	static function member(f:ClassField, t:Types):Dynamic {
		return switch f.kind {
			case FMethod(MethMacro): f.meta.has(":typescript.mount") ? {kind: "method", type: t.of(f.type), mount: true} : null;
			case FMethod(_) if (f.isExtern || f.overloads.get().length > 0): null;
			case FMethod(_): {kind: "method", type: t.of(f.type), neutral: f.meta.has(":neutral")};
			case FVar(AccInline, _):
				var v = constant(f);
				v == null ? null : {kind: "const", type: t.of(f.type), value: v};
			case FVar(read, write):
				{
					kind: "var",
					type: bytesKind(f, t.of(f.type)),
					get: read == AccCall ? "get_" + f.name : null,
					set: write == AccCall ? "set_" + f.name : null,
					readonly: write == AccNever || write == AccNo || write == AccCtor
				};
		}
	}

	// (a Bytes field typed for TypeScript as another kind of typed array: @:typescript.type("Uint8ClampedArray"))
	static function bytesKind(f:ClassField, type:Dynamic):Dynamic {
		var text = helder.tools.tsc.api.dts.TypeEmitter.typeMeta(f.meta);
		var bare:Dynamic = Reflect.hasField(type, "null") ? Reflect.field(type, "null") : type;
		if (text == null || !Reflect.hasField(bare, "bytes") || !~/^(Int8|Uint8|Uint8Clamped)Array$/.match(text)) return type;
		return bare == type ? {bytes: text} : {"null": {bytes: text}};
	}

	// a method's optional arguments' defaults, constants, on its type's
	// arguments (value: hxmc's call sites give them, not the callee)
	static function defaults(f:ClassField, type:Dynamic) {
		if (type == null || !f.kind.match(FMethod(_)) || !Reflect.hasField(type, "fn")) return;
		var e = try f.expr() catch (_:Dynamic) null;
		var args = switch e == null ? null : e.expr {
			case TFunction(tf): tf.args;
			case _: return;
		}
		var list:Array<Dynamic> = type.fn;
		for (i in 0...args.length) {
			if (i >= list.length || args[i].value == null) continue;
			var v = value(args[i].value);
			if (v != null) list[i].value = v;
		}
	}

	static function value(e:TypedExpr):Dynamic {
		while (e != null)
			switch e.expr {
				case TConst(TInt(i)): return i;
				case TConst(TFloat(s)): return Std.parseFloat(s);
				case TConst(TString(s)): return s;
				case TConst(TBool(b)): return b;
				case TUnop(OpNeg, false, x):
					var v:Dynamic = value(x);
					return Std.isOfType(v, Float) ? -v : null;
				case TBinop(op, a, b):
					var x:Dynamic = value(a), y:Dynamic = value(b);
					if (!Std.isOfType(x, Float) || !Std.isOfType(y, Float)) return null;
					return switch op {
						case OpDiv: x / y;
						case OpMult: x * y;
						case OpAdd: x + y;
						case OpSub: x - y;
						case _: null;
					}
				case TCast(x, null) | TParenthesis(x) | TMeta(_, x): e = x;
				case _: return null;
			}
		return null;
	}

	// an inline var's value (a number, a string, a Bool)
	static function constant(f:ClassField):Dynamic {
		var e = try f.expr() catch (_:Dynamic) null;
		while (e != null)
			switch e.expr {
				case TConst(TInt(i)): return i;
				case TConst(TFloat(s)): return Std.parseFloat(s);
				case TConst(TString(s)): return s;
				case TConst(TBool(b)): return b;
				case TCast(x, null) | TParenthesis(x) | TMeta(_, x): e = x;
				case _: return null;
			}
		return null;
	}

	// an @:events structure's fields by name (null: no such type)
	static function events(path:Null<String>, t:Types):Dynamic {
		if (path == null) return null;
		var o:Dynamic = {};
		switch Context.follow(Context.getType(path)) {
			case TAnonymous(a):
				for (f in a.get().fields)
					Reflect.setField(o, f.name, t.of(f.type));
			case _:
				return null;
		}
		return o;
	}

	// a renderer's contract, and the keep's expressions naming its functions and its runtime's
	static function renderer(path:String, t:Types, keep:Array<Expr>):Dynamic {
		var info = helder.app.view.HostMacro.reach(path);
		var rt = helder.app.view.HostMacro.runtime(path);
		var cls = switch Context.getType(path) {
			case TInst(c, _): c.get();
			case _: throw "unreachable";
		}
		var hpath = path.split(".");
		var functions:Dynamic = {};
		for (f in cls.statics.get())
			switch f.kind {
				case FMethod(MethMacro):
					Reflect.setField(functions, f.name, "macro");
				case FMethod(_) if (!f.isExtern):
					Reflect.setField(functions, f.name, "function");
					var n = f.name;
					keep.push(macro keep.push(@:privateAccess $p{hpath}.$n));
				case FVar(AccInline, _):
					Reflect.setField(functions, f.name, "const");
				case _:
			}
		var runtimeFunctions = [];
		switch Context.getType(rt.join(".")) {
			case TInst(c, _):
				for (f in c.get().statics.get())
					switch f.kind {
						case FMethod(MethNormal | MethInline) if (f.isPublic):
							runtimeFunctions.push(f.name);
							var n = f.name;
							keep.push(macro keep.push(@:privateAccess $p{rt}.$n));
						case FVar(_, _) if (f.name == "late"):
							keep.push(macro keep.push($p{rt}.late));
						case _:
					}
			case _:
		}
		var node = switch Context.follow(info.type) {
			case TInst(c, _): c.get().pack.concat([c.get().name]).join(".");
			case _: null;
		}
		// (a setter that is a macro: what it resolves, its table)
		var setters:Dynamic = null;
		if (Reflect.field(functions, "setter") == "macro" && Reflect.field(functions, "setterTable") == "macro") {
			var names:Dynamic = {}, prefixes:Dynamic = {}, fallback:Null<String> = null, values:Dynamic = {};
			for (row in table(macro @:privateAccess $p{hpath}.setterTable())) {
				// (an enum attribute: the keys a literal value is checked by, Tsx)
				if (row.type != null && row.keys != null) Reflect.setField(values, row.name, {type: row.type, keys: row.keys});
				var p = row.fn.split(".");
				keep.push(macro keep.push(@:privateAccess $p{p}));
				// (any: every name an attribute, as HTML's are; else a name none is, an error)
				if (row.name == "*") {
					fallback = row.fn;
					if (row.any == true) Reflect.setField(prefixes, "", row.fn);
				}
				else if (StringTools.endsWith(row.name, "*")) Reflect.setField(prefixes, row.name.substr(0, row.name.length - 1), row.fn);
				else Reflect.setField(names, row.name, row.fn);
			}
			setters = {names: names, prefixes: prefixes, fallback: fallback, values: values};
		}
		return {
			id: info.id,
			node: node,
			runtime: rt.join("."),
			runtimeFunctions: runtimeFunctions,
			elements: info.elements,
			events: events(info.events, t),
			neutral: info.neutral,
			native: info.native,
			markEnds: info.markEnds,
			functions: functions,
			setters: setters
		};
	}

	// (a macro's table: an array of {name, fn} strings)
	static function table(e:Expr):Array<{name:String, fn:String, ?type:String, ?keys:Array<String>, ?any:Bool}> {
		var typed = try Context.typeExpr(e) catch (_:Dynamic) return [];
		function str(x:TypedExpr):Null<String>
			return switch x.expr {
				case TConst(TString(s)): s;
				case TCast(y, _) | TParenthesis(y) | TMeta(_, y): str(y);
				case _: null;
			}
		return switch typed.expr {
			case TArrayDecl(items): [for (i in items) switch i.expr {
					case TObjectDecl(fields):
						var name = null, fn = null, type = null, keys:Null<Array<String>> = null, any = false;
						for (f in fields)
							switch f.name {
								case "name": name = str(f.expr);
								case "fn": fn = str(f.expr);
								case "type": type = str(f.expr);
								case "any": any = f.expr.expr.match(TConst(TBool(true)));
								case "keys":
									switch f.expr.expr {
										case TArrayDecl(ks): keys = [for (k in ks) str(k)].filter(k -> k != null);
										case _:
									}
								case _:
							}
						if (name == null || fn == null) continue;
						{name: name, fn: fn, type: type, keys: keys, any: any};
					case _: continue;
				}];
			case _: [];
		}
	}
}

// Haxe types as the manifest writes them (Manifest's format); the renderers
// they reach (ViewOf<R>) noted
class Types {
	public final views:Array<String> = [];

	var depth = 0;

	public function new() {}

	public function of(t:Type):Dynamic {
		if (depth > 12) return "Dynamic";
		depth++;
		var r = type(t);
		depth--;
		return r;
	}

	function type(t:Type):Dynamic {
		var v = helder.app.view.HostMacro.viewOf(t);
		if (v != null) {
			if (views.indexOf(v) < 0) views.push(v);
			return {view: v};
		}
		return switch t {
			case TMono(r): r.get() == null ? "Dynamic" : of(r.get());
			case TLazy(f): of(f());
			case TType(_.get() => {pack: [], name: "Null"}, [p]): {"null": of(p)};
			// (a typedef TypeScript gives untyped, its values parsed where Haxe takes them: StyleProps')
			case TType(d, _) if (d.get().meta.has(":typescript.dynamic")): "Dynamic";
			case TType(d, ps): of(d.get().type.applyTypeParameters(d.get().params, ps));
			case TAbstract(_.get() => a, ps):
				switch [a.pack.join("."), a.name] {
					case ["", "Int"]: "Int";
					case ["", "Float"]: "Float";
					case ["", "Bool"]: "Bool";
					case ["", "Void"]: "Void";
					case ["", "Any"]: "Dynamic";
					case ["", "Null"]: {"null": of(ps[0])};
					case ["helder.app.view.graph", "Read"]: {read: of(ps[0])};
					case _ if (a.meta.has(":coreType")): "Dynamic";
					case _:
						{
							"abstract": a.pack.concat([a.name]).join("."),
							params: [for (p in ps) of(p)],
							under: of(a.type.applyTypeParameters(a.params, ps)),
							values: a.meta.has(":enum") ? enumValues(a) : null
						};
				}
			case TInst(_.get() => c, ps):
				switch c.kind {
					case KTypeParameter(_): {param: c.name};
					case _ if (c.pack.length == 0 && c.name == "String"): "String";
					case _ if (c.pack.length == 0 && c.name == "Array"): {array: of(ps[0])};
					// (helder's bytes: a typed array sharing them, a Uint8Array unless the member's @:typescript.type names another)
					case _ if (c.pack.join(".") == "haxe.io" && c.name == "Bytes"): {bytes: "Uint8Array"};
					case _:
						var r = helder.app.view.HostMacro.rendered(t);
						if (r != null && views.indexOf(r) < 0) views.push(r);
						{"class": Modules.typePath(c), params: [for (p in ps) of(p)]};
				}
			case TFun(args, ret): {fn: [for (a in args) {name: a.name, opt: a.opt, t: of(a.t)}], ret: of(ret)};
			case TAnonymous(a): {anon: [for (f in a.get().fields) {name: f.name, opt: f.meta.has(":optional"), t: of(f.type)}]};
			case TEnum(e, _): {"enum": e.get().pack.concat([e.get().name]).join(".")};
			case TDynamic(_): "Dynamic";
		}
	}

	// an enum abstract's values (its constants', strings)
	public static function enumValues(a:AbstractType):Null<Array<String>> {
		if (a.impl == null) return null;
		var out = [];
		for (f in a.impl.get().statics.get())
			if (f.meta.has(":enum") || f.meta.has(":value")) {
				var e = try f.expr() catch (_:Dynamic) null;
				while (e != null)
					switch e.expr {
						case TConst(TString(s)):
							out.push(s);
							e = null;
						case TCast(x, _) | TParenthesis(x) | TMeta(_, x): e = x;
						case _: e = null;
					}
			}
		return out;
	}
}
#end
