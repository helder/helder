package helder.js.dom;

import haxe.io.Bytes;
import helder.js.Buffers;
import helder.js.Buffers.JsBuffer;
import helder.js.Buffers.JsDataView;
import helder.js.Builtins;
import helder.js.Lib.*;
import helder.js.Promises;
import helder.js.Promises.JsPromise;
import helder.js.Seed;
import helder.js.Symbols;
import helder.js.TypedArrays;
import helder.js.TypedArrays.JsTypedArray;
import helder.js.Values;
import helder.engine.dom.DOMException;
import helder.js.dom.Bind;
import helder.js.dom.Bind.JsDom;
import helder.js.dom.Messages;
import helder.js.dom.Messages.Channel;
import helder.js.dom.Messages.Port;
import helder.web.encoding.EncodingError;
import helder.web.fetch.Abortable;
import helder.web.streams.Compression;
import helder.web.streams.Encoding;
import helder.web.streams.StreamQueue;

// WHATWG Streams Standard, W3C Compression Streams, and WHATWG Encoding Streams
// (ReadableStream, WritableStream, TransformStream, BYOB, QueuingStrategies,
// CompressionStream, DecompressionStream, TextEncoderStream, TextDecoderStream),
// installed lazily by the "streams" group (helder.js.Groups).

// ---- Internal JS object classes ----

private class JsQueuingStrategy extends JsObject {
	public final highWaterMark:Float;
	public final isByteLength:Bool;

	public function new(proto:JsObject, hwm:Float, isByteLength:Bool) {
		super(proto);
		this.highWaterMark = hwm;
		this.isByteLength = isByteLength;
	}
}

private class JsAbortSignalFallback extends JsObject implements Abortable {
	public var aborted(get, never):Bool;
	public var reason(default, null):Dynamic = null;
	public var onabort:Dynamic = null;

	var done = false;
	var listeners:Array<() -> Void> = [];
	var eventListeners:Array<Dynamic> = [];

	public function new(proto:JsObject) {
		super(proto);
	}

	function get_aborted():Bool
		return done;

	public function abort(r:Dynamic):Void {
		if (done) return;
		done = true;
		reason = same(r, undef()) ? Promises.abortError() : r;
		var steps = listeners;
		listeners = [];
		for (s in steps) s();
		var ev = object(["type"], ["abort"]);
		if (isCallable(onabort)) try call1(onabort, this, ev) catch (_:Dynamic) {}
		var evs = eventListeners.copy();
		for (cb in evs) {
			if (isCallable(cb)) try call1(cb, this, ev) catch (_:Dynamic) {}
		}
	}

	public function addListener(cb:Dynamic):Void {
		if (isCallable(cb) && eventListeners.indexOf(cb) < 0) eventListeners.push(cb);
	}

	public function removeListener(cb:Dynamic):Void {
		eventListeners.remove(cb);
	}

	public function onAbort(step:() -> Void):() -> Void {
		if (done) {
			step();
			return () -> {};
		}
		listeners.push(step);
		return () -> listeners.remove(step);
	}
}

private class JsReadableStream extends JsObject {
	public var state:Int = 0; // 0 = readable, 1 = closed, 2 = errored
	public var storedError:Dynamic = null;
	public var disturbed:Bool = false;
	public var reader:Null<JsReaderBase> = null;
	public var defaultController:Null<JsReadableDefaultController> = null;
	public var byteController:Null<JsReadableByteController> = null;
}

private class JsReaderBase extends JsObject {
	public var stream:Null<JsReadableStream> = null;
	public var closedPromise:JsPromise;
}

private class JsReadableDefaultReader extends JsReaderBase {
	public var readRequests:Array<ReadRequest> = [];
	public var readHead:Int = 0;
}

private class JsReadableBYOBReader extends JsReaderBase {
	public var readIntoRequests:Array<ReadRequest> = [];
	public var readIntoHead:Int = 0;
}

private class ReadRequest {
	public final promise:Null<JsPromise>;
	public final onChunk:Null<Dynamic->Void>;
	public final onClose:Null<Void->Void>;
	public final onError:Null<Dynamic->Void>;

	public function new(?p:JsPromise, ?onChunk:Dynamic->Void, ?onClose:Void->Void, ?onError:Dynamic->Void) {
		this.promise = p;
		this.onChunk = onChunk;
		this.onClose = onClose;
		this.onError = onError;
	}
}

private class JsReadableDefaultController extends JsObject {
	public var stream:JsReadableStream;
	public final queue:StreamQueue<Dynamic> = new StreamQueue<Dynamic>();
	public var started:Bool = false;
	public var closeRequested:Bool = false;
	public var pullAgain:Bool = false;
	public var pulling:Bool = false;
	public var strategySize:Dynamic->Float;
	public var strategyHWM:Float;
	public var pullAlgorithm:Null<Void->JsPromise> = null;
	public var cancelAlgorithm:Null<Dynamic->JsPromise> = null;
}

private class ByteQueueEntry {
	public final buffer:JsBuffer;
	public var byteOffset:Int;
	public var byteLength:Int;

	public function new(buffer:JsBuffer, byteOffset:Int, byteLength:Int) {
		this.buffer = buffer;
		this.byteOffset = byteOffset;
		this.byteLength = byteLength;
	}
}

private class PullIntoDescriptor {
	public var buffer:JsBuffer;
	public final bufferByteLength:Int;
	public final byteOffset:Int;
	public final byteLength:Int;
	public var bytesFilled:Int = 0;
	public final minimumFill:Int;
	public final elementSize:Int;
	public final viewKind:Int; // -1 = DataView, 0..9 = TypedArray kind
	public var readerType:Int; // 0 = default, 1 = byob, 2 = none

	public function new(buffer:JsBuffer, bufferByteLength:Int, byteOffset:Int, byteLength:Int, minimumFill:Int, elementSize:Int, viewKind:Int, readerType:Int) {
		this.buffer = buffer;
		this.bufferByteLength = bufferByteLength;
		this.byteOffset = byteOffset;
		this.byteLength = byteLength;
		this.minimumFill = minimumFill;
		this.elementSize = elementSize;
		this.viewKind = viewKind;
		this.readerType = readerType;
	}
}

private class JsReadableByteController extends JsObject {
	public var stream:JsReadableStream;
	public var queue:Array<ByteQueueEntry> = [];
	public var queueTotalSize:Float = 0.0;
	public var pendingPullIntos:Array<PullIntoDescriptor> = [];
	public var byobRequest:Null<JsBYOBRequest> = null;
	public var autoAllocateChunkSize:Int = 0;
	public var started:Bool = false;
	public var closeRequested:Bool = false;
	public var pullAgain:Bool = false;
	public var pulling:Bool = false;
	public var strategyHWM:Float = 0.0;
	public var pullAlgorithm:Null<Void->JsPromise> = null;
	public var cancelAlgorithm:Null<Dynamic->JsPromise> = null;
}

private class JsBYOBRequest extends JsObject {
	public var controller:Null<JsReadableByteController> = null;
	public var view:Null<JsTypedArray> = null;
}

private class JsWritableStream extends JsObject {
	public var state:Int = 0; // 0 = writable, 1 = closed, 2 = erroring, 3 = errored
	public var storedError:Dynamic = null;
	public var writer:Null<JsWritableWriter> = null;
	public var controller:JsWritableController = null;
	public var writeRequests:Array<JsPromise> = [];
	public var writeHead:Int = 0;
	public var inFlightWriteRequest:Null<JsPromise> = null;
	public var closeRequest:Null<JsPromise> = null;
	public var inFlightCloseRequest:Null<JsPromise> = null;
	public var pendingAbortRequest:Null<AbortRequest> = null;
	public var backpressure:Bool = false;
}

private class JsWritableWriter extends JsObject {
	public var stream:Null<JsWritableStream> = null;
	public var closedPromise:JsPromise;
	public var readyPromise:JsPromise;
}

private class JsWritableController extends JsObject {
	public var stream:JsWritableStream;
	public final queue:StreamQueue<Dynamic> = new StreamQueue<Dynamic>();
	public var started:Bool = false;
	public var strategySize:Dynamic->Float;
	public var strategyHWM:Float;
	public var writeAlgorithm:Null<Dynamic->JsPromise> = null;
	public var closeAlgorithm:Null<Void->JsPromise> = null;
	public var abortAlgorithm:Null<Dynamic->JsPromise> = null;
	public var signalObj:Null<JsObject> = null;
	public var abortTrigger:Null<Dynamic->Void> = null;
}

private class JsTransformStream extends JsObject {
	public var readable:JsReadableStream;
	public var writable:JsWritableStream;
	public var controller:JsTransformController;
	public var backpressure:Bool = false;
	public var hasBackpressure:Bool = false;
	public var backpressureChangePromise:Null<JsPromise> = null;
}

private class JsTransformController extends JsObject {
	public var stream:JsTransformStream;
	public var transformAlgorithm:Null<Dynamic->JsPromise> = null;
	public var flushAlgorithm:Null<Void->JsPromise> = null;
	public var cancelAlgorithm:Null<Dynamic->JsPromise> = null;
	public var finishPromise:Null<JsPromise> = null;
}

private class JsGenericTransform extends JsObject {
	public final transform:JsTransformStream;
	public var encoding:Null<String> = null;
	public var fatal:Bool = false;
	public var ignoreBOM:Bool = false;

	public function new(proto:JsObject, transform:JsTransformStream) {
		super(proto);
		this.transform = transform;
	}
}

private class JsAsyncStreamIterator extends JsObject {
	public final reader:JsReadableDefaultReader;
	public final preventCancel:Bool;
	public var finished:Bool = false;
	public var ongoingPromise:Null<JsPromise> = null;

	public function new(proto:JsObject, reader:JsReadableDefaultReader, preventCancel:Bool) {
		super(proto);
		this.reader = reader;
		this.preventCancel = preventCancel;
	}
}

@:access(helder.js.Builtins)
@:access(helder.js.Promises)
@:access(helder.js.TypedArrays)
@:access(helder.js.Buffers)
class Streams {
	static inline var R_READABLE = 0;
	static inline var R_CLOSED = 1;
	static inline var R_ERRORED = 2;

	static inline var W_WRITABLE = 0;
	static inline var W_CLOSED = 1;
	static inline var W_ERRORING = 2;
	static inline var W_ERRORED = 3;

	static inline var READER_DEFAULT = 0;
	static inline var READER_BYOB = 1;
	static inline var READER_NONE = 2;

	static var closeSentinel:Dynamic = new Hole();
	static var transferHooksInstalled = false;

	static var ReadableProto:JsObject;
	static var DefaultReaderProto:JsObject;
	static var BYOBReaderProto:JsObject;
	static var DefaultControllerProto:JsObject;
	static var ByteControllerProto:JsObject;
	static var BYOBRequestProto:JsObject;
	static var WritableProto:JsObject;
	static var WritableWriterProto:JsObject;
	static var WritableControllerProto:JsObject;
	static var TransformProto:JsObject;
	static var TransformControllerProto:JsObject;
	static var ByteLengthStrategyProto:JsObject;
	static var CountStrategyProto:JsObject;
	static var CompressionProto:JsObject;
	static var DecompressionProto:JsObject;
	static var TextEncoderStreamProto:JsObject;
	static var TextDecoderStreamProto:JsObject;
	static var AsyncStreamIteratorProto:JsObject;
	static var AbortSignalFallbackProto:JsObject;

	static var byteLengthSizeFn:JsFunction;
	static var countSizeFn:JsFunction;

	public static function setup():Void {
		Builtins.installPromise();

		setupFallbackAbortSignal();
		setupQueuingStrategies();
		setupReadableStream();
		setupWritableStream();
		setupTransformStream();
		setupCompressionStreams();
		setupEncodingStreams();
		setupTransferableStreams();
	}

	// ---- Promise & WebIDL helpers ----

	static inline function newPromise():JsPromise
		return new JsPromise(Promises.PromiseProto);

	static inline function resolved(v:Dynamic):JsPromise
		return Promises.resolved(v);

	static function rejected(e:Dynamic):JsPromise {
		var p = newPromise();
		Promises.reject(p, e);
		return p;
	}

	static function markHandled(p:JsPromise):Void {
		if (p != null && !p.handled) {
			p.handled = true;
			Promises.unhandled.remove(p);
		}
	}

	static function upon(p:JsPromise, onFulfilled:Null<Dynamic->Void>, onRejected:Null<Dynamic->Void>):Void {
		Promises.then(
			p,
			onFulfilled != null ? Promises.host(onFulfilled) : null,
			onRejected != null ? Promises.host(onRejected) : null,
			null
		);
	}

	static function transformP(p:JsPromise, onFulfilled:Null<Dynamic->Dynamic>, onRejected:Null<Dynamic->Dynamic>):JsPromise {
		var child = newPromise();
		var f:Dynamic = onFulfilled != null ? Builtins.nativeFunction("", 1, (_, a, _) -> onFulfilled(arg(a, 0))) : null;
		var r:Dynamic = onRejected != null ? Builtins.nativeFunction("", 1, (_, a, _) -> onRejected(arg(a, 0))) : null;
		Promises.then(p, f, r, child);
		return child;
	}

	static function promiseCall(fn:Dynamic, thisArg:Dynamic, args:Array<Dynamic>):JsPromise {
		try {
			return resolved(call(fn, thisArg, args));
		} catch (e:Dynamic) {
			return rejected(e);
		}
	}

	static function waitAll(promises:Array<JsPromise>):JsPromise {
		if (promises.length == 0) return resolved(undef());
		var out = newPromise();
		var remaining = promises.length;
		var firstErrIdx = -1;
		var firstErr:Dynamic = null;
		for (i in 0...promises.length) {
			var idx = i;
			upon(promises[idx], _ -> {
				if (--remaining == 0) {
					if (firstErrIdx >= 0) Promises.reject(out, firstErr) else Promises.resolve(out, undef());
				}
			}, e -> {
				if (firstErrIdx < 0 || idx < firstErrIdx) {
					firstErrIdx = idx;
					firstErr = e;
				}
				if (--remaining == 0) Promises.reject(out, firstErr);
			});
		}
		return out;
	}

	static function typeErr(msg:String):Dynamic
		return Builtins.makeError("TypeError", msg);

	static function rangeErr(msg:String):Dynamic
		return Builtins.makeError("RangeError", msg);

	static function optionalDict(v:Dynamic, name:String):Dynamic {
		if (same(v, undef()) || v == null) return null;
		if (!isObject(v)) return error("TypeError", name + " must be an object");
		return v;
	}

	static function optionalObjectArg(v:Dynamic, name:String):Dynamic {
		if (same(v, undef())) return null;
		if (!isObject(v)) return error("TypeError", name + " must be an object");
		return v;
	}

	static function getMethod(obj:Dynamic, name:String):Dynamic {
		if (obj == null) return null;
		var fn = getNamed(obj, name);
		if (same(fn, undef())) return null;
		if (!isCallable(fn)) return error("TypeError", "'" + name + "' is not a function");
		return fn;
	}

	static function extractHighWaterMark(strategy:Dynamic, defaultHWM:Float):Float {
		if (strategy == null) return defaultHWM;
		var hwm = getNamed(strategy, "highWaterMark");
		if (same(hwm, undef())) return defaultHWM;
		var n = Seed.numeric(hwm);
		if (Math.isNaN(n) || n < 0) return error("RangeError", "Invalid highWaterMark: " + n);
		return n;
	}

	static function extractSizeAlgorithm(strategy:Dynamic):Dynamic->Float {
		if (strategy == null) return _ -> 1.0;
		var sizeFn = getNamed(strategy, "size");
		if (same(sizeFn, undef())) return _ -> 1.0;
		if (!isCallable(sizeFn)) return error("TypeError", "size must be a function");
		return chunk -> Seed.numeric(call(sizeFn, undef(), [chunk]));
	}

	static function validateChunkSize(size:Float):Float {
		if (Math.isNaN(size) || size < 0 || !Math.isFinite(size))
			return error("RangeError", "The return value of a queuing strategy's size function must be a finite, non-NaN, non-negative number");
		return size;
	}

	static function isArrayBufferView(v:Dynamic):Bool
		return Std.isOfType(v, JsTypedArray) || Std.isOfType(v, JsDataView);

	static function isBufferSource(v:Dynamic):Bool
		return Std.isOfType(v, JsBuffer) || isArrayBufferView(v);

	static function extractBufferSource(v:Dynamic):BufferPart {
		if (Std.isOfType(v, JsBuffer)) {
			var b:JsBuffer = v;
			return b.data == null ? {bytes: null, offset: 0, length: 0} : {bytes: b.data, offset: 0, length: b.data.length};
		}
		if (Std.isOfType(v, JsTypedArray)) {
			var ta:JsTypedArray = v;
			var count = ta.length();
			if (count == 0 || ta.buffer.data == null) return {bytes: null, offset: 0, length: 0};
			return {bytes: ta.buffer.data, offset: ta.offset, length: count * TypedArrays.WIDTHS[ta.kind]};
		}
		if (Std.isOfType(v, JsDataView)) {
			var dv:JsDataView = v;
			if (dv.buffer.data == null || dv.offset > dv.buffer.length() || (dv.size >= 0 && dv.offset + dv.size > dv.buffer.length()))
				return {bytes: null, offset: 0, length: 0};
			var len = dv.size < 0 ? dv.buffer.length() - dv.offset : dv.size;
			return {bytes: dv.buffer.data, offset: dv.offset, length: len};
		}
		return error("TypeError", "Chunk must be a BufferSource (ArrayBuffer or ArrayBufferView)");
	}

	static function viewBuffer(v:Dynamic):JsBuffer {
		if (Std.isOfType(v, JsTypedArray)) return (v : JsTypedArray).buffer;
		return (v : JsDataView).buffer;
	}

	static function viewByteOffset(v:Dynamic):Int {
		if (Std.isOfType(v, JsTypedArray)) return (v : JsTypedArray).offset;
		return (v : JsDataView).offset;
	}

	static function viewByteLength(v:Dynamic):Int {
		if (Std.isOfType(v, JsTypedArray)) {
			var ta:JsTypedArray = v;
			return ta.length() * TypedArrays.WIDTHS[ta.kind];
		}
		var dv:JsDataView = v;
		if (dv.buffer.data == null || dv.offset > dv.buffer.length() || (dv.size >= 0 && dv.offset + dv.size > dv.buffer.length())) return 0;
		return dv.size < 0 ? dv.buffer.length() - dv.offset : dv.size;
	}

	static function viewElementSize(v:Dynamic):Int {
		if (Std.isOfType(v, JsTypedArray)) return TypedArrays.WIDTHS[(v : JsTypedArray).kind];
		return 1;
	}

	static function viewKindOf(v:Dynamic):Int {
		if (Std.isOfType(v, JsTypedArray)) return (v : JsTypedArray).kind;
		return -1;
	}

	static function transferBuffer(b:JsBuffer):JsBuffer {
		if (b.data == null) return error("TypeError", "Cannot transfer a detached ArrayBuffer");
		if (Buffers.BufferProto == null) Builtins.installBuffers();
		var transferred = new JsBuffer(Buffers.BufferProto, b.data, b.maximum, b.resizable);
		b.data = null;
		return transferred;
	}

	static function makeUint8Array(buf:JsBuffer, byteOffset:Int, byteLength:Int):JsTypedArray {
		TypedArrays.install();
		return new JsTypedArray(TypedArrays.protos[TypedArrays.UINT8], TypedArrays.UINT8, buf, byteOffset, byteLength);
	}

