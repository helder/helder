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

	public function new(name:String, version:Int64, backend:IdbBackend) {
		super();
		this.name = name;
		this.version = version;
		this.backend = backend;
	}

	public function close():Void {
		if (closed) return;
		closed = true;
		IndexedDb.onConnectionClosed(this);
	}
}

private typedef IdbOp = {
	var request:IdbRequest;
	var run:() -> Dynamic;
}

@:access(helder.engine.dom.Event)
@:access(helder.engine.dom.EventTarget)
class IdbTransaction extends EventTarget {
	public final db:IdbDatabase;
	public final mode:String; // "readonly" | "readwrite" | "versionchange"
	public final scopeNames:Array<String>;
	public var error:Dynamic = null;
	public var active = true;
	public var finished = false;
	public var aborted = false;
	public var explicitCommit = false;
	public var onFinished:Null<Bool->Void> = null;

	final queue:Array<IdbOp> = [];
	final storeCache:Map<String, IdbObjectStore> = [];
	var pumpScheduled = false;
	var pumping = false;
	var txStarted = false;

	public function new(db:IdbDatabase, mode:String, scopeNames:Array<String>) {
		super();
		this.db = db;
		this.mode = mode;
		this.scopeNames = scopeNames;
	}

	override function parentTarget(event:Event):Null<EventTarget>
		return db;

	public function ensureStarted():Void {
		if (txStarted) return;
		txStarted = true;
		db.backend.beginTransaction(mode != "readonly");
	}

	public function checkActive():Void {
		if (finished || aborted || !active) {
			throw new DOMException("The transaction is not active.", "TransactionInactiveError");
		}
	}

	public function checkWrite():Void {
		if (mode == "readonly") {
			throw new DOMException("The transaction is read-only.", "ReadOnlyError");
		}
	}

	public function enqueue(req:IdbRequest, run:() -> Dynamic):Void {
		checkActive();
		queue.push({request: req, run: run});
		schedulePump();
	}

	public function schedulePump():Void {
		if (pumpScheduled || finished) return;
		pumpScheduled = true;
		Promises.enqueue(() -> {
			pumpScheduled = false;
			pump();
		});
	}

	public function getStoreObj(name:String):IdbObjectStore {
		if (finished) throw new DOMException("The transaction has finished.", "InvalidStateError");
		if (mode != "versionchange" && !scopeNames.contains(name)) {
			throw new DOMException('Object store "$name" is not in transaction scope.', "NotFoundError");
		}
		var meta = db.backend.getStore(name);
		if (meta == null) throw new DOMException('Object store "$name" not found.', "NotFoundError");
		var cached = storeCache.get(name);
		if (cached != null) {
			cached.meta = meta;
			return cached;
		}
		var s = new IdbObjectStore(this, meta);
		storeCache.set(name, s);
		return s;
	}

	public function invalidateStore(name:String):Void {
		storeCache.remove(name);
	}

	public function pump():Void {
		if (pumping || finished) return;
		pumping = true;
		ensureStarted();
		while (queue.length > 0 && !finished && !aborted) {
			var op = queue.shift();
			var req = op.request;
			var ok = true;
			var val:Dynamic = undef();
			var err:Dynamic = null;
			try {
				val = op.run();
			} catch (e:Dynamic) {
				ok = false;
				err = Bind.toError(e);
			}
			if (aborted || finished) break;
			req.readyState = "done";
			req.done = true;
			if (ok) {
				req.result = val;
				req.error = null;
				active = true;
				var ev = new Event("success", {bubbles: false, cancelable: false});
				ev.isTrusted = true;
				req.dispatch(ev);
				if (!aborted && !finished) active = false;
			} else {
				req.result = undef();
				req.error = err;
				active = true;
				var ev = new Event("error", {bubbles: true, cancelable: true});
				ev.isTrusted = true;
				req.dispatch(ev);
				if (!aborted && !finished) {
					active = false;
					if (!ev.canceled) {
						abortInternal(err);
						break;
					}
				}
			}
		}
		pumping = false;
		if (!finished && !aborted && queue.length == 0) {
			// Auto-commit once no more requests remain
			commitInternal();
		} else if (!finished && !aborted && queue.length > 0) {
			schedulePump();
		}
	}

	public function commit():Void {
		if (finished || aborted) throw new DOMException("The transaction has finished.", "InvalidStateError");
		if (!active) throw new DOMException("The transaction is not active.", "TransactionInactiveError");
		explicitCommit = true;
		active = false;
		schedulePump();
	}

	public function abort(?reason:Dynamic):Void {
		if (finished || aborted) throw new DOMException("The transaction has finished.", "InvalidStateError");
		abortInternal(reason);
	}

