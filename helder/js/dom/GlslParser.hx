package helder.js.dom;

import helder.gfx.Stage;
import helder.js.dom.GlslEs;
import helder.js.dom.GlslPre;

// GLSL ES 1.00 and 3.00 read by recursive descent, checked as it is (GlslCheck)
class GlslParser {
	final toks:Array<GTok>;
	final es3:Bool;
	final stage:Stage;
	final check:GlslCheck;
	// (#pragma STDGL invariant(all): a vertex shader's outputs)
	final invariantAll:Bool;
	var pos = 0;

	public final structs:Array<GStruct> = [];
	public final blocks:Array<GBlock> = [];
	public var vars:Array<GVar> = [];
	public final funcs:Array<GFunc> = [];
	public final used = new Map<String, Bool>();

	public function new(toks:Array<GTok>, es3:Bool, stage:Stage, extensions:Map<String, Bool>, invariantAll:Bool) {
		this.invariantAll = invariantAll;
		this.toks = toks;
		this.es3 = es3;
		this.stage = stage;
		check = new GlslCheck(es3, stage, extensions, funcs);
	}

	inline function cur():GTok return toks[pos < toks.length ? pos : toks.length - 1];
	inline function peek(off = 1):GTok return toks[pos + off < toks.length ? pos + off : toks.length - 1];
	inline function is(s:String):Bool return cur().text == s && cur().kind != TEof;
	inline function adv():GTok return toks[pos < toks.length - 1 ? pos++ : pos];

	function eat(s:String):Bool {
		if (is(s)) { adv(); return true; }
		return false;
	}

	function expect(s:String) {
		if (!eat(s)) throw 'syntax error: expected "$s", got "${cur().text}"';
	}

	function name():String {
		if (cur().kind != TIdent || check.keyword(cur().text)) throw 'syntax error: expected a name, got "${cur().text}"';
		return adv().text;
	}

	function parsePrecision():String
		return is("lowp") || is("mediump") || is("highp") ? adv().text : "";

	function setPrecision() {
		var p = parsePrecision();
		if (p == "") throw "precision needs lowp, mediump or highp";
		check.setPrecision(adv().text, p);
		expect(";");
	}

	function parseType():String {
		if (is("struct")) return parseStruct();
		var t = cur().kind == TIdent ? check.type(cur().text) : null;
		if (t == null) throw 'syntax error: "${cur().text}" is not a type';
		adv();
		return t;
	}

	public function parseUnit() {
		while (cur().kind != TEof) {
			if (eat(";")) continue;
			if (eat("precision")) {
				setPrecision();
				continue;
			}
			var qual = "", interp = "", location = -1, invariant = false, precision = "", any = false;
			while (true) {
				if (!invariant && qual == "" && eat("invariant")) {
					invariant = true;
					continue;
				}
				if (es3) {
					if (eat("smooth")) continue;
					if (is("flat") || is("centroid")) {
						interp = adv().text;
						continue;
					}
					if (eat("layout")) {
						location = parseLayout(location);
						any = true;
						continue;
					}
				}
				if (qual == "" && (is("uniform") || is("const") || !es3 && (is("attribute") || is("varying")))) {
					qual = adv().text;
					continue;
				}
				if (qual == "" && es3 && (is("in") || is("out"))) {
					var input = adv().text == "in";
					qual = input == (stage == Vertex) ? (input ? "attribute" : "out") : "varying";
					continue;
				}
				break;
			}
			if (any && qual == "uniform" && eat(";")) continue;
			// (invariant gl_Position;)
			if (invariant && qual == "" && cur().kind == TIdent && check.type(cur().text) == null) {
				do makeInvariant(name()) while (eat(","));
				expect(";");
				continue;
			}
			if (invariant && (qual != "varying" || es3 && stage == Fragment)) throw "only a varying is invariant";
			if (es3 && qual == "uniform" && cur().kind == TIdent && peek().text == "{") {
				parseUniformBlock();
				continue;
			}
			precision = parsePrecision();
			var type = parseType();
			if (is(";")) {
				check.precision(type, precision == "" ? (check.structs.exists(type) || type == "void" || GlslEs.scalarOf(type) == "bool" ? "" : "lowp") : precision);
				adv();
				continue;
			}
			var typeArr = es3 ? parseArrayBrackets() : 0;
			// (float, a;)
			if (!is(",") && peek().text == "(") {
				if (qual != "") throw 'a function is not "$qual"';
				if (typeArr != 0) throw "a function returning an array is not supported";
				precision = check.precision(type, precision);
				parseFunc(type, name());
				continue;
			}
			precision = check.precision(type, precision);
			eat(",");
			do {
				var v = parseItem(qual, type, typeArr);
				vars.push({
					qual: qual, type: type, name: v.name, arraySize: v.arraySize, init: v.init, interp: interp, location: location, precision: precision,
					invariant: invariant || invariantAll && stage == Vertex && qual == "varying"
				});
			} while (eat(","));
			expect(";");
		}
		if (!Lambda.exists(funcs, f -> f.name == "main" && f.body != null)) throw "main() is missing";
		check.finish();
	}

