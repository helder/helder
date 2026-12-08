package helder.js.dom;

import helder.js.Lib.*;
import helder.js.dom.Bind.*;
import helder.js.dom.Bind.JsDom;
import helder.web.storage.Storage;

// The Web Storage API as a script sees it: localStorage (the app's own,
// helder.web.storage.Storage.local: kept between runs) and sessionStorage
// (the run's, in memory), each a Storage: getItem, setItem, removeItem,
// clear, key and length, and in a browser its items as properties
// (localStorage.x; a compiled program's is the object's own, not an item:
// it links no Proxy).
@:access(helder.js.Builtins)
class Storages {
	public static function setup() {
		var p = iface("Storage", null);
		attr(p, "length", t -> (store(t).length : Float));
		op(p, "key", 1, (t, a) -> store(t).key(long(a[0])));
		op(p, "getItem", 1, (t, a) -> store(t).getItem(str(a[0])));
		op(p, "setItem", 2, (t, a) -> {
			write(store(t), str(a[0]), str(a[1]));
			return undef();
		});
		op(p, "removeItem", 1, (t, a) -> {
			store(t).removeItem(str(a[0]));
			return undef();
		});
		op(p, "clear", 0, (t, _) -> {
			store(t).clear();
			return undef();
		});
		Builtins.globals.set("localStorage", object(new Area(() -> Storage.local)));
		Builtins.globals.set("sessionStorage", object(new Area(() -> Storage.session)));
	}

	static function object(area:Area):Dynamic {
		var o = new JsDom(proto("Storage"), area);
		#if helder.eval
		return NamedProxy.make(o, {
			get: k -> area.get().getItem(k),
			set: (k, v) -> write(area.get(), k, v),
			remove: k -> area.get().removeItem(k),
			names: () -> area.get().keys()
		}, false);
		#else
		return o;
		#end
	}

	// (a page's store holds 5M characters, as browsers' do)
	static function write(s:Storage, key:String, value:String) {
		#if helder.eval
		var size = key.length + value.length;
		for (k => v in @:privateAccess s.values) if (k != key) size += k.length + v.length;
		if (size > 5242880) throw new helder.engine.dom.DOMException("Setting the value of '" + key + "' exceeded the quota.", "QuotaExceededError");
		#end
		s.setItem(key, value);
	}

	static function store(t:Dynamic):Storage
		return of(#if helder.eval NamedProxy.behind(t) #else t #end, Area, "Storage").get();
}

// (a storage area: the current screen's store when asked, each screen's its own)
class Area {
	public final get:() -> Storage;

	public function new(get)
		this.get = get;
}
