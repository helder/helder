package helder.web;

import haxe.Exception;
import haxe.ds.IntMap;
import haxe.ds.ObjectMap;
import haxe.ds.StringMap;
import haxe.io.Bytes;
import helder.core.async.Loop;
import helder.core.jobs.Jobs;
import helder.core.jobs.Wire;
import hxmc.Buffer;
import hxmc.unsafe.IoBuffer;
import hxmc.unsafe.Mem;
import hxmc.unsafe.Ptr;

// The kind of script a Worker evaluates (HTML 10.2.5 WorkerType).
enum abstract WorkerType(String) from String to String {
	var Classic = "classic";
	var Module = "module";
}

// Options passed to Worker.spawn or new Worker(url, options).
typedef WorkerOptions = {
	var ?type:WorkerType;
	var ?name:String;
	var ?credentials:String;
}

// Thrown when a value cannot be structured-cloned or transferred across a worker boundary.
class DataCloneError extends Exception {
	public final name = "DataCloneError";

	public function new(message:String) {
		super(message);
	}
}

// A message delivered across a Worker boundary (HTML MessageEvent shape).
class WorkerMessageEvent {
	public final type:String;
	public final data:Dynamic;
	public final origin:String;
	public final lastEventId:String;
	public final ports:Array<Dynamic>;

	public function new(type:String, data:Dynamic, origin = "", lastEventId = "", ?ports:Array<Dynamic>) {
		this.type = type;
		this.data = data;
		this.origin = origin;
		this.lastEventId = lastEventId;
		this.ports = ports ?? [];
	}
}

// An uncaught error propagated from a Worker to its parent (HTML ErrorEvent shape).
class WorkerErrorEvent {
	public final type = "error";
	public final message:String;
	public final filename:String;
	public final lineno:Int;
	public final colno:Int;
	public final error:Dynamic;
	public var defaultPrevented(default, null) = false;

	public function new(message:String, filename = "", lineno = 0, colno = 0, ?error:Dynamic) {
		this.message = message;
		this.filename = filename;
		this.lineno = lineno;
		this.colno = colno;
		this.error = error;
	}

	public function preventDefault():Void
		defaultPrevented = true;
}

// The worker-side messaging and lifecycle scope (HTML DedicatedWorkerGlobalScope shape).
@:allow(helder.web.Worker)
class WorkerGlobalScope {
	public final id:Int;
	public final name:String;
	public var closed(get, never):Bool;

	public var onmessage:Null<WorkerMessageEvent->Void> = null;
	public var onerror:Null<WorkerErrorEvent->Void> = null;
	public var onmessageerror:Null<WorkerMessageEvent->Void> = null;

	final owner:Worker;
	final listeners:Map<String, Array<Dynamic->Void>> = [];

	function new(owner:Worker) {
		this.owner = owner;
		this.id = owner.id;
		this.name = owner.name;
	}

	function get_closed():Bool
		return owner.isClosed();

	public function postMessage(data:Dynamic, ?transfer:Array<Dynamic>):Void
		owner.postFromWorker(data, transfer);

	public function close():Void
		owner.closeFromWorker();

	public function addEventListener(type:String, listener:Dynamic->Void):Void
		WorkerEvents.add(listeners, type, listener);

	public function removeEventListener(type:String, listener:Dynamic->Void):Void
		WorkerEvents.remove(listeners, type, listener);

	function dispatchMessage(e:WorkerMessageEvent):Void {
		if (e.type == "message") {
			var h = onmessage;
			if (h != null) h(e);
		} else if (e.type == "messageerror") {
			var h = onmessageerror;
			if (h != null) h(e);
		}
		WorkerEvents.fire(listeners, e.type, e);
	}

	function dispatchError(e:WorkerErrorEvent):Void {
		var h = onerror;
		if (h != null) h(e);
		WorkerEvents.fire(listeners, "error", e);
	}
}

