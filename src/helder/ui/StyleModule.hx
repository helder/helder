package helder.ui;

#if macro
import haxe.io.Path;
import haxe.macro.Context;
import haxe.macro.Expr;
import helder.css.CssDeclaration;
import helder.css.CssRule;
import helder.css.CssToken;
import helder.css.CssValue;
import sys.FileSystem;

using StringTools;
#end

// CSS modules for nodes: StyleModule.load("card.module.css") (beside
// the calling file, else under a class path) is the module's classes as
// Styles, compiled when the program is: {final card:Style, final
// cardTitle:Style}, a dashed name camelCased, a misspelt one a type error.
// A rule is a class alone or with one of its own states (:hover, :active,
// :focus, :focus-visible, :disabled, :checked, [data-state=checked],
// [data-state=selected], ::placeholder (a field's), and as nested rules
// &:hover); a class under
// @media (prefers-color-scheme: dark) is its dark variant; composes: names
// classes of the same file, merged under it. Values are CSS's (lengths in
// px, percentages, colours, var(--name): a token of the theme file given
// as its second argument, checked there for its type, a fallback taken
// where it has none). A descendant or
// sibling selector, another at-rule or property, or a value a style can't
// hold is an error of the build, at its line and column in the file. No CSS
// parser is linked: the file is read when the program is built.
//
//   static final s = StyleModule.load("card.module.css", "app.theme.css");
//   <view style={s.card}>...</view>
class StyleModule {
	public static macro function load(path:ExprOf<String>, ?theme:ExprOf<String>):Expr {
		var p = switch path.expr {
			case EConst(CString(s, _)): s;
			case _: Context.error("StyleModule.load: a string literal", path.pos);
		}
		var file = @:privateAccess helder.css.CssModule.locate(p, Path.directory(Context.getPosInfos(path.pos).file));
		if (file == null) Context.error('StyleModule.load("$p"): no such file beside the module or under a class path', path.pos);
		file = FileSystem.fullPath(file);
		Context.registerModuleDependency(Context.getLocalModule(), file);
		var t = switch theme {
			case null | {expr: EConst(CIdent("null"))}: null;
			case {expr: EConst(CString(s, _))}: ThemeFile.of(Theme.locate(s, theme.pos));
			case _: Context.error("StyleModule.load: the theme's path a string literal", theme.pos);
		}
		return new Compile(file, sys.io.File.getContent(file), t).module(path.pos);
	}

	#if macro
	// CSS's classes as Styles' expressions (Style.of of each, by its class
	// name as written), or what no style holds: the reason, at its line
	// a module's classes as Styles, for HTML (CssModule's), and its rules
	// under another class (.list .item, .list > .item, .row:hover .icon):
	// each its ancestor's class and state (hover, pressed, focus; "" none),
	// whether it is the parent, its class, and its style's index in styles
	public static function styles(file:String, text:String):{
		styles:Array<{name:String, style:Expr}>,
		contexts:Array<{ancestor:String, state:String, child:Bool, target:String, style:Int}>,
		missed:Null<String>,
		?at:haxe.macro.Expr.Position,
		?misses:Array<{why:String, at:haxe.macro.Expr.Position}>
	} {
		var c = new Compile(file, text, null);
		@:privateAccess c.soft = true;
		@:privateAccess c.nesting = true;
		return try {
			var all = @:privateAccess c.all();
			var ms = @:privateAccess c.misses;
			if (ms.length > 0) throw ms[0];
			var at = [for (k in 0...all.length) all[k].name => k];
			{
				styles: all,
				contexts: [for (x in @:privateAccess c.contexts) {ancestor: x.ancestor, state: x.state, child: x.child, target: x.target, style: at.get(x.key)}],
				missed: null
			};
		} catch (e:Missed) {
			var ms = @:privateAccess c.misses;
			var all:Array<Missed> = ms.length > 0 ? ms : [e];
			{styles: [], contexts: [], missed: e.why, at: e.at, misses: [for (m in all) {why: m.why, at: m.at}]};
		}
	}
	#end
}

#if macro
// (what no style holds, a soft compile's: the build goes on with the world open)
class Missed extends haxe.Exception {
	// (where in the file, the message alone)
	public final at:haxe.macro.Expr.Position;
	public final why:String;

	public function new(full:String, at, why) {
		super(full);
		this.at = at;
		this.why = why;
	}
}
#end

#if macro
// (a module compiled: its classes in order, each one's declarations by state)
private class Compile {
	final file:String;
	final text:String;
	final order:Array<String> = [];
	// (class -> state ("" its own, "dark", "hover"...) -> its declarations in order)
	final classes = new Map<String, Map<String, Array<CssDeclaration>>>();
	final composed = new Map<String, Array<{name:String, at:Int}>>();

	final theme:Null<ThemeFile>;

	public function new(file:String, text:String, theme:Null<ThemeFile>) {
		this.file = file;
		this.text = text;
		this.theme = theme;
	}

	// (var(--name[, fallback]): the theme's token of that kind, else its fallback's value)
	function token(v:CssValue, args:Array<CssValue>, d:CssDeclaration, kind:ThemeFile.ThemeKind, fallback:CssValue->Expr):Expr {
		var text = flat(args).trim(), comma = text.indexOf(","), n = (comma < 0 ? text : text.substr(0, comma)).trim();
		if (!n.startsWith("--")) fail(Parser.startOf(v), "var(--name): a theme's token");
		var name = n.substr(2), t = theme?.tokens.get(name);
		if (t != null) {
			if (t.kind != kind) fail(Parser.startOf(v), '${d.name}: --$name is a ${t.kind}, not a $kind');
			return switch kind {
				case Color: macro(new helder.ui.Token<helder.gfx.Color>($v{name}) : helder.ui.Style.Tint);
				case _: macro new helder.ui.Token<helder.ui.Token.Length>($v{name});
			}
		}
		if (comma >= 0) {
			var rest = words(args), k = Lambda.findIndex(rest, x -> x.match(Token({kind: Comma})));
			if (k + 2 == rest.length) return fallback(rest[k + 1]);
		}
		return fail(Parser.startOf(v), theme == null ? 'var(--$name): the theme is StyleModule.load\'s second argument' : 'var(--$name): no such token in ${theme.path}');
	}

