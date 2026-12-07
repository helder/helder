package helder.js.eval;

import haxe.ds.Vector;
import haxe.io.Bytes;
import haxe.io.BytesBuffer;
import helder.js.BigInts;
import helder.js.Globals;
import helder.js.Lib;
import helder.js.Shapes;
import helder.js.Sites;
import helder.js.Values;
import helder.js.eval.Def;
import helder.js.eval.Op;
import helder.js.eval.Resolve.CatchMark;
import helder.js.eval.Resolve.GlobalCache;
import helder.js.eval.Run;

// Compact binary serializer/deserializer and disk cache for compiled JS bytecode (`Code`).
//
// Format ("HLBC" v1):
//   [0..3]   magic "HLBC" (0x48, 0x4C, 0x42, 0x43)
//   [4..5]   format version (uint16 LE)
//   [6..7]   Op.COUNT compatibility guard (uint16 LE)
//   [8..11]  script kind / flags (uint32 LE)
//   [12..15] FNV-1a 32-bit integrity checksum over payload [16..end] (uint32 LE)
//   [16..]   string table (deduplicated UTF-8) + recursive Code tree (opcodes,
//            constants, nested function prototypes, lazy stubs, positions,
//            callee spans, local counts, and recorded monomorphic shape hints)
//
// Disk cache is keyed by (url, etagOrContentHash, kind) in a configurable
// directory (`setDir`, respecting `HELDER_HOME`, or disabled in memory-only mode)
// with bounded file-count and total-byte eviction.
class BytecodeCache {
	static inline var MAGIC_0 = 0x48; // 'H'
	static inline var MAGIC_1 = 0x4C; // 'L'
	static inline var MAGIC_2 = 0x42; // 'B'
	static inline var MAGIC_3 = 0x43; // 'C'
	static inline var FORMAT_VERSION = 1;
	static inline var HEADER_BYTES = 16;

	// Constant pool entry tags
	static inline var TAG_NULL = 0;
	static inline var TAG_STRING = 1;
	static inline var TAG_FLOAT = 2;
	static inline var TAG_BOOL = 3;
	static inline var TAG_UNINIT = 4;
	static inline var TAG_CODE = 5;
	static inline var TAG_GLOBAL_DECL = 6;
	static inline var TAG_EVAL_SCOPE = 7;
	static inline var TAG_CATCH_MARK = 8;
	static inline var TAG_GLOBAL_CACHE = 9;
	static inline var TAG_SITE = 10;
	static inline var TAG_TEMPLATE_OBJ = 11;
	static inline var TAG_BIGINT = 12;

	// Code flags bitmask
	static inline var CF_STRICT = 1 << 0;
	static inline var CF_NEED_ARGS = 1 << 1;
	static inline var CF_HAS_PROTO = 1 << 2;
	static inline var CF_IS_CTOR = 1 << 3;
	static inline var CF_IS_CLASS_CTOR = 1 << 4;
	static inline var CF_IS_DERIVED_CTOR = 1 << 5;
	static inline var CF_IS_ARROW = 1 << 6;
	static inline var CF_NEED_HOME = 1 << 7;
	static inline var CF_HAS_NAMES = 1 << 8;
	static inline var CF_HAS_POSITIONS = 1 << 9;
	static inline var CF_HAS_CALLEES = 1 << 10;
	static inline var CF_HAS_FUNCTIONS = 1 << 11;
	static inline var CF_IS_LAZY = 1 << 12;

	public static var maxFiles = 512;
	public static var maxBytes = 32 * 1024 * 1024;
	public static var hits(default, null) = 0;
	public static var misses(default, null) = 0;
	public static var stores(default, null) = 0;
	public static var corruptCount(default, null) = 0;

	static var dirConfigured = false;
	static var cacheDir:Null<String> = null;

	public static function resetStats():Void {
		hits = 0;
		misses = 0;
		stores = 0;
		corruptCount = 0;
	}

	// Configure disk cache directory. Pass null to disable disk caching (memory-only mode).
	public static function setDir(dir:Null<String>):Void {
		dirConfigured = true;
		cacheDir = (dir != null && dir.length > 0) ? dir : null;
	}

