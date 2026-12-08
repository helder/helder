package helder.js.dom;

import haxe.ds.ObjectMap;
import haxe.io.Bytes;
import haxe.io.BytesBuffer;
import helder.core.url.Url;
import helder.js.Buffers;
import helder.js.Builtins;
import helder.js.Lib.*;
import helder.js.Promises;
import helder.js.Strings;
import helder.js.Symbols;
import helder.js.TypedArrays;
import helder.js.Values;
import helder.js.dom.Bind.*;
import helder.js.dom.Bind.JsDom;
import helder.web.encoding.TextDecoder;
import helder.web.file.Blob;
import helder.web.file.Blob.FileError;
import helder.web.file.File;
import helder.web.file.FileReader;
import helder.web.file.ObjectUrl;
import helder.web.xhr.ProgressEvent;

private class FileListData {
	public final files:Array<File>;
	public var script:Null<JsDom> = null;

	public function new(files:Array<File>) {
		this.files = files;
	}
}

// W3C File API as a script sees it: Blob, File, FileList, FileReader, and
// URL.createObjectURL / URL.revokeObjectURL, installed lazily by the "file"
// group (helder.js.Groups).
@:access(helder.js.Builtins)
@:access(helder.js.Promises)
@:access(helder.js.Strings)
@:access(helder.engine.dom.Event)
class Files {
	static final readerBufferCache = new ObjectMap<FileReader, {bytes:Bytes, jsBuf:Dynamic}>();
	static final dataTransferFiles = new ObjectMap<Dynamic, Array<File>>();
	static final inputFiles = new ObjectMap<Dynamic, FileListData>();