	function parseLayout(location:Int):Int {
		expect("(");
		while (!eat(")")) {
			if (cur().kind == TEof) throw "layout( has no end";
			if (is("row_major")) throw "row_major is not supported";
			if (eat("location")) {
				expect("=");
				location = Std.parseInt(adv().text) ?? 0;
			} else
				adv();
		}
		return location;
	}

	function makeInvariant(name:String) {
		used.set("invariant " + name, true);
		if (name == "gl_Position" || name == "gl_PointSize" || name == "gl_FragCoord" || name == "gl_PointCoord" || name == "gl_FragColor" || name == "gl_FragData") return;
		var old = Lambda.find(vars, v -> v.name == name);
		if (old == null || old.qual != "varying") throw 'only a varying is invariant, not "$name"';
		vars = [for (v in vars) v != old ? v : {
			qual: v.qual, type: v.type, name: v.name, arraySize: v.arraySize, init: v.init, interp: v.interp, location: v.location, precision: v.precision, invariant: true
		}];
	}

	function parseUniformBlock() {
		var name = name(), fields = parseFields(true), instance:Null<String> = is(";") ? null : this.name();
		check.named(name);
		if (is("[")) throw "arrays of uniform blocks are not supported";
		expect(";");
		if (instance == null) for (f in fields) check.blockMember(f.name, f.type, f.arraySize);
		else check.blockInstance(instance, check.struct("", fields));
		blocks.push({name: name, instance: instance, arraySize: 0, fields: fields});
	}

	function parseStruct():String {
		expect("struct");
		var label = is("{") ? "" : name(), s = check.struct(label, parseFields(false));
		structs.push(s);
		return s.name;
	}

	function parseFields(block:Bool):Array<GField> {
		expect("{");
		var fields:Array<GField> = [];
		while (!eat("}")) {
			if (block) while (eat("layout")) parseLayout(0);
			var precision = parsePrecision();
			if (is("struct")) throw "a struct is not declared in another";
			var type = parseType(), typeArr = es3 ? parseArrayBrackets() : 0;
			precision = check.precision(type, precision);
			do {
				var name = name(), arr = parseArrayBrackets();
				check.member(name, type);
				if (arr != 0 && typeArr != 0) throw "an array is of no arrays";
				if (arr == 0) arr = typeArr;
				if (arr < 0) throw '"$name" needs a size';
				if (Lambda.exists(fields, f -> f.name == name)) throw '"$name" is declared twice';
				fields.push({name: name, type: type, arraySize: arr, precision: precision});
			} while (eat(","));
			expect(";");
		}
		return fields;
	}

	// a declaration's name, size and value
	function parseItem(qual:String, type:String, typeArr:Int):GDeclItem {
		var name = name(), arr = parseArrayBrackets();
		if (arr != 0 && typeArr != 0) throw "an array is of no arrays";
		if (arr == 0) arr = typeArr;
		var init:Null<GExpr> = eat("=") ? parseAssignExpr() : null;
		if (arr < 0 && init != null) arr = check.expr(init).n;
		check.variable(qual, type, name, arr, init);
		return {name: name, arraySize: arr, init: init};
	}

	function parseArrayBrackets():Int {
		if (!eat("[")) return 0;
		var sz = -1;
		if (!is("]")) {
			var n = check.constInt(parseTernary());
			if (n == null || n <= 0) throw "an array's size is not a constant above 0";
			sz = n;
		} else if (!es3)
			throw "an array needs a size";
		expect("]");
		if (is("[")) throw "an array is of no arrays";
		return sz;
	}

	function parseFunc(retType:String, name:String) {
		expect("(");
		var params:Array<GParam> = [];
		if (is("void") && peek().text == ")") adv();
		else if (!is(")")) do {
			var isConst = eat("const"), qual = is("in") || is("out") || is("inout") ? adv().text : "", precision = parsePrecision();
			if (is("struct")) throw "a parameter's type is declared before";
			var type = parseType(), typeArr = es3 ? parseArrayBrackets() : 0;
			if (type != "void") check.precision(type, precision);
			var named = !is(",") && !is(")") && !is("["), pn = named ? this.name() : "_p" + params.length, arr = parseArrayBrackets();
			if (arr != 0 && typeArr != 0) throw "an array is of no arrays";
			params.push({qual: qual == "in" ? "" : qual, type: type, name: pn, arraySize: arr == 0 ? typeArr : arr, isConst: isConst, named: named});
		} while (eat(","));
		expect(")");
		if (eat(";")) {
			var f:GFunc = {retType: retType, name: name, params: params, body: null};
			check.func(f);
			funcs.push(f);
			return;
		}
		var body:Array<GStmt> = [], f:GFunc = {retType: retType, name: name, params: params, body: body};
		check.func(f);
		funcs.push(f);
		check.begin(f);
		for (s in parseStmts()) body.push(s);
		check.end();
	}

