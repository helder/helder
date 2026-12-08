import { assert, describe, equals, test } from "helder/test";
import { Storage } from "../../../helder/web/storage/Storage.hx";
import { NetworkService } from "./NetworkService.hx";
import { SiteKey } from "./SiteKey.hx";
import { SiteStore } from "./SiteStore.hx";

describe("SiteKey.normalizeAddress", () => {
	test("a path is a local file, not a search", () => {
		equals(SiteKey.normalizeAddress("/tmp/my site/index.html"), "file:///tmp/my%20site/index.html");
		equals(SiteKey.normalizeAddress("example.com/a"), "https://example.com/a");
	});
});

describe("SiteStore.topSiteOf & originOf", () => {
	test("extracts eTLD+1 across subdomains, public suffixes, localhost, IPs, and file://", () => {
		equals(SiteStore.topSiteOf("https://auth.linear.app/x"), "linear.app");
		equals(SiteStore.topSiteOf("https://linear.app/issues"), "linear.app");
		equals(SiteStore.topSiteOf("https://sub.bbc.co.uk/news"), "bbc.co.uk");
		equals(SiteStore.topSiteOf("https://a.b.example.com.au/page"), "example.com.au");
		equals(SiteStore.topSiteOf("https://foo.bar.org.uk"), "bar.org.uk");
		equals(SiteStore.topSiteOf("https://shop.rakuten.co.jp/item"), "rakuten.co.jp");
		equals(SiteStore.topSiteOf("https://octocat.github.io/repo"), "octocat.github.io");
		equals(SiteStore.topSiteOf("http://localhost:3000/app"), "localhost");
		equals(SiteStore.topSiteOf("http://127.0.0.1:8080/test"), "127.0.0.1");
		equals(SiteStore.topSiteOf("http://[::1]:8080/test"), "[::1]");
		equals(SiteStore.topSiteOf("file:///Users/test/index.html"), "local");
		equals(SiteStore.topSiteOf("about:blank"), "");
		equals(SiteStore.topSiteOf("data:text/html,hi"), "");
		equals(SiteStore.topSiteOf(""), "");
	});

	test("normalizes origins", () => {
		equals(SiteStore.originOf("https://Auth.Linear.App:443/x"), "https://auth.linear.app");
		equals(SiteStore.originOf("http://example.com:80/a"), "http://example.com");
		equals(SiteStore.originOf("http://localhost:3000/a?b=1"), "http://localhost:3000");
		equals(SiteStore.originOf("http://[::1]:8080/a"), "http://[::1]:8080");
		equals(SiteStore.originOf("file:///tmp/a.html"), "file://local");
		equals(SiteStore.originOf("about:blank"), "");
	});
});