	// (soft: what no style holds thrown as Missed, not an error of the build; each declaration's kept)
	var soft = false;
	final misses:Array<Missed> = [];
	// (nesting: a class under another's taken, HTML's (contexts), each a style
	// of its own by a key no class has)
	var nesting = false;
	final contexts:Array<{key:String, ancestor:String, state:String, child:Bool, target:String}> = [];

	function all():Array<{name:String, style:Expr}> {
		for (r in new helder.css.Parser(text).sheet()) rule(r, false);
		return [for (c in order) {name: c, style: macro helder.ui.Style.of(${style(c, [])})}];
	}

	public function module(pos:Position):Expr {
		var rules = new helder.css.Parser(text).sheet();
		// (what helder doesn't support, before what a style can't hold: the build's errors, or a package's warnings)
		var said = helder.css.CssSupport.check(rules, file, text, helder.css.CssSupport.thirdParty(file, text));
		for (d in said) if (d.severity == Warning) Context.warning('StyleModule: ${d.message}', at(d.start, d.end));
		var errors = [for (d in said) if (d.severity == Error) d];
		for (k in 0...errors.length) {
			var e = errors[k];
			if (k < errors.length - 1) Context.reportError('StyleModule: ${e.message}', at(e.start, e.end)) else Context.error('StyleModule: ${e.message}', at(e.start, e.end));
		}
		for (r in rules) rule(r, false);
		var fields:Array<ObjectField> = [];
		for (c in order) fields.push({field: camel(c, pos), expr: macro helder.ui.Style.of(${style(c, [])})});
		return {expr: EObjectDecl(fields), pos: pos};
	}

	function rule(r:CssRule, dark:Bool)
		switch r {
			case Qualified(prelude, decls, nested):
				var sel = selector(prelude);
				var state = dark ? (sel.state == "" ? "dark" : fail(start(prelude), 'a style\'s dark variant has no states yet (.${sel.name}${sel.state})')) : sel.state;
				add(sel.name, state, decls);
				for (n in nested) switch n {
					case Qualified(np, nd, _):
						var s = nestedState(np);
						if (dark) fail(start(np), "a style's dark variant has no states yet");
						add(sel.name, s, nd);
					case Declarations(d):
						add(sel.name, state, d);
					case At(name, prelude, _):
						fail(start(prelude), 'a style: no @$name inside a rule');
				}
			case At("media", prelude, block):
				var q = flat(prelude);
				if (dark || q.indexOf("prefers-color-scheme") < 0 || q.indexOf("dark") < 0 || block == null)
					fail(start(prelude), "a style's @media is (prefers-color-scheme: dark) alone");
				for (b in block) rule(b, true);
			case At(name, prelude, _):
				fail(start(prelude), 'a style: no @$name (a class alone, its states, @media (prefers-color-scheme: dark))');
			case Declarations(d):
				if (d.length > 0) fail(d[0].start, "a style: declarations outside a rule");
		}

	function add(name:String, state:String, decls:Array<CssDeclaration>) {
		if (!classes.exists(name)) {
			classes.set(name, new Map());
			order.push(name);
		}
		var c = classes.get(name);
		if (!c.exists(state)) c.set(state, []);
		for (d in decls) if (d.name == "composes") {
			if (state != "") fail(d.start, "composes: in a class's own rule alone");
			if (!composed.exists(name)) composed.set(name, []);
			for (v in words(d.value)) switch v {
				case Token({kind: Ident("from")}) | Token({kind: Str(_)}):
					fail(d.start, "composes: classes of the same file alone, for styles");
				case Token({kind: Ident(n)}): composed.get(name).push({name: n, at: d.start});
				case _:
			}
		} else c.get(state).push(d);
	}

	// (.name, then at most one state of its own; for HTML, a class under
	// another (descendant or child), its own state too: a style by a key)
	function selector(prelude:Array<CssValue>):{name:String, state:String} {
		var t = tokens(prelude, true);
		while (t.length > 0 && t[t.length - 1].kind.match(Whitespace)) t.pop();
		while (t.length > 0 && t[0].kind.match(Whitespace)) t.shift();
		var a = compound(t, 0);
		if (a.end >= t.length) {
			if (StringTools.startsWith(a.name, "tag:")) fail(t[0].start, "a module's rule names a class: a tag alone is global");
			return {name: a.name, state: a.state};
		}
		var k = a.end;
		while (k < t.length && t[k].kind.match(Whitespace)) k++;
		if (!nesting || !t[a.end].kind.match(Whitespace | Delim(">")))
			fail(t[k < t.length ? k : a.end].start, "a style's rule is a class alone with one state: no descendant, child or sibling selector");
		var child = k < t.length && t[k].kind.match(Delim(">"));
		if (child) k++;
		while (k < t.length && t[k].kind.match(Whitespace)) k++;
		if (k >= t.length || !t[k].kind.match(Delim(".") | Ident(_))) fail(t[k < t.length ? k : a.end].start, "a class under another: .a .b, .a > .b, .a li");
		if (a.state != "" && a.state != "hover" && a.state != "pressed" && a.state != "focus")
			fail(t[0].start, "a class under another's state: :hover, :active or :focus");
		var b = compound(t, k);
		if (b.end < t.length) fail(t[b.end].start, "a class under one other, no further");
		var key = '${a.name}${a.state == "" ? "" : ":" + a.state}${child ? ">" : " "}${b.name}';
		if (!Lambda.exists(contexts, x -> x.key == key)) contexts.push({key: key, ancestor: a.name, state: a.state, child: child, target: b.name});
		return {name: key, state: b.state};
	}

