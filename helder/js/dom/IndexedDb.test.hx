package helder.js.dom;

import haxe.io.Bytes;
import helder.js.Groups;
import helder.js.Promises;
import helder.js.Seed;
import helder.js.eval.Eval;
import helder.tools.test.Test;
import helder.web.storage.IdbKey;
import helder.web.storage.Sqlite;

private function boot() {
	Seed.libInit();
	Groups.installEvery();
	Eval.install();
	var doc = new helder.engine.dom.DOMImplementation().createHTMLDocument();
	doc.url = "https://example.com/";
	Dom.adopt(doc);
}

private function runAsync(js:String):String {
	Eval.run('globalThis.__done = false; globalThis.__out = ""; globalThis.__err = null;');
	final host = Promises.eventHost;
	Promises.eventHost = null;
	Eval.run(js);
	Promises.runEventLoop();
	Promises.eventHost = host;
	var err:Dynamic = Eval.run('globalThis.__err');
	if (err != null) throw 'JS error: $err';
	var done:Bool = Eval.run('globalThis.__done');
	if (!done) throw "Async IndexedDB test did not complete";
	return Eval.run('String(globalThis.__out)');
}

private function makeTempDir(tag:String):String {
	var base = "bin/test/helder-idb-test-" + tag + "-" + Std.int(haxe.Timer.stamp() * 1000000);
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

private function bytesOf(arr:Array<Int>):Bytes {
	var b = Bytes.alloc(arr.length);
	for (i in 0...arr.length) b.set(i, arr[i]);
	return b;
}

function tests() {
	afterEach(() -> {
		IndexedDb.closeAll();
		IndexedDb.forceMemoryBackend = false;
		IndexedDb.setStorageDir(null);
	});

	describe("IdbKey order-preserving binary codec", () -> {
		test("preserves W3C spec ordering across all key types and round-trips", () -> {
			assert(!IdbKey.isValid(KNumber(Math.NaN)));
			assert(!IdbKey.isValid(KDate(Math.NaN)));
			assert(IdbKey.isValid(KNumber(Math.NEGATIVE_INFINITY)));
			assert(IdbKey.isValid(KNumber(Math.POSITIVE_INFINITY)));

			// Strictly ascending list of valid W3C IndexedDB keys
			var ordered:Array<IdbKeyVal> = [
				KNumber(Math.NEGATIVE_INFINITY),
				KNumber(-1e100),
				KNumber(-100.0),
				KNumber(-1.5),
				KNumber(-1.0),
				KNumber(-0.0001),
				KNumber(0.0),
				KNumber(0.0001),
				KNumber(1.0),
				KNumber(1.5),
				KNumber(100.0),
				KNumber(1e100),
				KNumber(Math.POSITIVE_INFINITY),
				KDate(-86400000.0),
				KDate(0.0),
				KDate(1700000000000.0),
				KString(""),
				KString("\x00"),
				KString("\x00a"),
				KString("a"),
				KString("aa"),
				KString("ab"),
				KString("b"),
				KString("é"),
				KString(String.fromCharCode(0xD800)),
				KString(String.fromCharCode(0xE000)),
				KBinary(bytesOf([])),
				KBinary(bytesOf([0])),
				KBinary(bytesOf([0, 0])),
				KBinary(bytesOf([0, 1])),
				KBinary(bytesOf([1])),
				KBinary(bytesOf([1, 0])),
				KBinary(bytesOf([255])),
				KArray([]),
				KArray([KNumber(-1)]),
				KArray([KNumber(0)]),
				KArray([KNumber(0), KString("a")]),
				KArray([KNumber(0), KString("b")]),
				KArray([KNumber(1)]),
				KArray([KString("a")]),
				KArray([KArray([])]),
				KArray([KArray([KNumber(1)])])
			];

			var encoded = [for (k in ordered) IdbKey.encode(k)];

			// Verify -0.0 encodes identically to +0.0
			equals(IdbKey.compareBytes(IdbKey.encode(KNumber(-0.0)), IdbKey.encode(KNumber(0.0))), 0);

			// Exhaustive pairwise comparison + round-trip decode check
			for (i in 0...ordered.length) {
				var dec = IdbKey.decode(encoded[i]);
				equals(IdbKey.compare(dec, ordered[i]), 0);
				for (j in 0...ordered.length) {
					var expected = i < j ? -1 : i > j ? 1 : 0;
					equals(IdbKey.compare(ordered[i], ordered[j]), expected);
					equals(IdbKey.compareBytes(encoded[i], encoded[j]), expected);
				}
			}
		});
	});

	// (no SQLite on wasm: its IndexedDB is the memory backend, tested below)
	#if (hxmc.target != "wasm32-wasi")
	describe("IndexedDB (SQLite backend)", () -> {
		test("persists across close + reopen on disk and lists databases()", () -> {
			#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
			assert(Sqlite.available());
			#end
			boot();
			var dir = makeTempDir("persist");
			try {
				IndexedDb.setStorageDir(dir);
				var r1 = runAsync('
					var req = indexedDB.open("appdb", 1);
					req.onupgradeneeded = (e) => {
						var db = e.target.result;
						var s = db.createObjectStore("users", { keyPath: "meta.id", autoIncrement: true });
						s.createIndex("by_email", "email", { unique: true });
						s.createIndex("by_tag", "tags", { multiEntry: true });
					};
					req.onsuccess = (e) => {
						var db = e.target.result;
						var tx = db.transaction("users", "readwrite");
						var s = tx.objectStore("users");
						s.add({ email: "alice@ex.com", tags: ["admin", "dev"], name: "Alice" });
						s.add({ email: "bob@ex.com", tags: ["dev"], name: "Bob" });
						tx.oncomplete = () => {
							db.close();
							globalThis.__out = "written";
							globalThis.__done = true;
						};
						tx.onerror = (err) => { globalThis.__err = tx.error; globalThis.__done = true; };
					};
					req.onerror = () => { globalThis.__err = req.error; globalThis.__done = true; };
				');
				equals(r1, "written");

				// Close all backend handles and reopen from disk!
				IndexedDb.closeAll();
				var r2 = runAsync('
					indexedDB.databases().then(dbs => {
						var dbInfo = dbs.map(d => d.name + "@" + d.version).join(",");
						var req = indexedDB.open("appdb");
						req.onsuccess = (e) => {
							var db = e.target.result;
							var tx = db.transaction("users", "readonly");
							var s = tx.objectStore("users");
							var out = [dbInfo, db.version, db.objectStoreNames.contains("users")];
							s.get(1).onsuccess = (ev) => out.push(ev.target.result.name + ":" + ev.target.result.meta.id);
							s.index("by_email").get("bob@ex.com").onsuccess = (ev) => out.push(ev.target.result.name + ":" + ev.target.result.meta.id);
							s.index("by_tag").getAllKeys("dev").onsuccess = (ev) => out.push("dev=" + ev.target.result.join(","));
							s.index("by_tag").count("admin").onsuccess = (ev) => out.push("admin=" + ev.target.result);
							tx.oncomplete = () => {
								db.close();
								globalThis.__out = out.join("|");
								globalThis.__done = true;
							};
						};
					});
				');
				equals(r2, "appdb@1|1|true|Alice:1|Bob:2|dev=1,2|admin=1");
			} catch (e:Dynamic) {
				IndexedDb.closeAll();
				removeDir(dir);
				throw e;
			}
			IndexedDb.closeAll();
			removeDir(dir);
		});

		test("versionchange abort rolls back DDL and DML atomically", () -> {
			boot();
			var dir = makeTempDir("rollback");
			try {
				IndexedDb.setStorageDir(dir);
				var res = runAsync('
					var r1 = indexedDB.open("rbdb", 1);
					r1.onupgradeneeded = (e) => {
						var s = e.target.result.createObjectStore("items", { keyPath: "id" });
						s.put({ id: 1, v: "original" });
					};
					r1.onsuccess = (e) => {
						e.target.result.close();
						var r2 = indexedDB.open("rbdb", 2);
						r2.onupgradeneeded = (ev) => {
							var db = ev.target.result;
							db.createObjectStore("tempStore");
							ev.target.transaction.objectStore("items").put({ id: 1, v: "mutated" });
							ev.target.transaction.abort();
						};
						r2.onerror = () => {
							var r3 = indexedDB.open("rbdb");
							r3.onsuccess = (ev3) => {
								var db3 = ev3.target.result;
								var tx = db3.transaction("items", "readonly");
								tx.objectStore("items").get(1).onsuccess = (g) => {
									globalThis.__out = [
										db3.version,
										db3.objectStoreNames.contains("items"),
										db3.objectStoreNames.contains("tempStore"),
										g.target.result.v
									].join("|");
									db3.close();
									globalThis.__done = true;
								};
							};
						};
					};
				');
				equals(res, "1|true|false|original");
			} catch (e:Dynamic) {
				IndexedDb.closeAll();
				removeDir(dir);
				throw e;
			}
			IndexedDb.closeAll();
			removeDir(dir);
		});

		test("compound keys, unique constraint rollback, IDBKeyRange, and all 4 cursor directions + update/delete", () -> {
			boot();
			var res = runAsync('
				var req = indexedDB.open("curdb", 1);
				req.onupgradeneeded = (e) => {
					var db = e.target.result;
					var s = db.createObjectStore("entries", { keyPath: ["org", "id"] });
					s.createIndex("by_cat", "cat", { unique: false });
					s.createIndex("by_code", "code", { unique: true });
				};
				req.onsuccess = (e) => {
					var db = e.target.result;
					var tx = db.transaction("entries", "readwrite");
					var s = tx.objectStore("entries");
					s.put({ org: "a", id: 1, cat: "x", code: "c1", val: 10 });
					s.put({ org: "a", id: 2, cat: "x", code: "c2", val: 20 });
					s.put({ org: "a", id: 3, cat: "y", code: "c3", val: 30 });
					s.put({ org: "b", id: 1, cat: "y", code: "c4", val: 40 });

					var dupErr = "";
					var dupReq = s.put({ org: "b", id: 2, cat: "z", code: "c2", val: 50 });
					dupReq.onerror = (ev) => {
						dupErr = ev.target.error.name;
						ev.preventDefault();
					};

					tx.oncomplete = () => {
						var out = ["dup=" + dupErr];
						var tx2 = db.transaction("entries", "readwrite");
						var st = tx2.objectStore("entries");
						var idx = st.index("by_cat");

						// Range query on compound key
						var rng = IDBKeyRange.bound(["a", 1], ["a", 3], false, true);
						out.push("inc=" + rng.includes(["a", 2]) + ":" + rng.includes(["a", 3]));
						st.getAllKeys(rng).onsuccess = (ev) => {
							out.push("rng=" + ev.target.result.map(k => k.join("/")).join(","));
						};

						// All 4 cursor directions on index
						var curs = {};
						function collect(dir, label) {
							var acc = [];
							idx.openKeyCursor(null, dir).onsuccess = (ev) => {
								var c = ev.target.result;
								if (c) {
									acc.push(c.key + ":" + c.primaryKey.join("/"));
									c.continue();
								} else {
									curs[label] = label + "=" + acc.join(",");
								}
							};
						}
						collect("next", "next");
						collect("prev", "prev");
						collect("nextunique", "nextu");
						collect("prevunique", "prevu");

						// Cursor update & delete
						st.openCursor().onsuccess = (ev) => {
							var c = ev.target.result;
							if (c) {
								if (c.value.val === 20) {
									c.update({ org: "a", id: 2, cat: "x", code: "c2", val: 200 });
								} else if (c.value.val === 30) {
									c.delete();
								}
								c.continue();
							}
						};

						tx2.oncomplete = () => {
							out.push(curs.next, curs.prev, curs.nextu, curs.prevu);
							var tx3 = db.transaction("entries", "readonly");
							tx3.objectStore("entries").getAll().onsuccess = (ev) => {
								out.push("after=" + ev.target.result.map(r => r.org + "/" + r.id + ":" + r.val).join(","));
							};
							tx3.oncomplete = () => {
								db.close();
								globalThis.__out = out.join("|");
								globalThis.__done = true;
							};
						};
					};
				};
			');
			equals(res,
				"dup=ConstraintError|inc=true:false|rng=a/1,a/2|next=x:a/1,x:a/2,y:a/3,y:b/1|prev=y:b/1,y:a/3,x:a/2,x:a/1|nextu=x:a/1,y:a/3|prevu=y:a/3,x:a/1|after=a/1:10,a/2:200,b/1:40");
		});

		test("structured clone round-trips Uint8Array, BigInt, Date, RegExp, Map, Set, and cyclic objects", () -> {
			boot();
			var res = runAsync('
				var req = indexedDB.open("clonedb", 1);
				req.onupgradeneeded = (e) => {
					e.target.result.createObjectStore("blobs");
				};
				req.onsuccess = (e) => {
					var db = e.target.result;
					var tx = db.transaction("blobs", "readwrite");
					var s = tx.objectStore("blobs");

					var cyclic = { label: "root", nums: [1, -0, 3.5, NaN, Infinity] };
					cyclic.self = cyclic;
					var u8 = new Uint8Array([10, 20, 30, 255]);
					var m = new Map([["k1", 100], ["k2", "v2"]]);
					var set = new Set(["s1", 42]);
					var payload = {
						u: undefined,
						n: null,
						b: true,
						bi: BigInt("9007199254740993"),
						dt: new Date(1700000000000),
						rx: /foo[0-9]+/gi,
						bytes: u8,
						map: m,
						set: set,
						cyc: cyclic
					};
					s.put(payload, "p1");
					tx.oncomplete = () => {
						var tx2 = db.transaction("blobs", "readonly");
						tx2.objectStore("blobs").get("p1").onsuccess = (ev) => {
							var v = ev.target.result;
							var out = [
								v.u === undefined,
								v.n === null,
								v.b === true,
								v.bi === BigInt("9007199254740993"),
								v.dt instanceof Date && v.dt.getTime() === 1700000000000,
								v.rx instanceof RegExp && v.rx.source === "foo[0-9]+" && v.rx.flags === "gi",
								v.bytes instanceof Uint8Array && v.bytes.length === 4 && v.bytes[0] === 10 && v.bytes[3] === 255,
								v.map instanceof Map && v.map.get("k1") === 100 && v.map.get("k2") === "v2",
								v.set instanceof Set && v.set.has("s1") && v.set.has(42),
								v.cyc.self === v.cyc && v.cyc.label === "root",
								Number.isNaN(v.cyc.nums[3]) && v.cyc.nums[4] === Infinity
							];
							db.close();
							globalThis.__out = out.join(",");
							globalThis.__done = true;
						};
					};
				};
			');
			equals(res, "true,true,true,true,true,true,true,true,true,true,true");
		});

		test("awaited requests keep their transaction, values are put as they are, writers take turns, an upgrade waits for connections", () -> {
			boot();
			equals(runAsync('
				const done = r => new Promise((resolve, reject) => { r.onsuccess = () => resolve(r.result); r.onerror = () => reject(r.error) });
				(async () => {
					const out = [], open = indexedDB.open("turns", 1);
					open.onupgradeneeded = () => open.result.createObjectStore("s");
					const db = await done(open), tx = db.transaction("s", "readwrite"), s = tx.objectStore("s"), v = { n: 1 };
					const put = done(s.put(v, "a"));
					v.n = 2;
					const later = db.transaction("s", "readwrite").objectStore("s").get("b");
					await put;
					out.push((await done(s.get("a"))).n);
					await done(s.put(3, "b"));
					out.push(await done(later));
					db.onversionchange = () => { out.push("asked"); db.close() };
					const next = indexedDB.open("turns", 2);
					out.push((await done(next)).version);
					return out.join();
				})().then(x => globalThis.__out = x, e => globalThis.__err = String(e)).then(() => globalThis.__done = true);
			'), "1,3,asked,2");
		});

		test("deleteDatabase removes database and resets version", () -> {
			boot();
			var dir = makeTempDir("deldb");
			try {
				IndexedDb.setStorageDir(dir);
				var res = runAsync('
					var r1 = indexedDB.open("todelete", 3);
					r1.onupgradeneeded = (e) => e.target.result.createObjectStore("s");
					r1.onsuccess = (e) => {
						e.target.result.close();
						var del = indexedDB.deleteDatabase("todelete");
						del.onsuccess = (ev) => {
							var oldV = ev.oldVersion;
							var r2 = indexedDB.open("todelete", 1);
							var sawUpgrade = false;
							r2.onupgradeneeded = (u) => { sawUpgrade = (u.oldVersion === 0 && u.newVersion === 1); };
							r2.onsuccess = (e2) => {
								globalThis.__out = oldV + "|" + sawUpgrade + "|" + e2.target.result.version;
								e2.target.result.close();
								globalThis.__done = true;
							};
						};
					};
				');
				equals(res, "3|true|1");
			} catch (e:Dynamic) {
				IndexedDb.closeAll();
				removeDir(dir);
				throw e;
			}
			IndexedDb.closeAll();
			removeDir(dir);
		});
	});
	#end

	describe("IndexedDB (MemoryIdbBackend parity)", () -> {
		test("supports upgrade rollback, indexes, ranges, cursors, and deleteDatabase", () -> {
			boot();
			IndexedDb.forceMemoryBackend = true;
			var res = runAsync('
				var r1 = indexedDB.open("memdb", 1);
				r1.onupgradeneeded = (e) => {
					var s = e.target.result.createObjectStore("docs", { keyPath: "id", autoIncrement: true });
					s.createIndex("by_k", "k", { multiEntry: true });
				};
				r1.onsuccess = (e) => {
					var db = e.target.result;
					var tx = db.transaction("docs", "readwrite");
					var s = tx.objectStore("docs");
					s.add({ k: ["a", "b"], name: "d1" });
					s.add({ k: ["b", "c"], name: "d2" });
					s.add({ k: ["c"], name: "d3" });
					tx.oncomplete = () => {
						db.close();
						// Attempt v2 upgrade and abort -> must roll back
						var r2 = indexedDB.open("memdb", 2);
						r2.onupgradeneeded = (u) => {
							u.target.result.createObjectStore("ghost");
							u.target.transaction.abort();
						};
						r2.onerror = () => {
							var r3 = indexedDB.open("memdb");
							r3.onsuccess = (e3) => {
								var db3 = e3.target.result;
								var tx3 = db3.transaction("docs", "readonly");
								var idx = tx3.objectStore("docs").index("by_k");
								var prevu = [];
								idx.openKeyCursor(IDBKeyRange.bound("a", "c"), "prevunique").onsuccess = (ev) => {
									var c = ev.target.result;
									if (c) {
										prevu.push(c.key + ":" + c.primaryKey);
										c.continue();
									}
								};
								tx3.oncomplete = () => {
									var summary = [
										db3.version,
										db3.objectStoreNames.contains("ghost"),
										indexedDB.cmp([1, "a"], [1, "b"]),
										prevu.join(",")
									].join("|");
									db3.close();
									indexedDB.deleteDatabase("memdb").onsuccess = () => {
										globalThis.__out = summary;
										globalThis.__done = true;
									};
								};
							};
						};
					};
				};
			');
			equals(res, "1|false|-1|c:2,b:1,a:1");
		});
	});
}