	public static function getDir():Null<String> {
		if (!dirConfigured) {
			dirConfigured = true;
			#if sys
			var explicit = Sys.getEnv("HELDER_BYTECODE_CACHE_DIR");
			if (explicit != null && explicit.length > 0) {
				cacheDir = explicit;
			} else {
				var home = Sys.getEnv("HELDER_HOME");
				if (home != null && home.length > 0) {
					cacheDir = home + "/cache/js-bytecode";
				}
			}
			#end
		}
		return cacheDir;
	}

	public static inline function isEnabled():Bool
		return getDir() != null;

	// Fast 64-bit (2x32) FNV-1a content hash returned as 16-char lowercase hex.
	public static function hashContent(s:String):String {
		var b = Bytes.ofString(s);
		return hashBytesHex(b);
	}

	static function hashBytesHex(b:Bytes):String {
		// Two independent 32-bit FNV-1a lanes for a 64-bit collision-resistant key
		var h1 = 0x811c9dc5;
		var h2 = 0x9e3779b9;
		var len = b.length;
		for (i in 0...len) {
			var c = b.get(i);
			h1 = (h1 ^ c) * 0x01000193;
			h2 = (h2 ^ ((c + i) & 0xFF)) * 0x01000193;
		}
		return StringTools.hex(h1, 8).toLowerCase() + StringTools.hex(h2, 8).toLowerCase();
	}

	static function fnv1a32(b:Bytes, offset:Int, length:Int):Int {
		var h = 0x811c9dc5;
		var end = offset + length;
		var i = offset;
		while (i < end) {
			h = (h ^ b.get(i)) * 0x01000193;
			i++;
		}
		return h;
	}

	static function cacheKey(url:String, etagOrHash:String, kind:Int):String {
		var raw = url + "\x00" + etagOrHash + "\x00" + kind + "\x00v" + FORMAT_VERSION + "\x00op" + Op.COUNT;
		return hashContent(raw);
	}

	// ---- Binary Serializer ----

