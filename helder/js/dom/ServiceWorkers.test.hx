package helder.js.dom;

import helder.js.Groups;
import helder.js.Promises;
import helder.js.Seed;
import helder.js.eval.Eval;
import helder.tools.test.Test;
import helder.web.host.ServiceWorkerHost;

private function boot(url = "https://app.test/index.html") {
	Promises.eventHost = null;
	Seed.libInit();
	Groups.installEvery();
	Eval.install();
	var doc = new helder.engine.dom.DOMImplementation().createHTMLDocument();
	doc.url = url;
	Dom.adopt(doc);
}

private function runAsync(js:String):String {
	Eval.run('globalThis.__done = false; globalThis.__out = ""; globalThis.__err = null;');
	Eval.run(js);
	Promises.drain();
	if (!Eval.run('globalThis.__done')) Promises.runEventLoop();
	var err:Dynamic = Eval.run('globalThis.__err');
	if (err != null) throw 'JS error: $err';
	var done:Bool = Eval.run('globalThis.__done');
	if (!done) throw "Async ServiceWorker/Cache test did not complete";
	return Eval.run('String(globalThis.__out)');
}

private function makeTempDir(tag:String):String {
	var base = "bin/test/helder-sw-cache-test-" + tag + "-" + Std.int(haxe.Timer.stamp() * 1000000);
	#if sys
	if (!sys.FileSystem.exists(base)) sys.FileSystem.createDirectory(base);
	#end
	return base;
}

private function removeDir(dir:String):Void {
	#if sys
	if (dir == null || !sys.FileSystem.exists(dir)) return;
	for (entry in sys.FileSystem.readDirectory(dir)) {
		var p = dir + "/" + entry;
		try {
			if (sys.FileSystem.isDirectory(p)) removeDir(p) else sys.FileSystem.deleteFile(p);
		} catch (_:Dynamic) {}
	}
	try sys.FileSystem.deleteDirectory(dir) catch (_:Dynamic) {}
	#end
}