	// (.name and its state from k: where it ends)
	function compound(t:Array<CssToken>, k:Int):{name:String, state:String, end:Int} {
		// (for HTML, a tag on either side of a class under another: "tag:" and its name)
		var tag = nesting && k < t.length && t[k].kind.match(Ident(_));
		if (!tag && (k + 1 >= t.length || !t[k].kind.match(Delim("."))))
			fail(k < t.length ? t[k].start : 0, "a style's rule is a class alone (.name), with one of its states");
		var name = switch t[tag ? k : k + 1].kind {
			case Ident(n): tag ? "tag:" + n.toLowerCase() : n;
			case _: fail(t[k + 1].start, "a class's name");
		}
		var end = tag ? k + 1 : k + 2;
		if (end >= t.length || t[end].kind.match(Whitespace | Delim(">"))) return {name: name, state: "", end: end};
		var state = stateOf(t, end);
		end = t[end].kind.match(OpenSquare) ? Lambda.findIndex(t, x -> x.kind.match(CloseSquare)) + 1 : t[end].kind.match(Colon) && end + 1 < t.length
			&& t[end + 1].kind.match(Colon) ? end + 3 : end + 2;
		return {name: name, state: state, end: end};
	}

	function nestedState(prelude:Array<CssValue>):String {
		var t = tokens(prelude);
		if (t.length == 0 || !t[0].kind.match(Delim("&"))) fail(t.length > 0 ? t[0].start : 0, "a nested rule of a style is one of its states (&:hover)");
		var s = stateOf(t, 1);
		if (s == "") fail(t[0].start, "a nested rule of a style is one of its states (&:hover)");
		return s;
	}

	function stateOf(t:Array<CssToken>, k:Int):String {
		if (k >= t.length) return "";
		var state = switch t[k].kind {
			case Colon if (k + 2 < t.length && t[k + 1].kind.match(Colon)):
				switch t[k + 2].kind {
					case Ident("placeholder"):
						return "placeholder";
					case _: fail(t[k + 2].start, "a style's pseudo-element is ::placeholder alone");
				}
			case Colon if (k + 1 < t.length):
				switch t[k + 1].kind {
					case Ident("hover"): "hover";
					case Ident("active"): "pressed";
					case Ident("focus") | Ident("focus-visible"): "focus";
					case Ident("disabled"): "disabled";
					case Ident("checked"): "checked";
					case _: fail(t[k + 1].start, "a style's state is :hover, :active, :focus, :focus-visible, :disabled, :checked or [data-state=...]");
				}
			case OpenSquare:
				var s = [for (x in t.slice(k + 1)) switch x.kind {
					case Ident(v) | Str(v): v;
					case Delim(d): d;
					case _: "";
				}].join("");
				switch s {
					case "data-state=checked": "checked";
					case "data-state=selected" | "aria-selected=true": "selected";
					case "data-state=disabled": "disabled";
					case _: fail(t[k].start, 'a style\'s state: no [$s]');
				}
			case _: fail(t[k].start, "a style's rule is a class alone (.name): no descendant, child or sibling selector");
		}
		return state;
	}

	// (a class's style: its own, the classes it composes under it, its states' variants)
	function style(name:String, seen:Array<String>):Expr {
		if (seen.indexOf(name) >= 0) fail(0, 'composes: .$name composes itself');
		var c = classes.get(name), fields:Array<ObjectField> = [];
		var base = new Map<String, Expr>();
		for (k in composed.get(name) ?? []) {
			if (!classes.exists(k.name)) fail(k.at, 'composes: no class .${k.name} in this file');
			switch style(k.name, seen.concat([name])).expr {
				case EObjectDecl(fs): for (f in fs) base.set(f.field, f.expr);
				case _:
			}
		}
		for (f in props(c.get("") ?? [])) base.set(f.field, f.expr);
		for (s in ["hover", "pressed", "focus", "disabled", "selected", "checked", "placeholder", "dark"]) {
			var d = c.get(s);
			if (d != null) base.set(s, {expr: EObjectDecl(props(d)), pos: Context.currentPos()});
		}
		for (k => v in base) fields.push({field: k, expr: v});
		return {expr: EObjectDecl(fields), pos: Context.currentPos()};
	}

