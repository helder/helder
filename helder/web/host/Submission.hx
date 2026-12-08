package helder.web.host;

import haxe.io.Bytes;
import helder.core.url.Encode;
import helder.engine.css.CssUrl;
import helder.engine.dom.Element;
import helder.js.dom.Xhrs;
import helder.web.xhr.FormData;

using StringTools;

// What a form's submission asks for (HTML 4.10.22): a GET's fields in its URL, a POST's in its body
@:structInit
class Submission {
	public final url:String;
	public final target:String;
	// (null: a GET)
	public final body:Null<Bytes>;
	public final contentType:String;

	// null: it goes nowhere on the web
	public static function of(form:Element, submitter:Null<Element>, fallback:String):Null<Submission> {
		function attr(name:String):String
			return (submitter?.getAttribute("form" + name) ?? form.getAttribute(name) ?? "").trim();
		var doc = form.ownerDocument, action = attr("action"), base = action == "" ? doc.url : doc.baseUrl();
		if (base == "" || base.startsWith("about:")) base = fallback;
		var url = action == "" ? base : CssUrl.resolve(base, action);
		if (!url.startsWith("http://") && !url.startsWith("https://")) return null;
		var target = attr("target").toLowerCase(), data = new FormData();
		Xhrs.populateFormData(data, form, submitter);
		if (attr("method").toLowerCase() == "post") {
			if (attr("enctype").toLowerCase() == "multipart/form-data") {
				var parts = data.encodeMultipart();
				return {url: url, target: target, body: parts.bytes, contentType: parts.contentType};
			}
			return {url: url, target: target, body: Bytes.ofString(encode(data)), contentType: "application/x-www-form-urlencoded"};
		}
		var hash = url.indexOf("#"), fragment = hash < 0 ? "" : url.substr(hash), query = encode(data);
		var page = (hash < 0 ? url : url.substr(0, hash)).split("?")[0];
		return {url: (query == "" ? page : page + "?" + query) + fragment, target: target, body: null, contentType: ""};
	}

	static function encode(data:FormData):String
		return [for (e in data.rawEntries()) field(e.name) + "=" + field(e.isFile ? e.filename ?? "" : e.value ?? "")].join("&");

	static function field(s:String):String
		return Encode.utf8(~/\r\n|\r|\n/g.replace(s, "\r\n"), Encode.FORM);
}
