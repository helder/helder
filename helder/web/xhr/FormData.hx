package helder.web.xhr;

import haxe.io.Bytes;
import haxe.io.BytesBuffer;

// An entry in a FormData list: either a string value or a binary/file value.
class FormDataEntry {
	public final name:String;
	public final value:Null<String>;
	public final bytes:Null<Bytes>;
	public final filename:Null<String>;
	public final contentType:Null<String>;
	public final isFile:Bool;
	@:noCompletion public var jsFile:Dynamic = null;

	public function new(name:String, ?value:String, ?bytes:Bytes, ?filename:String, ?contentType:String, isFile = false, ?jsFile:Dynamic) {
		this.name = name;
		this.value = value;
		this.bytes = bytes;
		this.filename = filename;
		this.contentType = contentType;
		this.isFile = isFile;
		this.jsFile = jsFile;
	}
}

// The XMLHttpRequest Standard's FormData interface (xhr.spec.whatwg.org, 5):
// an ordered entry list of string or binary values with multipart/form-data
// serialization.
@:typescript
class FormData {
	@:noCompletion public var script:Dynamic = null;

	static var boundaryCounter = 0;

	var list:Array<FormDataEntry> = [];

	public function new() {}

	public function append(name:String, value:String):Void {
		list.push(new FormDataEntry(name, value));
	}

	@:noCompletion public function appendBytes(name:String, bytes:Bytes, filename = "blob", contentType = "", ?jsFile:Dynamic):Void {
		var copy = Bytes.alloc(bytes.length);
		if (bytes.length > 0) copy.blit(0, bytes, 0, bytes.length);
		list.push(new FormDataEntry(name, null, copy, filename, contentType, true, jsFile));
	}

	public function delete(name:String):Void {
		var i = 0;
		while (i < list.length) {
			if (list[i].name == name) list.splice(i, 1) else i++;
		}
	}

	public function get(name:String):Null<String> {
		for (e in list)
			if (e.name == name) return e.isFile ? (e.bytes != null ? e.bytes.toString() : "") : e.value;
		return null;
	}

	@:noCompletion public function getEntry(name:String):Null<FormDataEntry> {
		for (e in list)
			if (e.name == name) return e;
		return null;
	}

	public function getAll(name:String):Array<String> {
		var out:Array<String> = [];
		for (e in list)
			if (e.name == name) out.push(e.isFile ? (e.bytes != null ? e.bytes.toString() : "") : (e.value ?? ""));
		return out;
	}

	@:noCompletion public function getAllEntries(name:String):Array<FormDataEntry> {
		var out:Array<FormDataEntry> = [];
		for (e in list)
			if (e.name == name) out.push(e);
		return out;
	}

	public function has(name:String):Bool {
		for (e in list)
			if (e.name == name) return true;
		return false;
	}

	public function set(name:String, value:String):Void {
		setEntry(new FormDataEntry(name, value));
	}

	@:noCompletion public function setBytes(name:String, bytes:Bytes, filename = "blob", contentType = "", ?jsFile:Dynamic):Void {
		var copy = Bytes.alloc(bytes.length);
		if (bytes.length > 0) copy.blit(0, bytes, 0, bytes.length);
		setEntry(new FormDataEntry(name, null, copy, filename, contentType, true, jsFile));
	}

	function setEntry(entry:FormDataEntry):Void {
		var replaced = false;
		var i = 0;
		while (i < list.length) {
			if (list[i].name == entry.name) {
				if (!replaced) {
					list[i] = entry;
					replaced = true;
					i++;
				} else {
					list.splice(i, 1);
				}
			} else {
				i++;
			}
		}
		if (!replaced) list.push(entry);
	}

	@:noCompletion public function rawEntries():Array<FormDataEntry>
		return list.copy();

	@:noCompletion public function liveEntries():Array<FormDataEntry>
		return list;

	public function keys():Array<String>
		return [for (e in list) e.name];

	public function values():Array<String>
		return [for (e in list) e.isFile ? (e.bytes != null ? e.bytes.toString() : "") : (e.value ?? "")];

	// RFC 7578 / WHATWG HTML multipart/form-data encoding algorithm.
	@:noCompletion public function encodeMultipart():{bytes:Bytes, contentType:String} {
		var boundary = '----helderFormBoundary${++boundaryCounter}a7f3c9e1';
		var out = new BytesBuffer();
		for (e in list) {
			out.addString('--$boundary\r\n');
			var safeName = escapeParam(normalizeNewlines(e.name));
			if (e.isFile) {
				var safeFile = escapeParam(e.filename ?? "blob");
				out.addString('Content-Disposition: form-data; name="$safeName"; filename="$safeFile"\r\n');
				var ct = (e.contentType != null && e.contentType != "") ? e.contentType : "application/octet-stream";
				out.addString('Content-Type: $ct\r\n\r\n');
				if (e.bytes != null && e.bytes.length > 0) out.add(e.bytes);
			} else {
				out.addString('Content-Disposition: form-data; name="$safeName"\r\n\r\n');
				out.addString(normalizeNewlines(e.value ?? ""));
			}
			out.addString('\r\n');
		}
		out.addString('--$boundary--\r\n');
		return {
			bytes: out.getBytes(),
			contentType: 'multipart/form-data; boundary=$boundary',
		};
	}

	static function normalizeNewlines(s:String):String {
		var out = new StringBuf();
		var i = 0;
		while (i < s.length) {
			var c = s.charCodeAt(i);
			if (c == 0x0D) {
				out.add("\r\n");
				if (i + 1 < s.length && s.charCodeAt(i + 1) == 0x0A) i += 2 else i++;
			} else if (c == 0x0A) {
				out.add("\r\n");
				i++;
			} else {
				out.addChar(c);
				i++;
			}
		}
		return out.toString();
	}

	static function escapeParam(s:String):String {
		var out = new StringBuf();
		for (i in 0...s.length) {
			var c = s.charCodeAt(i);
			switch c {
				case 0x0A: out.add("%0A");
				case 0x0D: out.add("%0D");
				case 0x22: out.add("%22");
				case _: out.addChar(c);
			}
		}
		return out.toString();
	}
}
