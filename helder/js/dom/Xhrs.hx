package helder.js.dom;

import haxe.ds.ObjectMap;
import haxe.io.Bytes;
import helder.engine.dom.DOMException;
import helder.engine.dom.Document;
import helder.engine.dom.Dom as DomParser;
import helder.engine.dom.Element;
import helder.engine.dom.Forms as DomForms;
import helder.engine.dom.HTMLInputElement;
import helder.engine.dom.HTMLOptionElement;
import helder.engine.dom.HTMLSelectElement;
import helder.engine.dom.HTMLTextAreaElement;
import helder.js.Buffers;
import helder.js.Builtins;
import helder.js.Json;
import helder.js.Lib.*;
import helder.js.Promises;
import helder.js.Strings;
import helder.js.TypedArrays;
import helder.js.Values;
import helder.js.dom.Bind.*;
import helder.js.dom.Bind.JsDom;
import helder.web.fetch.Request;
import helder.web.file.MimeType;
import helder.web.xhr.FormData;
import helder.web.xhr.ProgressEvent;
import helder.web.xhr.XMLHttpRequest;
import helder.web.xhr.XMLHttpRequestEventTarget;
import helder.web.xhr.XMLHttpRequestUpload;
import helder.web.xhr.XhrError;

private typedef ResponseCache = {
	var version:Int;
	var type:String;
	var value:Dynamic;
}

// Lightweight binary blob wrapper for XHR responseType="blob" and FormData binary entries.
private class XhrBlob {
	public final bytes:Bytes;
	public final type:String;

	public function new(bytes:Bytes, type:String) {
		this.bytes = bytes;
		this.type = type;
	}
}

// XMLHttpRequest, XMLHttpRequestEventTarget, XMLHttpRequestUpload,
// ProgressEvent, and FormData as a script sees them (xhr.spec.whatwg.org),
// bound from helder.web.xhr and installed lazily by the "xhr" group.
@:access(helder.js.Builtins)
@:access(helder.js.Json)
@:access(helder.js.Promises)
@:access(helder.js.Strings)
@:access(helder.engine.dom.Event)
@:access(helder.engine.dom.Document)
@:access(helder.engine.dom.Element)
class Xhrs {
	static final responseCaches = new ObjectMap<XMLHttpRequest, ResponseCache>();

