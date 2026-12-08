package engine;

import haxe.Int64;
import haxe.crypto.Base64;
import haxe.io.Bytes;
import helder.web.storage.IdbBackend;
import sys.thread.Deque;
import sys.thread.Lock;
import sys.thread.Thread;

using StringTools;

// A content process's databases, opened for it on a thread of their own: a
// slow query or a lock another tab holds is not the browser's to wait for.
// Each request is an operation's name and its arguments as texts (RemoteIdb).
class IdbServer {
	// (open at a time)
	static inline var LIMIT = 64;

	final work = new Deque<Null<Void->Void>>();
	final open = new Map<String, IdbBackend>();
	// (what went wrong in an operation not waited for: its transaction's commit fails)
	final failed = new Map<String, String>();
	final reply:(id:Int, value:Dynamic, error:Null<String>) -> Void;

	// reply: called on the thread
	public function new(reply:(id:Int, value:Dynamic, error:Null<String>) -> Void) {
		this.reply = reply;
		Thread.create(() -> {
			var job;
			while ((job = work.pop(true)) != null)
				job();
		});
	}

	// id 0: not waited for
	public function request(id:Int, dir:String, db:String, op:String, args:Array<Null<String>>):Void
		work.add(() -> {
			var key = '$dir $db';
			try {
				var early = op == "commitTransaction" ? failed.get(key) : null;
				if (early != null) throw early;
				if (op == "beginTransaction") failed.remove(key);
				var value = run(key, dir, db, op, args);
				if (id > 0) reply(id, value, null);
			} catch (e:Dynamic) {
				var text = Std.string(e);
				if (id > 0) reply(id, null, text) else if (!failed.exists(key)) failed.set(key, text);
			}
		});

	// The files let go of, before they are moved or removed
	public function release():Void {
		var done = new Lock();
		work.add(() -> {
			closeAll();
			done.release();
		});
		done.wait(5);
	}

	public function close():Void {
		work.add(closeAll);
		work.add(null);
	}

	function closeAll() {
		for (b in open)
			shut(b);
		open.clear();
		failed.clear();
	}

	static function shut(b:IdbBackend) {
		try b.rollbackTransaction() catch (_:Dynamic) {}
		try b.checkpoint() catch (_:Dynamic) {}
		try b.close() catch (_:Dynamic) {}
	}