describe("SiteStore lifecycle", () => {
	test("ephemeral dir creation, live trustSite promotion, restart persistence, and forgetSite wipe", () => {
		const root = SiteStore.tempTestDir("lifecycle");
		const persistRoot = `${root}/persist`;
		const ephRoot = `${root}/ephemeral`;
		try {
			const store = new SiteStore(persistRoot, ephRoot);
			const topSite = "linear.app";
			const origin = "https://auth.linear.app";

			assert(!store.isTrusted(topSite));
			const ephOriginDir = store.originDir(topSite, origin);
			assert(ephOriginDir.startsWith(ephRoot));
			assert(SiteStore.pathExists(ephOriginDir));

			// Populate cookies.json, localStorage.json, and idb/
			SiteStore.atomicWriteString(`${ephOriginDir}/cookies.json`, '{"origin":"https://auth.linear.app","cookies":[]}');
			const ls = Storage.open("localStorage", ephOriginDir);
			ls.setItem("theme", "dark");
			const idb = store.idbDir(topSite, origin);
			SiteStore.atomicWriteString(`${idb}/meta.dat`, "v1");

			// Live-promote ephemeral -> persistent
			assert(store.trustSite(topSite));
			assert(store.isTrusted(topSite));
			assert(!SiteStore.pathExists(store.ephemeralSiteDir(topSite)));

			const persOriginDir = store.originDir(topSite, origin);
			assert(persOriginDir.startsWith(persistRoot));
			assert(SiteStore.pathExists(`${persOriginDir}/cookies.json`));
			assert(SiteStore.pathExists(`${persOriginDir}/localStorage.json`));
			assert(SiteStore.pathExists(`${persOriginDir}/idb/meta.dat`));

			const lsAfter = Storage.open("localStorage", persOriginDir);
			equals(lsAfter.getItem("theme"), "dark");
			equals(SiteStore.readText(`${persOriginDir}/idb/meta.dat`), "v1");

			// Simulate browser restart with a fresh SiteStore pointing at same persistentRoot
			const restarted = new SiteStore(persistRoot, `${root}/ephemeral-2`);
			assert(restarted.isTrusted(topSite));
			equals(restarted.siteDir(topSite), store.persistentSiteDir(topSite));

			// Seed stray ephemeral dir as well, then verify forgetSite wipes BOTH
			const strayEph = store.ephemeralSiteDir(topSite);
			SiteStore.ensureDirRecursive(strayEph);
			SiteStore.atomicWriteString(`${strayEph}/stray.txt`, "x");

			assert(store.forgetSite(topSite));
			assert(!store.isTrusted(topSite));
			assert(!SiteStore.pathExists(store.persistentSiteDir(topSite)));
			assert(!SiteStore.pathExists(store.ephemeralSiteDir(topSite)));

			const afterForget = new SiteStore(persistRoot, `${root}/ephemeral-3`);
			assert(!afterForget.isTrusted(topSite));
		} finally {
			SiteStore.deleteDirRecursive(root);
		}
	});

	test("releaseTab wipes untrusted site on last-tab close and preserves trusted site", () => {
		const root = SiteStore.tempTestDir("tabs");
		const persistRoot = `${root}/persist`;
		const ephRoot = `${root}/ephemeral`;
		try {
			const store = new SiteStore(persistRoot, ephRoot);

			// Untrusted site with 2 tabs
			store.retainTab("example.com");
			store.retainTab("example.com");
			const odir = store.originDir("example.com", "https://example.com");
			SiteStore.atomicWriteString(`${odir}/localStorage.json`, '{"a":"1"}');

			assert(!store.releaseTab("example.com"));
			assert(SiteStore.pathExists(odir));

			assert(store.releaseTab("example.com"));
			assert(!SiteStore.pathExists(store.ephemeralSiteDir("example.com")));

			// Trusted site with 1 tab
			store.trustSite("saved.dev");
			store.retainTab("saved.dev");
			const savedDir = store.originDir("saved.dev", "https://saved.dev");
			SiteStore.atomicWriteString(`${savedDir}/localStorage.json`, '{"k":"v"}');

			assert(!store.releaseTab("saved.dev"));
			assert(SiteStore.pathExists(`${savedDir}/localStorage.json`));

			// cleanup() removes entire ephemeral root while keeping persistent
			store.originDir("temp.org", "https://temp.org");
			assert(SiteStore.pathExists(ephRoot));
			store.cleanup();
			assert(!SiteStore.pathExists(ephRoot));
			assert(SiteStore.pathExists(`${savedDir}/localStorage.json`));
		} finally {
			SiteStore.deleteDirRecursive(root);
		}
	});

	test("NetworkService persists, partitions, promotes, reloads, and purges cookies via SiteStore", () => {
		const root = SiteStore.tempTestDir("net");
		const persistRoot = `${root}/persist`;
		const ephRoot = `${root}/ephemeral`;
		try {
			const store = new SiteStore(persistRoot, ephRoot);
			const net = new NetworkService(1024 * 1024, 64, 4, store);

			net.storeResponseCookies("https://auth.linear.app/login", [
				["Set-Cookie", "sid=abc123; Domain=linear.app; Path=/; HttpOnly; Max-Age=3600"]
			]);
			net.setCookieFromScript("https://linear.app/", "pref=compact; Path=/; Max-Age=3600");

			equals(net.cookieHeaderFor("https://linear.app/", true), "sid=abc123; pref=compact");
			equals(net.cookieHeaderFor("https://linear.app/", false), "pref=compact");

			// Partitioning: cookie under linear.app is NOT visible under other.com topSite
			equals(net.cookieHeaderFor("https://linear.app/", true, "other.com"), "");

			// Promote to persistent
			net.promoteSiteCookies("linear.app");
			assert(store.trustSite("linear.app"));

			// Simulate browser restart: new SiteStore + new NetworkService lazily restores cookies
			const store2 = new SiteStore(persistRoot, `${root}/ephemeral-2`);
			const net2 = new NetworkService(1024 * 1024, 64, 4, store2);
			equals(net2.cookieHeaderFor("https://linear.app/", true), "sid=abc123; pref=compact");

			// Forget & purge
			net2.purgeSiteCookies("linear.app");
			store2.forgetSite("linear.app");
			equals(net2.cookieHeaderFor("https://linear.app/", true), "");
		} finally {
			SiteStore.deleteDirRecursive(root);
		}
	});
});