	@:world.links("xhr")
	public static function setup() {
		Bind.errorMappers.push(e -> {
			if (!Std.isOfType(e, XhrError)) return null;
			var xe:XhrError = cast e;
			if (xe.name == "TypeError") return Builtins.makeError("TypeError", xe.message);
			if (protos.exists("DOMException")) {
				var de = new DOMException(xe.message, xe.name);
				var o = new JsDom(proto("DOMException"), de);
				if (de.code == 0 && xe.code != 0) o.setOwn("code", (xe.code : Float), Attr.HIDDEN | Attr.READONLY);
				return o;
			}
			var err = Builtins.makeError("Error", xe.message);
			put(err, "name", xe.name);
			put(err, "code", (xe.code : Float));
			return err;
		});

		XMLHttpRequest.resolveBaseUrl = () -> {
			var docUrl = Dom.document != null ? Dom.here().baseUrl() : null;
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
		};

		XMLHttpRequest.prepareEvent = e -> {
			if (Std.isOfType(e, ProgressEvent) && e.script == null)
				e.script = Events.object(e, proto("ProgressEvent"));
		};

		// ProgressEvent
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

		// XMLHttpRequestEventTarget
		var xet = iface("XMLHttpRequestEventTarget", "EventTarget");
		Events.handler(xet, "onloadstart", "loadstart");
		Events.handler(xet, "onprogress", "progress");
		Events.handler(xet, "onabort", "abort");
		Events.handler(xet, "onerror", "error");
		Events.handler(xet, "onload", "load");
		Events.handler(xet, "ontimeout", "timeout");
		Events.handler(xet, "onloadend", "loadend");

		// XMLHttpRequestUpload
		var xu = iface("XMLHttpRequestUpload", "XMLHttpRequestEventTarget");
		Bind.register(x -> if (Std.isOfType(x, XMLHttpRequestUpload)) {
			var u:XMLHttpRequestUpload = cast x;
			u.script ?? (u.script = new JsDom(xu, u));
		} else null);

		// XMLHttpRequest
		var xp = iface("XMLHttpRequest", "XMLHttpRequestEventTarget", 0, (_, nt) -> {
			var x = new XMLHttpRequest();
			x.windowContext = true;
			return x.script = new JsDom(protoFor(nt, "XMLHttpRequest"), x);
		});
		Bind.register(x -> if (Std.isOfType(x, XMLHttpRequest)) {
			var r:XMLHttpRequest = cast x;
			r.script ?? (r.script = new JsDom(xp, r));
		} else null);

		constant(xp, "UNSENT", XMLHttpRequest.UNSENT);
		constant(xp, "OPENED", XMLHttpRequest.OPENED);
		constant(xp, "HEADERS_RECEIVED", XMLHttpRequest.HEADERS_RECEIVED);
		constant(xp, "LOADING", XMLHttpRequest.LOADING);
		constant(xp, "DONE", XMLHttpRequest.DONE);

		Events.handler(xp, "onreadystatechange", "readystatechange");

		attr(xp, "readyState", t -> int(self(t, XMLHttpRequest).readyState));
		attr(xp, "status", t -> int(self(t, XMLHttpRequest).status));
		attr(xp, "statusText", t -> self(t, XMLHttpRequest).statusText);
		attr(xp, "responseURL", t -> self(t, XMLHttpRequest).responseURL);
		attr(xp, "responseType", t -> self(t, XMLHttpRequest).responseType, (t, v) -> self(t, XMLHttpRequest).responseType = str(v));
		attr(xp, "timeout", t -> int(self(t, XMLHttpRequest).timeout), (t, v) -> self(t, XMLHttpRequest).timeout = ulong(v));
		attr(xp, "withCredentials", t -> self(t, XMLHttpRequest).withCredentials, (t, v) -> self(t, XMLHttpRequest).withCredentials = bool(v));
		attr(xp, "upload", t -> wrap(self(t, XMLHttpRequest).upload));
		attr(xp, "responseText", t -> self(t, XMLHttpRequest).responseText);
		attr(xp, "responseXML", t -> {
			var doc = self(t, XMLHttpRequest).responseXML;
			return doc == null ? null : wrap(doc);
		});
		attr(xp, "response", t -> readResponse(self(t, XMLHttpRequest)));

		op(xp, "open", 2, (t, a) -> {
			var x = self(t, XMLHttpRequest);
			var method = str(a[0]);
			var url = str(a[1]);
			var async = a.length <= 2 ? true : bool(a[2]);
			var user = a.length <= 3 ? null : strOrNull(a[3]);
			var pass = a.length <= 4 ? null : strOrNull(a[4]);
			x.open(method, url, async, user, pass);
			return undef();
		});
		op(xp, "setRequestHeader", 2, (t, a) -> {
			var name = str(a[0]);
			var value = normalizeHeaderValue(str(a[1]));
			self(t, XMLHttpRequest).setRequestHeader(name, value);
			return undef();
		});
		op(xp, "overrideMimeType", 1, (t, a) -> {
			self(t, XMLHttpRequest).overrideMimeType(str(a[0]));
			return undef();
		});
		op(xp, "getResponseHeader", 1, (t, a) -> self(t, XMLHttpRequest).getResponseHeader(str(a[0])));
		op(xp, "getAllResponseHeaders", 0, (t, _) -> self(t, XMLHttpRequest).getAllResponseHeaders());
		op(xp, "send", 0, (t, a) -> {
			var x = self(t, XMLHttpRequest);
			var raw = arg(a, 0);
			if (absent(raw) || raw == null) {
				x.send(null, null, false);
			} else {
				var ext = extractBody(raw);
				x.send(ext.bytes, ext.contentType, ext.isString);
			}
			return undef();
		});
		op(xp, "abort", 0, (t, _) -> {
			self(t, XMLHttpRequest).abort();
			return undef();
		});

		// FormData & FormDataEvent
		var fp = iface("FormData", null, 0, (a, nt) -> {
			var fd = new FormData();
			var jsObj = fd.script = new JsDom(protoFor(nt, "FormData"), fd);
			var formArg:Dynamic = arg(a, 0);
			if (!absent(formArg)) {
				var formEl = extractFormElement(formArg);
				if (formEl == null)
					return error("TypeError", "Failed to construct 'FormData': parameter 1 is not of type 'HTMLFormElement'.");
				var submitterArg:Dynamic = arg(a, 1);
				var submitterEl:Null<Element> = null;
				if (!absent(submitterArg) && submitterArg != null) {
					if (!Std.isOfType(submitterArg, JsDom) || !Std.isOfType((submitterArg : JsDom).target, Element))
						return error("TypeError", "Failed to construct 'FormData': parameter 2 is not of type 'HTMLElement'.");
					var el:Element = cast (submitterArg : JsDom).target;
					if (!DomForms.isSubmitButton(el))
						return error("TypeError", "Failed to construct 'FormData': The specified element is not a submit button.");
					if (DomForms.owner(el) != formEl)
						throw new DOMException("Failed to construct 'FormData': The specified element is not owned by this form element.", "NotFoundError");
					submitterEl = el;
				}
				populateFormData(fd, formEl, submitterEl);
			}
			return jsObj;
		});
		Bind.register(x -> if (Std.isOfType(x, FormData)) {
			var fd:FormData = cast x;
			fd.script ?? (fd.script = new JsDom(fp, fd));
		} else null);

		var fde = iface("FormDataEvent", "Event", 2, (a, nt) -> {
			if (a.length < 2) return error("TypeError", "Failed to construct 'FormDataEvent': 2 arguments required.");
			var type = str(a[0]);
			var init:Dynamic = a[1];
			if (!isObject(init)) return error("TypeError", "Failed to construct 'FormDataEvent': parameter 2 is not of type 'FormDataEventInit'.");
			var fdVal:Dynamic = getNamed(init, "formData");
			of(fdVal, FormData, "FormData");
			var ev = new helder.engine.dom.Event(type, {
				bubbles: bool(getNamed(init, "bubbles")),
				cancelable: bool(getNamed(init, "cancelable")),
				composed: bool(getNamed(init, "composed"))
			});
			var obj = new JsDom(protoFor(nt, "FormDataEvent"), ev);
			ev.script = obj;
			obj.setOwn("\x00formData", fdVal, Attr.HIDDEN);
			return obj;
		});
		attr(fde, "formData", t -> {
			self(t, helder.engine.dom.Event);
			var v:Dynamic = (cast t : JsObject).getOwn("\x00formData");
			return v != null ? v : null;
		});

		op(fp, "append", 2, (t, a) -> {
			var fd = self(t, FormData);
			var name = str(a[0]);
			var blob = extractBlob(a[1]);
			if (blob != null) {
				var hasFilename = !absent(arg(a, 2));
				var fn = hasFilename ? str(a[2]) : (blob.filename ?? "blob");
				var jsFile:Dynamic = if (!hasFilename && blob.isFile) a[1] else if (hasFilename && blob.isFile && protos.exists("File")) {
					var f = helder.web.file.File.fromFileBytes(blob.bytes, fn, blob.type, blob.lastModified, false);
					f.script = new JsDom(proto("File"), f);
				} else null;
				fd.appendBytes(name, blob.bytes, fn, blob.type, jsFile);
			} else {
				if (!absent(arg(a, 2)))
					return error("TypeError", "Failed to execute 'append' on 'FormData': parameter 2 is not of type 'Blob'.");
				fd.append(name, str(a[1]));
			}
			return undef();
		});
		op(fp, "set", 2, (t, a) -> {
			var fd = self(t, FormData);
			var name = str(a[0]);
			var blob = extractBlob(a[1]);
			if (blob != null) {
				var hasFilename = !absent(arg(a, 2));
				var fn = hasFilename ? str(a[2]) : (blob.filename ?? "blob");
				var jsFile:Dynamic = if (!hasFilename && blob.isFile) a[1] else if (hasFilename && blob.isFile && protos.exists("File")) {
					var f = helder.web.file.File.fromFileBytes(blob.bytes, fn, blob.type, blob.lastModified, false);
					f.script = new JsDom(proto("File"), f);
				} else null;
				fd.setBytes(name, blob.bytes, fn, blob.type, jsFile);
			} else {
				if (!absent(arg(a, 2)))
					return error("TypeError", "Failed to execute 'set' on 'FormData': parameter 2 is not of type 'Blob'.");
				fd.set(name, str(a[1]));
			}
			return undef();
		});
		op(fp, "delete", 1, (t, a) -> {
			self(t, FormData).delete(str(a[0]));
			return undef();
		});
		op(fp, "get", 1, (t, a) -> {
			var e = self(t, FormData).getEntry(str(a[0]));
			return e == null ? null : formEntryValue(e);
		});
		op(fp, "getAll", 1, (t, a) -> array([for (e in self(t, FormData).getAllEntries(str(a[0]))) formEntryValue(e)]));
		op(fp, "has", 1, (t, a) -> self(t, FormData).has(str(a[0])));

		op(fp, "entries", 0, (t, _) -> makeFormIterator(self(t, FormData), 0));
		op(fp, "keys", 0, (t, _) -> makeFormIterator(self(t, FormData), 1));
		op(fp, "values", 0, (t, _) -> makeFormIterator(self(t, FormData), 2));
		fp.setOwn(Symbols.iterator, fp.getOwn("entries"), Attr.HIDDEN);
		op(fp, "forEach", 1, (t, a) -> {
			var fd = self(t, FormData), fn = a[0];
			if (!isCallable(fn)) return error("TypeError", "Failed to execute 'forEach' on 'FormData': parameter 1 is not of type 'Function'.");
			var thisArg = arg(a, 1);
			var i = 0;
			var list = fd.liveEntries();
			while (i < list.length) {
				var e = list[i];
				i++;
				call(fn, thisArg, [formEntryValue(e), e.name, t]);
			}
			return undef();
		});

		Builtins.publish();
	}

