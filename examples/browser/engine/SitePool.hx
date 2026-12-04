package engine;

// Pool of site-isolated child processes (SiteKey -> SiteProcess) sharing a single
// browser-process NetworkService (shared HTTP cache, cookies, connection pool).
// Same-site tabs share one SiteProcess (one GPU Device + font/tile atlas);
// cross-site navigations swap to the target site's process.
class SitePool {
	public static final shared = new SitePool();

	public final network:NetworkService;
	public var sandboxEnabled:Bool = true;
	final bySite = new Map<String, SiteProcess>();
	final all:Array<SiteProcess> = [];
	var maxProcesses:Int = 12;

	public function new(maxProcesses:Int = 12) {
		this.network = new NetworkService();
		this.maxProcesses = maxProcesses > 1 ? maxProcesses : 12;
	}

	public function acquire(siteKey:String, hangMs:Int = 15000):SiteProcess {
		var existing = bySite.get(siteKey);
		if (existing != null && !existing.dead) return existing;

		// Evict any empty idle processes before spawning a new one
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

		var sp = new SiteProcess(siteKey, network, hangMs, sandboxEnabled);
		sp.onDead = p -> remove(p);
		bySite.set(siteKey, sp);
		all.push(sp);
		return sp;
	}

	public function release(sp:SiteProcess, pageId:Int) {
		sp.releasePage(pageId);
		// Keep a single warm about:blank process around for instant new tabs,
		// and destroy other site processes once their last page closes.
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