	@:world.links("file")
	public static function setup() {
		Bind.errorMappers.push(e -> {
			if (!Std.isOfType(e, FileError)) return null;
			var fe:FileError = cast e;
			return Builtins.makeError(fe.name, fe.message);
		});

		// Ensure ProgressEvent prototype exists if Xhrs has not been installed yet.
		if (!protos.exists("ProgressEvent")) {
			var pe = iface("ProgressEvent", "Event", 1, (a, nt) -> {
				var d = dict(arg(a, 1));
				var loadedVal = member(d, "loaded");
				var totalVal = member(d, "total");
				var e = new ProgressEvent(str(a[0]), {
					bubbles: memberBool(d, "bubbles"),
					cancelable: memberBool(d, "cancelable"),
					composed: memberBool(d, "composed"),
					lengthComputable: memberBool(d, "lengthComputable"),
					loaded: absent(loadedVal) ? 0.0 : num(loadedVal),
					total: absent(totalVal) ? 0.0 : num(totalVal),
				});
				var o = Events.object(e, protoFor(nt, "ProgressEvent"));
				e.script = o;
				return o;
			});
			attr(pe, "lengthComputable", t -> self(t, ProgressEvent).lengthComputable);
			attr(pe, "loaded", t -> self(t, ProgressEvent).loaded);
			attr(pe, "total", t -> self(t, ProgressEvent).total);
		}

		// Blob
		var bp = iface("Blob", null, 0, (a, nt) -> {
			var rawParts = arg(a, 0);
			var opts = dict(arg(a, 1));
			var typeStr = "";
			var endings = "transparent";
			if (opts != null) {
				var t = member(opts, "type");
				if (!absent(t)) typeStr = str(t);
				var e = member(opts, "endings");
				if (!absent(e)) {
					endings = str(e);
					if (endings != "transparent" && endings != "native")
						return error("TypeError", 'Failed to construct \'Blob\': The provided value \'$endings\' is not a valid enum value of type EndingType.');
				}
			}
			var bytes = assembleParts(rawParts, endings);
			var b = Blob.fromBytes(bytes, typeStr, false);
			return b.script = new JsDom(protoFor(nt, "Blob"), b);
		});
		attr(bp, "size", t -> int(self(t, Blob).size));
		attr(bp, "type", t -> self(t, Blob).type);
		op(bp, "slice", 0, (t, a) -> {
			var b = self(t, Blob);
			var startArg = arg(a, 0);
			var endArg = arg(a, 1);
			var typeArg = arg(a, 2);
			var s:Null<Int> = absent(startArg) ? null : clampLongLong(startArg, b.size);
			var e:Null<Int> = absent(endArg) ? null : clampLongLong(endArg, b.size);
			var ct = absent(typeArg) ? "" : str(typeArg);
			return wrap(b.slice(s, e, ct));
		});
		bp.setOwn("text", Builtins.native("text", 0, (t, _, _) -> runBlobBody(t, b -> new TextDecoder("utf-8").decode(b.data))), 0);
		bp.setOwn("arrayBuffer", Builtins.native("arrayBuffer", 0, (t, _, _) -> runBlobBody(t, b -> toArrayBuffer(b.copyBytes()))), 0);
		bp.setOwn("bytes", Builtins.native("bytes", 0, (t, _, _) -> runBlobBody(t, b -> TypedArrays.ofBytes(b.copyBytes()))), 0);
		op(bp, "stream", 0, (t, _) -> Streams.createBytesStream(self(t, Blob).copyBytes()));
		op(bp, "textStream", 0, (t, _) -> {
			var b = self(t, Blob);
			var text = b.data.length == 0 ? "" : new TextDecoder("utf-8").decode(b.data);
			return Streams.createTextStream(text);
		});

		// File extends Blob
		var fp = iface("File", "Blob", 2, (a, nt) -> {
			if (a.length < 2)
				return error("TypeError", 'Failed to construct \'File\': 2 arguments required, but only ${a.length} present.');
			var rawParts = a[0];
			var fileName = usv(a[1]);
			var opts = dict(arg(a, 2));
			var typeStr = "";
			var endings = "transparent";
			var lastModified:Null<Float> = null;
			if (opts != null) {
				var t = member(opts, "type");
				if (!absent(t)) typeStr = str(t);
				var e = member(opts, "endings");
				if (!absent(e)) {
					endings = str(e);
					if (endings != "transparent" && endings != "native")
						return error("TypeError", 'Failed to construct \'File\': The provided value \'$endings\' is not a valid enum value of type EndingType.');
				}
				var lm = member(opts, "lastModified");
				if (!absent(lm)) lastModified = num(lm);
			}
			var bytes = assembleParts(rawParts, endings);
			var f = File.fromFileBytes(bytes, fileName, typeStr, lastModified, false);
			return f.script = new JsDom(protoFor(nt, "File"), f);
		});
		attr(fp, "name", t -> self(t, File).name);
		attr(fp, "lastModified", t -> self(t, File).lastModified);
		attr(fp, "webkitRelativePath", t -> self(t, File).webkitRelativePath);

		// Register File before Blob so File instances wrap with File.prototype.
		Bind.register(x -> if (Std.isOfType(x, File)) {
			var f:File = cast x;
			f.script ?? (f.script = new JsDom(fp, f));
		} else if (Std.isOfType(x, Blob)) {
			var b:Blob = cast x;
			b.script ?? (b.script = new JsDom(bp, b));
		} else null);

		// FileReader extends EventTarget
		var frp = iface("FileReader", "EventTarget", 0, (_, nt) -> {
			var fr = new FileReader();
			fr.prepareEvent = e -> {
				if (Std.isOfType(e, ProgressEvent) && e.script == null)
					e.script = Events.object(e, proto("ProgressEvent"));
			};
			fr.microtaskCheckpoint = Promises.drain;
			fr.scheduleTask = step -> {
				var setImm = Builtins.globals.get("setImmediate");
				if (isCallable(setImm)) {
					call(setImm, undef(), [Builtins.native("", 0, (_, _, _) -> {
						step();
						return undef();
					})]);
				} else {
					Promises.enqueue(step);
				}
			};
			return fr.script = new JsDom(protoFor(nt, "FileReader"), fr);
		});
		Bind.register(x -> if (Std.isOfType(x, FileReader)) {
			var fr:FileReader = cast x;
			fr.script ?? (fr.script = new JsDom(frp, fr));
		} else null);

		constant(frp, "EMPTY", FileReader.EMPTY);
		constant(frp, "LOADING", FileReader.LOADING);
		constant(frp, "DONE", FileReader.DONE);

		Events.handler(frp, "onloadstart", "loadstart");
		Events.handler(frp, "onprogress", "progress");
		Events.handler(frp, "onload", "load");
		Events.handler(frp, "onabort", "abort");
		Events.handler(frp, "onerror", "error");
		Events.handler(frp, "onloadend", "loadend");

		attr(frp, "readyState", t -> int(self(t, FileReader).readyState));
		attr(frp, "result", t -> {
			var fr = self(t, FileReader);
			var r = fr.result;
			if (r == null) return null;
			if (fr.resultIsArrayBuffer && Std.isOfType(r, Bytes)) {
				var b:Bytes = cast r;
				var cached = readerBufferCache.get(fr);
				if (cached != null && cached.bytes == b) return cached.jsBuf;
				var jsBuf = toArrayBuffer(b);
				readerBufferCache.set(fr, {bytes: b, jsBuf: jsBuf});
				return jsBuf;
			}
			return r;
		});
		attr(frp, "error", t -> {
			var err = self(t, FileReader).error;
			return err == null ? null : wrap(err);
		});

		op(frp, "readAsArrayBuffer", 1, (t, a) -> {
			self(t, FileReader).readAsArrayBuffer(extractBlobArg(a[0], "readAsArrayBuffer"));
			return undef();
		});
		op(frp, "readAsText", 1, (t, a) -> {
			var enc = absent(arg(a, 1)) ? null : str(a[1]);
			self(t, FileReader).readAsText(extractBlobArg(a[0], "readAsText"), enc);
			return undef();
		});
		op(frp, "readAsDataURL", 1, (t, a) -> {
			self(t, FileReader).readAsDataURL(extractBlobArg(a[0], "readAsDataURL"));
			return undef();
		});
		op(frp, "readAsBinaryString", 1, (t, a) -> {
			self(t, FileReader).readAsBinaryString(extractBlobArg(a[0], "readAsBinaryString"));
			return undef();
		});
		op(frp, "abort", 0, (t, _) -> {
			self(t, FileReader).abort();
			return undef();
		});

		// Wire URL.createObjectURL and URL.revokeObjectURL onto global URL.
		Builtins.installWebUrl();
		var urlCtor:Dynamic = Builtins.globals.get("URL");
		if (Std.isOfType(urlCtor, JsObject)) {
			var u:JsObject = cast urlCtor;
			u.setOwn("createObjectURL", Builtins.native("createObjectURL", 1, (_, a, _) -> {
				if (a.length < 1)
					return error("TypeError", "Failed to execute 'createObjectURL' on 'URL': 1 argument required, but only 0 present.");
				var blob = extractBlobArg(a[0], "createObjectURL");
				var owner = Messages.currentOwner != null ? Messages.currentOwner() : null;
				var origin = "null";
				if (owner != null) {
					origin = owner.origin();
				} else {
					var urlStr = currentBaseUrl();
					if (urlStr != null && urlStr != "") {
						var parsed = Url.parse(urlStr);
						if (parsed != null) origin = parsed.origin();
					}
				}
				return ObjectUrl.create(blob, origin);
			}), 0);
			u.setOwn("revokeObjectURL", Builtins.native("revokeObjectURL", 1, (_, a, _) -> {
				if (a.length < 1)
					return error("TypeError", "Failed to execute 'revokeObjectURL' on 'URL': 1 argument required, but only 0 present.");
				ObjectUrl.revoke(str(a[0]));
				return undef();
			}), 0);
		}

		// FileList (W3C File API §5)
		var flp = iface("FileList", null, 0, (_, _) -> error("TypeError", "Illegal constructor"));
		attr(flp, "length", t -> int(self(t, FileListData).files.length));
		op(flp, "item", 1, (t, a) -> {
			var fl = self(t, FileListData);
			if (a.length < 1) return error("TypeError", "Failed to execute 'item' on 'FileList': 1 argument required, but only 0 present.");
			var i = Std.int(num(a[0]));
			return i >= 0 && i < fl.files.length ? wrap(fl.files[i]) : null;
		});
		flp.setOwn(Symbols.iterator, Builtins.native("values", 0, (t, _, _) -> {
			var fl = self(t, FileListData);
			var arr = array([for (f in fl.files) wrap(f)]);
			var iterFn = get(arr, Symbols.iterator);
			return call(iterFn, arr, []);
		}), Attr.HIDDEN);

		attachDomControls();
		Builtins.publish();
	}

