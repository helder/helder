package helder.js.dom;

import haxe.Int64;
import haxe.ds.ObjectMap;
import haxe.io.Bytes;
import helder.engine.dom.DOMException;
import helder.engine.dom.Event;
import helder.engine.dom.Event.EventInit;
import helder.engine.dom.EventTarget;
import helder.js.Buffers;
import helder.js.Builtins;
import helder.js.Dates;
import helder.js.Lib.*;
import helder.js.Promises;
import helder.js.Seed;
import helder.js.TypedArrays;
import helder.js.Values;
import helder.js.dom.Bind.*;
import helder.js.dom.Bind.JsDom;
import helder.js.dom.IdbCodec;
import helder.web.storage.IdbBackend;
import helder.web.storage.IdbKey;

// ---- Host model classes ----

class IdbVersionChangeEvent extends Event {
	public final oldVersion:Int64;
	public final newVersion:Null<Int64>;

	public function new(type:String, ?init:EventInit, oldVersion:Int64, newVersion:Null<Int64>) {
		super(type, init);
		this.oldVersion = oldVersion;
		this.newVersion = newVersion;
	}
}

class IdbKeyRangeObj {
	public final lower:Null<IdbKeyVal>;
	public final upper:Null<IdbKeyVal>;
	public final lowerOpen:Bool;
	public final upperOpen:Bool;
	public final lowerBytes:Null<Bytes>;
	public final upperBytes:Null<Bytes>;

	public function new(lower:Null<IdbKeyVal>, upper:Null<IdbKeyVal>, lowerOpen:Bool, upperOpen:Bool) {
		this.lower = lower;
		this.upper = upper;
		this.lowerOpen = lowerOpen;
		this.upperOpen = upperOpen;
		this.lowerBytes = lower != null ? IdbKey.encode(lower) : null;
		this.upperBytes = upper != null ? IdbKey.encode(upper) : null;
	}

	public function toRange():IdbRange {
		return {
			lower: lowerBytes,
			upper: upperBytes,
			lowerOpen: lowerOpen,
			upperOpen: upperOpen
		};
	}

	public function includes(k:IdbKeyVal):Bool {
		if (lower != null) {
			var c = IdbKey.compare(k, lower);
			if (lowerOpen ? c <= 0 : c < 0) return false;
		}
		if (upper != null) {
			var c = IdbKey.compare(k, upper);
			if (upperOpen ? c >= 0 : c > 0) return false;
		}
		return true;
	}
}

@:access(helder.engine.dom.Event)
@:access(helder.engine.dom.EventTarget)
class IdbRequest extends EventTarget {
	public var result:Dynamic;
	public var error:Dynamic = null;
	public var source:Dynamic = null;
	public var transaction:Null<IdbTransaction> = null;
	public var readyState:String = "pending";
	public var done = false;

	public function new() {
		super();
		result = undef();
	}

	override function parentTarget(event:Event):Null<EventTarget>
		return transaction;

	public function settle(value:Dynamic, failure:Dynamic) {
		readyState = "done";
		done = true;
		result = value;
		error = failure;
	}
}

class IdbOpenDbRequest extends IdbRequest {
	public function new() {
		super();
	}
}

@:access(helder.engine.dom.Event)
@:access(helder.engine.dom.EventTarget)
class IdbDatabase extends EventTarget {
	public final name:String;
	public var version:Int64;
	public final backend:IdbBackend;
	public var closed = false;
	public var versionChangeTx:Null<IdbTransaction> = null;
	// (its stores' names: its own after it closes)
	public var names:Array<String> = [];

	public function new(name:String, version:Int64, backend:IdbBackend) {
		super();
		this.name = name;
		this.version = version;
		this.backend = backend;
		refresh();
	}

	public function refresh()
		names = [for (s in backend.listStores()) s.name];

	// (gone once its transactions end)
	public function close():Void {
		if (closed) return;
		closed = true;
		IndexedDb.settle();
	}
}

@:structInit
private class IdbOp {
	public var request:IdbRequest;
	public var run:() -> Dynamic;
}

// A transaction: started in turn (IndexedDb.settle), each request a task of
// its own, its event's listeners and their microtasks the ones that may make
// more; committed when a task finds none left
@:access(helder.engine.dom.Event)
@:access(helder.engine.dom.EventTarget)
class IdbTransaction extends EventTarget {
	public final db:IdbDatabase;
	public final mode:String; // "readonly" | "readwrite" | "versionchange"
	public final durability:String;
	public var scopeNames:Array<String>;
	public var error:Dynamic = null;
	public var active = true;
	public var finished = false;
	public var aborted = false;
	public var started = false;
	public var committing = false;
	public var onFinished:Null<Bool->Void> = null;

	// (what its script saw of the schema: set back when it aborts)
	public final stores:Array<IdbObjectStore> = [];

	final queue:Array<IdbOp> = [];
	final oldNames:Array<String>;
	var stepping = false;

	public function new(db:IdbDatabase, mode:String, scopeNames:Array<String>, durability = "default") {
		super();
		this.db = db;
		this.mode = mode;
		this.scopeNames = scopeNames;
		this.durability = durability;
		oldNames = scopeNames.copy();
	}

	override function parentTarget(event:Event):Null<EventTarget>
		return db;

	public function checkActive():Void
		if (finished || committing || !active) throw new DOMException("The transaction is not active.", "TransactionInactiveError");

	public function checkWrite():Void
		if (mode == "readonly") throw new DOMException("The transaction is read-only.", "ReadOnlyError");

	public function enqueue(req:IdbRequest, run:() -> Dynamic):Void {
		checkActive();
		queue.push({request: req, run: run});
		if (started) step();
	}

	public function getStoreObj(name:String):IdbObjectStore {
		if (finished) throw new DOMException("The transaction has finished.", "InvalidStateError");
		var meta = scopeNames.contains(name) ? db.backend.getStore(name) : null;
		if (meta == null) throw new DOMException('Object store "$name" not found.', "NotFoundError");
		for (s in stores) if (!s.deleted && s.meta.id == meta.id) return s;
		return store(meta, false);
	}

	public function store(meta:IdbStoreMeta, created:Bool):IdbObjectStore {
		var s = new IdbObjectStore(this, meta, created);
		stores.push(s);
		return s;
	}

	public function start():Void {
		started = true;
		if (mode != "readonly") db.backend.beginTransaction(true);
		if (mode != "versionchange") step();
	}

	public function step():Void {
		if (stepping || finished) return;
		stepping = true;
		IndexedDb.task(() -> {
			stepping = false;
			if (finished) return;
			var op = queue.shift();
			if (op == null) return end();
			var req = op.request, val:Dynamic = undef(), err:Dynamic = null;
			try val = op.run() catch (e:Dynamic) err = Bind.toError(e);
			req.settle(val, err);
			var ev = new Event(err == null ? "success" : "error", {bubbles: err != null, cancelable: err != null});
			active = !committing;
			var threw = IndexedDb.fire(req, ev);
			active = false;
			if (threw && !committing) abortInternal(IndexedDb.abortError()) else if (err != null && !ev.canceled) abortInternal(err);
			step();
		});
	}

	public function commit():Void {
		if (finished || committing || !active) throw new DOMException("The transaction is not active.", "InvalidStateError");
		committing = true;
		active = false;
	}

	public function abort():Void {
		if (finished || committing) throw new DOMException("The transaction has finished.", "InvalidStateError");
		abortInternal(null);
	}

	public function abortInternal(reason:Dynamic):Void {
		if (finished) return;
		aborted = finished = true;
		active = false;
		error = reason;
		if (started && mode != "readonly") db.backend.rollbackTransaction();
		if (mode == "versionchange") {
			db.version = db.backend.getVersion();
			db.refresh();
			scopeNames = oldNames;
		}
		for (s in stores) s.revert();
		// (its requests not run yet fail with it)
		for (op in queue.splice(0, queue.length)) IndexedDb.task(() -> {
			op.request.settle(undef(), IndexedDb.abortError());
			IndexedDb.fire(op.request, new Event("error", {bubbles: true, cancelable: true}));
		});
		leave("abort");
	}

	function end():Void {
		if (started && mode != "readonly") try db.backend.commitTransaction() catch (e:Dynamic) return abortInternal(Bind.toError(e));
		finished = true;
		active = false;
		leave("complete");
	}

	function leave(type:String)
		IndexedDb.task(() -> {
			if (mode == "versionchange") db.versionChangeTx = null;
			IndexedDb.fire(this, new Event(type, {bubbles: type == "abort"}));
			IndexedDb.live.remove(this);
			if (onFinished != null) onFinished(!aborted);
			IndexedDb.settle();
		});
}

class IdbObjectStore {
	public final transaction:IdbTransaction;
	public var meta:IdbStoreMeta;
	public var deleted = false;
	public var script:Dynamic = null;
	public final indexes:Array<IdbIndexObj> = [];

	final created:Bool;