	static function makeFormIterator(fd:FormData, kind:Int):JsObject {
		var index = 0;
		var it = new JsObject(Builtins.IteratorProto ?? Builtins.ObjectProto);
		it.setOwn("next", Builtins.native("next", 0, (_, _, _) -> {
			var list = fd.liveEntries();
			var res = new JsObject(Builtins.ObjectProto);
			if (index >= list.length) {
				res.setOwn("value", undef(), 0);
				res.setOwn("done", true, 0);
				return res;
			}
			var e = list[index++];
			var val:Dynamic = switch kind {
				case 1: (e.name : Dynamic);
				case 2: formEntryValue(e);
				case _: array([(e.name : Dynamic), formEntryValue(e)]);
			};
			res.setOwn("value", val, 0);
			res.setOwn("done", false, 0);
			return res;
		}), Attr.HIDDEN);
		return it;
	}

	static function extractFormElement(v:Dynamic):Null<Element> {
		if (!Std.isOfType(v, JsDom)) return null;
		var target = (v : JsDom).target;
		if (!Std.isOfType(target, Element)) return null;
		var el:Element = cast target;
		return (el.ns == Element.HTML && el.localName == "form") ? el : null;
	}

	public static var inputFilesHook:Null<Element->Null<Array<{name:String, type:String, data:Bytes}>>> = null;
	static final constructingEntryList:Array<Element> = [];

