package helder.web.csp;

import helder.core.url.Url;
import helder.web.csp.Directives.CspRequest;
import helder.web.csp.Policy.Directive;
import helder.web.csp.Sources.Inline;
import helder.web.csp.Sources.Origin;

// A violation as CSP's algorithms find it (§2.4): the policy, the effective
// directive, the resource ("inline", "eval", "wasm-eval" or a URL) and a
// sample. Where it happened (global, element, source file) is the caller's.
@:structInit
class Violation {
	public final policy:Policy;
	public final directive:String;
	public final resource:Null<String>;
	public final sample:String = "";
}

typedef HeaderList = Array<{name:String, value:String}>;

@:structInit
class Check {
	public final blocked:Bool;
	public final violations:Array<Violation>;
}

// A CSP list (§2.2): the policies a document or worker has, and the origin
// 'self' means for them. Its checks (§4) return whether what was asked is
// blocked and every violation to report, report-only policies' included.
class Csp {
	public final policies:Array<Policy>;
	public var self:Origin;

	public function new(?policies:Array<Policy>, ?self:Origin) {
		this.policies = policies ?? [];
		this.self = self;
	}

	// (§2.2.2 parse response's Content Security Policies, from its header list)
	public static function fromHeaders(headers:HeaderList, url:Url):Csp {
		function values(name:String)
			return [for (h in headers) if (h.name.toLowerCase() == name) h.value];
		var policies = Policy.list(values("content-security-policy"), Enforce)
			.concat(Policy.list(values("content-security-policy-report-only"), Report));
		return new Csp(policies, Sources.origin(url));
	}

	public function clone():Csp
		return new Csp(policies.copy(), self);

	public inline function empty():Bool
		return policies.length == 0;

	public function headerDelivered():Bool
		return Lambda.exists(policies, p -> p.source == Header);

	// (§4.1.1 and §4.1.2: report-only policies reported, enforced ones block)
	public function request(r:CspRequest):Check {
		var violations:Array<Violation> = [], blocked = false;
		for (policy in policies) {
			if (!violates(r, policy)) continue;
			violations.push(requestViolation(r, policy));
			if (policy.disposition == Enforce) blocked = true;
		}
		return {blocked: blocked, violations: violations};
	}

	// (§4.1.3 should response to request be blocked?, response the URL it came from)
	public function response(r:CspRequest, response:Url):Check {
		var violations:Array<Violation> = [], blocked = false;
		for (policy in policies) for (d in policy.directives) {
			if (Directives.postRequest(d.name, d.value, r, response, policy, self)) continue;
			violations.push(requestViolation(r, policy));
			if (policy.disposition == Enforce) blocked = true;
		}
		return {blocked: blocked, violations: violations};
	}

	// (§6.7.2.1 does request violate policy?)
	function violates(r:CspRequest, policy:Policy):Bool {
		if (r.initiator == "prefetch") return hintViolates(r, policy);
		var violates = false;
		for (d in policy.directives) if (!Directives.preRequest(d.name, d.value, r, policy, self)) violates = true;
		return violates;
	}

	static final HINTED = ["child-src", "connect-src", "font-src", "frame-src", "img-src", "manifest-src", "media-src", "object-src", "script-src",
		"script-src-elem", "style-src", "style-src-elem", "worker-src"];

	// (§6.7.2.2 does resource hint request violate policy?)
	function hintViolates(r:CspRequest, policy:Policy):Bool {
		if (!policy.has("default-src")) return false;
		for (d in policy.directives)
			if (HINTED.contains(d.name) && Sources.matches(r.current, d.value, self, r.redirects)) return false;
		return true;
	}

	// (§2.4.2 create a violation object for request and policy)
	static function requestViolation(r:CspRequest, policy:Policy):Violation
		return {policy: policy, directive: Directives.forRequest(r) ?? "", resource: r.url.href()};

	// (§4.2.3 should element's inline type behavior be blocked?; type "script", "script attribute", "style" or "style attribute")
	public function behavior(el:Inline, type:String, source:String):Check {
		var violations:Array<Violation> = [], blocked = false;
		for (policy in policies) for (d in policy.directives) {
			if (Directives.behavior(d, el, type, policy, source)) continue;
			violations.push({
				policy: policy,
				directive: Directives.forInline(type) ?? "",
				resource: "inline",
				sample: sample(d, source)
			});
			if (policy.disposition == Enforce) blocked = true;
		}
		return {blocked: blocked, violations: violations};
	}

