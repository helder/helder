package engine;

// A site process without the process, for a test to speak for it
@:typescript
class SiteProcessTrial {
	@:typescript public final page:Int;

	// wasm has no site processes: nothing there handles what a page says
	@:typescript public static final native:Bool = #if (target.name == "hxmc" && hxmc.target != "wasm32-wasi") true #else false #end;

	final seen:Array<String> = [];
	final proc:SiteProcess;

	@:typescript public function new(siteKey:String, network:NetworkService) {
		proc = new SiteProcess(siteKey, network, 0, true, false);
		page = proc.allocPage({
			onFrame: (_, w, h, _, handle, _, _, file) -> seen.push('frame ${w}x$h ${handle ?? file}'),
			onCursor: _ -> {},
			onCopy: _ -> {},
			onState: msg -> seen.push('state ${msg.url}'),
			onSwap: (_, _) -> {},
			onLink: (url, _, nav) -> seen.push('link $url from ${nav.initiator}'),
			onFind: (_, _) -> {},
			onDownload: (url, _, _) -> seen.push('download $url'),
			onIframes: frames -> for (f in frames) seen.push('iframe ${f.url}'),
			onErr: _ -> {},
			onCrash: _ -> {},
			getUrl: () -> ""
		}, 100, 100, 1, true, false, true);
	}

	@:typescript public function say(line:String):Void {
		#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi") @:privateAccess proc.handleMessage(line); #end
	}

	// what got through to the tab
	@:typescript public function heard():String
		return seen.join("\n");

	@:typescript public function stored(origin:String, key:String):Null<String>
		return proc.network.local.get(SiteStore.topSiteOf(origin), origin, key);

	@:typescript public function hasDatabases():Bool
		return #if (target.name == "hxmc" && hxmc.target != "wasm32-wasi") @:privateAccess proc.databases != null #else false #end;

	// assigned to a site: false, it is one's already
	@:typescript public function assign(siteKey:String):Bool
		return try {
			proc.assign(siteKey);
			true;
		} catch (_:Dynamic) false;

	@:typescript public function close():Void
		proc.destroy();
}