// Web-shaped dedicated Worker over helder.core.jobs: runs its entry and message
// handlers on the jobs thread pool (or on the caller's Loop when Jobs.workers == 0
// or on wasm32-wasi), cloning values across the boundary via Wire (and moving
// transferred hxmc.Buffers). Each worker has a unique numeric id and a name.
@:typescript
@:allow(helder.web.WorkerGlobalScope)
@:access(helder.core.jobs.Jobs)
class Worker {
	static var idSeq = 0;
	static final liveWorkers:Array<Worker> = [];
	#if target.threaded
	static final registryLock = new sys.thread.Mutex();
	#end

	// Unique worker identifier (shared with script workers for Target discovery).
	@:noCompletion public static function nextId():Int {
		#if target.threaded
		registryLock.acquire();
		#end
		var id = ++idSeq;
		#if target.threaded
		registryLock.release();
		#end
		return id;
	}

	// Currently active (non-terminated) Haxe workers.
	public static function active():Array<Worker> {
		#if target.threaded
		registryLock.acquire();
		#end
		var copy = liveWorkers.copy();
		#if target.threaded
		registryLock.release();
		#end
		return copy;
	}

	// Decode a data: URL (plain or ;base64,) into its UTF-8 text; null if not a data: URL.
	static function hexDigit(c:Int):Int {
		if (c >= 48 && c <= 57) return c - 48;
		if (c >= 65 && c <= 70) return c - 55;
		if (c >= 97 && c <= 102) return c - 87;
		return -1;
	}

	static function percentDecodeData(s:String):String {
		var raw = Bytes.ofString(s);
		var out = new haxe.io.BytesBuffer();
		var i = 0;
		var n = raw.length;
		while (i < n) {
			var b = raw.get(i);
			if (b == 37 && i + 2 < n) {
				var hi = hexDigit(raw.get(i + 1));
				var lo = hexDigit(raw.get(i + 2));
				if (hi >= 0 && lo >= 0) {
					out.addByte((hi << 4) | lo);
					i += 3;
					continue;
				}
			}
			out.addByte(b);
			i++;
		}
		return out.getBytes().toString();
	}

	@:noCompletion public static function decodeDataUrl(url:String):Null<String> {
		if (url.length < 5 || url.substr(0, 5).toLowerCase() != "data:") return null;
		var comma = url.indexOf(",");
		if (comma < 0) return null;
		var meta = StringTools.trim(url.substr(5, comma - 5)).toLowerCase();
		var body = url.substr(comma + 1);
		var base64 = StringTools.endsWith(meta, ";base64") || meta == "base64";
		if (base64) {
			var clean = percentDecodeData(body);
			var buf = new StringBuf();
			for (i in 0...clean.length) {
				var c = clean.charCodeAt(i);
				if (c != 32 && c != 9 && c != 10 && c != 13) buf.addChar(c);
			}
			var s = buf.toString();
			while (s.length % 4 != 0) s += "=";
			return try haxe.crypto.Base64.decode(s).toString() catch (_:Dynamic) null;
		}
		return percentDecodeData(body);
	}

	public final id:Int;
	public final name:String;
	public final type:WorkerType;
	public final url:String;
	public var terminated(default, null) = false;

	@:noCompletion public var onmessage:Null<WorkerMessageEvent->Void> = null;
	@:noCompletion public var onerror:Null<WorkerErrorEvent->Void> = null;
	@:noCompletion public var onmessageerror:Null<WorkerMessageEvent->Void> = null;

	final parentLoop:Loop;
	final entry:WorkerGlobalScope->Void;
	final scope:WorkerGlobalScope;
	final listeners:Map<String, Array<Dynamic->Void>> = [];
	final inbox:Array<WorkerPacket> = [];
	var started = false;
	var scheduled = false;
	var closed = false;
	var holdReleased = false;
	#if target.threaded
	final lock = new sys.thread.Mutex();
	#end

	function new(entry:WorkerGlobalScope->Void, ?options:WorkerOptions, url = "") {
		this.id = nextId();
		this.name = options != null && options.name != null ? options.name : "";
		this.type = options != null && options.type != null ? options.type : WorkerType.Classic;
		this.url = url;
		this.entry = entry;
		this.parentLoop = Loop.current();
		this.scope = new WorkerGlobalScope(this);
		#if target.threaded
		registryLock.acquire();
		#end
		liveWorkers.push(this);
		#if target.threaded
		registryLock.release();
		#end
		parentLoop.hold();
		scheduled = true;
		dispatchTurn();
	}

