package helder.web.storage;

import haxe.Int64;
import haxe.Json;
import haxe.crypto.Sha256;
import haxe.io.Bytes;
import helder.web.storage.IdbKey;
import helder.web.storage.Sqlite;

enum IdbKeyPath {
	KPSingle(path:String);
	KPArray(paths:Array<String>);
}

enum abstract IdbDirection(Int) to Int {
	var Next = 0;
	var NextUnique = 1;
	var Prev = 2;
	var PrevUnique = 3;
}

@:structInit
class IdbStoreMeta {
	public var id:Int;
	public var name:String;
	public var keyPath:Null<IdbKeyPath>;
	public var autoIncrement:Bool;
	public var nextKey:Int64;
}

@:structInit
class IdbIndexMeta {
	public var id:Int;
	public var storeId:Int;
	public var name:String;
	public var keyPath:IdbKeyPath;
	public var unique:Bool;
	public var multiEntry:Bool;
}

@:structInit
class IdbRecord {
	public var key:Bytes;
	public var value:Bytes;
}

@:structInit
class IdbIndexEntry {
	public var indexKey:Bytes;
	public var primaryKey:Bytes;
	public var value:Null<Bytes>;
}

@:structInit
class IdbRange {
	public var lower:Null<Bytes>;
	public var upper:Null<Bytes>;
	public var lowerOpen:Bool;
	public var upperOpen:Bool;
}

interface IdbBackend {
	function getVersion():Int64;
	function setVersion(version:Int64):Void;

	function beginTransaction(write:Bool):Void;
	function commitTransaction():Void;
	function rollbackTransaction():Void;

	function listStores():Array<IdbStoreMeta>;
	function getStore(name:String):Null<IdbStoreMeta>;
	function createStore(name:String, keyPath:Null<IdbKeyPath>, autoIncrement:Bool):IdbStoreMeta;
	function deleteStore(name:String):Void;
	function renameStore(from:String, to:String):Void;
	function updateStoreNextKey(storeId:Int, nextKey:Int64):Void;

	function listIndexes(storeId:Int):Array<IdbIndexMeta>;
	function createIndex(storeId:Int, name:String, keyPath:IdbKeyPath, unique:Bool, multiEntry:Bool):IdbIndexMeta;
	function deleteIndex(storeId:Int, name:String):Void;
	function renameIndex(storeId:Int, from:String, to:String):Void;

	function getRecord(storeId:Int, key:Bytes):Null<Bytes>;
	function hasRecord(storeId:Int, key:Bytes):Bool;
	function putRecord(storeId:Int, key:Bytes, value:Bytes, noOverwrite:Bool):Bool;
	function deleteRecord(storeId:Int, key:Bytes):Void;
	function deleteRange(storeId:Int, range:IdbRange):Void;
	function clearStore(storeId:Int):Void;
	function countRecords(storeId:Int, ?range:IdbRange):Int;
	function queryRecords(storeId:Int, ?range:IdbRange, direction:IdbDirection, ?limit:Int, ?afterKey:Bytes):Array<IdbRecord>;
	function queryRecordKeys(storeId:Int, ?range:IdbRange, direction:IdbDirection, ?limit:Int, ?afterKey:Bytes):Array<Bytes>;

	function putIndexEntry(indexId:Int, idxKey:Bytes, primaryKey:Bytes, unique:Bool):Bool;
	function deleteIndexEntriesForPrimaryKey(storeId:Int, primaryKey:Bytes):Void;
	function clearIndexEntries(indexId:Int):Void;
	function countIndexEntries(indexId:Int, ?range:IdbRange):Int;
	function queryIndex(indexId:Int, storeId:Int, ?range:IdbRange, direction:IdbDirection, ?limit:Int, includeValue:Bool, ?afterIdxKey:Bytes,
		?afterPrimaryKey:Bytes):Array<IdbIndexEntry>;

	function checkpoint():Void;
	function close():Void;
}

// Who keeps the databases where the program has no disk: a browser's
// content process asks the browser. dir: what setStorageDir was given
interface IdbHost {
	function open(dir:String, db:String):IdbBackend;
	function version(dir:String, db:String):Int64;
	function delete(dir:String, db:String):Void;
	function list(dir:String):Array<{name:String, version:Int64}>;
}

class IdbBackendTools {
	public static var host:Null<IdbHost> = null;

	public static function encodeKeyPath(kp:Null<IdbKeyPath>):Null<String> {
		if (kp == null) return null;
		return switch kp {
			case KPSingle(p): "S:" + p;
			case KPArray(ps): "A:" + Json.stringify(ps);
		};
	}

	public static function decodeKeyPath(s:Null<String>):Null<IdbKeyPath> {
		if (s == null) return null;
		if (StringTools.startsWith(s, "S:")) return KPSingle(s.substr(2));
		if (StringTools.startsWith(s, "A:")) {
			var arr:Array<String> = Json.parse(s.substr(2));
			return KPArray(arr);
		}
		return KPSingle(s);
	}

	public static function dbFilePath(storageDir:String, dbName:String):String {
		var hash = Sha256.encode(dbName).substr(0, 32);
		return storageDir + "/" + hash + ".sqlite";
	}

	public static function inRange(key:Bytes, range:Null<IdbRange>):Bool {
		if (range == null) return true;
		if (range.lower != null) {
			var c = IdbKey.compareBytes(key, range.lower);
			if (range.lowerOpen ? c <= 0 : c < 0) return false;
		}
		if (range.upper != null) {
			var c = IdbKey.compareBytes(key, range.upper);
			if (range.upperOpen ? c >= 0 : c > 0) return false;
		}
		return true;
	}

	public static function open(storageDir:Null<String>, dbName:String, forceMemory = false):IdbBackend {
		if (!forceMemory && host != null && storageDir != null) return host.open(storageDir, dbName);
		if (!forceMemory && Sqlite.available()) {
			return new SqliteIdbBackend(storageDir, dbName);
		}
		return new MemoryIdbBackend();
	}

