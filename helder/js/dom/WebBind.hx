package helder.js.dom;

#if macro
import haxe.macro.Context;
import haxe.macro.Expr;
import haxe.macro.Type;

using haxe.macro.Tools;
#end

// A web interface as a script sees it, made from the Haxe class that
// implements it when compiled: its public members (not @:noCompletion
// ones) as WebIDL's attributes and operations on its prototype, their
// arguments converted as WebIDL converts them (numbers, strings,
// booleans, sequences, an interface's objects checked), what they give
// back as a script's values; its constructor where the class's is public
// (else "Illegal constructor"); each object one script object, kept on it
// (its `script` field). The one access layer: compiled TypeScript and a
// script read at run time reach helder's web APIs through it, each group
// installed where it is needed (its installer @:world.links its name).
class WebBind {
	// c's members on proto (an interface's prototype, its own or helder.engine.dom's)
	public static macro function members(proto:Expr, c:Expr):Expr {
		final cls = classOf(c), t = macro $p{classPath(cls)};
		final out:Array<Expr> = [macro final __p:helder.js.Values.JsObject = $proto];
		for (f in cls.fields.get()) {
			if (!f.isPublic || f.meta.has(":noCompletion") || StringTools.startsWith(f.name, "get_") || StringTools.startsWith(f.name, "set_")) continue;
			final name = f.name;
			switch [f.kind, f.type.follow()] {
				case [FVar(read, write), type]:
					final getter = macro t -> ${output(macro helder.js.dom.Bind.self(t, $t).$name, type, f)};
					final writable = !f.isFinal && (write.match(AccNormal | AccCall));
					out.push(writable ? macro helder.js.dom.Bind.attr(__p, $v{name}, $getter, (t, v) -> helder.js.dom.Bind.self(t, $t).$name = ${input(macro v, type, false, name)}) : macro helder.js.dom.Bind.attr(__p,
						$v{name}, $getter));
				case [FMethod(_), TFun(args, ret)]:
					var required = 0;
					for (a in args) if (!a.opt) required++;
					final values = [for (i in 0...args.length) input(macro helder.js.Lib.arg(a, $v{i}), args[i].t, args[i].opt, name)];
					final call = macro helder.js.dom.Bind.self(t, $t).$name($a{values});
					final body = isVoid(ret) ? macro {
						$call;
						return helder.js.Lib.undef();
					} : macro return ${output(call, ret, f)};
					final opCall = f.meta.has(":webbind.promise") ? macro helder.js.dom.Bind.promiseOp(__p, $v{name}, $v{required},
						(t, a) -> $body) : macro helder.js.dom.Bind.op(__p, $v{name}, $v{required}, (t, a) -> $body);
					out.push(opCall);
				case _:
			}
		}
		out.push(macro __p);
		return macro $b{out};
	}

	// An interface's prototype under parent's (null: Object's), c's members
	// on it, c's objects shown through it (register); constructed by customMake
	// if given, else c's constructor where it is public and not @:noCompletion
	public static macro function iface(name:String, parent:Expr, c:Expr, ?customArity:Expr, ?customMake:Expr):Expr {
		final cls = classOf(c), t = typePath(cls), tp = newPath(cls);
		final hasCustom = customMake != null && !customMake.expr.match(EConst(CIdent("null")));
		final ctor = cls.constructor?.get();
		var make = hasCustom ? customMake : macro null;
		if (!hasCustom && ctor != null && ctor.isPublic && !ctor.meta.has(":noCompletion")) switch ctor.type.follow() {
			case TFun(args, _):
				final values = [for (i in 0...args.length) input(macro helder.js.Lib.arg(a, $v{i}), args[i].t, args[i].opt, name)];
				make = macro (a, nt) -> {
					final x = new $tp($a{values});
					return x.script = new helder.js.dom.Bind.JsDom(helder.js.dom.Bind.protoFor(nt, $v{name}), x);
				};
			case _:
		}
		var arityExpr = customArity != null && !customArity.expr.match(EConst(CIdent("null"))) ? customArity : {
			var arity = 0;
			if (ctor != null) switch ctor.type.follow() {
				case TFun(args, _): for (a in args) if (!a.opt) arity++;
				case _:
			}
			macro $v{arity};
		};
		return macro {
			final p = helder.js.dom.Bind.iface($v{name}, $parent, $arityExpr, $make);
			helder.js.dom.WebBind.members(p, $c);
			helder.js.dom.Bind.register(x -> if (!Std.isOfType(x, $c)) null else {
				final o:$t = cast x;
				o.script ?? (o.script = new helder.js.dom.Bind.JsDom(p, o));
			});
			p;
		}
	}

