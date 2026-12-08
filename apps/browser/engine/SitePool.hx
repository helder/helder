package engine;

import helder.core.async.Async;

// Pool of site-isolated child processes (SiteKey -> SiteProcess) sharing a single
// browser-process NetworkService (shared HTTP cache, cookies, connection pool).
// Keeps 1 pre-warmed spare SiteProcess ready (Metal device + font catalog already
// initialized, like Chrome's spare renderer) so cross-site navigations skip cold boot.
class SitePool {
	public static final shared = new SitePool();

	public final siteStore:SiteStore;
	public final network:NetworkService;
	public var sandboxEnabled:Bool = true;
	public final onTrustListeners:Array<String->Bool->Void> = [];
	final bySite = new Map<String, SiteProcess>();
	final all:Array<SiteProcess> = [];
	var spare:Null<SiteProcess> = null;
	var maxProcesses:Int = 12;

	public function new(maxProcesses:Int = 12, ?siteStore:SiteStore) {
		BuildInfo.identify();
		this.siteStore = siteStore != null ? siteStore : SiteStore.shared;
		this.network = new NetworkService(67108864, 512, 12, this.siteStore);
		this.maxProcesses = maxProcesses > 1 ? maxProcesses : 12;
	}

	public function isTrusted(topSite:String):Bool {
		return siteStore.isTrusted(topSite);
	}

	public function listTrusted():Array<String> {
		return siteStore.listTrusted();
	}

	public function siteDataSizeBytes(topSite:String):Int {
		return siteStore.siteDataSizeBytes(topSite);
	}

	public function setClearOnClose(on:Bool):Void {
		siteStore.clearOnClose = on;
	}

	public function getClearOnClose():Bool {
		return siteStore.clearOnClose;
	}

	public function clearSiteData(topSite:String):Bool {
		var ts = topSite != null ? StringTools.trim(topSite).toLowerCase() : "";
		if (ts == "") return false;
		var trusted = siteStore.isTrusted(ts);
		network.purgeSiteCookies(ts);
		releaseData(ts);
		network.local.drop(ts);
		var ok = siteStore.clearSiteData(ts);
		if (ok) {
			for (p in all) p.cleared(ts);
			for (cb in onTrustListeners.copy()) cb(ts, trusted);
		}
		return ok;
	}

	public function trustSite(topSite:String):Bool {
		var ts = topSite != null ? StringTools.trim(topSite).toLowerCase() : "";
		if (ts == "") return false;
		network.promoteSiteCookies(ts);
		releaseData(ts);
		network.local.flush();
		var ok = siteStore.trustSite(ts);
		if (ok) {
			for (cb in onTrustListeners.copy()) cb(ts, true);
		}
		return ok;
	}

	public function forgetSite(topSite:String):Bool {
		var ts = topSite != null ? StringTools.trim(topSite).toLowerCase() : "";
		if (ts == "") return false;
		network.purgeSiteCookies(ts);
		releaseData(ts);
		network.local.drop(ts);
		var ok = siteStore.forgetSite(ts);
		if (ok) {
			for (p in all) p.cleared(ts);
			for (cb in onTrustListeners.copy()) cb(ts, false);
		}
		return ok;
	}

	function releaseData(topSite:String)
		for (p in all)
			p.releaseData(topSite);

	public function retainTab(topSite:String):Void {
		siteStore.retainTab(topSite);
	}

	public function releaseTab(topSite:String):Bool {
		var purged = siteStore.releaseTab(topSite);
		if (purged) {
			network.purgeSiteCookies(topSite);
			network.local.drop(topSite);
		}
		return purged;
	}

	// Pre-spawn 1 spare SiteProcess in the background so its headless GPU device
	// and font catalog are warm before the user navigates to a new site.
	public function warmSpare(hangMs:Int = 15000) {
		#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
		if (spare != null && !spare.dead) return;
		var sp = new SiteProcess(SiteProcess.SPARE, network, hangMs, sandboxEnabled);
		sp.onDead = p -> {
			if (spare == p) spare = null;
		};
		spare = sp;
		#end
	}

	// A process for a tab's page, its own: a process has one JavaScript realm and document, and a second tab of the
	// same site put its page in the first's. Frames of a site share one (frame), never a tab's.
	public function acquire(siteKey:String, hangMs:Int = 15000, frame = false):SiteProcess {
		var existing = frame ? bySite.get(siteKey) : null;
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
			sp.assign(siteKey);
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
		if (frame) {
			bySite.set(siteKey, sp);
			sp.onKey = old -> {
				if (bySite.get(old) == sp) bySite.remove(old);
				if (!bySite.exists(sp.siteKey)) bySite.set(sp.siteKey, sp);
			};
		}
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
		network.local.flush();
		siteStore.cleanup();
	}

	function remove(sp:SiteProcess) {
		if (bySite.get(sp.siteKey) == sp) bySite.remove(sp.siteKey);
		all.remove(sp);
	}
}