	public function new(transaction:IdbTransaction, meta:IdbStoreMeta, created:Bool) {
		this.transaction = transaction;
		this.meta = meta;
		this.created = created;
	}

	public function check(write = false) {
		if (deleted) throw new DOMException("The object store was deleted.", "InvalidStateError");
		transaction.checkActive();
		if (write) transaction.checkWrite();
	}

	// (as it was before a transaction that aborted)
	public function revert() {
		deleted = created;
		var backend = transaction.db.backend;
		for (m in backend.listStores()) if (m.id == meta.id) meta = m;
		for (i in indexes) i.revert(created ? [] : backend.listIndexes(meta.id));
	}
}

class IdbIndexObj {
	public final objectStore:IdbObjectStore;
	public var meta:IdbIndexMeta;
	public var deleted = false;
	public var script:Dynamic = null;

	public function new(objectStore:IdbObjectStore, meta:IdbIndexMeta) {
		this.objectStore = objectStore;
		this.meta = meta;
		objectStore.indexes.push(this);
	}

	public function check() {
		if (deleted || objectStore.deleted) throw new DOMException("The index was deleted.", "InvalidStateError");
		objectStore.transaction.checkActive();
	}

	public function revert(list:Array<IdbIndexMeta>) {
		var was = Lambda.find(list, m -> m.id == meta.id);
		deleted = was == null;
		if (was != null) meta = was;
	}
}

class IdbCursorObj {
	public final sourceObj:Dynamic; // JS wrapper of IDBObjectStore or IDBIndex
	public final store:IdbObjectStore;
	public final index:Null<IdbIndexObj>;
	public final direction:IdbDirection;
	public final range:Null<IdbRange>;
	public final withValue:Bool;
	public final request:IdbRequest;

	public var currentKeyBytes:Null<Bytes> = null;
	public var currentPrimaryKeyBytes:Null<Bytes> = null;
	public var currentValueBytes:Null<Bytes> = null;
	public var gotValue = false;
	public var script:Dynamic = null;
	// (key, primaryKey and value as its script has them, until it moves)
	public var seen:Map<String, Dynamic> = [];

	public function new(sourceObj:Dynamic, store:IdbObjectStore, index:Null<IdbIndexObj>, direction:IdbDirection, range:Null<IdbRange>, withValue:Bool,
			request:IdbRequest) {
		this.sourceObj = sourceObj;
		this.store = store;
		this.index = index;
		this.direction = direction;
		this.range = range;
		this.withValue = withValue;
		this.request = request;
	}

	public function check(write = false) {
		store.transaction.checkActive();
		if (write) store.transaction.checkWrite();
		if (store.deleted || index != null && index.deleted) throw new DOMException("The cursor's source was deleted.", "InvalidStateError");
	}

	public function checkValue(key = false)
		if (!gotValue || key && !withValue) throw new DOMException("The cursor is currently iterating or has iterated past its end.", "InvalidStateError");

	public function moved(key:Bytes, primary:Bytes, value:Null<Bytes>):Void {
		currentKeyBytes = key;
		currentPrimaryKeyBytes = primary;
		currentValueBytes = withValue ? value : null;
		gotValue = true;
		seen = [];
	}

	public function iterate(next:() -> Dynamic) {
		gotValue = false;
		request.readyState = "pending";
		request.done = false;
		store.transaction.enqueue(request, next);
	}
}

// ---- JS Binding & Factory ----

@:access(helder.js.Builtins)
@:access(helder.js.TypedArrays)
@:access(helder.js.Buffers)
@:access(helder.engine.dom.Event)
@:access(helder.engine.dom.EventTarget)
class IndexedDb {
	static var storageDir:Null<String> = null;
	public static var forceMemoryBackend = false;

	static var openBackends:Map<String, IdbBackend> = [];
	static var openConnections:Map<String, Array<IdbDatabase>> = [];

	public static function setStorageDir(dir:Null<String>):Void {
		if (storageDir == dir) return;
		closeAll();
		storageDir = dir;
	}

	// the transactions that have not ended, in the order they were made
	public static final live:Array<IdbTransaction> = [];
	// (what waits for a database's connections to close)
	static final waiting:Array<{name:String, go:() -> Void}> = [];
	// (the opens and deletes of each name: one at a time)
	static final requests:Map<String, Array<(done:() -> Void) -> Void>> = [];

	static var tasks:Array<() -> Void> = [];
	static var queued = false;

	// (its tasks, in order, each with its microtasks: 4 ms of them in one of the event loop's, whose own
	// take over a millisecond each, then frames and timers their turn)
	public static function task(f:() -> Void) {
		tasks.push(f);
		turn();
	}

	static function turn() {
		if (queued || tasks.length == 0) return;
		queued = true;
		call(Builtins.globals.get("setImmediate"), undef(), [Builtins.native("", 0, (_, _, _) -> {
			var until = haxe.Timer.stamp() + 0.004;
			try while (tasks.length > 0 && haxe.Timer.stamp() < until) {
				tasks.shift()();
				Promises.drain();
			} catch (e:Dynamic) {
				queued = false;
				turn();
				throw e;
			}
			queued = false;
			turn();
			return undef();
		})]);
	}

	// (an event's listeners and their microtasks: whether one threw)
	public static function fire(target:EventTarget, ev:Event):Bool {
		var before = Dom.reported;
		ev.isTrusted = true;
		if (Std.isOfType(ev, IdbVersionChangeEvent)) wrapVersionChangeEvent(cast ev);
		target.dispatch(ev);
		Promises.drain();
		return Dom.reported != before;
	}

	public static function abortError():Dynamic
		return Bind.toError(new DOMException("The transaction was aborted.", "AbortError"));

	// what can go on: a transaction none before it keeps waiting (a database has one that writes, or
	// several that read), a connection that closed, what waited for it
	public static function settle():Void {
		for (tx in live.copy())
			if (!tx.started && !tx.finished && !tx.active && !Lambda.exists(live.slice(0, live.indexOf(tx)), t -> t.db.name == tx.db.name && (t.mode != "readonly"
				|| tx.mode != "readonly"))) tx.start();
		for (list in [for (l in openConnections) l.copy()]) for (db in list) if (db.closed && !Lambda.exists(live, t -> t.db == db)) onConnectionClosed(db);
		for (w in waiting.copy()) if (!openConnections.exists(w.name)) {
			waiting.remove(w);
			w.go();
		}
	}

	static function inTurn(name:String, f:(done:() -> Void) -> Void):Void {
		var list = requests.get(name) ?? [];
		requests.set(name, list);
		function next()
			task(() -> list[0](() -> {
				list.shift();
				if (list.length > 0) next() else requests.remove(name);
			}));
		list.push(f);
		if (list.length == 1) next();
	}

	// (go once no other connection to the database is open: each asked to close, blocked fired while one is)
	static function alone(name:String, req:IdbRequest, oldVersion:Int64, newVersion:Null<Int64>, go:() -> Void) {
		for (c in (openConnections.get(name) ?? []).copy()) if (!c.closed) fire(c, new IdbVersionChangeEvent("versionchange", null, c.version, newVersion));
		settle();
		if (Lambda.exists(openConnections.get(name) ?? [], c -> !c.closed)) fire(req, new IdbVersionChangeEvent("blocked", null, oldVersion, newVersion));
		waiting.push({name: name, go: go});
		settle();
	}

	public static function closeAll():Void {
		live.resize(0);
		tasks.resize(0);
		queued = false;
		waiting.resize(0);
		requests.clear();
		for (_ => conns in openConnections) {
			for (c in conns) c.closed = true;
		}
		openConnections = [];
		for (_ => b in openBackends) {
			try b.checkpoint() catch (_:Dynamic) {}
			try b.close() catch (_:Dynamic) {}
		}
		openBackends = [];
	}

	@:allow(helder.js.dom)
	static function onConnectionClosed(db:IdbDatabase):Void {
		var list = openConnections.get(db.name);
		if (list != null) {
			list.remove(db);
			if (list.length == 0) {
				openConnections.remove(db.name);
				// For disk-backed SQLite databases, flush and close the file handle when no connections remain.
				if (storageDir != null) {
					var b = openBackends.get(db.name);
					if (b != null) {
						openBackends.remove(db.name);
						try b.checkpoint() catch (_:Dynamic) {}
						try b.close() catch (_:Dynamic) {}
					}
				}
			}
		}
	}

	static function getOrOpenBackend(name:String):IdbBackend {
		var b = openBackends.get(name);
		if (b != null) return b;
		b = IdbBackendTools.open(storageDir, name, forceMemoryBackend);
		openBackends.set(name, b);
		return b;
	}

	// ---- Key / KeyPath Helpers ----

