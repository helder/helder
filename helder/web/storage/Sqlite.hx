package helder.web.storage;

import haxe.Int64;
import haxe.io.Bytes;
#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
import hxmc.unsafe.*;
#end

class SqliteError extends haxe.Exception {
	public final code:Int;

	public function new(code:Int, message:String) {
		super(message);
		this.code = code;
	}
}

// Minimal FFI / dlopen wrapper over system libsqlite3.
// - macOS / iOS: /usr/lib/libsqlite3.dylib (fallback libsqlite3.dylib)
// - Linux / Android: libsqlite3.so.0 (fallback libsqlite3.so)
// - Windows: winsqlite3.dll (fallback sqlite3.dll)
// Stubs gracefully on WASM / non-hxmc targets with available() == false.
#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
@:hxmc.unsafe(gc)
#end
class Sqlite {
	public static inline var SQLITE_OK = 0;
	public static inline var SQLITE_ERROR = 1;
	public static inline var SQLITE_BUSY = 5;
	public static inline var SQLITE_LOCKED = 6;
	public static inline var SQLITE_CONSTRAINT = 19;
	public static inline var SQLITE_ROW = 100;
	public static inline var SQLITE_DONE = 101;

	public static inline var SQLITE_INTEGER = 1;
	public static inline var SQLITE_FLOAT = 2;
	public static inline var SQLITE_TEXT = 3;
	public static inline var SQLITE_BLOB = 4;
	public static inline var SQLITE_NULL = 5;

	public static inline var SQLITE_OPEN_READONLY = 1;
	public static inline var SQLITE_OPEN_READWRITE = 2;
	public static inline var SQLITE_OPEN_CREATE = 4;
	public static inline var SQLITE_OPEN_FULLMUTEX = 0x00010000;

	#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
	static var state = 0; // 0 = unchecked, 1 = loaded, -1 = unavailable

	public static function available():Bool {
		if (state == 0) {
			var os = hxmc.Platform.os();
			if (os == 2) {
				state = (SqliteLib.load("winsqlite3.dll") == null || SqliteLib.load("sqlite3.dll") == null) ? 1 : -1;
			} else if (os == 1) {
				state = (SqliteLib.load("/usr/lib/libsqlite3.dylib") == null || SqliteLib.load("libsqlite3.dylib") == null) ? 1 : -1;
			} else if (os == 0) {
				state = (SqliteLib.load("libsqlite3.so.0") == null || SqliteLib.load("libsqlite3.so") == null) ? 1 : -1;
			} else {
				state = -1;
			}
		}
		return state > 0;
	}

	public static function open(path:String, flags:Int = 6):SqliteDb {
		if (!available()) throw new SqliteError(SQLITE_ERROR, "libsqlite3 is not available on this system");
		var handle:Ptr = Ptr.nil();
		var rc = Arena.scopedValue(a -> {
			var ppDb = a.alloc(8, 8);
			Mem.setPtr(ppDb, 0, Ptr.nil());
			var r = SqliteLib.sqlite3_open_v2(a.cstring(path), ppDb, flags, Ptr.nil());
			handle = Mem.getPtr(ppDb, 0);
			r;
		});
		if (rc != SQLITE_OK) {
			var msg = handle.isNull() ? 'sqlite3_open_v2 failed ($rc)' : readErrmsg(handle);
			if (!handle.isNull()) SqliteLib.sqlite3_close_v2(handle);
			throw new SqliteError(rc, msg);
		}
		return new SqliteDb(handle);
	}

	@:allow(helder.web.storage)
	static function readErrmsg(db:Ptr):String {
		if (db.isNull()) return "SQLite database is closed";
		var s = SqliteLib.sqlite3_errmsg(db);
		return (cast s : Ptr).isNull() ? "SQLite error" : s.toString();
	}
	#else
	public static function available():Bool
		return false;

	public static function open(path:String, flags:Int = 6):SqliteDb
		throw new SqliteError(SQLITE_ERROR, "libsqlite3 is not available on this target");
	#end
}

#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
@:hxmc.unsafe(gc)
class SqliteDb {
	@:allow(helder.web.storage)
	var handle:Ptr;

	@:allow(helder.web.storage)
	function new(handle:Ptr) {
		this.handle = handle;
	}

	public function isClosed():Bool
		return handle.isNull();

	public function exec(sql:String):Void {
		if (handle.isNull()) throw new SqliteError(Sqlite.SQLITE_ERROR, "SQLite database is closed");
		var rc = Arena.scopedValue(a -> SqliteLib.sqlite3_exec(handle, a.cstring(sql), Ptr.nil(), Ptr.nil(), Ptr.nil()));
		if (rc != Sqlite.SQLITE_OK) throw new SqliteError(rc, Sqlite.readErrmsg(handle));
	}