function tests() {
	var prevHost:Dynamic = null;
	var prevFetch:Null<String->Null<String>> = null;

	beforeEach(() -> {
		prevHost = Promises.eventHost;
		prevFetch = ServiceWorkers.fetch;
		boot();
		CacheStorage.setStorageDir(null);
		CacheStorage.reset();
		ServiceWorkers.reset();
		ServiceWorkers.fetch = null;
	});

	afterEach(() -> {
		ServiceWorkers.reset();
		ServiceWorkers.fetch = prevFetch;
		CacheStorage.setStorageDir(null);
		CacheStorage.reset();
		Promises.eventHost = prevHost;
	});

	describe("CacheStorage & Cache API", () -> {
		test("open, put, match, matchAll, keys, delete, and repeated reads return fresh Response bodies", () -> {
			var out = runAsync('
				(async () => {
					const hasBefore = await caches.has("v1");
					const c1 = await caches.open("v1");
					const c2 = await caches.open("v2");
					const hasAfter = await caches.has("v1");
					const names = await caches.keys();

					await c1.put("https://app.test/hello", new Response("hello world", {
						status: 200,
						headers: { "content-type": "text/plain", "x-cache": "v1" }
					}));
					await c1.put("https://app.test/item?a=1", new Response(JSON.stringify({ n: 1 }), {
						headers: { "content-type": "application/json" }
					}));
					await c1.put("https://app.test/item?a=2", new Response(JSON.stringify({ n: 2 }), {
						headers: { "content-type": "application/json" }
					}));
					await c2.put("https://app.test/hello", new Response("from v2"));

					// Repeated match() calls must each return a fresh readable Response body.
					const r1 = await c1.match("https://app.test/hello");
					const r2 = await c1.match("https://app.test/hello");
					const t1 = await r1.text();
					const t2 = await r2.text();

					// ignoreSearch matching & matchAll
					const exactMiss = await c1.match("https://app.test/item");
					const ignoredHit = await c1.match("https://app.test/item", { ignoreSearch: true });
					const ignoredJson = await ignoredHit.json();
					const allItems = await c1.matchAll("https://app.test/item", { ignoreSearch: true });

					// CacheStorage.match with and without cacheName
					const firstCache = await (await caches.match("https://app.test/hello")).text();
					const secondCache = await (await caches.match("https://app.test/hello", { cacheName: "v2" })).text();

					// keys() & delete()
					const reqKeys = await c1.keys();
					const delOk = await c1.delete("https://app.test/item?a=1");
					const delMiss = await c1.delete("https://app.test/item?a=1");
					const keysAfter = await c1.keys();
					const delCache = await caches.delete("v2");
					const namesAfter = await caches.keys();

					globalThis.__out = [
						hasBefore, hasAfter, names.join(","),
						t1, t2, r1.headers.get("x-cache"),
						exactMiss === undefined, ignoredJson.n, allItems.length,
						firstCache, secondCache,
						reqKeys.length, delOk, delMiss, keysAfter.length,
						delCache, namesAfter.join(",")
					].join("|");
					globalThis.__done = true;
				})().catch(e => { globalThis.__err = String(e); globalThis.__done = true; });
			');
			equals(out, "false|true|v1,v2|hello world|hello world|v1|true|1|2|hello world|from v2|3|true|false|2|true|v1");
		});

		test("ignoreMethod and ignoreVary options", () -> {
			var out = runAsync('
				(async () => {
					const c = await caches.open("vary-cache");
					const reqEn = new Request("https://app.test/greet", { headers: { "Accept-Language": "en" } });
					await c.put(reqEn, new Response("Hello", { headers: { "Vary": "Accept-Language" } }));

					const postMiss = await c.match(new Request("https://app.test/greet", { method: "POST", headers: { "Accept-Language": "en" } }));
					const postHit = await c.match(new Request("https://app.test/greet", { method: "POST", headers: { "Accept-Language": "en" } }), { ignoreMethod: true });

					const frMiss = await c.match(new Request("https://app.test/greet", { headers: { "Accept-Language": "fr" } }));
					const frIgnoreVary = await c.match(new Request("https://app.test/greet", { headers: { "Accept-Language": "fr" } }), { ignoreVary: true });

					globalThis.__out = [
						postMiss === undefined,
						await postHit.text(),
						frMiss === undefined,
						await frIgnoreVary.text()
					].join("|");
					globalThis.__done = true;
				})().catch(e => { globalThis.__err = String(e); globalThis.__done = true; });
			');
			equals(out, "true|Hello|true|Hello");
		});

		test("disk persistence round-trip via CacheStorage.setStorageDir", () -> {
			var dir = makeTempDir("persist");
			try {
				CacheStorage.setStorageDir(dir);
				var written = runAsync('
					(async () => {
						const c = await caches.open("disk-v1");
						await c.put("https://app.test/data.json", new Response(JSON.stringify({ ok: true, count: 42 }), {
							status: 201,
							statusText: "Created",
							headers: { "content-type": "application/json", "x-persisted": "yes" }
						}));
						globalThis.__out = "saved";
						globalThis.__done = true;
					})().catch(e => { globalThis.__err = String(e); globalThis.__done = true; });
				');
				equals(written, "saved");

				// Drop in-memory state and reopen from the same storage directory.
				CacheStorage.setStorageDir(null);
				var emptyCheck = runAsync('
					(async () => {
						globalThis.__out = String(await caches.has("disk-v1"));
						globalThis.__done = true;
					})().catch(e => { globalThis.__err = String(e); globalThis.__done = true; });
				');
				equals(emptyCheck, "false");

				CacheStorage.setStorageDir(dir);
				var loaded = runAsync('
					(async () => {
						const has = await caches.has("disk-v1");
						const res = await caches.match("https://app.test/data.json");
						const body = await res.json();
						globalThis.__out = [has, res.status, res.headers.get("x-persisted"), body.ok, body.count].join("|");
						globalThis.__done = true;
					})().catch(e => { globalThis.__err = String(e); globalThis.__done = true; });
				');
				equals(loaded, "true|201|yes|true|42");
			} catch (e:Dynamic) {
				removeDir(dir);
				throw e;
			}
			removeDir(dir);
		});
	});

	describe("ServiceWorker lifecycle, interception, messaging, and host hook", () -> {
		test("register -> install + waitUntil(caches) -> skipWaiting -> activate + clients.claim -> controllerchange -> fetch interception -> postMessage -> unregister", () -> {
			ServiceWorkers.fetch = url -> switch url {
				case "https://app.test/sw.js":
					'
					const log = [];
					const isIsolated = (typeof window === "undefined") && (typeof document === "undefined") && (self === globalThis);

					self.addEventListener("install", (event) => {
						log.push("install");
						event.waitUntil(
							caches.open("sw-v1").then(cache =>
								cache.put("https://app.test/cached.txt", new Response("from-sw-cache", {
									status: 200,
									headers: { "x-source": "cache" }
								}))
							)
						);
						self.skipWaiting();
					});

					self.addEventListener("activate", (event) => {
						log.push("activate");
						event.waitUntil(self.clients.claim());
					});

					self.addEventListener("fetch", (event) => {
						const url = event.request.url;
						if (url.endsWith("/cached.txt")) {
							event.respondWith(caches.match(event.request));
						} else if (url.endsWith("/synthetic")) {
							event.respondWith(Promise.resolve(new Response("synthetic:" + event.request.method + ":" + event.clientId, {
								status: 202,
								headers: { "x-sw": "synthetic" }
							})));
						}
						// Requests to /passthrough intentionally do NOT call event.respondWith()
					});

					self.addEventListener("message", async (event) => {
						const list = await self.clients.matchAll();
						event.source.postMessage({
							echo: event.data,
							isolated: isIsolated,
							lifecycle: log.join(">"),
							clients: list.length,
							scope: self.registration.scope
						});
					});
					';
				case _: null;
			};

			var out = runAsync('
				(async () => {
					let controllerChanges = 0;
					navigator.serviceWorker.oncontrollerchange = () => { controllerChanges++; };

					const reg = await navigator.serviceWorker.register("/sw.js");
					const readyReg = await navigator.serviceWorker.ready;

					const ctrl = navigator.serviceWorker.controller;
					const gotReg = await navigator.serviceWorker.getRegistration();
					const allRegs = await navigator.serviceWorker.getRegistrations();

					// In-page fetch() intercepted by active ServiceWorker (cached & synthetic)
					const cachedRes = await fetch("/cached.txt");
					const cachedText = await cachedRes.text();
					const synthRes = await fetch("/synthetic", { method: "POST" });
					const synthText = await synthRes.text();

					// Bidirectional postMessage <-> onmessage
					const reply = await new Promise((resolve) => {
						navigator.serviceWorker.onmessage = (e) => resolve(e.data);
						ctrl.postMessage({ ping: 123 });
					});

					globalThis.__out = [
						reg === readyReg,
						reg.scope,
						ctrl !== null,
						ctrl.state,
						ctrl.scriptURL,
						controllerChanges,
						gotReg === reg,
						allRegs.length,
						cachedText,
						cachedRes.headers.get("x-source"),
						synthRes.status,
						synthText,
						synthRes.headers.get("x-sw"),
						reply.echo.ping,
						reply.isolated,
						reply.lifecycle,
						reply.clients,
						reply.scope
					].join("|");
					globalThis.__done = true;
				})().catch(e => { globalThis.__err = String(e); globalThis.__done = true; });
			');
			equals(out,
				"true|https://app.test/|true|activated|https://app.test/sw.js|1|true|1|from-sw-cache|cache|202|synthetic:POST:client-1|synthetic|123|true|install>activate|1|https://app.test/");

			// Host-side fetch interception via ServiceWorkerHost.intercept()
			var cachedHost = ServiceWorkerHost.intercept("https://app.test/cached.txt", "GET", null, null);
			assert(cachedHost != null);
			equals(cachedHost.status, 200);
			equals(cachedHost.body.toString(), "from-sw-cache");
			equals(cachedHost.headers.get("x-source"), "cache");

			var synthHost = ServiceWorkerHost.intercept("https://app.test/synthetic", "GET", null, null);
			assert(synthHost != null);
			equals(synthHost.status, 202);
			equals(synthHost.body.toString(), "synthetic:GET:client-1");

			// Fallback to network when worker does not call event.respondWith()
			var passthrough = ServiceWorkerHost.intercept("https://app.test/passthrough", "GET", null, null);
			equals(passthrough, null);

			// Unregister clears controller, marks worker redundant, and disables interception.
			var unregOut = runAsync('
				(async () => {
					const reg = await navigator.serviceWorker.getRegistration();
					const activeWorker = reg.active;
					const removed = await reg.unregister();
					const afterReg = await navigator.serviceWorker.getRegistration();
					globalThis.__out = [
						removed,
						activeWorker.state,
						navigator.serviceWorker.controller === null,
						afterReg === undefined
					].join("|");
					globalThis.__done = true;
				})().catch(e => { globalThis.__err = String(e); globalThis.__done = true; });
			');
			equals(unregOut, "true|redundant|true|true");
			equals(ServiceWorkerHost.intercept("https://app.test/cached.txt", "GET", null, null), null);
		});

		test("ServiceWorkerHost.intercept matches longest active registration scope", () -> {
			ServiceWorkers.fetch = url -> switch url {
				case "https://app.test/root-sw.js":
					'
					self.addEventListener("fetch", (e) => {
						e.respondWith(new Response("root-sw"));
					});
					';
				case "https://app.test/api/api-sw.js":
					'
					self.addEventListener("fetch", (e) => {
						e.respondWith(new Response("api-sw"));
					});
					';
				case _: null;
			};

			var ready = runAsync('
				(async () => {
					await navigator.serviceWorker.register("/root-sw.js", { scope: "/" });
					await navigator.serviceWorker.register("/api/api-sw.js", { scope: "/api/" });
					await navigator.serviceWorker.ready;
					globalThis.__out = "ok";
					globalThis.__done = true;
				})().catch(e => { globalThis.__err = String(e); globalThis.__done = true; });
			');
			equals(ready, "ok");

			var rootHit = ServiceWorkerHost.intercept("https://app.test/page.html", "GET", null, null);
			assert(rootHit != null);
			equals(rootHit.body.toString(), "root-sw");

			var apiHit = ServiceWorkerHost.intercept("https://app.test/api/users", "GET", null, null);
			assert(apiHit != null);
			equals(apiHit.body.toString(), "api-sw");
		});
	});
}
