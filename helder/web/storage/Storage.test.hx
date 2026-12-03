package helder.web.storage;

import helder.tools.test.Gen;
import helder.tools.test.Test;

// Store, a small key-value store kept between runs: values written through
// and read back by a store opened again, removed and cleared, quotes,
// newlines and non-ASCII text kept, a damaged file opened empty, a name
// that is not one refused (natively and as wasm32-wasi: a file under
// bin/test/store; the web's localStorage: Little Skies' save in Chromium,
// helder/little-skies).
function tests() {
	describe("Storage", () -> {
		final dir = "bin/test/store";
		beforeEach(() -> {
			if (!sys.FileSystem.exists(dir)) sys.FileSystem.createDirectory(dir);
			for (f in sys.FileSystem.readDirectory(dir))
				sys.FileSystem.deleteFile(dir + "/" + f);
		});
		test("empty at first; a value set is there when opened again", () -> {
			var s = Storage.open("app", dir);
			equals(s.keys(), []);
			equals(s.getItem("best"), null);
			s.setItem("best", "3,2,4");
			s.setItem("name", "Ada");
			assert(s.written);
			equals(s.path, dir + "/app.json");
			var again = Storage.open("app", dir);
			equals(again.keys(), ["best", "name"]);
			equals(again.getItem("best"), "3,2,4");
			assert((again.getItem("name") != null));
		});
		test("length and key: the keys in order", () -> {
			var s = Storage.open("app", dir);
			s.setItem("b", "2");
			s.setItem("a", "1");
			equals(s.length, 2);
			equals([s.key(0), s.key(1), s.key(2)], ["a", "b", null]);
			s.removeItem("a");
			equals(s.length, 1);
		});
		test("remove and clear reach the file", () -> {
			var s = Storage.open("app", dir);
			s.setItem("a", "1");
			s.setItem("b", "2");
			s.removeItem("a");
			equals(Storage.open("app", dir).keys(), ["b"]);
			s.clear();
			equals(Storage.open("app", dir).keys(), []);
		});
		test("text of any kind kept", () -> {
			var odd = "quote \" backslash \\ newline\n tab\t é ★ 😀";
			Storage.open("app", dir).setItem("odd", odd);
			equals(Storage.open("app", dir).getItem("odd"), odd);
		});
		test("a NUL in a value kept", () -> {
			Storage.open("app", dir).setItem("a", "x\x00y");
			equals(Storage.open("app", dir).getItem("a"), "x\x00y");
		});
		test("stores of other names apart", () -> {
			Storage.open("one", dir).setItem("k", "1");
			Storage.open("two", dir).setItem("k", "2");
			equals(Storage.open("one", dir).getItem("k"), "1");
			equals(Storage.open("two", dir).getItem("k"), "2");
		});
		test("a damaged file opens empty, and is written whole again", () -> {
			sys.io.File.saveContent(dir + "/app.json", "{\"best\": \"3\", oops");
			var s = Storage.open("app", dir);
			equals(s.keys(), []);
			s.setItem("best", "2");
			equals(Storage.open("app", dir).getItem("best"), "2");
			assert(!sys.FileSystem.exists(dir + "/app.json.tmp"));
		});
		test("against a map: sets, removes and clears, read back by a store opened again", () -> stateful({
			setup: () -> {store: Storage.open("app", dir), model: new Map<String, String>()},
			steps: [
				{name: "set", run: (s, c) -> {
					var k = c.draw(oneOf([pick(["a", "b", "", "__proto__", "constructor"]), string(char(), 0, 6)])), v = c.draw(string(char(true), 0, 12));
					s.store.setItem(k, v);
					s.model.set(k, v);
				}},
				{name: "remove", run: (s, c) -> {
					var k = c.draw(pick(["a", "b", "", "__proto__", "constructor"]));
					s.store.removeItem(k);
					s.model.remove(k);
				}},
				{name: "clear", run: (s, c) -> {
					s.store.clear();
					s.model.clear();
				}}
			],
			check: s -> {
				var keys = [for (k in s.model.keys()) k];
				keys.sort(Reflect.compare);
				var again = Storage.open("app", dir);
				for (st in [s.store, again]) {
					equals(st.keys(), keys);
					equals([for (k in keys) st.getItem(k)], [for (k in keys) s.model.get(k)]);
				}
			},
			teardown: s -> for (f in sys.FileSystem.readDirectory(dir)) sys.FileSystem.deleteFile(dir + "/" + f)
		}, {cases: 30, steps: 12}));
		test("a name that is not one", () -> {
			throws(() -> Storage.open("../up", dir));
			throws(() -> Storage.open("", dir));
			throws(() -> Storage.open(".hidden", dir));
		});
	});
}