	static function makeView(buf:JsBuffer, byteOffset:Int, byteLength:Int, viewKind:Int):JsObject {
		TypedArrays.install();
		if (viewKind < 0) return new JsDataView(Buffers.ViewProto, buf, byteOffset, byteLength);
		return new JsTypedArray(TypedArrays.protos[viewKind], viewKind, buf, byteOffset, Std.int(byteLength / TypedArrays.WIDTHS[viewKind]));
	}

	static function cloneBytes(src:Bytes, offset:Int, length:Int):JsBuffer {
		if (Buffers.BufferProto == null) Builtins.installBuffers();
		var copy = Bytes.alloc(length);
		if (length > 0) copy.blit(0, src, offset, length);
		return new JsBuffer(Buffers.BufferProto, copy, length, false);
	}

	// ---- AbortSignal bridge (uses real DOM AbortController when installed, lightweight fallback otherwise) ----

	static function setupFallbackAbortSignal():Void {
		AbortSignalFallbackProto = new JsObject(Builtins.ObjectProto);
		AbortSignalFallbackProto.setOwn(Symbols.toStringTag, "AbortSignal", Attr.HIDDEN | Attr.READONLY);
		Builtins.getter(AbortSignalFallbackProto, "aborted", t -> Std.isOfType(t, JsAbortSignalFallback) ? (t : JsAbortSignalFallback).aborted : error("TypeError", "Illegal invocation"));
		Builtins.getter(AbortSignalFallbackProto, "reason", t -> {
			if (!Std.isOfType(t, JsAbortSignalFallback)) return error("TypeError", "Illegal invocation");
			var r = (t : JsAbortSignalFallback).reason;
			return r == null ? undef() : r;
		});
		AbortSignalFallbackProto.setOwn("onabort", new Accessor(
			Builtins.native("get onabort", 0, (t, _, _) -> Std.isOfType(t, JsAbortSignalFallback) ? (t : JsAbortSignalFallback).onabort : error("TypeError", "Illegal invocation")),
			Builtins.native("set onabort", 1, (t, a, _) -> {
				if (!Std.isOfType(t, JsAbortSignalFallback)) return error("TypeError", "Illegal invocation");
				var v = arg(a, 0);
				(t : JsAbortSignalFallback).onabort = isCallable(v) ? v : null;
				return undef();
			})
		), 0);
		Builtins.method(AbortSignalFallbackProto, "throwIfAborted", 0, (t, _, _) -> {
			if (!Std.isOfType(t, JsAbortSignalFallback)) return error("TypeError", "Illegal invocation");
			var s:JsAbortSignalFallback = t;
			if (s.aborted) throw s.reason;
			return undef();
		});
		Builtins.method(AbortSignalFallbackProto, "addEventListener", 2, (t, a, _) -> {
			if (!Std.isOfType(t, JsAbortSignalFallback)) return error("TypeError", "Illegal invocation");
			if (Seed.text(arg(a, 0)) == "abort") (t : JsAbortSignalFallback).addListener(arg(a, 1));
			return undef();
		});
		Builtins.method(AbortSignalFallbackProto, "removeEventListener", 2, (t, a, _) -> {
			if (!Std.isOfType(t, JsAbortSignalFallback)) return error("TypeError", "Illegal invocation");
			if (Seed.text(arg(a, 0)) == "abort") (t : JsAbortSignalFallback).removeListener(arg(a, 1));
			return undef();
		});
	}

	static function createSignalPair():{signal:JsObject, abort:Dynamic->Void} {
		if (Bind.protos.exists("AbortController")) {
			var acProto = Bind.proto("AbortController");
			var acCtor = acProto.getOwn("constructor");
			var ac = construct(acCtor, [], acCtor);
			var sigAcc:Accessor = acProto.getOwn("signal");
			var abortFn:Dynamic = acProto.getOwn("abort");
			var sig:JsObject = call(sigAcc.getter, ac, []);
			return {
				signal: sig,
				abort: r -> {
					if (same(r, undef())) call(abortFn, ac, []) else call(abortFn, ac, [r]);
				}
			};
		}
		var sig = new JsAbortSignalFallback(AbortSignalFallbackProto);
		return {signal: sig, abort: r -> sig.abort(r)};
	}

	static function extractAbortable(v:Dynamic):Null<Abortable> {
		if (Std.isOfType(v, JsDom) && Std.isOfType((v : JsDom).target, Abortable))
			return cast (v : JsDom).target;
		if (Std.isOfType(v, JsAbortSignalFallback))
			return cast v;
		return null;
	}

	static function abortReasonOf(a:Abortable):Dynamic {
		var r = a.reason;
		return r == null ? Promises.abortError() : r;
	}

	// ---- Queuing Strategies ----

	static function setupQueuingStrategies():Void {
		byteLengthSizeFn = Builtins.native("size", 1, (_, a, _) -> getNamed(arg(a, 0), "byteLength"));
		countSizeFn = Builtins.native("size", 0, (_, _, _) -> 1.0);

		ByteLengthStrategyProto = new JsObject(Builtins.ObjectProto);
		ByteLengthStrategyProto.setOwn(Symbols.toStringTag, "ByteLengthQueuingStrategy", Attr.HIDDEN | Attr.READONLY);
		Builtins.constructor("ByteLengthQueuingStrategy", 1, ByteLengthStrategyProto, (_, a, nt) -> {
			if (same(nt, undef())) return error("TypeError", "Failed to construct 'ByteLengthQueuingStrategy': Please use the 'new' operator");
			var init = arg(a, 0);
			if (!isObject(init)) return error("TypeError", "Failed to construct 'ByteLengthQueuingStrategy': argument 1 is not an object");
			var hwm = getNamed(init, "highWaterMark");
			if (same(hwm, undef())) return error("TypeError", "Failed to construct 'ByteLengthQueuingStrategy': required member highWaterMark is undefined");
			return new JsQueuingStrategy(protoFrom(nt, ByteLengthStrategyProto), Seed.numeric(hwm), true);
		});
		Builtins.getter(ByteLengthStrategyProto, "highWaterMark", t -> {
			if (!Std.isOfType(t, JsQueuingStrategy) || !(t : JsQueuingStrategy).isByteLength) return error("TypeError", "Illegal invocation");
			return (t : JsQueuingStrategy).highWaterMark;
		});
		Builtins.getter(ByteLengthStrategyProto, "size", t -> byteLengthSizeFn);

		CountStrategyProto = new JsObject(Builtins.ObjectProto);
		CountStrategyProto.setOwn(Symbols.toStringTag, "CountQueuingStrategy", Attr.HIDDEN | Attr.READONLY);
		Builtins.constructor("CountQueuingStrategy", 1, CountStrategyProto, (_, a, nt) -> {
			if (same(nt, undef())) return error("TypeError", "Failed to construct 'CountQueuingStrategy': Please use the 'new' operator");
			var init = arg(a, 0);
			if (!isObject(init)) return error("TypeError", "Failed to construct 'CountQueuingStrategy': argument 1 is not an object");
			var hwm = getNamed(init, "highWaterMark");
			if (same(hwm, undef())) return error("TypeError", "Failed to construct 'CountQueuingStrategy': required member highWaterMark is undefined");
			return new JsQueuingStrategy(protoFrom(nt, CountStrategyProto), Seed.numeric(hwm), false);
		});
		Builtins.getter(CountStrategyProto, "highWaterMark", t -> {
			if (!Std.isOfType(t, JsQueuingStrategy) || (t : JsQueuingStrategy).isByteLength) return error("TypeError", "Illegal invocation");
			return (t : JsQueuingStrategy).highWaterMark;
		});
		Builtins.getter(CountStrategyProto, "size", t -> countSizeFn);
	}

	// ---- ReadableStream ----

	static function checkReadable(t:Dynamic):JsReadableStream {
		if (!Std.isOfType(t, JsReadableStream)) return error("TypeError", "Illegal invocation");
		return t;
	}

	static function checkDefaultReader(t:Dynamic):JsReadableDefaultReader {
		if (!Std.isOfType(t, JsReadableDefaultReader)) return error("TypeError", "Illegal invocation");
		return t;
	}

	static function checkBYOBReader(t:Dynamic):JsReadableBYOBReader {
		if (!Std.isOfType(t, JsReadableBYOBReader)) return error("TypeError", "Illegal invocation");
		return t;
	}

	static function checkDefaultController(t:Dynamic):JsReadableDefaultController {
		if (!Std.isOfType(t, JsReadableDefaultController)) return error("TypeError", "Illegal invocation");
		return t;
	}

	static function checkByteController(t:Dynamic):JsReadableByteController {
		if (!Std.isOfType(t, JsReadableByteController)) return error("TypeError", "Illegal invocation");
		return t;
	}

	static function checkBYOBRequest(t:Dynamic):JsBYOBRequest {
		if (!Std.isOfType(t, JsBYOBRequest)) return error("TypeError", "Illegal invocation");
		return t;
	}

	static function setupReadableStream():Void {
		ReadableProto = new JsObject(Builtins.ObjectProto);
		ReadableProto.setOwn(Symbols.toStringTag, "ReadableStream", Attr.HIDDEN | Attr.READONLY);

		DefaultReaderProto = new JsObject(Builtins.ObjectProto);
		DefaultReaderProto.setOwn(Symbols.toStringTag, "ReadableStreamDefaultReader", Attr.HIDDEN | Attr.READONLY);

		BYOBReaderProto = new JsObject(Builtins.ObjectProto);
		BYOBReaderProto.setOwn(Symbols.toStringTag, "ReadableStreamBYOBReader", Attr.HIDDEN | Attr.READONLY);

		DefaultControllerProto = new JsObject(Builtins.ObjectProto);
		DefaultControllerProto.setOwn(Symbols.toStringTag, "ReadableStreamDefaultController", Attr.HIDDEN | Attr.READONLY);

		ByteControllerProto = new JsObject(Builtins.ObjectProto);
		ByteControllerProto.setOwn(Symbols.toStringTag, "ReadableByteStreamController", Attr.HIDDEN | Attr.READONLY);

		BYOBRequestProto = new JsObject(Builtins.ObjectProto);
		BYOBRequestProto.setOwn(Symbols.toStringTag, "ReadableStreamBYOBRequest", Attr.HIDDEN | Attr.READONLY);

		var asyncIterBase = Promises.AsyncGeneratorProto != null ? Promises.AsyncGeneratorProto.proto : Builtins.ObjectProto;
		AsyncStreamIteratorProto = new JsObject(asyncIterBase);
		AsyncStreamIteratorProto.setOwn("next", Builtins.native("next", 0, (t, _, _) -> {
			if (!Std.isOfType(t, JsAsyncStreamIterator)) return rejected(typeErr("Illegal invocation"));
			var it:JsAsyncStreamIterator = t;
			function nextSteps():JsPromise {
				if (it.finished) return resolved(iterResult(undef(), true));
				return transformP(defaultReaderRead(it.reader), r -> {
					if (Seed.truth(getNamed(r, "done"))) {
						it.finished = true;
						defaultReaderReleaseLock(it.reader);
					}
					return r;
				}, e -> {
					it.finished = true;
					defaultReaderReleaseLock(it.reader);
					throw e;
				});
			}
			var p:JsPromise;
			if (it.ongoingPromise != null) {
				p = transformP(it.ongoingPromise, _ -> nextSteps(), _ -> nextSteps());
			} else {
				p = nextSteps();
			}
			it.ongoingPromise = p;
			upon(p, _ -> {
				if (it.ongoingPromise == p) it.ongoingPromise = null;
			}, _ -> {
				if (it.ongoingPromise == p) it.ongoingPromise = null;
			});
			return p;
		}), 0);
		AsyncStreamIteratorProto.setOwn("return", Builtins.native("return", 1, (t, a, _) -> {
			if (!Std.isOfType(t, JsAsyncStreamIterator)) return rejected(typeErr("Illegal invocation"));
			var it:JsAsyncStreamIterator = t;
			var val = arg(a, 0);
			function returnSteps():JsPromise {
				if (it.finished) return resolved(iterResult(val, true));
				it.finished = true;
				if (!it.preventCancel) {
					var cp = readerCancel(it.reader, val);
					defaultReaderReleaseLock(it.reader);
					return transformP(cp, _ -> iterResult(val, true), null);
				}
				defaultReaderReleaseLock(it.reader);
				return resolved(iterResult(val, true));
			}
			var p:JsPromise;
			if (it.ongoingPromise != null) {
				p = transformP(it.ongoingPromise, _ -> returnSteps(), _ -> returnSteps());
			} else {
				p = returnSteps();
			}
			it.ongoingPromise = p;
			upon(p, _ -> {
				if (it.ongoingPromise == p) it.ongoingPromise = null;
			}, _ -> {
				if (it.ongoingPromise == p) it.ongoingPromise = null;
			});
			return p;
		}), 0);

		// ReadableStream constructor
		var rCtor = Builtins.constructor("ReadableStream", 0, ReadableProto, (_, a, nt) -> {
			if (same(nt, undef())) return error("TypeError", "Failed to construct 'ReadableStream': Please use the 'new' operator");
			var srcArg = arg(a, 0);
			var stratArg = arg(a, 1);
			var src = optionalObjectArg(srcArg, "underlyingSource");
			var strat = optionalDict(stratArg, "strategy");
			var stream = new JsReadableStream(protoFrom(nt, ReadableProto));
			var typeVal = src != null ? getNamed(src, "type") : undef();
			if (same(typeVal, undef())) {
				var sizeAlgo = extractSizeAlgorithm(strat);
				var hwm = extractHighWaterMark(strat, 1.0);
				setupDefaultControllerFromSource(stream, src, hwm, sizeAlgo);
			} else if (Seed.text(typeVal) == "bytes") {
				if (strat != null && !same(getNamed(strat, "size"), undef()))
					return error("RangeError", "The strategy for a byte stream cannot have a size function");
				var hwm = extractHighWaterMark(strat, 0.0);
				setupByteControllerFromSource(stream, src, hwm);
			} else {
				return error("TypeError", "Invalid ReadableStream type: " + Seed.text(typeVal));
			}
			return stream;
		});

		// ReadableStream.from(asyncIterable)
		Builtins.method(rCtor, "from", 1, (_, a, _) -> {
			if (a.length < 1) return error("TypeError", "ReadableStream.from requires 1 argument");
			return readableStreamFromIterable(a[0]);
		});

		// ReadableStream.prototype
		Builtins.getter(ReadableProto, "locked", t -> checkReadable(t).reader != null);
		Builtins.method(ReadableProto, "cancel", 0, (t, a, _) -> {
			if (!Std.isOfType(t, JsReadableStream)) return rejected(typeErr("Illegal invocation"));
			var s:JsReadableStream = t;
			if (s.reader != null) return rejected(typeErr("Cannot cancel a locked ReadableStream"));
			return readableCancel(s, arg(a, 0));
		});
		Builtins.method(ReadableProto, "getReader", 0, (t, a, _) -> {
			var s = checkReadable(t);
			var opts = optionalDict(arg(a, 0), "options");
			var mode = opts != null ? getNamed(opts, "mode") : undef();
			if (same(mode, undef())) return (acquireDefaultReader(s) : Dynamic);
			if (Seed.text(mode) == "byob") return (acquireBYOBReader(s) : Dynamic);
			return error("TypeError", "Invalid reader mode: " + Seed.text(mode));
		});
		Builtins.method(ReadableProto, "tee", 0, (t, _, _) -> {
			var s = checkReadable(t);
			var branches = readableTee(s);
			return array([branches[0], branches[1]]);
		});
		Builtins.method(ReadableProto, "pipeThrough", 1, (t, a, _) -> {
			var s = checkReadable(t);
			var transform = arg(a, 0);
			if (!isObject(transform)) return error("TypeError", "pipeThrough requires a transform object");
			var readable = getNamed(transform, "readable");
			if (!Std.isOfType(readable, JsReadableStream)) return error("TypeError", "transform.readable must be a ReadableStream");
			var writable = getNamed(transform, "writable");
			if (!Std.isOfType(writable, JsWritableStream)) return error("TypeError", "transform.writable must be a WritableStream");
			var opts = optionalDict(arg(a, 1), "options");
			var preventAbort = opts != null && Seed.truth(getNamed(opts, "preventAbort"));
			var preventCancel = opts != null && Seed.truth(getNamed(opts, "preventCancel"));
			var preventClose = opts != null && Seed.truth(getNamed(opts, "preventClose"));
			var signalVal = opts != null ? getNamed(opts, "signal") : undef();
			var sig:Null<Abortable> = null;
			if (!same(signalVal, undef())) {
				sig = extractAbortable(signalVal);
				if (sig == null) return error("TypeError", "signal must be an AbortSignal");
			}
			if (s.reader != null) return error("TypeError", "Cannot pipe a locked ReadableStream");
			var dest:JsWritableStream = writable;
			if (dest.writer != null) return error("TypeError", "Cannot pipe to a locked WritableStream");
			var p = readablePipeTo(s, dest, preventClose, preventAbort, preventCancel, sig);
			markHandled(p);
			return readable;
		});
		Builtins.method(ReadableProto, "pipeTo", 1, (t, a, _) -> {
			if (!Std.isOfType(t, JsReadableStream)) return rejected(typeErr("Illegal invocation"));
			var s:JsReadableStream = t;
			var destArg = arg(a, 0);
			if (!Std.isOfType(destArg, JsWritableStream)) return rejected(typeErr("destination must be a WritableStream"));
			var dest:JsWritableStream = destArg;
			var preventClose = false, preventAbort = false, preventCancel = false;
			var sig:Null<Abortable> = null;
			try {
				var opts = optionalDict(arg(a, 1), "options");
				if (opts != null) {
					preventAbort = Seed.truth(getNamed(opts, "preventAbort"));
					preventCancel = Seed.truth(getNamed(opts, "preventCancel"));
					preventClose = Seed.truth(getNamed(opts, "preventClose"));
					var signalVal = getNamed(opts, "signal");
					if (!same(signalVal, undef())) {
						sig = extractAbortable(signalVal);
						if (sig == null) return rejected(typeErr("signal must be an AbortSignal"));
					}
				}
			} catch (e:Dynamic) {
				return rejected(e);
			}
			if (s.reader != null) return rejected(typeErr("Cannot pipe a locked ReadableStream"));
			if (dest.writer != null) return rejected(typeErr("Cannot pipe to a locked WritableStream"));
			return readablePipeTo(s, dest, preventClose, preventAbort, preventCancel, sig);
		});
		var valuesFn = Builtins.native("values", 0, (t, a, _) -> {
			var s = checkReadable(t);
			var opts = optionalDict(arg(a, 0), "options");
			var preventCancel = opts != null && Seed.truth(getNamed(opts, "preventCancel"));
			var reader = acquireDefaultReader(s);
			return new JsAsyncStreamIterator(AsyncStreamIteratorProto, reader, preventCancel);
		});
		ReadableProto.setOwn("values", valuesFn, Attr.HIDDEN);
		ReadableProto.setOwn(Symbols.asyncIterator, valuesFn, Attr.HIDDEN);

		// ReadableStreamDefaultReader
		Builtins.constructor("ReadableStreamDefaultReader", 1, DefaultReaderProto, (_, a, nt) -> {
			if (same(nt, undef())) return error("TypeError", "Failed to construct 'ReadableStreamDefaultReader': Please use the 'new' operator");
			var s = arg(a, 0);
			if (!Std.isOfType(s, JsReadableStream)) return error("TypeError", "ReadableStreamDefaultReader requires a ReadableStream");
			return acquireDefaultReader(cast s, protoFrom(nt, DefaultReaderProto));
		});
		Builtins.getter(DefaultReaderProto, "closed", t -> checkDefaultReader(t).closedPromise);
		Builtins.method(DefaultReaderProto, "read", 0, (t, _, _) -> {
			if (!Std.isOfType(t, JsReadableDefaultReader)) return rejected(typeErr("Illegal invocation"));
			var r:JsReadableDefaultReader = t;
			if (r.stream == null) return rejected(typeErr("Cannot read from a reader whose lock has been released"));
			return defaultReaderRead(r);
		});
		Builtins.method(DefaultReaderProto, "cancel", 0, (t, a, _) -> {
			if (!Std.isOfType(t, JsReadableDefaultReader)) return rejected(typeErr("Illegal invocation"));
			var r:JsReadableDefaultReader = t;
			if (r.stream == null) return rejected(typeErr("Cannot cancel a reader whose lock has been released"));
			return readerCancel(r, arg(a, 0));
		});
		Builtins.method(DefaultReaderProto, "releaseLock", 0, (t, _, _) -> {
			defaultReaderReleaseLock(checkDefaultReader(t));
			return undef();
		});

		// ReadableStreamBYOBReader
		Builtins.constructor("ReadableStreamBYOBReader", 1, BYOBReaderProto, (_, a, nt) -> {
			if (same(nt, undef())) return error("TypeError", "Failed to construct 'ReadableStreamBYOBReader': Please use the 'new' operator");
			var s = arg(a, 0);
			if (!Std.isOfType(s, JsReadableStream)) return error("TypeError", "ReadableStreamBYOBReader requires a ReadableStream");
			return acquireBYOBReader(cast s, protoFrom(nt, BYOBReaderProto));
		});
		Builtins.getter(BYOBReaderProto, "closed", t -> checkBYOBReader(t).closedPromise);
		Builtins.method(BYOBReaderProto, "read", 1, (t, a, _) -> {
			if (!Std.isOfType(t, JsReadableBYOBReader)) return rejected(typeErr("Illegal invocation"));
			var r:JsReadableBYOBReader = t;
			var view = arg(a, 0);
			if (!isArrayBufferView(view)) return rejected(typeErr("view must be an ArrayBufferView"));
			var buf = viewBuffer(view);
			if (buf.data == null) return rejected(typeErr("view's ArrayBuffer is detached"));
			var byteLen = viewByteLength(view);
			if (byteLen == 0) return rejected(typeErr("view's byteLength must be greater than 0"));
			var elemSize = viewElementSize(view);
			var min = 1;
			try {
				var opts = optionalDict(arg(a, 1), "options");
				if (opts != null) {
					var mVal = getNamed(opts, "min");
					if (!same(mVal, undef())) {
						var mf = Seed.numeric(mVal);
						if (!Math.isFinite(mf) || mf < 1 || Math.ffloor(mf) != mf)
							return rejected(typeErr("options.min must be a positive integer"));
						if (mf > byteLen / elemSize)
							return rejected(rangeErr("options.min exceeds view element count"));
						min = Std.int(mf);
					}
				}
			} catch (e:Dynamic) {
				return rejected(e);
			}
			if (r.stream == null) return rejected(typeErr("Cannot read from a reader whose lock has been released"));
			return byobReaderRead(r, view, min);
		});
		Builtins.method(BYOBReaderProto, "cancel", 0, (t, a, _) -> {
			if (!Std.isOfType(t, JsReadableBYOBReader)) return rejected(typeErr("Illegal invocation"));
			var r:JsReadableBYOBReader = t;
			if (r.stream == null) return rejected(typeErr("Cannot cancel a reader whose lock has been released"));
			return readerCancel(r, arg(a, 0));
		});
		Builtins.method(BYOBReaderProto, "releaseLock", 0, (t, _, _) -> {
			byobReaderReleaseLock(checkBYOBReader(t));
			return undef();
		});

		// ReadableStreamDefaultController
		Builtins.constructor("ReadableStreamDefaultController", 0, DefaultControllerProto, (_, _, _) -> error("TypeError", "Illegal constructor"));
		Builtins.getter(DefaultControllerProto, "desiredSize", t -> defaultControllerDesiredSize(checkDefaultController(t)));
		Builtins.method(DefaultControllerProto, "enqueue", 0, (t, a, _) -> {
			var c = checkDefaultController(t);
			if (!defaultCanCloseOrEnqueue(c)) return error("TypeError", "Cannot enqueue a chunk into a closed or errored ReadableStream");
			defaultControllerEnqueue(c, arg(a, 0));
			return undef();
		});
		Builtins.method(DefaultControllerProto, "close", 0, (t, _, _) -> {
			var c = checkDefaultController(t);
			if (!defaultCanCloseOrEnqueue(c)) return error("TypeError", "Cannot close a closed or errored ReadableStream");
			defaultControllerClose(c);
			return undef();
		});
		Builtins.method(DefaultControllerProto, "error", 0, (t, a, _) -> {
			defaultControllerError(checkDefaultController(t), arg(a, 0));
			return undef();
		});

		// ReadableByteStreamController
		Builtins.constructor("ReadableByteStreamController", 0, ByteControllerProto, (_, _, _) -> error("TypeError", "Illegal constructor"));
		Builtins.getter(ByteControllerProto, "byobRequest", t -> byteControllerGetBYOBRequest(checkByteController(t)));
		Builtins.getter(ByteControllerProto, "desiredSize", t -> byteControllerDesiredSize(checkByteController(t)));
		Builtins.method(ByteControllerProto, "enqueue", 1, (t, a, _) -> {
			var c = checkByteController(t);
			var chunk = arg(a, 0);
			if (!isArrayBufferView(chunk)) return error("TypeError", "chunk must be an ArrayBufferView");
			if (viewBuffer(chunk).data == null) return error("TypeError", "chunk's ArrayBuffer is detached");
			if (viewByteLength(chunk) == 0) return error("TypeError", "chunk's byteLength must be greater than 0");
			if (c.closeRequested || c.stream.state != R_READABLE) return error("TypeError", "Cannot enqueue into a closed or errored ReadableStream");
			byteControllerEnqueue(c, chunk);
			return undef();
		});
		Builtins.method(ByteControllerProto, "close", 0, (t, _, _) -> {
			var c = checkByteController(t);
			if (c.closeRequested || c.stream.state != R_READABLE) return error("TypeError", "Cannot close a closed or errored ReadableStream");
			byteControllerClose(c);
			return undef();
		});
		Builtins.method(ByteControllerProto, "error", 0, (t, a, _) -> {
			byteControllerError(checkByteController(t), arg(a, 0));
			return undef();
		});

		// ReadableStreamBYOBRequest
		Builtins.constructor("ReadableStreamBYOBRequest", 0, BYOBRequestProto, (_, _, _) -> error("TypeError", "Illegal constructor"));
		Builtins.getter(BYOBRequestProto, "view", t -> {
			var req = checkBYOBRequest(t);
			return req.view == null ? null : req.view;
		});
		Builtins.method(BYOBRequestProto, "respond", 1, (t, a, _) -> {
			var req = checkBYOBRequest(t);
			if (req.controller == null) return error("TypeError", "BYOB request has been invalidated");
			if (req.view == null || req.view.buffer.data == null) return error("TypeError", "BYOB request view's ArrayBuffer is detached");
			var bwF = Seed.numeric(arg(a, 0));
			if (!Math.isFinite(bwF) || bwF < 0 || Math.ffloor(bwF) != bwF) return error("RangeError", "bytesWritten must be a non-negative integer");
			var bw = Std.int(bwF);
			var c = req.controller;
			var first = c.pendingPullIntos[0];
			if (c.stream.state == R_CLOSED) {
				if (bw != 0) return error("TypeError", "bytesWritten must be 0 when stream is closed");
			} else {
				if (bw == 0) return error("TypeError", "bytesWritten must be greater than 0");
				if (first.bytesFilled + bw > first.byteLength) return error("RangeError", "bytesWritten exceeds view byteLength");
			}
			byteControllerRespondInternal(c, bw);
			return undef();
		});
		Builtins.method(BYOBRequestProto, "respondWithNewView", 1, (t, a, _) -> {
			var req = checkBYOBRequest(t);
			if (req.controller == null) return error("TypeError", "BYOB request has been invalidated");
			var view = arg(a, 0);
			if (!isArrayBufferView(view)) return error("TypeError", "view must be an ArrayBufferView");
			var buf = viewBuffer(view);
			if (buf.data == null) return error("TypeError", "view's ArrayBuffer is detached");
			var c = req.controller;
			var first = c.pendingPullIntos[0];
			var vOffset = viewByteOffset(view);
			var vLen = viewByteLength(view);
			if (c.stream.state == R_CLOSED) {
				if (vLen != 0) return error("TypeError", "view's byteLength must be 0 when stream is closed");
			} else {
				if (vLen == 0) return error("TypeError", "view's byteLength must be greater than 0");
			}
			if (first.byteOffset + first.bytesFilled != vOffset)
				return error("RangeError", "The region specified by view does not match byobRequest");
			if (first.bufferByteLength != buf.length())
				return error("RangeError", "The buffer of view has different capacity than byobRequest");
			if (first.bytesFilled + vLen > first.byteLength)
				return error("RangeError", "The region specified by view is larger than byobRequest");
			first.buffer = transferBuffer(buf);
			byteControllerRespondInternal(c, vLen);
			return undef();
		});
	}

