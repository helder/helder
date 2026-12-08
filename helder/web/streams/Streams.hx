package helder.web.streams;

import haxe.Exception;
import haxe.io.Bytes;
import helder.web.encoding.TextDecoder.TextDecoderOptions;
import helder.web.streams.Compression;
import helder.web.streams.Encoding;

class StreamError extends Exception {
	public final name:String;

	public function new(name:String, message:String) {
		super(message);
		this.name = name;
	}

	public static inline function typeError(msg:String):StreamError
		return new StreamError("TypeError", msg);

	public static inline function rangeError(msg:String):StreamError
		return new StreamError("RangeError", msg);
}

typedef QueuingStrategy<T> = {
	var ?highWaterMark:Float;
	var ?size:T->Float;
}

class CountQueuingStrategy {
	public final highWaterMark:Float;

	public function new(highWaterMark:Float) {
		this.highWaterMark = highWaterMark;
	}

	public function size(_:Dynamic):Float
		return 1.0;
}

class ByteLengthQueuingStrategy {
	public final highWaterMark:Float;

	public function new(highWaterMark:Float) {
		this.highWaterMark = highWaterMark;
	}

	public function size(chunk:Bytes):Float
		return chunk != null ? chunk.length : 0.0;
}

typedef ReadResult<T> = {
	var value:Null<T>;
	var done:Bool;
}

typedef UnderlyingSource<T> = {
	var ?start:ReadableStreamController<T>->Void;
	var ?pull:ReadableStreamController<T>->Void;
	var ?cancel:Dynamic->Void;
}

typedef UnderlyingSink<T> = {
	var ?start:WritableStreamController->Void;
	var ?write:(T, WritableStreamController) -> Void;
	var ?close:Void->Void;
	var ?abort:Dynamic->Void;
}

typedef Transformer<I, O> = {
	var ?start:TransformStreamController<O>->Void;
	var ?transform:(I, TransformStreamController<O>) -> Void;
	var ?flush:TransformStreamController<O>->Void;
}

class ReadableStreamController<T> {
	final stream:ReadableStream<T>;

	@:allow(helder.web.streams)
	function new(stream:ReadableStream<T>) {
		this.stream = stream;
	}

	public var desiredSize(get, never):Null<Float>;

	function get_desiredSize():Null<Float>
		return stream.desiredSize();

	public function enqueue(chunk:T):Void
		stream.enqueueInternal(chunk);

	public function close():Void
		stream.closeInternal();

	public function error(e:Dynamic):Void
		stream.errorInternal(e);
}

class ReadableStreamReader<T> {
	var stream:Null<ReadableStream<T>>;

	@:allow(helder.web.streams)
	function new(stream:ReadableStream<T>) {
		this.stream = stream;
	}

	public function read():ReadResult<T> {
		if (stream == null) throw StreamError.typeError("Reader lock has been released");
		return stream.readInternal();
	}

	public function cancel(?reason:Dynamic):Void {
		if (stream == null) throw StreamError.typeError("Reader lock has been released");
		stream.cancelInternal(reason);
	}

	public function releaseLock():Void {
		if (stream == null) return;
		stream.unlockInternal();
		stream = null;
	}
}

class ReadableStream<T> {
	static inline var READABLE = 0;
	static inline var CLOSED = 1;
	static inline var ERRORED = 2;

	final queue:StreamQueue<T> = new StreamQueue<T>();
	final highWaterMark:Float;
	final sizeFn:Null<T->Float>;
	final pullFn:Null<ReadableStreamController<T>->Void>;
	final cancelFn:Null<Dynamic->Void>;
	final controller:ReadableStreamController<T>;

	var state:Int = READABLE;
	var closeRequested:Bool = false;
	var storedError:Dynamic = null;
	var reader:Null<ReadableStreamReader<T>> = null;

	public var locked(get, never):Bool;

	public function new(?source:UnderlyingSource<T>, ?strategy:QueuingStrategy<T>) {
		var hwm = strategy != null && strategy.highWaterMark != null ? strategy.highWaterMark : 1.0;
		if (Math.isNaN(hwm) || hwm < 0) throw StreamError.rangeError("Invalid highWaterMark");
		highWaterMark = hwm;
		sizeFn = strategy != null ? strategy.size : null;
		pullFn = source != null ? source.pull : null;
		cancelFn = source != null ? source.cancel : null;
		controller = new ReadableStreamController<T>(this);
		if (source != null && source.start != null) {
			try source.start(controller) catch (e:Dynamic) errorInternal(e);
		}
	}