	public static function serialize(root:Code, kind:Int = 0):Bytes {
		var strings:Array<String> = [];
		var strMap = new Map<String, Int>();
		var body = new BytesBuffer();

		inline function intern(s:Null<String>):Int {
			if (s == null) return -1;
			var idx = strMap.get(s);
			if (idx == null) {
				idx = strings.length;
				strings.push(s);
				strMap.set(s, idx);
			}
			return idx;
		}

		inline function writeUVar(buf:BytesBuffer, v:Int):Void {
			var u = v;
			while ((u & ~0x7F) != 0) {
				buf.addByte((u & 0x7F) | 0x80);
				u = u >>> 7;
			}
			buf.addByte(u & 0x7F);
		}

		inline function writeSVar(buf:BytesBuffer, v:Int):Void {
			var zz = (v << 1) ^ (v >> 31);
			writeUVar(buf, zz);
		}

		function writeCode(c:Code):Void {
			var isLazy = c.code == null && c.lazy != null;
			var flags = 0;
			if (c.strict) flags |= CF_STRICT;
			if (c.needArgs) flags |= CF_NEED_ARGS;
			if (c.hasPrototype) flags |= CF_HAS_PROTO;
			if (c.isConstructor) flags |= CF_IS_CTOR;
			if (c.isClassConstructor) flags |= CF_IS_CLASS_CTOR;
			if (c.isDerivedClassConstructor) flags |= CF_IS_DERIVED_CTOR;
			if (c.isArrow) flags |= CF_IS_ARROW;
			if (c.needHomeObject) flags |= CF_NEED_HOME;
			if (c.names != null) flags |= CF_HAS_NAMES;
			if (c.positions != null) flags |= CF_HAS_POSITIONS;
			if (c.callees != null) flags |= CF_HAS_CALLEES;
			if (c.functions != null) flags |= CF_HAS_FUNCTIONS;
			if (isLazy) flags |= CF_IS_LAZY;

			writeUVar(body, flags);
			body.addByte(c.funcKind & 0xFF);
			writeUVar(body, c.argCount);
			writeUVar(body, c.localCount);
			writeUVar(body, c.definedArgCount);
			writeUVar(body, c.maxStack);
			writeSVar(body, intern(c.name));
			writeUVar(body, c.sourceStart);
			writeUVar(body, c.sourceEnd);

			var cv = c.closureVars;
			var cvLen = cv != null ? cv.length : 0;
			writeUVar(body, cvLen);
			for (i in 0...cvLen) {
				var v = cv[i];
				var cf = (v.isLocal ? 1 : 0) | (v.isArg ? 2 : 0) | (v.isConst ? 4 : 0) | (v.isLexical ? 8 : 0);
				body.addByte(cf);
				body.addByte(v.kind & 0xFF);
				writeSVar(body, v.varIdx);
				writeSVar(body, intern(v.name));
			}

			if (isLazy) {
				var lz = c.lazy;
				writeUVar(body, lz.bodyPos);
				writeUVar(body, lz.argNames.length);
				for (an in lz.argNames) writeSVar(body, intern(an));
				body.addByte(lz.funcType & 0xFF);
				var lf = (lz.isFuncExpr ? 1 : 0)
					| (lz.hasArgumentsBinding ? 2 : 0)
					| (lz.hasThisBinding ? 4 : 0)
					| (lz.newTargetAllowed ? 8 : 0)
					| (lz.superCallAllowed ? 16 : 0)
					| (lz.superAllowed ? 32 : 0)
					| (lz.argumentsAllowed ? 64 : 0)
					| (lz.hasUseStrict ? 128 : 0);
				body.addByte(lf);
				body.addByte(lz.inModule ? 1 : 0);
				return;
			}

			// Bytecode stream
			var bc = c.code;
			var bcLen = bc != null ? bc.length : 0;
			writeUVar(body, bcLen);
			for (i in 0...bcLen) writeSVar(body, bc[i]);

			// Numeric constants (IEEE-754 exact 64-bit doubles)
			var nc = c.numConsts;
			var ncLen = nc != null ? nc.length : 0;
			writeUVar(body, ncLen);
			for (i in 0...ncLen) body.addDouble(nc[i]);

			// General constants pool
			var cs = c.consts;
			var csLen = cs != null ? cs.length : 0;
			writeUVar(body, csLen);
			for (i in 0...csLen) {
				var v:Dynamic = cs[i];
				if (v == null) {
					body.addByte(TAG_NULL);
				} else if (Lib.same(v, Run.UNINIT)) {
					body.addByte(TAG_UNINIT);
				} else if (Std.isOfType(v, String)) {
					body.addByte(TAG_STRING);
					writeUVar(body, intern(cast v));
				} else if (Std.isOfType(v, Float)) {
					body.addByte(TAG_FLOAT);
					body.addDouble((v : Float));
				} else if (Std.isOfType(v, Bool)) {
					body.addByte(TAG_BOOL);
					body.addByte((v : Bool) ? 1 : 0);
				} else if (Std.isOfType(v, Code)) {
					body.addByte(TAG_CODE);
					writeCode(cast v);
				} else if (Std.isOfType(v, GlobalDecl)) {
					var gd:GlobalDecl = cast v;
					body.addByte(TAG_GLOBAL_DECL);
					body.addByte(gd.isEval ? 1 : 0);
					writeUVar(body, gd.names.length);
					for (j in 0...gd.names.length) {
						writeSVar(body, intern(gd.names[j]));
						body.addByte(gd.kinds[j] & 0xFF);
						writeSVar(body, gd.pool[j]);
					}
				} else if (Std.isOfType(v, EvalScope)) {
					var es:EvalScope = cast v;
					body.addByte(TAG_EVAL_SCOPE);
					var ef = (es.strict ? 1 : 0)
						| (es.newTargetAllowed ? 2 : 0)
						| (es.superCallAllowed ? 4 : 0)
						| (es.superAllowed ? 8 : 0)
						| (es.argumentsAllowed ? 16 : 0)
						| (es.inWith ? 32 : 0)
						| (es.inParameters ? 64 : 0);
					body.addByte(ef);
					var en = es.names != null ? es.names.length : 0;
					writeUVar(body, en);
					for (j in 0...en) {
						writeSVar(body, intern(es.names[j]));
						body.addByte((es.isConst[j] ? 1 : 0) | (es.isLexical[j] ? 2 : 0));
						body.addByte(es.kinds[j] & 0xFF);
						writeSVar(body, es.sources[j]);
					}
				} else if (Std.isOfType(v, CatchMark)) {
					body.addByte(TAG_CATCH_MARK);
					writeUVar(body, (cast v : CatchMark).pos);
				} else if (Std.isOfType(v, GlobalCache)) {
					body.addByte(TAG_GLOBAL_CACHE);
					writeUVar(body, intern((cast v : GlobalCache).name));
				} else if (Std.isOfType(v, Sites.Site)) {
					var st:Sites.Site = cast v;
					body.addByte(TAG_SITE);
					writeUVar(body, intern(st.key));
					// Optional recorded monomorphic shape/property-name hint
					var s = st.ownShape;
					if (s != null && s != Shapes.none && !s.dict && s.plain && s.root == Shapes.object && s.keys.length > 0 && s.keys.length <= 16) {
						body.addByte(s.keys.length);
						writeUVar(body, st.ownSlot);
						for (k in s.keys) writeSVar(body, intern(k));
					} else {
						body.addByte(0);
					}
				} else if (Std.isOfType(v, JsBigInt)) {
					var bi:JsBigInt = cast v;
					body.addByte(TAG_BIGINT);
					body.addInt32(bi.value.low);
					body.addInt32(bi.value.high);
				} else if (Std.isOfType(v, JsArray)) {
					// Tagged template object (from Globals.templateObject — frozen array with own "raw" array)
					var arr:JsArray = cast v;
					var rawObj = arr.getOwn("raw");
					var rawArr:JsArray = Std.isOfType(rawObj, JsArray) ? cast rawObj : null;
					var len = Std.int(arr.length);
					var rawLen = rawArr != null ? Std.int(rawArr.length) : 0;
					body.addByte(TAG_TEMPLATE_OBJ);
					writeUVar(body, len);
					for (j in 0...len) {
						var item = Lib.get(arr, j);
						if (Std.isOfType(item, String)) {
							body.addByte(1);
							writeUVar(body, intern(cast item));
						} else {
							body.addByte(0); // undefined (invalid escape sequence in tagged template)
						}
						var rItem = rawArr != null && j < rawLen ? Lib.get(rawArr, j) : "";
						writeUVar(body, intern(Std.isOfType(rItem, String) ? cast rItem : ""));
					}
				} else {
					body.addByte(TAG_NULL);
				}
			}

			if (c.names != null) {
				writeUVar(body, c.names.length);
				for (nm in c.names) writeSVar(body, intern(nm));
			}

			if (c.positions != null) {
				var p = c.positions;
				var pairs = p.length >> 1;
				writeUVar(body, pairs);
				var prevPc = 0;
				var prevOff = 0;
				for (i in 0...pairs) {
					var pPc = p[i << 1];
					var pOff = p[(i << 1) + 1];
					writeSVar(body, pPc - prevPc);
					writeSVar(body, pOff - prevOff);
					prevPc = pPc;
					prevOff = pOff;
				}
			}

			if (c.callees != null) {
				var cal = c.callees;
				writeUVar(body, cal.length);
				for (i in 0...cal.length) writeUVar(body, cal[i]);
			}

			if (c.functions != null) {
				var fKeys:Array<String> = [];
				var fVals:Array<Int> = [];
				for (fk => fv in c.functions) {
					fKeys.push(fk);
					fVals.push(fv);
				}
				writeUVar(body, fKeys.length);
				for (i in 0...fKeys.length) {
					writeUVar(body, intern(fKeys[i]));
					writeUVar(body, fVals[i]);
				}
			}
		}

		writeCode(root);
		var bodyBytes = body.getBytes();

		// Build payload: [stringTable][bodyBytes]
		var payloadBuf = new BytesBuffer();
		writeUVar(payloadBuf, strings.length);
		for (s in strings) {
			var sb = Bytes.ofString(s);
			writeUVar(payloadBuf, sb.length);
			payloadBuf.addBytes(sb, 0, sb.length);
		}
		payloadBuf.addBytes(bodyBytes, 0, bodyBytes.length);
		var payload = payloadBuf.getBytes();

		var checksum = fnv1a32(payload, 0, payload.length);
		var out = Bytes.alloc(HEADER_BYTES + payload.length);
		out.set(0, MAGIC_0);
		out.set(1, MAGIC_1);
		out.set(2, MAGIC_2);
		out.set(3, MAGIC_3);
		out.setUInt16(4, FORMAT_VERSION);
		out.setUInt16(6, Op.COUNT);
		out.setInt32(8, kind);
		out.setInt32(12, checksum);
		out.blit(HEADER_BYTES, payload, 0, payload.length);
		return out;
	}