	function parseStmts():Array<GStmt> {
		expect("{");
		var out = [];
		while (!eat("}")) out.push(parseStmt());
		return out;
	}

	function parseBlock():Array<GStmt> {
		check.enter();
		var out = parseStmts();
		check.leave();
		return out;
	}

	function scoped():GStmt {
		check.enter();
		var s = parseStmt();
		check.leave();
		return s;
	}

	function isLocalVarDecl():Bool {
		if (is("const") || is("lowp") || is("mediump") || is("highp") || is("struct")) return true;
		if (cur().kind != TIdent || check.type(cur().text) == null) return false;
		// (`vec3(1.0)` is an expression, `vec4[2] x` is not)
		if (peek().text != "[") return peek().text != "(";
		var k = 2;
		while (peek(k).kind != TEof && peek(k).text != "]") k++;
		return peek(k + 1).text != "(";
	}

	function condition():GExpr {
		expect("(");
		var e = parseExpr();
		check.condition(e);
		expect(")");
		return e;
	}

	function checked():GExpr {
		var e = parseExpr();
		check.expr(e);
		return e;
	}

	function parseStmt():GStmt {
		if (cur().kind == TEof) throw "syntax error: a } is missing";
		if (is("{")) return SBlock(parseBlock());
		if (eat(";")) return SBlock([]);
		if (eat("precision")) {
			setPrecision();
			return SBlock([]);
		}
		if (eat("return")) {
			var e:Null<GExpr> = is(";") ? null : parseExpr();
			check.returned(e);
			expect(";");
			return SReturn(e);
		}
		if (eat("if")) {
			var cond = condition(), tb = scoped();
			return SIf(cond, tb, eat("else") ? scoped() : null);
		}
		if (eat("for")) {
			expect("(");
			check.enter();
			var init:Null<GStmt> = null;
			if (!is(";")) init = isLocalVarDecl() ? parseLocalDecl() : SExpr(checked());
			expect(";");
			var cond:Null<GExpr> = is(";") ? null : parseExpr();
			if (cond != null) check.condition(cond);
			expect(";");
			var upd:Null<GExpr> = is(")") ? null : checked();
			expect(")");
			check.forLoop(init, cond, upd);
			check.loop(true);
			// (its block is the header's scope)
			var body = is("{") ? SBlock(parseStmts()) : parseStmt();
			check.loop(false);
			check.forEnd();
			check.leave();
			return SFor(init, cond, upd, body);
		}
		if (eat("while")) {
			check.whileLoop();
			var cond = condition();
			check.loop(true);
			var body = scoped();
			check.loop(false);
			return SWhile(cond, body);
		}
		if (eat("do")) {
			check.whileLoop();
			check.loop(true);
			var body = scoped();
			check.loop(false);
			expect("while");
			var cond = condition();
			expect(";");
			return SDoWhile(body, cond);
		}
		if (es3) {
			if (eat("switch")) {
				expect("(");
				var e = parseExpr();
				check.selected(e);
				expect(")");
				check.switching(true);
				var body = parseBlock();
				check.switching(false);
				return SSwitch(e, body);
			}
			if (is("case") || is("default")) {
				check.jump("case");
				var e = adv().text == "case" ? parseExpr() : null;
				if (e != null && check.constInt(e) == null) throw "a case is a constant integer";
				expect(":");
				return SCase(e);
			}
		}
		if (is("break") || is("continue") || is("discard")) {
			var word = adv().text;
			check.jump(word);
			expect(";");
			return word == "break" ? SBreak : word == "continue" ? SContinue : SDiscard;
		}
		var s = isLocalVarDecl() ? parseLocalDecl() : SExpr(checked());
		expect(";");
		return s;
	}

	function parseLocalDecl():GStmt {
		var isConst = eat("const"), precision = parsePrecision(), type = parseType(), typeArr = es3 ? parseArrayBrackets() : 0;
		if (is(";")) return SBlock([]);
		check.precision(type, precision);
		eat(",");
		var items:Array<GDeclItem> = [];
		do items.push(parseItem(isConst ? "const" : "", type, typeArr)) while (eat(","));
		return SVarDecl(isConst, type, items);
	}

	function parseExpr():GExpr {
		var e = parseAssignExpr();
		while (eat(",")) {
			e = EBinary(",", e, parseAssignExpr());
		}
		return e;
	}

