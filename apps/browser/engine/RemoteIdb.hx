package engine;

import haxe.Exception;
import haxe.Int64;
import haxe.crypto.Base64;
import haxe.io.Bytes;
import helder.web.storage.IdbBackend;

// The content process's end of IdbServer. ask: an operation's answer, waited
// for with the page's scripts stopped (IdbBackend is synchronous); tell: one
// that needs none, its failure the transaction's
class RemoteIdbHost implements IdbHost {
	final call:(wait:Bool, origin:String, db:String, op:String, args:Array<Null<String>>) -> Dynamic;

	public function new(call:(wait:Bool, origin:String, db:String, op:String, args:Array<Null<String>>) -> Dynamic)
		this.call = call;

	public function open(origin:String, db:String):IdbBackend {
		call(true, origin, db, "open", []);
		return new RemoteIdb((wait, op, args) -> call(wait, origin, db, op, args));
	}

	public function version(origin:String, db:String):Int64
		return Int64.parseString(call(true, origin, db, "version", []));

	public function delete(origin:String, db:String):Void
		call(true, origin, db, "delete", []);

	public function list(origin:String):Array<{name:String, version:Int64}>
		return [for (d in (call(true, origin, "", "list", []) : Array<Dynamic>)) {name: (d[0] : String), version: Int64.parseString(d[1])}];
}

private class RemoteIdb implements IdbBackend {
	final call:(wait:Bool, op:String, args:Array<Null<String>>) -> Dynamic;
	// (while a transaction writes, no one else changes them)
	var writing = false;
	var stores:Null<Array<IdbStoreMeta>> = null;
	var indexes = new Map<Int, Array<IdbIndexMeta>>();

	public function new(call:(wait:Bool, op:String, args:Array<Null<String>>) -> Dynamic)
		this.call = call;

	inline function ask(op:String, args:Array<Null<String>>):Dynamic
		return call(true, op, args);

	inline function tell(op:String, args:Array<Null<String>>):Void
		call(false, op, args);

	function changed(writing:Bool):Void {
		this.writing = writing;
		stores = null;
		indexes = new Map();
	}

	static inline function flag(b:Bool):String
		return b ? "1" : "0";

	static function text(b:Null<Bytes>):Null<String>
		return b == null ? null : Base64.encode(b);

	static function bytes(v:Dynamic):Null<Bytes>
		return v == null ? null : Base64.decode((v : String));

	static function bounds(r:Null<IdbRange>):Array<Null<String>>
		return r == null ? [null, null, null] : [text(r.lower), text(r.upper), flag(r.lowerOpen) + flag(r.upperOpen)];

	static function number(n:Null<Int>):Null<String>
		return n == null ? null : Std.string(n);

	public function getVersion():Int64
		return Int64.parseString(ask("getVersion", []));

	public function setVersion(version:Int64):Void
		tell("setVersion", [Int64.toStr(version)]);

	public function beginTransaction(write:Bool):Void {
		ask("beginTransaction", [flag(write)]);
		changed(write);
	}

	public function commitTransaction():Void {
		changed(false);
		ask("commitTransaction", []);
	}

	public function rollbackTransaction():Void {
		changed(false);
		ask("rollbackTransaction", []);
	}

	static function store(s:Dynamic):IdbStoreMeta
		return {id: s[0], name: s[1], keyPath: IdbBackendTools.decodeKeyPath(s[2]), autoIncrement: s[3], nextKey: Int64.parseString(s[4])};

	// (the caller's own to change: its key generator counts in it)
	static function own(s:IdbStoreMeta):IdbStoreMeta
		return {id: s.id, name: s.name, keyPath: s.keyPath, autoIncrement: s.autoIncrement, nextKey: s.nextKey};

	public function listStores():Array<IdbStoreMeta> {
		var all = stores ?? [for (s in (ask("listStores", []) : Array<Dynamic>)) store(s)];
		if (writing) stores = all;
		return all.map(own);
	}

	public function getStore(name:String):Null<IdbStoreMeta>
		return Lambda.find(listStores(), s -> s.name == name);

	public function createStore(name:String, keyPath:Null<IdbKeyPath>, autoIncrement:Bool):IdbStoreMeta {
		changed(writing);
		return store(ask("createStore", [name, IdbBackendTools.encodeKeyPath(keyPath), flag(autoIncrement)]));
	}

	public function deleteStore(name:String):Void {
		changed(writing);
		tell("deleteStore", [name]);
	}

	public function renameStore(from:String, to:String):Void {
		changed(writing);
		ask("renameStore", [from, to]);
	}

	public function updateStoreNextKey(storeId:Int, nextKey:Int64):Void {
		for (s in stores ?? [])
			if (s.id == storeId) s.nextKey = nextKey;
		tell("updateStoreNextKey", [number(storeId), Int64.toStr(nextKey)]);
	}

