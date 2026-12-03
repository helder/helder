package helder.web.assets;

import helder.core.async.Async;
import helder.core.async.Node.Body;

// The program's files as it loads them (Files: from the bundle, or from
// disk under helder dev): how far each one's load is, a change helder dev
// sends (each key's reloads), what follows the loads (watch), and loads
// polled by a program (track). The handles of each kind are app's
// (helder.app.asset.AssetHandles: Asset.image("a.png") twice is one load);
// a CSS module's sheet reloads through reloadable alone.
class Assets {
	static final reloads = new Map<String, Array<Void->Void>>();
	static final pending:Array<Void->Bool> = [];
	// (what follows each key's load: its handles, told how far its file is)
	static final progress = new Map<String, Array<(loaded:Int, total:Int) -> Void>>();
	// (what follows the loads: AssetGroups)
	static final watchers:Array<Void->Void> = [];

	// f told how far key's file is, each time it is read (Files.read)
	@:noCompletion public static function onProgress(key:String, f:(loaded:Int, total:Int) -> Void) {
		var list = progress.get(key);
		if (list == null) progress.set(key, list = []);
		list.push(f);
	}

	// f run when helder dev sends a change of key's file (dev builds only)
	@:noCompletion public static function onReload(key:String, f:Void->Void) {
		#if hxmc.dev
		var list = reloads.get(key);
		if (list == null) reloads.set(key, list = []);
		list.push(f);
		DevAssets.listen();
		#end
	}

	// key's file loaded again when helder dev sends a change, given to apply
	// (a CSS module's sheet); nothing outside dev builds
	@:noCompletion public static function reloadable(key:String, load:Body<haxe.io.Bytes>, apply:haxe.io.Bytes->Void) {
		onReload(key, () -> Async.launch(load).onCompletion((v, e) -> {
			if (e != null || v == null) DevAssets.log('$key not reloaded: ${e?.message ?? "nothing loaded"}') else {
				apply(v);
				DevAssets.log('$key reloaded');
			}
		}));
	}

	// how much of key's file is here (Files.read's): its handles told
	@:noCompletion public static function progressed(key:String, loaded:Int, total:Int) {
		var list = progress.get(key);
		if (list != null) for (f in list)
			f(loaded, total);
	}

	// f run after each change to a load (bytes arrived, a value, a
	// failure); the function that stops it
	@:noCompletion public static function watch(f:Void->Void):Void->Void {
		watchers.push(f);
		return () -> watchers.remove(f);
	}

	@:noCompletion public static function changed() {
		for (w in watchers.copy())
			w();
	}

	// key's file changed (helder dev): its handles loaded again; whether any is
	@:noCompletion public static function reload(key:String):Bool {
		var list = reloads.get(key);
		if (list == null) return false;
		for (f in list)
			f();
		return true;
	}

	// the key in an asset's marker (AssetMacro's: Bundle.marker)
	@:noCompletion public static function key(marker:String):String
		return marker.substring(Bundle.MARK.length + "key:".length, marker.length - 1);

	// a load polled until it returns true
	public static function track(poll:Void->Bool) {
		if (!poll()) pending.push(poll);
	}

	// advances the loads (Stages.frame calls it): the polled ones, and the
	// main loop turned once without waiting where no App.run turns it (a
	// program's own loop, a test); the number of polled loads still going
	public static function poll():Int {
		var i = 0;
		while (i < pending.length)
			if (pending[i]()) pending.splice(i, 1) else i++;
		var l = helder.core.async.Driven.MainLoop.main;
		if (l != null && !l.turning) l.turn(0);
		return pending.length;
	}

	// the keys of the files built into this executable (desktop: its
	// resources, Bundle; the files the program uses after dead code
	// elimination, when helder's CLI built it), sorted; null elsewhere (the
	// files are beside it: the APK's, the app's, the page's)
	public static function bundled():Null<Array<String>> {
		#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi" && hxmc.target != "android-arm64" && hxmc.target != "android-x86_64" && hxmc.target != "ios-arm64" && hxmc.target != "ios-sim-arm64")
		var out = [for (n in hxmc.NativeResource.names()) if (StringTools.startsWith(n, Bundle.PREFIX)) n.substr(Bundle.PREFIX.length)];
		out.sort(Reflect.compare);
		return out;
		#else
		return null;
		#end
	}
}

// helder dev's side: the changes it sends (natively the devtools
// protocol's notification Assets.changed {key} on the dev connection; on the
// web the page's, from its WebSocket, which calls the module), in dev
// builds only
@:noCompletion class DevAssets {
	@:noCompletion public static function log(s:String)
		Sys.stderr().writeString("helder.web.assets: " + s + "\n");

	#if hxmc.dev
	static var listening = false;

	static function changed(key:String)
		if (!Assets.reload(key)) log('$key changed: not loaded by this build');

	#if (hxmc.target == "wasm32-wasi")
	// (the page calls it when a file changed: the keys it has, taken)
	@:hxmc.callback static function webChanged():Int {
		var n;
		while ((n = DevWebAssets.asset_length()) >= 0) {
			var b = haxe.io.Bytes.alloc(n);
			hxmc.unsafe.Arena.scoped(a -> {
				var p = a.alloc(n + 1, 1);
				DevWebAssets.asset_take(p);
				hxmc.unsafe.BytesPtr.copyIn(b, 0, p, n);
			});
			changed(b.toString());
		}
		return 0;
	}
	#end

	public static function listen() {
		if (listening) return;
		listening = true;
		#if (hxmc.target == "wasm32-wasi")
		DevWebAssets.asset_register(hxmc.unsafe.Callback.addr(webChanged));
		#elseif (target.name == "hxmc")
		helder.core.dev.Agent.method("Assets.changed", p -> {
			changed(p.key);
			return {};
		});
		#end
	}
	#end
}

#if (hxmc.dev && hxmc.target == "wasm32-wasi")
// the page's side under helder dev (page.html): the keys of the files that
// changed, in order, and the function it calls then (a @:hxmc.callback ():Int)
@:hxmc.c @:hxmc.fast @:hxmc.lib("hxmc_dev") extern class DevWebAssets {
	static function asset_register(f:hxmc.unsafe.Ptr):Void;
	// the next key's UTF-8 length (-1: none), its bytes into p (then the next)
	static function asset_length():Int;
	static function asset_take(p:hxmc.unsafe.Ptr):Void;
}
#end