	public static function jsToKey(v:Dynamic, ?seen:ObjectMap<Dynamic, Bool>):Null<IdbKeyVal> {
		if (v == null || same(v, undef())) return null;
		if (Std.isOfType(v, Float)) {
			var n:Float = v;
			return Math.isNaN(n) ? null : KNumber(n == 0.0 ? 0.0 : n);
		}
		if (Std.isOfType(v, String)) {
			return KString((v : String));
		}
		if (Std.isOfType(v, Dates.JsDate)) {
			var ms = (v : Dates.JsDate).time;
			return Math.isNaN(ms) ? null : KDate(ms);
		}
		if (Std.isOfType(v, Buffers.JsBuffer)) {
			var b:Buffers.JsBuffer = cast v;
			if (b.data == null) return null;
			var copy = Bytes.alloc(b.data.length);
			if (b.data.length > 0) copy.blit(0, b.data, 0, b.data.length);
			return KBinary(copy);
		}
		if (Std.isOfType(v, TypedArrays.JsTypedArray)) {
			var ta:TypedArrays.JsTypedArray = cast v;
			if (ta.buffer.data == null) return null;
			var byteLen = ta.length() * TypedArrays.WIDTHS[ta.kind];
			var copy = Bytes.alloc(byteLen);
			if (byteLen > 0) copy.blit(0, ta.buffer.data, ta.offset, byteLen);
			return KBinary(copy);
		}
		if (Std.isOfType(v, Buffers.JsDataView)) {
			var dv:Buffers.JsDataView = cast v;
			if (dv.buffer.data == null) return null;
			var byteLen = dv.length();
			var copy = Bytes.alloc(byteLen);
			if (byteLen > 0) copy.blit(0, dv.buffer.data, dv.offset, byteLen);
			return KBinary(copy);
		}
		if (Std.isOfType(v, JsArray)) {
			var arr:JsArray = cast v;
			if (seen == null) seen = new ObjectMap();
			if (seen.exists(arr)) return null;
			seen.set(arr, true);
			var len = Std.int(arr.length);
			var items:Array<IdbKeyVal> = [];
			for (i in 0...len) {
				if (!hasOwnKey(arr, Std.string(i))) return null;
				var item = jsToKey(get(arr, i), seen);
				if (item == null) return null;
				items.push(item);
			}
			seen.remove(arr);
			return KArray(items);
		}
		return null;
	}

	static function requireKey(v:Dynamic):IdbKeyVal {
		var k = jsToKey(v);
		if (k == null) throw new DOMException("The parameter is not a valid key.", "DataError");
		return k;
	}

	public static function keyToJs(k:IdbKeyVal):Dynamic {
		return switch k {
			case KNumber(v): (v : Float);
			case KDate(ms):
				Builtins.installDate();
				Dates.make(ms);
			case KString(s): s;
			case KBinary(b):
				Builtins.installBuffers();
				var copy = Bytes.alloc(b.length);
				if (b.length > 0) copy.blit(0, b, 0, b.length);
				new Buffers.JsBuffer(Buffers.BufferProto, copy, b.length, false);
			case KArray(items):
				array([for (x in items) keyToJs(x)]);
		};
	}

	static function parseKeyPath(v:Dynamic, allowNull:Bool):Null<IdbKeyPath> {
		if (v == null || same(v, undef())) {
			if (allowNull) return null;
			throw new DOMException("Invalid keyPath.", "SyntaxError");
		}
		if (Std.isOfType(v, JsArray)) {
			var arr:JsArray = cast v;
			var len = Std.int(arr.length);
			if (len == 0) throw new DOMException("KeyPath array must not be empty.", "SyntaxError");
			var paths:Array<String> = [];
			for (i in 0...len) {
				var p = str(get(arr, i));
				if (!isValidKeyPathString(p)) throw new DOMException('Invalid keyPath: "$p".', "SyntaxError");
				paths.push(p);
			}
			return KPArray(paths);
		}
		var s = str(v);
		if (!isValidKeyPathString(s)) throw new DOMException('Invalid keyPath: "$s".', "SyntaxError");
		return KPSingle(s);
	}

	static function isValidKeyPathString(s:String):Bool {
		if (s == "") return true;
		var parts = s.split(".");
		// (identifiers: any letter past ASCII taken for one)
		for (p in parts) {
			if (p == "" || p.charCodeAt(0) >= "0".code && p.charCodeAt(0) <= "9".code) return false;
			for (i in 0...p.length) {
				var c = p.charCodeAt(i);
				if (c < 128 && !(c >= "0".code && c <= "9".code || c >= "A".code && c <= "Z".code || c >= "a".code && c <= "z".code || c == "_".code || c == "$".code)) return false;
			}
		}
		return true;
	}

	static function keyPathToJs(kp:Null<IdbKeyPath>):Dynamic {
		if (kp == null) return null;
		return switch kp {
			case KPSingle(p): p;
			case KPArray(ps): array([for (p in ps) (p : Dynamic)]);
		};
	}

	static function evaluateRawPath(value:Dynamic, path:String):PathValue {
		if (path == "") return {found: true, value: value};
		var cur:Dynamic = value;
		var parts = path.split(".");
		for (seg in parts) {
			if (cur == null || same(cur, undef())) return {found: false, value: undef()};
			if (Std.isOfType(cur, String)) {
				if (seg == "length") {
					cur = ((cur : String).length : Float);
					continue;
				}
				return {found: false, value: undef()};
			}
			if (!isObject(cur)) return {found: false, value: undef()};
			if (Std.isOfType(cur, JsArray) && seg == "length") {
				cur = (cur : JsArray).length;
				continue;
			}
			var blob = Std.isOfType(cur, JsDom) && (seg == "size" || seg == "type" || seg == "name" || seg == "lastModified");
			if (blob ? !has(cur, seg) : !hasOwnKey(cur, seg)) return {found: false, value: undef()};
			cur = get(cur, seg);
		}
		return same(cur, undef()) ? {found: false, value: cur} : {found: true, value: cur};
	}

	static function extractKey(value:Dynamic, kp:IdbKeyPath):Null<IdbKeyVal> {
		return switch kp {
			case KPSingle(p):
				var r = evaluateRawPath(value, p);
				r.found ? jsToKey(r.value) : null;
			case KPArray(ps):
				var items:Array<IdbKeyVal> = [];
				for (p in ps) {
					var r = evaluateRawPath(value, p);
					if (!r.found) return null;
					var k = jsToKey(r.value);
					if (k == null) return null;
					items.push(k);
				}
				KArray(items);
		};
	}

	static function extractIndexKeys(value:Dynamic, idx:IdbIndexMeta):Array<IdbKeyVal> {
		if (idx.multiEntry) {
			switch idx.keyPath {
				case KPSingle(p):
					var r = evaluateRawPath(value, p);
					if (!r.found) return [];
					if (Std.isOfType(r.value, JsArray)) {
						var arr:JsArray = cast r.value;
						var len = Std.int(arr.length);
						var out:Array<IdbKeyVal> = [];
						var seenBytes:Map<String, Bool> = [];
						for (i in 0...len) {
							if (!has(arr, i)) continue;
							var k = jsToKey(get(arr, i));
							if (k == null) continue;
							var hex = IdbKey.encode(k).toHex();
							if (!seenBytes.exists(hex)) {
								seenBytes.set(hex, true);
								out.push(k);
							}
						}
						return out;
					} else {
						var k = jsToKey(r.value);
						return k != null ? [k] : [];
					}
				case KPArray(_):
					return [];
			}
		} else {
			var k = extractKey(value, idx.keyPath);
			return k != null ? [k] : [];
		}
	}

	// (the key put at its path, the objects to it made; null: only whether it can be)
	static function injectKey(value:Dynamic, kp:IdbKeyPath, key:Null<Float>):Bool {
		var parts = switch kp {
			case KPSingle(p) if (p != ""): p.split(".");
			case _: return false;
		}
		var cur:Dynamic = value;
		for (i in 0...parts.length - 1) {
			if (!isObject(cur)) return false;
			if (!hasOwnKey(cur, parts[i])) {
				if (key == null) return true;
				(cur : JsObject).setOwn(parts[i], new JsObject(Builtins.ObjectProto));
			}
			cur = get(cur, parts[i]);
		}
		if (!isObject(cur)) return false;
		if (key != null) (cur : JsObject).setOwn(parts[parts.length - 1], key);
		return true;
	}

	// (an Int64 a script sees, up to 2^53)
	static function float(v:Int64):Float
		return v.high * 4294967296.0 + (v.low >>> 16) * 65536.0 + (v.low & 0xFFFF);

	// ([EnforceRange] unsigned long)
	static function enforced(v:Dynamic):Float {
		var f = num(v);
		if (!Math.isFinite(f) || (f = f < 0 ? Math.fceil(f) : Math.ffloor(f)) < 0 || f > 4294967295.0) error("TypeError", "The value is outside the range of an unsigned long.");
		return f;
	}

	static function toRange(query:Dynamic):Null<IdbRange> {
		if (query == null || same(query, undef())) return null;
		if (Std.isOfType(query, JsDom) && Std.isOfType((query : JsDom).target, IdbKeyRangeObj)) {
			return ((query : JsDom).target : IdbKeyRangeObj).toRange();
		}
		var k = requireKey(query);
		var enc = IdbKey.encode(k);
		return {lower: enc, upper: enc, lowerOpen: false, upperOpen: false};
	}

