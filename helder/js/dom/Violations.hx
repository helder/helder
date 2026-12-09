package helder.js.dom;

import helder.core.url.Url;
import helder.engine.dom.Document;
import helder.engine.dom.Element;
import helder.engine.dom.Event;
import helder.engine.dom.Event.EventInit;
import helder.engine.dom.EventTarget;
import helder.engine.dom.Policies;
import helder.js.Lib.*;
import helder.js.dom.Bind.*;
import helder.web.csp.Csp.Violation;

typedef ViolationInit = {
	documentURI:String,
	referrer:String,
	blockedURI:String,
	violatedDirective:String,
	effectiveDirective:String,
	originalPolicy:String,
	sourceFile:String,
	sample:String,
	disposition:String,
	statusCode:Int,
	lineNumber:Int,
	columnNumber:Int
}

class SecurityPolicyViolationEvent extends Event {
	public final data:ViolationInit;

	public function new(type:String, init:EventInit, data:ViolationInit) {
		super(type, init);
		this.data = data;
	}
}

// CSP violations (CSP 3 §5.5): a securitypolicyviolation event at the
// element that caused one (connected, in the policy's document), else at
// the document, and a console message. Reports are not sent anywhere:
// report-uri and report-to are parsed and not acted on.
@:access(helder.engine.dom.Event)
@:access(helder.engine.dom.EventTarget)
@:access(helder.js.dom.Events)
@:access(helder.js.Builtins)
class Violations {
	public static function install() {
		Policies.report = report;
		if (!Builtins.once("SecurityPolicyViolationEvent")) return;
		var p = iface("SecurityPolicyViolationEvent", "Event", 1, (a, nt) -> {
			var d = dict(arg(a, 1));
			function text(name:String)
				return absent(member(d, name)) ? "" : str(member(d, name));
			function number(name:String)
				return absent(member(d, name)) ? 0 : ulong(member(d, name));
			var disposition = text("disposition");
			if (absent(member(d, "disposition"))) disposition = "enforce";
			if (disposition != "enforce" && disposition != "report")
				return error("TypeError", 'The provided value \'$disposition\' is not a valid SecurityPolicyViolationEventDisposition.');
			return Events.made(new SecurityPolicyViolationEvent(str(a[0]), {
				bubbles: memberBool(d, "bubbles"),
				cancelable: memberBool(d, "cancelable"),
				composed: memberBool(d, "composed")
			}, {
				documentURI: text("documentURI"),
				referrer: text("referrer"),
				blockedURI: text("blockedURI"),
				violatedDirective: text("violatedDirective"),
				effectiveDirective: text("effectiveDirective"),
				originalPolicy: text("originalPolicy"),
				sourceFile: text("sourceFile"),
				sample: text("sample"),
				disposition: disposition,
				statusCode: number("statusCode") & 0xFFFF,
				lineNumber: number("lineNumber"),
				columnNumber: number("columnNumber")
			}), nt, "SecurityPolicyViolationEvent");
		});
		function data(t:Dynamic)
			return self(t, SecurityPolicyViolationEvent).data;
		attr(p, "documentURI", t -> data(t).documentURI);
		attr(p, "referrer", t -> data(t).referrer);
		attr(p, "blockedURI", t -> data(t).blockedURI);
		attr(p, "effectiveDirective", t -> data(t).effectiveDirective);
		attr(p, "violatedDirective", t -> data(t).violatedDirective);
		attr(p, "originalPolicy", t -> data(t).originalPolicy);
		attr(p, "sourceFile", t -> data(t).sourceFile);
		attr(p, "sample", t -> data(t).sample);
		attr(p, "disposition", t -> data(t).disposition);
		attr(p, "statusCode", t -> data(t).statusCode);
		attr(p, "lineNumber", t -> data(t).lineNumber);
		attr(p, "columnNumber", t -> data(t).columnNumber);
		Builtins.publish();
	}

	static function report(doc:Null<Document>, el:Null<Element>, v:Violation) {
		log(v);
		if (doc == null) return;
		var e = new SecurityPolicyViolationEvent("securitypolicyviolation", {bubbles: true, composed: true}, {
			documentURI: strip(doc.url),
			// (helder keeps no document referrer: document.referrer is "" too)
			referrer: "",
			blockedURI: v.resource == null ? "" : strip(v.resource),
			violatedDirective: v.directive,
			effectiveDirective: v.directive,
			originalPolicy: v.policy.toString(),
			sourceFile: "",
			sample: v.sample,
			disposition: v.policy.disposition == Report ? "report" : "enforce",
			statusCode: 0,
			lineNumber: 0,
			columnNumber: 0
		});
		e.isTrusted = true;
		// (a task: after the script that caused it, which may move the element)
		call(Builtins.globals.get("setImmediate"), undef(), [Builtins.nativeFunction("", 0, (_, _, _) -> {
			var target:EventTarget = el != null && el.isConnected && el.ownerDocument == doc ? el : doc;
			target.dispatch(e);
			return undef();
		})]);
	}

	// (§5.4 strip URL for use in reports: a resource not a URL, "inline" or "eval", as it is)
	static function strip(resource:String):String {
		var u = Url.parse(resource);
		if (u == null) return resource;
		if (u.scheme != "http" && u.scheme != "https") return u.scheme;
		u = u.copy();
		u.fragment = null;
		u.setUsername("");
		u.setPassword("");
		return u.href();
	}

	static function log(v:Violation) {
		var console = Builtins.globals.get("console");
		if (console == null) return;
		var what = switch v.resource {
			case "inline": "inline content";
			case "eval": "a string as JavaScript";
			case "wasm-eval": "WebAssembly";
			case null: "content";
			case url: '\'$url\'';
		}
		var only = v.policy.disposition == Report ? "[Report Only] " : "";
		try callNamed(console, "error", ['${only}Refused $what: it violates the Content Security Policy directive "${v.directive}" of "${v.policy}".'])
		catch (_:Dynamic) {}
	}
}