	static var attachedDataTransfer = false;
	static var attachedInputElement = false;

	public static function attachDomControls():Void {
		Xhrs.inputFilesHook = el -> {
			var fs = getInputFiles(el);
			if (fs == null) return null;
			return [for (f in fs) {name: f.name, type: f.type, data: f.data}];
		};
		// Enhance DataTransfer with items (DataTransferItemList) and files (FileList) if installed.
		if (!attachedDataTransfer && protos.exists("DataTransfer")) {
			attachedDataTransfer = true;
			var dtp = proto("DataTransfer");
			attr(dtp, "files", t -> {
				if (!Std.isOfType(t, JsDom)) return error("TypeError", "Illegal invocation");
				var target = (t : JsDom).target;
				var fs = dataTransferFiles.get(target);
				return wrapFileList(new FileListData(fs != null ? fs.copy() : []));
			});
			attr(dtp, "items", t -> {
				if (!Std.isOfType(t, JsDom)) return error("TypeError", "Illegal invocation");
				var target = (t : JsDom).target;
				var listObj = new JsObject(Builtins.ObjectProto);
				Builtins.getter(listObj, "length", _ -> {
					var fs = dataTransferFiles.get(target);
					return int(fs != null ? fs.length : 0);
				});
				listObj.setOwn("add", Builtins.native("add", 1, (_, a, _) -> {
					if (a.length < 1) return error("TypeError", "Failed to execute 'add' on 'DataTransferItemList': 1 argument required");
					var b = extractBlob(a[0]);
					if (b != null && Std.isOfType(b, File)) {
						var fs = dataTransferFiles.get(target);
						if (fs == null) {
							fs = [];
							dataTransferFiles.set(target, fs);
						}
						fs.push(cast b);
					}
					return null;
				}), 0);
				listObj.setOwn("clear", Builtins.native("clear", 0, (_, _, _) -> {
					dataTransferFiles.remove(target);
					return undef();
				}), 0);
				listObj.setOwn("remove", Builtins.native("remove", 1, (_, a, _) -> {
					var fs = dataTransferFiles.get(target);
					var idx = a.length > 0 ? Std.int(num(a[0])) : -1;
					if (fs != null && idx >= 0 && idx < fs.length) fs.splice(idx, 1);
					return undef();
				}), 0);
				return listObj;
			});
		}

		// Enhance HTMLInputElement with live FileList (.files) and C:\fakepath\<name> (.value) for type="file".
		if (!attachedInputElement && protos.exists("HTMLInputElement")) {
			attachedInputElement = true;
			var inp = proto("HTMLInputElement");
			attr(inp, "files", t -> {
				if (!Std.isOfType(t, JsDom)) return error("TypeError", "Illegal invocation");
				if (str(getNamed(t, "type")) != "file") return null;
				var el = (t : JsDom).target;
				var fl = inputFiles.get(el);
				if (fl == null) {
					fl = new FileListData([]);
					inputFiles.set(el, fl);
				}
				return wrapFileList(fl);
			}, (t, v) -> {
				if (!Std.isOfType(t, JsDom)) return;
				if (str(getNamed(t, "type")) != "file") return;
				if (v == null || absent(v)) return;
				if (!Std.isOfType(v, JsDom) || !Std.isOfType((v : JsDom).target, FileListData))
					error("TypeError", "Failed to set the 'files' property on 'HTMLInputElement': Failed to convert value to 'FileList'.");
				inputFiles.set((t : JsDom).target, cast (v : JsDom).target);
			});
			var origVal = inp.getOwn("value");
			if (Std.isOfType(origVal, Accessor)) {
				var acc:Accessor = cast origVal;
				var origGet = acc.getter;
				var origSet = acc.setter;
				inp.setOwn("value", new Accessor(Builtins.native("get value", 0, (t, a, _) -> {
					if (Std.isOfType(t, JsDom) && str(getNamed(t, "type")) == "file") {
						var fl = inputFiles.get((t : JsDom).target);
						return (fl != null && fl.files.length > 0) ? "C:\\fakepath\\" + fl.files[0].name : "";
					}
					return origGet != null ? call(origGet, t, a) : "";
				}), origSet), 0);
			}
		}
	}