	// ---- Binary Deserializer ----

	public static function deserialize(bytes:Bytes, src:String, ?url:String, expectedKind:Int = -1):Null<Code> {
		if (bytes == null || bytes.length < HEADER_BYTES) return null;
		if (bytes.get(0) != MAGIC_0 || bytes.get(1) != MAGIC_1 || bytes.get(2) != MAGIC_2 || bytes.get(3) != MAGIC_3) return null;
		if (bytes.getUInt16(4) != FORMAT_VERSION) return null;
		if (bytes.getUInt16(6) != Op.COUNT) return null;
		var kind = bytes.getInt32(8);
		if (expectedKind >= 0 && kind != expectedKind) return null;
		var expectedChecksum = bytes.getInt32(12);
		var actualChecksum = fnv1a32(bytes, HEADER_BYTES, bytes.length - HEADER_BYTES);
		if (actualChecksum != expectedChecksum) return null;

		var pos = HEADER_BYTES;
		var end = bytes.length;
		var bad = false;

		function readByte():Int {
			if (pos >= end) {
				bad = true;
				return 0;
			}
			return bytes.get(pos++);
		}

		function readUVar():Int {
			var res = 0;
			var shift = 0;
			while (true) {
				if (pos >= end || shift > 28) {
					bad = true;
					return 0;
				}
				var b = bytes.get(pos++);
				res |= (b & 0x7F) << shift;
				if ((b & 0x80) == 0) break;
				shift += 7;
			}
			return res;
		}

		inline function readSVar():Int {
			var u = readUVar();
			return (u >>> 1) ^ -(u & 1);
		}

		function readDouble():Float {
			if (pos + 8 > end) {
				bad = true;
				return 0.0;
			}
			var v = bytes.getDouble(pos);
			pos += 8;
			return v;
		}

		function readInt32():Int {
			if (pos + 4 > end) {
				bad = true;
				return 0;
			}
			var v = bytes.getInt32(pos);
			pos += 4;
			return v;
		}

		// Read string table
		var strCount = readUVar();
		if (bad || strCount < 0 || strCount > 262144) return null;
		var strings = new Vector<String>(strCount);
		for (i in 0...strCount) {
			var slen = readUVar();
			if (bad || slen < 0 || pos + slen > end) return null;
			strings[i] = bytes.getString(pos, slen);
			pos += slen;
		}

		function getStr(idx:Int):Null<String> {
			if (idx < 0) return null;
			if (idx >= strCount) {
				bad = true;
				return null;
			}
			return strings[idx];
		}

		var text = new Source(src, url);
		var gcLocal = new Map<String, GlobalCache>();
		inline function getGlobalCache(name:String):GlobalCache {
			var gc = gcLocal.get(name);
			if (gc == null) {
				gc = new GlobalCache(name);
				gcLocal.set(name, gc);
			}
			return gc;
		}

		function readCode():Null<Code> {
			var flags = readUVar();
			if (bad) return null;
			var c = new Code();
			c.strict = (flags & CF_STRICT) != 0;
			c.needArgs = (flags & CF_NEED_ARGS) != 0;
			c.hasPrototype = (flags & CF_HAS_PROTO) != 0;
			c.isConstructor = (flags & CF_IS_CTOR) != 0;
			c.isClassConstructor = (flags & CF_IS_CLASS_CTOR) != 0;
			c.isDerivedClassConstructor = (flags & CF_IS_DERIVED_CTOR) != 0;
			c.isArrow = (flags & CF_IS_ARROW) != 0;
			c.needHomeObject = (flags & CF_NEED_HOME) != 0;
			c.funcKind = readByte();
			c.argCount = readUVar();
			c.localCount = readUVar();
			c.definedArgCount = readUVar();
			c.maxStack = readUVar();
			c.name = getStr(readSVar());
			c.sourceStart = readUVar();
			c.sourceEnd = readUVar();
			c.url = url;
			c.text = text;

			var cvLen = readUVar();
			if (bad || cvLen < 0 || cvLen > 65536) {
				bad = true;
				return null;
			}
			var cvs:Array<ClosureVar> = [];
			for (i in 0...cvLen) {
				var cf = readByte();
				var ck = readByte();
				var vi = readSVar();
				var vn = getStr(readSVar());
				if (bad) return null;
				cvs.push(new ClosureVar((cf & 1) != 0, (cf & 2) != 0, vi, vn, (cf & 4) != 0, (cf & 8) != 0, ck));
			}
			c.closureVars = cvs;

			if ((flags & CF_IS_LAZY) != 0) {
				var bodyPos = readUVar();
				var anLen = readUVar();
				if (bad || anLen < 0 || anLen > 4096) {
					bad = true;
					return null;
				}
				var argNames:Array<String> = [];
				for (i in 0...anLen) argNames.push(getStr(readSVar()));
				var funcType = readByte();
				var lf = readByte();
				var inMod = readByte() != 0;
				if (bad) return null;
				c.code = null;
				c.consts = new Vector<Dynamic>(0);
				c.numConsts = new Vector<Float>(0);
				c.lazy = new LazyFunc(
					bodyPos,
					argNames,
					funcType,
					(lf & 1) != 0,
					(lf & 2) != 0,
					(lf & 4) != 0,
					(lf & 8) != 0,
					(lf & 16) != 0,
					(lf & 32) != 0,
					(lf & 64) != 0,
					(lf & 128) != 0,
					inMod
				);
				return c;
			}

			// Bytecode stream
			var bcLen = readUVar();
			if (bad || bcLen < 0 || bcLen > 1048576) {
				bad = true;
				return null;
			}
			var bc = new Vector<Int>(bcLen);
			for (i in 0...bcLen) bc[i] = readSVar();
			if (bad) return null;
			c.code = bc;

			// Numeric constants
			var ncLen = readUVar();
			if (bad || ncLen < 0 || ncLen > 262144) {
				bad = true;
				return null;
			}
			var nc = new Vector<Float>(ncLen);
			for (i in 0...ncLen) nc[i] = readDouble();
			if (bad) return null;
			c.numConsts = nc;

			// General constants pool
			var csLen = readUVar();
			if (bad || csLen < 0 || csLen > 262144) {
				bad = true;
				return null;
			}
			var cs = new Vector<Dynamic>(csLen);
			for (i in 0...csLen) {
				var tag = readByte();
				if (bad) return null;
				switch tag {
					case TAG_NULL:
						cs[i] = null;
					case TAG_UNINIT:
						cs[i] = Run.UNINIT;
					case TAG_STRING:
						cs[i] = getStr(readUVar());
					case TAG_FLOAT:
						cs[i] = (readDouble() : Dynamic);
					case TAG_BOOL:
						cs[i] = readByte() != 0;
					case TAG_CODE:
						var sub = readCode();
						if (sub == null) {
							bad = true;
							return null;
						}
						cs[i] = sub;
					case TAG_GLOBAL_DECL:
						var isEval = readByte() != 0;
						var gn = readUVar();
						if (bad || gn < 0 || gn > 65536) {
							bad = true;
							return null;
						}
						var gNames:Array<String> = [];
						var gKinds:Array<Int> = [];
						var gPool:Array<Int> = [];
						for (j in 0...gn) {
							gNames.push(getStr(readSVar()));
							gKinds.push(readByte());
							gPool.push(readSVar());
						}
						cs[i] = new GlobalDecl(gNames, gKinds, gPool, isEval);
					case TAG_EVAL_SCOPE:
						var ef = readByte();
						var en = readUVar();
						if (bad || en < 0 || en > 65536) {
							bad = true;
							return null;
						}
						var es = new EvalScope();
						es.strict = (ef & 1) != 0;
						es.newTargetAllowed = (ef & 2) != 0;
						es.superCallAllowed = (ef & 4) != 0;
						es.superAllowed = (ef & 8) != 0;
						es.argumentsAllowed = (ef & 16) != 0;
						es.inWith = (ef & 32) != 0;
						es.inParameters = (ef & 64) != 0;
						es.names = [];
						es.isConst = [];
						es.isLexical = [];
						es.kinds = [];
						es.sources = [];
						for (j in 0...en) {
							es.names.push(getStr(readSVar()));
							var vf = readByte();
							es.isConst.push((vf & 1) != 0);
							es.isLexical.push((vf & 2) != 0);
							es.kinds.push(readByte());
							es.sources.push(readSVar());
						}
						cs[i] = es;
					case TAG_CATCH_MARK:
						cs[i] = new CatchMark(readUVar());
					case TAG_GLOBAL_CACHE:
						var name = getStr(readUVar());
						if (bad || name == null) return null;
						cs[i] = getGlobalCache(name);
					case TAG_SITE:
						var key = getStr(readUVar());
						var hintLen = readByte();
						if (bad || key == null) return null;
						var st = new Sites.Site(key);
						if (hintLen > 0) {
							var hintSlot = readUVar();
							var sh = Shapes.object;
							var ok = true;
							for (h in 0...hintLen) {
								var hk = getStr(readSVar());
								if (bad || hk == null) {
									ok = false;
									break;
								}
								sh = sh.with(hk, 0, Shapes.KEYS, false);
								if (sh == null) {
									ok = false;
									break;
								}
							}
							if (ok && sh != null && hintSlot >= 0 && hintSlot < sh.size()) {
								st.ownShape = sh;
								st.ownSlot = hintSlot;
								if (hintSlot >= JsObject.INLINE) {
									st.shape = sh;
									st.slot = hintSlot - JsObject.INLINE;
								}
							}
						}
						cs[i] = st;
					case TAG_BIGINT:
						var lo = readInt32();
						var hi = readInt32();
						if (bad) return null;
						cs[i] = new JsBigInt(haxe.Int64.make(hi, lo));
					case TAG_TEMPLATE_OBJ:
						var tLen = readUVar();
						if (bad || tLen < 0 || tLen > 65536) {
							bad = true;
							return null;
						}
						var cooked:Array<Dynamic> = [];
						var raws:Array<Dynamic> = [];
						for (j in 0...tLen) {
							var hasCooked = readByte() != 0;
							if (hasCooked) cooked.push(getStr(readUVar())) else cooked.push(Lib.undef());
							raws.push(getStr(readUVar()));
						}
						cs[i] = Globals.templateObject(cooked, raws);
					case _:
						bad = true;
						return null;
				}
			}
			if (bad) return null;
			c.consts = cs;

			if ((flags & CF_HAS_NAMES) != 0) {
				var nLen = readUVar();
				if (bad || nLen < 0 || nLen > 65536) {
					bad = true;
					return null;
				}
				var nms:Array<String> = [];
				for (i in 0...nLen) nms.push(getStr(readSVar()));
				c.names = nms;
			}

			if ((flags & CF_HAS_POSITIONS) != 0) {
				var pairs = readUVar();
				if (bad || pairs < 0 || pairs > 262144) {
					bad = true;
					return null;
				}
				var p = new Vector<Int>(pairs << 1);
				var prevPc = 0;
				var prevOff = 0;
				for (i in 0...pairs) {
					prevPc += readSVar();
					prevOff += readSVar();
					p[i << 1] = prevPc;
					p[(i << 1) + 1] = prevOff;
				}
				c.positions = p;
			}

			if ((flags & CF_HAS_CALLEES) != 0) {
				var calLen = readUVar();
				if (bad || calLen < 0 || calLen > 262144) {
					bad = true;
					return null;
				}
				var cal = new Vector<Int>(calLen);
				for (i in 0...calLen) cal[i] = readUVar();
				c.callees = cal;
			}

			if ((flags & CF_HAS_FUNCTIONS) != 0) {
				var fnLen = readUVar();
				if (bad || fnLen < 0 || fnLen > 65536) {
					bad = true;
					return null;
				}
				var fns = new Map<String, Int>();
				for (i in 0...fnLen) {
					var fk = getStr(readUVar());
					var fv = readUVar();
					if (bad || fk == null) return null;
					fns.set(fk, fv);
				}
				c.functions = fns;
			}

			return bad ? null : c;
		}

		var root = readCode();
		if (bad || root == null || pos != end) return null;
		return root;
	}