	@:access(helder.engine.dom.Event)
	@:access(helder.engine.dom.EventTarget)
	public static function populateFormData(fd:FormData, form:Element, submitter:Null<Element>):Void {
		if (constructingEntryList.indexOf(form) >= 0) return;
		constructingEntryList.push(form);
		try {
			populateFormDataBody(fd, form, submitter);
			if (protos.exists("FormDataEvent")) {
				var ev = new helder.engine.dom.Event("formdata", {bubbles: true, cancelable: false});
				ev.isTrusted = true;
				var obj = new JsDom(proto("FormDataEvent"), ev);
				ev.script = obj;
				obj.setOwn("\x00formData", wrap(fd), Attr.HIDDEN);
				form.dispatch(ev);
			}
		} catch (e:Dynamic) {
			constructingEntryList.remove(form);
			throw e;
		}
		constructingEntryList.remove(form);
	}

	static function populateFormDataBody(fd:FormData, form:Element, submitter:Null<Element>):Void {
		// Walk listed elements owned by the form in tree order (plus image submitter if any).
		var root = form.getRootNode();
		var stack:Array<helder.engine.dom.Node> = [root];
		var controls:Array<Element> = [];
		while (stack.length > 0) {
			var n = stack.pop();
			if (n == null) continue;
			if (Std.isOfType(n, Element)) {
				var el:Element = cast n;
				if (DomForms.listed(el) && DomForms.owner(el) == form) controls.push(el);
			}
			var child = n.lastChild;
			while (child != null) {
				stack.push(child);
				child = child.previousSibling;
			}
		}
		for (el in controls) {
			if (isFormControlDisabled(el)) continue;
			var tag = el.localName;
			if (tag == "fieldset" || tag == "output" || tag == "object") continue;
			if (tag == "button") {
				if (el != submitter) continue;
				var name = el.getAttribute("name");
				if (name != null && name != "") fd.append(usv(name), usv(el.getAttribute("value") ?? ""));
				continue;
			}
			if (Std.isOfType(el, HTMLInputElement)) {
				var inp:HTMLInputElement = cast el;
				var t = inp.type;
				if (t == "image") {
					if (el != submitter) continue;
					var name = usv(el.getAttribute("name") ?? "");
					var xName = name == "" ? "x" : name + ".x";
					var yName = name == "" ? "y" : name + ".y";
					fd.append(xName, "0");
					fd.append(yName, "0");
					continue;
				}
				if (t == "submit" || t == "reset" || t == "button") {
					if (el != submitter) continue;
				}
				if ((t == "checkbox" || t == "radio") && !inp.checked) continue;
				var name = el.getAttribute("name");
				if (name == null || name == "") continue;
				var uName = usv(name);
				if (t == "checkbox" || t == "radio") {
					var val = el.getAttribute("value");
					fd.append(uName, usv(val != null ? val : "on"));
				} else if (t == "file") {
					var files = inputFilesHook != null ? inputFilesHook(el) : null;
					if (files != null && files.length > 0) {
						for (f in files) {
							var ft = (f.type != null && f.type != "") ? f.type : "application/octet-stream";
							fd.appendBytes(uName, f.data, f.name, ft);
						}
					} else {
						fd.appendBytes(uName, Bytes.alloc(0), "", "application/octet-stream");
					}
				} else {
					fd.append(uName, usv(inp.value));
				}
				var dirname = el.getAttribute("dirname");
				if (dirname != null && dirname != "") fd.append(usv(dirname), elementDirectionality(el));
				continue;
			}
			if (Std.isOfType(el, HTMLTextAreaElement)) {
				var ta:HTMLTextAreaElement = cast el;
				var name = el.getAttribute("name");
				if (name == null || name == "") continue;
				fd.append(usv(name), usv(ta.value));
				var dirname = el.getAttribute("dirname");
				if (dirname != null && dirname != "") fd.append(usv(dirname), elementDirectionality(el));
				continue;
			}
			if (Std.isOfType(el, HTMLSelectElement)) {
				var sel:HTMLSelectElement = cast el;
				var name = el.getAttribute("name");
				if (name == null || name == "") continue;
				var uName = usv(name);
				for (opt in sel.options) {
					if (opt.selected && !isOptionDisabled(opt))
						fd.append(uName, usv(opt.value));
				}
			}
		}
	}