	// (declarations as a style's fields, each at its place in the file)
	function props(decls:Array<CssDeclaration>):Array<ObjectField> {
		var out = new Map<String, Expr>(), sides = new Map<String, Array<Expr>>(), outline = new OutlineParts();
		function side(field:String, k:Int, v:Expr) {
			var s = sides.get(field) ?? (switch out.get(field) {
				case {expr: EArrayDecl(a)} if (a.length == 4): a.copy();
				case _: [macro 0, macro 0, macro 0, macro 0];
			});
			s[k] = v;
			sides.set(field, s);
			out.set(field, macro $a{s});
		}
		for (d in decls) try {
			var pos = at(d.start, d.end), w = words(d.value);
			inline function set(f:String, e:Expr)
				out.set(f, e);
			switch d.name {
				case "display": set("display", word(w, d, ["flex" => "Flex", "block" => "Block", "none" => "None", "grid" => "Grid"], "helder.ui.Display"));
				case "flex-direction":
					set("flexDirection", word(w, d, ["row" => "Row", "column" => "Column", "row-reverse" => "RowReverse", "column-reverse" => "ColumnReverse"], "helder.ui.Direction"));
				case "flex-wrap": set("flexWrap", macro $v{flat(d.value).trim() != "nowrap"});
				case "align-items": set("alignItems", align(w, d));
				case "align-self": set("alignSelf", align(w, d));
				case "justify-items": set("justifyItems", align(w, d));
				case "justify-self": set("justifySelf", align(w, d));
				case "align-content": set("alignContent", alignContent(w, d));
				case "place-items":
					set("alignItems", align([w[0]], d));
					set("justifyItems", align([w.length > 1 ? w[1] : w[0]], d));
				case "place-self":
					set("alignSelf", align([w[0]], d));
					set("justifySelf", align([w.length > 1 ? w[1] : w[0]], d));
				case "place-content":
					set("alignContent", alignContent([w[0]], d));
					set("justifyContent", word([w.length > 1 ? w[1] : w[0]], d, ["flex-start" => "Start", "start" => "Start", "flex-end" => "End", "end" => "End",
						"center" => "Center", "space-between" => "SpaceBetween", "space-around" => "SpaceAround", "space-evenly" => "SpaceEvenly", "normal" => "Normal",
						"stretch" => "Normal"], "helder.ui.Justify"));
				case "flex-flow":
					for (v in w) switch v {
						case Token({kind: Ident("row")}): set("flexDirection", macro helder.ui.Direction.Row);
						case Token({kind: Ident("column")}): set("flexDirection", macro helder.ui.Direction.Column);
						case Token({kind: Ident("row-reverse")}): set("flexDirection", macro helder.ui.Direction.RowReverse);
						case Token({kind: Ident("column-reverse")}): set("flexDirection", macro helder.ui.Direction.ColumnReverse);
						case Token({kind: Ident("nowrap")}): set("flexWrap", macro false);
						case Token({kind: Ident("wrap" | "wrap-reverse")}): set("flexWrap", macro true);
						case _: fail(Parser.startOf(v), "flex-flow: a direction and a wrap");
					}
				case "grid-gap":
					set("rowGap", px(w[0], d));
					set("columnGap", px(w.length > 1 ? w[1] : w[0], d));
				case "grid-row-gap": set("rowGap", px(w[0], d));
				case "grid-column-gap": set("columnGap", px(w[0], d));
				case "text-decoration-color": set("textDecorationColor", colour(w[0], d));
				case "text-decoration-thickness": set("textDecorationThickness", px(w[0], d));
				case "text-underline-offset": set("textUnderlineOffset", px(w[0], d));
				case "scrollbar-color":
					if (w.length == 2) {
						set("scrollbarColor", colour(w[0], d));
						set("scrollbarTrackColor", colour(w[1], d));
					} else if (flat(d.value).trim() != "auto") fail(d.start, "scrollbar-color: auto, or a thumb's colour and a track's");
				case "font-feature-settings": set("fontFeatureSettings", macro $v{flat(d.value).trim() == "normal" ? "" : flat(d.value).trim()});
				case "field-sizing": set("fieldSizing", word(w, d, ["fixed" => "Fixed", "content" => "Content"], "helder.ui.FieldSizing"));
				case "justify-content":
					set("justifyContent", word(w, d, ["flex-start" => "Start", "start" => "Start", "flex-end" => "End", "end" => "End", "center" => "Center",
						"space-between" => "SpaceBetween", "space-around" => "SpaceAround", "space-evenly" => "SpaceEvenly", "normal" => "Normal"], "helder.ui.Justify"));
				case "flex-grow": set("flexGrow", num(w, d));
				case "flex-shrink": set("flexShrink", num(w, d));
				case "flex-basis": set("flexBasis", length(w[0], d));
				case "flex":
					if (w.length >= 1) set("flexGrow", num([w[0]], d));
					if (w.length >= 2) set("flexShrink", num([w[1]], d));
					if (w.length >= 3) set("flexBasis", length(w[2], d));
				case "gap":
					set("rowGap", px(w[0], d));
					set("columnGap", px(w.length > 1 ? w[1] : w[0], d));
				case "row-gap": set("rowGap", px(w[0], d));
				case "column-gap": set("columnGap", px(w[0], d));
				case "width" | "height" | "min-width" | "min-height" | "max-width" | "max-height" | "top" | "right" | "bottom" | "left":
					set(camelName(d.name), length(w[0], d));
				case "inset":
					var e = edges(w, d);
					for (k in 0...4) set(["top", "right", "bottom", "left"][k], e[k]);
				case "padding" | "margin": set(d.name, macro $a{edges(w, d)});
				case "padding-top" | "padding-right" | "padding-bottom" | "padding-left" | "margin-top" | "margin-right" | "margin-bottom" | "margin-left":
					var parts = d.name.split("-");
					side(parts[0], ["top", "right", "bottom", "left"].indexOf(parts[1]), px(w[0], d));
				// (logical properties as horizontal left-to-right text has them: inline left and right, block top and bottom)
				case "margin-inline" | "padding-inline" | "margin-block" | "padding-block":
					var field = d.name.split("-")[0], block = StringTools.endsWith(d.name, "block");
					side(field, block ? 0 : 3, px(w[0], d));
					side(field, block ? 2 : 1, px(w.length > 1 ? w[1] : w[0], d));
				case "margin-inline-start" | "margin-inline-end" | "margin-block-start" | "margin-block-end" | "padding-inline-start" | "padding-inline-end"
					| "padding-block-start" | "padding-block-end":
					var parts = d.name.split("-");
					side(parts[0], logical(parts[1], parts[2]), px(w[0], d));
				case "inset-inline" | "inset-block":
					var block = d.name == "inset-block";
					set(block ? "top" : "left", length(w[0], d));
					set(block ? "bottom" : "right", length(w.length > 1 ? w[1] : w[0], d));
				case "inset-inline-start" | "inset-inline-end" | "inset-block-start" | "inset-block-end":
					var parts = d.name.split("-");
					set(["top", "right", "bottom", "left"][logical(parts[1], parts[2])], length(w[0], d));
				case "inline-size" | "block-size" | "min-inline-size" | "min-block-size" | "max-inline-size" | "max-block-size":
					set(camelName(StringTools.replace(StringTools.replace(d.name, "inline-size", "width"), "block-size", "height")), length(w[0], d));
				case "border-inline-width" | "border-block-width":
					var block = d.name == "border-block-width";
					side("borderWidth", block ? 0 : 3, px(w[0], d));
					side("borderWidth", block ? 2 : 1, px(w.length > 1 ? w[1] : w[0], d));
				case "border-inline-start-width" | "border-inline-end-width" | "border-block-start-width" | "border-block-end-width":
					var parts = d.name.split("-");
					side("borderWidth", logical(parts[1], parts[2]), px(w[0], d));
				// (a side's border: its width that side's; its style and colour the box's, as a style holds one)
				case "border-top" | "border-right" | "border-bottom" | "border-left" | "border-inline-start" | "border-inline-end" | "border-block-start"
					| "border-block-end":
					var parts = d.name.split("-"), k = parts.length == 2 ? ["top", "right", "bottom", "left"].indexOf(parts[1]) : logical(parts[1], parts[2]);
					var width:Expr = macro 0;
					for (v in w) switch v {
						case Token({kind: Dimension(_) | Number(_)}): width = px(v, d);
						case Token({kind: Ident("none")}): width = macro 0;
						case Token({kind: Ident("solid" | "dashed" | "dotted")}): set("borderStyle", borderStyle([v], d));
						case _: set("borderColor", colour(v, d));
					}
					side("borderWidth", k, width);
				case "border-top-color" | "border-right-color" | "border-bottom-color" | "border-left-color": set("borderColor", colour(w[0], d));
				case "border-top-style" | "border-right-style" | "border-bottom-style" | "border-left-style": set("borderStyle", borderStyle(w, d));
				case "border-top-left-radius" | "border-top-right-radius" | "border-bottom-right-radius" | "border-bottom-left-radius":
					side("borderRadius", ["border-top-left-radius", "border-top-right-radius", "border-bottom-right-radius", "border-bottom-left-radius"].indexOf(d.name),
						px(w[0], d));
				case "border-width": set("borderWidth", macro $a{edges(w, d)});
				case "border-top-width" | "border-right-width" | "border-bottom-width" | "border-left-width":
					side("borderWidth", ["top", "right", "bottom", "left"].indexOf(d.name.split("-")[1]), px(w[0], d));
				case "border":
					// (a width, a style and a colour, any order: none a width of 0)
					var width:Expr = macro 0, color:Null<Expr> = null;
					for (v in w) switch v {
						case Token({kind: Dimension(_) | Number(_)}): width = px(v, d);
						case Token({kind: Ident("none")}): width = macro 0;
						case Token({kind: Ident("solid" | "dashed" | "dotted")}): set("borderStyle", borderStyle([v], d));
						case _: color = colour(v, d);
					}
					set("borderWidth", width);
					if (color != null) set("borderColor", color);
				case "border-style": set("borderStyle", borderStyle(w, d));
				case "border-color": set("borderColor", colour(w[0], d));
				case "border-radius": set("borderRadius", macro $a{edges(w, d)});
				case "box-shadow": set("shadows", shadows(w, d));
				case "outline":
					// (a width, a style and a colour, any order: none no outline)
					for (v in w) switch v {
						case Token({kind: Dimension(_) | Number(_)}): outline.width = px(v, d);
						case Token({kind: Ident("none")}): outline.width = macro 0;
						case Token({kind: Ident("solid" | "dashed" | "dotted")}): outline.style = borderStyle([v], d);
						case _: outline.color = colour(v, d);
					}
					set("outline", outline.expr());
				case "outline-width":
					outline.width = px(w[0], d);
					set("outline", outline.expr());
				case "outline-style":
					outline.style = borderStyle(w, d);
					set("outline", outline.expr());
				case "outline-color":
					outline.color = colour(w[0], d);
					set("outline", outline.expr());
				case "outline-offset":
					outline.offset = px(w[0], d);
					set("outline", outline.expr());
				case "background" | "background-color": set("background", colour(w[0], d));
				case "color": set("color", colour(w[0], d));
				case "opacity": set("opacity", num(w, d));
				case "transform": set("transform", macro helder.ui.Transform.parse($v{flat(d.value).trim()}));
				case "transition":
					if (helder.ui.Transition.parse(flat(d.value).trim()) == null) fail(d.start, "a style's transition is CSS's shorthand of properties, durations, delays and timing functions");
					set("transition", macro helder.ui.Transition.parse($v{flat(d.value).trim()}));
				case "overflow":
					set("overflow", word(w, d, ["visible" => "Visible", "hidden" => "Hidden", "clip" => "Hidden", "scroll" => "Scroll", "auto" => "Scroll"], "helder.ui.Overflow"));
				case "position": set("position", word(w, d, ["relative" => "Relative", "absolute" => "Absolute", "sticky" => "Sticky"], "helder.ui.Position"));
				case "z-index": set("zIndex", int(w, d));
				case "font-size": set("fontSize", px(w[0], d));
				case "font-weight":
					set("fontWeight", switch w[0] {
						case Token({kind: Ident("bold")}): macro 700;
						case Token({kind: Ident("normal")}): macro 400;
						case _: int(w, d);
					});
				case "font-family": set("fontFamily", macro $v{flat(d.value).trim().replace("\"", "").replace("'", "")});
				case "font-style": set("fontStyle", word(w, d, ["normal" => "Normal", "italic" => "Italic", "oblique" => "Italic"], "helder.ui.FontStyle"));
				case "line-height":
					set("lineHeight", switch w[0] {
						case Token({kind: Number(n, _, _)}): macro $v{n};
						case _: fail(d.start, "a style's line-height is a number (a multiple of the font size)");
					});
				case "letter-spacing": set("letterSpacing", px(w[0], d));
				case "text-align":
					set("textAlign", word(w, d, ["left" => "Left", "start" => "Left", "center" => "Center", "right" => "Right", "end" => "Right", "justify" => "Justify"],
						"helder.ui.TextAlign"));
				case "white-space" | "text-wrap" | "text-wrap-mode":
					var w = flat(d.value).trim();
					set("textWrap", w == "nowrap" ? macro helder.ui.TextWrap.NoWrap : w == "balance" ? macro helder.ui.TextWrap.Balance : macro helder.ui.TextWrap.Wrap);
				case "text-overflow": set("textOverflow", word(w, d, ["clip" => "Clip", "ellipsis" => "Ellipsis"], "helder.ui.TextOverflow"));
				case "line-clamp" | "-webkit-line-clamp": set("lineClamp", int(w, d));
				case "text-decoration" | "text-decoration-line":
					var bits = 0;
					for (v in w) switch v {
						case Token({kind: Ident("underline")}): bits |= 1;
						case Token({kind: Ident("line-through")}): bits |= 2;
						case Token({kind: Ident("overline")}): bits |= 4;
						case Token({kind: Ident("none")}):
						case _: fail(Parser.startOf(v), "a style's text-decoration: its lines alone");
					}
					set("textDecoration", macro $v{bits});
				case "cursor": set("cursor", macro($v{flat(d.value).trim()} : helder.ui.Cursor));
				case "pointer-events": set("pointerEvents", word(w, d, ["auto" => "Auto", "none" => "None"], "helder.ui.PointerEvents"));
				case "direction": set("direction", word(w, d, ["ltr" => "Ltr", "rtl" => "Rtl"], "helder.ui.Dir"));
				case "font-variant-numeric":
					for (v in w) switch v {
						case Token({kind: Ident("normal" | "lining-nums" | "oldstyle-nums" | "proportional-nums" | "tabular-nums" | "diagonal-fractions"
							| "stacked-fractions" | "ordinal" | "slashed-zero")}):
						case _: fail(Parser.startOf(v), "font-variant-numeric: its keywords");
					}
					set("fontVariantNumeric", macro $v{flat(d.value).trim()});
				case "aspect-ratio":
					// (a number, or a / b)
					var nums = [for (v in w) switch v {
						case Token({kind: Number(n, _, _)}): n;
						case Token({kind: Delim("/")}): continue;
						case _: fail(Parser.startOf(v), "aspect-ratio: a number, or a / b");
					}];
					if (nums.length == 0 || nums.length > 2 || nums.length == 2 && nums[1] == 0) fail(d.start, "aspect-ratio: a number, or a / b");
					set("aspectRatio", macro $v{nums.length == 2 ? nums[0] / nums[1] : nums[0]});
				case "scrollbar-width": set("scrollbarWidth", word(w, d, ["auto" => "Auto", "thin" => "Thin", "none" => "None"], "helder.ui.ScrollbarWidth"));
				case "overflow-x" | "overflow-y":
					set(d.name == "overflow-x" ? "overflowX" : "overflowY", word(w, d, ["visible" => "Visible", "hidden" => "Hidden", "clip" => "Hidden",
						"scroll" => "Scroll", "auto" => "Scroll"], "helder.ui.Overflow"));
				case "vertical-align":
					var v = flat(d.value).trim();
					switch v {
						case "baseline" | "sub" | "super" | "top" | "bottom" | "middle" | "text-top" | "text-bottom": set("verticalAlign", macro $v{v});
						case _ if (StringTools.endsWith(v, "px")): set("verticalAlign", macro $v{v});
						case _: fail(d.start, "vertical-align: a keyword or a length in px");
					}
				case "list-style-type" | "list-style":
					var v = flat(d.value).trim();
					if (d.name == "list-style" && v.indexOf(" ") >= 0) fail(d.start, "list-style: its type alone");
					if (!~/^[a-z-]+$/.match(v)) fail(d.start, '${d.name}: a counter style\'s name');
					set("listStyleType", macro $v{v});
				case "touch-action":
					var v = flat(d.value).trim();
					for (w in v.split(" ")) if (w != "" && !["auto", "none", "pan-x", "pan-left", "pan-right", "pan-y", "pan-up", "pan-down", "pinch-zoom",
						"manipulation"].contains(w)) fail(d.start, 'touch-action: no $w');
					set("touchAction", macro $v{v});
				case "box-sizing": set("boxSizing", word(w, d, ["content-box" => "ContentBox", "border-box" => "BorderBox"], "helder.ui.BoxSizing"));
				case "visibility": set("visibility", word(w, d, ["visible" => "Visible", "hidden" => "Hidden", "collapse" => "Hidden"], "helder.ui.Visibility"));
				case "user-select" | "-webkit-user-select":
					set("userSelect", word(w, d, ["auto" => "Auto", "none" => "None", "text" => "Text", "all" => "All"], "helder.ui.UserSelect"));
				case "text-transform":
					set("textTransform", word(w, d, ["none" => "None", "uppercase" => "Uppercase", "lowercase" => "Lowercase", "capitalize" => "Capitalize"],
						"helder.ui.TextTransform"));
				case "overflow-wrap" | "word-wrap":
					set("overflowWrap", word(w, d, ["normal" => "Normal", "break-word" => "BreakWord", "anywhere" => "Anywhere"], "helder.ui.OverflowWrap"));
				case "word-break": set("wordBreak", word(w, d, ["normal" => "Normal", "break-all" => "BreakAll", "keep-all" => "KeepAll"], "helder.ui.WordBreak"));
				case "hyphens": set("hyphens", word(w, d, ["none" => "None", "manual" => "Manual", "auto" => "Auto"], "helder.ui.Hyphens"));
				case "word-spacing": set("wordSpacing", px(w[0], d));
				case "order": set("order", int(w, d));
				case "grid-template-columns" | "grid-template-rows" | "grid-template-areas" | "grid-auto-columns" | "grid-auto-rows" | "grid-auto-flow"
					| "grid-column" | "grid-row" | "grid-area":
					set(fieldOf(d.name), macro $v{flat(d.value).trim()});
				case name: fail(d.start, 'a style has no property $name');
			}
			// (where it was written: a value's type error there)
			var f = out.get(fieldOf(d.name));
			if (f != null && f.pos == Context.currentPos()) out.set(fieldOf(d.name), {expr: f.expr, pos: pos});
		} catch (e:StyleModule.Missed) {
			// (soft: each declaration no style holds kept, the rest compiled)
			if (!soft) throw e;
			misses.push(e);
		}
		return [for (k => v in out) {field: k, expr: v}];
	}