	public function prepare(sql:String):SqliteStmt {
		if (handle.isNull()) throw new SqliteError(Sqlite.SQLITE_ERROR, "SQLite database is closed");
		var stmt:Ptr = Ptr.nil();
		var sqlBytes = Bytes.ofString(sql);
		var rc = Arena.scopedValue(a -> {
			var pSql = a.alloc(sqlBytes.length + 1, 1);
			if (sqlBytes.length > 0) LibC.memcpy(pSql, BytesPtr.of(sqlBytes, 0, sqlBytes.length), (sqlBytes.length : hxmc.I64));
			Mem.setI8(pSql, sqlBytes.length, 0);
			var ppStmt = a.alloc(8, 8);
			Mem.setPtr(ppStmt, 0, Ptr.nil());
			var r = SqliteLib.sqlite3_prepare_v2(handle, pSql, sqlBytes.length, ppStmt, Ptr.nil());
			stmt = Mem.getPtr(ppStmt, 0);
			r;
		});
		if (rc != Sqlite.SQLITE_OK) throw new SqliteError(rc, Sqlite.readErrmsg(handle));
		return new SqliteStmt(this, stmt);
	}

	public function changes():Int {
		if (handle.isNull()) return 0;
		return SqliteLib.sqlite3_changes(handle);
	}

	public function errmsg():String
		return Sqlite.readErrmsg(handle);

	public function close():Void {
		if (handle.isNull()) return;
		var h = handle;
		handle = Ptr.nil();
		SqliteLib.sqlite3_close_v2(h);
	}
}

@:hxmc.unsafe(gc)
class SqliteStmt {
	final db:SqliteDb;
	var handle:Ptr;

	@:allow(helder.web.storage)
	function new(db:SqliteDb, handle:Ptr) {
		this.db = db;
		this.handle = handle;
	}

	inline function check(rc:Int):Void {
		if (rc != Sqlite.SQLITE_OK) throw new SqliteError(rc, db.errmsg());
	}

	public function bindNull(index:Int):Void {
		if (handle.isNull()) throw new SqliteError(Sqlite.SQLITE_ERROR, "SQLite statement is finalized");
		check(SqliteLib.sqlite3_bind_null(handle, index));
	}

	public function bindInt(index:Int, value:Int):Void {
		bindInt64(index, Int64.ofInt(value));
	}

	public function bindInt64(index:Int, value:Int64):Void {
		if (handle.isNull()) throw new SqliteError(Sqlite.SQLITE_ERROR, "SQLite statement is finalized");
		check(SqliteLib.sqlite3_bind_int64(handle, index, value));
	}

	public function bindText(index:Int, value:String):Void {
		if (handle.isNull()) throw new SqliteError(Sqlite.SQLITE_ERROR, "SQLite statement is finalized");
		var b = Bytes.ofString(value);
		var rc = Arena.scopedValue(a -> {
			var p = a.alloc(b.length > 0 ? b.length : 1, 1);
			if (b.length > 0) LibC.memcpy(p, BytesPtr.of(b, 0, b.length), (b.length : hxmc.I64));
			SqliteLib.sqlite3_bind_text(handle, index, p, b.length, Ptr.ofI64(-1)); // SQLITE_TRANSIENT
		});
		check(rc);
	}

	public function bindBlob(index:Int, value:Bytes):Void {
		if (handle.isNull()) throw new SqliteError(Sqlite.SQLITE_ERROR, "SQLite statement is finalized");
		var rc = Arena.scopedValue(a -> {
			// Pass a non-null pointer even for 0-length blobs so SQLite binds X'' instead of NULL.
			var p = a.alloc(value.length > 0 ? value.length : 1, 1);
			if (value.length > 0) LibC.memcpy(p, BytesPtr.of(value, 0, value.length), (value.length : hxmc.I64));
			SqliteLib.sqlite3_bind_blob(handle, index, p, value.length, Ptr.ofI64(-1)); // SQLITE_TRANSIENT
		});
		check(rc);
	}

	public function step():Int {
		if (handle.isNull()) throw new SqliteError(Sqlite.SQLITE_ERROR, "SQLite statement is finalized");
		var rc = SqliteLib.sqlite3_step(handle);
		if (rc != Sqlite.SQLITE_ROW && rc != Sqlite.SQLITE_DONE) throw new SqliteError(rc, db.errmsg());
		return rc;
	}

	public function reset():Void {
		if (handle.isNull()) return;
		SqliteLib.sqlite3_reset(handle);
	}

	public function finalize():Void {
		if (handle.isNull()) return;
		var h = handle;
		handle = Ptr.nil();
		SqliteLib.sqlite3_finalize(h);
	}