	// ---- ReadableStream default controller algorithms ----

	static function setupDefaultControllerFromSource(stream:JsReadableStream, src:Dynamic, hwm:Float, sizeAlgo:Dynamic->Float):Void {
		var startFn = getMethod(src, "start");
		var pullFn = getMethod(src, "pull");
		var cancelFn = getMethod(src, "cancel");
		var ctrl = new JsReadableDefaultController(DefaultControllerProto);
		ctrl.stream = stream;
		ctrl.strategyHWM = hwm;
		ctrl.strategySize = sizeAlgo;
		ctrl.pullAlgorithm = pullFn != null ? () -> promiseCall(pullFn, src, [ctrl]) : () -> resolved(undef());
		ctrl.cancelAlgorithm = cancelFn != null ? reason -> promiseCall(cancelFn, src, [reason]) : _ -> resolved(undef());
		stream.defaultController = ctrl;

		var startResult:Dynamic = startFn != null ? call(startFn, src, [ctrl]) : undef();
		upon(resolved(startResult), _ -> {
			ctrl.started = true;
			defaultCallPullIfNeeded(ctrl);
		}, r -> defaultControllerError(ctrl, r));
	}

	static function createReadableDefault(
		startFn:JsReadableDefaultController->JsPromise,
		pullFn:Void->JsPromise,
		cancelFn:Dynamic->JsPromise,
		hwm:Float,
		sizeAlgo:Dynamic->Float
	):JsReadableStream {
		var stream = new JsReadableStream(ReadableProto);
		var ctrl = new JsReadableDefaultController(DefaultControllerProto);
		ctrl.stream = stream;
		ctrl.strategyHWM = hwm;
		ctrl.strategySize = sizeAlgo;
		ctrl.pullAlgorithm = pullFn;
		ctrl.cancelAlgorithm = cancelFn;
		stream.defaultController = ctrl;
		var startP = startFn != null ? startFn(ctrl) : resolved(undef());
		upon(startP, _ -> {
			ctrl.started = true;
			defaultCallPullIfNeeded(ctrl);
		}, r -> defaultControllerError(ctrl, r));
		return stream;
	}

	static function defaultCanCloseOrEnqueue(c:JsReadableDefaultController):Bool
		return !c.closeRequested && c.stream.state == R_READABLE;

	static function defaultControllerDesiredSize(c:JsReadableDefaultController):Dynamic {
		if (c.stream.state == R_ERRORED) return null;
		if (c.stream.state == R_CLOSED) return 0.0;
		return c.strategyHWM - c.queue.totalSize;
	}

	static function defaultControllerEnqueue(c:JsReadableDefaultController, chunk:Dynamic):Void {
		var s = c.stream;
		if (s.reader != null && Std.isOfType(s.reader, JsReadableDefaultReader)) {
			var r:JsReadableDefaultReader = cast s.reader;
			if (r.readHead < r.readRequests.length) {
				var req = shiftDefaultReadRequest(r);
				fulfillReadChunk(req, chunk);
				defaultCallPullIfNeeded(c);
				return;
			}
		}
		var chunkSize:Float;
		try {
			chunkSize = validateChunkSize(c.strategySize(chunk));
		} catch (e:Dynamic) {
			defaultControllerError(c, e);
			throw e;
		}
		c.queue.enqueue(chunk, chunkSize);
		defaultCallPullIfNeeded(c);
	}

	static function defaultControllerClose(c:JsReadableDefaultController):Void {
		c.closeRequested = true;
		if (c.queue.isEmpty()) {
			c.pullAlgorithm = null;
			c.cancelAlgorithm = null;
			readableClose(c.stream);
		}
	}

	static function defaultControllerError(c:JsReadableDefaultController, e:Dynamic):Void {
		if (c.stream.state != R_READABLE) return;
		c.queue.reset();
		c.pullAlgorithm = null;
		c.cancelAlgorithm = null;
		readableError(c.stream, e);
	}

	static function defaultShouldCallPull(c:JsReadableDefaultController):Bool {
		var s = c.stream;
		if (!defaultCanCloseOrEnqueue(c) || !c.started) return false;
		if (s.reader != null && Std.isOfType(s.reader, JsReadableDefaultReader)) {
			var r:JsReadableDefaultReader = cast s.reader;
			if (r.readHead < r.readRequests.length) return true;
		}
		var ds = c.strategyHWM - c.queue.totalSize;
		return ds > 0;
	}

	static function defaultCallPullIfNeeded(c:JsReadableDefaultController):Void {
		if (!defaultShouldCallPull(c)) return;
		if (c.pulling) {
			c.pullAgain = true;
			return;
		}
		c.pulling = true;
		var p = c.pullAlgorithm != null ? c.pullAlgorithm() : resolved(undef());
		upon(p, _ -> {
			c.pulling = false;
			if (c.pullAgain) {
				c.pullAgain = false;
				defaultCallPullIfNeeded(c);
			}
		}, e -> defaultControllerError(c, e));
	}

	// ---- ReadableStream byte controller algorithms ----

	static function setupByteControllerFromSource(stream:JsReadableStream, src:Dynamic, hwm:Float):Void {
		var startFn = getMethod(src, "start");
		var pullFn = getMethod(src, "pull");
		var cancelFn = getMethod(src, "cancel");
		var autoAlloc = 0;
		var aaVal = src != null ? getNamed(src, "autoAllocateChunkSize") : undef();
		if (!same(aaVal, undef())) {
			var n = Seed.numeric(aaVal);
			if (!Math.isFinite(n) || n <= 0 || Math.ffloor(n) != n)
				error("TypeError", "autoAllocateChunkSize must be a positive integer");
			autoAlloc = Std.int(n);
		}
		var ctrl = new JsReadableByteController(ByteControllerProto);
		ctrl.stream = stream;
		ctrl.strategyHWM = hwm;
		ctrl.autoAllocateChunkSize = autoAlloc;
		ctrl.pullAlgorithm = pullFn != null ? () -> promiseCall(pullFn, src, [ctrl]) : () -> resolved(undef());
		ctrl.cancelAlgorithm = cancelFn != null ? reason -> promiseCall(cancelFn, src, [reason]) : _ -> resolved(undef());
		stream.byteController = ctrl;

		var startResult:Dynamic = startFn != null ? call(startFn, src, [ctrl]) : undef();
		upon(resolved(startResult), _ -> {
			ctrl.started = true;
			byteCallPullIfNeeded(ctrl);
		}, r -> byteControllerError(ctrl, r));
	}

	static function byteControllerDesiredSize(c:JsReadableByteController):Dynamic {
		if (c.stream.state == R_ERRORED) return null;
		if (c.stream.state == R_CLOSED) return 0.0;
		return c.strategyHWM - c.queueTotalSize;
	}

	static function byteInvalidateBYOBRequest(c:JsReadableByteController):Void {
		if (c.byobRequest != null) {
			c.byobRequest.controller = null;
			c.byobRequest.view = null;
			c.byobRequest = null;
		}
	}

	static function byteControllerGetBYOBRequest(c:JsReadableByteController):Dynamic {
		if (c.byobRequest == null && c.pendingPullIntos.length == 0 && c.autoAllocateChunkSize > 0 && c.stream.state == R_READABLE && !c.closeRequested) {
			var s = c.stream;
			var hasDefaultRead = s.reader != null && Std.isOfType(s.reader, JsReadableDefaultReader)
				&& (cast s.reader : JsReadableDefaultReader).readHead < (cast s.reader : JsReadableDefaultReader).readRequests.length;
			if (hasDefaultRead) {
				if (Buffers.BufferProto == null) Builtins.installBuffers();
				var ab = new JsBuffer(Buffers.BufferProto, Bytes.alloc(c.autoAllocateChunkSize), c.autoAllocateChunkSize, false);
				c.pendingPullIntos.push(new PullIntoDescriptor(ab, c.autoAllocateChunkSize, 0, c.autoAllocateChunkSize, 1, 1, TypedArrays.UINT8, READER_DEFAULT));
			}
		}
		if (c.byobRequest == null && c.pendingPullIntos.length > 0) {
			var first = c.pendingPullIntos[0];
			var view = makeUint8Array(first.buffer, first.byteOffset + first.bytesFilled, first.byteLength - first.bytesFilled);
			var req = new JsBYOBRequest(BYOBRequestProto);
			req.controller = c;
			req.view = view;
			c.byobRequest = req;
		}
		return c.byobRequest == null ? null : c.byobRequest;
	}

	static function byteEnqueueChunkToQueue(c:JsReadableByteController, buf:JsBuffer, byteOffset:Int, byteLength:Int):Void {
		c.queue.push(new ByteQueueEntry(buf, byteOffset, byteLength));
		c.queueTotalSize += byteLength;
	}

	static function byteEnqueueClonedToQueueFront(c:JsReadableByteController, buf:JsBuffer, byteOffset:Int, byteLength:Int):Void {
		var copy = cloneBytes(buf.data, byteOffset, byteLength);
		c.queue.unshift(new ByteQueueEntry(copy, 0, byteLength));
		c.queueTotalSize += byteLength;
	}

	static function byteControllerEnqueue(c:JsReadableByteController, chunk:Dynamic):Void {
		var s = c.stream;
		var buf = viewBuffer(chunk);
		var offset = viewByteOffset(chunk);
		var len = viewByteLength(chunk);
		var transferred = transferBuffer(buf);

		if (c.pendingPullIntos.length > 0) {
			var first = c.pendingPullIntos[0];
			if (first.buffer.data == null) error("TypeError", "The BYOB request's buffer has been detached");
			byteInvalidateBYOBRequest(c);
			first.buffer = transferBuffer(first.buffer);
			if (first.readerType == READER_NONE) {
				c.pendingPullIntos.shift();
				if (first.bytesFilled > 0) {
					byteEnqueueClonedToQueueFront(c, first.buffer, first.byteOffset, first.bytesFilled);
				}
			}
		}

		if (s.reader != null && Std.isOfType(s.reader, JsReadableDefaultReader)) {
			var r:JsReadableDefaultReader = cast s.reader;
			byteInvalidateBYOBRequest(c);
			c.pendingPullIntos = [];
			byteProcessReadRequestsUsingQueue(c, r);
			if (r.readHead < r.readRequests.length) {
				var req = shiftDefaultReadRequest(r);
				fulfillReadChunk(req, makeUint8Array(transferred, offset, len));
			} else {
				byteEnqueueChunkToQueue(c, transferred, offset, len);
			}
		} else if (s.reader != null && Std.isOfType(s.reader, JsReadableBYOBReader)) {
			byteEnqueueChunkToQueue(c, transferred, offset, len);
			byteProcessPullIntoDescriptorsUsingQueue(c);
		} else {
			byteEnqueueChunkToQueue(c, transferred, offset, len);
		}
		byteCallPullIfNeeded(c);
	}

