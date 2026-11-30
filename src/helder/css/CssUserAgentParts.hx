package helder.css;

#if macro
import haxe.macro.Context;
import haxe.macro.Expr;
import helder.css.CssSheet.CssSheetRule;
#end

// HTML's user agent sheet (ua/html.css) in parts by the tag a rule styles
// (its selector's subject: `table > tr` is tr's), compiled at build time:
// the base (what any element matches: the universal, attribute and root
// rules), then each tag's part installed by the code that makes that tag
// (HtmlRenderer's element factories, install), with what its rules need
// (a table's layout, counters). A program that never makes a <table>
// links neither its rules nor table layout; one that makes elements by a
// name known only when it runs installs them all (everything). sheet is
// the parts installed, in html.css's order; its version tells a cascade
// to index it again (CssStyles).
class CssUserAgentParts {
	public static final sheet = @:privateAccess new CssSheet(UserAgent, null, []);
	public static var version(default, null) = 0;
	static final installed:Array<CssSheet> = [];
	static final orders:Array<Int> = [];

	// a part's rules, each its place in html.css: merged into sheet in that order
	public static function add(order:Array<Int>, part:CssSheet) {
		if (installed.indexOf(part) >= 0) return;
		installed.push(part);
		var rules = sheet.rules;
		for (k in 0...part.rules.length) {
			var at = 0;
			while (at < orders.length && orders[at] < order[k]) at++;
			orders.insert(at, order[k]);
			rules.insert(at, part.rules[k]);
		}
		version++;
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
		var file = Context.resolvePath("helder/css/ua/html.css");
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
		for (r in CssSheet.parse(sys.io.File.getContent(file), UserAgent).rules) rule(r, x -> x);
		return parts = out;
	}

	static function part(tag:String):Expr {
		var p = split().get(tag);
		if (p == null) return macro null;
		var name = "UaPart_" + (tag == "" ? "base" : tag);
		var exists = try Context.getType("helder.css.themes." + name) != null catch (_:Dynamic) false;
		if (!exists) {
			var sheet = @:privateAccess new CssSheet(UserAgent, null, p.rules);
			var pos = Context.currentPos();
			Context.defineType({
				pack: ["helder", "css", "themes"],
				name: name,
				pos: pos,
				kind: TDClass(),
				fields: [
					{name: "cache", access: [AStatic], kind: FVar(macro :Null<helder.css.CssSheet>, macro null), pos: pos},
					{
						name: "get",
						access: [APublic, AStatic],
						kind: FFun({args: [], ret: macro :helder.css.CssSheet, expr: macro return cache ??= helder.css.CssSheetData.decode($v{CssSheetData.encode(sheet, false)})}),
						pos: pos
					}
				]
			});
		}
		return macro helder.css.CssUserAgentParts.add($v{p.order}, $p{["helder", "css", "themes", name]}.get());
	}
	#end
}