	// (a logical side, inline or block start or end, as horizontal left-to-right text has it: top 0, right 1, bottom 2, left 3)
	static function logical(axis:String, edge:String):Int
		return axis == "block" ? (edge == "start" ? 0 : 2) : (edge == "start" ? 3 : 1);

	static function fieldOf(name:String):String
		return switch name {
			case "background-color": "background";
			case "border": "borderWidth";
			case "box-shadow": "shadows";
			case "outline-width" | "outline-style" | "outline-color" | "outline-offset": "outline";
			case "line-clamp" | "-webkit-line-clamp": "lineClamp";
			case "white-space" | "text-wrap" | "text-wrap-mode": "textWrap";
			case "text-decoration-line": "textDecoration";
			case n: camelName(n);
		}

	// ---- values

	function word(w:Array<CssValue>, d:CssDeclaration, names:Map<String, String>, type:String):Expr {
		var v = switch w[0] {
			case Token({kind: Ident(i)}): names.get(i);
			case _: null;
		}
		if (v == null) fail(d.start, '${d.name}: ${[for (k in names.keys()) k].join(", ")}');
		var path = type.split(".").concat([v]);
		return macro $p{path};
	}

	function borderStyle(w:Array<CssValue>, d:CssDeclaration):Expr
		return word(w, d, ["solid" => "Solid", "dashed" => "Dashed", "dotted" => "Dotted"], "helder.ui.BorderStyle");