	static function byteProcessReadRequestsUsingQueue(c:JsReadableByteController, r:JsReadableDefaultReader):Void {
		while (r.readHead < r.readRequests.length && c.queue.length > 0) {
			var entry = c.queue.shift();
			c.queueTotalSize -= entry.byteLength;
			if (c.queue.length == 0) c.queueTotalSize = 0.0;
			var req = shiftDefaultReadRequest(r);
			fulfillReadChunk(req, makeUint8Array(entry.buffer, entry.byteOffset, entry.byteLength));
			if (c.closeRequested && c.queue.length == 0) {
				c.pullAlgorithm = null;
				c.cancelAlgorithm = null;
				readableClose(c.stream);
				return;
			}
		}
	}

	static function byteFillPullIntoFromQueue(c:JsReadableByteController, desc:PullIntoDescriptor):Bool {
		var maxBytesToCopy = c.queueTotalSize < (desc.byteLength - desc.bytesFilled) ? Std.int(c.queueTotalSize) : (desc.byteLength - desc.bytesFilled);
		var maxBytesFilled = desc.bytesFilled + maxBytesToCopy;
		var totalBytesToCopyRemaining = maxBytesToCopy;
		var ready = false;
		var remainderBytes = maxBytesFilled % desc.elementSize;
		var maxAlignedBytes = maxBytesFilled - remainderBytes;
		if (maxAlignedBytes >= desc.minimumFill) {
			totalBytesToCopyRemaining = maxAlignedBytes - desc.bytesFilled;
			ready = true;
		}
		while (totalBytesToCopyRemaining > 0 && c.queue.length > 0) {
			var head = c.queue[0];
			var bytesToCopy = totalBytesToCopyRemaining < head.byteLength ? totalBytesToCopyRemaining : head.byteLength;
			desc.buffer.data.blit(desc.byteOffset + desc.bytesFilled, head.buffer.data, head.byteOffset, bytesToCopy);
			if (head.byteLength == bytesToCopy) {
				c.queue.shift();
			} else {
				head.byteOffset += bytesToCopy;
				head.byteLength -= bytesToCopy;
			}
			c.queueTotalSize -= bytesToCopy;
			if (c.queue.length == 0) c.queueTotalSize = 0.0;
			desc.bytesFilled += bytesToCopy;
			totalBytesToCopyRemaining -= bytesToCopy;
		}
		return ready;
	}

	static function byteCommitPullInto(s:JsReadableStream, desc:PullIntoDescriptor):Void {
		var done = false;
		if (s.state == R_CLOSED) done = true;
		var filledView = makeView(transferBuffer(desc.buffer), desc.byteOffset, desc.bytesFilled, desc.viewKind);
		if (desc.readerType == READER_DEFAULT) {
			var r:JsReadableDefaultReader = cast s.reader;
			var req = shiftDefaultReadRequest(r);
			if (done) fulfillReadClose(req) else fulfillReadChunk(req, filledView);
		} else if (desc.readerType == READER_BYOB) {
			var r:JsReadableBYOBReader = cast s.reader;
			var req = shiftBYOBReadIntoRequest(r);
			Promises.resolve(req.promise, iterResult(filledView, done));
		}
	}

	static function byteProcessPullIntoDescriptorsUsingQueue(c:JsReadableByteController):Void {
		while (c.pendingPullIntos.length > 0 && c.queueTotalSize > 0) {
			var first = c.pendingPullIntos[0];
			if (byteFillPullIntoFromQueue(c, first)) {
				c.pendingPullIntos.shift();
				byteInvalidateBYOBRequest(c);
				byteCommitPullInto(c.stream, first);
				if (c.closeRequested && c.queueTotalSize == 0) {
					c.pullAlgorithm = null;
					c.cancelAlgorithm = null;
					readableClose(c.stream);
					return;
				}
			} else {
				break;
			}
		}
	}

	static function byteControllerRespondInternal(c:JsReadableByteController, bytesWritten:Int):Void {
		var first = c.pendingPullIntos[0];
		byteInvalidateBYOBRequest(c);
		var s = c.stream;
		if (s.state == R_CLOSED) {
			if (first.readerType == READER_NONE) {
				c.pendingPullIntos.shift();
			}
			while (c.pendingPullIntos.length > 0) {
				var d = c.pendingPullIntos.shift();
				if (d.readerType == READER_BYOB && s.reader != null && Std.isOfType(s.reader, JsReadableBYOBReader)) {
					var r:JsReadableBYOBReader = cast s.reader;
					if (r.readIntoHead < r.readIntoRequests.length) byteCommitPullInto(s, d);
				}
			}
			return;
		}
		first.buffer = transferBuffer(first.buffer);
		first.bytesFilled += bytesWritten;
		if (first.readerType == READER_NONE) {
			c.pendingPullIntos.shift();
			c.queue.unshift(new ByteQueueEntry(first.buffer, first.byteOffset, first.bytesFilled));
			c.queueTotalSize += first.bytesFilled;
			if (s.reader != null && Std.isOfType(s.reader, JsReadableDefaultReader)) {
				var r:JsReadableDefaultReader = cast s.reader;
				byteProcessReadRequestsUsingQueue(c, r);
				if (r.readHead >= r.readRequests.length) c.pendingPullIntos = [];
			} else {
				byteProcessPullIntoDescriptorsUsingQueue(c);
			}
			byteCallPullIfNeeded(c);
			return;
		}
		if (first.bytesFilled >= first.minimumFill) {
			c.pendingPullIntos.shift();
			var remainderSize = first.bytesFilled % first.elementSize;
			if (remainderSize > 0) {
				var end = first.byteOffset + first.bytesFilled;
				byteEnqueueClonedToQueueFront(c, first.buffer, end - remainderSize, remainderSize);
			}
			first.bytesFilled -= remainderSize;
			byteCommitPullInto(s, first);
			byteProcessPullIntoDescriptorsUsingQueue(c);
		}
		byteCallPullIfNeeded(c);
	}

	static function byteControllerClose(c:JsReadableByteController):Void {
		var s = c.stream;
		if (c.queueTotalSize > 0) {
			c.closeRequested = true;
			return;
		}
		if (c.pendingPullIntos.length > 0) {
			var first = c.pendingPullIntos[0];
			if (first.bytesFilled % first.elementSize != 0) {
				var e = typeErr("Insufficient bytes to fill elements in the given buffer");
				byteControllerError(c, e);
				throw e;
			}
		}
		c.pullAlgorithm = null;
		c.cancelAlgorithm = null;
		readableClose(s);
	}

	static function byteControllerError(c:JsReadableByteController, e:Dynamic):Void {
		if (c.stream.state != R_READABLE) return;
		c.queue = [];
		c.queueTotalSize = 0.0;
		c.pendingPullIntos = [];
		byteInvalidateBYOBRequest(c);
		c.pullAlgorithm = null;
		c.cancelAlgorithm = null;
		readableError(c.stream, e);
	}

	static function byteShouldCallPull(c:JsReadableByteController):Bool {
		var s = c.stream;
		if (s.state != R_READABLE || c.closeRequested || !c.started) return false;
		if (s.reader != null && Std.isOfType(s.reader, JsReadableDefaultReader)) {
			var r:JsReadableDefaultReader = cast s.reader;
			if (r.readHead < r.readRequests.length) return true;
		}
		if (s.reader != null && Std.isOfType(s.reader, JsReadableBYOBReader)) {
			var r:JsReadableBYOBReader = cast s.reader;
			if (r.readIntoHead < r.readIntoRequests.length) return true;
		}
		return (c.strategyHWM - c.queueTotalSize) > 0;
	}

	static function byteCallPullIfNeeded(c:JsReadableByteController):Void {
		if (!byteShouldCallPull(c)) return;
		if (c.pulling) {
			c.pullAgain = true;
			return;
		}
		c.pulling = true;
		if (c.autoAllocateChunkSize > 0 && c.pendingPullIntos.length == 0) {
			if (Buffers.BufferProto == null) Builtins.installBuffers();
			var ab = new JsBuffer(Buffers.BufferProto, Bytes.alloc(c.autoAllocateChunkSize), c.autoAllocateChunkSize, false);
			var s = c.stream;
			var hasDefaultRead = s.reader != null && Std.isOfType(s.reader, JsReadableDefaultReader)
				&& (cast s.reader : JsReadableDefaultReader).readHead < (cast s.reader : JsReadableDefaultReader).readRequests.length;
			c.pendingPullIntos.push(new PullIntoDescriptor(ab, c.autoAllocateChunkSize, 0, c.autoAllocateChunkSize, 1, 1, TypedArrays.UINT8,
				hasDefaultRead ? READER_DEFAULT : READER_NONE));
		}
		var p = c.pullAlgorithm != null ? c.pullAlgorithm() : resolved(undef());
		upon(p, _ -> {
			c.pulling = false;
			if (c.pullAgain) {
				c.pullAgain = false;
				byteCallPullIfNeeded(c);
			}
		}, e -> byteControllerError(c, e));
	}

	// ---- ReadableStream core operations & readers ----

	static function readableClose(s:JsReadableStream):Void {
		if (s.state != R_READABLE) return;
		s.state = R_CLOSED;
		var reader = s.reader;
		if (reader == null) return;
		Promises.resolve(reader.closedPromise, undef());
		if (Std.isOfType(reader, JsReadableDefaultReader)) {
			var r:JsReadableDefaultReader = cast reader;
			while (r.readHead < r.readRequests.length) {
				var req = shiftDefaultReadRequest(r);
				fulfillReadClose(req);
			}
		}
	}

	static function readableError(s:JsReadableStream, e:Dynamic):Void {
		if (s.state != R_READABLE) return;
		s.state = R_ERRORED;
		s.storedError = e;
		var reader = s.reader;
		if (reader == null) return;
		Promises.reject(reader.closedPromise, e);
		markHandled(reader.closedPromise);
		if (Std.isOfType(reader, JsReadableDefaultReader)) {
			var r:JsReadableDefaultReader = cast reader;
			while (r.readHead < r.readRequests.length) {
				var req = shiftDefaultReadRequest(r);
				fulfillReadError(req, e);
			}
		} else if (Std.isOfType(reader, JsReadableBYOBReader)) {
			var r:JsReadableBYOBReader = cast reader;
			while (r.readIntoHead < r.readIntoRequests.length) {
				var req = shiftBYOBReadIntoRequest(r);
				Promises.reject(req.promise, e);
			}
		}
	}

	static function readableCancel(s:JsReadableStream, reason:Dynamic):JsPromise {
		s.disturbed = true;
		if (s.state == R_CLOSED) return resolved(undef());
		if (s.state == R_ERRORED) return rejected(s.storedError);
		readableClose(s);
		if (s.reader != null && Std.isOfType(s.reader, JsReadableBYOBReader)) {
			var r:JsReadableBYOBReader = cast s.reader;
			while (r.readIntoHead < r.readIntoRequests.length) {
				var req = shiftBYOBReadIntoRequest(r);
				Promises.resolve(req.promise, iterResult(undef(), true));
			}
		}
		var cancelP:JsPromise;
		if (s.defaultController != null) {
			var c = s.defaultController;
			c.queue.reset();
			var fn = c.cancelAlgorithm;
			c.pullAlgorithm = null;
			c.cancelAlgorithm = null;
			cancelP = fn != null ? fn(reason) : resolved(undef());
		} else {
			var c = s.byteController;
			c.queue = [];
			c.queueTotalSize = 0.0;
			c.pendingPullIntos = [];
			byteInvalidateBYOBRequest(c);
			var fn = c.cancelAlgorithm;
			c.pullAlgorithm = null;
			c.cancelAlgorithm = null;
			cancelP = fn != null ? fn(reason) : resolved(undef());
		}
		return transformP(cancelP, _ -> undef(), null);
	}

	static function setupReaderGeneric(reader:JsReaderBase, s:JsReadableStream):Void {
		reader.stream = s;
		s.reader = reader;
		if (s.state == R_READABLE) {
			reader.closedPromise = newPromise();
		} else if (s.state == R_CLOSED) {
			reader.closedPromise = resolved(undef());
		} else {
			reader.closedPromise = rejected(s.storedError);
			markHandled(reader.closedPromise);
		}
	}

	static function acquireDefaultReader(s:JsReadableStream, ?proto:JsObject):JsReadableDefaultReader {
		if (s.reader != null) return error("TypeError", "ReadableStream is locked to a reader");
		var r = new JsReadableDefaultReader(proto ?? DefaultReaderProto);
		setupReaderGeneric(r, s);
		return r;
	}

	static function acquireBYOBReader(s:JsReadableStream, ?proto:JsObject):JsReadableBYOBReader {
		if (s.byteController == null) return error("TypeError", "Cannot use a BYOB reader with a non-byte ReadableStream");
		if (s.reader != null) return error("TypeError", "ReadableStream is locked to a reader");
		var r = new JsReadableBYOBReader(proto ?? BYOBReaderProto);
		setupReaderGeneric(r, s);
		return r;
	}

	static function shiftDefaultReadRequest(r:JsReadableDefaultReader):ReadRequest {
		var req = r.readRequests[r.readHead++];
		if (r.readHead >= r.readRequests.length) {
			r.readHead = 0;
			r.readRequests.resize(0);
		}
		return req;
	}

	static function shiftBYOBReadIntoRequest(r:JsReadableBYOBReader):ReadRequest {
		var req = r.readIntoRequests[r.readIntoHead++];
		if (r.readIntoHead >= r.readIntoRequests.length) {
			r.readIntoHead = 0;
			r.readIntoRequests.resize(0);
		}
		return req;
	}

	static function fulfillReadChunk(req:ReadRequest, chunk:Dynamic):Void {
		if (req.promise != null) Promises.resolve(req.promise, iterResult(chunk, false))
		else if (req.onChunk != null) req.onChunk(chunk);
	}

	static function fulfillReadClose(req:ReadRequest):Void {
		if (req.promise != null) Promises.resolve(req.promise, iterResult(undef(), true))
		else if (req.onClose != null) req.onClose();
	}

	static function fulfillReadError(req:ReadRequest, e:Dynamic):Void {
		if (req.promise != null) Promises.reject(req.promise, e)
		else if (req.onError != null) req.onError(e);
	}

	static function defaultReaderReadInternal(
		r:JsReadableDefaultReader,
		onChunk:Dynamic->Void,
		onClose:Void->Void,
		onError:Dynamic->Void
	):Void {
		var s = r.stream;
		s.disturbed = true;
		if (s.state == R_CLOSED) {
			onClose();
			return;
		}
		if (s.state == R_ERRORED) {
			onError(s.storedError);
			return;
		}
		if (s.defaultController != null) {
			var c = s.defaultController;
			if (!c.queue.isEmpty()) {
				var chunk = c.queue.dequeue();
				if (c.closeRequested && c.queue.isEmpty()) {
					c.pullAlgorithm = null;
					c.cancelAlgorithm = null;
					readableClose(s);
				} else {
					defaultCallPullIfNeeded(c);
				}
				onChunk(chunk);
			} else {
				r.readRequests.push(new ReadRequest(null, onChunk, onClose, onError));
				defaultCallPullIfNeeded(c);
			}
		} else {
			var c = s.byteController;
			if (c.queueTotalSize > 0) {
				var entry = c.queue.shift();
				c.queueTotalSize -= entry.byteLength;
				if (c.queue.length == 0) c.queueTotalSize = 0.0;
				if (c.closeRequested && c.queue.length == 0) {
					c.pullAlgorithm = null;
					c.cancelAlgorithm = null;
					readableClose(s);
				} else {
					byteCallPullIfNeeded(c);
				}
				onChunk(makeUint8Array(entry.buffer, entry.byteOffset, entry.byteLength));
			} else {
				r.readRequests.push(new ReadRequest(null, onChunk, onClose, onError));
				byteCallPullIfNeeded(c);
			}
		}
	}

	static function defaultReaderRead(r:JsReadableDefaultReader):JsPromise {
		var s = r.stream;
		s.disturbed = true;
		if (s.state == R_CLOSED) return resolved(iterResult(undef(), true));
		if (s.state == R_ERRORED) return rejected(s.storedError);
		var p = newPromise();
		if (s.defaultController != null) {
			var c = s.defaultController;
			if (!c.queue.isEmpty()) {
				var chunk = c.queue.dequeue();
				if (c.closeRequested && c.queue.isEmpty()) {
					c.pullAlgorithm = null;
					c.cancelAlgorithm = null;
					readableClose(s);
				} else {
					defaultCallPullIfNeeded(c);
				}
				Promises.resolve(p, iterResult(chunk, false));
			} else {
				r.readRequests.push(new ReadRequest(p));
				defaultCallPullIfNeeded(c);
			}
		} else {
			var c = s.byteController;
			if (c.queueTotalSize > 0) {
				var entry = c.queue.shift();
				c.queueTotalSize -= entry.byteLength;
				if (c.queue.length == 0) c.queueTotalSize = 0.0;
				if (c.closeRequested && c.queue.length == 0) {
					c.pullAlgorithm = null;
					c.cancelAlgorithm = null;
					readableClose(s);
				} else {
					byteCallPullIfNeeded(c);
				}
				Promises.resolve(p, iterResult(makeUint8Array(entry.buffer, entry.byteOffset, entry.byteLength), false));
			} else {
				r.readRequests.push(new ReadRequest(p));
				byteCallPullIfNeeded(c);
			}
		}
		return p;
	}

	static function byobReaderRead(r:JsReadableBYOBReader, view:Dynamic, min:Int):JsPromise {
		var s = r.stream;
		s.disturbed = true;
		if (s.state == R_ERRORED) return rejected(s.storedError);
		var c = s.byteController;
		var elemSize = viewElementSize(view);
		var vKind = viewKindOf(view);
		var vOffset = viewByteOffset(view);
		var vLen = viewByteLength(view);
		var buf = viewBuffer(view);
		var bufLen = buf.length();
		var minFill = min * elemSize;

		if (s.state == R_CLOSED) {
			var transferred = transferBuffer(buf);
			var emptyView = makeView(transferred, vOffset, 0, vKind);
			return resolved(iterResult(emptyView, true));
		}

		var transferred = transferBuffer(buf);
		var desc = new PullIntoDescriptor(transferred, bufLen, vOffset, vLen, minFill, elemSize, vKind, READER_BYOB);

		if (c.pendingPullIntos.length > 0) {
			c.pendingPullIntos.push(desc);
			var p = newPromise();
			r.readIntoRequests.push(new ReadRequest(p));
			byteCallPullIfNeeded(c);
			return p;
		}

		if (c.queueTotalSize > 0) {
			if (byteFillPullIntoFromQueue(c, desc)) {
				var filledView = makeView(transferBuffer(desc.buffer), desc.byteOffset, desc.bytesFilled, desc.viewKind);
				if (c.closeRequested && c.queueTotalSize == 0) {
					c.pullAlgorithm = null;
					c.cancelAlgorithm = null;
					readableClose(s);
				} else {
					byteCallPullIfNeeded(c);
				}
				return resolved(iterResult(filledView, false));
			}
			if (c.closeRequested) {
				var e = typeErr("Insufficient bytes to fill elements in the given buffer");
				byteControllerError(c, e);
				return rejected(e);
			}
		}

		c.pendingPullIntos.push(desc);
		var p = newPromise();
		r.readIntoRequests.push(new ReadRequest(p));
		byteCallPullIfNeeded(c);
		return p;
	}

