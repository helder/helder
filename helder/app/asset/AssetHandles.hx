package helder.app.asset;

import helder.core.async.Async;
import helder.core.async.Node.Body;
import helder.web.assets.Assets;
import helder.web.assets.Assets.DevAssets;

// The program's assets: one handle per kind and path (Asset.image("a.png")
// twice is one load), each loaded by a task on the main thread's loop.
// Each kind's module (ImageAsset, FontAsset, BytesAsset, helder.scene's
// Model) gives its loader and how a reload's value takes the old one's
// place (swap: the old object changed in place and kept, or the new one).
// What else follows its file (how far it is, helder dev's changes):
// helder.web.assets.Assets.
class AssetHandles {
	static final handles = new Map<String, Asset<Dynamic>>();

	// the handle of key's asset of a kind, its load started when it is made
	// (load: the value from the bundle, or from disk under helder dev)
	@:noCompletion public static function handle<T>(kind:String, key:String, load:Body<T>, swap:(old:T, fresh:T) -> T, ?initial:Void->T):Asset<T> {
		var id = kind + ":" + key;
		var h:Null<Asset<T>> = cast handles.get(id);
		if (h != null) return h;
		var first = initial == null ? null : initial();
		var a = new Asset<T>(key);
		handles.set(id, a);
		Assets.onProgress(key, a.progressed);
		if (first == null) start(a, load, null) else a.resolve(first);
		// (a change helder dev sends: loaded again, put behind the same handle)
		Assets.onReload(key, () -> start(a, load, swap));
		return a;
	}

	static function start<T>(a:Asset<T>, load:Body<T>, swap:Null<(old:T, fresh:T) -> T>) {
		if (swap != null) a.refresh(true);
		Async.launch(load).onCompletion((v, e) -> {
			if (e != null || v == null) {
				var why = e?.message ?? "nothing loaded";
				// (a reload that failed: the last value stays)
				if (swap != null) {
					DevAssets.log('${a.key} not reloaded: $why');
					a.refresh(false);
				} else a.fail(why);
				return;
			}
			var old = a.peek();
			a.resolve(swap != null && old != null ? swap(old, v) : v);
			if (swap != null) DevAssets.log('${a.key} reloaded');
		});
	}
}