	// ---- Disk Cache Operations ----

	public static function lookup(url:String, etagOrHash:String, src:String, kind:Int = 0):Null<Code> {
		#if sys
		var dir = getDir();
		if (dir == null || url == null || url.length == 0 || etagOrHash == null || etagOrHash.length == 0) {
			misses++;
			return null;
		}
		var path = dir + "/" + cacheKey(url, etagOrHash, kind) + ".hlbc";
		try {
			if (!sys.FileSystem.exists(path)) {
				misses++;
				return null;
			}
			var bytes = sys.io.File.getBytes(path);
			var code = deserialize(bytes, src, url, kind);
			if (code == null) {
				corruptCount++;
				misses++;
				try sys.FileSystem.deleteFile(path) catch (_:Dynamic) {}
				return null;
			}
			hits++;
			return code;
		} catch (_:Dynamic) {
			corruptCount++;
			misses++;
			try if (sys.FileSystem.exists(path)) sys.FileSystem.deleteFile(path) catch (_:Dynamic) {}
			return null;
		}
		#else
		misses++;
		return null;
		#end
	}

	public static function store(url:String, etagOrHash:String, code:Code, kind:Int = 0):Bool {
		#if sys
		var dir = getDir();
		if (dir == null || code == null || url == null || url.length == 0 || etagOrHash == null || etagOrHash.length == 0) return false;
		try {
			if (!sys.FileSystem.exists(dir)) sys.FileSystem.createDirectory(dir);
			var bytes = serialize(code, kind);
			var key = cacheKey(url, etagOrHash, kind);
			var tmp = dir + "/" + key + ".tmp";
			var dst = dir + "/" + key + ".hlbc";
			sys.io.File.saveBytes(tmp, bytes);
			sys.FileSystem.rename(tmp, dst);
			stores++;
			if (stores % 16 == 0 || maxFiles < 16) enforceBounds(dir);
			return true;
		} catch (_:Dynamic) {
			return false;
		}
		#else
		return false;
		#end
	}