	static function isFormControlDisabled(el:Element):Bool {
		if (el.hasAttribute("disabled")) return true;
		var p = el.parentElement;
		while (p != null) {
			if (p.ns == Element.HTML && p.localName == "fieldset" && p.hasAttribute("disabled")) {
				// First child <legend> is exempt from disabled fieldset.
				var firstLegend:Null<Element> = null;
				var c = p.firstChild;
				while (c != null) {
					if (Std.isOfType(c, Element)) {
						var ce:Element = cast c;
						if (ce.ns == Element.HTML && ce.localName == "legend") {
							firstLegend = ce;
							break;
						}
					}
					c = c.nextSibling;
				}
				var inLegend = false;
				if (firstLegend != null) {
					var q:Null<Element> = el;
					while (q != null && q != p) {
						if (q == firstLegend) { inLegend = true; break; }
						q = q.parentElement;
					}
				}
				if (!inLegend) return true;
			}
			if (p.ns == Element.HTML && p.localName == "datalist") return true;
			p = p.parentElement;
		}
		return false;
	}

	static function isOptionDisabled(opt:HTMLOptionElement):Bool {
		if (opt.hasAttribute("disabled")) return true;
		var p = opt.parentElement;
		return p != null && p.ns == Element.HTML && p.localName == "optgroup" && p.hasAttribute("disabled");
	}