	static function readerCancel(r:JsReaderBase, reason:Dynamic):JsPromise
		return readableCancel(r.stream, reason);

	static function releaseReaderGeneric(r:JsReaderBase):Void {
		var s = r.stream;
		if (s == null) return;
		var e = typeErr("Reader was released and can no longer be used to monitor the stream's closedness");
		if (s.state == R_READABLE) {
			Promises.reject(r.closedPromise, e);
		} else {
			r.closedPromise = rejected(e);
		}
		markHandled(r.closedPromise);
		s.reader = null;
		r.stream = null;
	}

	static function defaultReaderReleaseLock(r:JsReadableDefaultReader):Void {
		if (r.stream == null) return;
		var s = r.stream;
		var e = typeErr("Reader lock was released");
		while (r.readHead < r.readRequests.length) {
			var req = shiftDefaultReadRequest(r);
			fulfillReadError(req, e);
		}
		if (s.byteController != null) {
			for (d in s.byteController.pendingPullIntos) d.readerType = READER_NONE;
		}
		releaseReaderGeneric(r);
	}

	static function byobReaderReleaseLock(r:JsReadableBYOBReader):Void {
		if (r.stream == null) return;
		var s = r.stream;
		var e = typeErr("Reader lock was released");
		while (r.readIntoHead < r.readIntoRequests.length) {
			var req = shiftBYOBReadIntoRequest(r);
			Promises.reject(req.promise, e);
		}
		if (s.byteController != null) {
			for (d in s.byteController.pendingPullIntos) d.readerType = READER_NONE;
		}
		releaseReaderGeneric(r);
	}

	// ---- ReadableStream.from(iterable) ----

	static function readableStreamFromIterable(asyncIterable:Dynamic):JsReadableStream {
		if (!isObject(asyncIterable)) return error("TypeError", "ReadableStream.from requires an object");
		var iter:Dynamic;
		var isSync = false;
		var asyncMethod = getKey(asyncIterable, Symbols.asyncIterator, asyncIterable);
		if (!same(asyncMethod, undef()) && asyncMethod != null) {
			if (!isCallable(asyncMethod)) return error("TypeError", "Symbol.asyncIterator is not a function");
			iter = call(asyncMethod, asyncIterable, []);
			if (!isObject(iter)) return error("TypeError", "Async iterator is not an object");
		} else {
			isSync = true;
			var syncMethod = getKey(asyncIterable, Symbols.iterator, asyncIterable);
			if (!isCallable(syncMethod)) return error("TypeError", "Symbol.iterator is not a function");
			iter = call(syncMethod, asyncIterable, []);
			if (!isObject(iter)) return error("TypeError", "Iterator is not an object");
		}
		var nextMethod = getNamed(iter, "next");
		if (!isCallable(nextMethod)) return error("TypeError", "Iterator next is not a function");

		var ctrl:JsReadableDefaultController = null;
		return createReadableDefault(
			c -> {
				ctrl = c;
				return resolved(undef());
			},
			() -> {
				var nextP = promiseCall(nextMethod, iter, []);
				var p = newPromise();
				upon(nextP, res -> {
					if (!isObject(res)) {
						Promises.reject(p, typeErr("Iterator result is not an object"));
						return;
					}
					var done:Bool;
					try done = Seed.truth(getNamed(res, "done")) catch (e:Dynamic) {
						Promises.reject(p, e);
						return;
					}
					if (done) {
						defaultControllerClose(ctrl);
						Promises.resolve(p, undef());
						return;
					}
					var val:Dynamic;
					try val = getNamed(res, "value") catch (e:Dynamic) {
						Promises.reject(p, e);
						return;
					}
					if (isSync) {
						upon(resolved(val), awaited -> {
							try {
								defaultControllerEnqueue(ctrl, awaited);
								Promises.resolve(p, undef());
							} catch (e:Dynamic) {
								Promises.reject(p, e);
							}
						}, e -> {
							// Async-from-sync iterator closes the underlying sync iterator on rejected value.
							try {
								var retFn = getNamed(iter, "return");
								if (isCallable(retFn)) call(retFn, iter, []);
							} catch (_:Dynamic) {}
							Promises.reject(p, e);
						});
					} else {
						try {
							defaultControllerEnqueue(ctrl, val);
							Promises.resolve(p, undef());
						} catch (e:Dynamic) {
							Promises.reject(p, e);
						}
					}
				}, e -> Promises.reject(p, e));
				return p;
			},
			reason -> {
				var retMethod:Dynamic;
				try retMethod = getNamed(iter, "return") catch (e:Dynamic) return rejected(e);
				if (same(retMethod, undef()) || retMethod == null) return resolved(undef());
				if (!isCallable(retMethod)) return rejected(typeErr("Iterator return is not a function"));
				return transformP(promiseCall(retMethod, iter, [reason]), res -> {
					if (!isObject(res)) throw typeErr("Iterator return result is not an object");
					return undef();
				}, null);
			},
			0.0,
			_ -> 1.0
		);
	}

	// ---- ReadableStream.prototype.tee() ----

	static function readableTee(s:JsReadableStream):Array<JsReadableStream> {
		if (s.byteController != null) return readableByteTee(s);
		var reader = acquireDefaultReader(s);
		var reading = false;
		var readAgain = false;
		var canceled1 = false;
		var canceled2 = false;
		var reason1:Dynamic = undef();
		var reason2:Dynamic = undef();
		var cancelPromise = newPromise();
		var ctrl1:JsReadableDefaultController = null;
		var ctrl2:JsReadableDefaultController = null;

		function pullAlgorithm():JsPromise {
			if (reading) {
				readAgain = true;
				return resolved(undef());
			}
			reading = true;
			defaultReaderReadInternal(reader, value -> {
				upon(resolved(undef()), _ -> {
					reading = false;
					readAgain = false;
					if (!canceled1) defaultControllerEnqueue(ctrl1, value);
					if (!canceled2) defaultControllerEnqueue(ctrl2, value);
					if (readAgain) {
						pullAlgorithm();
					}
				}, null);
			}, () -> {
				upon(resolved(undef()), _ -> {
					reading = false;
					readAgain = false;
					if (!canceled1) defaultControllerClose(ctrl1);
					if (!canceled2) defaultControllerClose(ctrl2);
					if (!canceled1 || !canceled2) Promises.resolve(cancelPromise, undef());
				}, null);
			}, e -> {
				reading = false;
				if (!canceled1) defaultControllerError(ctrl1, e);
				if (!canceled2) defaultControllerError(ctrl2, e);
			});
			return resolved(undef());
		}

		function cancel1(reason:Dynamic):JsPromise {
			canceled1 = true;
			reason1 = reason;
			if (canceled2) {
				var p = readableCancel(s, array([reason1, reason2]));
				upon(p, _ -> Promises.resolve(cancelPromise, undef()), e -> Promises.reject(cancelPromise, e));
			}
			return cancelPromise;
		}

		function cancel2(reason:Dynamic):JsPromise {
			canceled2 = true;
			reason2 = reason;
			if (canceled1) {
				var p = readableCancel(s, array([reason1, reason2]));
				upon(p, _ -> Promises.resolve(cancelPromise, undef()), e -> Promises.reject(cancelPromise, e));
			}
			return cancelPromise;
		}

		var branch1 = createReadableDefault(c -> {
			ctrl1 = c;
			return resolved(undef());
		}, pullAlgorithm, cancel1, 1.0, _ -> 1.0);

		var branch2 = createReadableDefault(c -> {
			ctrl2 = c;
			return resolved(undef());
		}, pullAlgorithm, cancel2, 1.0, _ -> 1.0);

		upon(reader.closedPromise, null, e -> {
			if (!canceled1) defaultControllerError(ctrl1, e);
			if (!canceled2) defaultControllerError(ctrl2, e);
			if (!canceled1 || !canceled2) Promises.resolve(cancelPromise, undef());
		});

		return [branch1, branch2];
	}

	static function createReadableByte(pullAlgo:Void->JsPromise, cancelAlgo:Dynamic->JsPromise):JsReadableStream {
		var s = new JsReadableStream(ReadableProto);
		var c = new JsReadableByteController(ByteControllerProto);
		c.stream = s;
		c.strategyHWM = 0.0;
		c.started = true;
		c.pullAlgorithm = pullAlgo;
		c.cancelAlgorithm = cancelAlgo;
		s.byteController = c;
		return s;
	}

	static function readableByteTee(s:JsReadableStream):Array<JsReadableStream> {
		var reader:JsReaderBase = acquireDefaultReader(s);
		var reading = false;
		var readAgainForBranch1 = false;
		var readAgainForBranch2 = false;
		var canceled1 = false;
		var canceled2 = false;
		var reason1:Dynamic = undef();
		var reason2:Dynamic = undef();
		var cancelPromise = newPromise();
		var branch1:JsReadableStream = null;
		var branch2:JsReadableStream = null;
		var ctrl1:JsReadableByteController = null;
		var ctrl2:JsReadableByteController = null;

		function cloneChunkView(v:Dynamic):JsTypedArray {
			var buf = viewBuffer(v);
			var off = viewByteOffset(v);
			var len = viewByteLength(v);
			return makeUint8Array(cloneBytes(buf.data, off, len), 0, len);
		}

		function forwardReaderError(thisReader:JsReaderBase):Void {
			upon(thisReader.closedPromise, null, e -> {
				if (thisReader != reader) return;
				byteControllerError(ctrl1, e);
				byteControllerError(ctrl2, e);
				if (!canceled1 || !canceled2) Promises.resolve(cancelPromise, undef());
			});
		}

		var pull1Algorithm:Void->JsPromise = null;
		var pull2Algorithm:Void->JsPromise = null;

		function pullWithDefaultReader():Void {
			if (Std.isOfType(reader, JsReadableBYOBReader)) {
				byobReaderReleaseLock(cast reader);
				reader = acquireDefaultReader(s);
				forwardReaderError(reader);
			}
			upon(defaultReaderRead(cast reader), res -> {
				readAgainForBranch1 = false;
				readAgainForBranch2 = false;
				var done = Seed.truth(getNamed(res, "done"));
				if (done) {
					if (!canceled1) {
						try byteControllerClose(ctrl1) catch (_:Dynamic) {}
						if (ctrl1.pendingPullIntos.length > 0) byteControllerRespondInternal(ctrl1, 0);
					}
					if (!canceled2) {
						try byteControllerClose(ctrl2) catch (_:Dynamic) {}
						if (ctrl2.pendingPullIntos.length > 0) byteControllerRespondInternal(ctrl2, 0);
					}
					if (!canceled1 || !canceled2) Promises.resolve(cancelPromise, undef());
					reading = false;
					return;
				}
				var value = getNamed(res, "value");
				var value1:Dynamic = value;
				var value2:Dynamic = value;
				if (!canceled1 && !canceled2) {
					try {
						value2 = cloneChunkView(value);
					} catch (e:Dynamic) {
						byteControllerError(ctrl1, e);
						byteControllerError(ctrl2, e);
						upon(readableCancel(s, e), _ -> Promises.resolve(cancelPromise, undef()), err -> Promises.reject(cancelPromise, err));
						reading = false;
						return;
					}
				}
				if (!canceled1) byteControllerEnqueue(ctrl1, value1);
				if (!canceled2) byteControllerEnqueue(ctrl2, value2);
				reading = false;
				if (readAgainForBranch1) pull1Algorithm()
				else if (readAgainForBranch2) pull2Algorithm();
			}, _ -> {
				reading = false;
			});
		}

		function pullWithBYOBReader(view:JsTypedArray, forBranch2:Bool):Void {
			if (Std.isOfType(reader, JsReadableDefaultReader)) {
				defaultReaderReleaseLock(cast reader);
				reader = acquireBYOBReader(s);
				forwardReaderError(reader);
			}
			var byobCtrl = forBranch2 ? ctrl2 : ctrl1;
			var otherCtrl = forBranch2 ? ctrl1 : ctrl2;
			upon(byobReaderRead(cast reader, view, 1), res -> {
				readAgainForBranch1 = false;
				readAgainForBranch2 = false;
				var byobCanceled = forBranch2 ? canceled2 : canceled1;
				var otherCanceled = forBranch2 ? canceled1 : canceled2;
				var done = Seed.truth(getNamed(res, "done"));
				var value = getNamed(res, "value");
				if (done) {
					if (!byobCanceled) {
						try byteControllerClose(byobCtrl) catch (_:Dynamic) {}
					}
					if (!otherCanceled) {
						try byteControllerClose(otherCtrl) catch (_:Dynamic) {}
					}
					if (value != null && !same(value, undef())) {
						if (!byobCanceled && byobCtrl.pendingPullIntos.length > 0) {
							byobCtrl.pendingPullIntos[0].buffer = transferBuffer(viewBuffer(value));
							byteControllerRespondInternal(byobCtrl, 0);
						}
						if (!otherCanceled && otherCtrl.pendingPullIntos.length > 0) {
							byteControllerRespondInternal(otherCtrl, 0);
						}
					}
					if (!byobCanceled || !otherCanceled) Promises.resolve(cancelPromise, undef());
					reading = false;
					return;
				}
				var clonedChunk:Dynamic = null;
				if (!otherCanceled) {
					try {
						clonedChunk = cloneChunkView(value);
					} catch (e:Dynamic) {
						byteControllerError(ctrl1, e);
						byteControllerError(ctrl2, e);
						upon(readableCancel(s, e), _ -> Promises.resolve(cancelPromise, undef()), err -> Promises.reject(cancelPromise, err));
						reading = false;
						return;
					}
				}
				if (!byobCanceled) {
					if (byobCtrl.pendingPullIntos.length > 0) {
						var vLen = viewByteLength(value);
						var first = byobCtrl.pendingPullIntos[0];
						first.buffer = transferBuffer(viewBuffer(value));
						byteControllerRespondInternal(byobCtrl, vLen);
					} else {
						byteControllerEnqueue(byobCtrl, value);
					}
				}
				if (!otherCanceled) byteControllerEnqueue(otherCtrl, clonedChunk);
				reading = false;
				if (readAgainForBranch1) pull1Algorithm()
				else if (readAgainForBranch2) pull2Algorithm();
			}, _ -> {
				reading = false;
			});
		}

		pull1Algorithm = () -> {
			if (reading) {
				readAgainForBranch1 = true;
				return resolved(undef());
			}
			reading = true;
			var req = byteControllerGetBYOBRequest(ctrl1);
			if (req == null) pullWithDefaultReader() else pullWithBYOBReader((cast req : JsBYOBRequest).view, false);
			return resolved(undef());
		};

		pull2Algorithm = () -> {
			if (reading) {
				readAgainForBranch2 = true;
				return resolved(undef());
			}
			reading = true;
			var req = byteControllerGetBYOBRequest(ctrl2);
			if (req == null) pullWithDefaultReader() else pullWithBYOBReader((cast req : JsBYOBRequest).view, true);
			return resolved(undef());
		};

		function cancel1(reason:Dynamic):JsPromise {
			canceled1 = true;
			reason1 = reason;
			if (canceled2) {
				var p = readableCancel(s, array([reason1, reason2]));
				upon(p, _ -> Promises.resolve(cancelPromise, undef()), e -> Promises.reject(cancelPromise, e));
			}
			return cancelPromise;
		}

		function cancel2(reason:Dynamic):JsPromise {
			canceled2 = true;
			reason2 = reason;
			if (canceled1) {
				var p = readableCancel(s, array([reason1, reason2]));
				upon(p, _ -> Promises.resolve(cancelPromise, undef()), e -> Promises.reject(cancelPromise, e));
			}
			return cancelPromise;
		}

		branch1 = createReadableByte(pull1Algorithm, cancel1);
		ctrl1 = branch1.byteController;
		branch2 = createReadableByte(pull2Algorithm, cancel2);
		ctrl2 = branch2.byteController;

		forwardReaderError(reader);
		return [branch1, branch2];
	}

	// ---- ReadableStream.prototype.pipeTo() ----

	static function readablePipeTo(
		source:JsReadableStream,
		dest:JsWritableStream,
		preventClose:Bool,
		preventAbort:Bool,
		preventCancel:Bool,
		signal:Null<Abortable>
	):JsPromise {
		var reader = acquireDefaultReader(source);
		var writer = acquireWriter(dest);
		source.disturbed = true;

		var shuttingDown = false;
		var currentWrite:JsPromise = resolved(undef());
		var pipePromise = newPromise();
		var unlistenAbort:Null<() -> Void> = null;

		function finalize(isError:Bool, err:Dynamic):Void {
			if (unlistenAbort != null) {
				unlistenAbort();
				unlistenAbort = null;
			}
			writerReleaseLock(writer);
			defaultReaderReleaseLock(reader);
			if (isError) Promises.reject(pipePromise, err) else Promises.resolve(pipePromise, undef());
		}

		function waitForCurrentWrite():JsPromise {
			if (dest.state == W_WRITABLE && !writableCloseQueuedOrInFlight(dest)) return currentWrite;
			return resolved(undef());
		}

		function shutdownWithAction(action:Void->JsPromise, originalIsError:Bool, originalError:Dynamic):Void {
			if (shuttingDown) return;
			shuttingDown = true;
			function doAction():Void {
				var p = action();
				upon(p, _ -> finalize(originalIsError, originalError), newErr -> finalize(true, newErr));
			}
			var w = waitForCurrentWrite();
			if (w.state == 1) doAction() else upon(w, _ -> doAction(), _ -> doAction());
		}

		function shutdown(isError:Bool, err:Dynamic):Void {
			if (shuttingDown) return;
			shuttingDown = true;
			var w = waitForCurrentWrite();
			if (w.state == 1) finalize(isError, err) else upon(w, _ -> finalize(isError, err), _ -> finalize(isError, err));
		}

		if (signal != null) {
			function onAbort():Void {
				var err = abortReasonOf(signal);
				function runAbort():Void {
					var actions:Array<Void->JsPromise> = [];
					if (!preventAbort) {
						actions.push(() -> dest.state == W_WRITABLE ? writableAbort(dest, err) : resolved(undef()));
					}
					if (!preventCancel) {
						actions.push(() -> source.state == R_READABLE ? readableCancel(source, err) : resolved(undef()));
					}
					shutdownWithAction(() -> waitAll([for (a in actions) a()]), true, err);
				}
				if (!preventAbort && !dest.controller.started) {
					upon(resolved(undef()), _ -> runAbort(), null);
				} else {
					runAbort();
				}
			}
			if (signal.aborted) {
				onAbort();
				return pipePromise;
			}
			unlistenAbort = signal.onAbort(onAbort);
		}

		function checkDestClosing():Bool {
			if (writableCloseQueuedOrInFlight(dest) || dest.state == W_CLOSED) {
				var err = typeErr("The destination writable stream closed before all data could be piped to it");
				if (!preventCancel) shutdownWithAction(() -> readableCancel(source, err), true, err)
				else shutdown(true, err);
				return true;
			}
			return false;
		}

		var readInFlight = false;

		// Monitor error and close transitions on both endpoints.
		upon(reader.closedPromise, _ -> {
			if (readInFlight) return;
			if (!preventClose) shutdownWithAction(() -> writerCloseWithErrorPropagation(writer), false, undef())
			else shutdown(false, undef());
		}, e -> {
			if (!preventAbort) shutdownWithAction(() -> writableAbort(dest, e), true, e)
			else shutdown(true, e);
		});

		upon(writer.closedPromise, null, e -> {
			if (!preventCancel) shutdownWithAction(() -> readableCancel(source, e), true, e)
			else shutdown(true, e);
		});

		if (source.state == R_ERRORED) {
			var e = source.storedError;
			if (!preventAbort) shutdownWithAction(() -> writableAbort(dest, e), true, e)
			else shutdown(true, e);
			return pipePromise;
		}
		if (dest.state == W_ERRORED || dest.state == W_ERRORING) {
			var e = dest.storedError;
			if (!preventCancel) shutdownWithAction(() -> readableCancel(source, e), true, e)
			else shutdown(true, e);
			return pipePromise;
		}
		if (source.state == R_CLOSED) {
			if (!preventClose) shutdownWithAction(() -> writerCloseWithErrorPropagation(writer), false, undef())
			else shutdown(false, undef());
			return pipePromise;
		}
		if (checkDestClosing()) return pipePromise;

		function pump():Void {
			if (shuttingDown) return;
			if (checkDestClosing()) return;
			function doRead():Void {
				if (shuttingDown) return;
				if (checkDestClosing()) return;
				if (source.state == R_CLOSED) {
					if (!preventClose) shutdownWithAction(() -> writerCloseWithErrorPropagation(writer), false, undef())
					else shutdown(false, undef());
					return;
				}
				readInFlight = true;
				defaultReaderReadInternal(reader, chunk -> {
					readInFlight = false;
					if (shuttingDown) return;
					currentWrite = writerWrite(writer, chunk);
					markHandled(currentWrite);
					if (source.state == R_CLOSED) {
						if (!preventClose) shutdownWithAction(() -> writerCloseWithErrorPropagation(writer), false, undef())
						else shutdown(false, undef());
						return;
					}
					upon(resolved(undef()), _ -> pump(), null);
				}, () -> {
					readInFlight = false;
					if (shuttingDown) return;
					if (!preventClose) shutdownWithAction(() -> writerCloseWithErrorPropagation(writer), false, undef())
					else shutdown(false, undef());
				}, _ -> {
					readInFlight = false;
				});
			}
			if (writer.readyPromise.state == 1) doRead() else upon(writer.readyPromise, _ -> doRead(), _ -> {});
		}

		pump();
		return pipePromise;
	}

