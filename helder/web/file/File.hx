package helder.web.file;

import haxe.io.Bytes;
import helder.web.file.Blob.BlobOptions;

// Options for constructing a File (W3C File API §4.1).
@:typescript
typedef FileOptions = {
	var ?type:String;
	var ?endings:String;
	var ?lastModified:Float;
}

// W3C File API §4: Blob with file name and lastModified timestamp.
@:typescript
class File extends Blob {
	public var name(default, null):String;
	public var lastModified(default, null):Float;
	public var webkitRelativePath(default, null):String = "";

	public function new(fileBits:Array<Dynamic>, fileName:String, ?options:FileOptions) {
		super(fileBits, options != null ? {type: options.type, endings: options.endings} : null);
		this.name = fileName;
		var lm = options?.lastModified;
		this.lastModified = lm != null ? coerceLastModified(lm) : Math.ffloor(Date.now().getTime());
	}

	// Fast internal factory taking already-assembled bytes.
	@:noCompletion public static function fromFileBytes(bytes:Bytes, fileName:String, type:String = "", ?lastModified:Float, copy:Bool = true):File {
		var f:File = Type.createEmptyInstance(File);
		var buf = if (!copy) bytes else {
			var dst = Bytes.alloc(bytes.length);
			if (bytes.length > 0) dst.blit(0, bytes, 0, bytes.length);
			dst;
		};
		f.data = buf;
		f.type = MimeType.normalizeBlobType(type);
		f.name = fileName;
		f.lastModified = lastModified != null ? coerceLastModified(lastModified) : Math.ffloor(Date.now().getTime());
		f.webkitRelativePath = "";
		f.script = null;
		return f;
	}

	@:noCompletion public static function coerceLastModified(v:Float):Float {
		if (!Math.isFinite(v) || v == 0) return 0.0;
		return v < 0 ? Math.fceil(v) : Math.ffloor(v);
	}
}