describe("cookies", () => {
	const at = "https://github.com/login";
	function jar(lines: string[], url = at): NetworkService {
		const root = `${SiteStore.tempTestDir("jar")}`;
		const net = new NetworkService(1024, 4, 1, new SiteStore(`${root}/p`, `${root}/e`));
		net.storeResponseCookies(url, lines.map(l => ["set-cookie", l]));
		SiteStore.deleteDirRecursive(root);
		return net;
	}

	test("each Set-Cookie line is kept, as GitHub's sign-in sends them", () => {
		const net = jar([
			"_gh_sess=a%2Bb--c%3D%3D; path=/; HttpOnly; secure; SameSite=Lax",
			"_octo=GH1.1; expires=Wed, 08 Dec 2100 13:10:22 GMT; domain=.github.com; path=/; secure; SameSite=Lax",
			"__Host-user_session_same_site=s; path=/; HttpOnly; secure; SameSite=Strict"
		]);
		const all = "_gh_sess=a%2Bb--c%3D%3D; _octo=GH1.1; __Host-user_session_same_site=s";
		equals(net.cookieHeaderFor("https://github.com/session"), all);
		equals(net.cookieHeaderFor("https://gist.github.com/"), "_octo=GH1.1");
		equals(net.cookieHeaderFor("http://github.com/session"), "");
	});

	test("one that has expired is gone, Max-Age before Expires", () => {
		const net = jar(["a=1; Path=/", "b=2; Path=/", "c=3; Path=/; Max-Age=60; Expires=Thu, 01 Jan 1970 00:00:00 GMT"]);
		equals(net.cookieHeaderFor(at), "a=1; b=2; c=3");
		net.storeResponseCookies(at, [["set-cookie", "a=; Path=/; Expires=Thu, 01 Jan 1970 00:00:00 GMT"], ["set-cookie", "b=; Path=/; Max-Age=0"]]);
		equals(net.cookieHeaderFor(at), "c=3");
	});

	test("another site's page brings what SameSite lets it", () => {
		const net = jar(["s=1; Path=/; SameSite=Strict", "l=1; Path=/; SameSite=Lax", "n=1; Path=/; Secure; SameSite=None", "new=1; Path=/"]);
		equals(net.cookieHeaderFor(at, true, "github.com", "GET"), "l=1; n=1; new=1");
		equals(net.cookieHeaderFor(at, true, "github.com", "POST"), "n=1; new=1");
	});

	test("a prefix keeps its promise", () => {
		const net = jar(["__Host-a=1; Path=/", "__Host-b=1; Secure; Path=/; Domain=github.com", "__Host-c=1; Secure", "__Secure-d=1; Path=/", "e=1; SameSite=None"]);
		equals(net.cookieHeaderFor(at), "");
		equals(jar(["a=1; Secure; Path=/"], "http://github.com/").cookieHeaderFor(at), "");
		equals(jar(["a=1; Secure; Path=/"], "http://127.0.0.1:80/").cookieHeaderFor("http://127.0.0.1:80/"), "a=1");
	});
});