	function parseAssignExpr():GExpr {
		var left = parseTernary();
		var t = cur().text;
		if (t == "=" || t == "+=" || t == "-=" || t == "*=" || t == "/=" || t == "%="
			|| t == "&=" || t == "|=" || t == "^=" || t == "<<=" || t == ">>=") {
			adv();
			return EBinary(t, left, parseAssignExpr());
		}
		return left;
	}

	function parseTernary():GExpr {
		var cond = parseLogOr();
		if (eat("?")) {
			var a = parseExpr();
			expect(":");
			var b = parseAssignExpr();
			return ETernary(cond, a, b);
		}
		return cond;
	}

	function parseLogOr():GExpr {
		var e = parseLogXor();
		while (eat("||")) e = EBinary("||", e, parseLogXor());
		return e;
	}

	function parseLogXor():GExpr {
		var e = parseLogAnd();
		while (eat("^^")) e = EBinary("^^", e, parseLogAnd());
		return e;
	}

	function parseLogAnd():GExpr {
		var e = parseBitOr();
		while (eat("&&")) e = EBinary("&&", e, parseBitOr());
		return e;
	}

	function parseBitOr():GExpr {
		var e = parseBitXor();
		while (eat("|")) e = EBinary("|", e, parseBitXor());
		return e;
	}

	function parseBitXor():GExpr {
		var e = parseBitAnd();
		while (eat("^")) e = EBinary("^", e, parseBitAnd());
		return e;
	}

	function parseBitAnd():GExpr {
		var e = parseEquality();
		while (eat("&")) e = EBinary("&", e, parseEquality());
		return e;
	}

	function parseEquality():GExpr {
		var e = parseRelational();
		while (is("==") || is("!=")) {
			var op = adv().text;
			e = EBinary(op, e, parseRelational());
		}
		return e;
	}

	function parseRelational():GExpr {
		var e = parseShift();
		while (is("<") || is("<=") || is(">") || is(">=")) {
			var op = adv().text;
			e = EBinary(op, e, parseShift());
		}
		return e;
	}

	function parseShift():GExpr {
		var e = parseAdditive();
		while (is("<<") || is(">>")) {
			var op = adv().text;
			e = EBinary(op, e, parseAdditive());
		}
		return e;
	}

	function parseAdditive():GExpr {
		var e = parseMultiplicative();
		while (is("+") || is("-")) {
			var op = adv().text;
			e = EBinary(op, e, parseMultiplicative());
		}
		return e;
	}

	function parseMultiplicative():GExpr {
		var e = parseUnary();
		while (is("*") || is("/") || is("%")) {
			var op = adv().text;
			e = EBinary(op, e, parseUnary());
		}
		return e;
	}

	function parseUnary():GExpr {
		var t = cur().text;
		if (t == "+" || t == "-" || t == "!" || t == "~" || t == "++" || t == "--") {
			adv();
			return EUnary(t, parseUnary(), false);
		}
		return parsePostfix();
	}

	function parsePostfix():GExpr {
		var e = parsePrimary();
		while (true) {
			if (eat(".")) {
				var field = name();
				if (es3 && field == "length" && eat("(")) {
					expect(")");
					e = ELength(e);
				} else
					e = EMember(e, field);
			} else if (eat("[")) {
				var idx = parseExpr();
				expect("]");
				e = EIndex(e, idx);
			} else if (is("++") || is("--")) {
				e = EUnary(adv().text, e, true);
			} else {
				break;
			}
		}
		return e;
	}

	function parsePrimary():GExpr {
		var t = cur();
		if (eat("(")) {
			var e = parseExpr();
			expect(")");
			return EParen(e);
		}
		if (t.kind == TInt) { adv(); return EInt(t.text); }
		if (t.kind == TUint) { adv(); return EUint(t.text); }
		if (t.kind == TFloat) { adv(); return EFloat(t.text); }
		if (eat("true")) return EBool(true);
		if (eat("false")) return EBool(false);
		var type = t.kind == TIdent ? check.type(t.text) : null;
		if (type != null) {
			adv();
			var n = es3 ? parseArrayBrackets() : 0;
			expect("(");
			var args = parseArgs();
			if (n > 0 && n != args.length) throw 'an array of $n has ${args.length} values';
			return n == 0 ? ECall(type, args) : EArray(type, args);
		}
		var id = name();
		if (eat("(")) return ECall(id, parseArgs());
		used.set(id, true);
		return EIdent(id);
	}

	function parseArgs():Array<GExpr> {
		var args:Array<GExpr> = [];
		if (is("void") && peek().text == ")") adv();
		if (!is(")")) do args.push(parseAssignExpr()) while (eat(","));
		expect(")");
		return args;
	}
}
