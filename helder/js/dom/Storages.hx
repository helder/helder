package helder.js.dom;

import helder.js.Lib.*;
import helder.js.dom.Bind.*;
import helder.js.dom.Bind.JsDom;
import helder.web.storage.Storage;

// The Web Storage API as a script sees it: localStorage (the app's own,
// helder.web.storage.Storage.local: kept between runs) and sessionStorage
// (the run's, in memory), each a Storage: getItem, setItem, removeItem,
// clear, key and length. (Not its named properties: localStorage.x is
// the object's own, not an item.)
@:access(helder.js.Builtins)
class Storages {
	public static function setup() {
		var p = iface("Storage", null);
		attr(p, "length", t -> (store(t).length : Float));
		op(p, "key", 1, (t, a) -> store(t).key(long(a[0])));
		op(p, "getItem", 1, (t, a) -> store(t).getItem(str(a[0])));
		op(p, "setItem", 2, (t, a) -> {
			store(t).setItem(str(a[0]), str(a[1]));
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
		Builtins.globals.set("localStorage", new JsDom(p, new Area(() -> Storage.local)));
		Builtins.globals.set("sessionStorage", new JsDom(p, new Area(() -> Storage.session)));
	}

	static function store(t:Dynamic):Storage
		return of(t, Area, "Storage").get();
}

// (a storage area: the current screen's store when asked, each screen's its own)
class Area {
	public final get:() -> Storage;

	public function new(get)
		this.get = get;
}