	#if macro
	static function classOf(c:Expr):ClassType
		return switch Context.getType(c.toString()) {
			case TInst(r, _):
				final cls = r.get();
				cls;
			case _: Context.error('WebBind: ${c.toString()} is not a class', c.pos);
		}

	static function newPath(c:ClassType):TypePath
		return {pack: c.pack, name: c.module.split(".").pop(), sub: c.name == c.module.split(".").pop() ? null : c.name};

	static function typePath(c:ClassType):ComplexType
		return TPath(newPath(c));

	// (a class's dotted path, a module's sub-type's through its module)
	static function classPath(c:ClassType):Array<String> {
		final m = c.module.split(".").pop();
		return c.pack.concat(m == c.name ? [c.name] : [m, c.name]);
	}

	static function isVoid(t:Type):Bool
		return switch t.follow() {
			case TAbstract(_.get() => {name: "Void"}, _): true;
			case _: false;
		}

	// (a script's value as the Haxe type takes it, WebIDL's conversions; optional: undefined is null)
	static function input(v:Expr, type:Type, optional:Bool, where:String):Expr {
		var nullable = false;
		var t = type;
		while (true) switch t {
			case TAbstract(_.get() => {name: "Null"}, [inner]):
				nullable = true;
				t = inner;
			case TType(_, _) | TLazy(_): t = t.follow();
			case _: break;
		}
		final x = switch t {
			case TAbstract(_.get() => {name: "Float"}, _): macro helder.js.dom.Bind.num(__v);
			case TAbstract(_.get() => {name: "Int"}, _): macro helder.js.dom.Bind.long(__v);
			case TAbstract(_.get() => {name: "Bool"}, _): macro helder.js.dom.Bind.bool(__v);
			case TInst(_.get() => {name: "String", pack: []}, _): macro helder.js.dom.Bind.str(__v);
			case TInst(_.get() => {name: "Array", pack: []}, [e]):
				final each = input(macro __e, e, false, where);
				macro [for (__e in helder.js.dom.Bind.sequence(__v)) $each];
			case TInst(_.get() => {name: "Bytes", pack: ["haxe", "io"]}, _): macro helder.js.Interop.bytes(__v, $v{where});
			case TInst(r, _) if (r.get().pack[0] == "helder"):
				final c = r.get();
				macro helder.js.dom.Bind.of(__v, $p{classPath(c)}, $v{c.name}, $v{nullable || optional});
			case _: macro helder.js.Interop.toHaxe(__v);
		}
		// (WebIDL's: undefined an optional argument left out; null a nullable type's null, else converted)
		final ct = haxe.macro.TypeTools.toComplexType(t);
		final missing = nullable ? macro helder.js.Lib.same(__v, helder.js.Lib.undef()) || __v == null : macro helder.js.Lib.same(__v,
			helder.js.Lib.undef());
		return optional || nullable ? macro {
			final __v = $v;
			$missing ? (null : Null<$ct>) : ($x : Null<$ct>);
		} : macro {
			final __v = $v;
			$x;
		};
	}

	// (a Haxe value as a script's: numbers as doubles, bytes a typed array
	// sharing them (Uint8ClampedArray or ArrayBuffer where the member says so),
	// objects their script objects)
	static function output(v:Expr, type:Type, f:ClassField):Expr {
		final typed = f.meta.extract(":typescript.type");
		final tsType:Null<String> = typed.length > 0 && typed[0].params.length > 0 ? typed[0].params[0].getValue() : null;
		final clamped = tsType == "Uint8ClampedArray";
		final arrayBuf = f.meta.has(":webbind.arrayBuffer") || tsType == "ArrayBuffer";
		if (arrayBuf) return macro helder.js.dom.Bind.toArrayBuffer($v);
		return switch type.follow() {
			case TAbstract(_.get() => {name: "Int"}, _): macro ($v : Float);
			case TAbstract(_.get() => {name: "Float" | "Bool"}, _): v;
			case TInst(_.get() => {name: "Bytes", pack: ["haxe", "io"]}, _) if (clamped): macro helder.js.TypedArrays.ofBytes($v, helder.js.TypedArrays.UINT8C);
			case _: macro helder.js.Interop.toJs($v);
		}
	}
	#end
}