	// ---- WritableStream ----

	static function checkWritable(t:Dynamic):JsWritableStream {
		if (!Std.isOfType(t, JsWritableStream)) return error("TypeError", "Illegal invocation");
		return t;
	}

	static function checkWriter(t:Dynamic):JsWritableWriter {
		if (!Std.isOfType(t, JsWritableWriter)) return error("TypeError", "Illegal invocation");
		return t;
	}

	static function checkWritableController(t:Dynamic):JsWritableController {
		if (!Std.isOfType(t, JsWritableController)) return error("TypeError", "Illegal invocation");
		return t;
	}

	static function setupWritableStream():Void {
		WritableProto = new JsObject(Builtins.ObjectProto);
		WritableProto.setOwn(Symbols.toStringTag, "WritableStream", Attr.HIDDEN | Attr.READONLY);

		WritableWriterProto = new JsObject(Builtins.ObjectProto);
		WritableWriterProto.setOwn(Symbols.toStringTag, "WritableStreamDefaultWriter", Attr.HIDDEN | Attr.READONLY);

		WritableControllerProto = new JsObject(Builtins.ObjectProto);
		WritableControllerProto.setOwn(Symbols.toStringTag, "WritableStreamDefaultController", Attr.HIDDEN | Attr.READONLY);

		Builtins.constructor("WritableStream", 0, WritableProto, (_, a, nt) -> {
			if (same(nt, undef())) return error("TypeError", "Failed to construct 'WritableStream': Please use the 'new' operator");
			var sink = optionalObjectArg(arg(a, 0), "underlyingSink");
			var strat = optionalDict(arg(a, 1), "strategy");
			if (sink != null && !same(getNamed(sink, "type"), undef()))
				return error("RangeError", "Invalid WritableStream type");
			var sizeAlgo = extractSizeAlgorithm(strat);
			var hwm = extractHighWaterMark(strat, 1.0);
			var stream = new JsWritableStream(protoFrom(nt, WritableProto));
			setupWritableControllerFromSink(stream, sink, hwm, sizeAlgo);
			return stream;
		});

		Builtins.getter(WritableProto, "locked", t -> checkWritable(t).writer != null);
		Builtins.method(WritableProto, "abort", 0, (t, a, _) -> {
			if (!Std.isOfType(t, JsWritableStream)) return rejected(typeErr("Illegal invocation"));
			var s:JsWritableStream = t;
			if (s.writer != null) return rejected(typeErr("Cannot abort a locked WritableStream"));
			return writableAbort(s, arg(a, 0));
		});
		Builtins.method(WritableProto, "close", 0, (t, _, _) -> {
			if (!Std.isOfType(t, JsWritableStream)) return rejected(typeErr("Illegal invocation"));
			var s:JsWritableStream = t;
			if (s.writer != null) return rejected(typeErr("Cannot close a locked WritableStream"));
			if (writableCloseQueuedOrInFlight(s)) return rejected(typeErr("Cannot close an already-closing WritableStream"));
			return writableClose(s);
		});
		Builtins.method(WritableProto, "getWriter", 0, (t, _, _) -> acquireWriter(checkWritable(t)));

		// WritableStreamDefaultWriter
		Builtins.constructor("WritableStreamDefaultWriter", 1, WritableWriterProto, (_, a, nt) -> {
			if (same(nt, undef())) return error("TypeError", "Failed to construct 'WritableStreamDefaultWriter': Please use the 'new' operator");
			var s = arg(a, 0);
			if (!Std.isOfType(s, JsWritableStream)) return error("TypeError", "WritableStreamDefaultWriter requires a WritableStream");
			return acquireWriter(cast s, protoFrom(nt, WritableWriterProto));
		});
		Builtins.getter(WritableWriterProto, "closed", t -> checkWriter(t).closedPromise);
		Builtins.getter(WritableWriterProto, "ready", t -> checkWriter(t).readyPromise);
		Builtins.getter(WritableWriterProto, "desiredSize", t -> {
			var w = checkWriter(t);
			if (w.stream == null) return error("TypeError", "Cannot get desiredSize of a released writer");
			return writableDesiredSize(w.stream);
		});
		Builtins.method(WritableWriterProto, "abort", 0, (t, a, _) -> {
			if (!Std.isOfType(t, JsWritableWriter)) return rejected(typeErr("Illegal invocation"));
			var w:JsWritableWriter = t;
			if (w.stream == null) return rejected(typeErr("Cannot abort a released writer"));
			return writableAbort(w.stream, arg(a, 0));
		});
		Builtins.method(WritableWriterProto, "close", 0, (t, _, _) -> {
			if (!Std.isOfType(t, JsWritableWriter)) return rejected(typeErr("Illegal invocation"));
			var w:JsWritableWriter = t;
			if (w.stream == null) return rejected(typeErr("Cannot close a released writer"));
			if (writableCloseQueuedOrInFlight(w.stream)) return rejected(typeErr("Cannot close an already-closing WritableStream"));
			return writableClose(w.stream);
		});
		Builtins.method(WritableWriterProto, "releaseLock", 0, (t, _, _) -> {
			writerReleaseLock(checkWriter(t));
			return undef();
		});
		Builtins.method(WritableWriterProto, "write", 0, (t, a, _) -> {
			if (!Std.isOfType(t, JsWritableWriter)) return rejected(typeErr("Illegal invocation"));
			var w:JsWritableWriter = t;
			if (w.stream == null) return rejected(typeErr("Cannot write to a released writer"));
			return writerWrite(w, arg(a, 0));
		});

		// WritableStreamDefaultController
		Builtins.constructor("WritableStreamDefaultController", 0, WritableControllerProto, (_, _, _) -> error("TypeError", "Illegal constructor"));
		Builtins.getter(WritableControllerProto, "signal", t -> {
			var c = checkWritableController(t);
			ensureWritableSignal(c);
			return c.signalObj;
		});
		Builtins.method(WritableControllerProto, "error", 0, (t, a, _) -> {
			var c = checkWritableController(t);
			if (c.stream.state != W_WRITABLE) return undef();
			writableStartErroring(c.stream, arg(a, 0));
			return undef();
		});
	}

	static function ensureWritableSignal(c:JsWritableController):Void {
		if (c.signalObj == null) {
			var pair = createSignalPair();
			c.signalObj = pair.signal;
			c.abortTrigger = pair.abort;
		}
	}

	static function setupWritableControllerFromSink(stream:JsWritableStream, sink:Dynamic, hwm:Float, sizeAlgo:Dynamic->Float):Void {
		var startFn = getMethod(sink, "start");
		var writeFn = getMethod(sink, "write");
		var closeFn = getMethod(sink, "close");
		var abortFn = getMethod(sink, "abort");
		var ctrl = new JsWritableController(WritableControllerProto);
		ctrl.stream = stream;
		ctrl.strategyHWM = hwm;
		ctrl.strategySize = sizeAlgo;
		ctrl.writeAlgorithm = writeFn != null ? chunk -> promiseCall(writeFn, sink, [chunk, ctrl]) : _ -> resolved(undef());
		ctrl.closeAlgorithm = closeFn != null ? () -> promiseCall(closeFn, sink, []) : () -> resolved(undef());
		ctrl.abortAlgorithm = abortFn != null ? reason -> promiseCall(abortFn, sink, [reason]) : _ -> resolved(undef());
		stream.controller = ctrl;

		var backpressure = (hwm - ctrl.queue.totalSize) <= 0;
		writableUpdateBackpressure(stream, backpressure);

		var startResult:Dynamic = startFn != null ? call(startFn, sink, [ctrl]) : undef();
		upon(resolved(startResult), _ -> {
			ctrl.started = true;
			writableAdvanceQueueIfNeeded(ctrl);
		}, r -> {
			ctrl.started = true;
			writableDealWithRejection(stream, r);
		});
	}

	static function createWritable(
		startFn:JsWritableController->JsPromise,
		writeFn:Dynamic->JsPromise,
		closeFn:Void->JsPromise,
		abortFn:Dynamic->JsPromise,
		hwm:Float,
		sizeAlgo:Dynamic->Float
	):JsWritableStream {
		var stream = new JsWritableStream(WritableProto);
		var ctrl = new JsWritableController(WritableControllerProto);
		ctrl.stream = stream;
		ctrl.strategyHWM = hwm;
		ctrl.strategySize = sizeAlgo;
		ctrl.writeAlgorithm = writeFn;
		ctrl.closeAlgorithm = closeFn;
		ctrl.abortAlgorithm = abortFn;
		stream.controller = ctrl;
		writableUpdateBackpressure(stream, (hwm - ctrl.queue.totalSize) <= 0);
		var startP:JsPromise;
		if (startFn != null) {
			startP = newPromise();
			Promises.resolve(startP, startFn(ctrl));
		} else {
			startP = resolved(undef());
		}
		upon(startP, _ -> {
			ctrl.started = true;
			writableAdvanceQueueIfNeeded(ctrl);
		}, r -> {
			ctrl.started = true;
			writableDealWithRejection(stream, r);
		});
		return stream;
	}

	static inline function writableCloseQueuedOrInFlight(s:JsWritableStream):Bool
		return s.closeRequest != null || s.inFlightCloseRequest != null;

	static inline function writableHasInFlightOp(s:JsWritableStream):Bool
		return s.inFlightWriteRequest != null || s.inFlightCloseRequest != null;

	static function writableDesiredSize(s:JsWritableStream):Dynamic {
		if (s.state == W_ERRORED || s.state == W_ERRORING) return null;
		if (s.state == W_CLOSED) return 0.0;
		return s.controller.strategyHWM - s.controller.queue.totalSize;
	}

	static function acquireWriter(s:JsWritableStream, ?proto:JsObject):JsWritableWriter {
		if (s.writer != null) return error("TypeError", "WritableStream is locked to a writer");
		var w = new JsWritableWriter(proto ?? WritableWriterProto);
		w.stream = s;
		s.writer = w;
		switch s.state {
			case W_WRITABLE:
				w.readyPromise = (!writableCloseQueuedOrInFlight(s) && s.backpressure) ? newPromise() : resolved(undef());
				w.closedPromise = newPromise();
			case W_ERRORING:
				w.readyPromise = rejected(s.storedError);
				markHandled(w.readyPromise);
				w.closedPromise = newPromise();
			case W_CLOSED:
				w.readyPromise = resolved(undef());
				w.closedPromise = resolved(undef());
			case _: // W_ERRORED
				w.readyPromise = rejected(s.storedError);
				markHandled(w.readyPromise);
				w.closedPromise = rejected(s.storedError);
				markHandled(w.closedPromise);
		}
		return w;
	}

	static function writerReleaseLock(w:JsWritableWriter):Void {
		var s = w.stream;
		if (s == null) return;
		var e = typeErr("Writer was released and can no longer be used to monitor the stream's state");
		if (w.readyPromise.state == 0) Promises.reject(w.readyPromise, e) else w.readyPromise = rejected(e);
		markHandled(w.readyPromise);
		if (w.closedPromise.state == 0) Promises.reject(w.closedPromise, e) else w.closedPromise = rejected(e);
		markHandled(w.closedPromise);
		s.writer = null;
		w.stream = null;
	}

	static function writableUpdateBackpressure(s:JsWritableStream, backpressure:Bool):Void {
		var w = s.writer;
		if (w != null && backpressure != s.backpressure) {
			if (backpressure) {
				w.readyPromise = newPromise();
			} else {
				Promises.resolve(w.readyPromise, undef());
			}
		}
		s.backpressure = backpressure;
	}

	static function writableAbort(s:JsWritableStream, reason:Dynamic):JsPromise {
		if (s.state == W_CLOSED || s.state == W_ERRORED) return resolved(undef());
		var c = s.controller;
		ensureWritableSignal(c);
		c.abortTrigger(reason);
		if (s.state == W_CLOSED || s.state == W_ERRORED) return resolved(undef());
		if (s.pendingAbortRequest != null) return s.pendingAbortRequest.promise;
		var wasAlreadyErroring = s.state == W_ERRORING;
		var req:AbortRequest = {promise: newPromise(), reason: wasAlreadyErroring ? undef() : reason, wasAlreadyErroring: wasAlreadyErroring};
		s.pendingAbortRequest = req;
		if (!wasAlreadyErroring) writableStartErroring(s, reason);
		return req.promise;
	}

	static function writableClose(s:JsWritableStream):JsPromise {
		if (s.state == W_CLOSED || s.state == W_ERRORED)
			return rejected(typeErr("Cannot close a closed or errored WritableStream"));
		var p = newPromise();
		s.closeRequest = p;
		var w = s.writer;
		if (w != null && s.backpressure && s.state == W_WRITABLE) {
			Promises.resolve(w.readyPromise, undef());
		}
		s.controller.queue.enqueue(closeSentinel, 0.0);
		writableAdvanceQueueIfNeeded(s.controller);
		return p;
	}

	static function writerCloseWithErrorPropagation(w:JsWritableWriter):JsPromise {
		var s = w.stream;
		if (writableCloseQueuedOrInFlight(s) || s.state == W_CLOSED) return resolved(undef());
		if (s.state == W_ERRORED) return rejected(s.storedError);
		return writableClose(s);
	}

	static function writerWrite(w:JsWritableWriter, chunk:Dynamic):JsPromise {
		var s = w.stream;
		var c = s.controller;
		var chunkSize:Float;
		try {
			chunkSize = c.strategySize(chunk);
		} catch (e:Dynamic) {
			writableControllerErrorIfNeeded(c, e);
			return rejected(e);
		}
		if (s != w.stream) return rejected(typeErr("Writer lock was released during chunk size calculation"));
		if (s.state == W_ERRORED) return rejected(s.storedError);
		if (writableCloseQueuedOrInFlight(s) || s.state == W_CLOSED)
			return rejected(typeErr("Cannot write to a closing or closed WritableStream"));
		if (s.state == W_ERRORING) return rejected(s.storedError);

		var p = newPromise();
		s.writeRequests.push(p);
		try {
			validateChunkSize(chunkSize);
			c.queue.enqueue(chunk, chunkSize);
		} catch (e:Dynamic) {
			writableControllerErrorIfNeeded(c, e);
			return p;
		}
		if (s.state == W_WRITABLE && !writableCloseQueuedOrInFlight(s)) {
			writableUpdateBackpressure(s, (c.strategyHWM - c.queue.totalSize) <= 0);
		}
		writableAdvanceQueueIfNeeded(c);
		return p;
	}

	static function writableControllerErrorIfNeeded(c:JsWritableController, e:Dynamic):Void {
		if (c.stream.state == W_WRITABLE) writableStartErroring(c.stream, e);
	}

	static function writableStartErroring(s:JsWritableStream, reason:Dynamic):Void {
		s.state = W_ERRORING;
		s.storedError = reason;
		var w = s.writer;
		if (w != null) {
			if (w.readyPromise.state == 0) Promises.reject(w.readyPromise, reason) else w.readyPromise = rejected(reason);
			markHandled(w.readyPromise);
		}
		if (!writableHasInFlightOp(s) && s.controller.started) writableFinishErroring(s);
	}

	static function writableFinishErroring(s:JsWritableStream):Void {
		s.state = W_ERRORED;
		var c = s.controller;
		c.queue.reset();
		while (s.writeHead < s.writeRequests.length) {
			var p = s.writeRequests[s.writeHead++];
			Promises.reject(p, s.storedError);
		}
		s.writeHead = 0;
		s.writeRequests.resize(0);
		if (s.pendingAbortRequest == null) {
			c.writeAlgorithm = null;
			c.closeAlgorithm = null;
			c.abortAlgorithm = null;
			writableRejectCloseAndClosedIfNeeded(s);
			return;
		}
		var abortReq = s.pendingAbortRequest;
		s.pendingAbortRequest = null;
		if (abortReq.wasAlreadyErroring) {
			c.writeAlgorithm = null;
			c.closeAlgorithm = null;
			c.abortAlgorithm = null;
			Promises.reject(abortReq.promise, s.storedError);
			writableRejectCloseAndClosedIfNeeded(s);
			return;
		}
		var abortFn = c.abortAlgorithm;
		c.writeAlgorithm = null;
		c.closeAlgorithm = null;
		c.abortAlgorithm = null;
		var p = abortFn != null ? abortFn(abortReq.reason) : resolved(undef());
		upon(p, _ -> {
			Promises.resolve(abortReq.promise, undef());
			writableRejectCloseAndClosedIfNeeded(s);
		}, e -> {
			Promises.reject(abortReq.promise, e);
			writableRejectCloseAndClosedIfNeeded(s);
		});
	}

	static function writableRejectCloseAndClosedIfNeeded(s:JsWritableStream):Void {
		if (s.closeRequest != null) {
			var cr = s.closeRequest;
			s.closeRequest = null;
			Promises.reject(cr, s.storedError);
		}
		var w = s.writer;
		if (w != null) {
			Promises.reject(w.closedPromise, s.storedError);
			markHandled(w.closedPromise);
		}
	}