	public function columnType(col:Int):Int {
		if (handle.isNull()) return Sqlite.SQLITE_NULL;
		return SqliteLib.sqlite3_column_type(handle, col);
	}

	public function columnInt(col:Int):Int
		return Int64.toInt(columnInt64(col));

	public function columnInt64(col:Int):Int64 {
		if (handle.isNull()) return Int64.ofInt(0);
		return SqliteLib.sqlite3_column_int64(handle, col);
	}

	public function columnBytes(col:Int):Int {
		if (handle.isNull()) return 0;
		return SqliteLib.sqlite3_column_bytes(handle, col);
	}

	public function columnText(col:Int):Null<String> {
		if (handle.isNull() || columnType(col) == Sqlite.SQLITE_NULL) return null;
		var p = SqliteLib.sqlite3_column_text(handle, col);
		var n = SqliteLib.sqlite3_column_bytes(handle, col);
		if (p.isNull() || n <= 0) return "";
		var out = Bytes.alloc(n);
		BytesPtr.copyIn(out, 0, p, n);
		return out.toString();
	}

	public function columnBlob(col:Int):Null<Bytes> {
		if (handle.isNull() || columnType(col) == Sqlite.SQLITE_NULL) return null;
		var p = SqliteLib.sqlite3_column_blob(handle, col);
		var n = SqliteLib.sqlite3_column_bytes(handle, col);
		if (n <= 0 || p.isNull()) return Bytes.alloc(0);
		var out = Bytes.alloc(n);
		BytesPtr.copyIn(out, 0, p, n);
		return out;
	}
}

#if (hxmc.target == "windows-x86_64" || hxmc.target == "windows-arm64")
@:build(helder.app.os.Dl.build(true))
#else
@:build(helder.app.os.Dl.build(false))
#end
@:hxmc.unsafe(gc)
private class SqliteLib {
	static function sqlite3_open_v2(filename:Ptr, ppDb:Ptr, flags:Int, zVfs:Ptr):Int;
	static function sqlite3_close_v2(db:Ptr):Int;
	static function sqlite3_exec(db:Ptr, sql:Ptr, cb:Ptr, arg:Ptr, errmsg:Ptr):Int;
	static function sqlite3_prepare_v2(db:Ptr, zSql:Ptr, nByte:Int, ppStmt:Ptr, pzTail:Ptr):Int;
	static function sqlite3_step(stmt:Ptr):Int;
	static function sqlite3_reset(stmt:Ptr):Int;
	static function sqlite3_finalize(stmt:Ptr):Int;
	static function sqlite3_bind_null(stmt:Ptr, index:Int):Int;
	static function sqlite3_bind_int64(stmt:Ptr, index:Int, value:hxmc.I64):Int;
	static function sqlite3_bind_text(stmt:Ptr, index:Int, value:Ptr, n:Int, dtor:Ptr):Int;
	static function sqlite3_bind_blob(stmt:Ptr, index:Int, value:Ptr, n:Int, dtor:Ptr):Int;
	static function sqlite3_column_type(stmt:Ptr, col:Int):Int;
	static function sqlite3_column_int64(stmt:Ptr, col:Int):hxmc.I64;
	static function sqlite3_column_text(stmt:Ptr, col:Int):Ptr;
	static function sqlite3_column_blob(stmt:Ptr, col:Int):Ptr;
	static function sqlite3_column_bytes(stmt:Ptr, col:Int):Int;
	static function sqlite3_changes(db:Ptr):Int;
	static function sqlite3_errmsg(db:Ptr):CString;
}
#else
class SqliteDb {
	public function isClosed():Bool return true;
	public function exec(sql:String):Void throw new SqliteError(Sqlite.SQLITE_ERROR, "SQLite unavailable");
	public function prepare(sql:String):SqliteStmt throw new SqliteError(Sqlite.SQLITE_ERROR, "SQLite unavailable");
	public function changes():Int return 0;
	public function errmsg():String return "SQLite unavailable";
	public function close():Void {}
}

class SqliteStmt {
	public function bindNull(index:Int):Void {}
	public function bindInt(index:Int, value:Int):Void {}
	public function bindInt64(index:Int, value:Int64):Void {}
	public function bindText(index:Int, value:String):Void {}
	public function bindBlob(index:Int, value:Bytes):Void {}
	public function step():Int return Sqlite.SQLITE_DONE;
	public function reset():Void {}
	public function finalize():Void {}
	public function columnType(col:Int):Int return Sqlite.SQLITE_NULL;
	public function columnInt(col:Int):Int return 0;
	public function columnInt64(col:Int):Int64 return Int64.ofInt(0);
	public function columnBytes(col:Int):Int return 0;
	public function columnText(col:Int):Null<String> return null;
	public function columnBlob(col:Int):Null<Bytes> return null;
}
#end