	public static function getInputFiles(el:Dynamic):Null<Array<File>> {
		var fl = inputFiles.get(el);
		return fl != null ? fl.files : null;
	}

	static function wrapFileList(fl:FileListData):JsDom {
		if (fl.script != null) return fl.script;
		var o = new JsDom(proto("FileList"), fl);
		for (i in 0...fl.files.length) {
			o.setOwn(Std.string(i), wrap(fl.files[i]), Attr.READONLY);
		}
		return fl.script = o;
	}

	public static function extractBlob(v:Dynamic):Null<Blob> {
		if (!Std.isOfType(v, JsDom)) return null;
		var target = (v : JsDom).target;
		if (Std.isOfType(target, Blob)) return cast target;
		return null;
	}

	static function extractBlobArg(v:Dynamic, method:String):Blob {
		var b = extractBlob(v);
		if (b == null) return error("TypeError", 'Failed to execute \'$method\': parameter 1 is not of type \'Blob\'.');
		return b;
	}

	static function isInstanceProto(v:Dynamic, expected:JsObject):Bool {
		if (!Std.isOfType(v, JsObject)) return false;
		var p = (v : JsObject).proto;
		while (p != null) {
			if (p == expected) return true;
			p = p.proto;
		}
		return false;
	}

	static function assembleParts(rawParts:Dynamic, endings:String):Bytes {
		if (absent(rawParts)) return Bytes.alloc(0);
		var items = if (!has(rawParts, Symbols.iterator) && Std.isOfType(rawParts, JsDom) && protos.exists("HTMLSelectElement")
			&& isInstanceProto(rawParts, proto("HTMLSelectElement"))) {
			var len = Std.int(num(getNamed(rawParts, "length")));
			var itemFn = getNamed(rawParts, "item");
			[for (i in 0...len) {
				var v = get(rawParts, Std.string(i));
				(absent(v) && isCallable(itemFn)) ? call(itemFn, rawParts, [int(i)]) : v;
			}];
		} else {
			sequence(rawParts);
		};
		var out = new BytesBuffer();
		for (item in items) {
			var b = extractBlob(item);
			if (b != null) {
				if (b.data.length > 0) out.add(b.data);
				continue;
			}
			if (Std.isOfType(item, Buffers.JsBuffer) || Std.isOfType(item, TypedArrays.JsTypedArray) || Std.isOfType(item, Buffers.JsDataView)) {
				var raw = TypedArrays.bytesOf(item);
				if (raw != null && raw.length > 0) out.add(raw);
				continue;
			}
			var s = usv(item);
			if (endings == "native") s = Blob.convertLineEndingsToNative(s);
			var encoded = Bytes.ofString(s);
			if (encoded.length > 0) out.add(encoded);
		}
		return out.getBytes();
	}

