package helder.js.dom;

import helder.engine.dom.Document;
import helder.engine.dom.Element;
import helder.engine.dom.Policies;
import helder.js.Lib.*;
import helder.web.csp.Csp.Violation;

// CSP violations (CSP 3 §5.5) where a program has a console: a message for
// each. Reports are not sent anywhere: report-uri and report-to are parsed
// and not acted on.
class Violations {
	public static function install()
		Policies.report = report;

	static function report(doc:Document, el:Null<Element>, v:Violation) {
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
