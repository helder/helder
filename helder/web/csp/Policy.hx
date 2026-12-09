package helder.web.csp;

enum abstract Disposition(String) to String {
	var Enforce = "enforce";
	var Report = "report";
}

enum abstract Delivery(String) to String {
	var Header = "header";
	var Meta = "meta";
}

@:structInit
class Directive {
	public final name:String;
	public final value:Array<String>;
}

// A Content Security Policy (CSP 3 §2.2): its directives in order, how it
// came and whether it is enforced or only reported.
class Policy {
	public final directives:Array<Directive>;
	public final disposition:Disposition;
	public final source:Delivery;

	public function new(directives:Array<Directive>, disposition:Disposition, source:Delivery) {
		this.directives = directives;
		this.disposition = disposition;
		this.source = source;
	}

	// (§2.2.1 parse a serialized CSP)
	public static function parse(serialized:String, source:Delivery, disposition:Disposition):Policy {
		var directives:Array<Directive> = [];
		for (raw in serialized.split(";")) {
			var token = Sources.trim(raw);
			if (token == "" || !ascii(token)) continue;
			var end = 0;
			while (end < token.length && !Sources.space(StringTools.fastCodeAt(token, end))) end++;
			var name = token.substr(0, end).toLowerCase();
			if (Lambda.exists(directives, d -> d.name == name)) continue;
			directives.push({name: name, value: Sources.split(token.substr(end))});
		}
		return new Policy(directives, disposition, source);
	}

	// (§2.2.2: the policies of a header's values, those with a directive)
	public static function list(values:Array<String>, disposition:Disposition):Array<Policy> {
		var out = [];
		for (value in values) for (token in value.split(",")) {
			var policy = parse(token, Header, disposition);
			if (policy.directives.length > 0) out.push(policy);
		}
		return out;
	}

	public function get(name:String):Null<Directive> {
		for (d in directives) if (d.name == name) return d;
		return null;
	}

	public inline function has(name:String):Bool
		return get(name) != null;

	// (a policy's serialization: its directives' names and values, as originalPolicy reports it)
	public function toString():String
		return [for (d in directives) [d.name].concat(d.value).join(" ")].join("; ");

	// (what a meta element enforces: HTML's http-equiv Content-Security-Policy state)
	public function meta():Policy
		return new Policy(directives.filter(d -> d.name != "report-uri" && d.name != "frame-ancestors" && d.name != "sandbox"), disposition, source);

	static function ascii(s:String):Bool {
		for (i in 0...s.length) if (StringTools.fastCodeAt(s, i) > 0x7F) return false;
		return true;
	}
}