	public static function readDiskVersion(storageDir:Null<String>, dbName:String):Int64 {
		if (host != null && storageDir != null) return host.version(storageDir, dbName);
		if (storageDir == null || !Sqlite.available()) return Int64.ofInt(0);
		#if sys
		var path = dbFilePath(storageDir, dbName);
		if (!sys.FileSystem.exists(path)) return Int64.ofInt(0);
		var db:Null<SqliteDb> = null;
		var ver = Int64.ofInt(0);
		try {
			db = Sqlite.open(path, Sqlite.SQLITE_OPEN_READONLY);
			var stmt = db.prepare("SELECT version FROM _meta LIMIT 1");
			try {
				if (stmt.step() == Sqlite.SQLITE_ROW) ver = stmt.columnInt64(0);
			} catch (_:Dynamic) {}
			stmt.finalize();
		} catch (_:Dynamic) {}
		if (db != null) db.close();
		return ver;
		#else
		return Int64.ofInt(0);
		#end
	}

	public static function deleteFiles(storageDir:Null<String>, dbName:String):Void {
		if (storageDir == null) return;
		if (host != null) return host.delete(storageDir, dbName);
		#if sys
		var base = dbFilePath(storageDir, dbName);
		for (p in [base, base + "-wal", base + "-shm"]) {
			try {
				if (sys.FileSystem.exists(p)) sys.FileSystem.deleteFile(p);
			} catch (_:Dynamic) {}
		}
		#end
	}

	public static function listDiskDatabases(storageDir:Null<String>):Array<{name:String, version:Int64}> {
		var out:Array<{name:String, version:Int64}> = [];
		if (host != null && storageDir != null) return host.list(storageDir);
		if (storageDir == null || !Sqlite.available()) return out;
		#if sys
		if (!sys.FileSystem.exists(storageDir) || !sys.FileSystem.isDirectory(storageDir)) return out;
		for (entry in sys.FileSystem.readDirectory(storageDir)) {
			if (!StringTools.endsWith(entry, ".sqlite")) continue;
			var path = storageDir + "/" + entry;
			var db:Null<SqliteDb> = null;
			try {
				db = Sqlite.open(path, Sqlite.SQLITE_OPEN_READONLY);
				var stmt = db.prepare("SELECT version, name FROM _meta LIMIT 1");
				try {
					if (stmt.step() == Sqlite.SQLITE_ROW) {
						var ver = stmt.columnInt64(0);
						var name = stmt.columnText(1);
						if (name != null && ver > Int64.ofInt(0)) out.push({name: name, version: ver});
					}
				} catch (_:Dynamic) {}
				stmt.finalize();
			} catch (_:Dynamic) {}
			if (db != null) db.close();
		}
		#end
		return out;
	}
}

class SqliteIdbBackend implements IdbBackend {
	final db:SqliteDb;
	final dbName:String;
	final filePath:String;
	var inTx = false;

	public function new(storageDir:Null<String>, dbName:String) {
		this.dbName = dbName;
		if (storageDir != null) {
			#if sys
			ensureDir(storageDir);
			#end
			filePath = IdbBackendTools.dbFilePath(storageDir, dbName);
		} else {
			filePath = ":memory:";
		}
		db = Sqlite.open(filePath, Sqlite.SQLITE_OPEN_READWRITE | Sqlite.SQLITE_OPEN_CREATE);
		if (filePath != ":memory:") {
			db.exec("PRAGMA journal_mode = WAL;");
			db.exec("PRAGMA synchronous = NORMAL;");
		}
		db.exec("PRAGMA busy_timeout = 5000;");
		initSchema();
	}

	#if sys
	static function ensureDir(dir:String):Void {
		if (dir == "" || sys.FileSystem.exists(dir)) return;
		var parent = haxe.io.Path.directory(dir);
		if (parent != "" && parent != dir && !sys.FileSystem.exists(parent)) ensureDir(parent);
		try sys.FileSystem.createDirectory(dir) catch (_:Dynamic) {}
	}
	#end