	// Spawn a dedicated worker running `entry` on helder.core.jobs.
	@:noCompletion public static function spawn(entry:WorkerGlobalScope->Void, ?options:WorkerOptions):Worker
		return new Worker(entry, options);

	// Structured-clone `data` (and transfer `transfer`) to the worker's message queue.
	public function postMessage(data:Dynamic, ?transfer:Array<Dynamic>):Void {
		if (terminated) return;
		var packet = WorkerCodec.encode(data, transfer);
		#if target.threaded
		lock.acquire();
		#end
		if (terminated || closed) {
			#if target.threaded
			lock.release();
			#end
			packet.free();
			return;
		}
		inbox.push(packet);
		var wake = !scheduled;
		if (wake) scheduled = true;
		#if target.threaded
		lock.release();
		#end
		if (wake) dispatchTurn();
	}

	// Immediately terminate the worker: no further messages are delivered to or from it.
	public function terminate():Void {
		var dropped:Array<WorkerPacket> = [];
		#if target.threaded
		lock.acquire();
		#end
		if (terminated) {
			#if target.threaded
			lock.release();
			#end
			return;
		}
		terminated = true;
		closed = true;
		while (inbox.length > 0) {
			var p = inbox.shift();
			if (p != null) dropped.push(p);
		}
		#if target.threaded
		lock.release();
		#end
		for (p in dropped) p.free();
		finishOnParent();
	}

	@:noCompletion public function addEventListener(type:String, listener:Dynamic->Void):Void
		WorkerEvents.add(listeners, type, listener);

	@:noCompletion public function removeEventListener(type:String, listener:Dynamic->Void):Void
		WorkerEvents.remove(listeners, type, listener);

	function isClosed():Bool {
		#if target.threaded
		lock.acquire();
		#end
		var c = closed || terminated;
		#if target.threaded
		lock.release();
		#end
		return c;
	}

	function dispatchTurn():Void {
		if (!Jobs.dispatch(runTurn)) parentLoop.dispatch(new LoopCall(runTurn));
	}

	function runTurn():Void {
		while (true) {
			var packet:Null<WorkerPacket> = null;
			var runInit = false;
			var dropped:Array<WorkerPacket> = [];
			#if target.threaded
			lock.acquire();
			#end
			if (terminated || closed) {
				while (inbox.length > 0) {
					var p = inbox.shift();
					if (p != null) dropped.push(p);
				}
				scheduled = false;
				#if target.threaded
				lock.release();
				#end
				for (p in dropped) p.free();
				return;
			}
			if (!started) {
				started = true;
				runInit = true;
			} else if (inbox.length > 0) {
				packet = inbox.shift();
			} else {
				scheduled = false;
				#if target.threaded
				lock.release();
				#end
				return;
			}
			#if target.threaded
			lock.release();
			#end
			if (runInit) {
				try entry(scope) catch (e:Dynamic) reportError(e);
			} else if (packet != null) {
				var ok = true;
				var decoded:Dynamic = null;
				try decoded = WorkerCodec.decode(packet) catch (_:Dynamic) ok = false;
				if (!ok) {
					try scope.dispatchMessage(new WorkerMessageEvent("messageerror", null)) catch (e:Dynamic) reportError(e);
				} else {
					try scope.dispatchMessage(new WorkerMessageEvent("message", decoded)) catch (e:Dynamic) reportError(e);
				}
			}
		}
	}

	function postFromWorker(data:Dynamic, ?transfer:Array<Dynamic>):Void {
		if (isClosed()) return;
		var packet = WorkerCodec.encode(data, transfer);
		parentLoop.post(() -> deliverToParent(packet));
	}