	static function elementDirectionality(el:Element):String {
		var cur:Null<Element> = el;
		while (cur != null) {
			var dir = cur.getAttribute("dir");
			if (dir != null) {
				var lower = MimeType.asciiLower(dir);
				if (lower == "rtl") return "rtl";
				if (lower == "ltr") return "ltr";
			}
			cur = cur.parentElement;
		}
		return "ltr";
	}

	static function normalizeHeaderValue(value:String):String {
		var len = value.length;
		for (i in 0...len) {
			if (StringTools.fastCodeAt(value, i) > 0xFF) return value;
		}
		var start = 0;
		var end = len;
		while (start < end && isHttpWhitespace(StringTools.fastCodeAt(value, start)))
			start++;
		while (end > start && isHttpWhitespace(StringTools.fastCodeAt(value, end - 1)))
			end--;
		return start == 0 && end == len ? value : value.substr(start, end - start);
	}

	static inline function isHttpWhitespace(c:Int):Bool
		return c == 0x09 || c == 0x0A || c == 0x0D || c == 0x20;

	static function readResponse(x:XMLHttpRequest):Dynamic {
		var rt = x.responseType;
		if (rt == "" || rt == "text") return x.responseText;
		if (x.readyState != XMLHttpRequest.DONE) return null;
		var bytes = x.responseBytes;
		if (bytes == null) return null;

		if (rt == "document") {
			var doc = x.responseXML;
			return doc == null ? null : wrap(doc);
		}

		var cached = responseCaches.get(x);
		if (cached != null && cached.version == x.responseVersion && cached.type == rt)
			return cached.value;

		var value:Dynamic = switch rt {
			case "arraybuffer":
				toArrayBuffer(Request.copyBytes(bytes));
			case "json":
				try {
					new Json(XMLHttpRequest.decodeUtf8ForJson(bytes)).document();
				} catch (_:Dynamic) {
					null;
				}
			case "blob":
				makeBlobObject(Request.copyBytes(bytes), x.finalMimeType(), null, false);
			case _:
				null;
		}
		responseCaches.set(x, {version: x.responseVersion, type: rt, value: value});
		return value;
	}

	static function formEntryValue(e:FormDataEntry):Dynamic {
		if (!e.isFile) return e.value ?? "";
		if (e.jsFile != null) return e.jsFile;
		return e.jsFile = makeBlobObject(e.bytes ?? Bytes.alloc(0), e.contentType ?? "", e.filename ?? "blob");
	}

	static function makeBlobObject(bytes:Bytes, type:String, ?filename:String, normalizeType:Bool = true):JsObject {
		if (protos.exists("Blob")) {
			if (filename != null && protos.exists("File")) {
				var f = helder.web.file.File.fromFileBytes(bytes, filename, type, null, false);
				return f.script = new JsDom(proto("File"), f);
			}
			var b = helder.web.file.Blob.fromBytes(bytes, type, false, normalizeType);
			return b.script = new JsDom(proto("Blob"), b);
		}
		var blob = new XhrBlob(bytes, type);
		var o = new JsDom(Builtins.ObjectProto, blob);
		o.setOwn(Symbols.toStringTag, filename != null ? "File" : "Blob", Attr.HIDDEN | Attr.READONLY);
		o.setOwn("size", (bytes.length : Float), Attr.READONLY);
		o.setOwn("type", type, Attr.READONLY);
		if (filename != null) o.setOwn("name", filename, Attr.READONLY);
		o.setOwn("text", Builtins.native("text", 0, (_, _, _) -> Promises.resolved(Request.decodeUtf8(bytes))), 0);
		o.setOwn("arrayBuffer", Builtins.native("arrayBuffer", 0, (_, _, _) -> Promises.resolved(toArrayBuffer(Request.copyBytes(bytes)))), 0);
		o.setOwn("bytes", Builtins.native("bytes", 0, (_, _, _) -> Promises.resolved(TypedArrays.ofBytes(Request.copyBytes(bytes)))), 0);
		o.setOwn("slice", Builtins.native("slice", 0, (_, a, _) -> {
			var len = bytes.length;
			var s = absent(arg(a, 0)) ? 0 : long(a[0]);
			var e = absent(arg(a, 1)) ? len : long(a[1]);
			if (s < 0) s = len + s;
			if (e < 0) e = len + e;
			if (s < 0) s = 0 else if (s > len) s = len;
			if (e < 0) e = 0 else if (e > len) e = len;
			var span = e > s ? e - s : 0;
			var sliced = Bytes.alloc(span);
			if (span > 0) sliced.blit(0, bytes, s, span);
			var newType = absent(arg(a, 2)) ? "" : str(a[2]).toLowerCase();
			return makeBlobObject(sliced, newType);
		}), 0);
		return o;
	}