	// (box-shadow's list: each two to four lengths, inset, a colour (currentcolor where none))
	function shadows(w:Array<CssValue>, d:CssDeclaration):Expr {
		if (w.length == 1 && w[0].match(Token({kind: Ident("none")}))) return macro [];
		var list:Array<Expr> = [], lengths:Array<Expr> = [], inset = false, color:Expr = macro helder.ui.Style.Tint.current;
		function end() {
			if (lengths.length < 2 || lengths.length > 4) fail(d.start, 'box-shadow: two to four lengths a shadow');
			var blur = lengths[2] ?? macro 0.0, spread = lengths[3] ?? macro 0.0;
			list.push(macro {x: ${lengths[0]}, y: ${lengths[1]}, blur: $blur, spread: $spread, color: $color, inset: $v{inset}});
			lengths = [];
			inset = false;
			color = macro helder.ui.Style.Tint.current;
		}
		for (v in w) switch v {
			case Token({kind: Comma}): end();
			case Token({kind: Dimension(_) | Number(_)}): lengths.push(px(v, d));
			case Token({kind: Ident("inset")}): inset = true;
			case _: color = colour(v, d);
		}
		end();
		return macro $a{list};
	}

	function align(w:Array<CssValue>, d:CssDeclaration):Expr
		return word(w, d, ["flex-start" => "Start", "start" => "Start", "flex-end" => "End", "end" => "End", "center" => "Center", "stretch" => "Stretch",
			"baseline" => "Baseline", "auto" => "Auto", "normal" => "Stretch"], "helder.ui.Align");