	inline function get_locked():Bool
		return reader != null;

	public function getReader():ReadableStreamReader<T> {
		if (reader != null) throw StreamError.typeError("ReadableStream is locked");
		var r = new ReadableStreamReader<T>(this);
		reader = r;
		return r;
	}

	public function cancel(?reason:Dynamic):Void {
		if (reader != null) throw StreamError.typeError("Cannot cancel a locked ReadableStream");
		cancelInternal(reason);
	}

	public function pipeTo(dest:WritableStream<T>):Void {
		var r = getReader();
		var w = dest.getWriter();
		try {
			while (true) {
				var res = r.read();
				if (res.done) {
					w.close();
					break;
				}
				w.write(res.value);
			}
		} catch (e:Dynamic) {
			try w.abort(e) catch (_:Dynamic) {}
			r.releaseLock();
			w.releaseLock();
			throw e;
		}
		r.releaseLock();
		w.releaseLock();
	}

	public function pipeThrough<O>(transform:TransformStream<T, O>):ReadableStream<O> {
		pipeTo(transform.writable);
		return transform.readable;
	}

	public function collect():Array<T> {
		var out:Array<T> = [];
		var r = getReader();
		try {
			while (true) {
				var res = r.read();
				if (res.done) break;
				out.push(res.value);
			}
		} catch (e:Dynamic) {
			r.releaseLock();
			throw e;
		}
		r.releaseLock();
		return out;
	}

	@:allow(helder.web.streams)
	function desiredSize():Null<Float> {
		return switch state {
			case ERRORED: null;
			case CLOSED: 0.0;
			case _: highWaterMark - queue.totalSize;
		};
	}

	@:allow(helder.web.streams)
	function enqueueInternal(chunk:T):Void {
		if (closeRequested || state != READABLE) throw StreamError.typeError("Cannot enqueue into a closed or errored stream");
		var sz = sizeFn != null ? sizeFn(chunk) : 1.0;
		if (Math.isNaN(sz) || sz < 0 || !Math.isFinite(sz)) {
			var err = StreamError.rangeError("Invalid chunk size");
			errorInternal(err);
			throw err;
		}
		queue.enqueue(chunk, sz);
	}

	@:allow(helder.web.streams)
	function closeInternal():Void {
		if (closeRequested || state != READABLE) throw StreamError.typeError("Cannot close stream");
		closeRequested = true;
		if (queue.isEmpty()) state = CLOSED;
	}

	@:allow(helder.web.streams)
	function errorInternal(e:Dynamic):Void {
		if (state != READABLE) return;
		queue.reset();
		state = ERRORED;
		storedError = e;
	}

	@:allow(helder.web.streams)
	function readInternal():ReadResult<T> {
		if (queue.isEmpty() && state == READABLE && !closeRequested && pullFn != null) {
			try pullFn(controller) catch (e:Dynamic) errorInternal(e);
		}
		if (!queue.isEmpty()) {
			var v = queue.dequeue();
			if (closeRequested && queue.isEmpty()) state = CLOSED;
			return {value: v, done: false};
		}
		if (state == CLOSED) return {value: null, done: true};
		if (state == ERRORED) throw storedError;
		return {value: null, done: true};
	}

	@:allow(helder.web.streams)
	function cancelInternal(reason:Dynamic):Void {
		if (state == CLOSED) return;
		if (state == ERRORED) throw storedError;
		queue.reset();
		state = CLOSED;
		if (cancelFn != null) cancelFn(reason);
	}

	@:allow(helder.web.streams)
	function unlockInternal():Void {
		reader = null;
	}
}

class WritableStreamController {
	final stream:WritableStream<Dynamic>;

	@:allow(helder.web.streams)
	function new(stream:WritableStream<Dynamic>) {
		this.stream = stream;
	}

	public function error(e:Dynamic):Void
		stream.errorInternal(e);
}

