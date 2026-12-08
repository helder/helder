package helder.js;

import helder.js.Values;
import helder.js.Lib.*;

class JsWeakRef extends JsObject {
	public var held:Dynamic;
	public function new(proto:JsObject, held:Dynamic) {
		super(proto);
		this.held = held;
	}
}

class JsRegistry extends JsObject {
	public final tokens:Array<Dynamic> = [];
}

// WeakRef and FinalizationRegistry. The weak collections hold their keys
// strongly, and these their targets: a target is never collected, so a
// registry's callback never runs, as the specification lets a host do.
@:access(helder.js.Builtins)
class Weaks {
	// (CanBeHeldWeakly: an object, or a symbol that is not registered)
	public static function holdable(v:Dynamic):Bool
		return isObject(v) || Std.isOfType(v, Symbols.JsSymbol) && !Symbols.registered(v);

	public static function setup():Void {
		var ref = new JsObject(Builtins.ObjectProto), registry = new JsObject(Builtins.ObjectProto);
		Builtins.constructor("WeakRef", 1, ref, (_, a, nt) -> {
			if (nt == undef()) error("TypeError", "Constructor WeakRef requires 'new'");
			if (!holdable(arg(a, 0))) error("TypeError", "WeakRef: invalid target");
			return new JsWeakRef(protoFrom(nt, ref), a[0]);
		});
		Builtins.fixed(ref, "deref", 0, (t, _, _, _) ->
			Std.isOfType(t, JsWeakRef) ? (t : JsWeakRef).held : error("TypeError", "WeakRef.prototype.deref called on incompatible receiver"));
		ref.setOwn(Symbols.toStringTag, "WeakRef", Attr.HIDDEN | Attr.READONLY);

		function self(t:Dynamic):JsRegistry return Std.isOfType(t, JsRegistry) ? t : error("TypeError", "Receiver is not a FinalizationRegistry");
		Builtins.constructor("FinalizationRegistry", 1, registry, (_, a, nt) -> {
			if (nt == undef()) error("TypeError", "Constructor FinalizationRegistry requires 'new'");
			Builtins.callback(arg(a, 0));
			return new JsRegistry(protoFrom(nt, registry));
		});
		Builtins.fixed(registry, "register", 2, (t, target:Dynamic, held:Dynamic, token:Dynamic) -> {
			var r = self(t);
			if (!holdable(target)) error("TypeError", "FinalizationRegistry.prototype.register: invalid target");
			if (sameValue(target, held)) error("TypeError", "FinalizationRegistry.prototype.register: target and holdings must not be same");
			if (holdable(token)) r.tokens.push(token);
			else if (!same(token, undef())) error("TypeError", "Invalid unregister token");
			return undef();
		});
		Builtins.fixed(registry, "unregister", 1, (t, token:Dynamic, _, _) -> {
			var r = self(t), found = false;
			if (!holdable(token)) error("TypeError", "Invalid unregister token");
			while (r.tokens.remove(token)) found = true;
			return found;
		});
		registry.setOwn(Symbols.toStringTag, "FinalizationRegistry", Attr.HIDDEN | Attr.READONLY);
	}
}
