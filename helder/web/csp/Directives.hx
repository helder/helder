package helder.web.csp;

import helder.core.url.Url;
import helder.web.csp.Policy.Directive;
import helder.web.csp.Sources.Inline;
import helder.web.csp.Sources.Origin;

// A request as CSP sees it (Fetch's request: destination, initiator, its
// URLs and redirect count, cryptographic nonce, integrity and parser metadata).
typedef CspRequest = {
	destination:String,
	url:Url,
	current:Url,
	redirects:Int,
	?initiator:String,
	?nonce:String,
	?integrity:String,
	?parserInserted:Bool
}

// Each directive's checks (CSP 3 §6): pre-request, post-request, inline and
// pre-navigation, by name, and the effective directive and fallbacks (§6.8).
class Directives {
	// (§6.8.1 get the effective directive for request)
	public static function forRequest(r:CspRequest):Null<String> {
		if (r.initiator == "prefetch" || r.initiator == "prerender") return "default-src";
		return switch r.destination {
			case "": "connect-src";
			case "manifest": "manifest-src";
			case "object" | "embed": "object-src";
			case "frame" | "iframe": "frame-src";
			case "audio" | "track" | "video": "media-src";
			case "font": "font-src";
			case "image": "img-src";
			case "style": "style-src-elem";
			case "script" | "xslt" | "audioworklet" | "paintworklet": "script-src-elem";
			case "serviceworker" | "sharedworker" | "worker": "worker-src";
			case "json" | "text" | "webidentity": "connect-src";
			case "report": null;
			case _: "connect-src";
		}
	}

	// (§6.8.2 get the effective directive for inline checks)
	public static function forInline(type:String):Null<String>
		return switch type {
			case "script" | "navigation": "script-src-elem";
			case "script attribute": "script-src-attr";
			case "style": "style-src-elem";
			case "style attribute": "style-src-attr";
			case _: null;
		}

	// (§6.8.3 get fetch directive fallback list)
	public static function fallbacks(name:Null<String>):Array<String>
		return switch name {
			case "script-src-elem": ["script-src-elem", "script-src", "default-src"];
			case "script-src-attr": ["script-src-attr", "script-src", "default-src"];
			case "style-src-elem": ["style-src-elem", "style-src", "default-src"];
			case "style-src-attr": ["style-src-attr", "style-src", "default-src"];
			case "worker-src": ["worker-src", "child-src", "script-src", "default-src"];
			case "connect-src": ["connect-src", "default-src"];
			case "manifest-src": ["manifest-src", "default-src"];
			case "object-src": ["object-src", "default-src"];
			case "frame-src": ["frame-src", "child-src", "default-src"];
			case "media-src": ["media-src", "default-src"];
			case "font-src": ["font-src", "default-src"];
			case "img-src": ["img-src", "default-src"];
			case _: [];
		}

	// (§6.8.4 should fetch directive execute)
	public static function executes(effective:Null<String>, name:String, policy:Policy):Bool {
		for (fallback in fallbacks(effective)) {
			if (name == fallback) return true;
			if (policy.has(fallback)) return false;
		}
		return false;
	}

	static final GENERIC = ["connect-src", "font-src", "frame-src", "img-src", "manifest-src", "media-src", "object-src", "worker-src"];

	// (a directive's pre-request check; value: the list compared, another directive's where one delegates)
	public static function preRequest(name:String, value:Array<String>, r:CspRequest, policy:Policy, self:Origin):Bool {
		var effective = forRequest(r);
		if (name == "child-src" || name == "default-src") {
			if (!executes(effective, name, policy) || effective == null) return true;
			return preRequest(effective, value, r, policy, self);
		}
		if (!executes(effective, name, policy)) return true;
		if (GENERIC.contains(name)) return Sources.matches(r.current, value, self, r.redirects);
		if (name == "script-src" || name == "script-src-elem") return script(value, r, r.current, self);
		if (name == "style-src" || name == "style-src-elem")
			return Sources.nonceMatches(r.nonce ?? "", value) || Sources.matches(r.current, value, self, r.redirects);
		return true;
	}

	// (a directive's post-request check, given the response's URL)
	public static function postRequest(name:String, value:Array<String>, r:CspRequest, response:Url, policy:Policy, self:Origin):Bool {
		var effective = forRequest(r);
		if (name == "child-src" || name == "default-src") {
			if (!executes(effective, name, policy) || effective == null) return true;
			return postRequest(effective, value, r, response, policy, self);
		}
		if (!executes(effective, name, policy)) return true;
		if (GENERIC.contains(name)) return Sources.matches(response, value, self, r.redirects);
		if (name == "script-src" || name == "script-src-elem") return script(value, r, response, self);
		if (name == "style-src" || name == "style-src-elem")
			return Sources.nonceMatches(r.nonce ?? "", value) || Sources.matches(response, value, self, r.redirects);
		return true;
	}

	// (§6.7.1.1 and §6.7.1.2, script directives' checks: url the current URL or the response's)
	static function script(value:Array<String>, r:CspRequest, url:Url, self:Origin):Bool {
		if (scriptLike(r.destination)) {
			if (Sources.nonceMatches(r.nonce ?? "", value)) return true;
			if (Sources.integrityMatches(r.integrity ?? "", value)) return true;
			if (Sources.contains(value, "'strict-dynamic'")) return r.parserInserted != true;
		}
		return Sources.matches(url, value, self, r.redirects);
	}

	// (Fetch's script-like destinations)
	public static function scriptLike(destination:String):Bool
		return switch destination {
			case "audioworklet" | "paintworklet" | "script" | "serviceworker" | "sharedworker" | "worker" | "xslt": true;
			case _: false;
		}

	static final INLINE = ["default-src", "script-src", "script-src-elem", "script-src-attr", "style-src", "style-src-elem", "style-src-attr"];

	// (a directive's inline check)
	public static function behavior(d:Directive, el:Null<Inline>, type:String, policy:Policy, source:String):Bool {
		if (!INLINE.contains(d.name)) return true;
		var effective = forInline(type);
		if (!executes(effective, d.name, policy)) return true;
		return Sources.inlineMatches(el, d.value, type, source);
	}

	// (a directive's pre-navigation check: form-action's)
	public static function preNavigation(d:Directive, r:CspRequest, type:String, self:Origin):Bool {
		if (d.name != "form-action" || type != "form-submission") return true;
		return Sources.matches(r.current, d.value, self, r.redirects);
	}
}