	function initSchema():Void {
		db.exec("
			CREATE TABLE IF NOT EXISTS _meta (
				version INTEGER NOT NULL,
				name TEXT
			);
			CREATE TABLE IF NOT EXISTS _stores (
				id INTEGER PRIMARY KEY,
				name TEXT UNIQUE NOT NULL,
				key_path TEXT,
				auto_inc INTEGER NOT NULL,
				next_key INTEGER NOT NULL
			);
			CREATE TABLE IF NOT EXISTS _records (
				store_id INTEGER NOT NULL,
				key BLOB NOT NULL,
				value BLOB NOT NULL,
				PRIMARY KEY(store_id, key)
			) WITHOUT ROWID;
			CREATE TABLE IF NOT EXISTS _indexes (
				id INTEGER PRIMARY KEY,
				store_id INTEGER NOT NULL,
				name TEXT NOT NULL,
				key_path TEXT NOT NULL,
				is_unique INTEGER NOT NULL,
				multi_entry INTEGER NOT NULL,
				UNIQUE(store_id, name)
			);
			CREATE TABLE IF NOT EXISTS _index_entries (
				index_id INTEGER NOT NULL,
				idx_key BLOB NOT NULL,
				primary_key BLOB NOT NULL,
				PRIMARY KEY(index_id, idx_key, primary_key)
			) WITHOUT ROWID;
		");
		var stmt = db.prepare("SELECT COUNT(*) FROM _meta");
		var count = 0;
		try {
			if (stmt.step() == Sqlite.SQLITE_ROW) count = stmt.columnInt(0);
		} catch (e:Dynamic) {
			stmt.finalize();
			throw e;
		}
		stmt.finalize();
		if (count == 0) {
			var ins = db.prepare("INSERT INTO _meta (version, name) VALUES (0, ?)");
			try {
				ins.bindText(1, dbName);
				ins.step();
			} catch (e:Dynamic) {
				ins.finalize();
				throw e;
			}
			ins.finalize();
		}
	}

	public function getVersion():Int64 {
		var stmt = db.prepare("SELECT version FROM _meta LIMIT 1");
		var v = Int64.ofInt(0);
		try {
			if (stmt.step() == Sqlite.SQLITE_ROW) v = stmt.columnInt64(0);
		} catch (e:Dynamic) {
			stmt.finalize();
			throw e;
		}
		stmt.finalize();
		return v;
	}

	public function setVersion(version:Int64):Void {
		var stmt = db.prepare("UPDATE _meta SET version = ?, name = ?");
		try {
			stmt.bindInt64(1, version);
			stmt.bindText(2, dbName);
			stmt.step();
		} catch (e:Dynamic) {
			stmt.finalize();
			throw e;
		}
		stmt.finalize();
	}

	public function beginTransaction(write:Bool):Void {
		if (inTx) return;
		db.exec(write ? "BEGIN IMMEDIATE" : "BEGIN");
		inTx = true;
	}

	public function commitTransaction():Void {
		if (!inTx) return;
		inTx = false;
		db.exec("COMMIT");
	}

	public function rollbackTransaction():Void {
		if (!inTx) return;
		inTx = false;
		try db.exec("ROLLBACK") catch (_:Dynamic) {}
	}

	public function listStores():Array<IdbStoreMeta> {
		var out:Array<IdbStoreMeta> = [];
		var stmt = db.prepare("SELECT id, name, key_path, auto_inc, next_key FROM _stores ORDER BY name ASC");
		try {
			while (stmt.step() == Sqlite.SQLITE_ROW) {
				out.push({
					id: stmt.columnInt(0),
					name: stmt.columnText(1),
					keyPath: IdbBackendTools.decodeKeyPath(stmt.columnText(2)),
					autoIncrement: stmt.columnInt(3) != 0,
					nextKey: stmt.columnInt64(4)
				});
			}
		} catch (e:Dynamic) {
			stmt.finalize();
			throw e;
		}
		stmt.finalize();
		return out;
	}

	public function getStore(name:String):Null<IdbStoreMeta> {
		var stmt = db.prepare("SELECT id, name, key_path, auto_inc, next_key FROM _stores WHERE name = ?");
		var res:Null<IdbStoreMeta> = null;
		try {
			stmt.bindText(1, name);
			if (stmt.step() == Sqlite.SQLITE_ROW) {
				res = {
					id: stmt.columnInt(0),
					name: stmt.columnText(1),
					keyPath: IdbBackendTools.decodeKeyPath(stmt.columnText(2)),
					autoIncrement: stmt.columnInt(3) != 0,
					nextKey: stmt.columnInt64(4)
				};
			}
		} catch (e:Dynamic) {
			stmt.finalize();
			throw e;
		}
		stmt.finalize();
		return res;
	}

	public function createStore(name:String, keyPath:Null<IdbKeyPath>, autoIncrement:Bool):IdbStoreMeta {
		var encoded = IdbBackendTools.encodeKeyPath(keyPath);
		var stmt = db.prepare("INSERT INTO _stores (name, key_path, auto_inc, next_key) VALUES (?, ?, ?, 1)");
		try {
			stmt.bindText(1, name);
			if (encoded == null) stmt.bindNull(2) else stmt.bindText(2, encoded);
			stmt.bindInt(3, autoIncrement ? 1 : 0);
			stmt.step();
		} catch (e:Dynamic) {
			stmt.finalize();
			throw e;
		}
		stmt.finalize();
		return getStore(name);
	}

	public function renameStore(from:String, to:String):Void
		rename("UPDATE _stores SET name = ? WHERE name = ?", from, to, null);

	public function renameIndex(storeId:Int, from:String, to:String):Void
		rename("UPDATE _indexes SET name = ? WHERE name = ? AND store_id = ?", from, to, storeId);

	function rename(sql:String, from:String, to:String, storeId:Null<Int>) {
		var stmt = db.prepare(sql);
		try {
			stmt.bindText(1, to);
			stmt.bindText(2, from);
			if (storeId != null) stmt.bindInt(3, storeId);
			stmt.step();
		} catch (e:Dynamic) {
			stmt.finalize();
			throw e;
		}
		stmt.finalize();
	}

	public function deleteStore(name:String):Void {
		var s = getStore(name);
		if (s == null) return;
		var d1 = db.prepare("DELETE FROM _index_entries WHERE index_id IN (SELECT id FROM _indexes WHERE store_id = ?)");
		try {
			d1.bindInt(1, s.id);
			d1.step();
		} catch (e:Dynamic) {
			d1.finalize();
			throw e;
		}
		d1.finalize();

		var d2 = db.prepare("DELETE FROM _indexes WHERE store_id = ?");
		try {
			d2.bindInt(1, s.id);
			d2.step();
		} catch (e:Dynamic) {
			d2.finalize();
			throw e;
		}
		d2.finalize();

		var d3 = db.prepare("DELETE FROM _records WHERE store_id = ?");
		try {
			d3.bindInt(1, s.id);
			d3.step();
		} catch (e:Dynamic) {
			d3.finalize();
			throw e;
		}
		d3.finalize();

		var d4 = db.prepare("DELETE FROM _stores WHERE id = ?");
		try {
			d4.bindInt(1, s.id);
			d4.step();
		} catch (e:Dynamic) {
			d4.finalize();
			throw e;
		}
		d4.finalize();
	}

	public function updateStoreNextKey(storeId:Int, nextKey:Int64):Void {
		var stmt = db.prepare("UPDATE _stores SET next_key = ? WHERE id = ?");
		try {
			stmt.bindInt64(1, nextKey);
			stmt.bindInt(2, storeId);
			stmt.step();
		} catch (e:Dynamic) {
			stmt.finalize();
			throw e;
		}
		stmt.finalize();
	}

	public function listIndexes(storeId:Int):Array<IdbIndexMeta> {
		var out:Array<IdbIndexMeta> = [];
		var stmt = db.prepare("SELECT id, store_id, name, key_path, is_unique, multi_entry FROM _indexes WHERE store_id = ? ORDER BY name ASC");
		try {
			stmt.bindInt(1, storeId);
			while (stmt.step() == Sqlite.SQLITE_ROW) {
				out.push({
					id: stmt.columnInt(0),
					storeId: stmt.columnInt(1),
					name: stmt.columnText(2),
					keyPath: IdbBackendTools.decodeKeyPath(stmt.columnText(3)),
					unique: stmt.columnInt(4) != 0,
					multiEntry: stmt.columnInt(5) != 0
				});
			}
		} catch (e:Dynamic) {
			stmt.finalize();
			throw e;
		}
		stmt.finalize();
		return out;
	}

	public function createIndex(storeId:Int, name:String, keyPath:IdbKeyPath, unique:Bool, multiEntry:Bool):IdbIndexMeta {
		var encoded = IdbBackendTools.encodeKeyPath(keyPath);
		var stmt = db.prepare("INSERT INTO _indexes (store_id, name, key_path, is_unique, multi_entry) VALUES (?, ?, ?, ?, ?)");
		try {
			stmt.bindInt(1, storeId);
			stmt.bindText(2, name);
			stmt.bindText(3, encoded);
			stmt.bindInt(4, unique ? 1 : 0);
			stmt.bindInt(5, multiEntry ? 1 : 0);
			stmt.step();
		} catch (e:Dynamic) {
			stmt.finalize();
			throw e;
		}
		stmt.finalize();
		var sel = db.prepare("SELECT id FROM _indexes WHERE store_id = ? AND name = ?");
		var id = 0;
		try {
			sel.bindInt(1, storeId);
			sel.bindText(2, name);
			if (sel.step() == Sqlite.SQLITE_ROW) id = sel.columnInt(0);
		} catch (e:Dynamic) {
			sel.finalize();
			throw e;
		}
		sel.finalize();
		return {
			id: id,
			storeId: storeId,
			name: name,
			keyPath: keyPath,
			unique: unique,
			multiEntry: multiEntry
		};
	}

	public function deleteIndex(storeId:Int, name:String):Void {
		var d1 = db.prepare("DELETE FROM _index_entries WHERE index_id IN (SELECT id FROM _indexes WHERE store_id = ? AND name = ?)");
		try {
			d1.bindInt(1, storeId);
			d1.bindText(2, name);
			d1.step();
		} catch (e:Dynamic) {
			d1.finalize();
			throw e;
		}
		d1.finalize();

		var d2 = db.prepare("DELETE FROM _indexes WHERE store_id = ? AND name = ?");
		try {
			d2.bindInt(1, storeId);
			d2.bindText(2, name);
			d2.step();
		} catch (e:Dynamic) {
			d2.finalize();
			throw e;
		}
		d2.finalize();
	}

	public function getRecord(storeId:Int, key:Bytes):Null<Bytes> {
		var stmt = db.prepare("SELECT value FROM _records WHERE store_id = ? AND key = ?");
		var res:Null<Bytes> = null;
		try {
			stmt.bindInt(1, storeId);
			stmt.bindBlob(2, key);
			if (stmt.step() == Sqlite.SQLITE_ROW) res = stmt.columnBlob(0);
		} catch (e:Dynamic) {
			stmt.finalize();
			throw e;
		}
		stmt.finalize();
		return res;
	}

	public function hasRecord(storeId:Int, key:Bytes):Bool {
		var stmt = db.prepare("SELECT 1 FROM _records WHERE store_id = ? AND key = ? LIMIT 1");
		var found = false;
		try {
			stmt.bindInt(1, storeId);
			stmt.bindBlob(2, key);
			found = stmt.step() == Sqlite.SQLITE_ROW;
		} catch (e:Dynamic) {
			stmt.finalize();
			throw e;
		}
		stmt.finalize();
		return found;
	}

	public function putRecord(storeId:Int, key:Bytes, value:Bytes, noOverwrite:Bool):Bool {
		if (noOverwrite && hasRecord(storeId, key)) return false;
		var stmt = db.prepare("INSERT OR REPLACE INTO _records (store_id, key, value) VALUES (?, ?, ?)");
		try {
			stmt.bindInt(1, storeId);
			stmt.bindBlob(2, key);
			stmt.bindBlob(3, value);
			stmt.step();
		} catch (e:Dynamic) {
			stmt.finalize();
			throw e;
		}
		stmt.finalize();
		return true;
	}

	public function deleteRecord(storeId:Int, key:Bytes):Void {
		var stmt = db.prepare("DELETE FROM _records WHERE store_id = ? AND key = ?");
		try {
			stmt.bindInt(1, storeId);
			stmt.bindBlob(2, key);
			stmt.step();
		} catch (e:Dynamic) {
			stmt.finalize();
			throw e;
		}
		stmt.finalize();
	}

	public function deleteRange(storeId:Int, range:IdbRange):Void {
		var keys = queryRecordKeys(storeId, range, Next, null, null);
		for (k in keys) {
			deleteIndexEntriesForPrimaryKey(storeId, k);
			deleteRecord(storeId, k);
		}
	}

	public function clearStore(storeId:Int):Void {
		var d1 = db.prepare("DELETE FROM _index_entries WHERE index_id IN (SELECT id FROM _indexes WHERE store_id = ?)");
		try {
			d1.bindInt(1, storeId);
			d1.step();
		} catch (e:Dynamic) {
			d1.finalize();
			throw e;
		}
		d1.finalize();

		var d2 = db.prepare("DELETE FROM _records WHERE store_id = ?");
		try {
			d2.bindInt(1, storeId);
			d2.step();
		} catch (e:Dynamic) {
			d2.finalize();
			throw e;
		}
		d2.finalize();
	}

	public function countRecords(storeId:Int, ?range:IdbRange):Int {
		var sb = new StringBuf();
		sb.add("SELECT COUNT(*) FROM _records WHERE store_id = ?");
		var blobs:Array<Bytes> = [];
		appendRangeSql(sb, "key", range, blobs);
		var stmt = db.prepare(sb.toString());
		var count = 0;
		try {
			stmt.bindInt(1, storeId);
			for (i in 0...blobs.length) stmt.bindBlob(2 + i, blobs[i]);
			if (stmt.step() == Sqlite.SQLITE_ROW) count = stmt.columnInt(0);
		} catch (e:Dynamic) {
			stmt.finalize();
			throw e;
		}
		stmt.finalize();
		return count;
	}

	static function appendRangeSql(sb:StringBuf, col:String, range:Null<IdbRange>, blobs:Array<Bytes>):Void {
		if (range == null) return;
		if (range.lower != null) {
			sb.add(" AND ");
			sb.add(col);
			sb.add(range.lowerOpen ? " > ?" : " >= ?");
			blobs.push(range.lower);
		}
		if (range.upper != null) {
			sb.add(" AND ");
			sb.add(col);
			sb.add(range.upperOpen ? " < ?" : " <= ?");
			blobs.push(range.upper);
		}
	}

	public function queryRecords(storeId:Int, ?range:IdbRange, direction:IdbDirection, ?limit:Int, ?afterKey:Bytes):Array<IdbRecord> {
		var desc = direction == Prev || direction == PrevUnique;
		var sb = new StringBuf();
		sb.add("SELECT key, value FROM _records WHERE store_id = ?");
		var blobs:Array<Bytes> = [];
		appendRangeSql(sb, "key", range, blobs);
		if (afterKey != null) {
			sb.add(desc ? " AND key < ?" : " AND key > ?");
			blobs.push(afterKey);
		}
		sb.add(desc ? " ORDER BY key DESC" : " ORDER BY key ASC");
		if (limit != null) sb.add(" LIMIT " + limit);

		var out:Array<IdbRecord> = [];
		var stmt = db.prepare(sb.toString());
		try {
			stmt.bindInt(1, storeId);
			for (i in 0...blobs.length) stmt.bindBlob(2 + i, blobs[i]);
			while (stmt.step() == Sqlite.SQLITE_ROW) {
				out.push({key: stmt.columnBlob(0), value: stmt.columnBlob(1)});
			}
		} catch (e:Dynamic) {
			stmt.finalize();
			throw e;
		}
		stmt.finalize();
		return out;
	}

	public function queryRecordKeys(storeId:Int, ?range:IdbRange, direction:IdbDirection, ?limit:Int, ?afterKey:Bytes):Array<Bytes> {
		var desc = direction == Prev || direction == PrevUnique;
		var sb = new StringBuf();
		sb.add("SELECT key FROM _records WHERE store_id = ?");
		var blobs:Array<Bytes> = [];
		appendRangeSql(sb, "key", range, blobs);
		if (afterKey != null) {
			sb.add(desc ? " AND key < ?" : " AND key > ?");
			blobs.push(afterKey);
		}
		sb.add(desc ? " ORDER BY key DESC" : " ORDER BY key ASC");
		if (limit != null) sb.add(" LIMIT " + limit);

		var out:Array<Bytes> = [];
		var stmt = db.prepare(sb.toString());
		try {
			stmt.bindInt(1, storeId);
			for (i in 0...blobs.length) stmt.bindBlob(2 + i, blobs[i]);
			while (stmt.step() == Sqlite.SQLITE_ROW) {
				out.push(stmt.columnBlob(0));
			}
		} catch (e:Dynamic) {
			stmt.finalize();
			throw e;
		}
		stmt.finalize();
		return out;
	}

	public function putIndexEntry(indexId:Int, idxKey:Bytes, primaryKey:Bytes, unique:Bool):Bool {
		if (unique) {
			var chk = db.prepare("SELECT primary_key FROM _index_entries WHERE index_id = ? AND idx_key = ? LIMIT 1");
			var conflict = false;
			try {
				chk.bindInt(1, indexId);
				chk.bindBlob(2, idxKey);
				if (chk.step() == Sqlite.SQLITE_ROW) {
					var existingPk = chk.columnBlob(0);
					if (IdbKey.compareBytes(existingPk, primaryKey) != 0) conflict = true;
				}
			} catch (e:Dynamic) {
				chk.finalize();
				throw e;
			}
			chk.finalize();
			if (conflict) return false;
		}
		var stmt = db.prepare("INSERT OR IGNORE INTO _index_entries (index_id, idx_key, primary_key) VALUES (?, ?, ?)");
		try {
			stmt.bindInt(1, indexId);
			stmt.bindBlob(2, idxKey);
			stmt.bindBlob(3, primaryKey);
			stmt.step();
		} catch (e:Dynamic) {
			stmt.finalize();
			throw e;
		}
		stmt.finalize();
		return true;
	}

	public function deleteIndexEntriesForPrimaryKey(storeId:Int, primaryKey:Bytes):Void {
		var stmt = db.prepare("DELETE FROM _index_entries WHERE primary_key = ? AND index_id IN (SELECT id FROM _indexes WHERE store_id = ?)");
		try {
			stmt.bindBlob(1, primaryKey);
			stmt.bindInt(2, storeId);
			stmt.step();
		} catch (e:Dynamic) {
			stmt.finalize();
			throw e;
		}
		stmt.finalize();
	}

	public function clearIndexEntries(indexId:Int):Void {
		var stmt = db.prepare("DELETE FROM _index_entries WHERE index_id = ?");
		try {
			stmt.bindInt(1, indexId);
			stmt.step();
		} catch (e:Dynamic) {
			stmt.finalize();
			throw e;
		}
		stmt.finalize();
	}

	public function countIndexEntries(indexId:Int, ?range:IdbRange):Int {
		var sb = new StringBuf();
		sb.add("SELECT COUNT(*) FROM _index_entries WHERE index_id = ?");
		var blobs:Array<Bytes> = [];
		appendRangeSql(sb, "idx_key", range, blobs);
		var stmt = db.prepare(sb.toString());
		var count = 0;
		try {
			stmt.bindInt(1, indexId);
			for (i in 0...blobs.length) stmt.bindBlob(2 + i, blobs[i]);
			if (stmt.step() == Sqlite.SQLITE_ROW) count = stmt.columnInt(0);
		} catch (e:Dynamic) {
			stmt.finalize();
			throw e;
		}
		stmt.finalize();
		return count;
	}

	public function queryIndex(indexId:Int, storeId:Int, ?range:IdbRange, direction:IdbDirection, ?limit:Int, includeValue:Bool, ?afterIdxKey:Bytes,
			?afterPrimaryKey:Bytes):Array<IdbIndexEntry> {
		var desc = direction == Prev || direction == PrevUnique;
		var unique = direction == NextUnique || direction == PrevUnique;
		var sb = new StringBuf();
		if (includeValue) {
			sb.add("SELECT e.idx_key, e.primary_key, r.value FROM _index_entries e JOIN _records r ON r.store_id = ? AND r.key = e.primary_key WHERE e.index_id = ?");
		} else {
			sb.add("SELECT e.idx_key, e.primary_key FROM _index_entries e WHERE e.index_id = ?");
		}
		var blobs:Array<Bytes> = [];
		appendRangeSql(sb, "e.idx_key", range, blobs);
		if (afterIdxKey != null) {
			if (unique || afterPrimaryKey == null) {
				sb.add(desc ? " AND e.idx_key < ?" : " AND e.idx_key > ?");
				blobs.push(afterIdxKey);
			} else if (desc) {
				sb.add(" AND (e.idx_key < ? OR (e.idx_key = ? AND e.primary_key < ?))");
				blobs.push(afterIdxKey);
				blobs.push(afterIdxKey);
				blobs.push(afterPrimaryKey);
			} else {
				sb.add(" AND (e.idx_key > ? OR (e.idx_key = ? AND e.primary_key > ?))");
				blobs.push(afterIdxKey);
				blobs.push(afterIdxKey);
				blobs.push(afterPrimaryKey);
			}
		}
		// W3C IndexedDB spec: prevunique orders idx_key DESC, choosing the lowest primary_key per idx_key.
		if (direction == Next || direction == NextUnique) {
			sb.add(" ORDER BY e.idx_key ASC, e.primary_key ASC");
		} else if (direction == Prev) {
			sb.add(" ORDER BY e.idx_key DESC, e.primary_key DESC");
		} else {
			sb.add(" ORDER BY e.idx_key DESC, e.primary_key ASC");
		}
		if (limit != null && !unique) sb.add(" LIMIT " + limit);

		var out:Array<IdbIndexEntry> = [];
		var stmt = db.prepare(sb.toString());
		try {
			var pIdx = 1;
			if (includeValue) stmt.bindInt(pIdx++, storeId);
			stmt.bindInt(pIdx++, indexId);
			for (b in blobs) stmt.bindBlob(pIdx++, b);
			var lastIdxKey:Null<Bytes> = null;
			while (stmt.step() == Sqlite.SQLITE_ROW) {
				var ik = stmt.columnBlob(0);
				if (unique && lastIdxKey != null && IdbKey.compareBytes(ik, lastIdxKey) == 0) continue;
				lastIdxKey = ik;
				var pk = stmt.columnBlob(1);
				var val = includeValue ? stmt.columnBlob(2) : null;
				out.push({indexKey: ik, primaryKey: pk, value: val});
				if (limit != null && out.length >= limit) break;
			}
		} catch (e:Dynamic) {
			stmt.finalize();
			throw e;
		}
		stmt.finalize();
		return out;
	}

	public function checkpoint():Void {
		if (!db.isClosed() && filePath != ":memory:") {
			try db.exec("PRAGMA wal_checkpoint(TRUNCATE);") catch (_:Dynamic) {}
		}
	}

	public function close():Void {
		if (!db.isClosed()) {
			if (inTx) rollbackTransaction();
			checkpoint();
			db.close();
		}
	}
}

@:structInit
private class MemSnapshot {
	public var version:Int64;
	public var nextStoreId:Int;
	public var nextIndexId:Int;
	public var stores:Map<String, IdbStoreMeta>;
	public var indexes:Map<Int, Array<IdbIndexMeta>>;
	public var records:Map<Int, Array<IdbRecord>>;
	public var indexEntries:Map<Int, Array<IndexEntry>>;
}

class MemoryIdbBackend implements IdbBackend {
	var version:Int64 = Int64.ofInt(0);
	var nextStoreId = 1;
	var nextIndexId = 1;
	var stores:Map<String, IdbStoreMeta> = [];
	var indexes:Map<Int, Array<IdbIndexMeta>> = [];
	var records:Map<Int, Array<IdbRecord>> = [];
	var indexEntries:Map<Int, Array<IndexEntry>> = [];
	var snapshot:Null<MemSnapshot> = null;