	function run(key:String, dir:String, db:String, op:String, args:Array<Null<String>>):Dynamic {
		switch op {
			case "version":
				return Int64.toStr(open.exists(key) ? open.get(key).getVersion() : IdbBackendTools.readDiskVersion(dir, db));
			case "list":
				return [for (d in IdbBackendTools.listDiskDatabases(dir)) [d.name, Int64.toStr(d.version)]];
			case "delete", "close":
				var b = open.get(key);
				if (b != null) {
					open.remove(key);
					shut(b);
				}
				if (op == "delete") IdbBackendTools.deleteFiles(dir, db);
				return null;
			case _:
		}
		var b = open.get(key);
		if (b == null) {
			if (Lambda.count(open) >= LIMIT) throw "too many databases open";
			open.set(key, b = IdbBackendTools.open(dir, db));
		}
		function text(i:Int):String
			return args[i] ?? throw "an argument missing";
		function int(i:Int):Int
			return Std.parseInt(text(i)) ?? throw "not a number";
		function big(i:Int):Int64
			return Int64.parseString(text(i));
		function bytes(i:Int):Null<Bytes>
			return args[i] == null ? null : Base64.decode(args[i]);
		function some(i:Int):Bytes
			return bytes(i) ?? throw "an argument missing";
		function limit(i:Int):Null<Int>
			return args[i] == null ? null : int(i);
		// (three arguments: its bounds, then which of them are open)
		function range(i:Int):Null<IdbRange>
			return args[i + 2] == null ? null : {lower: bytes(i), upper: bytes(i + 1), lowerOpen: text(i + 2).charAt(0) == "1", upperOpen: text(i + 2).charAt(1) == "1"};
		function way(i:Int):IdbDirection
			return switch int(i) {
				case 1: NextUnique;
				case 2: Prev;
				case 3: PrevUnique;
				case _: Next;
			}
		function path(i:Int):Null<IdbKeyPath>
			return keyPath(args[i]);
		return switch op {
			case "open": null;
			case "getVersion": Int64.toStr(b.getVersion());
			case "setVersion": b.setVersion(big(0)); null;
			case "beginTransaction": b.beginTransaction(text(0) == "1"); null;
			case "commitTransaction": b.commitTransaction(); null;
			case "rollbackTransaction": b.rollbackTransaction(); null;
			case "listStores": [for (s in b.listStores()) store(s)];
			case "createStore": store(b.createStore(text(0), path(1), text(2) == "1"));
			case "deleteStore": b.deleteStore(text(0)); null;
			case "renameStore": b.renameStore(text(0), text(1)); null;
			case "updateStoreNextKey": b.updateStoreNextKey(int(0), big(1)); null;
			case "listIndexes": [for (x in b.listIndexes(int(0))) index(x)];
			case "createIndex": index(b.createIndex(int(0), text(1), path(2) ?? throw "no key path", text(3) == "1", text(4) == "1"));
			case "deleteIndex": b.deleteIndex(int(0), text(1)); null;
			case "renameIndex": b.renameIndex(int(0), text(1), text(2)); null;
			case "getRecord": base64(b.getRecord(int(0), some(1)));
			case "hasRecord": b.hasRecord(int(0), some(1));
			case "putRecord": b.putRecord(int(0), some(1), some(2), text(3) == "1");
			case "deleteRecord": b.deleteRecord(int(0), some(1)); null;
			case "deleteRange": b.deleteRange(int(0), range(1) ?? throw "no range"); null;
			case "clearStore": b.clearStore(int(0)); null;
			case "countRecords": b.countRecords(int(0), range(1));
			case "queryRecords": [for (r in b.queryRecords(int(0), range(1), way(4), limit(5), bytes(6))) [base64(r.key), base64(r.value)]];
			case "queryRecordKeys": [for (k in b.queryRecordKeys(int(0), range(1), way(4), limit(5), bytes(6))) base64(k)];
			case "putIndexEntry": b.putIndexEntry(int(0), some(1), some(2), text(3) == "1");
			case "deleteIndexEntriesForPrimaryKey": b.deleteIndexEntriesForPrimaryKey(int(0), some(1)); null;
			case "clearIndexEntries": b.clearIndexEntries(int(0)); null;
			case "countIndexEntries": b.countIndexEntries(int(0), range(1));
			case "queryIndex":
				[for (e in b.queryIndex(int(0), int(1), range(2), way(5), limit(6), text(7) == "1", bytes(8), bytes(9))) [base64(e.indexKey), base64(e.primaryKey), base64(e.value)]];
			case _: throw "no such operation";
		}
	}

	// (IdbBackendTools.decodeKeyPath trusts what it is given)
	static function keyPath(s:Null<String>):Null<IdbKeyPath> {
		if (s == null || !s.startsWith("A:")) return s == null ? null : KPSingle(s.startsWith("S:") ? s.substr(2) : s);
		var all:Dynamic = haxe.Json.parse(s.substr(2));
		if (!Std.isOfType(all, Array)) throw "a bad key path";
		return KPArray([for (p in (all : Array<Dynamic>)) Std.isOfType(p, String) ? (p : String) : throw "a bad key path"]);
	}

	static function base64(b:Null<Bytes>):Null<String>
		return b == null ? null : Base64.encode(b);

	static function store(s:IdbStoreMeta):Array<Dynamic>
		return [s.id, s.name, IdbBackendTools.encodeKeyPath(s.keyPath), s.autoIncrement, Int64.toStr(s.nextKey)];

	static function index(x:IdbIndexMeta):Array<Dynamic>
		return [x.id, x.storeId, x.name, IdbBackendTools.encodeKeyPath(x.keyPath), x.unique, x.multiEntry];
}
