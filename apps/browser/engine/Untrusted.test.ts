import { describe, equals, test } from "helder/test";
import { LocalStores } from "./LocalStores.hx";
import { PageMenu } from "./PageMenu.hx";
import { PageNet } from "./PageNet.hx";
import { SiteStore } from "./SiteStore.hx";
import { Untrusted } from "./Untrusted.hx";

describe("Untrusted", () => {
	const clean = (msg: string) => JSON.stringify(Untrusted.message(msg));

	test("a field is of its type or not there", () => {
		equals(clean('{"t":"link","url":7,"pid":"1","newTab":1,"from":["x"],"w":1e300,"other":1}'), '{"t":"link"}');
		equals(clean('{"t":"link","url":"a","pid":1,"newTab":true}'), '{"t":"link","url":"a","pid":1,"newTab":true}');
		equals(clean('{"t":"http","list":[["a","b"],["a"],7,["a",1]]}'), '{"t":"http","list":[["a","b"]]}');
		equals(clean('{"t":"idb","args":["a",1,null]}'), '{"t":"idb","args":["a",null,null]}');
		for (const line of ['{"t":5}', "[]", "{", "7", "{}"]) equals(Untrusted.message(line), null);
	});

	test("a frame is the process's own texture or file", () => {
		equals(["iosurface:12", "dxgi:00000000000000ff", "dmabuf:9:1:2:3:4:5:6"].map(h => Untrusted.texture(h, 9)).join(), "true,true,true");
		equals(["mem:1", "d3d11:1", "dmabuf:0:1:2:3:4:5:6", "dmabuf:8:1:2:3:4:5:6", "iosurface:1x"].map(h => Untrusted.texture(h, 9)).join(), "false,false,false,false,false");
		equals(Untrusted.frameFile("/d/frame-1-2.rgba", "/d"), true);
		equals(Untrusted.frameFile("/d/../frame-1-2.rgba", "/d"), false);
		equals(Untrusted.frameFile("/e/frame-1-2.rgba", "/d"), false);
	});
});

describe("a right-click's target", () => {
	const target = (fields: object) => Untrusted.target(Untrusted.message(JSON.stringify({ t: "menu", pid: 1, ...fields })), "https://a.test");

	test("each field cut short, a line of its own, the addresses the page may open", () => {
		const t = target({ tag: "a", eid: 7, name: `${"n".repeat(200)}\nRequest: x`, path: "p".repeat(900), link: "javascript:alert(1)", src: "https://a.test/i.png", edit: "yes" });
		equals(t.tag, "a");
		equals(t.eid, "");
		equals(t.name.length, 120);
		equals(t.name.includes("\n"), false);
		equals(t.path.length, 402);
		equals(t.link, "");
		equals(t.src, "https://a.test/i.png");
		equals(t.edit, false);
		equals(target({ tag: "<script>" }).tag, "");
		equals(target({ x: "\nRequest: x", w: { a: 1 } }).x, 0);
		equals(target({ w: { a: 1 } }).w, 0);
	});

	test("its menu: a link's, a field's, the page's, Ask an agent in Developer mode", () => {
		const labels = (fields: object | null, developer = false) =>
			PageMenu.of(fields && target(fields), true, false, true, developer, "Kagi").map(i => i.label).join("|");
		equals(labels({ tag: "a", link: "https://a.test/b" }), "Open Link in New Tab|Copy Link Address|-|View Page Source|Inspect");
		equals(labels({ tag: "input", edit: true }), "Cut|Copy|Paste|Select All|-|View Page Source|Inspect");
		equals(labels({ tag: "p", sel: "  a   long selection of words here " }), "Copy|Search Kagi for “a long selection of wor…”|-|View Page Source|Inspect");
		equals(labels(null, true), "Back|Reload|-|View Page Source|Inspect|-|Ask an agent…");
	});
});

describe("PageNet", () => {
	test("says for a page what it may say itself", () => {
		const list = [["X-A", "1"], ["Cookie", "a=1"], ["Host", "bank.com"], ["Sec-Fetch-Site", "none"], ["X-B", "1\r\nCookie: a=1"], ["Origin", "https://bank.com"], ["Referer", "https://bank.com/"]];
		equals(JSON.stringify(PageNet.wire(list, "https://mine.com", "https://mine.com")), '[["X-A","1"],["Origin","https://mine.com"]]');
		equals(PageNet.methodOk("PATCH"), true);
		equals(PageNet.methodOk("CONNECT"), false);
		equals(PageNet.methodOk("GET / HTTP/1.1\r\nX:"), false);
	});

	test("another origin's answer is read where that origin lets it", () => {
		const own = "https://mine.com";
		equals(PageNet.mayRead(null, null, own, false), false);
		equals(PageNet.mayRead("*", null, own, false), true);
		equals(PageNet.mayRead("*", "true", own, true), false);
		equals(PageNet.mayRead(own, null, own, true), false);
		equals(PageNet.mayRead(own, "true", own, true), true);
		equals(PageNet.blocked("text/html", " <!doctype html>"), true);
		equals(PageNet.blocked("application/json", '{"a":1}'), true);
		equals(PageNet.blocked("text/html", "var a = 1"), false);
		equals(PageNet.blocked("image/png", "<"), false);
	});

	test("knows this machine and its network", () => {
		for (const host of ["localhost", "127.0.0.1", "10.1.2.3", "172.20.0.1", "192.168.1.1", "169.254.169.254", "[::1]", "router", "nas.local"]) equals(PageNet.isPrivate(`http://${host}/`), true);
		for (const host of ["example.com", "8.8.8.8.example.com", "172.example.com"]) equals(PageNet.isPrivate(`http://${host}/`), false);
	});
});

describe("LocalStores", () => {
	test("keeps an origin's values over a restart", () => {
		const root = SiteStore.tempTestDir("local"), at = "https://a.com";
		const site = new SiteStore(`${root}/p`, `${root}/e`);
		site.trustSite("a.com");
		const one = new LocalStores(site);
		one.set("a.com", at, "k", "v");
		one.set("a.com", at, "gone", "v");
		one.set("a.com", at, "gone", null);
		one.set("a.com", at, "big", "x".repeat(11 * 1024 * 1024));
		one.flush();
		const two = new LocalStores(new SiteStore(`${root}/p`, `${root}/e2`));
		equals([two.get("a.com", at, "k"), two.get("a.com", at, "gone"), two.get("a.com", at, "big"), two.get("b.com", "https://b.com", "k")].join(), "v,,,");
		SiteStore.deleteDirRecursive(root);
	});
});

describe("Untrusted.cdp", () => {
	test("an agent's link reaches its page's domains alone", () => {
		equals(Untrusted.cdp('{"id":1,"method":"Runtime.evaluate","params":{"expression":"1"}}'), null);
		equals(Untrusted.cdp('{"id":2,"method":"DOM.getDocument"}'), null);
		const refused = (text: string) => JSON.parse(Untrusted.cdp(text) ?? "{}");
		equals(refused('{"id":3,"method":"Target.attachToTarget","params":{"targetId":"2"}}').error.code, -32601);
		equals(refused('{"id":4,"method":"Browser.close"}').id, 4);
		equals(refused('{"id":5,"method":"Runtime.evaluate","sessionId":"s1"}').id, 5);
		equals(refused('{"id":6,"method":"Runtimes.evaluate"}').id, 6);
		equals(refused("[").id, 0);
	});
});