	public function abortInternal(?reason:Dynamic):Void {
		if (finished || aborted) return;
		aborted = true;
		active = false;
		finished = true;
		error = reason ?? Bind.toError(new DOMException("The transaction was aborted.", "AbortError"));
		if (txStarted) {
			db.backend.rollbackTransaction();
			txStarted = false;
		}
		// Fail any queued requests
		var remaining = queue.copy();
		queue.resize(0);
		var abortErr = Bind.toError(new DOMException("The transaction was aborted.", "AbortError"));
		for (op in remaining) {
			op.request.readyState = "done";
			op.request.done = true;
			op.request.error = abortErr;
			op.request.result = undef();
			var ev = new Event("error", {bubbles: true, cancelable: true});
			ev.isTrusted = true;
			op.request.dispatch(ev);
		}
		var cb = onFinished;
		onFinished = null;
		Promises.enqueue(() -> {
			var ev = new Event("abort", {bubbles: true, cancelable: false});
			ev.isTrusted = true;
			dispatch(ev);
			if (cb != null) cb(false);
		});
	}

	function commitInternal():Void {
		if (finished || aborted) return;
		active = false;
		finished = true;
		if (txStarted) {
			try {
				db.backend.commitTransaction();
				txStarted = false;
			} catch (e:Dynamic) {
				txStarted = false;
				aborted = true;
				error = Bind.toError(e);
				var cb = onFinished;
				onFinished = null;
				Promises.enqueue(() -> {
					var ev = new Event("abort", {bubbles: true, cancelable: false});
					ev.isTrusted = true;
					dispatch(ev);
					if (cb != null) cb(false);
				});
				return;
			}
		}
		var cb = onFinished;
		onFinished = null;
		Promises.enqueue(() -> {
			var ev = new Event("complete", {bubbles: false, cancelable: false});
			ev.isTrusted = true;
			dispatch(ev);
			if (cb != null) cb(true);
		});
	}
}

class IdbObjectStore {
	public final transaction:IdbTransaction;
	public var meta:IdbStoreMeta;

	public function new(transaction:IdbTransaction, meta:IdbStoreMeta) {
		this.transaction = transaction;
		this.meta = meta;
	}
}

class IdbIndexObj {
	public final objectStore:IdbObjectStore;
	public var meta:IdbIndexMeta;

	public function new(objectStore:IdbObjectStore, meta:IdbIndexMeta) {
		this.objectStore = objectStore;
		this.meta = meta;
	}
}

class IdbCursorObj {
	public final sourceObj:Dynamic; // JS wrapper of IDBObjectStore or IDBIndex
	public final store:IdbObjectStore;
	public final index:Null<IdbIndexObj>;
	public final direction:IdbDirection;
	public final directionStr:String;
	public final range:Null<IdbRange>;
	public final withValue:Bool;
	public final request:IdbRequest;

	public var currentKeyBytes:Null<Bytes> = null;
	public var currentPrimaryKeyBytes:Null<Bytes> = null;
	public var currentValueBytes:Null<Bytes> = null;
	public var gotValue = false;