	public function new() {}

	public function getVersion():Int64
		return version;

	public function setVersion(v:Int64):Void
		version = v;

	public function beginTransaction(write:Bool):Void {
		if (!write || snapshot != null) return;
		var sStores:Map<String, IdbStoreMeta> = [];
		for (k => v in stores) {
			sStores.set(k, {
				id: v.id,
				name: v.name,
				keyPath: v.keyPath,
				autoIncrement: v.autoIncrement,
				nextKey: v.nextKey
			});
		}
		var sIndexes:Map<Int, Array<IdbIndexMeta>> = [];
		for (k => v in indexes) sIndexes.set(k, v.copy());
		var sRecords:Map<Int, Array<IdbRecord>> = [];
		for (k => v in records) sRecords.set(k, v.copy());
		var sEntries:Map<Int, Array<IndexEntry>> = [];
		for (k => v in indexEntries) sEntries.set(k, v.copy());
		snapshot = {
			version: version,
			nextStoreId: nextStoreId,
			nextIndexId: nextIndexId,
			stores: sStores,
			indexes: sIndexes,
			records: sRecords,
			indexEntries: sEntries
		};
	}

	public function commitTransaction():Void {
		snapshot = null;
	}

	public function rollbackTransaction():Void {
		if (snapshot == null) return;
		version = snapshot.version;
		nextStoreId = snapshot.nextStoreId;
		nextIndexId = snapshot.nextIndexId;
		stores = snapshot.stores;
		indexes = snapshot.indexes;
		records = snapshot.records;
		indexEntries = snapshot.indexEntries;
		snapshot = null;
	}