	static function parseDirection(v:Dynamic):IdbDirection {
		var s = absent(v) ? "next" : str(v), i = DIRECTIONS.indexOf(s);
		if (i < 0) error("TypeError", "The provided value '" + s + "' is not a valid enum value of type IDBCursorDirection.");
		return [Next, NextUnique, Prev, PrevUnique][i];
	}

	static final DIRECTIONS = "next nextunique prev prevunique".split(" ");

	static function directionName(d:IdbDirection):String
		return DIRECTIONS[[Next, NextUnique, Prev, PrevUnique].indexOf(d)];

	static function makeStringList(names:Array<String>):JsObject {
		var sorted = names.copy();
		sorted.sort((a, b) -> a < b ? -1 : a > b ? 1 : 0);
		var arr:JsArray = array([for (n in sorted) (n : Dynamic)]);
		arr.setOwn("contains", Builtins.native("contains", 1, (_, a, _) -> {
			var q = str(arg(a, 0));
			sorted.contains(q);
		}), Attr.HIDDEN);
		arr.setOwn("item", Builtins.native("item", 1, (_, a, _) -> {
			var idx = ulong(arg(a, 0));
			idx >= 0 && idx < sorted.length ? (sorted[idx] : Dynamic) : null;
		}), Attr.HIDDEN);
		return arr;
	}

	// ---- Wrappers ----

	static function wrapRequest(req:IdbRequest):JsDom {
		if (req.script != null) return cast req.script;
		var p = Std.isOfType(req, IdbOpenDbRequest) ? proto("IDBOpenDBRequest") : proto("IDBRequest");
		var o = new JsDom(p, req);
		req.script = o;
		return o;
	}

	static function wrapDb(db:IdbDatabase):JsDom {
		if (db.script != null) return cast db.script;
		var o = new JsDom(proto("IDBDatabase"), db);
		db.script = o;
		return o;
	}

	static function wrapTx(tx:IdbTransaction):JsDom {
		if (tx.script != null) return cast tx.script;
		var o = new JsDom(proto("IDBTransaction"), tx);
		tx.script = o;
		return o;
	}

	static function wrapVersionChangeEvent(ev:IdbVersionChangeEvent):JsDom {
		if (ev.script != null) return cast ev.script;
		var o = new JsDom(proto("IDBVersionChangeEvent"), ev);
		ev.script = o;
		return o;
	}

	static function wrapStore(s:IdbObjectStore):JsDom
		return s.script ??= new JsDom(proto("IDBObjectStore"), s);

	static function wrapIndex(i:IdbIndexObj):JsDom
		return i.script ??= new JsDom(proto("IDBIndex"), i);

	static function wrapCursor(c:IdbCursorObj):JsDom
		return c.script ??= new JsDom(proto(c.withValue ? "IDBCursorWithValue" : "IDBCursor"), c);

	static function wrapRange(r:IdbKeyRangeObj):JsDom
		return new JsDom(proto("IDBKeyRange"), r);

	// ---- Core Store / Index Operations ----

	// (a value as it is now, its getters run with the transaction inactive)
	static function cloned(tx:IdbTransaction, value:Dynamic):Bytes {
		tx.active = false;
		var b = try IdbCodec.encode(value) catch (e:Dynamic) {
			tx.active = true;
			throw e;
		}
		tx.active = true;
		return b;
	}

	// put and add: what is wrong with them thrown at once
	static function write(t:Dynamic, a:Array<Dynamic>, noOverwrite:Bool):Dynamic {
		var store = self(t, IdbObjectStore);
		store.check(true);
		var meta = store.meta, given = !absent(arg(a, 1));
		if (meta.keyPath != null ? given : !given && !meta.autoIncrement)
			throw new DOMException("The object store's key " + (given ? "is in the value, not given" : "is missing") + ".", "DataError");
		var key = given ? requireKey(a[1]) : null, bytes = cloned(store.transaction, a[0]);
		if (meta.keyPath != null) {
			var value = IdbCodec.decode(bytes);
			key = keyOf(value, meta.keyPath);
			if (key == null && !(meta.autoIncrement && injectKey(value, meta.keyPath, null)))
				throw new DOMException("Evaluating the object store's key path did not yield a value.", "DataError");
		}
		return request(t, store.transaction, () -> storeWrite(store, bytes, key, noOverwrite));
	}

	// (a key path's key: null where it finds nothing, an invalid one a DataError)
	static function keyOf(value:Dynamic, kp:IdbKeyPath):Null<IdbKeyVal> {
		var k = extractKey(value, kp);
		if (k == null && switch kp {
			case KPSingle(p): evaluateRawPath(value, p).found;
			case KPArray(_): true;
		}) throw new DOMException("Evaluating the object store's key path yielded a value that is not a valid key.", "DataError");
		return k;
	}

	static function request(source:Dynamic, tx:IdbTransaction, run:() -> Dynamic):JsDom {
		var req = new IdbRequest();
		req.source = source;
		req.transaction = tx;
		tx.enqueue(req, run);
		return wrapRequest(req);
	}

	static function storeWrite(store:IdbObjectStore, clonedBytes:Bytes, keyVal:Null<IdbKeyVal>, noOverwrite:Bool):Dynamic {
		var backend = store.transaction.db.backend, meta = backend.getStore(store.meta.name);
		if (meta == null) throw new DOMException("Object store was deleted.", "NotFoundError");
		store.meta = meta;
		var clonedVal = IdbCodec.decode(clonedBytes), nextKey = meta.nextKey;
		// (a record not stored uses no key)
		function refuse(text:String) {
			if (meta.nextKey != nextKey) backend.updateStoreNextKey(meta.id, meta.nextKey = nextKey);
			throw new DOMException(text, "ConstraintError");
		}
		if (meta.autoIncrement) {
			// (its generator: past 2^53 it has no more keys)
			var used = switch keyVal {
				case null:
					var n = float(meta.nextKey);
					if (meta.nextKey > Int64.make(0x200000, 0)) throw new DOMException("The key generator reached its limit.", "ConstraintError");
					keyVal = KNumber(n);
					if (meta.keyPath != null) {
						injectKey(clonedVal, meta.keyPath, n);
						clonedBytes = IdbCodec.encode(clonedVal);
					}
					n;
				case KNumber(n): Math.ffloor(Math.min(n, 9007199254740992.0));
				case _: 0.0;
			}
			if (used >= float(meta.nextKey)) {
				meta.nextKey = Int64.fromFloat(Math.min(used, 9007199254740991.0)) + Int64.ofInt(used > 9007199254740991.0 ? 2 : 1);
				backend.updateStoreNextKey(meta.id, meta.nextKey);
			}
		}

		var keyBytes = IdbKey.encode(keyVal);
		var existed = backend.hasRecord(meta.id, keyBytes);
		if (noOverwrite && existed) {
			refuse("Key already exists in the object store.");
		}

		// Validate & update indexes
		var indexes = backend.listIndexes(meta.id);
		var prevValueBytes:Null<Bytes> = existed ? backend.getRecord(meta.id, keyBytes) : null;
		if (existed) backend.deleteIndexEntriesForPrimaryKey(meta.id, keyBytes);

		var insertedEntries:Array<{indexId:Int, idxKey:Bytes}> = [];
		for (idx in indexes) {
			var idxKeys = extractIndexKeys(clonedVal, idx);
			for (ik in idxKeys) {
				var ikBytes = IdbKey.encode(ik);
				if (!backend.putIndexEntry(idx.id, ikBytes, keyBytes, idx.unique)) {
					// Roll back partial index writes for this record
					backend.deleteIndexEntriesForPrimaryKey(meta.id, keyBytes);
					if (prevValueBytes != null) {
						var prevVal = IdbCodec.decode(prevValueBytes);
						for (rIdx in indexes) {
							for (rik in extractIndexKeys(prevVal, rIdx)) {
								backend.putIndexEntry(rIdx.id, IdbKey.encode(rik), keyBytes, false);
							}
						}
					}
					refuse('Unable to add key to index "${idx.name}": at least one key does not satisfy the uniqueness requirements.');
				}
				insertedEntries.push({indexId: idx.id, idxKey: ikBytes});
			}
		}

		backend.putRecord(meta.id, keyBytes, clonedBytes, false);
		return keyToJs(keyVal);
	}

	static function populateIndex(backend:IdbBackend, storeId:Int, idx:IdbIndexMeta):Void {
		var recs = backend.queryRecords(storeId, null, Next, null, null);
		for (r in recs) {
			var val = IdbCodec.decode(r.value);
			var idxKeys = extractIndexKeys(val, idx);
			for (ik in idxKeys) {
				if (!backend.putIndexEntry(idx.id, IdbKey.encode(ik), r.key, idx.unique)) {
					throw new DOMException('Index "${idx.name}" could not be created: duplicate key violates unique constraint.', "ConstraintError");
				}
			}
		}
	}