	static function clampLongLong(v:Dynamic, len:Int):Int {
		var n = num(v);
		if (Math.isNaN(n)) return 0;
		var lo:Float = -len - 1;
		var hi:Float = len + 1;
		if (n <= lo) return -len - 1;
		if (n >= hi) return len + 1;
		// WebIDL [Clamp] round half to even.
		var f = Math.ffloor(n);
		var diff = n - f;
		var r = if (diff < 0.5) f else if (diff > 0.5) f + 1 else (f % 2 == 0 ? f : f + 1);
		if (r <= lo) return -len - 1;
		if (r >= hi) return len + 1;
		return Std.int(r);
	}

	static function runBlobBody(t:Dynamic, f:Blob->Dynamic):Dynamic {
		var b = extractBlob(t);
		if (b == null) {
			var p = new Promises.JsPromise(Promises.PromiseProto);
			Promises.reject(p, Builtins.makeError("TypeError", "Illegal invocation"));
			return p;
		}
		try {
			return Promises.resolved(f(b));
		} catch (e:Dynamic) {
			var p = new Promises.JsPromise(Promises.PromiseProto);
			Promises.reject(p, Bind.toError(e));
			return p;
		}
	}

	static function toArrayBuffer(bytes:Bytes):Dynamic {
		if (Buffers.BufferProto == null) Builtins.installBuffers();
		return new Buffers.JsBuffer(Buffers.BufferProto, bytes, bytes.length, false);
	}

	static function usv(v:Dynamic):String
		return (Strings.wellFormed(str(v), false) : String);

	static function currentBaseUrl():Null<String> {
		var docUrl = Dom.document != null ? Dom.document.url : null;
		if (docUrl != null && docUrl != "" && docUrl != "about:blank") return docUrl;
		var g = Builtins.globals.get("globalThis");
		if (g != null) {
			var overrideBase = getNamed(g, "__baseURI");
			if (Std.isOfType(overrideBase, String) && (overrideBase : String) != "") return cast overrideBase;
			var loc = getNamed(g, "location");
			if (isObject(loc)) {
				var href = getNamed(loc, "href");
				if (Std.isOfType(href, String) && (href : String) != "" && (href : String) != "about:blank") return cast href;
			}
		}
		return docUrl;
	}
}