	function closeFromWorker():Void {
		var dropped:Array<WorkerPacket> = [];
		#if target.threaded
		lock.acquire();
		#end
		if (closed) {
			#if target.threaded
			lock.release();
			#end
			return;
		}
		closed = true;
		while (inbox.length > 0) {
			var p = inbox.shift();
			if (p != null) dropped.push(p);
		}
		#if target.threaded
		lock.release();
		#end
		for (p in dropped) p.free();
		// (posted in FIFO order after any prior postFromWorker messages)
		parentLoop.post(finishOnParent);
	}

	function deliverToParent(packet:WorkerPacket):Void {
		if (terminated) {
			packet.free();
			return;
		}
		var ok = true;
		var decoded:Dynamic = null;
		try decoded = WorkerCodec.decode(packet) catch (_:Dynamic) ok = false;
		dispatchMessage(new WorkerMessageEvent(ok ? "message" : "messageerror", ok ? decoded : null));
	}

	function reportError(err:Dynamic):Void {
		var msg = Std.isOfType(err, Exception) ? (cast err : Exception).message : Std.string(err);
		var ev = new WorkerErrorEvent(msg, url, 0, 0, err);
		scope.dispatchError(ev);
		if (ev.defaultPrevented) return;
		parentLoop.post(() -> {
			if (terminated) return;
			dispatchError(new WorkerErrorEvent(msg, url, 0, 0, err));
		});
	}

	function dispatchMessage(e:WorkerMessageEvent):Void {
		if (e.type == "message") {
			var h = onmessage;
			if (h != null) h(e);
		} else if (e.type == "messageerror") {
			var h = onmessageerror;
			if (h != null) h(e);
		}
		WorkerEvents.fire(listeners, e.type, e);
	}

	function dispatchError(e:WorkerErrorEvent):Void {
		var h = onerror;
		if (h != null) h(e);
		WorkerEvents.fire(listeners, "error", e);
	}

	function finishOnParent():Void {
		if (holdReleased) return;
		holdReleased = true;
		#if target.threaded
		lock.acquire();
		#end
		terminated = true;
		closed = true;
		#if target.threaded
		lock.release();
		registryLock.acquire();
		#end
		liveWorkers.remove(this);
		#if target.threaded
		registryLock.release();
		#end
		parentLoop.release();
	}
}

private class LoopCall implements haxe.coro.dispatchers.IDispatchObject {
	final fn:Void->Void;

	public function new(fn:Void->Void)
		this.fn = fn;

	public function onDispatch():Void
		fn();
}

private class WorkerEvents {
	public static function add(map:Map<String, Array<Dynamic->Void>>, type:String, listener:Dynamic->Void):Void {
		var list = map.get(type);
		if (list == null) map.set(type, list = []);
		for (existing in list)
			if (existing == listener || Reflect.compareMethods(existing, listener)) return;
		list.push(listener);
	}

	public static function remove(map:Map<String, Array<Dynamic->Void>>, type:String, listener:Dynamic->Void):Void {
		var list = map.get(type);
		if (list == null) return;
		var i = 0;
		while (i < list.length) {
			if (list[i] == listener || Reflect.compareMethods(list[i], listener)) {
				list.splice(i, 1);
				return;
			}
			i++;
		}
	}

	public static function fire(map:Map<String, Array<Dynamic->Void>>, type:String, event:Dynamic):Void {
		var list = map.get(type);
		if (list == null || list.length == 0) return;
		for (fn in list.copy()) fn(event);
	}
}

// Off-heap Wire packet holding a structured-cloned message across threads.
@:hxmc.unsafe(gc)
@:access(helder.core.jobs.Wire)
private class WorkerPacket {
	var buf:IoBuffer;
	var freed = false;

	public function new(buf:IoBuffer) {
		this.buf = buf;
	}

	public function take():IoBuffer {
		var b = buf;
		buf = cast Ptr.nil();
		freed = true;
		return b;
	}

	public function free():Void {
		if (freed) return;
		freed = true;
		if (!(cast buf : Ptr).isNull()) buf.free();
		buf = cast Ptr.nil();
	}
}

