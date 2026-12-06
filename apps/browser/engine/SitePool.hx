package engine;

import helder.core.async.Async;

// Pool of site-isolated child processes (SiteKey -> SiteProcess) sharing a single
// browser-process NetworkService (shared HTTP cache, cookies, connection pool).
// Keeps 1 pre-warmed spare SiteProcess ready (Metal device + font catalog already
// initialized, like Chrome's spare renderer) so cross-site navigations skip cold boot.
class SitePool {
	public static final shared = new SitePool();

	public final network:NetworkService;
	public var sandboxEnabled:Bool = true;
	final bySite = new Map<String, SiteProcess>();
	final all:Array<SiteProcess> = [];
	var spare:Null<SiteProcess> = null;
	var maxProcesses:Int = 12;

	public function new(maxProcesses:Int = 12) {
		this.network = new NetworkService(67108864, 512, 12);
		this.maxProcesses = maxProcesses > 1 ? maxProcesses : 12;
	}

	// Pre-spawn 1 spare SiteProcess in the background so its headless GPU device
	// and font catalog are warm before the user navigates to a new site.
	public function warmSpare(hangMs:Int = 15000) {
		#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
		if (spare != null && !spare.dead) return;
		var sp = new SiteProcess("__spare__", network, hangMs, sandboxEnabled);
		sp.onDead = p -> {
			if (spare == p) spare = null;
		};
		spare = sp;
		#end
	}

	public function acquire(siteKey:String, hangMs:Int = 15000):SiteProcess {
		var existing = bySite.get(siteKey);
		if (existing != null && !existing.dead) return existing;

		pruneEmpty();
		if (all.length >= maxProcesses) {
			for (p in all.copy()) {
				if (p.pageCount == 0) {
					remove(p);
					p.destroy();
					if (all.length < maxProcesses) break;
				}
			}
		}

		// Adopt pre-warmed spare process if available (0 ms cold-start!)
		var sp:SiteProcess;
		if (spare != null && !spare.dead && spare.sandboxEnabled == sandboxEnabled) {
			sp = spare;
			spare = null;
			sp.siteKey = siteKey;
			sp.hangMs = hangMs > 0 ? hangMs : 15000;
			sp.onDead = p -> remove(p);
			// Pre-warm the next spare asynchronously so subsequent navigations stay instant
			Async.launch(_ -> {
				Async.delay(0.15);
				warmSpare(hangMs);
			});
		} else {
			sp = new SiteProcess(siteKey, network, hangMs, sandboxEnabled);
			sp.onDead = p -> remove(p);
		}
		bySite.set(siteKey, sp);
		all.push(sp);
		return sp;
	}

	public function release(sp:SiteProcess, pageId:Int) {
		sp.releasePage(pageId);
		if (sp.pageCount == 0 && sp.siteKey != "about:blank") {
			remove(sp);
			sp.destroy();
		}
	}

	public function pruneEmpty() {
		for (p in all.copy()) {
			if (p.dead || (p.pageCount == 0 && p.siteKey != "about:blank")) {
				remove(p);
				p.destroy();
			}
		}
	}

	public function shutdownAll() {
		if (spare != null) {
			spare.destroy();
			spare = null;
		}
		for (p in all.copy()) {
			p.destroy();
		}
		all.resize(0);
		bySite.clear();
	}

	function remove(sp:SiteProcess) {
		if (bySite.get(sp.siteKey) == sp) bySite.remove(sp.siteKey);
		all.remove(sp);
	}
}