	public static function clear():Void {
		#if sys
		var dir = getDir();
		if (dir == null) return;
		try {
			if (!sys.FileSystem.exists(dir)) return;
			for (entry in sys.FileSystem.readDirectory(dir)) {
				if (StringTools.endsWith(entry, ".hlbc") || StringTools.endsWith(entry, ".tmp")) {
					try sys.FileSystem.deleteFile(dir + "/" + entry) catch (_:Dynamic) {}
				}
			}
		} catch (_:Dynamic) {}
		#end
	}

	#if sys
	static function enforceBounds(dir:String):Void {
		try {
			var entries:Array<{path:String, size:Int, mtime:Float}> = [];
			var totalBytes = 0;
			for (name in sys.FileSystem.readDirectory(dir)) {
				if (!StringTools.endsWith(name, ".hlbc")) continue;
				var p = dir + "/" + name;
				var st = sys.FileSystem.stat(p);
				entries.push({path: p, size: st.size, mtime: st.mtime.getTime()});
				totalBytes += st.size;
			}
			if (entries.length <= maxFiles && totalBytes <= maxBytes) return;
			entries.sort((a, b) -> a.mtime < b.mtime ? -1 : (a.mtime > b.mtime ? 1 : 0));
			var count = entries.length;
			var i = 0;
			while (i < entries.length && (count > maxFiles || totalBytes > maxBytes)) {
				try {
					sys.FileSystem.deleteFile(entries[i].path);
					totalBytes -= entries[i].size;
					count--;
				} catch (_:Dynamic) {}
				i++;
			}
		} catch (_:Dynamic) {}
	}
	#end
}