class WritableStreamWriter<T> {
	var stream:Null<WritableStream<T>>;

	@:allow(helder.web.streams)
	function new(stream:WritableStream<T>) {
		this.stream = stream;
	}

	public var desiredSize(get, never):Null<Float>;

	function get_desiredSize():Null<Float> {
		if (stream == null) throw StreamError.typeError("Writer lock has been released");
		return stream.desiredSize();
	}

	public function write(chunk:T):Void {
		if (stream == null) throw StreamError.typeError("Writer lock has been released");
		stream.writeInternal(chunk);
	}

	public function close():Void {
		if (stream == null) throw StreamError.typeError("Writer lock has been released");
		stream.closeInternal();
	}

	public function abort(?reason:Dynamic):Void {
		if (stream == null) throw StreamError.typeError("Writer lock has been released");
		stream.abortInternal(reason);
	}

	public function releaseLock():Void {
		if (stream == null) return;
		stream.unlockInternal();
		stream = null;
	}
}

class WritableStream<T> {
	static inline var WRITABLE = 0;
	static inline var CLOSED = 1;
	static inline var ERRORED = 2;

	final highWaterMark:Float;
	final writeFn:Null<(T, WritableStreamController) -> Void>;
	final closeFn:Null<Void->Void>;
	final abortFn:Null<Dynamic->Void>;
	final controller:WritableStreamController;

	var state:Int = WRITABLE;
	var storedError:Dynamic = null;
	var writer:Null<WritableStreamWriter<T>> = null;

	public var locked(get, never):Bool;

	public function new(?sink:UnderlyingSink<T>, ?strategy:QueuingStrategy<T>) {
		var hwm = strategy != null && strategy.highWaterMark != null ? strategy.highWaterMark : 1.0;
		if (Math.isNaN(hwm) || hwm < 0) throw StreamError.rangeError("Invalid highWaterMark");
		highWaterMark = hwm;
		writeFn = sink != null ? sink.write : null;
		closeFn = sink != null ? sink.close : null;
		abortFn = sink != null ? sink.abort : null;
		controller = new WritableStreamController(cast this);
		if (sink != null && sink.start != null) {
			try sink.start(controller) catch (e:Dynamic) errorInternal(e);
		}
	}

	inline function get_locked():Bool
		return writer != null;

	public function getWriter():WritableStreamWriter<T> {
		if (writer != null) throw StreamError.typeError("WritableStream is locked");
		var w = new WritableStreamWriter<T>(this);
		writer = w;
		return w;
	}

	public function close():Void {
		if (writer != null) throw StreamError.typeError("Cannot close a locked WritableStream");
		closeInternal();
	}

	public function abort(?reason:Dynamic):Void {
		if (writer != null) throw StreamError.typeError("Cannot abort a locked WritableStream");
		abortInternal(reason);
	}

	@:allow(helder.web.streams)
	function desiredSize():Null<Float> {
		return switch state {
			case ERRORED: null;
			case CLOSED: 0.0;
			case _: highWaterMark;
		};
	}

	@:allow(helder.web.streams)
	function writeInternal(chunk:T):Void {
		if (state == ERRORED) throw storedError;
		if (state == CLOSED) throw StreamError.typeError("Cannot write to a closed WritableStream");
		if (writeFn != null) {
			try writeFn(chunk, controller) catch (e:Dynamic) {
				errorInternal(e);
				throw e;
			}
		}
	}

	@:allow(helder.web.streams)
	function closeInternal():Void {
		if (state == ERRORED) throw storedError;
		if (state == CLOSED) throw StreamError.typeError("WritableStream is already closed");
		if (closeFn != null) {
			try closeFn() catch (e:Dynamic) {
				errorInternal(e);
				throw e;
			}
		}
		state = CLOSED;
	}

	@:allow(helder.web.streams)
	function abortInternal(reason:Dynamic):Void {
		if (state == CLOSED || state == ERRORED) return;
		state = ERRORED;
		storedError = reason;
		if (abortFn != null) abortFn(reason);
	}

	@:allow(helder.web.streams)
	function errorInternal(e:Dynamic):Void {
		if (state != WRITABLE) return;
		state = ERRORED;
		storedError = e;
	}