	public function listStores():Array<IdbStoreMeta> {
		var out = [for (s in stores) s];
		out.sort((a, b) -> a.name < b.name ? -1 : a.name > b.name ? 1 : 0);
		return out;
	}

	public function getStore(name:String):Null<IdbStoreMeta>
		return stores.get(name);

	public function createStore(name:String, keyPath:Null<IdbKeyPath>, autoIncrement:Bool):IdbStoreMeta {
		var meta:IdbStoreMeta = {
			id: nextStoreId++,
			name: name,
			keyPath: keyPath,
			autoIncrement: autoIncrement,
			nextKey: Int64.ofInt(1)
		};
		stores.set(name, meta);
		indexes.set(meta.id, []);
		records.set(meta.id, []);
		return meta;
	}

	public function renameStore(from:String, to:String):Void {
		var s = stores.get(from);
		stores.remove(from);
		stores.set(to, {
			id: s.id,
			name: to,
			keyPath: s.keyPath,
			autoIncrement: s.autoIncrement,
			nextKey: s.nextKey
		});
	}

	public function renameIndex(storeId:Int, from:String, to:String):Void
		indexes.set(storeId, [
			for (i in indexes.get(storeId))
				i.name != from ? i : {
					id: i.id,
					storeId: i.storeId,
					name: to,
					keyPath: i.keyPath,
					unique: i.unique,
					multiEntry: i.multiEntry
				}
		]);

