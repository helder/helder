package helder.web.file;

import haxe.crypto.Base64;
import haxe.io.Bytes;
import helder.core.async.Async;
import helder.engine.dom.DOMException;
import helder.engine.dom.Event;
import helder.engine.dom.EventTarget;
import helder.web.encoding.Encodings;
import helder.web.encoding.TextDecoder;
import helder.web.xhr.ProgressEvent;

private enum ReadMode {
	ArrayBufferMode;
	TextMode(encoding:Null<String>);
	DataUrlMode;
	BinaryStringMode;
}

// W3C File API §6: asynchronous Blob/File reader firing ProgressEvent sequence
// (loadstart -> progress -> load -> loadend, or abort -> loadend).
@:access(helder.engine.dom.Event)
@:typescript
class FileReader extends EventTarget {
	public static inline var EMPTY = 0;
	public static inline var LOADING = 1;
	public static inline var DONE = 2;

	// Hooked per-instance by helder.js.dom.Files to attach ProgressEvent prototype and schedule tasks.
	@:noCompletion public var prepareEvent:Null<Event->Void> = null;
	@:noCompletion public var scheduleTask:Null<(Void->Void)->Void> = null;
	@:noCompletion public var microtaskCheckpoint:Null<Void->Void> = null;

	public var readyState(default, null):Int = EMPTY;
	public var result(default, null):Dynamic = null;
	public var error(default, null):Null<DOMException> = null;
	@:noCompletion public var resultIsArrayBuffer(default, null):Bool = false;

	var generation:Int = 0;

	public function new() {
		super();
	}

	public function readAsArrayBuffer(blob:Blob):Void
		startRead(blob, ArrayBufferMode);

	public function readAsText(blob:Blob, ?encoding:String):Void
		startRead(blob, TextMode(encoding));

	public function readAsDataURL(blob:Blob):Void
		startRead(blob, DataUrlMode);

	public function readAsBinaryString(blob:Blob):Void
		startRead(blob, BinaryStringMode);

	public function abort():Void {
		if (readyState == EMPTY || readyState == DONE) {
			result = null;
			resultIsArrayBuffer = false;
			return;
		}
		var abortGen = ++generation;
		readyState = DONE;
		result = null;
		resultIsArrayBuffer = false;
		fireProgress("abort", false, 0, 0);
		if (generation != abortGen) return;
		fireProgress("loadend", false, 0, 0);
	}

	function enqueueStep(fn:Void->Void):Void {
		if (scheduleTask != null) scheduleTask(fn);
		else Async.launch(_ -> fn());
	}

	function startRead(blob:Blob, mode:ReadMode):Void {
		if (readyState == LOADING)
			throw new DOMException("Failed to execute read on 'FileReader': The object is already busy reading Blobs.", "InvalidStateError");

		readyState = LOADING;
		result = null;
		resultIsArrayBuffer = false;
		error = null;

		var gen = ++generation;
		var bytes = blob.copyBytes();
		var total:Float = bytes.length;
		var blobType = blob.type;

		var finishStep = () -> {
			if (generation != gen) return;
			switch mode {
				case ArrayBufferMode:
					result = bytes;
					resultIsArrayBuffer = true;
				case TextMode(encLabel):
					result = decodeText(bytes, encLabel, blobType);
					resultIsArrayBuffer = false;
				case DataUrlMode:
					var mime = blobType != "" ? blobType : "application/octet-stream";
					result = 'data:$mime;base64,' + (bytes.length > 0 ? Base64.encode(bytes) : "");
					resultIsArrayBuffer = false;
				case BinaryStringMode:
					var buf = new StringBuf();
					for (i in 0...bytes.length)
						buf.addChar(bytes.get(i));
					result = buf.toString();
					resultIsArrayBuffer = false;
			}

			readyState = DONE;
			fireProgress("load", true, total, total);
			if (microtaskCheckpoint != null) microtaskCheckpoint();
			if (generation != gen) return;
			fireProgress("loadend", true, total, total);
		};

		var progressStep = () -> {
			if (generation != gen) return;
			fireProgress("progress", true, total, total);
			if (generation != gen) return;
			enqueueStep(finishStep);
		};

		var startStep = () -> {
			if (generation != gen) return;
			fireProgress("loadstart", false, 0, 0);
			if (generation != gen) return;
			if (bytes.length > 0) enqueueStep(progressStep);
			else enqueueStep(finishStep);
		};

		enqueueStep(startStep);
	}

	function fireProgress(type:String, lengthComputable:Bool, loaded:Float, total:Float):Void {
		var e = new ProgressEvent(type, {
			bubbles: false,
			cancelable: false,
			lengthComputable: lengthComputable,
			loaded: loaded,
			total: total,
		});
		e.isTrusted = true;
		if (prepareEvent != null) prepareEvent(e);
		dispatch(e);
	}

	// W3C File API §6.4 "package data" for Text:
	// 1. BOM sniffing (UTF-8 / UTF-16BE / UTF-16LE)
	// 2. Encoding label argument (if valid)
	// 3. Blob MIME type charset parameter (if valid)
	// 4. Fallback to UTF-8.
	@:noCompletion public static function decodeText(bytes:Bytes, encodingLabel:Null<String>, blobType:String):String {
		var enc:Null<Encoding> = sniffBom(bytes);
		if (enc == null && encodingLabel != null && encodingLabel != "")
			enc = Encodings.fromLabel(encodingLabel);
		if (enc == null && blobType != "") {
			var parsed = MimeType.parse(blobType);
			var cs = parsed != null ? parsed.getParameter("charset") : null;
			if (cs != null && cs != "") enc = Encodings.fromLabel(cs);
		}
		var resolved:Encoding = enc ?? UTF_8;
		return TextDecoder.forEncoding(resolved, false, false).decode(bytes);
	}

	static function sniffBom(bytes:Bytes):Null<Encoding> {
		if (bytes.length >= 3 && bytes.get(0) == 0xEF && bytes.get(1) == 0xBB && bytes.get(2) == 0xBF)
			return UTF_8;
		if (bytes.length >= 2) {
			var b0 = bytes.get(0);
			var b1 = bytes.get(1);
			if (b0 == 0xFE && b1 == 0xFF) return UTF_16BE;
			if (b0 == 0xFF && b1 == 0xFE) return UTF_16LE;
		}
		return null;
	}
}