	function alignContent(w:Array<CssValue>, d:CssDeclaration):Expr
		return word(w, d, ["flex-start" => "Start", "start" => "Start", "flex-end" => "End", "end" => "End", "center" => "Center", "stretch" => "Stretch",
			"space-between" => "SpaceBetween", "space-around" => "SpaceAround", "space-evenly" => "SpaceEvenly", "normal" => "Normal"], "helder.ui.AlignContent");

	function num(w:Array<CssValue>, d:CssDeclaration):Expr
		return switch w[0] {
			case Token({kind: Number(n, _, _)}): macro $v{n};
			case _: fail(d.start, '${d.name}: a number');
		}

	function int(w:Array<CssValue>, d:CssDeclaration):Expr
		return switch w[0] {
			case Token({kind: Number(n, true, _)}): macro $v{Std.int(n)};
			case _: fail(d.start, '${d.name}: an integer');
		}

	function px(v:CssValue, d:CssDeclaration):Expr
		return switch v {
			case Function("var", args, _, _): macro(${token(v, args, d, Length, x -> px(x, d))} : helder.ui.Style.Pixels);
			case Token({kind: Dimension(n, _, _, "px")}): macro $v{n};
			case Token({kind: Number(0, _, _)}): macro 0.0;
			case _: fail(Parser.startOf(v), '${d.name}: a length in px');
		}