	public function new(sourceObj:Dynamic, store:IdbObjectStore, index:Null<IdbIndexObj>, direction:IdbDirection, directionStr:String, range:Null<IdbRange>,
			withValue:Bool, request:IdbRequest) {
		this.sourceObj = sourceObj;
		this.store = store;
		this.index = index;
		this.direction = direction;
		this.directionStr = directionStr;
		this.range = range;
		this.withValue = withValue;
		this.request = request;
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

	public static function closeAll():Void {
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
				if (!has(arr, i)) {
					seen.remove(arr);
					return null;
				}
				var item = jsToKey(get(arr, i), seen);
				if (item == null) {
					seen.remove(arr);
					return null;
				}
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
		for (p in parts) {
			if (p.length == 0) return false;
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

	static function evaluateRawPath(value:Dynamic, path:String):{found:Bool, value:Dynamic} {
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
			if (!has(cur, seg)) return {found: false, value: undef()};
			cur = get(cur, seg);
		}
		return {found: true, value: cur};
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

	static function injectKey(value:Dynamic, kp:IdbKeyPath, key:Dynamic):Bool {
		switch kp {
			case KPSingle(p):
				if (p == "") return false;
				var parts = p.split(".");
				var cur:Dynamic = value;
				for (i in 0...parts.length - 1) {
					if (!isObject(cur)) return false;
					var seg = parts[i];
					if (!has(cur, seg) || !isObject(get(cur, seg))) {
						var next = new JsObject(Builtins.ObjectProto);
						put(cur, seg, next);
						cur = next;
					} else {
						cur = get(cur, seg);
					}
				}
				if (!isObject(cur)) return false;
				put(cur, parts[parts.length - 1], key);
				return true;
			case KPArray(_):
				return false;
		}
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

	static function parseDirection(v:Dynamic):{dir:IdbDirection, str:String} {
		if (v == null || same(v, undef())) return {dir: Next, str: "next"};
		var s = str(v);
		return switch s {
			case "next": {dir: Next, str: "next"};
			case "nextunique": {dir: NextUnique, str: "nextunique"};
			case "prev": {dir: Prev, str: "prev"};
			case "prevunique": {dir: PrevUnique, str: "prevunique"};
			case _: throw new DOMException('Invalid cursor direction: "$s".', "TypeError");
		};
	}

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
		return new JsDom(proto("IDBObjectStore"), s);

	static function wrapIndex(i:IdbIndexObj):JsDom
		return new JsDom(proto("IDBIndex"), i);

	static function wrapCursor(c:IdbCursorObj):JsDom
		return new JsDom(proto(c.withValue ? "IDBCursorWithValue" : "IDBCursor"), c);

	static function wrapRange(r:IdbKeyRangeObj):JsDom
		return new JsDom(proto("IDBKeyRange"), r);

	// ---- Core Store / Index Operations ----

	static function storeWrite(store:IdbObjectStore, rawValue:Dynamic, rawKey:Dynamic, noOverwrite:Bool):Dynamic {
		var tx = store.transaction;
		var backend = tx.db.backend;
		var meta = backend.getStore(store.meta.name);
		if (meta == null) throw new DOMException("Object store was deleted.", "NotFoundError");
		store.meta = meta;

		var hasExplicitKey = !same(rawKey, undef());
		if (meta.keyPath != null && hasExplicitKey) {
			throw new DOMException("The object store uses in-line keys and the key parameter was provided.", "DataError");
		}
		if (meta.keyPath == null && !hasExplicitKey && !meta.autoIncrement) {
			throw new DOMException("The object store uses out-of-line keys and has no key generator and the key parameter was not provided.", "DataError");
		}

		// Structured-clone the value immediately (validates cloneability + snapshots mutations)
		var clonedBytes = IdbCodec.encode(rawValue);
		var clonedVal = IdbCodec.decode(clonedBytes);

		var keyVal:Null<IdbKeyVal> = null;
		if (meta.keyPath != null) {
			keyVal = extractKey(clonedVal, meta.keyPath);
			if (keyVal == null) {
				if (meta.autoIncrement) {
					var gen = meta.nextKey;
					var next = gen + Int64.ofInt(1);
					meta.nextKey = next;
					backend.updateStoreNextKey(meta.id, next);
					var numKey:Float = Int64.toInt(gen);
					if (!injectKey(clonedVal, meta.keyPath, numKey)) {
						throw new DOMException("Could not inject generated key into value.", "DataError");
					}
					keyVal = KNumber(numKey);
					clonedBytes = IdbCodec.encode(clonedVal);
				} else {
					throw new DOMException("Evaluating the object store's key path did not yield a value.", "DataError");
				}
			} else if (meta.autoIncrement) {
				switch keyVal {
					case KNumber(n) if (n >= 1.0 && Math.isFinite(n)):
						var fl = Int64.fromFloat(Math.ffloor(n));
						if (fl >= meta.nextKey) {
							meta.nextKey = fl + Int64.ofInt(1);
							backend.updateStoreNextKey(meta.id, meta.nextKey);
						}
					case _:
				}
			}
		} else if (hasExplicitKey) {
			keyVal = requireKey(rawKey);
			if (meta.autoIncrement) {
				switch keyVal {
					case KNumber(n) if (n >= 1.0 && Math.isFinite(n)):
						var fl = Int64.fromFloat(Math.ffloor(n));
						if (fl >= meta.nextKey) {
							meta.nextKey = fl + Int64.ofInt(1);
							backend.updateStoreNextKey(meta.id, meta.nextKey);
						}
					case _:
				}
			}
		} else {
			// Out-of-line + autoIncrement
			var gen = meta.nextKey;
			var next = gen + Int64.ofInt(1);
			meta.nextKey = next;
			backend.updateStoreNextKey(meta.id, next);
			keyVal = KNumber(Int64.toInt(gen));
		}

		var keyBytes = IdbKey.encode(keyVal);
		var existed = backend.hasRecord(meta.id, keyBytes);
		if (noOverwrite && existed) {
			throw new DOMException("Key already exists in the object store.", "ConstraintError");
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
					throw new DOMException('Unable to add key to index "${idx.name}": at least one key does not satisfy the uniqueness requirements.',
						"ConstraintError");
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
			cursor.currentKeyBytes = hit.key;
			cursor.currentPrimaryKeyBytes = hit.key;
			cursor.currentValueBytes = cursor.withValue ? hit.value : null;
			cursor.gotValue = true;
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
			cursor.currentKeyBytes = hit.indexKey;
			cursor.currentPrimaryKeyBytes = hit.primaryKey;
			cursor.currentValueBytes = cursor.withValue ? hit.value : null;
			cursor.gotValue = true;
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
		var reqObj = wrapRequest(req);

		Promises.enqueue(() -> {
			try {
				var backend = getOrOpenBackend(name);
				var oldVersion = backend.getVersion();
				var targetVersion = hasVersion ? requestedVersion : (oldVersion == Int64.ofInt(0) ? Int64.ofInt(1) : oldVersion);

				if (targetVersion < oldVersion) {
					req.readyState = "done";
					req.done = true;
					req.error = Bind.toError(new DOMException('The requested version ($targetVersion) is less than the existing version ($oldVersion).',
						"VersionError"));
					var ev = new Event("error", {bubbles: true, cancelable: true});
					ev.isTrusted = true;
					req.dispatch(ev);
					return;
				}

				var db = new IdbDatabase(name, targetVersion, backend);
				var dbObj = wrapDb(db);
				var conns = openConnections.get(name);
				if (conns == null) {
					conns = [];
					openConnections.set(name, conns);
				}
				conns.push(db);

				if (targetVersion > oldVersion) {
					var tx = new IdbTransaction(db, "versionchange", [for (s in backend.listStores()) s.name]);
					wrapTx(tx);
					db.versionChangeTx = tx;
					tx.ensureStarted();
					backend.setVersion(targetVersion);

					req.result = dbObj;
					req.transaction = tx;
					req.readyState = "done";
					req.done = true;

					tx.onFinished = committed -> {
						db.versionChangeTx = null;
						req.transaction = null;
						if (committed) {
							req.result = dbObj;
							req.error = null;
							var ev = new Event("success", {bubbles: false, cancelable: false});
							ev.isTrusted = true;
							req.dispatch(ev);
						} else {
							db.close();
							req.result = undef();
							req.error = tx.error ?? Bind.toError(new DOMException("The versionchange transaction was aborted.", "AbortError"));
							var ev = new Event("error", {bubbles: true, cancelable: true});
							ev.isTrusted = true;
							req.dispatch(ev);
						}
					};

					var upgEv = new IdbVersionChangeEvent("upgradeneeded", {bubbles: false, cancelable: false}, oldVersion, targetVersion);
					upgEv.isTrusted = true;
					wrapVersionChangeEvent(upgEv);
					tx.active = true;
					req.dispatch(upgEv);
					if (!tx.aborted && !tx.finished) {
						tx.active = false;
						tx.schedulePump();
					}
				} else {
					req.result = dbObj;
					req.readyState = "done";
					req.done = true;
					var ev = new Event("success", {bubbles: false, cancelable: false});
					ev.isTrusted = true;
					req.dispatch(ev);
				}
			} catch (e:Dynamic) {
				req.readyState = "done";
				req.done = true;
				req.error = Bind.toError(e);
				var ev = new Event("error", {bubbles: true, cancelable: true});
				ev.isTrusted = true;
				req.dispatch(ev);
			}
		});

		return reqObj;
	}

	static function deleteDatabase(name:String):JsDom {
		var req = new IdbOpenDbRequest();
		var reqObj = wrapRequest(req);

		Promises.enqueue(() -> {
			try {
				var oldVersion = Int64.ofInt(0);
				var conns = openConnections.get(name);
				if (conns != null) {
					for (c in conns.copy()) {
						if (c.version > oldVersion) oldVersion = c.version;
						var vc = new IdbVersionChangeEvent("versionchange", {bubbles: false, cancelable: false}, c.version, null);
						vc.isTrusted = true;
						wrapVersionChangeEvent(vc);
						c.dispatch(vc);
						c.close();
					}
					openConnections.remove(name);
				}
				var b = openBackends.get(name);
				if (b != null) {
					var bv = b.getVersion();
					if (bv > oldVersion) oldVersion = bv;
					openBackends.remove(name);
					try b.close() catch (_:Dynamic) {}
				} else if (storageDir != null) {
					var dv = IdbBackendTools.readDiskVersion(storageDir, name);
					if (dv > oldVersion) oldVersion = dv;
				}
				IdbBackendTools.deleteFiles(storageDir, name);

				req.result = undef();
				req.readyState = "done";
				req.done = true;
				var ev = new IdbVersionChangeEvent("success", {bubbles: false, cancelable: false}, oldVersion, null);
				ev.isTrusted = true;
				wrapVersionChangeEvent(ev);
				req.dispatch(ev);
			} catch (e:Dynamic) {
				req.readyState = "done";
				req.done = true;
				req.error = Bind.toError(e);
				var ev = new Event("error", {bubbles: true, cancelable: true});
				ev.isTrusted = true;
				req.dispatch(ev);
			}
		});

		return reqObj;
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
			o.setOwn("version", (Int64.toInt(ver) : Float));
			out.push(o);
		}
		return array(out);
	}

	// ---- Interface Setup ----

	public static function setup():Void {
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
		attr(vce, "oldVersion", t -> (Int64.toInt(self(t, IdbVersionChangeEvent).oldVersion) : Float));
		attr(vce, "newVersion", t -> {
			var nv = self(t, IdbVersionChangeEvent).newVersion;
			nv == null ? null : (Int64.toInt(nv) : Float);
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
		attr(dbP, "version", t -> (Int64.toInt(self(t, IdbDatabase).version) : Float));
		attr(dbP, "objectStoreNames", t -> {
			var db = self(t, IdbDatabase);
			makeStringList([for (s in db.backend.listStores()) s.name]);
		});
		op(dbP, "createObjectStore", 1, (t, a) -> {
			var db = self(t, IdbDatabase);
			var tx = db.versionChangeTx;
			if (tx == null) throw new DOMException("createObjectStore can only be called during a versionchange transaction.", "InvalidStateError");
			tx.checkActive();
			var name = str(a[0]);
			if (db.backend.getStore(name) != null) throw new DOMException('An object store with the name "$name" already exists.', "ConstraintError");
			var opt = dict(arg(a, 1));
			var kpVal = member(opt, "keyPath");
			var kp = absent(kpVal) || kpVal == null ? null : parseKeyPath(kpVal, true);
			var autoInc = memberBool(opt, "autoIncrement");
			if (autoInc && kp != null) {
				switch kp {
					case KPSingle("") | KPArray(_):
						throw new DOMException("autoIncrement cannot be used with empty or array keyPath.", "InvalidAccessError");
					case _:
				}
			}
			var meta = db.backend.createStore(name, kp, autoInc);
			if (!tx.scopeNames.contains(name)) tx.scopeNames.push(name);
			wrapStore(new IdbObjectStore(tx, meta));
		});
		op(dbP, "deleteObjectStore", 1, (t, a) -> {
			var db = self(t, IdbDatabase);
			var tx = db.versionChangeTx;
			if (tx == null) throw new DOMException("deleteObjectStore can only be called during a versionchange transaction.", "InvalidStateError");
			tx.checkActive();
			var name = str(a[0]);
			if (db.backend.getStore(name) == null) throw new DOMException('Object store "$name" not found.', "NotFoundError");
			db.backend.deleteStore(name);
			tx.invalidateStore(name);
			tx.scopeNames.remove(name);
			undef();
		});
		op(dbP, "transaction", 1, (t, a) -> {
			var db = self(t, IdbDatabase);
			if (db.closed) throw new DOMException("The database connection is closing.", "InvalidStateError");
			if (db.versionChangeTx != null) throw new DOMException("A version change transaction is running.", "InvalidStateError");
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
			if (names.length == 0) throw new DOMException("At least one object store name must be provided.", "InvalidAccessError");
			for (n in names) {
				if (db.backend.getStore(n) == null) throw new DOMException('Object store "$n" not found.', "NotFoundError");
			}
			var mode = absent(arg(a, 1)) ? "readonly" : str(arg(a, 1));
			if (mode != "readonly" && mode != "readwrite") throw new DOMException('Invalid transaction mode: "$mode".', "TypeError");
			var tx = new IdbTransaction(db, mode, names);
			tx.ensureStarted();
			tx.schedulePump();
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
		attr(osP, "name", t -> self(t, IdbObjectStore).meta.name);
		attr(osP, "keyPath", t -> keyPathToJs(self(t, IdbObjectStore).meta.keyPath));
		attr(osP, "autoIncrement", t -> self(t, IdbObjectStore).meta.autoIncrement);
		attr(osP, "transaction", t -> wrapTx(self(t, IdbObjectStore).transaction));
		attr(osP, "indexNames", t -> {
			var s = self(t, IdbObjectStore);
			makeStringList([for (idx in s.transaction.db.backend.listIndexes(s.meta.id)) idx.name]);
		});

		function makeStoreReq(t:Dynamic, write:Bool, fn:(IdbObjectStore) -> Dynamic):JsDom {
			var s = self(t, IdbObjectStore);
			var tx = s.transaction;
			tx.checkActive();
			if (write) tx.checkWrite();
			var req = new IdbRequest();
			req.source = t;
			req.transaction = tx;
			var reqObj = wrapRequest(req);
			tx.enqueue(req, () -> fn(s));
			return reqObj;
		}

		op(osP, "put", 1, (t, a) -> {
			var val = a[0];
			var key = arg(a, 1);
			makeStoreReq(t, true, s -> storeWrite(s, val, key, false));
		});
		op(osP, "add", 1, (t, a) -> {
			var val = a[0];
			var key = arg(a, 1);
			makeStoreReq(t, true, s -> storeWrite(s, val, key, true));
		});
		op(osP, "get", 1, (t, a) -> {
			var range = toRange(a[0]);
			if (range == null) throw new DOMException("The parameter is not a valid key or key range.", "DataError");
			makeStoreReq(t, false, s -> {
				var rows = s.transaction.db.backend.queryRecords(s.meta.id, range, Next, 1, null);
				rows.length == 0 ? undef() : IdbCodec.decode(rows[0].value);
			});
		});
		op(osP, "getKey", 1, (t, a) -> {
			var range = toRange(a[0]);
			if (range == null) throw new DOMException("The parameter is not a valid key or key range.", "DataError");
			makeStoreReq(t, false, s -> {
				var ks = s.transaction.db.backend.queryRecordKeys(s.meta.id, range, Next, 1, null);
				ks.length == 0 ? undef() : keyToJs(IdbKey.decode(ks[0]));
			});
		});
		op(osP, "getAll", 0, (t, a) -> {
			var range = toRange(arg(a, 0));
			var count:Null<Int> = absent(arg(a, 1)) || arg(a, 1) == null ? null : ulong(arg(a, 1));
			if (count == 0) count = null;
			makeStoreReq(t, false, s -> {
				var rows = s.transaction.db.backend.queryRecords(s.meta.id, range, Next, count, null);
				array([for (r in rows) IdbCodec.decode(r.value)]);
			});
		});
		op(osP, "getAllKeys", 0, (t, a) -> {
			var range = toRange(arg(a, 0));
			var count:Null<Int> = absent(arg(a, 1)) || arg(a, 1) == null ? null : ulong(arg(a, 1));
			if (count == 0) count = null;
			makeStoreReq(t, false, s -> {
				var ks = s.transaction.db.backend.queryRecordKeys(s.meta.id, range, Next, count, null);
				array([for (k in ks) keyToJs(IdbKey.decode(k))]);
			});
		});
		op(osP, "delete", 1, (t, a) -> {
			var range = toRange(a[0]);
			if (range == null) throw new DOMException("The parameter is not a valid key or key range.", "DataError");
			makeStoreReq(t, true, s -> {
				s.transaction.db.backend.deleteRange(s.meta.id, range);
				undef();
			});
		});
		op(osP, "clear", 0, (t, _) -> makeStoreReq(t, true, s -> {
			s.transaction.db.backend.clearStore(s.meta.id);
			undef();
		}));
		op(osP, "count", 0, (t, a) -> {
			var range = toRange(arg(a, 0));
			makeStoreReq(t, false, s -> (s.transaction.db.backend.countRecords(s.meta.id, range) : Float));
		});
		op(osP, "createIndex", 2, (t, a) -> {
			var s = self(t, IdbObjectStore);
			var tx = s.transaction;
			if (tx.mode != "versionchange") throw new DOMException("createIndex can only be called during a versionchange transaction.", "InvalidStateError");
			tx.checkActive();
			var name = str(a[0]);
			var kp = parseKeyPath(a[1], false);
			var opt = dict(arg(a, 2));
			var unique = memberBool(opt, "unique");
			var multiEntry = memberBool(opt, "multiEntry");
			if (multiEntry) {
				switch kp {
					case KPArray(_): throw new DOMException("multiEntry cannot be true when keyPath is an array.", "InvalidAccessError");
					case _:
				}
			}
			for (existing in tx.db.backend.listIndexes(s.meta.id)) {
				if (existing.name == name) throw new DOMException('An index with the name "$name" already exists.', "ConstraintError");
			}
			var meta = tx.db.backend.createIndex(s.meta.id, name, kp, unique, multiEntry);
			populateIndex(tx.db.backend, s.meta.id, meta);
			wrapIndex(new IdbIndexObj(s, meta));
		});
		op(osP, "deleteIndex", 1, (t, a) -> {
			var s = self(t, IdbObjectStore);
			var tx = s.transaction;
			if (tx.mode != "versionchange") throw new DOMException("deleteIndex can only be called during a versionchange transaction.", "InvalidStateError");
			tx.checkActive();
			var name = str(a[0]);
			var found = false;
			for (existing in tx.db.backend.listIndexes(s.meta.id)) if (existing.name == name) found = true;
			if (!found) throw new DOMException('Index "$name" not found.', "NotFoundError");
			tx.db.backend.deleteIndex(s.meta.id, name);
			undef();
		});
		op(osP, "index", 1, (t, a) -> {
			var s = self(t, IdbObjectStore);
			if (s.transaction.finished) throw new DOMException("The transaction has finished.", "InvalidStateError");
			var name = str(a[0]);
			for (existing in s.transaction.db.backend.listIndexes(s.meta.id)) {
				if (existing.name == name) return wrapIndex(new IdbIndexObj(s, existing));
			}
			throw new DOMException('Index "$name" not found.', "NotFoundError");
		});
		op(osP, "openCursor", 0, (t, a) -> {
			var s = self(t, IdbObjectStore);
			var tx = s.transaction;
			tx.checkActive();
			var range = toRange(arg(a, 0));
			var dir = parseDirection(arg(a, 1));
			var req = new IdbRequest();
			req.source = t;
			req.transaction = tx;
			var reqObj = wrapRequest(req);
			var cursor = new IdbCursorObj(t, s, null, dir.dir, dir.str, range, true, req);
			tx.enqueue(req, () -> stepCursor(cursor));
			reqObj;
		});
		op(osP, "openKeyCursor", 0, (t, a) -> {
			var s = self(t, IdbObjectStore);
			var tx = s.transaction;
			tx.checkActive();
			var range = toRange(arg(a, 0));
			var dir = parseDirection(arg(a, 1));
			var req = new IdbRequest();
			req.source = t;
			req.transaction = tx;
			var reqObj = wrapRequest(req);
			var cursor = new IdbCursorObj(t, s, null, dir.dir, dir.str, range, false, req);
			tx.enqueue(req, () -> stepCursor(cursor));
			reqObj;
		});

		// ---- IDBIndex ----
		var idxP = iface("IDBIndex", null);
		attr(idxP, "name", t -> self(t, IdbIndexObj).meta.name);
		attr(idxP, "objectStore", t -> wrapStore(self(t, IdbIndexObj).objectStore));
		attr(idxP, "keyPath", t -> keyPathToJs(self(t, IdbIndexObj).meta.keyPath));
		attr(idxP, "multiEntry", t -> self(t, IdbIndexObj).meta.multiEntry);
		attr(idxP, "unique", t -> self(t, IdbIndexObj).meta.unique);

		function makeIndexReq(t:Dynamic, fn:(IdbIndexObj) -> Dynamic):JsDom {
			var idx = self(t, IdbIndexObj);
			var tx = idx.objectStore.transaction;
			tx.checkActive();
			var req = new IdbRequest();
			req.source = t;
			req.transaction = tx;
			var reqObj = wrapRequest(req);
			tx.enqueue(req, () -> fn(idx));
			return reqObj;
		}

		op(idxP, "get", 1, (t, a) -> {
			var range = toRange(a[0]);
			if (range == null) throw new DOMException("The parameter is not a valid key or key range.", "DataError");
			makeIndexReq(t, idx -> {
				var rows = idx.objectStore.transaction.db.backend.queryIndex(idx.meta.id, idx.objectStore.meta.id, range, Next, 1, true);
				rows.length == 0 || rows[0].value == null ? undef() : IdbCodec.decode(rows[0].value);
			});
		});
		op(idxP, "getKey", 1, (t, a) -> {
			var range = toRange(a[0]);
			if (range == null) throw new DOMException("The parameter is not a valid key or key range.", "DataError");
			makeIndexReq(t, idx -> {
				var rows = idx.objectStore.transaction.db.backend.queryIndex(idx.meta.id, idx.objectStore.meta.id, range, Next, 1, false);
				rows.length == 0 ? undef() : keyToJs(IdbKey.decode(rows[0].primaryKey));
			});
		});
		op(idxP, "getAll", 0, (t, a) -> {
			var range = toRange(arg(a, 0));
			var count:Null<Int> = absent(arg(a, 1)) || arg(a, 1) == null ? null : ulong(arg(a, 1));
			if (count == 0) count = null;
			makeIndexReq(t, idx -> {
				var rows = idx.objectStore.transaction.db.backend.queryIndex(idx.meta.id, idx.objectStore.meta.id, range, Next, count, true);
				array([for (r in rows) r.value == null ? undef() : IdbCodec.decode(r.value)]);
			});
		});
		op(idxP, "getAllKeys", 0, (t, a) -> {
			var range = toRange(arg(a, 0));
			var count:Null<Int> = absent(arg(a, 1)) || arg(a, 1) == null ? null : ulong(arg(a, 1));
			if (count == 0) count = null;
			makeIndexReq(t, idx -> {
				var rows = idx.objectStore.transaction.db.backend.queryIndex(idx.meta.id, idx.objectStore.meta.id, range, Next, count, false);
				array([for (r in rows) keyToJs(IdbKey.decode(r.primaryKey))]);
			});
		});
		op(idxP, "count", 0, (t, a) -> {
			var range = toRange(arg(a, 0));
			makeIndexReq(t, idx -> (idx.objectStore.transaction.db.backend.countIndexEntries(idx.meta.id, range) : Float));
		});
		op(idxP, "openCursor", 0, (t, a) -> {
			var idx = self(t, IdbIndexObj);
			var tx = idx.objectStore.transaction;
			tx.checkActive();
			var range = toRange(arg(a, 0));
			var dir = parseDirection(arg(a, 1));
			var req = new IdbRequest();
			req.source = t;
			req.transaction = tx;
			var reqObj = wrapRequest(req);
			var cursor = new IdbCursorObj(t, idx.objectStore, idx, dir.dir, dir.str, range, true, req);
			tx.enqueue(req, () -> stepCursor(cursor));
			reqObj;
		});
		op(idxP, "openKeyCursor", 0, (t, a) -> {
			var idx = self(t, IdbIndexObj);
			var tx = idx.objectStore.transaction;
			tx.checkActive();
			var range = toRange(arg(a, 0));
			var dir = parseDirection(arg(a, 1));
			var req = new IdbRequest();
			req.source = t;
			req.transaction = tx;
			var reqObj = wrapRequest(req);
			var cursor = new IdbCursorObj(t, idx.objectStore, idx, dir.dir, dir.str, range, false, req);
			tx.enqueue(req, () -> stepCursor(cursor));
			reqObj;
		});

		// ---- IDBCursor & IDBCursorWithValue ----
		var curP = iface("IDBCursor", null);
		attr(curP, "source", t -> self(t, IdbCursorObj).sourceObj);
		attr(curP, "direction", t -> self(t, IdbCursorObj).directionStr);
		attr(curP, "key", t -> {
			var c = self(t, IdbCursorObj);
			c.currentKeyBytes == null ? undef() : keyToJs(IdbKey.decode(c.currentKeyBytes));
		});
		attr(curP, "primaryKey", t -> {
			var c = self(t, IdbCursorObj);
			c.currentPrimaryKeyBytes == null ? undef() : keyToJs(IdbKey.decode(c.currentPrimaryKeyBytes));
		});
		attr(curP, "request", t -> wrapRequest(self(t, IdbCursorObj).request));

		op(curP, "advance", 1, (t, a) -> {
			var c = self(t, IdbCursorObj);
			var count = long(a[0]);
			if (count <= 0) throw new DOMException("The count provided must be greater than 0.", "TypeError");
			var tx = c.store.transaction;
			tx.checkActive();
			if (!c.gotValue) throw new DOMException("The cursor is currently iterating or has iterated past its end.", "InvalidStateError");
			c.gotValue = false;
			c.request.readyState = "pending";
			c.request.done = false;
			tx.enqueue(c.request, () -> stepCursor(c, null, null, count));
			undef();
		});
		op(curP, "continue", 0, (t, a) -> {
			var c = self(t, IdbCursorObj);
			var tx = c.store.transaction;
			tx.checkActive();
			if (!c.gotValue) throw new DOMException("The cursor is currently iterating or has iterated past its end.", "InvalidStateError");
			var targetBytes:Null<Bytes> = null;
			if (!absent(arg(a, 0))) {
				var k = requireKey(arg(a, 0));
				targetBytes = IdbKey.encode(k);
				var desc = c.direction == Prev || c.direction == PrevUnique;
				var cmp = IdbKey.compareBytes(targetBytes, c.currentKeyBytes);
				if (desc ? cmp >= 0 : cmp <= 0) {
					throw new DOMException("The parameter is less than or equal to this cursor's position.", "DataError");
				}
			}
			c.gotValue = false;
			c.request.readyState = "pending";
			c.request.done = false;
			tx.enqueue(c.request, () -> stepCursor(c, targetBytes, null, 1));
			undef();
		});
		op(curP, "continuePrimaryKey", 2, (t, a) -> {
			var c = self(t, IdbCursorObj);
			var tx = c.store.transaction;
			tx.checkActive();
			if (c.index == null) throw new DOMException("continuePrimaryKey can only be called on an index cursor.", "InvalidAccessError");
			if (c.direction != Next && c.direction != Prev) throw new DOMException("continuePrimaryKey requires direction 'next' or 'prev'.",
				"InvalidAccessError");
			if (!c.gotValue) throw new DOMException("The cursor is currently iterating or has iterated past its end.", "InvalidStateError");
			var targetKeyBytes = IdbKey.encode(requireKey(a[0]));
			var targetPkBytes = IdbKey.encode(requireKey(a[1]));
			var desc = c.direction == Prev;
			var ck = IdbKey.compareBytes(targetKeyBytes, c.currentKeyBytes);
			if (desc ? ck > 0 : ck < 0) throw new DOMException("Target key is behind cursor position.", "DataError");
			if (ck == 0) {
				var cp = IdbKey.compareBytes(targetPkBytes, c.currentPrimaryKeyBytes);
				if (desc ? cp >= 0 : cp <= 0) throw new DOMException("Target primaryKey is behind or at cursor position.", "DataError");
			}
			c.gotValue = false;
			c.request.readyState = "pending";
			c.request.done = false;
			tx.enqueue(c.request, () -> stepCursor(c, targetKeyBytes, targetPkBytes, 1));
			undef();
		});
		op(curP, "update", 1, (t, a) -> {
			var c = self(t, IdbCursorObj);
			var tx = c.store.transaction;
			tx.checkActive();
			tx.checkWrite();
			if (!c.gotValue || !c.withValue) throw new DOMException("Cannot update cursor in current state.", "InvalidStateError");
			var val = a[0];
			var pkBytes = c.currentPrimaryKeyBytes;
			var pkJs = keyToJs(IdbKey.decode(pkBytes));
			var req = new IdbRequest();
			req.source = t;
			req.transaction = tx;
			var reqObj = wrapRequest(req);
			tx.enqueue(req, () -> {
				if (c.store.meta.keyPath != null) {
					var extracted = extractKey(val, c.store.meta.keyPath);
					if (extracted == null || IdbKey.compareBytes(IdbKey.encode(extracted), pkBytes) != 0) {
						throw new DOMException("The effective object store of this cursor uses in-line keys and evaluating the key path of the value parameter results in a different value than the cursor's effective key.",
							"DataError");
					}
					return storeWrite(c.store, val, undef(), false);
				}
				return storeWrite(c.store, val, pkJs, false);
			});
			reqObj;
		});
		op(curP, "delete", 0, (t, _) -> {
			var c = self(t, IdbCursorObj);
			var tx = c.store.transaction;
			tx.checkActive();
			tx.checkWrite();
			if (!c.gotValue || !c.withValue) throw new DOMException("Cannot delete cursor in current state.", "InvalidStateError");
			var pkBytes = c.currentPrimaryKeyBytes;
			var req = new IdbRequest();
			req.source = t;
			req.transaction = tx;
			var reqObj = wrapRequest(req);
			tx.enqueue(req, () -> {
				tx.db.backend.deleteIndexEntriesForPrimaryKey(c.store.meta.id, pkBytes);
				tx.db.backend.deleteRecord(c.store.meta.id, pkBytes);
				undef();
			});
			reqObj;
		});

		var curValP = iface("IDBCursorWithValue", "IDBCursor");
		attr(curValP, "value", t -> {
			var c = self(t, IdbCursorObj);
			c.currentValueBytes == null ? undef() : IdbCodec.decode(c.currentValueBytes);
		});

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