	static function writableDealWithRejection(s:JsWritableStream, e:Dynamic):Void {
		if (s.state == W_WRITABLE) writableStartErroring(s, e) else writableFinishErroring(s);
	}

	static function writableAdvanceQueueIfNeeded(c:JsWritableController):Void {
		var s = c.stream;
		if (!c.started || s.inFlightWriteRequest != null) return;
		if (s.state == W_ERRORING) {
			writableFinishErroring(s);
			return;
		}
		if (c.queue.isEmpty()) return;
		var val = c.queue.peek();
		if (same(val, closeSentinel)) {
			// Process close
			s.inFlightCloseRequest = s.closeRequest;
			s.closeRequest = null;
			c.queue.dequeue();
			var closeFn = c.closeAlgorithm;
			c.writeAlgorithm = null;
			c.closeAlgorithm = null;
			c.abortAlgorithm = null;
			var p = closeFn != null ? closeFn() : resolved(undef());
			upon(p, _ -> {
				var req = s.inFlightCloseRequest;
				s.inFlightCloseRequest = null;
				if (req != null) Promises.resolve(req, undef());
				if (s.state == W_ERRORING) {
					s.storedError = undef();
					if (s.pendingAbortRequest != null) {
						Promises.resolve(s.pendingAbortRequest.promise, undef());
						s.pendingAbortRequest = null;
					}
				}
				s.state = W_CLOSED;
				if (s.writer != null) Promises.resolve(s.writer.closedPromise, undef());
			}, e -> {
				var req = s.inFlightCloseRequest;
				s.inFlightCloseRequest = null;
				if (req != null) Promises.reject(req, e);
				if (s.pendingAbortRequest != null) {
					Promises.reject(s.pendingAbortRequest.promise, e);
					s.pendingAbortRequest = null;
				}
				writableDealWithRejection(s, e);
			});
		} else {
			// Process write
			var req = s.writeRequests[s.writeHead++];
			if (s.writeHead >= s.writeRequests.length) {
				s.writeHead = 0;
				s.writeRequests.resize(0);
			}
			s.inFlightWriteRequest = req;
			var writeFn = c.writeAlgorithm;
			var p = writeFn != null ? writeFn(val) : resolved(undef());
			upon(p, _ -> {
				var doneReq = s.inFlightWriteRequest;
				s.inFlightWriteRequest = null;
				if (doneReq != null) Promises.resolve(doneReq, undef());
				if (s.state == W_ERRORING && s.inFlightCloseRequest == null) {
					writableFinishErroring(s);
					return;
				}
				c.queue.dequeue();
				if (!writableCloseQueuedOrInFlight(s) && s.state == W_WRITABLE) {
					writableUpdateBackpressure(s, (c.strategyHWM - c.queue.totalSize) <= 0);
				}
				writableAdvanceQueueIfNeeded(c);
			}, e -> {
				var doneReq = s.inFlightWriteRequest;
				s.inFlightWriteRequest = null;
				if (doneReq != null) Promises.reject(doneReq, e);
				writableDealWithRejection(s, e);
			});
		}
	}

	// ---- TransformStream ----

	static function checkTransform(t:Dynamic):JsTransformStream {
		if (!Std.isOfType(t, JsTransformStream)) return error("TypeError", "Illegal invocation");
		return t;
	}

	static function checkTransformController(t:Dynamic):JsTransformController {
		if (!Std.isOfType(t, JsTransformController)) return error("TypeError", "Illegal invocation");
		return t;
	}

	static function setupTransformStream():Void {
		TransformProto = new JsObject(Builtins.ObjectProto);
		TransformProto.setOwn(Symbols.toStringTag, "TransformStream", Attr.HIDDEN | Attr.READONLY);

		TransformControllerProto = new JsObject(Builtins.ObjectProto);
		TransformControllerProto.setOwn(Symbols.toStringTag, "TransformStreamDefaultController", Attr.HIDDEN | Attr.READONLY);

		Builtins.constructor("TransformStream", 0, TransformProto, (_, a, nt) -> {
			if (same(nt, undef())) return error("TypeError", "Failed to construct 'TransformStream': Please use the 'new' operator");
			var transformer = optionalObjectArg(arg(a, 0), "transformer");
			var wStrat = optionalDict(arg(a, 1), "writableStrategy");
			var rStrat = optionalDict(arg(a, 2), "readableStrategy");
			if (transformer != null) {
				if (!same(getNamed(transformer, "readableType"), undef()))
					return error("RangeError", "Invalid TransformStream readableType");
				if (!same(getNamed(transformer, "writableType"), undef()))
					return error("RangeError", "Invalid TransformStream writableType");
			}
			var rSize = extractSizeAlgorithm(rStrat);
			var rHWM = extractHighWaterMark(rStrat, 0.0);
			var wSize = extractSizeAlgorithm(wStrat);
			var wHWM = extractHighWaterMark(wStrat, 1.0);
			var startFn = getMethod(transformer, "start");
			var transformFn = getMethod(transformer, "transform");
			var flushFn = getMethod(transformer, "flush");
			var cancelFn = getMethod(transformer, "cancel");

			var ts = new JsTransformStream(protoFrom(nt, TransformProto));
			var startPromise = newPromise();
			initTransformStream(
				ts,
				startPromise,
				wHWM,
				wSize,
				rHWM,
				rSize,
				transformFn != null ? (chunk, ctrl) -> promiseCall(transformFn, transformer, [chunk, ctrl]) : null,
				flushFn != null ? ctrl -> promiseCall(flushFn, transformer, [ctrl]) : null,
				cancelFn != null ? reason -> promiseCall(cancelFn, transformer, [reason]) : null
			);
			var startResult:Dynamic = startFn != null ? call(startFn, transformer, [ts.controller]) : undef();
			Promises.resolve(startPromise, startResult);
			return ts;
		});

		Builtins.getter(TransformProto, "readable", t -> checkTransform(t).readable);
		Builtins.getter(TransformProto, "writable", t -> checkTransform(t).writable);

		Builtins.constructor("TransformStreamDefaultController", 0, TransformControllerProto, (_, _, _) -> error("TypeError", "Illegal constructor"));
		Builtins.getter(TransformControllerProto, "desiredSize", t -> defaultControllerDesiredSize(checkTransformController(t).stream.readable.defaultController));
		Builtins.method(TransformControllerProto, "enqueue", 0, (t, a, _) -> {
			transformEnqueue(checkTransformController(t), arg(a, 0));
			return undef();
		});
		Builtins.method(TransformControllerProto, "error", 0, (t, a, _) -> {
			transformError(checkTransformController(t).stream, arg(a, 0));
			return undef();
		});
		Builtins.method(TransformControllerProto, "terminate", 0, (t, _, _) -> {
			transformTerminate(checkTransformController(t).stream);
			return undef();
		});
	}

	static function initTransformStream(
		ts:JsTransformStream,
		startPromise:JsPromise,
		wHWM:Float,
		wSize:Dynamic->Float,
		rHWM:Float,
		rSize:Dynamic->Float,
		transformFn:Null<(Dynamic, JsTransformController) -> JsPromise>,
		flushFn:Null<JsTransformController->JsPromise>,
		cancelFn:Null<Dynamic->JsPromise>
	):Void {
		var ctrl = new JsTransformController(TransformControllerProto);
		ctrl.stream = ts;
		ts.controller = ctrl;

		ctrl.transformAlgorithm = transformFn != null ? chunk -> transformFn(chunk, ctrl) : chunk -> {
			try {
				transformEnqueue(ctrl, chunk);
				return resolved(undef());
			} catch (e:Dynamic) {
				return rejected(e);
			}
		};
		ctrl.flushAlgorithm = flushFn != null ? () -> flushFn(ctrl) : () -> resolved(undef());
		ctrl.cancelAlgorithm = cancelFn != null ? reason -> cancelFn(reason) : null;

		ts.writable = createWritable(
			_ -> startPromise,
			chunk -> transformSinkWrite(ts, chunk),
			() -> transformSinkClose(ts),
			reason -> transformSinkAbort(ts, reason),
			wHWM,
			wSize
		);
		ts.readable = createReadableDefault(
			_ -> startPromise,
			() -> transformSourcePull(ts),
			reason -> transformSourceCancel(ts, reason),
			rHWM,
			rSize
		);
		transformSetBackpressure(ts, true);
	}

	static function createInternalTransform(
		transformFn:(Dynamic, JsTransformController) -> JsPromise,
		flushFn:JsTransformController->JsPromise
	):JsTransformStream {
		var ts = new JsTransformStream(TransformProto);
		initTransformStream(ts, resolved(undef()), 1.0, _ -> 1.0, 0.0, _ -> 1.0, transformFn, flushFn, null);
		return ts;
	}

	static function transformSetBackpressure(ts:JsTransformStream, backpressure:Bool):Void {
		if (ts.backpressureChangePromise != null) Promises.resolve(ts.backpressureChangePromise, undef());
		ts.backpressureChangePromise = newPromise();
		ts.backpressure = backpressure;
		ts.hasBackpressure = true;
	}

	static function transformError(ts:JsTransformStream, e:Dynamic):Void {
		defaultControllerError(ts.readable.defaultController, e);
		transformErrorWritableAndUnblockWrite(ts, e);
	}

	static function transformErrorWritableAndUnblockWrite(ts:JsTransformStream, e:Dynamic):Void {
		var c = ts.controller;
		c.transformAlgorithm = null;
		c.flushAlgorithm = null;
		c.cancelAlgorithm = null;
		writableControllerErrorIfNeeded(ts.writable.controller, e);
		if (ts.backpressure) transformSetBackpressure(ts, false);
	}

	static function transformTerminate(ts:JsTransformStream):Void {
		var rc = ts.readable.defaultController;
		if (defaultCanCloseOrEnqueue(rc)) defaultControllerClose(rc);
		transformErrorWritableAndUnblockWrite(ts, typeErr("TransformStream has been terminated"));
	}

	static function transformEnqueue(ctrl:JsTransformController, chunk:Dynamic):Void {
		var ts = ctrl.stream;
		var rc = ts.readable.defaultController;
		if (!defaultCanCloseOrEnqueue(rc)) error("TypeError", "Readable side is not in a state that permits enqueue");
		try {
			defaultControllerEnqueue(rc, chunk);
		} catch (e:Dynamic) {
			transformErrorWritableAndUnblockWrite(ts, e);
			throw ts.readable.storedError;
		}
		var ds = rc.strategyHWM - rc.queue.totalSize;
		if (ds <= 0 && !ts.backpressure) transformSetBackpressure(ts, true);
	}

	static function transformPerform(ctrl:JsTransformController, chunk:Dynamic):JsPromise {
		var p = ctrl.transformAlgorithm != null ? ctrl.transformAlgorithm(chunk) : resolved(undef());
		return transformP(p, _ -> undef(), r -> {
			transformError(ctrl.stream, r);
			throw r;
		});
	}

	static function transformSinkWrite(ts:JsTransformStream, chunk:Dynamic):JsPromise {
		if (ts.backpressure) {
			return transformP(ts.backpressureChangePromise, _ -> {
				if (ts.writable.state == W_ERRORING) throw ts.writable.storedError;
				return transformPerform(ts.controller, chunk);
			}, null);
		}
		return transformPerform(ts.controller, chunk);
	}

	static function transformSinkAbort(ts:JsTransformStream, reason:Dynamic):JsPromise {
		var c = ts.controller;
		if (c.finishPromise != null) return c.finishPromise;
		c.finishPromise = newPromise();
		var cancelFn = c.cancelAlgorithm;
		c.transformAlgorithm = null;
		c.flushAlgorithm = null;
		c.cancelAlgorithm = null;
		var p = cancelFn != null ? cancelFn(reason) : resolved(undef());
		upon(p, _ -> {
			if (ts.readable.state == R_ERRORED) {
				Promises.reject(c.finishPromise, ts.readable.storedError);
			} else {
				defaultControllerError(ts.readable.defaultController, reason);
				Promises.resolve(c.finishPromise, undef());
			}
		}, r -> {
			defaultControllerError(ts.readable.defaultController, r);
			Promises.reject(c.finishPromise, r);
		});
		return c.finishPromise;
	}

	static function transformSinkClose(ts:JsTransformStream):JsPromise {
		var c = ts.controller;
		if (c.finishPromise != null) return c.finishPromise;
		c.finishPromise = newPromise();
		var flushFn = c.flushAlgorithm;
		c.transformAlgorithm = null;
		c.flushAlgorithm = null;
		c.cancelAlgorithm = null;
		var p = flushFn != null ? flushFn() : resolved(undef());
		upon(p, _ -> {
			if (ts.readable.state == R_ERRORED) {
				Promises.reject(c.finishPromise, ts.readable.storedError);
			} else {
				if (defaultCanCloseOrEnqueue(ts.readable.defaultController))
					defaultControllerClose(ts.readable.defaultController);
				Promises.resolve(c.finishPromise, undef());
			}
		}, r -> {
			transformError(ts, r);
			Promises.reject(c.finishPromise, ts.readable.storedError);
		});
		return c.finishPromise;
	}

	static function transformSourcePull(ts:JsTransformStream):JsPromise {
		transformSetBackpressure(ts, false);
		return ts.backpressureChangePromise;
	}

	static function transformSourceCancel(ts:JsTransformStream, reason:Dynamic):JsPromise {
		var c = ts.controller;
		if (c.finishPromise != null) return c.finishPromise;
		c.finishPromise = newPromise();
		var cancelFn = c.cancelAlgorithm;
		c.transformAlgorithm = null;
		c.flushAlgorithm = null;
		c.cancelAlgorithm = null;
		var p:JsPromise;
		if (cancelFn != null) {
			p = newPromise();
			Promises.resolve(p, cancelFn(reason));
		} else {
			p = resolved(undef());
		}
		upon(p, _ -> {
			if (ts.writable.state == W_ERRORED) {
				Promises.reject(c.finishPromise, ts.writable.storedError);
			} else {
				transformErrorWritableAndUnblockWrite(ts, reason);
				Promises.resolve(c.finishPromise, undef());
			}
		}, r -> {
			transformErrorWritableAndUnblockWrite(ts, r);
			Promises.reject(c.finishPromise, r);
		});
		return c.finishPromise;
	}

	// ---- CompressionStream & DecompressionStream ----

	static function setupCompressionStreams():Void {
		CompressionProto = new JsObject(Builtins.ObjectProto);
		CompressionProto.setOwn(Symbols.toStringTag, "CompressionStream", Attr.HIDDEN | Attr.READONLY);
		Builtins.constructor("CompressionStream", 1, CompressionProto, (_, a, nt) -> {
			if (same(nt, undef())) return error("TypeError", "Failed to construct 'CompressionStream': Please use the 'new' operator");
			if (a.length < 1) return error("TypeError", "Failed to construct 'CompressionStream': 1 argument required");
			var fmt = try Compression.parseFormat(Seed.text(a[0])) catch (e:CompressionError) return error("TypeError", e.message);
			var comp = new Compressor(fmt);
			var ts = createInternalTransform((chunk, ctrl) -> {
				try {
					var src = extractBufferSource(chunk);
					if (src.bytes != null && src.length > 0) {
						var out = comp.write(src.bytes, src.offset, src.length);
						if (out.length > 0) transformEnqueue(ctrl, TypedArrays.ofBytes(out));
					}
					return resolved(undef());
				} catch (e:CompressionError) {
					return rejected(typeErr(e.message));
				} catch (e:Dynamic) {
					return rejected(e);
				}
			}, ctrl -> {
				try {
					var out = comp.finish();
					if (out.length > 0) transformEnqueue(ctrl, TypedArrays.ofBytes(out));
					return resolved(undef());
				} catch (e:CompressionError) {
					return rejected(typeErr(e.message));
				} catch (e:Dynamic) {
					return rejected(e);
				}
			});
			return new JsGenericTransform(protoFrom(nt, CompressionProto), ts);
		});
		Builtins.getter(CompressionProto, "readable", t -> checkGenericTransform(t, CompressionProto).transform.readable);
		Builtins.getter(CompressionProto, "writable", t -> checkGenericTransform(t, CompressionProto).transform.writable);

		DecompressionProto = new JsObject(Builtins.ObjectProto);
		DecompressionProto.setOwn(Symbols.toStringTag, "DecompressionStream", Attr.HIDDEN | Attr.READONLY);
		Builtins.constructor("DecompressionStream", 1, DecompressionProto, (_, a, nt) -> {
			if (same(nt, undef())) return error("TypeError", "Failed to construct 'DecompressionStream': Please use the 'new' operator");
			if (a.length < 1) return error("TypeError", "Failed to construct 'DecompressionStream': 1 argument required");
			var fmt = try Compression.parseFormat(Seed.text(a[0])) catch (e:CompressionError) return error("TypeError", e.message);
			var decomp = new Decompressor(fmt);
			var ts = createInternalTransform((chunk, ctrl) -> {
				try {
					var src = extractBufferSource(chunk);
					if (src.bytes != null && src.length > 0) {
						var out = decomp.write(src.bytes, src.offset, src.length);
						if (out.length > 0) transformEnqueue(ctrl, TypedArrays.ofBytes(out));
					}
					return resolved(undef());
				} catch (e:CompressionError) {
					if (decomp.pendingOutput != null && decomp.pendingOutput.length > 0) {
						var po = decomp.pendingOutput;
						decomp.pendingOutput = null;
						transformEnqueue(ctrl, TypedArrays.ofBytes(po));
					}
					return rejected(typeErr(e.message));
				} catch (e:Dynamic) {
					return rejected(e);
				}
			}, ctrl -> {
				try {
					var out = decomp.finish();
					if (out.length > 0) transformEnqueue(ctrl, TypedArrays.ofBytes(out));
					return resolved(undef());
				} catch (e:CompressionError) {
					if (decomp.pendingOutput != null && decomp.pendingOutput.length > 0) {
						var po = decomp.pendingOutput;
						decomp.pendingOutput = null;
						transformEnqueue(ctrl, TypedArrays.ofBytes(po));
					}
					return rejected(typeErr(e.message));
				} catch (e:Dynamic) {
					return rejected(e);
				}
			});
			return new JsGenericTransform(protoFrom(nt, DecompressionProto), ts);
		});
		Builtins.getter(DecompressionProto, "readable", t -> checkGenericTransform(t, DecompressionProto).transform.readable);
		Builtins.getter(DecompressionProto, "writable", t -> checkGenericTransform(t, DecompressionProto).transform.writable);
	}

	// ---- TextEncoderStream & TextDecoderStream ----

