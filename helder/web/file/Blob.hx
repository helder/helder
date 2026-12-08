package helder.web.file;

import haxe.Exception;
import haxe.io.Bytes;
import haxe.io.BytesBuffer;
import helder.core.async.Task;
import helder.web.encoding.TextDecoder;

// Options for constructing a Blob (W3C File API §3.1).
@:typescript
typedef BlobOptions = {
	var ?type:String;
	var ?endings:String;
}

// Errors thrown by File API operations (mapped to JS TypeError / RangeError by Files.hx).
@:typescript
class FileError extends Exception {
	public final name:String;

	public function new(name:String, message:String) {
		super(message);
		this.name = name;
	}

	public static inline function typeError(message:String):FileError
		return new FileError("TypeError", message);
}

// W3C File API §3: immutable raw byte sequence with optional MIME type,
// slicing, and async body readers (w3c.github.io/FileAPI).
@:typescript
class Blob {
	@:noCompletion public var script:Dynamic = null;
	@:noCompletion public var data(default, null):Bytes;

	public var size(get, never):Int;
	public var type(default, null):String;

	public function new(?parts:Array<Dynamic>, ?options:BlobOptions) {
		var endings = options?.endings ?? "transparent";
		if (endings != "transparent" && endings != "native")
			throw FileError.typeError('Invalid Blob endings value: "$endings"');

		var out = new BytesBuffer();
		if (parts != null) {
			for (part in parts) {
				if (Std.isOfType(part, Blob)) {
					var b:Blob = cast part;
					if (b.data.length > 0) out.add(b.data);
				} else if (Std.isOfType(part, Bytes)) {
					var bytes:Bytes = cast part;
					if (bytes.length > 0) out.add(bytes);
				} else {
					var s = Std.string(part);
					if (endings == "native") s = convertLineEndingsToNative(s);
					var encoded = Bytes.ofString(s);
					if (encoded.length > 0) out.add(encoded);
				}
			}
		}
		this.data = out.getBytes();
		this.type = MimeType.parseBlobType(options?.type ?? "");
	}

	// Internal / fast factory taking already-assembled bytes (makes a defensive copy).
	@:noCompletion public static function fromBytes(bytes:Bytes, type:String = "", copy:Bool = true, normalize:Bool = true):Blob {
		var b:Blob = Type.createEmptyInstance(Blob);
		var buf = if (!copy) bytes else {
			var dst = Bytes.alloc(bytes.length);
			if (bytes.length > 0) dst.blit(0, bytes, 0, bytes.length);
			dst;
		};
		b.data = buf;
		b.type = normalize ? MimeType.parseBlobType(type) : type;
		b.script = null;
		return b;
	}

	function get_size():Int
		return data.length;

	public function slice(?start:Int, ?end:Int, ?contentType:String):Blob {
		var len = data.length;
		var relStart = if (start == null) 0 else if (start < 0) (len + start < 0 ? 0 : len + start) else (start > len ? len : start);
		var relEnd = if (end == null) len else if (end < 0) (len + end < 0 ? 0 : len + end) else (end > len ? len : end);
		var span = relEnd > relStart ? relEnd - relStart : 0;
		var sliced = Bytes.alloc(span);
		if (span > 0) sliced.blit(0, data, relStart, span);
		return fromBytes(sliced, MimeType.normalizeBlobType(contentType ?? ""), false, false);
	}

	public function text():Task<String> {
		var decoder = new TextDecoder("utf-8");
		return Task.resolved(decoder.decode(data));
	}

	public function arrayBuffer():Task<Bytes>
		return Task.resolved(copyBytes());

	public function bytes():Task<Bytes>
		return Task.resolved(copyBytes());

	@:noCompletion public function copyBytes():Bytes {
		var dst = Bytes.alloc(data.length);
		if (data.length > 0) dst.blit(0, data, 0, data.length);
		return dst;
	}

	@:noCompletion public static function convertLineEndingsToNative(s:String):String {
		#if (windows || hxmc.target == "windows-x86_64" || hxmc.target == "windows-arm64")
		var native = "\r\n";
		#else
		var native = "\n";
		#end
		var out = new StringBuf();
		var i = 0;
		var len = s.length;
		while (i < len) {
			var c = StringTools.fastCodeAt(s, i);
			if (c == 0x0D) {
				out.add(native);
				if (i + 1 < len && StringTools.fastCodeAt(s, i + 1) == 0x0A) i += 2 else i++;
			} else if (c == 0x0A) {
				out.add(native);
				i++;
			} else {
				out.addChar(c);
				i++;
			}
		}
		return out.toString();
	}
}
