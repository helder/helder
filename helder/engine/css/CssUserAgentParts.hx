package helder.engine.css;

#if macro
import haxe.macro.Context;
import haxe.macro.Expr;
import helder.engine.css.CssSheet.CssSheetRule;
#end

// HTML's user agent sheet (ua/html.css) in parts by the tag a rule styles
// (its selector's subject: `table > tr` is tr's), compiled at build time:
// the base (what any element matches: the universal, attribute and root
// rules), then each tag's part installed by the code that makes that tag
// (HtmlRenderer's element factories, install), with what its rules need
// (a table's layout, counters). A program that never makes a <table>
// links neither its rules nor table layout; one that makes elements by a
// name known only when it runs installs them all (everything). A part is
// kept encoded until a cascade reads sheet (settle), so a program whose
// window's styles are compiled (helder.engine.ui's CompiledStyles) links no
// sheet. sheet is the parts installed, in html.css's order; its version
// tells a cascade to index it again (CssStyles).
@:hxmc.memo
class CssUserAgentParts {
	public static final sheet = @:privateAccess new CssSheet(UserAgent, null, []);
	public static var version(default, null) = 0;
	static final names:Array<String> = [];
	static final pending:Array<{order:Array<Int>, data:String}> = [];
	static final orders:Array<Int> = [];

	// a part, its rules encoded (CssSheetData), each with its place in html.css
	public static function add(name:String, order:Array<Int>, data:String) {
		if (names.indexOf(name) >= 0) return;
		names.push(name);
		pending.push({order: order, data: data});
		version++;
	}

	// the parts added merged into sheet in html.css's order
	public static function settle() {
		if (pending.length == 0) return;
		var rules = sheet.rules;
		for (p in pending) {
			var part = CssSheetData.decode(p.data);
			for (k in 0...part.rules.length) {
				var at = 0;
				while (at < orders.length && orders[at] < p.order[k]) at++;
				orders.insert(at, p.order[k]);
				rules.insert(at, part.rules[k]);
			}
		}
		pending.resize(0);
	}

	// the base's rules, installed with the first document so styled
	public static macro function base():Expr
		return part("");

	// one tag's part (an HTML element's local name)
	public static macro function install(tag:String):Expr
		return part(tag);

	// every part: elements made by a name known only when the program runs
	public static macro function everything():Expr
		return macro $b{[for (t in split().keys()) part(t)]};

	// the tags that have a part
	public static macro function tags():Expr
		return macro $v{[for (t in split().keys()) if (t != "") t]};

	#if macro
	static var parts:Null<Map<String, {rules:Array<CssSheetRule>, order:Array<Int>}>> = null;

	// (html.css's rules by their subject's tag: "" the base)
	public static function split():Map<String, {rules:Array<CssSheetRule>, order:Array<Int>}> {
		if (parts != null) return parts;
		var file = Context.resolvePath("helder/engine/css/ua/html.css");
		var out = new Map<String, {rules:Array<CssSheetRule>, order:Array<Int>}>();
		function put(tag:String, r:CssSheetRule, i:Int) {
			var p = out.get(tag);
			if (p == null) out.set(tag, p = {rules: [], order: []});
			p.rules.push(r);
			p.order.push(i);
		}
		var i = 0;
		function rule(r:CssSheetRule, wrap:CssSheetRule->CssSheetRule) {
			switch r {
				case Style(selectors, declarations):
					var by = new Map<String, Array<CssSelector>>();
					for (s in selectors) {
						var keys = switch s.bucket {
							case ByTag(keys): keys;
							case _: [""];
						}
						for (k in keys) {
							var l = by.get(k);
							if (l == null) by.set(k, l = []);
							l.push(s);
						}
					}
					for (k => sels in by) put(k, wrap(Style(sels, declarations)), i);
					i++;
				case Media(q, inner) if (inner != null):
					for (x in inner) rule(x, y -> wrap(Media(q, [y])));
				case _:
					put("", wrap(r), i++);
			}
		}
		// (helder's own after it: the controls', ua/controls.css)
		var text = sys.io.File.getContent(file) + "\n" + sys.io.File.getContent(Context.resolvePath("helder/engine/css/ua/controls.css"));
		for (r in CssSheet.parse(text, UserAgent).rules) rule(r, x -> x);
		return parts = out;
	}

	static function part(tag:String):Expr {
		var p = split().get(tag);
		if (p == null) return macro null;
		var data = CssSheetData.encode(@:privateAccess new CssSheet(UserAgent, null, p.rules), false);
		return macro helder.engine.css.CssUserAgentParts.add($v{tag}, $v{p.order}, $v{data});
	}
	#end
}