	static function setupEncodingStreams():Void {
		TextEncoderStreamProto = new JsObject(Builtins.ObjectProto);
		TextEncoderStreamProto.setOwn(Symbols.toStringTag, "TextEncoderStream", Attr.HIDDEN | Attr.READONLY);
		Builtins.constructor("TextEncoderStream", 0, TextEncoderStreamProto, (_, _, nt) -> {
			if (same(nt, undef())) return error("TypeError", "Failed to construct 'TextEncoderStream': Please use the 'new' operator");
			var enc = new Utf8StreamEncoder();
			var ts = createInternalTransform((chunk, ctrl) -> {
				try {
					var s = Seed.text(chunk);
					var out = enc.encode(s);
					if (out != null && out.length > 0) transformEnqueue(ctrl, TypedArrays.ofBytes(out));
					return resolved(undef());
				} catch (e:Dynamic) {
					return rejected(e);
				}
			}, ctrl -> {
				try {
					var out = enc.flush();
					if (out != null && out.length > 0) transformEnqueue(ctrl, TypedArrays.ofBytes(out));
					return resolved(undef());
				} catch (e:Dynamic) {
					return rejected(e);
				}
			});
			var o = new JsGenericTransform(protoFrom(nt, TextEncoderStreamProto), ts);
			o.encoding = "utf-8";
			return o;
		});
		Builtins.getter(TextEncoderStreamProto, "encoding", t -> {
			checkGenericTransform(t, TextEncoderStreamProto);
			return "utf-8";
		});
		Builtins.getter(TextEncoderStreamProto, "readable", t -> checkGenericTransform(t, TextEncoderStreamProto).transform.readable);
		Builtins.getter(TextEncoderStreamProto, "writable", t -> checkGenericTransform(t, TextEncoderStreamProto).transform.writable);

		TextDecoderStreamProto = new JsObject(Builtins.ObjectProto);
		TextDecoderStreamProto.setOwn(Symbols.toStringTag, "TextDecoderStream", Attr.HIDDEN | Attr.READONLY);
		Builtins.constructor("TextDecoderStream", 0, TextDecoderStreamProto, (_, a, nt) -> {
			if (same(nt, undef())) return error("TypeError", "Failed to construct 'TextDecoderStream': Please use the 'new' operator");
			var labelArg = arg(a, 0);
			var label = same(labelArg, undef()) ? "utf-8" : Seed.text(labelArg);
			var opts = optionalDict(arg(a, 1), "options");
			var fatal = opts != null && Seed.truth(getNamed(opts, "fatal"));
			var ignoreBOM = opts != null && Seed.truth(getNamed(opts, "ignoreBOM"));
			var dec = try new TextStreamDecoder(label, {fatal: fatal, ignoreBOM: ignoreBOM}) catch (e:EncodingError) return error(e.name, e.message);
			var ts = createInternalTransform((chunk, ctrl) -> {
				try {
					var src = extractBufferSource(chunk);
					var out = dec.decode(src.bytes, src.offset, src.length);
					if (out != null && out.length > 0) transformEnqueue(ctrl, out);
					return resolved(undef());
				} catch (e:EncodingError) {
					return rejected(Builtins.makeError(e.name, e.message));
				} catch (e:Dynamic) {
					return rejected(e);
				}
			}, ctrl -> {
				try {
					var out = dec.flush();
					if (out != null && out.length > 0) transformEnqueue(ctrl, out);
					return resolved(undef());
				} catch (e:EncodingError) {
					return rejected(Builtins.makeError(e.name, e.message));
				} catch (e:Dynamic) {
					return rejected(e);
				}
			});
			var o = new JsGenericTransform(protoFrom(nt, TextDecoderStreamProto), ts);
			o.encoding = dec.encoding;
			o.fatal = dec.fatal;
			o.ignoreBOM = dec.ignoreBOM;
			return o;
		});
		Builtins.getter(TextDecoderStreamProto, "encoding", t -> checkGenericTransform(t, TextDecoderStreamProto).encoding);
		Builtins.getter(TextDecoderStreamProto, "fatal", t -> checkGenericTransform(t, TextDecoderStreamProto).fatal);
		Builtins.getter(TextDecoderStreamProto, "ignoreBOM", t -> checkGenericTransform(t, TextDecoderStreamProto).ignoreBOM);
		Builtins.getter(TextDecoderStreamProto, "readable", t -> checkGenericTransform(t, TextDecoderStreamProto).transform.readable);
		Builtins.getter(TextDecoderStreamProto, "writable", t -> checkGenericTransform(t, TextDecoderStreamProto).transform.writable);
	}

	// ---- Transferable Streams (WHATWG Streams §8.4 Cross-Realm Transform) ----

	static function packAndPostMessage(port:Port, type:String, value:Dynamic):Void {
		var msg = new JsObject(Builtins.ObjectProto);
		msg.setOwn("type", type, 0);
		msg.setOwn("value", value, 0);
		Messages.post(port, msg);
	}

	static function packAndPostMessageHandlingError(port:Port, type:String, value:Dynamic):Void {
		try {
			packAndPostMessage(port, type, value);
		} catch (e:Dynamic) {
			try packAndPostMessage(port, "error", e) catch (_:Dynamic) {}
			throw e;
		}
	}

	static function setupCrossRealmTransformReadable(port:Port):JsReadableStream {
		var controller:JsReadableDefaultController = null;
		port.onDeliver = (ev) -> {
			var data = ev.data;
			var type:String = getNamed(data, "type");
			var value = getNamed(data, "value");
			if (type == "chunk") {
				if (controller != null && defaultCanCloseOrEnqueue(controller))
					defaultControllerEnqueue(controller, value);
			} else if (type == "close") {
				if (controller != null && defaultCanCloseOrEnqueue(controller))
					defaultControllerClose(controller);
				Messages.close(port);
			} else if (type == "error") {
				if (controller != null) defaultControllerError(controller, value);
				Messages.close(port);
			}
		};
		Messages.start(port);
		return createReadableDefault(c -> {
			controller = c;
			return resolved(undef());
		}, () -> {
			packAndPostMessage(port, "pull", undef());
			return resolved(undef());
		}, reason -> {
			try {
				packAndPostMessageHandlingError(port, "error", reason);
			} catch (e:Dynamic) {
				Messages.close(port);
				return rejected(e);
			}
			Messages.close(port);
			return resolved(undef());
		}, 0.0, _ -> 1.0);
	}

	static function setupCrossRealmTransformWritable(port:Port):JsWritableStream {
		var backpressurePromise:Null<JsPromise> = newPromise();
		var controller:JsWritableController = null;
		port.onDeliver = (ev) -> {
			var data = ev.data;
			var type:String = getNamed(data, "type");
			var value = getNamed(data, "value");
			if (type == "pull") {
				if (backpressurePromise != null) {
					Promises.resolve(backpressurePromise, undef());
					backpressurePromise = null;
				}
			} else if (type == "error") {
				if (controller != null) writableControllerErrorIfNeeded(controller, value);
				if (backpressurePromise != null) {
					Promises.resolve(backpressurePromise, undef());
					backpressurePromise = null;
				}
				Messages.close(port);
			}
		};
		Messages.start(port);
		return createWritable(c -> {
			controller = c;
			return resolved(undef());
		}, chunk -> {
			if (backpressurePromise == null) backpressurePromise = resolved(undef());
			var bp = backpressurePromise;
			return transformP(bp, _ -> {
				backpressurePromise = newPromise();
				try {
					packAndPostMessageHandlingError(port, "chunk", chunk);
					return undef();
				} catch (e:Dynamic) {
					Messages.close(port);
					throw e;
				}
			}, null);
		}, () -> {
			packAndPostMessage(port, "close", undef());
			Messages.close(port);
			return resolved(undef());
		}, reason -> {
			try {
				packAndPostMessageHandlingError(port, "error", reason);
			} catch (e:Dynamic) {
				Messages.close(port);
				return rejected(e);
			}
			Messages.close(port);
			return resolved(undef());
		}, 1.0, _ -> 1.0);
	}

	static function setupTransferableStreams():Void {
		if (transferHooksInstalled) return;
		transferHooksInstalled = true;

		Messages.hostCloneHooks.push((v, seen, transferMap) -> {
			if (Std.isOfType(v, JsReadableStream) || Std.isOfType(v, JsWritableStream) || Std.isOfType(v, JsTransformStream)) {
				if (transferMap != null && transferMap.exists(v)) return transferMap.get(v);
				throw Bind.wrap(new DOMException("The object could not be cloned.", "DataCloneError"));
			}
			return undef();
		});

		Messages.hostTransferHooks.push((item, transferMap, sourcePort, portsOut) -> {
			var owner = Messages.currentOwner != null ? Messages.currentOwner() : null;
			if (Std.isOfType(item, JsReadableStream)) {
				var rs:JsReadableStream = cast item;
				if (rs.reader != null)
					throw Bind.wrap(new DOMException("Cannot transfer a locked ReadableStream.", "DataCloneError"));
				for (k in transferMap.keys()) {
					if (Std.isOfType(k, JsTransformStream) && (cast k : JsTransformStream).readable == rs)
						throw Bind.wrap(new DOMException("Cannot transfer a ReadableStream that is already being transferred with its TransformStream.", "DataCloneError"));
				}
				var ch = new Channel();
				if (owner != null) ch.port1.isOwnerClosed = owner.isClosed;
				var newReadable = setupCrossRealmTransformReadable(ch.port2);
				transferMap.set(item, newReadable);
				return () -> {
					var w = setupCrossRealmTransformWritable(ch.port1);
					var p = readablePipeTo(rs, w, false, false, false, null);
					markHandled(p);
				};
			}
			if (Std.isOfType(item, JsWritableStream)) {
				var ws:JsWritableStream = cast item;
				if (ws.writer != null)
					throw Bind.wrap(new DOMException("Cannot transfer a locked WritableStream.", "DataCloneError"));
				for (k in transferMap.keys()) {
					if (Std.isOfType(k, JsTransformStream) && (cast k : JsTransformStream).writable == ws)
						throw Bind.wrap(new DOMException("Cannot transfer a WritableStream that is already being transferred with its TransformStream.", "DataCloneError"));
				}
				var ch = new Channel();
				if (owner != null) ch.port1.isOwnerClosed = owner.isClosed;
				var newWritable = setupCrossRealmTransformWritable(ch.port2);
				transferMap.set(item, newWritable);
				return () -> {
					var r = setupCrossRealmTransformReadable(ch.port1);
					var p = readablePipeTo(r, ws, false, false, false, null);
					markHandled(p);
				};
			}
			if (Std.isOfType(item, JsTransformStream)) {
				var ts:JsTransformStream = cast item;
				if (ts.readable.reader != null || ts.writable.writer != null || transferMap.exists(ts.readable) || transferMap.exists(ts.writable))
					throw Bind.wrap(new DOMException("Cannot transfer a locked TransformStream.", "DataCloneError"));
				var chR = new Channel();
				var chW = new Channel();
				if (owner != null) {
					chR.port1.isOwnerClosed = owner.isClosed;
					chW.port1.isOwnerClosed = owner.isClosed;
				}
				var newTs = new JsTransformStream(TransformProto);
				newTs.readable = setupCrossRealmTransformReadable(chR.port2);
				newTs.writable = setupCrossRealmTransformWritable(chW.port2);
				transferMap.set(item, newTs);
				return () -> {
					var wForR = setupCrossRealmTransformWritable(chR.port1);
					var p1 = readablePipeTo(ts.readable, wForR, false, false, false, null);
					markHandled(p1);
					var rForW = setupCrossRealmTransformReadable(chW.port1);
					var p2 = readablePipeTo(rForW, ts.writable, false, false, false, null);
					markHandled(p2);
				};
			}
			return null;
		});
	}

	static function checkGenericTransform(t:Dynamic, expectedProto:JsObject):JsGenericTransform {
		if (!Std.isOfType(t, JsGenericTransform)) return error("TypeError", "Illegal invocation");
		var p = (t : JsObject).proto;
		while (p != null) {
			if (p == expectedProto) return t;
			p = p.proto;
		}
		return error("TypeError", "Illegal invocation");
	}

	// ---- Fetch & FileAPI integration helpers ----

	public static function isReadableStream(v:Dynamic):Bool
		return Std.isOfType(v, JsReadableStream);

	public static function isDisturbed(v:Dynamic):Bool {
		if (!Std.isOfType(v, JsReadableStream)) return false;
		return (cast v : JsReadableStream).disturbed;
	}

	public static function isLocked(v:Dynamic):Bool {
		if (!Std.isOfType(v, JsReadableStream)) return false;
		return (cast v : JsReadableStream).reader != null;
	}

	public static function isUnusable(v:Dynamic):Bool {
		if (!Std.isOfType(v, JsReadableStream)) return false;
		var s:JsReadableStream = cast v;
		return s.disturbed || s.reader != null;
	}

	public static function createBytesStream(bytes:Bytes, ?signal:Abortable):Dynamic {
		if (ReadableProto == null) Builtins.installStreams();
		var s = new JsReadableStream(ReadableProto);
		var c = new JsReadableByteController(ByteControllerProto);
		c.stream = s;
		c.strategyHWM = 0.0;
		c.started = true;
		s.byteController = c;
		var sent = false;
		var payload:Null<Bytes> = bytes;
		var unlistenAbort:Null<() -> Void> = null;
		function cleanupAbort():Void {
			if (unlistenAbort != null) {
				unlistenAbort();
				unlistenAbort = null;
			}
		}
		if (bytes.length == 0 && (signal == null || !signal.aborted)) {
			sent = true;
			payload = null;
			s.state = R_CLOSED;
		}
		c.pullAlgorithm = () -> {
			if (!sent) {
				sent = true;
				cleanupAbort();
				if (payload != null && payload.length > 0) {
					var buf = cloneBytes(payload, 0, payload.length);
					payload = null;
					byteControllerEnqueue(c, makeUint8Array(buf, 0, buf.length()));
				} else {
					payload = null;
				}
				try {
					byteControllerClose(c);
					if (c.pendingPullIntos.length > 0) byteControllerRespondInternal(c, 0);
				} catch (_:Dynamic) {}
			}
			return resolved(undef());
		};
		c.cancelAlgorithm = _ -> {
			sent = true;
			payload = null;
			cleanupAbort();
			return resolved(undef());
		};
		if (signal != null) {
			if (signal.aborted) {
				sent = true;
				payload = null;
				byteControllerError(c, abortReasonOf(signal));
			} else {
				unlistenAbort = signal.onAbort(() -> {
					unlistenAbort = null;
					sent = true;
					payload = null;
					if (s.state == R_READABLE) byteControllerError(c, abortReasonOf(signal));
				});
			}
		}
		return s;
	}

	public static function createTextStream(text:String):Dynamic {
		if (ReadableProto == null) Builtins.installStreams();
		var sent = false;
		var ctrl:JsReadableDefaultController = null;
		return createReadableDefault(c -> {
			ctrl = c;
			return resolved(undef());
		}, () -> {
			if (!sent) {
				sent = true;
				if (text.length > 0 && ctrl.stream.state == R_READABLE) defaultControllerEnqueue(ctrl, text);
				if (ctrl.stream.state == R_READABLE) defaultControllerClose(ctrl);
			}
			return resolved(undef());
		}, _ -> {
			sent = true;
			return resolved(undef());
		}, 1.0, _ -> 1.0);
	}

	public static function createUsedBytesStream():Dynamic {
		if (ReadableProto == null) Builtins.installStreams();
		var s = new JsReadableStream(ReadableProto);
		var c = new JsReadableByteController(ByteControllerProto);
		c.stream = s;
		c.strategyHWM = 0.0;
		c.started = true;
		s.byteController = c;
		s.state = R_CLOSED;
		s.disturbed = true;
		acquireDefaultReader(s);
		return s;
	}

	public static function teeStream(v:Dynamic):Array<Dynamic> {
		if (!Std.isOfType(v, JsReadableStream)) return error("TypeError", "Value is not a ReadableStream");
		var s:JsReadableStream = cast v;
		if (s.disturbed || s.reader != null) return error("TypeError", "Cannot clone a disturbed or locked body");
		var branches = readableTee(s);
		return [branches[0], branches[1]];
	}

	public static function proxyStream(v:Dynamic):Dynamic {
		if (!Std.isOfType(v, JsReadableStream)) return error("TypeError", "Value is not a ReadableStream");
		var src:JsReadableStream = cast v;
		if (src.disturbed || src.reader != null) return error("TypeError", "Cannot proxy a disturbed or locked ReadableStream");
		var reader = acquireDefaultReader(src);
		src.disturbed = true;
		var ctrl:JsReadableDefaultController = null;
		var proxied = createReadableDefault(c -> {
			ctrl = c;
			return resolved(undef());
		}, () -> {
			var p = newPromise();
			upon(defaultReaderRead(reader), res -> {
				if (Seed.truth(getNamed(res, "done"))) {
					if (ctrl.stream.state == R_READABLE) defaultControllerClose(ctrl);
				} else {
					if (ctrl.stream.state == R_READABLE) defaultControllerEnqueue(ctrl, getNamed(res, "value"));
				}
				Promises.resolve(p, undef());
			}, e -> {
				if (ctrl.stream.state == R_READABLE) defaultControllerError(ctrl, e);
				Promises.resolve(p, undef());
			});
			return p;
		}, reason -> readerCancel(reader, reason), 0.0, _ -> 1.0);
		upon(reader.closedPromise, _ -> {
			if (ctrl != null && ctrl.stream.state == R_READABLE && src.state == R_CLOSED)
				defaultControllerClose(ctrl);
		}, e -> {
			if (ctrl != null && ctrl.stream.state == R_READABLE) defaultControllerError(ctrl, e);
		});
		return proxied;
	}

	public static function readAllBytes(v:Dynamic, ?signal:Abortable):JsPromise {
		if (ReadableProto == null) Builtins.installStreams();
		if (!Std.isOfType(v, JsReadableStream)) return rejected(typeErr("Body stream is not a ReadableStream"));
		var s:JsReadableStream = cast v;
		if (s.disturbed || s.reader != null) return rejected(typeErr("Body has already been used or is locked"));
		var reader = acquireDefaultReader(s);
		s.disturbed = true;
		if (signal != null && signal.aborted) {
			var reason = abortReasonOf(signal);
			try readerCancel(reader, reason) catch (_:Dynamic) {}
			return rejected(reason);
		}
		var out = newPromise();
		var buf = new haxe.io.BytesBuffer();
		var finished = false;
		var unlistenAbort:Null<() -> Void> = null;
		function cleanup():Void {
			if (unlistenAbort != null) {
				unlistenAbort();
				unlistenAbort = null;
			}
		}
		if (signal != null) {
			unlistenAbort = signal.onAbort(() -> {
				unlistenAbort = null;
				if (finished) return;
				finished = true;
				var reason = abortReasonOf(signal);
				try readerCancel(reader, reason) catch (_:Dynamic) {}
				Promises.reject(out, reason);
			});
		}
		function pump():Void {
			if (finished) return;
			upon(defaultReaderRead(reader), res -> {
				if (finished) return;
				if (Seed.truth(getNamed(res, "done"))) {
					finished = true;
					cleanup();
					Promises.resolve(out, buf.getBytes());
					return;
				}
				var chunk = getNamed(res, "value");
				if (!Std.isOfType(chunk, JsTypedArray) || (cast chunk : JsTypedArray).kind != TypedArrays.UINT8) {
					finished = true;
					cleanup();
					var err = typeErr("ReadableStream chunk is not a Uint8Array");
					try readerCancel(reader, err) catch (_:Dynamic) {}
					Promises.reject(out, err);
					return;
				}
				var ta:JsTypedArray = cast chunk;
				if (ta.buffer.data == null) {
					finished = true;
					cleanup();
					var err = typeErr("ReadableStream chunk has a detached ArrayBuffer");
					try readerCancel(reader, err) catch (_:Dynamic) {}
					Promises.reject(out, err);
					return;
				}
				var len = ta.length();
				if (len > 0) buf.addBytes(ta.buffer.data, ta.offset, len);
				pump();
			}, e -> {
				if (finished) return;
				finished = true;
				cleanup();
				Promises.reject(out, e);
			});
		}
		pump();
		return out;
	}
}

@:structInit private class BufferPart {
	public var bytes:Null<Bytes>;
	public var offset:Int;
	public var length:Int;
}

@:structInit class AbortRequest {
	public var promise:JsPromise;
	public var reason:Dynamic;
	public var wasAlreadyErroring:Bool;
}