	public function deleteStore(name:String):Void {
		var s = stores.get(name);
		if (s == null) return;
		var idxs = indexes.get(s.id);
		if (idxs != null) for (idx in idxs) indexEntries.remove(idx.id);
		indexes.remove(s.id);
		records.remove(s.id);
		stores.remove(name);
	}

	public function updateStoreNextKey(storeId:Int, nextKey:Int64):Void {
		for (s in stores) if (s.id == storeId) {
			s.nextKey = nextKey;
			break;
		}
	}

	public function listIndexes(storeId:Int):Array<IdbIndexMeta> {
		var list = indexes.get(storeId);
		if (list == null) return [];
		var out = list.copy();
		out.sort((a, b) -> a.name < b.name ? -1 : a.name > b.name ? 1 : 0);
		return out;
	}

	public function createIndex(storeId:Int, name:String, keyPath:IdbKeyPath, unique:Bool, multiEntry:Bool):IdbIndexMeta {
		var list = indexes.get(storeId);
		if (list == null) {
			list = [];
			indexes.set(storeId, list);
		}
		var meta:IdbIndexMeta = {
			id: nextIndexId++,
			storeId: storeId,
			name: name,
			keyPath: keyPath,
			unique: unique,
			multiEntry: multiEntry
		};
		list.push(meta);
		indexEntries.set(meta.id, []);
		return meta;
	}