// Structured clone codec over helder.core.jobs.Wire: clones primitives, Strings,
// Bytes, hxmc.Buffer (copied or moved via transfer), Date, Arrays, StringMap,
// IntMap, and anonymous objects while preserving shared and cyclic references.
@:hxmc.unsafe(gc)
@:access(helder.core.jobs.Wire)
private class WorkerCodec {
	static inline var TAG_NULL = 0;
	static inline var TAG_BOOL = 1;
	static inline var TAG_INT = 2;
	static inline var TAG_FLOAT = 3;
	static inline var TAG_STRING = 4;
	static inline var TAG_BYTES = 5;
	static inline var TAG_BUFFER_COPY = 6;
	static inline var TAG_BUFFER_MOVE = 7;
	static inline var TAG_DATE = 8;
	static inline var TAG_ARRAY = 9;
	static inline var TAG_OBJECT = 10;
	static inline var TAG_STRING_MAP = 11;
	static inline var TAG_INT_MAP = 12;
	static inline var TAG_REF = 13;

	static inline function tag(w:Writer, t:Int):Void
		Mem.setI8(w.reserve(1), 0, t);

	static inline function readTag(r:Reader):Int
		return Mem.getU8(r.at(1), 0);

	public static function encode(v:Dynamic, ?transfer:Array<Dynamic>):WorkerPacket {
		var toMove:Array<Buffer> = [];
		var movedFlags:Array<Bool> = [];
		if (transfer != null) {
			for (item in transfer) {
				if (!Std.isOfType(item, Buffer)) throw new DataCloneError("Transferable object is not an hxmc.Buffer");
				var b:Buffer = cast item;
				if (b.closed) throw new DataCloneError("Cannot transfer a closed Buffer");
				if (toMove.indexOf(b) >= 0) throw new DataCloneError("Duplicate transferable object");
				toMove.push(b);
				movedFlags.push(false);
			}
		}
		var w = new Writer();
		var seen:Array<Dynamic> = [];
		try {
			write(w, v, seen, toMove, movedFlags);
		} catch (e:Dynamic) {
			var b = w.done();
			if (!(cast b : Ptr).isNull()) b.free();
			throw e;
		}
		for (i in 0...toMove.length)
			if (!movedFlags[i] && !toMove[i].closed) toMove[i].close();
		return new WorkerPacket(w.done());
	}

	static function findSeen(seen:Array<Dynamic>, v:Dynamic):Int {
		for (i in 0...seen.length)
			if (seen[i] == v) return i;
		return -1;
	}

	static function write(w:Writer, v:Dynamic, seen:Array<Dynamic>, toMove:Array<Buffer>, movedFlags:Array<Bool>):Void {
		if (v == null) {
			tag(w, TAG_NULL);
			return;
		}
		if (Std.isOfType(v, Bool)) {
			tag(w, TAG_BOOL);
			w.bool(v);
			return;
		}
		if (Std.isOfType(v, Int)) {
			tag(w, TAG_INT);
			w.int(v);
			return;
		}
		if (Std.isOfType(v, Float)) {
			tag(w, TAG_FLOAT);
			w.float(v);
			return;
		}
		if (Std.isOfType(v, String)) {
			tag(w, TAG_STRING);
			w.string(v);
			return;
		}
		if (Reflect.isFunction(v)) throw new DataCloneError("Functions cannot be cloned");
		var refId = findSeen(seen, v);
		if (refId >= 0) {
			tag(w, TAG_REF);
			w.int(refId);
			return;
		}
		if (Std.isOfType(v, Bytes)) {
			seen.push(v);
			tag(w, TAG_BYTES);
			w.bytes(cast v);
			return;
		}
		if (Std.isOfType(v, Buffer)) {
			var b:Buffer = cast v;
			if (b.closed) throw new DataCloneError("Cannot clone a closed Buffer");
			seen.push(v);
			var idx = toMove.indexOf(b);
			if (idx >= 0) {
				movedFlags[idx] = true;
				tag(w, TAG_BUFFER_MOVE);
				w.buffer(b);
			} else {
				tag(w, TAG_BUFFER_COPY);
				var copy = b.length > 0 ? b.getBytes(0, b.length) : Bytes.alloc(0);
				w.bytes(copy);
			}
			return;
		}
		if (Std.isOfType(v, Date)) {
			seen.push(v);
			tag(w, TAG_DATE);
			w.float((cast v : Date).getTime());
			return;
		}
		if (Std.isOfType(v, Array)) {
			var a:Array<Dynamic> = cast v;
			seen.push(v);
			tag(w, TAG_ARRAY);
			w.int(a.length);
			for (item in a) write(w, item, seen, toMove, movedFlags);
			return;
		}
		if (Std.isOfType(v, StringMap)) {
			var m:StringMap<Dynamic> = cast v;
			seen.push(v);
			var ks = [for (k in m.keys()) k];
			tag(w, TAG_STRING_MAP);
			w.int(ks.length);
			for (k in ks) {
				w.string(k);
				write(w, m.get(k), seen, toMove, movedFlags);
			}
			return;
		}
		if (Std.isOfType(v, IntMap)) {
			var m:IntMap<Dynamic> = cast v;
			seen.push(v);
			var ks = [for (k in m.keys()) k];
			tag(w, TAG_INT_MAP);
			w.int(ks.length);
			for (k in ks) {
				w.int(k);
				write(w, m.get(k), seen, toMove, movedFlags);
			}
			return;
		}
		if (Type.typeof(v) == TObject) {
			seen.push(v);
			var fields = Reflect.fields(v);
			tag(w, TAG_OBJECT);
			w.int(fields.length);
			for (f in fields) {
				w.string(f);
				write(w, Reflect.field(v, f), seen, toMove, movedFlags);
			}
			return;
		}
		throw new DataCloneError("Value of type " + Type.typeof(v) + " could not be cloned");
	}

