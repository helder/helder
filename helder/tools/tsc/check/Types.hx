package helder.tools.tsc.check;

import helder.tools.tsc.check.Ast;
import helder.tools.tsc.check.Kind;

// A checker type, as far as lowering asks: what values it holds.
class TsType {
	public final id:Int;
	public final flags:Int;
	public final objectFlags:Int;
	// its symbol's identity (as Node.symbol): a class's, an interface's
	public final symbol:Null<String>;
	// (a class's `this` type: its instances, and its subclasses')
	public final isThis:Bool;
	// a union's members; an array's element type
	public var members:Null<Array<TsType>> = null;
	public var element:Null<TsType> = null;
	// an intersection's parts (number & {__brand}: a branded number); a type
	// parameter's constraint (T extends number)
	public var parts:Null<Array<TsType>> = null;
	public var constraint:Null<TsType> = null;
	// whether its values are functions (it has call signatures; a union: every
	// member does), when asked for while the program was checked (Types.callable)
	public var isCallable:Null<Bool> = null;

	public function new(id, flags, objectFlags, symbol, isThis) {
		this.id = id;
		this.flags = flags;
		this.objectFlags = objectFlags;
		this.symbol = symbol;
		this.isThis = isThis;
	}
}

// The checker's types of a program, fetched with its files (Project): of
// every expression and declared name, of every function's result; the
// members of unions and the elements of arrays among them.
class Types {
	final tsgo:Tsgo;
	final at:{snapshot:Int, project:Dynamic};
	final byId:Map<Int, TsType> = [];
	var pending:Array<TsType> = [];
	final number:Int;
	final numberLiteral:Int;
	final boolean:Int;
	final stringLike:Int;
	final booleanLiteral:Int;
	final union:Int;
	final nullish:Int;
	final intersection:Int;
	final object:Int;
	final typeParameter:Int;
	final classFlag:Int;
	final reference:Int;
	// (RegExpMatchArray's and RegExpExecArray's symbols: a match's groups, string by
	// their type, undefined where a group took no part)
	var matches:Null<Array<String>> = null;
	// (Map's and Set's interfaces: Expressions' direct calls)
	var collections:Null<Map<String, String>> = null;
	// (the typed arrays' interfaces: a value of one from helder's definitions needs them installed, lower.Features)
	var typedArrays:Null<Map<String, Bool>> = null;
	// type parameters taken as number: a generic function's copy for numbers
	// (lower.Expressions.specialization), while it is declared and lowered
	public var numberParams:Null<Map<Int, Bool>> = null;

	// the kinds whose nodes have types lowering asks about
	static final typed:Array<Kind> = [
		KindIdentifier, KindThisKeyword, KindPropertyAccessExpression, KindElementAccessExpression, KindCallExpression, KindNewExpression,
		KindParenthesizedExpression, KindBinaryExpression, KindPrefixUnaryExpression, KindPostfixUnaryExpression, KindConditionalExpression,
		KindArrayLiteralExpression, KindObjectLiteralExpression, KindNumericLiteral, KindStringLiteral, KindAsExpression, KindNonNullExpression
	];

	public function new(tsgo:Tsgo, at:{snapshot:Int, project:Dynamic}, tables:Tables) {
		this.tsgo = tsgo;
		this.at = at;
		number = tables.typeFlags.get("Number");
		numberLiteral = tables.typeFlags.get("NumberLiteral");
		boolean = tables.typeFlags.get("Boolean");
		stringLike = tables.typeFlags.get("String") | tables.typeFlags.get("StringLiteral") | tables.typeFlags.get("TemplateLiteral") | tables.typeFlags.get("StringMapping");
		booleanLiteral = tables.typeFlags.get("BooleanLiteral");
		union = tables.typeFlags.get("Union");
		nullish = tables.typeFlags.get("Null") | tables.typeFlags.get("Undefined") | tables.typeFlags.get("Void");
		intersection = tables.typeFlags.get("Intersection");
		object = tables.typeFlags.get("Object");
		typeParameter = tables.typeFlags.get("TypeParameter");
		classFlag = tables.objectFlags.get("Class");
		reference = tables.objectFlags.get("Reference");
	}