	// ---- Cursor Iteration ----

	static function stepCursor(cursor:IdbCursorObj, ?targetKey:Bytes, ?targetPrimaryKey:Bytes, advanceCount:Int = 1):Dynamic {
		var backend = cursor.store.transaction.db.backend;
		var desc = cursor.direction == Prev || cursor.direction == PrevUnique;
		var unique = cursor.direction == NextUnique || cursor.direction == PrevUnique;

		if (cursor.index == null) {
			// ObjectStore cursor
			var effectiveRange:Null<IdbRange> = cursor.range;
			var afterKey = cursor.currentKeyBytes;
			if (targetKey != null) {
				// Jump to >= targetKey (asc) or <= targetKey (desc)
				effectiveRange = clampRange(cursor.range, targetKey, desc);
				afterKey = null;
			}
			var rows = backend.queryRecords(cursor.store.meta.id, effectiveRange, cursor.direction, advanceCount, afterKey);
			if (rows.length < advanceCount) {
				cursor.gotValue = false;
				return null;
			}
			var hit = rows[advanceCount - 1];
			cursor.moved(hit.key, hit.key, hit.value);
			return wrapCursor(cursor);
		} else {
			// Index cursor
			var effectiveRange:Null<IdbRange> = cursor.range;
			var afterIdxKey = cursor.currentKeyBytes;
			var afterPk = cursor.currentPrimaryKeyBytes;
			if (targetKey != null) {
				effectiveRange = clampRange(cursor.range, targetKey, desc);
				afterIdxKey = null;
				afterPk = null;
			}
			var entries = backend.queryIndex(cursor.index.meta.id, cursor.store.meta.id, effectiveRange, cursor.direction,
				targetPrimaryKey != null ? null : advanceCount, cursor.withValue, afterIdxKey, unique ? null : afterPk);
			if (targetPrimaryKey != null && targetKey != null) {
				// Filter to first entry matching (idxKey == targetKey && pk >=/<= targetPrimaryKey) or idxKey >/< targetKey
				var filtered:Array<IdbIndexEntry> = [];
				for (e in entries) {
					var ck = IdbKey.compareBytes(e.indexKey, targetKey);
					if (ck == 0) {
						var cp = IdbKey.compareBytes(e.primaryKey, targetPrimaryKey);
						if (desc ? cp <= 0 : cp >= 0) filtered.push(e);
					} else if (desc ? ck < 0 : ck > 0) {
						filtered.push(e);
					}
					if (filtered.length >= advanceCount) break;
				}
				entries = filtered;
			}
			if (entries.length < advanceCount) {
				cursor.gotValue = false;
				return null;
			}
			var hit = entries[advanceCount - 1];
			cursor.moved(hit.indexKey, hit.primaryKey, hit.value);
			return wrapCursor(cursor);
		}
	}

	static function clampRange(base:Null<IdbRange>, bound:Bytes, desc:Bool):IdbRange {
		var lower = base != null ? base.lower : null;
		var upper = base != null ? base.upper : null;
		var lowerOpen = base != null ? base.lowerOpen : false;
		var upperOpen = base != null ? base.upperOpen : false;
		if (!desc) {
			if (lower == null || IdbKey.compareBytes(bound, lower) > 0) {
				lower = bound;
				lowerOpen = false;
			}
		} else {
			if (upper == null || IdbKey.compareBytes(bound, upper) < 0) {
				upper = bound;
				upperOpen = false;
			}
		}
		return {lower: lower, upper: upper, lowerOpen: lowerOpen, upperOpen: upperOpen};
	}

	// ---- Factory Operations ----

	static function openDatabase(name:String, versionArg:Dynamic):JsDom {
		var hasVersion = !same(versionArg, undef());
		var requestedVersion:Int64 = Int64.ofInt(0);
		if (hasVersion) {
			var v = num(versionArg);
			if (Math.isNaN(v) || !Math.isFinite(v) || v < 1.0 || v > 9007199254740991.0) {
				throw new DOMException("The version provided must be a positive integer.", "TypeError");
			}
			requestedVersion = Int64.fromFloat(Math.ffloor(v));
		}

		var req = new IdbOpenDbRequest();
		inTurn(name, done -> try {
			var backend = getOrOpenBackend(name), oldVersion = backend.getVersion();
			var version = hasVersion ? requestedVersion : oldVersion == Int64.ofInt(0) ? Int64.ofInt(1) : oldVersion;
			if (version < oldVersion) throw new DOMException('The requested version ($version) is less than the existing version ($oldVersion).', "VersionError");
			if (version == oldVersion) {
				req.settle(wrapDb(connect(name, version, backend)), null);
				fire(req, new Event("success"));
				return done();
			}
			alone(name, req, oldVersion, version, () -> try {
				// (its last connection closed a file)
				var backend = getOrOpenBackend(name), db = connect(name, version, backend);
				var tx = db.versionChangeTx = new IdbTransaction(db, "versionchange", db.names.copy());
				live.push(tx);
				tx.start();
				backend.setVersion(version);
				req.settle(wrapDb(db), null);
				req.transaction = tx;
				tx.onFinished = committed -> {
					req.transaction = null;
					var closed = db.closed;
					if (committed && !closed) req.settle(wrapDb(db), null) else {
						req.settle(undef(), abortError());
						db.close();
					}
					settle();
					fire(req, committed && !closed ? new Event("success") : new Event("error", {bubbles: true, cancelable: true}));
					done();
				};
				var threw = fire(req, new IdbVersionChangeEvent("upgradeneeded", null, oldVersion, version));
				tx.active = false;
				if (threw) tx.abortInternal(abortError());
				tx.step();
			} catch (e:Dynamic) failed(req, e, done));
		} catch (e:Dynamic) failed(req, e, done));
		return wrapRequest(req);
	}

	static function connect(name:String, version:Int64, backend:IdbBackend):IdbDatabase {
		var db = new IdbDatabase(name, version, backend), list = openConnections.get(name) ?? [];
		list.push(db);
		openConnections.set(name, list);
		return db;
	}

	static function failed(req:IdbRequest, e:Dynamic, done:() -> Void) {
		req.settle(undef(), Bind.toError(e));
		fire(req, new Event("error", {bubbles: true, cancelable: true}));
		done();
	}

	static function deleteDatabase(name:String):JsDom {
		var req = new IdbOpenDbRequest();
		inTurn(name, done -> try {
			var oldVersion = openBackends.exists(name) ? openBackends.get(name).getVersion() : storageDir != null ? IdbBackendTools.readDiskVersion(storageDir,
				name) : Int64.ofInt(0);
			alone(name, req, oldVersion, null, () -> try {
				var b = openBackends.get(name);
				if (b != null) {
					openBackends.remove(name);
					try b.close() catch (_:Dynamic) {}
				}
				IdbBackendTools.deleteFiles(storageDir, name);
				req.settle(undef(), null);
				fire(req, new IdbVersionChangeEvent("success", null, oldVersion, null));
				done();
			} catch (e:Dynamic) failed(req, e, done));
		} catch (e:Dynamic) failed(req, e, done));
		return wrapRequest(req);
	}

	static function listDatabases():Dynamic {
		var seen:Map<String, Int64> = [];
		for (name => b in openBackends) {
			var v = b.getVersion();
			if (v > Int64.ofInt(0)) seen.set(name, v);
		}
		for (entry in IdbBackendTools.listDiskDatabases(storageDir)) {
			if (!seen.exists(entry.name)) seen.set(entry.name, entry.version);
		}
		var out:Array<Dynamic> = [];
		for (name => ver in seen) {
			var o = new JsObject(Builtins.ObjectProto);
			o.setOwn("name", name);
			o.setOwn("version", float(ver));
			out.push(o);
		}
		return array(out);
	}

	// ---- Interface Setup ----