	public function deleteIndex(storeId:Int, name:String):Void {
		var list = indexes.get(storeId);
		if (list == null) return;
		var i = 0;
		while (i < list.length) {
			if (list[i].name == name) {
				indexEntries.remove(list[i].id);
				list.splice(i, 1);
				return;
			}
			i++;
		}
	}

	function findRecordIndex(list:Array<IdbRecord>, key:Bytes):Int {
		var lo = 0, hi = list.length - 1;
		while (lo <= hi) {
			var mid = (lo + hi) >> 1;
			var c = IdbKey.compareBytes(list[mid].key, key);
			if (c == 0) return mid;
			if (c < 0) lo = mid + 1 else hi = mid - 1;
		}
		return -(lo + 1);
	}

	public function getRecord(storeId:Int, key:Bytes):Null<Bytes> {
		var list = records.get(storeId);
		if (list == null) return null;
		var idx = findRecordIndex(list, key);
		return idx >= 0 ? list[idx].value : null;
	}

	public function hasRecord(storeId:Int, key:Bytes):Bool {
		var list = records.get(storeId);
		if (list == null) return false;
		return findRecordIndex(list, key) >= 0;
	}

	public function putRecord(storeId:Int, key:Bytes, value:Bytes, noOverwrite:Bool):Bool {
		var list = records.get(storeId);
		if (list == null) {
			list = [];
			records.set(storeId, list);
		}
		var idx = findRecordIndex(list, key);
		if (idx >= 0) {
			if (noOverwrite) return false;
			list[idx] = {key: key, value: value};
			return true;
		}
		list.insert(-(idx + 1), {key: key, value: value});
		return true;
	}

	public function deleteRecord(storeId:Int, key:Bytes):Void {
		var list = records.get(storeId);
		if (list == null) return;
		var idx = findRecordIndex(list, key);
		if (idx >= 0) list.splice(idx, 1);
	}

	public function deleteRange(storeId:Int, range:IdbRange):Void {
		var list = records.get(storeId);
		if (list == null) return;
		var kept:Array<IdbRecord> = [];
		for (r in list) {
			if (IdbBackendTools.inRange(r.key, range)) {
				deleteIndexEntriesForPrimaryKey(storeId, r.key);
			} else {
				kept.push(r);
			}
		}
		records.set(storeId, kept);
	}