	// a file's types: of its expressions and names in one request, then of
	// its functions' results
	public function load(sf:SourceFile) {
		if (matches == null) {
			// (64: SymbolFlags.Interface)
			final names = ["RegExpMatchArray", "RegExpExecArray", "Map", "Set"].concat(TYPED_ARRAYS);
			final found = [for (r in tsgo.batch([for (n in names) {method: "resolveName", params: {snapshot: at.snapshot, project: at.project, name: n, meaning: 64}}])) {
				final id:Dynamic = r == null ? null : r.reference != null ? r.reference.id : r.id;
				id == null ? null : Std.string(id);
			}];
			matches = [for (i in 0...2) if (found[i] != null) found[i]];
			collections = [];
			for (i in 2...4) if (found[i] != null) collections.set(found[i], names[i]);
			typedArrays = [for (i in 4...names.length) if (found[i] != null) found[i] => true];
		}
		var ids = [for (i in 1...sf.count) if (typed.contains(sf.kindAt(i))) i];
		if (ids.length > 0) {
			var result:Array<Dynamic> = tsgo.call("getTypeAtLocations", {snapshot: at.snapshot, project: at.project, locations: [for (i in ids) sf.location(i)]});
			for (j in 0...ids.length) if (result[j] != null) sf.types.set(ids[j], add(result[j]));
		}
		// (an object literal's contextual type: whose values it is, for its layout's sites, lower.Reps)
		var literals = [for (i in 1...sf.count) if (sf.kindAt(i) == KindObjectLiteralExpression) i];
		var contextual = tsgo.batch([for (i in literals) {method: "getContextualType", params: {snapshot: at.snapshot, project: at.project, location: sf.location(i)}}]);
		for (j in 0...literals.length) if (contextual[j] != null) sf.contextual.set(literals[j], add(contextual[j]));
		var functions = [for (i in 1...sf.count) if (sf.kindAt(i) == KindFunctionDeclaration || sf.kindAt(i) == KindMethodDeclaration || sf.kindAt(i) == KindGetAccessor) i];
		var signatures = tsgo.batch([for (i in functions) {method: "getSignatureFromDeclaration", params: {snapshot: at.snapshot, project: at.project, location: sf.location(i)}}]);
		var signed = [for (j in 0...functions.length) if (signatures[j] != null) j];
		var returns = tsgo.batch([for (j in signed) {method: "getReturnTypeOfSignature", params: {snapshot: at.snapshot, project: at.project, objectId: signatures[j].id}}]);
		for (k in 0...signed.length) if (returns[k] != null) sf.returns.set(functions[signed[k]], add(returns[k]));
		resolve();
	}


	function add(data:Dynamic):TsType {
		var id:Int = data.id;
		var t = byId.get(id);
		if (t == null) {
			var symbol:Dynamic = data.symbol;
			t = new TsType(id, data.flags, data.objectFlags ?? 0, symbol == null ? null : Std.string(symbol.id), data.isThisType == true);
			byId.set(id, t);
			pending.push(t);
		}
		return t;
	}

	// (the members of the unions, the elements of the arrays, found so far)
	// (each round's queries in one batch: the types they find, the next round's)
	function resolve() {
		while (pending.length > 0) {
			var round = pending, asks:Array<Null<{method:String, params:Dynamic}>> = [];
			pending = [];
			for (t in round) asks.push(
				if (t.flags & (union | intersection) != 0) {method: "getTypesOfType", params: {snapshot: at.snapshot, project: at.project, objectId: t.id}}
				else if (t.flags & typeParameter != 0 && !t.isThis) {method: "getBaseConstraintOfType", params: {snapshot: at.snapshot, project: at.project, type: t.id}}
				else if (t.flags & object != 0 && t.objectFlags & reference != 0) {method: "isArrayType", params: {snapshot: at.snapshot, project: at.project, type: t.id}}
				else null);
			var asked = [for (j in 0...round.length) if (asks[j] != null) j];
			var answers = tsgo.batch([for (j in asked) asks[j]]);
			var arrays = [];
			for (k in 0...asked.length) {
				var t = round[asked[k]], a:Dynamic = answers[k];
				if (t.flags & union != 0) t.members = [for (m in (a : Array<Dynamic>) ?? []) add(m)];
				else if (t.flags & intersection != 0) t.parts = [for (m in (a : Array<Dynamic>) ?? []) add(m)];
				else if (t.flags & typeParameter != 0) {
					if (a != null && a.id != t.id) t.constraint = add(a);
				}
				else if (a == true) arrays.push(t);
			}
			var args = tsgo.batch([for (t in arrays) {method: "getTypeArguments", params: {snapshot: at.snapshot, project: at.project, type: t.id}}]);
			for (k in 0...arrays.length) {
				var a:Array<Dynamic> = args[k];
				if (a != null && a.length == 1) arrays[k].element = add(a[0]);
			}
		}
	}

	// which object literals' types are assignable to the types their keys
	// are read through (target id → source ids): the lowering's object
	// layouts' candidates (lower.Reps), asked while tsgo is up
	final assignable:Map<Int, Map<Int, Bool>> = [];

