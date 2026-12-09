import { describe, equals, test } from "helder/test";
import { NetworkService } from "./NetworkService.hx";
import { SiteProcessTrial } from "./SiteProcessTrial.hx";
import { SiteStore } from "./SiteStore.hx";

const group = describe("SiteProcess", () => {
	function trial(siteKey: string, body: (p: SiteProcessTrial, net: NetworkService) => void) {
		const root = SiteStore.tempTestDir("process");
		const net = new NetworkService(1024, 4, 1, new SiteStore(`${root}/p`, `${root}/e`));
		const p = new SiteProcessTrial(siteKey, net);
		body(p, net);
		p.close();
		SiteStore.deleteDirRecursive(root);
	}

	test("sets its own site's cookies, no other's", () => trial("https://mine.com", (p, net) => {
		for (const url of ["https://mine.com/", "https://a.mine.com/", "https://bank.com/"]) p.say(JSON.stringify({ t: "cookie_set", pid: p.page, url, raw: "a=1; path=/" }));
		equals(net.cookieHeaderFor("https://mine.com/", true, "mine.com"), "a=1");
		equals(net.cookieHeaderFor("https://a.mine.com/", true, "mine.com"), "a=1");
		equals(net.cookieHeaderFor("https://bank.com/", true, "bank.com"), "");
		equals(net.cookieHeaderFor("https://bank.com/", true, "mine.com"), "");
	}));

	test("writes its own site's storage, no other's", () => trial("https://mine.com", p => {
		for (const origin of ["https://mine.com", "https://bank.com", "https://mine.com/../../bank.com", "file://local"]) p.say(JSON.stringify({ t: "storage_set", origin, key: "k", text: "v", n: 1 }));
		equals(p.stored("https://mine.com", "k"), "v");
		equals(p.stored("https://bank.com", "k"), null);
		equals(p.stored("file://local", "k"), null);
	}));

	test("opens its own site's databases, no other's", () => trial("https://mine.com", p => {
		const ask = (origin: string) => p.say(JSON.stringify({ t: "idb", id: 1, origin, db: "d", op: "list", args: [] }));
		ask("https://bank.com");
		equals(p.hasDatabases(), false);
		ask("https://mine.com");
		equals(p.hasDatabases(), true);
	}));

	test("what a page says of itself is checked", () => trial("https://mine.com", p => {
		const say = (msg: object) => p.say(JSON.stringify({ pid: p.page, ...msg }));
		say({ t: "state", url: "https://bank.com/" });
		say({ t: "state", url: "https://mine.com/a" });
		say({ t: "link", url: "file:///etc/passwd", from: "https://mine.com/" });
		say({ t: "link", url: "https://bank.com/pay", from: "https://bank.com/" });
		say({ t: "download", url: "file:///etc/passwd" });
		say({ t: "iframes", frames: [{ url: "file:///etc/passwd" }, { url: "https://bank.com/" }] });
		say({ t: "frame", w: 10, h: 10, handle: "mem:4096" });
		say({ t: "frame", w: 10, h: 10, file: "/etc/passwd" });
		say({ t: "frame", w: 1000000, h: 10, handle: "iosurface:1" });
		say({ t: "frame", w: 10, h: 10, handle: "iosurface:1" });
		say({ t: "state", pid: p.page + 1, url: "https://mine.com/b" });
		equals(p.heard(), "state null\nstate https://mine.com/a\nlink https://bank.com/pay from about:blank\niframe https://bank.com/\nframe 10x10 iosurface:1");
	}));

	test("the spare is one site's, once", () => trial("__spare__", p => {
		equals(p.assign("https://mine.com"), true);
		equals(p.assign("https://bank.com"), false);
	}));
});
if (!SiteProcessTrial.native) group.skip();