	function length(v:CssValue, d:CssDeclaration):Expr
		return switch v {
			case Function("var", args, _, _): macro(${token(v, args, d, Length, x -> length(x, d))} : helder.ui.Style.Measure);
			case Token({kind: Dimension(n, _, _, "px")}): macro $v{n};
			case Token({kind: Number(0, _, _)}): macro 0.0;
			case Token({kind: Percentage(n, _, _)}): macro $v{n + "%"};
			case Token({kind: Ident("auto")}): macro "auto";
			case Function("calc", _, _, _):
				var s = helder.css.Css.serialize([v]);
				var ok = try {
					helder.ui.Dim.parse(s);
					true;
				} catch (_) false;
				ok ? macro $v{s} : fail(Parser.startOf(v), '${d.name}: calc() of a percentage and px');
			case _: fail(Parser.startOf(v), '${d.name}: a length in px, a percentage or auto');
		}

	function edges(w:Array<CssValue>, d:CssDeclaration):Array<Expr> {
		var v = [for (x in w) px(x, d)];
		return switch v.length {
			case 1: [v[0], v[0], v[0], v[0]];
			case 2: [v[0], v[1], v[0], v[1]];
			case 3: [v[0], v[1], v[2], v[1]];
			case 4: v;
			case _: fail(d.start, '${d.name}: one to four lengths');
		}
	}

	function colour(v:CssValue, d:CssDeclaration):Expr {
		switch v {
			case Function("var", args, _, _):
				return token(v, args, d, Color, x -> colour(x, d));
			case Token({kind: Ident("currentColor" | "currentcolor")}):
				return macro helder.ui.Style.Tint.current;
			case Token({kind: Ident("transparent")}):
				return macro 0;
			case _:
		}
		var c = helder.css.CssColors.parse(v);
		if (c == null) fail(Parser.startOf(v), '${d.name}: a colour, or var(--name)');
		// (any space's, a system colour, color-mix() and relative colours resolved: one of currentcolor isn't known here)
		var a = helder.css.CssColors.absolute(c);
		var argb = a == null ? null : helder.css.CssRgba.argb([helder.css.CssTerm.Color(a)]);
		if (argb == null) fail(Parser.startOf(v), '${d.name}: a colour known when compiled (not one of currentcolor)');
		return macro $v{argb};
	}

	// ---- the file

	static function words(values:Array<CssValue>):Array<CssValue>
		return [for (v in values) switch v {
			case Token({kind: Whitespace}): continue;
			case _: v;
		}];

	static function tokens(values:Array<CssValue>, spaces = false):Array<CssToken> {
		var out = [];
		for (v in values) switch v {
			case Token(t) if (spaces || !t.kind.match(Whitespace)): out.push(t);
			case Block(open, vals, close):
				out.push(open);
				for (t in tokens(vals, spaces)) out.push(t);
				if (close != null) out.push(close);
			case _:
		}
		return out;
	}

	function flat(values:Array<CssValue>):String {
		if (values.length == 0) return "";
		var a = Parser.startOf(values[0]), last = values[values.length - 1];
		var b = switch last {
			case Token(t): t.end;
			case Function(_, _, _, close) | Block(_, _, close): close == null ? text.length : close.end;
		}
		return text.substring(a, b);
	}

	static function start(values:Array<CssValue>):Int
		return values.length == 0 ? 0 : Parser.startOf(values[0]);

	function at(a:Int, b:Int):Position {
		inline function bytes(k:Int)
			return haxe.io.Bytes.ofString(text.substr(0, k)).length;
		return Context.makePosition({file: file, min: bytes(a), max: bytes(Std.int(Math.max(b, a + 1)))});
	}

	function fail<T>(start:Int, message:String):T {
		if (soft) throw new StyleModule.Missed('${file}:${line(start)}: $message', at(start, start + 1), message);
		return Context.error('StyleModule: $message', at(start, start + 1));
	}

	function line(start:Int):Int {
		var n = 1;
		for (i in 0...Std.int(Math.min(start, text.length))) if (StringTools.fastCodeAt(text, i) == 10) n++;
		return n;
	}

	function camel(name:String, pos:Position):String {
		var f = camelName(name);
		if (!~/^[a-zA-Z_][a-zA-Z0-9_]*$/.match(f)) Context.error('StyleModule: .$name is no Haxe field name', pos);
		return f;
	}

	static function camelName(name:String):String {
		var parts = name.split("-"), out = parts[0];
		for (p in parts.slice(1)) if (p.length > 0) out += p.charAt(0).toUpperCase() + p.substr(1);
		return out;
	}
}

private typedef Parser = helder.css.Parser;

// (outline's longhands as they come, one Outline of them)
private class OutlineParts {
	public var width:Expr = macro 0.0;
	public var style:Null<Expr> = null;
	public var color:Expr = macro helder.ui.Style.Tint.current;
	public var offset:Expr = macro 0.0;

	public function new() {}

	public function expr():Expr
		return style == null ? macro {width: $width, color: $color, offset: $offset} : macro {width: $width, color: $color, style: $style, offset: $offset};
}
#end