	static function extractBlob(v:Dynamic):Null<BlobEntry> {
		if (!isObject(v)) return null;
		if (Std.isOfType(v, JsDom)) {
			var target = (v : JsDom).target;
			if (Std.isOfType(target, helder.web.file.File)) {
				var f:helder.web.file.File = cast target;
				return {bytes: f.data, type: f.type, filename: f.name, isFile: true, lastModified: f.lastModified};
			}
			if (Std.isOfType(target, helder.web.file.Blob)) {
				var b:helder.web.file.Blob = cast target;
				return {bytes: b.data, type: b.type, filename: null, isFile: false, lastModified: null};
			}
			if (Std.isOfType(target, XhrBlob)) {
				var xb:XhrBlob = cast target;
				var n = getNamed(v, "name");
				var isF = Std.isOfType(n, String);
				return {bytes: xb.bytes, type: xb.type, filename: isF ? (n : String) : null, isFile: isF, lastModified: null};
			}
		}
		return null;
	}

	static inline function usv(s:String):String
		return (Strings.wellFormed(s, false) : String);

	static function encodeUsvBytes(s:String):Bytes
		return Bytes.ofString((Strings.wellFormed(s, false) : String));

	static function extractBody(v:Dynamic):{bytes:Bytes, contentType:Null<String>, isString:Bool} {
		if (Std.isOfType(v, JsDom)) {
			var target = (v : JsDom).target;
			if (Std.isOfType(target, FormData)) {
				var encoded = (cast target : FormData).encodeMultipart();
				return {bytes: encoded.bytes, contentType: encoded.contentType, isString: false};
			}
			if (Std.isOfType(target, Document)) {
				var doc:Document = cast target;
				var serialized = DomParser.serialize(doc);
				var ct = doc.isHTML ? "text/html;charset=UTF-8" : "application/xml;charset=UTF-8";
				return {bytes: encodeUsvBytes(serialized), contentType: ct, isString: true};
			}
		}
		var blob = extractBlob(v);
		if (blob != null)
			return {bytes: blob.bytes, contentType: blob.type != "" ? MimeType.asciiLower(blob.type) : null, isString: false};
		var b = TypedArrays.bytesOf(v);
		if (b != null) return {bytes: b, contentType: null, isString: false};
		if (isObject(v) && getNamed(v, Symbols.toStringTag) == "URLSearchParams")
			return {bytes: encodeUsvBytes(str(v)), contentType: "application/x-www-form-urlencoded;charset=UTF-8", isString: true};
		return {bytes: encodeUsvBytes(str(v)), contentType: "text/plain;charset=UTF-8", isString: true};
	}

	static function toArrayBuffer(bytes:Bytes):Dynamic {
		if (Buffers.BufferProto == null) Builtins.installBuffers();
		return new Buffers.JsBuffer(Buffers.BufferProto, bytes, bytes.length, false);
	}
}

@:structInit
private class BlobEntry {
	public var bytes:Bytes;
	public var type:String;
	public var filename:Null<String>;
	public var isFile:Bool;
	public var lastModified:Null<Float>;
}