	public static function setup():Void {
		Builtins.installPromise();
		// (a page left: its connections closed, or the next one's upgrade would wait for them)
		Dom.unloads.push(scope -> if (scope == Dom.window) closeAll());
		Bind.register((x:Dynamic) -> {
			if (Std.isOfType(x, IdbVersionChangeEvent)) return wrapVersionChangeEvent(cast x);
			if (Std.isOfType(x, IdbRequest)) return wrapRequest(cast x);
			if (Std.isOfType(x, IdbDatabase)) return wrapDb(cast x);
			if (Std.isOfType(x, IdbTransaction)) return wrapTx(cast x);
			if (Std.isOfType(x, IdbObjectStore)) return wrapStore(cast x);
			if (Std.isOfType(x, IdbIndexObj)) return wrapIndex(cast x);
			if (Std.isOfType(x, IdbCursorObj)) return wrapCursor(cast x);
			if (Std.isOfType(x, IdbKeyRangeObj)) return wrapRange(cast x);
			return null;
		});

		// ---- IDBVersionChangeEvent ----
		var vce = iface("IDBVersionChangeEvent", "Event", 1, (a, nt) -> {
			var type = str(a[0]);
			var d = dict(arg(a, 1));
			var oldV = Int64.ofInt(0);
			var newV:Null<Int64> = null;
			if (d != null) {
				var ov = member(d, "oldVersion");
				if (!absent(ov) && ov != null) oldV = Int64.fromFloat(Math.ffloor(num(ov)));
				var nv = member(d, "newVersion");
				if (!absent(nv) && nv != null) newV = Int64.fromFloat(Math.ffloor(num(nv)));
			}
			var ev = new IdbVersionChangeEvent(type, {bubbles: memberBool(d, "bubbles"), cancelable: memberBool(d, "cancelable")}, oldV, newV);
			var o = new JsDom(protoFor(nt, "IDBVersionChangeEvent"), ev);
			ev.script = o;
			return o;
		});
		attr(vce, "oldVersion", t -> float(self(t, IdbVersionChangeEvent).oldVersion));
		attr(vce, "newVersion", t -> {
			var nv = self(t, IdbVersionChangeEvent).newVersion;
			nv == null ? null : float(nv);
		});

		// ---- IDBKeyRange ----
		var kr = iface("IDBKeyRange", null);
		attr(kr, "lower", t -> {
			var r = self(t, IdbKeyRangeObj);
			r.lower == null ? undef() : keyToJs(r.lower);
		});
		attr(kr, "upper", t -> {
			var r = self(t, IdbKeyRangeObj);
			r.upper == null ? undef() : keyToJs(r.upper);
		});
		attr(kr, "lowerOpen", t -> self(t, IdbKeyRangeObj).lowerOpen);
		attr(kr, "upperOpen", t -> self(t, IdbKeyRangeObj).upperOpen);
		op(kr, "includes", 1, (t, a) -> {
			var r = self(t, IdbKeyRangeObj);
			r.includes(requireKey(a[0]));
		});
		var krCtor:JsObject = Builtins.globals.get("IDBKeyRange");
		op(krCtor, "only", 1, (_, a) -> {
			var k = requireKey(a[0]);
			wrapRange(new IdbKeyRangeObj(k, k, false, false));
		});
		op(krCtor, "lowerBound", 1, (_, a) -> {
			var k = requireKey(a[0]);
			var open = !absent(arg(a, 1)) && bool(arg(a, 1));
			wrapRange(new IdbKeyRangeObj(k, null, open, true));
		});
		op(krCtor, "upperBound", 1, (_, a) -> {
			var k = requireKey(a[0]);
			var open = !absent(arg(a, 1)) && bool(arg(a, 1));
			wrapRange(new IdbKeyRangeObj(null, k, true, open));
		});
		op(krCtor, "bound", 2, (_, a) -> {
			var lo = requireKey(a[0]);
			var hi = requireKey(a[1]);
			var loOpen = !absent(arg(a, 2)) && bool(arg(a, 2));
			var hiOpen = !absent(arg(a, 3)) && bool(arg(a, 3));
			var cmp = IdbKey.compare(lo, hi);
			if (cmp > 0 || (cmp == 0 && (loOpen || hiOpen))) {
				throw new DOMException("The lower key is greater than the upper key.", "DataError");
			}
			wrapRange(new IdbKeyRangeObj(lo, hi, loOpen, hiOpen));
		});

		// ---- IDBRequest & IDBOpenDBRequest ----
		var reqP = iface("IDBRequest", "EventTarget");
		attr(reqP, "result", t -> {
			var r = self(t, IdbRequest);
			if (!r.done) throw new DOMException("The request has not finished.", "InvalidStateError");
			r.result;
		});
		attr(reqP, "error", t -> {
			var r = self(t, IdbRequest);
			if (!r.done) throw new DOMException("The request has not finished.", "InvalidStateError");
			r.error;
		});
		attr(reqP, "source", t -> self(t, IdbRequest).source);
		attr(reqP, "transaction", t -> {
			var tx = self(t, IdbRequest).transaction;
			tx == null ? null : wrapTx(tx);
		});
		attr(reqP, "readyState", t -> self(t, IdbRequest).readyState);
		Events.handler(reqP, "onsuccess", "success");
		Events.handler(reqP, "onerror", "error");

		var openReqP = iface("IDBOpenDBRequest", "IDBRequest");
		Events.handler(openReqP, "onblocked", "blocked");
		Events.handler(openReqP, "onupgradeneeded", "upgradeneeded");

		// ---- IDBDatabase ----
		var dbP = iface("IDBDatabase", "EventTarget");
		attr(dbP, "name", t -> self(t, IdbDatabase).name);
		attr(dbP, "version", t -> float(self(t, IdbDatabase).version));
		attr(dbP, "objectStoreNames", t -> makeStringList(self(t, IdbDatabase).names));
		op(dbP, "createObjectStore", 1, (t, a) -> {
			var db = self(t, IdbDatabase);
			var tx = db.versionChangeTx;
			if (tx == null) throw new DOMException("createObjectStore can only be called during a versionchange transaction.", "InvalidStateError");
			tx.checkActive();
			var name = str(a[0]);
			var opt = dict(arg(a, 1));
			var kpVal = member(opt, "keyPath");
			var kp = absent(kpVal) || kpVal == null ? null : parseKeyPath(kpVal, true);
			if (db.backend.getStore(name) != null) throw new DOMException('An object store with the name "$name" already exists.', "ConstraintError");
			var autoInc = memberBool(opt, "autoIncrement");
			if (autoInc && kp != null) {
				switch kp {
					case KPSingle("") | KPArray(_):
						throw new DOMException("autoIncrement cannot be used with empty or array keyPath.", "InvalidAccessError");
					case _:
				}
			}
			var meta = db.backend.createStore(name, kp, autoInc);
			db.refresh();
			tx.scopeNames = db.names;
			wrapStore(tx.store(meta, true));
		});
		op(dbP, "deleteObjectStore", 1, (t, a) -> {
			var db = self(t, IdbDatabase);
			var tx = db.versionChangeTx;
			if (tx == null) throw new DOMException("deleteObjectStore can only be called during a versionchange transaction.", "InvalidStateError");
			tx.checkActive();
			var name = str(a[0]);
			var meta = db.backend.getStore(name);
			if (meta == null) throw new DOMException('Object store "$name" not found.', "NotFoundError");
			db.backend.deleteStore(name);
			for (s in tx.stores) if (s.meta.id == meta.id) s.deleted = true;
			db.refresh();
			tx.scopeNames = db.names;
			undef();
		});
		op(dbP, "transaction", 1, (t, a) -> {
			var db = self(t, IdbDatabase);
			if (db.versionChangeTx != null) throw new DOMException("A version change transaction is running.", "InvalidStateError");
			if (db.closed) throw new DOMException("The database connection is closing.", "InvalidStateError");
			var names:Array<String> = [];
			var sArg = a[0];
			if (Std.isOfType(sArg, String)) {
				names.push((sArg : String));
			} else if (isObject(sArg)) {
				for (x in sequence(sArg)) {
					var n = str(x);
					if (!names.contains(n)) names.push(n);
				}
			} else {
				names.push(str(sArg));
			}
			var mode = absent(arg(a, 1)) ? "readonly" : str(arg(a, 1)), given = member(dict(arg(a, 2)), "durability");
			var durability = absent(given) ? "default" : str(given);
			if (!["default", "strict", "relaxed"].contains(durability)) error("TypeError", "The provided value '" + durability + "' is not a valid enum value of type IDBTransactionDurability.");
			for (n in names) if (!db.names.contains(n)) throw new DOMException('Object store "$n" not found.', "NotFoundError");
			if (names.length == 0) throw new DOMException("At least one object store name must be provided.", "InvalidAccessError");
			if (mode != "readonly" && mode != "readwrite") throw new DOMException('Invalid transaction mode: "$mode".', "TypeError");
			var tx = new IdbTransaction(db, mode, names, durability);
			live.push(tx);
			task(() -> {
				tx.active = false;
				settle();
			});
			wrapTx(tx);
		});
		op(dbP, "close", 0, (t, _) -> {
			self(t, IdbDatabase).close();
			undef();
		});
		Events.handler(dbP, "onabort", "abort");
		Events.handler(dbP, "onclose", "close");
		Events.handler(dbP, "onerror", "error");
		Events.handler(dbP, "onversionchange", "versionchange");

		// ---- IDBTransaction ----
		var txP = iface("IDBTransaction", "EventTarget");
		attr(txP, "db", t -> wrapDb(self(t, IdbTransaction).db));
		attr(txP, "mode", t -> self(t, IdbTransaction).mode);
		attr(txP, "durability", t -> self(t, IdbTransaction).durability);
		attr(txP, "error", t -> self(t, IdbTransaction).error);
		attr(txP, "objectStoreNames", t -> makeStringList(self(t, IdbTransaction).scopeNames));
		op(txP, "objectStore", 1, (t, a) -> {
			var tx = self(t, IdbTransaction);
			wrapStore(tx.getStoreObj(str(a[0])));
		});
		op(txP, "abort", 0, (t, _) -> {
			self(t, IdbTransaction).abort();
			undef();
		});
		op(txP, "commit", 0, (t, _) -> {
			self(t, IdbTransaction).commit();
			undef();
		});
		Events.handler(txP, "onabort", "abort");
		Events.handler(txP, "oncomplete", "complete");
		Events.handler(txP, "onerror", "error");

		// ---- IDBObjectStore ----
		var osP = iface("IDBObjectStore", null);
		// (a name set during a version change: another's a ConstraintError)
		function rename(tx:IdbTransaction, deleted:Bool, from:String, to:String, taken:Array<String>):Bool {
			if (deleted || tx.mode != "versionchange") throw new DOMException("It can only be renamed during a versionchange transaction.", "InvalidStateError");
			tx.checkActive();
			if (from != to && taken.contains(to)) throw new DOMException('The name "$to" is taken.', "ConstraintError");
			return from != to;
		}
		attr(osP, "name", t -> self(t, IdbObjectStore).meta.name, (t, v) -> {
			var s = self(t, IdbObjectStore), tx = s.transaction, name = str(v);
			if (!rename(tx, s.deleted, s.meta.name, name, tx.db.names)) return;
			tx.db.backend.renameStore(s.meta.name, name);
			s.meta = tx.db.backend.getStore(name);
			tx.db.refresh();
			tx.scopeNames = tx.db.names;
		});
		attr(osP, "keyPath", t -> {
			var o:JsObject = t, kp = self(t, IdbObjectStore).meta.keyPath;
			if (!o.hasOwn("\x00keyPath")) o.setOwn("\x00keyPath", keyPathToJs(kp), Attr.HIDDEN);
			o.getOwn("\x00keyPath");
		});
		attr(osP, "autoIncrement", t -> self(t, IdbObjectStore).meta.autoIncrement);
		attr(osP, "transaction", t -> wrapTx(self(t, IdbObjectStore).transaction));
		attr(osP, "indexNames", t -> {
			var s = self(t, IdbObjectStore);
			makeStringList(s.deleted ? [] : try [for (idx in s.transaction.db.backend.listIndexes(s.meta.id)) idx.name] catch (_:Dynamic) []);
		});

		// (a key or a range, where one must be given)
		function query(v:Dynamic):IdbRange
			return toRange(v) ?? throw new DOMException("The parameter is not a valid key or key range.", "DataError");
		// (getAll's, getAllKeys' and getAllRecords' arguments: a query and a count, or a dictionary of them with a direction)
		function all(v:Dynamic, count:Dynamic):{range:Null<IdbRange>, count:Null<Int>, direction:IdbDirection} {
			var o:Dynamic = null;
			if (isObject(v) && !(Std.isOfType(v, JsDom) && Std.isOfType((v : JsDom).target, IdbKeyRangeObj)) && !Std.isOfType(v, Dates.JsDate)
				&& !Std.isOfType(v, JsArray) && !Std.isOfType(v, Buffers.JsBuffer) && !Std.isOfType(v, TypedArrays.JsTypedArray) && !Std.isOfType(v, Buffers.JsDataView)) {
				o = v;
				count = member(o, "count");
			}
			var n = absent(count) ? 0.0 : enforced(count), direction = o == null ? Next : parseDirection(member(o, "direction"));
			return {range: toRange(o == null ? v : member(o, "query")), count: n == 0 || n > 2147483647.0 ? null : Std.int(n), direction: direction};
		}
		var recP = iface("IDBRecord", null);
		for (k in ["key", "primaryKey", "value"]) attr(recP, k, t -> self(t, haxe.ds.StringMap).get(k));
		function record(key:Bytes, primary:Bytes, value:Bytes):Dynamic
			return new JsDom(recP, ["key" => keyToJs(IdbKey.decode(key)), "primaryKey" => keyToJs(IdbKey.decode(primary)), "value" => IdbCodec.decode(value)]);

		function read(t:Dynamic, range:() -> Null<IdbRange>, f:(IdbBackend, Int, Null<IdbRange>) -> Dynamic, write = false):JsDom {
			var s = self(t, IdbObjectStore);
			s.check(write);
			var r = range();
			return request(t, s.transaction, () -> f(s.transaction.db.backend, s.meta.id, r));
		}
		op(osP, "put", 1, (t, a) -> write(t, a, false));
		op(osP, "add", 1, (t, a) -> write(t, a, true));
		op(osP, "get", 1, (t, a) -> read(t, () -> query(a[0]), (b, id, range) -> {
			var rows = b.queryRecords(id, range, Next, 1, null);
			rows.length == 0 ? undef() : IdbCodec.decode(rows[0].value);
		}));
		op(osP, "getKey", 1, (t, a) -> read(t, () -> query(a[0]), (b, id, range) -> {
			var ks = b.queryRecordKeys(id, range, Next, 1, null);
			ks.length == 0 ? undef() : keyToJs(IdbKey.decode(ks[0]));
		}));
		for (name in ["getAll", "getAllKeys", "getAllRecords"]) op(osP, name, 0, (t, a) -> {
			var s = self(t, IdbObjectStore);
			s.check();
			var q = all(arg(a, 0), name == "getAllRecords" ? undef() : arg(a, 1)), b = s.transaction.db.backend;
			return request(t, s.transaction, () -> array(name == "getAllKeys" ? [for (k in b.queryRecordKeys(s.meta.id, q.range, q.direction, q.count, null)) keyToJs(IdbKey.decode(k))] : [
				for (r in b.queryRecords(s.meta.id, q.range, q.direction, q.count, null)) name == "getAll" ? IdbCodec.decode(r.value) : record(r.key, r.key, r.value)
			]));
		});
		op(osP, "delete", 1, (t, a) -> read(t, () -> query(a[0]), (b, id, range) -> {
			b.deleteRange(id, range);
			undef();
		}, true));
		op(osP, "clear", 0, (t, _) -> read(t, () -> null, (b, id, _) -> {
			b.clearStore(id);
			undef();
		}, true));
		op(osP, "count", 0, (t, a) -> read(t, () -> toRange(arg(a, 0)), (b, id, range) -> (b.countRecords(id, range) : Float)));
		op(osP, "createIndex", 2, (t, a) -> {
			var s = self(t, IdbObjectStore);
			var tx = s.transaction;
			if (tx.mode != "versionchange") throw new DOMException("createIndex can only be called during a versionchange transaction.", "InvalidStateError");
			s.check();
			var name = str(a[0]);
			for (existing in tx.db.backend.listIndexes(s.meta.id)) {
				if (existing.name == name) throw new DOMException('An index with the name "$name" already exists.', "ConstraintError");
			}
			// (a path given is a string, null's and undefined's too)
			var kp = parseKeyPath(Std.isOfType(a[1], JsArray) ? a[1] : str(a[1]), false);
			var opt = dict(arg(a, 2));
			var unique = memberBool(opt, "unique");
			var multiEntry = memberBool(opt, "multiEntry");
			if (multiEntry) {
				switch kp {
					case KPArray(_): throw new DOMException("multiEntry cannot be true when keyPath is an array.", "InvalidAccessError");
					case _:
				}
			}
			var meta = tx.db.backend.createIndex(s.meta.id, name, kp, unique, multiEntry);
			// (what is in the store that can't be in it: the transaction aborts, later)
			try populateIndex(tx.db.backend, s.meta.id, meta) catch (e:DOMException) task(() -> tx.abortInternal(Bind.toError(e)));
			wrapIndex(new IdbIndexObj(s, meta));
		});
		op(osP, "deleteIndex", 1, (t, a) -> {
			var s = self(t, IdbObjectStore);
			var tx = s.transaction;
			if (tx.mode != "versionchange") throw new DOMException("deleteIndex can only be called during a versionchange transaction.", "InvalidStateError");
			s.check();
			var name = str(a[0]), found = Lambda.find(tx.db.backend.listIndexes(s.meta.id), i -> i.name == name);
			if (found == null) throw new DOMException('Index "$name" not found.', "NotFoundError");
			tx.db.backend.deleteIndex(s.meta.id, name);
			for (i in s.indexes) if (i.meta.id == found.id) i.deleted = true;
			undef();
		});
		op(osP, "index", 1, (t, a) -> {
			var s = self(t, IdbObjectStore);
			if (s.deleted || s.transaction.finished) throw new DOMException("The transaction has finished.", "InvalidStateError");
			var name = str(a[0]);
			for (existing in s.transaction.db.backend.listIndexes(s.meta.id))
				if (existing.name == name) return wrapIndex(Lambda.find(s.indexes, i -> !i.deleted && i.meta.id == existing.id) ?? new IdbIndexObj(s, existing));
			throw new DOMException('Index "$name" not found.', "NotFoundError");
		});
		function open(t:Dynamic, a:Array<Dynamic>, s:IdbObjectStore, idx:Null<IdbIndexObj>, withValue:Bool):Dynamic {
			if (idx == null) s.check() else idx.check();
			var range = toRange(arg(a, 0)), req = new IdbRequest();
			req.source = t;
			req.transaction = s.transaction;
			var cursor = new IdbCursorObj(t, s, idx, parseDirection(arg(a, 1)), range, withValue, req);
			s.transaction.enqueue(req, () -> stepCursor(cursor));
			return wrapRequest(req);
		}
		op(osP, "openCursor", 0, (t, a) -> open(t, a, self(t, IdbObjectStore), null, true));
		op(osP, "openKeyCursor", 0, (t, a) -> open(t, a, self(t, IdbObjectStore), null, false));

		// ---- IDBIndex ----
		var idxP = iface("IDBIndex", null);
		attr(idxP, "name", t -> self(t, IdbIndexObj).meta.name, (t, v) -> {
			var i = self(t, IdbIndexObj), s = i.objectStore, b = s.transaction.db.backend, name = str(v);
			if (!rename(s.transaction, i.deleted || s.deleted, i.meta.name, name, s.deleted ? [] : [for (x in b.listIndexes(s.meta.id)) x.name])) return;
			b.renameIndex(s.meta.id, i.meta.name, name);
			i.revert(b.listIndexes(s.meta.id));
		});
		attr(idxP, "objectStore", t -> wrapStore(self(t, IdbIndexObj).objectStore));
		attr(idxP, "keyPath", t -> {
			var o:JsObject = t, kp = self(t, IdbIndexObj).meta.keyPath;
			if (!o.hasOwn("\x00keyPath")) o.setOwn("\x00keyPath", keyPathToJs(kp), Attr.HIDDEN);
			o.getOwn("\x00keyPath");
		});
		attr(idxP, "multiEntry", t -> self(t, IdbIndexObj).meta.multiEntry);
		attr(idxP, "unique", t -> self(t, IdbIndexObj).meta.unique);

		function rows(t:Dynamic, range:() -> {range:Null<IdbRange>, count:Null<Int>, direction:IdbDirection}, values:Bool, f:Array<IdbIndexEntry>->Dynamic):JsDom {
			var i = self(t, IdbIndexObj), s = i.objectStore;
			i.check();
			var q = range();
			return request(t, s.transaction, () -> f(s.transaction.db.backend.queryIndex(i.meta.id, s.meta.id, q.range, q.direction, q.count, values)));
		}
		op(idxP, "get", 1, (t, a) -> rows(t, () -> {range: query(a[0]), count: 1, direction: Next}, true, r -> r.length == 0 ? undef() : IdbCodec.decode(r[0].value)));
		op(idxP, "getKey", 1, (t, a) -> rows(t, () -> {range: query(a[0]), count: 1, direction: Next}, false, r -> r.length == 0 ? undef() : keyToJs(IdbKey.decode(r[0].primaryKey))));
		for (name in ["getAll", "getAllKeys", "getAllRecords"]) op(idxP, name, 0, (t, a) -> rows(t, () -> all(arg(a, 0),
			name == "getAllRecords" ? undef() : arg(a, 1)), name != "getAllKeys", r -> array([
				for (x in r) name == "getAll" ? IdbCodec.decode(x.value) : name == "getAllKeys" ? keyToJs(IdbKey.decode(x.primaryKey)) : record(x.indexKey, x.primaryKey, x.value)
			])));
		op(idxP, "count", 0, (t, a) -> {
			var i = self(t, IdbIndexObj), tx = i.objectStore.transaction;
			i.check();
			var range = toRange(arg(a, 0));
			request(t, tx, () -> (tx.db.backend.countIndexEntries(i.meta.id, range) : Float));
		});
		op(idxP, "openCursor", 0, (t, a) -> open(t, a, self(t, IdbIndexObj).objectStore, self(t, IdbIndexObj), true));
		op(idxP, "openKeyCursor", 0, (t, a) -> open(t, a, self(t, IdbIndexObj).objectStore, self(t, IdbIndexObj), false));

		// ---- IDBCursor & IDBCursorWithValue ----
		var curP = iface("IDBCursor", null);
		attr(curP, "source", t -> self(t, IdbCursorObj).sourceObj);
		attr(curP, "direction", t -> directionName(self(t, IdbCursorObj).direction));
		// (the same object until the cursor moves)
		function kept(p:JsObject, name:String, f:IdbCursorObj->Null<Bytes>, decode:Bytes->Dynamic)
			attr(p, name, t -> {
				var c = self(t, IdbCursorObj), b = f(c);
				if (b == null) return undef();
				if (!c.seen.exists(name)) c.seen.set(name, decode(b));
				c.seen.get(name);
			});
		kept(curP, "key", c -> c.currentKeyBytes, b -> keyToJs(IdbKey.decode(b)));
		kept(curP, "primaryKey", c -> c.currentPrimaryKeyBytes, b -> keyToJs(IdbKey.decode(b)));
		attr(curP, "request", t -> wrapRequest(self(t, IdbCursorObj).request));

		op(curP, "advance", 1, (t, a) -> {
			var c = self(t, IdbCursorObj), count = enforced(a[0]);
			if (count == 0) error("TypeError", "The count provided must be greater than 0.");
			c.check();
			c.checkValue();
			c.iterate(() -> stepCursor(c, null, null, count > 2147483647.0 ? 2147483647 : Std.int(count)));
			undef();
		});
		op(curP, "continue", 0, (t, a) -> {
			var c = self(t, IdbCursorObj), target:Null<Bytes> = null;
			c.check();
			c.checkValue();
			if (!absent(arg(a, 0))) {
				target = IdbKey.encode(requireKey(a[0]));
				var cmp = IdbKey.compareBytes(target, c.currentKeyBytes);
				if (c.direction == Prev || c.direction == PrevUnique ? cmp >= 0 : cmp <= 0)
					throw new DOMException("The parameter is not past this cursor's position.", "DataError");
			}
			c.iterate(() -> stepCursor(c, target, null, 1));
			undef();
		});
		op(curP, "continuePrimaryKey", 2, (t, a) -> {
			var c = self(t, IdbCursorObj);
			c.check();
			if (c.index == null || c.direction != Next && c.direction != Prev)
				throw new DOMException("continuePrimaryKey needs an index's cursor, its direction next or prev.", "InvalidAccessError");
			c.checkValue();
			var key = IdbKey.encode(requireKey(a[0])), primary = IdbKey.encode(requireKey(a[1])), sign = c.direction == Prev ? -1 : 1;
			var ck = IdbKey.compareBytes(key, c.currentKeyBytes) * sign;
			if (ck < 0 || ck == 0 && IdbKey.compareBytes(primary, c.currentPrimaryKeyBytes) * sign <= 0)
				throw new DOMException("The parameter is not past this cursor's position.", "DataError");
			c.iterate(() -> stepCursor(c, key, primary, 1));
			undef();
		});
		op(curP, "update", 1, (t, a) -> {
			var c = self(t, IdbCursorObj), tx = c.store.transaction;
			c.check(true);
			c.checkValue(true);
			var pk = c.currentPrimaryKeyBytes, bytes = cloned(tx, a[0]);
			if (c.store.meta.keyPath != null) {
				var k = extractKey(IdbCodec.decode(bytes), c.store.meta.keyPath);
				if (k == null || IdbKey.compareBytes(IdbKey.encode(k), pk) != 0) throw new DOMException("The value's key is not the cursor's.", "DataError");
			}
			request(t, tx, () -> storeWrite(c.store, bytes, IdbKey.decode(pk), false));
		});
		op(curP, "delete", 0, (t, _) -> {
			var c = self(t, IdbCursorObj), b = c.store.transaction.db.backend;
			c.check(true);
			c.checkValue(true);
			var pk = c.currentPrimaryKeyBytes;
			request(t, c.store.transaction, () -> {
				b.deleteIndexEntriesForPrimaryKey(c.store.meta.id, pk);
				b.deleteRecord(c.store.meta.id, pk);
				undef();
			});
		});

		var curValP = iface("IDBCursorWithValue", "IDBCursor");
		kept(curValP, "value", c -> c.currentValueBytes, IdbCodec.decode);

		// ---- IDBFactory & indexedDB global ----
		var facP = iface("IDBFactory", null);
		op(facP, "open", 1, (_, a) -> openDatabase(str(a[0]), arg(a, 1)));
		op(facP, "deleteDatabase", 1, (_, a) -> deleteDatabase(str(a[0])));
		promiseOp(facP, "databases", 0, (_, _) -> listDatabases());
		op(facP, "cmp", 2, (_, a) -> {
			var ka = requireKey(a[0]);
			var kb = requireKey(a[1]);
			(IdbKey.compare(ka, kb) : Float);
		});

		Builtins.globals.set("indexedDB", new JsDom(facP, {}));
	}
}

@:structInit private class PathValue {
	public var found:Bool;
	public var value:Dynamic;
}