	public function clearStore(storeId:Int):Void {
		records.set(storeId, []);
		var idxs = indexes.get(storeId);
		if (idxs != null) for (idx in idxs) indexEntries.set(idx.id, []);
	}

	public function countRecords(storeId:Int, ?range:IdbRange):Int {
		var list = records.get(storeId);
		if (list == null) return 0;
		if (range == null) return list.length;
		var count = 0;
		for (r in list) if (IdbBackendTools.inRange(r.key, range)) count++;
		return count;
	}

	public function queryRecords(storeId:Int, ?range:IdbRange, direction:IdbDirection, ?limit:Int, ?afterKey:Bytes):Array<IdbRecord> {
		var list = records.get(storeId);
		if (list == null || list.length == 0) return [];
		var desc = direction == Prev || direction == PrevUnique;
		var out:Array<IdbRecord> = [];
		var i = desc ? list.length - 1 : 0;
		var step = desc ? -1 : 1;
		while (i >= 0 && i < list.length) {
			var r = list[i];
			if (IdbBackendTools.inRange(r.key, range)) {
				var ok = afterKey == null || (desc ? IdbKey.compareBytes(r.key, afterKey) < 0 : IdbKey.compareBytes(r.key, afterKey) > 0);
				if (ok) {
					out.push(r);
					if (limit != null && out.length >= limit) break;
				}
			}
			i += step;
		}
		return out;
	}

	public function queryRecordKeys(storeId:Int, ?range:IdbRange, direction:IdbDirection, ?limit:Int, ?afterKey:Bytes):Array<Bytes> {
		return [for (r in queryRecords(storeId, range, direction, limit, afterKey)) r.key];
	}

	static function compareEntries(a:IndexEntry, b:IndexEntry):Int {
		var c = IdbKey.compareBytes(a.indexKey, b.indexKey);
		return c != 0 ? c : IdbKey.compareBytes(a.primaryKey, b.primaryKey);
	}

	public function putIndexEntry(indexId:Int, idxKey:Bytes, primaryKey:Bytes, unique:Bool):Bool {
		var list = indexEntries.get(indexId);
		if (list == null) {
			list = [];
			indexEntries.set(indexId, list);
		}
		if (unique) {
			for (e in list) {
				if (IdbKey.compareBytes(e.indexKey, idxKey) == 0 && IdbKey.compareBytes(e.primaryKey, primaryKey) != 0) return false;
			}
		}
		var entry:IndexEntry = {indexKey: idxKey, primaryKey: primaryKey};
		var lo = 0, hi = list.length - 1;
		while (lo <= hi) {
			var mid = (lo + hi) >> 1;
			var c = compareEntries(list[mid], entry);
			if (c == 0) return true;
			if (c < 0) lo = mid + 1 else hi = mid - 1;
		}
		list.insert(lo, entry);
		return true;
	}

	public function deleteIndexEntriesForPrimaryKey(storeId:Int, primaryKey:Bytes):Void {
		var idxs = indexes.get(storeId);
		if (idxs == null) return;
		for (idx in idxs) {
			var list = indexEntries.get(idx.id);
			if (list == null) continue;
			var kept = [for (e in list) if (IdbKey.compareBytes(e.primaryKey, primaryKey) != 0) e];
			indexEntries.set(idx.id, kept);
		}
	}

	public function clearIndexEntries(indexId:Int):Void {
		indexEntries.set(indexId, []);
	}

	public function countIndexEntries(indexId:Int, ?range:IdbRange):Int {
		var list = indexEntries.get(indexId);
		if (list == null) return 0;
		if (range == null) return list.length;
		var count = 0;
		for (e in list) if (IdbBackendTools.inRange(e.indexKey, range)) count++;
		return count;
	}

	public function queryIndex(indexId:Int, storeId:Int, ?range:IdbRange, direction:IdbDirection, ?limit:Int, includeValue:Bool, ?afterIdxKey:Bytes,
			?afterPrimaryKey:Bytes):Array<IdbIndexEntry> {
		var list = indexEntries.get(indexId);
		if (list == null || list.length == 0) return [];
		var desc = direction == Prev || direction == PrevUnique;
		var unique = direction == NextUnique || direction == PrevUnique;

		var ordered = list.copy();
		if (direction == Prev) {
			ordered.reverse();
		} else if (direction == PrevUnique) {
			ordered.sort((a, b) -> {
				var c = IdbKey.compareBytes(b.indexKey, a.indexKey);
				return c != 0 ? c : IdbKey.compareBytes(a.primaryKey, b.primaryKey);
			});
		}

		var out:Array<IdbIndexEntry> = [];
		var lastIdxKey:Null<Bytes> = null;
		for (e in ordered) {
			if (!IdbBackendTools.inRange(e.indexKey, range)) continue;
			if (afterIdxKey != null) {
				var ck = IdbKey.compareBytes(e.indexKey, afterIdxKey);
				if (unique || afterPrimaryKey == null) {
					if (desc ? ck >= 0 : ck <= 0) continue;
				} else if (desc) {
					if (ck > 0 || (ck == 0 && IdbKey.compareBytes(e.primaryKey, afterPrimaryKey) >= 0)) continue;
				} else {
					if (ck < 0 || (ck == 0 && IdbKey.compareBytes(e.primaryKey, afterPrimaryKey) <= 0)) continue;
				}
			}
			if (unique && lastIdxKey != null && IdbKey.compareBytes(e.indexKey, lastIdxKey) == 0) continue;
			lastIdxKey = e.indexKey;
			var val = includeValue ? getRecord(storeId, e.primaryKey) : null;
			out.push({indexKey: e.indexKey, primaryKey: e.primaryKey, value: val});
			if (limit != null && out.length >= limit) break;
		}
		return out;
	}

	public function checkpoint():Void {}
	public function close():Void {}
}

@:structInit private class IndexEntry {
	public var indexKey:Bytes;
	public var primaryKey:Bytes;
}
