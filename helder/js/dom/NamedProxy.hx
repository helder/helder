package helder.js.dom;

import helder.js.Lib.*;
import helder.js.Objects;
import helder.js.Values;
import helder.js.dom.Bind.*;
import helder.js.dom.Bind.JsDom;

// What a legacy platform object's named properties are over
typedef NamedProperties = {
	function get(name:String):Null<String>;
	function set(name:String, value:String):Void;
	function remove(name:String):Void;
	function names():Array<String>;
}

// A platform object with a named getter, setter and deleter (WebIDL 3.10:
// DOMStringMap, Storage): a Proxy over its JsDom. overrides: its names come
// before its interface's members ([LegacyOverrideBuiltIns]).
@:access(helder.js.Builtins)
class NamedProxy {
	public static function make(target:JsDom, by:NamedProperties, overrides:Bool):Dynamic {
		Builtins.installProxy();
		var proxy = Builtins.globals.get("Proxy"), handler = new JsObject(Builtins.ObjectProto);
		function trap(name:String, arity:Int, f:(Dynamic, Null<String>, Dynamic) -> Dynamic)
			handler.setOwn(name, Builtins.native(name, arity, (_, a, _) -> guard(() -> {
				var k:Dynamic = arg(a, 1);
				f(k, Std.isOfType(k, String) && !Symbols.isSymbolKey(k) ? k : null, arg(a, 2));
			})));
		function find(name:Null<String>):Null<String>
			return name == null || !overrides && has(target, name) ? null : by.get(name);
		trap("get", 3, (k, name, _) -> find(name) ?? get(target, k));
		trap("set", 4, (k, name, v) -> {
			if (name == null) put(target, k, v) else by.set(name, str(v));
			true;
		});
		trap("defineProperty", 3, (k, name, d) -> {
			if (name == null) return Objects.defineResult(target, key(k), d);
			if (has(d, "get") || has(d, "set")) return false;
			by.set(name, str(getNamed(d, "value")));
			true;
		});
		trap("has", 2, (k, name, _) -> find(name) != null || has(target, k));
		trap("deleteProperty", 2, (k, name, _) -> {
			if (name == null) return removeResult(target, key(k));
			if (find(name) != null) by.remove(name);
			true;
		});
		trap("ownKeys", 1, (_, _, _) -> array([for (n in by.names()) if (overrides || !has(target, n)) (n : Dynamic)].concat([
			for (k in Objects.ownPropertyKeys(target)) @:privateAccess helder.js.Proxies.jsKey(k)
		])));
		trap("getOwnPropertyDescriptor", 2, (k, name, _) -> {
			var v = find(name);
			v == null ? Objects.descriptor(target, key(k)) : object(["value", "writable", "enumerable", "configurable"], [v, true, true, true]);
		});
		return construct(proxy, [target, handler], proxy);
	}

	// (an operation's `this`: the object behind its proxy)
	public static function behind(t:Dynamic):Dynamic
		return Std.isOfType(t, helder.js.Proxies.JsProxy) ? (cast t : helder.js.Proxies.JsProxy).parts.target : t;
}