	public function relate(files:Array<SourceFile>) {
		var literals:Map<String, Array<TsType>> = [];
		var reads:Map<Int, {t:TsType, names:Map<String, Bool>}> = [];
		for (sf in files) for (i in 1...sf.count) switch sf.kindAt(i) {
			case KindObjectLiteralExpression:
				var t = sf.types.get(i);
				if (t == null) continue;
				for (prop in sf.node(i).properties() ?? []) {
					var name = prop.name();
					if (name == null || name.kind != KindIdentifier && name.kind != KindStringLiteral) continue;
					var list = literals.get(name.text) ?? [];
					if (list.indexOf(t) < 0) list.push(t);
					literals.set(name.text, list);
				}
			case KindPropertyAccessExpression:
				var n = sf.node(i);
				var t = n.expression().tsType;
				if (t == null || n.name().kind != KindIdentifier) continue;
				for (m in t.members ?? [t]) if (m.flags & object != 0 && m.element == null) {
					var r = reads.get(m.id);
					if (r == null) reads.set(m.id, r = {t: m, names: []});
					r.names.set(n.name().text, true);
				}
			case _:
		}
		var pairs:Array<{source:Int, target:Map<Int, Bool>, id:Int}> = [];
		for (r in reads) {
			var to:Map<Int, Bool> = [];
			for (name in r.names.keys()) for (f in literals.get(name) ?? []) if (!to.exists(f.id)) {
				to.set(f.id, f.id == r.t.id);
				if (f.id != r.t.id) pairs.push({source: f.id, target: to, id: r.t.id});
			}
			assignable.set(r.t.id, to);
		}
		var answers = tsgo.batch([for (p in pairs) {method: "isTypeAssignableTo", params: {snapshot: at.snapshot, project: at.project, source: p.source, target: p.id}}]);
		for (k in 0...pairs.length) pairs[k].target.set(pairs[k].source, answers[k] == true);
	}

	// whether a literal's type (source) is assignable to a type its keys are read through
	public function assignableTo(source:Int, target:Int):Bool {
		var to = assignable.get(target);
		return to != null && to.get(source) == true;
	}

	// asks whether a type's values are functions (its call signatures), kept
	// on it for the lowering (while tsgo is up: during the check)
	public function callable(t:Null<TsType>):Bool {
		if (t == null) return false;
		if (t.isCallable != null) return t.isCallable;
		if (t.members != null) t.isCallable = t.members.length > 0 && Lambda.foreach(t.members, callable);
		else if (t.flags & object == 0) t.isCallable = false;
		else {
			var signatures:Array<Dynamic> = tsgo.call("getSignaturesOfType", {snapshot: at.snapshot, project: at.project, type: t.id, kind: 0});
			t.isCallable = signatures != null && signatures.length > 0;
		}
		return t.isCallable;
	}

	// ---- what lowering asks
	// whether every value of the type is a number
	public function isNumber(t:Null<TsType>):Bool {
		if (t == null) return false;
		if (t.members != null) return Lambda.foreach(t.members, isNumber);
		// (a branded number, number & {__brand}; T extends number)
		if (t.parts != null) return Lambda.exists(t.parts, isNumber);
		if (numberParams != null && t.flags & typeParameter != 0 && numberParams.exists(t.id)) return true;
		if (t.constraint != null) return isNumber(t.constraint);
		return t.flags & (number | numberLiteral) != 0 && t.flags & union == 0;
	}

	// whether every value of the type is a boolean
	public function isBoolean(t:Null<TsType>):Bool {
		if (t == null) return false;
		if (t.members != null) return Lambda.foreach(t.members, isBoolean);
		if (t.parts != null) return Lambda.exists(t.parts, isBoolean);
		if (t.constraint != null) return isBoolean(t.constraint);
		return t.flags & (boolean | booleanLiteral) != 0;
	}

	// whether every value of the type is a string
	public function isString(t:Null<TsType>):Bool {
		if (t == null) return false;
		if (t.members != null) return Lambda.foreach(t.members, isString);
		if (t.parts != null) return Lambda.exists(t.parts, isString);
		if (t.constraint != null) return isString(t.constraint);
		return t.flags & stringLike != 0 && t.flags & union == 0;
	}

	// the class whose instances (its subclasses' too) the type's values are, as its symbol
	public function instanceOf(t:Null<TsType>):Null<String> {
		if (t == null || t.symbol == null) return null;
		if (t.flags & object != 0 && t.objectFlags & (classFlag | reference) != 0) return t.symbol;
		if (t.flags & typeParameter != 0 && t.isThis) return t.symbol;
		return null;
	}

	// the type without null and undefined (T | null: T), where one is left
	public function present(t:Null<TsType>):Null<TsType> {
		if (t == null || t.members == null) return t;
		final rest = t.members.filter(m -> m.flags & nullish == 0);
		return rest.length == 1 ? rest[0] : t;
	}

	// whether the type is a regular expression's match (its groups read by index)
	// "Map" or "Set" where every value of the type is one (by its interface), else null
	public function collection(t:Null<TsType>):Null<String>
		return t == null || t.symbol == null || collections == null ? null : collections.get(t.symbol);

	static final TYPED_ARRAYS = ["Int8Array", "Uint8Array", "Uint8ClampedArray", "Int16Array", "Uint16Array", "Int32Array", "Uint32Array",
		"Float16Array", "Float32Array", "Float64Array"];

	// whether the type's values are a typed array's (a union's: any member's)
	public function isTypedArray(t:Null<TsType>):Bool {
		if (t == null || typedArrays == null) return false;
		if (t.symbol != null && typedArrays.exists(t.symbol)) return true;
		return t.members != null && Lambda.exists(t.members, isTypedArray);
	}

	public function isMatch(t:Null<TsType>):Bool
		return t != null && t.symbol != null && matches != null && matches.contains(t.symbol);

	// whether every value of the type is an array
	public function isArray(t:Null<TsType>):Bool return t != null && t.element != null;
}