	// (§4.2.4 should navigation request of type be blocked?; type "form-submission" or "other")
	public function navigation(r:CspRequest, type:String):Check {
		var violations:Array<Violation> = [], blocked = false;
		for (policy in policies) for (d in policy.directives) {
			if (Directives.preNavigation(d, r, type, self)) continue;
			violations.push({policy: policy, directive: d.name, resource: r.url.href()});
			if (policy.disposition == Enforce) blocked = true;
		}
		if (!blocked && r.current.scheme == "javascript") {
			var source = r.current.href();
			for (policy in policies) for (d in policy.directives) {
				if (Directives.behavior(d, null, "navigation", policy, source)) continue;
				violations.push({policy: policy, directive: Directives.forInline("navigation") ?? "", resource: "inline", sample: sample(d, source)});
				if (policy.disposition == Enforce) blocked = true;
			}
		}
		return {blocked: blocked, violations: violations};
	}

	// (frame-ancestors' navigation response check, §6.4.2.1, for this list as the response's:
	// response its URL, ancestors the URLs of the target's container documents' origins, nearest first,
	// null where an origin's serialization is not a URL)
	public function ancestors(response:Url, ancestors:Array<Null<Url>>):Check {
		var violations:Array<Violation> = [], blocked = false;
		if (local(response) || ancestors.length == 0) return {blocked: false, violations: []};
		for (policy in policies) {
			var d = policy.get("frame-ancestors");
			if (d == null) continue;
			if (Lambda.foreach(ancestors, a -> a != null && Sources.matches(a, d.value, self, 0))) continue;
			violations.push({policy: policy, directive: d.name, resource: response.href()});
			if (policy.disposition == Enforce) blocked = true;
		}
		return {blocked: blocked, violations: violations};
	}

	// (Fetch's local scheme)
	static function local(url:Url):Bool
		return url.scheme == "about" || url.scheme == "blob" || url.scheme == "data";

	// (§4.4.1 EnsureCSPDoesNotBlockStringCompilation, Trusted Types aside)
	public function eval(source:String):Check {
		var violations:Array<Violation> = [], blocked = false;
		for (policy in policies) {
			var list = (policy.get("script-src") ?? policy.get("default-src"))?.value;
			if (list == null || Sources.contains(list, "'unsafe-eval'")) continue;
			violations.push({policy: policy, directive: "script-src", resource: "eval", sample: Sources.contains(list, "'report-sample'") ? first40(source) : ""});
			if (policy.disposition == Enforce) blocked = true;
		}
		return {blocked: blocked, violations: violations};
	}

	// (§4.5.1 EnsureCSPDoesNotBlockWasmByteCompilation)
	public function wasm():Check {
		var violations:Array<Violation> = [], blocked = false;
		for (policy in policies) {
			var list = (policy.get("script-src") ?? policy.get("default-src"))?.value;
			if (list == null || Sources.contains(list, "'unsafe-eval'") || Sources.contains(list, "'wasm-unsafe-eval'")) continue;
			violations.push({policy: policy, directive: "script-src", resource: "wasm-eval"});
			if (policy.disposition == Enforce) blocked = true;
		}
		return {blocked: blocked, violations: violations};
	}

	// (§6.3.1.1 is base allowed for document?)
	public function base(url:Url):Check {
		var violations:Array<Violation> = [];
		for (policy in policies) {
			var d = policy.get("base-uri");
			if (d == null || Sources.matches(url, d.value, self, 0)) continue;
			violations.push({policy: policy, directive: "base-uri", resource: "inline"});
			if (policy.disposition == Enforce) return {blocked: true, violations: violations};
		}
		return {blocked: false, violations: violations};
	}

	// (§6.3.2.1 sandbox's initialization for a worker: blocked where an enforced sandbox lacks allow-scripts or allow-same-origin)
	public function worker():Bool {
		for (policy in policies) {
			var d = policy.get("sandbox");
			if (d == null || policy.disposition != Enforce) continue;
			var tokens = [for (t in d.value) t.toLowerCase()];
			if (!tokens.contains("allow-scripts") || !tokens.contains("allow-same-origin")) return true;
		}
		return false;
	}

	// (HTML's CSP-derived sandboxing flags' input: the last enforced header policy's sandbox directive, null: none)
	public function sandbox():Null<Array<String>> {
		var out:Null<Array<String>> = null;
		for (policy in policies) {
			var d = policy.get("sandbox");
			if (d != null && policy.disposition == Enforce && policy.source == Header) out = [for (t in d.value) t.toLowerCase()];
		}
		return out;
	}

	public function upgrades():Bool
		return Lambda.exists(policies, p -> p.disposition == Enforce && p.has("upgrade-insecure-requests"));

	static function sample(d:Directive, source:String):String
		return Sources.contains(d.value, "'report-sample'") ? first40(source) : "";

	// (the first 40 characters: code points, not UTF-16 units)
	static function first40(s:String):String
		return s.length <= 40 ? s : s.substr(0, 40);
}