	@:allow(helder.web.streams)
	function unlockInternal():Void {
		writer = null;
	}
}

class TransformStreamController<O> {
	final readableController:ReadableStreamController<O>;
	final writable:WritableStream<Dynamic>;

	@:allow(helder.web.streams)
	function new(rc:ReadableStreamController<O>, writable:WritableStream<Dynamic>) {
		this.readableController = rc;
		this.writable = writable;
	}

	public var desiredSize(get, never):Null<Float>;

	function get_desiredSize():Null<Float>
		return readableController.desiredSize;

	public function enqueue(chunk:O):Void
		readableController.enqueue(chunk);

	public function error(reason:Dynamic):Void {
		readableController.error(reason);
		writable.errorInternal(reason);
	}

	public function terminate():Void {
		readableController.close();
		writable.errorInternal(StreamError.typeError("TransformStream has been terminated"));
	}
}

class TransformStream<I, O> {
	public final readable:ReadableStream<O>;
	public final writable:WritableStream<I>;

	public function new(?transformer:Transformer<I, O>, ?writableStrategy:QueuingStrategy<I>, ?readableStrategy:QueuingStrategy<O>) {
		var rc:ReadableStreamController<O> = null;
		readable = new ReadableStream<O>({
			start: c -> rc = c
		}, readableStrategy ?? {highWaterMark: 0.0});
		var tc:TransformStreamController<O> = null;
		var transformFn = transformer != null ? transformer.transform : null;
		var flushFn = transformer != null ? transformer.flush : null;
		writable = new WritableStream<I>({
			write: (chunk, _) -> {
				if (transformFn != null) transformFn(chunk, tc) else rc.enqueue(cast chunk);
			},
			close: () -> {
				if (flushFn != null) flushFn(tc);
				rc.close();
			},
			abort: reason -> rc.error(reason)
		}, writableStrategy);
		tc = new TransformStreamController<O>(rc, cast writable);
		if (transformer != null && transformer.start != null) transformer.start(tc);
	}
}

class CompressionStream extends TransformStream<Bytes, Bytes> {
	public function new(format:String) {
		var fmt = Compression.parseFormat(format);
		var comp = new Compressor(fmt);
		super({
			transform: (chunk, ctrl) -> {
				var out = comp.write(chunk);
				if (out.length > 0) ctrl.enqueue(out);
			},
			flush: ctrl -> {
				var out = comp.finish();
				if (out.length > 0) ctrl.enqueue(out);
			}
		});
	}
}

class DecompressionStream extends TransformStream<Bytes, Bytes> {
	public function new(format:String) {
		var fmt = Compression.parseFormat(format);
		var decomp = new Decompressor(fmt);
		super({
			transform: (chunk, ctrl) -> {
				var out = decomp.write(chunk);
				if (out.length > 0) ctrl.enqueue(out);
			},
			flush: ctrl -> {
				var out = decomp.finish();
				if (out.length > 0) ctrl.enqueue(out);
			}
		});
	}
}

class TextEncoderStream extends TransformStream<String, Bytes> {
	public final encoding:String = "utf-8";

	public function new() {
		var enc = new Utf8StreamEncoder();
		super({
			transform: (chunk, ctrl) -> {
				var out = enc.encode(chunk);
				if (out != null && out.length > 0) ctrl.enqueue(out);
			},
			flush: ctrl -> {
				var out = enc.flush();
				if (out != null && out.length > 0) ctrl.enqueue(out);
			}
		});
	}
}

class TextDecoderStream extends TransformStream<Bytes, String> {
	public final encoding:String;
	public final fatal:Bool;
	public final ignoreBOM:Bool;

	public function new(label:String = "utf-8", ?options:TextDecoderOptions) {
		var dec = new TextStreamDecoder(label, options);
		encoding = dec.encoding;
		fatal = dec.fatal;
		ignoreBOM = dec.ignoreBOM;
		super({
			transform: (chunk, ctrl) -> {
				var out = dec.decode(chunk, 0, chunk != null ? chunk.length : 0);
				if (out != null && out.length > 0) ctrl.enqueue(out);
			},
			flush: ctrl -> {
				var out = dec.flush();
				if (out != null && out.length > 0) ctrl.enqueue(out);
			}
		});
	}
}