	public static function decode(packet:WorkerPacket):Dynamic {
		var r = new Reader(packet.take(), true);
		var seen:Array<Dynamic> = [];
		try {
			var v = read(r, seen);
			r.free();
			return v;
		} catch (e:Dynamic) {
			r.free();
			throw e;
		}
	}

	static function read(r:Reader, seen:Array<Dynamic>):Dynamic {
		return switch readTag(r) {
			case TAG_NULL: null;
			case TAG_BOOL: r.bool();
			case TAG_INT: r.int();
			case TAG_FLOAT: r.float();
			case TAG_STRING: r.string();
			case TAG_BYTES:
				var b = r.bytes();
				seen.push(b);
				b;
			case TAG_BUFFER_COPY:
				var bytes = r.bytes();
				var n = bytes == null ? 0 : bytes.length;
				var buf = new Buffer(n);
				if (bytes != null && n > 0) buf.blitFromBytes(0, bytes, 0, n);
				seen.push(buf);
				buf;
			case TAG_BUFFER_MOVE:
				var buf = r.buffer();
				seen.push(buf);
				buf;
			case TAG_DATE:
				var d = Date.fromTime(r.float());
				seen.push(d);
				d;
			case TAG_ARRAY:
				var n = r.int();
				var a:Array<Dynamic> = [];
				seen.push(a);
				for (_ in 0...n) a.push(read(r, seen));
				a;
			case TAG_STRING_MAP:
				var n = r.int();
				var m = new StringMap<Dynamic>();
				seen.push(m);
				for (_ in 0...n) {
					var k = r.string();
					var val = read(r, seen);
					if (k != null) m.set(k, val);
				}
				m;
			case TAG_INT_MAP:
				var n = r.int();
				var m = new IntMap<Dynamic>();
				seen.push(m);
				for (_ in 0...n) {
					var k = r.int();
					m.set(k, read(r, seen));
				}
				m;
			case TAG_OBJECT:
				var n = r.int();
				var o:Dynamic = {};
				seen.push(o);
				for (_ in 0...n) {
					var k = r.string();
					var val = read(r, seen);
					if (k != null) Reflect.setField(o, k, val);
				}
				o;
			case TAG_REF:
				var id = r.int();
				if (id < 0 || id >= seen.length) throw new DataCloneError("Invalid structured clone back-reference");
				seen[id];
			case t:
				throw new DataCloneError("Unknown structured clone tag: " + t);
		}
	}
}