	public function listIndexes(storeId:Int):Array<IdbIndexMeta> {
		var all = indexes.get(storeId);
		if (all != null) return all.copy();
		all = [for (x in (ask("listIndexes", [number(storeId)]) : Array<Dynamic>)) index(x)];
		if (writing) indexes.set(storeId, all);
		return all.copy();
	}

	static function index(x:Dynamic):IdbIndexMeta
		return {id: x[0], storeId: x[1], name: x[2], keyPath: IdbBackendTools.decodeKeyPath(x[3]), unique: x[4], multiEntry: x[5]};

	public function createIndex(storeId:Int, name:String, keyPath:IdbKeyPath, unique:Bool, multiEntry:Bool):IdbIndexMeta {
		changed(writing);
		return index(ask("createIndex", [number(storeId), name, IdbBackendTools.encodeKeyPath(keyPath), flag(unique), flag(multiEntry)]));
	}

	public function deleteIndex(storeId:Int, name:String):Void {
		changed(writing);
		tell("deleteIndex", [number(storeId), name]);
	}

	public function renameIndex(storeId:Int, from:String, to:String):Void {
		changed(writing);
		ask("renameIndex", [number(storeId), from, to]);
	}

	public function getRecord(storeId:Int, key:Bytes):Null<Bytes>
		return bytes(ask("getRecord", [number(storeId), text(key)]));

	public function hasRecord(storeId:Int, key:Bytes):Bool
		return ask("hasRecord", [number(storeId), text(key)]) == true;

	public function putRecord(storeId:Int, key:Bytes, value:Bytes, noOverwrite:Bool):Bool {
		var args = [number(storeId), text(key), text(value), flag(noOverwrite)];
		if (noOverwrite) return ask("putRecord", args) == true;
		tell("putRecord", args);
		return true;
	}

	public function deleteRecord(storeId:Int, key:Bytes):Void
		tell("deleteRecord", [number(storeId), text(key)]);

	public function deleteRange(storeId:Int, range:IdbRange):Void
		tell("deleteRange", [number(storeId)].concat(bounds(range)));

	public function clearStore(storeId:Int):Void
		tell("clearStore", [number(storeId)]);

	public function countRecords(storeId:Int, ?range:IdbRange):Int
		return ask("countRecords", [number(storeId)].concat(bounds(range)));

	public function queryRecords(storeId:Int, ?range:IdbRange, direction:IdbDirection, ?limit:Int, ?afterKey:Bytes):Array<IdbRecord>
		return [
			for (r in (ask("queryRecords", [number(storeId)].concat(bounds(range)).concat([number(direction), number(limit), text(afterKey)])) : Array<Dynamic>))
				{key: bytes(r[0]), value: bytes(r[1])}
		];

	public function queryRecordKeys(storeId:Int, ?range:IdbRange, direction:IdbDirection, ?limit:Int, ?afterKey:Bytes):Array<Bytes>
		return [
			for (k in (ask("queryRecordKeys", [number(storeId)].concat(bounds(range)).concat([number(direction), number(limit), text(afterKey)])) : Array<Dynamic>))
				bytes(k)
		];

	public function putIndexEntry(indexId:Int, idxKey:Bytes, primaryKey:Bytes, unique:Bool):Bool {
		var args = [number(indexId), text(idxKey), text(primaryKey), flag(unique)];
		if (unique) return ask("putIndexEntry", args) == true;
		tell("putIndexEntry", args);
		return true;
	}

	public function deleteIndexEntriesForPrimaryKey(storeId:Int, primaryKey:Bytes):Void
		tell("deleteIndexEntriesForPrimaryKey", [number(storeId), text(primaryKey)]);

	public function clearIndexEntries(indexId:Int):Void
		tell("clearIndexEntries", [number(indexId)]);

	public function countIndexEntries(indexId:Int, ?range:IdbRange):Int
		return ask("countIndexEntries", [number(indexId)].concat(bounds(range)));

	public function queryIndex(indexId:Int, storeId:Int, ?range:IdbRange, direction:IdbDirection, ?limit:Int, includeValue:Bool, ?afterIdxKey:Bytes,
			?afterPrimaryKey:Bytes):Array<IdbIndexEntry>
		return [
			for (e in (ask("queryIndex", [number(indexId), number(storeId)].concat(bounds(range))
				.concat([number(direction), number(limit), flag(includeValue), text(afterIdxKey), text(afterPrimaryKey)])) : Array<Dynamic>))
				{indexKey: bytes(e[0]), primaryKey: bytes(e[1]), value: bytes(e[2])}
		];

	// (close's)
	public function checkpoint():Void {}

	public function close():Void
		tell("close", []);
}
