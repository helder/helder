// Tokenizer + recursive-descent parser + tree-walking evaluator for a small
// arithmetic language with variables, function calls and conditionals.
var SCALE = 400;

var seed = 12345;
function rand() {
  seed = (Math.imul(seed, 1103515245) + 12345) >>> 0;
  return seed / 4294967296;
}
function randInt(n) { return Math.floor(rand() * n); }

// ---- Tokenizer ----
var T_NUM = 1, T_IDENT = 2, T_OP = 3, T_LPAREN = 4, T_RPAREN = 5, T_COMMA = 6, T_EOF = 7;

function Token(type, value, pos) {
  this.type = type;
  this.value = value;
  this.pos = pos;
}

function isDigit(c) { return c >= 48 && c <= 57; }
function isAlpha(c) { return (c >= 97 && c <= 122) || (c >= 65 && c <= 90) || c === 95; }

function tokenize(src) {
  var tokens = [];
  var i = 0, n = src.length;
  while (i < n) {
    var c = src.charCodeAt(i);
    if (c === 32 || c === 10 || c === 9) { i++; continue; }
    if (isDigit(c)) {
      var start = i;
      while (i < n && (isDigit(src.charCodeAt(i)) || src.charCodeAt(i) === 46)) i++;
      tokens.push(new Token(T_NUM, parseFloat(src.substring(start, i)), start));
    } else if (isAlpha(c)) {
      var s = i;
      while (i < n && (isAlpha(src.charCodeAt(i)) || isDigit(src.charCodeAt(i)))) i++;
      tokens.push(new Token(T_IDENT, src.substring(s, i), s));
    } else if (c === 40) { tokens.push(new Token(T_LPAREN, "(", i)); i++; }
    else if (c === 41) { tokens.push(new Token(T_RPAREN, ")", i)); i++; }
    else if (c === 44) { tokens.push(new Token(T_COMMA, ",", i)); i++; }
    else {
      var two = src.substring(i, i + 2);
      if (two === "<=" || two === ">=" || two === "==" || two === "!=") {
        tokens.push(new Token(T_OP, two, i)); i += 2;
      } else if ("+-*/%<>?:".indexOf(src[i]) >= 0) {
        tokens.push(new Token(T_OP, src[i], i)); i++;
      } else {
        throw new Error("unexpected character '" + src[i] + "' at " + i);
      }
    }
  }
  tokens.push(new Token(T_EOF, null, n));
  return tokens;
}

// ---- AST nodes ----
function Num(v) { this.v = v; }
Num.prototype.eval = function (env) { return this.v; };
function Var(name) { this.name = name; }
Var.prototype.eval = function (env) {
  var v = env[this.name];
  if (v === undefined) throw new Error("unbound " + this.name);
  return v;
};
function Bin(op, l, r) { this.op = op; this.l = l; this.r = r; }
Bin.prototype.eval = function (env) {
  var a = this.l.eval(env), b = this.r.eval(env);
  switch (this.op) {
    case "+": return a + b;
    case "-": return a - b;
    case "*": return a * b;
    case "/": if (b === 0) throw new Error("division by zero"); return a / b;
    case "%": return b === 0 ? 0 : a % b;
    case "<": return a < b ? 1 : 0;
    case ">": return a > b ? 1 : 0;
    case "<=": return a <= b ? 1 : 0;
    case ">=": return a >= b ? 1 : 0;
    case "==": return a === b ? 1 : 0;
    case "!=": return a !== b ? 1 : 0;
  }
  throw new Error("bad op " + this.op);
};
function Neg(e) { this.e = e; }
Neg.prototype.eval = function (env) { return -this.e.eval(env); };
function Cond(c, t, f) { this.c = c; this.t = t; this.f = f; }
Cond.prototype.eval = function (env) { return this.c.eval(env) !== 0 ? this.t.eval(env) : this.f.eval(env); };
function Call(name, args) { this.name = name; this.args = args; }
Call.prototype.eval = function (env) {
  var fn = BUILTINS[this.name];
  if (!fn) throw new Error("unknown function " + this.name);
  var vals = [];
  for (var i = 0; i < this.args.length; i++) vals.push(this.args[i].eval(env));
  return fn.apply(null, vals);
};

var BUILTINS = {
  min: function (a, b) { return a < b ? a : b; },
  max: function (a, b) { return a > b ? a : b; },
  abs: function (a) { return a < 0 ? -a : a; },
  sqrt: function (a) { return Math.sqrt(a < 0 ? -a : a); },
  floor: Math.floor,
  clamp: function (x, lo, hi) { return x < lo ? lo : x > hi ? hi : x; }
};

// ---- Parser ----
var PREC = { "==": 1, "!=": 1, "<": 2, ">": 2, "<=": 2, ">=": 2, "+": 3, "-": 3, "*": 4, "/": 4, "%": 4 };

function Parser(tokens) { this.toks = tokens; this.pos = 0; }
Parser.prototype.peek = function () { return this.toks[this.pos]; };
Parser.prototype.next = function () { return this.toks[this.pos++]; };
Parser.prototype.expect = function (type) {
  var t = this.next();
  if (t.type !== type) throw new Error("expected " + type + " got " + t.type + " at " + t.pos);
  return t;
};
Parser.prototype.parseExpr = function () {
  var c = this.parseBinary(0);
  var t = this.peek();
  if (t.type === T_OP && t.value === "?") {
    this.next();
    var a = this.parseExpr();
    var colon = this.next();
    if (colon.value !== ":") throw new Error("expected : at " + colon.pos);
    var b = this.parseExpr();
    return new Cond(c, a, b);
  }
  return c;
};
Parser.prototype.parseBinary = function (minPrec) {
  var left = this.parseUnary();
  for (;;) {
    var t = this.peek();
    if (t.type !== T_OP) break;
    var p = PREC[t.value];
    if (p === undefined || p <= minPrec) break;
    this.next();
    var right = this.parseBinary(p);
    left = new Bin(t.value, left, right);
  }
  return left;
};
Parser.prototype.parseUnary = function () {
  var t = this.peek();
  if (t.type === T_OP && t.value === "-") { this.next(); return new Neg(this.parseUnary()); }
  return this.parsePrimary();
};
Parser.prototype.parsePrimary = function () {
  var t = this.next();
  switch (t.type) {
    case T_NUM: return new Num(t.value);
    case T_IDENT:
      if (this.peek().type === T_LPAREN) {
        this.next();
        var args = [];
        if (this.peek().type !== T_RPAREN) {
          args.push(this.parseExpr());
          while (this.peek().type === T_COMMA) { this.next(); args.push(this.parseExpr()); }
        }
        this.expect(T_RPAREN);
        return new Call(t.value, args);
      }
      return new Var(t.value);
    case T_LPAREN:
      var e = this.parseExpr();
      this.expect(T_RPAREN);
      return e;
  }
  throw new Error("unexpected token at " + t.pos);
};

// ---- Random source generation ----
var VARS = ["x", "y", "z", "rate", "count"];
var OPS = ["+", "-", "*", "/", "%", "<", ">", "<=", ">=", "==", "!="];
function genExpr(depth) {
  var r = randInt(10);
  if (depth <= 0 || r < 2) {
    return randInt(2) === 0 ? String(randInt(100)) : VARS[randInt(VARS.length)];
  }
  if (r < 6) return "(" + genExpr(depth - 1) + " " + OPS[randInt(OPS.length)] + " " + genExpr(depth - 1) + ")";
  if (r === 6) return "-" + genExpr(depth - 1);
  if (r === 7) return genExpr(depth - 1) + " ? " + genExpr(depth - 1) + " : " + genExpr(depth - 1);
  var fns = ["min", "max", "abs", "sqrt", "floor", "clamp"];
  var f = fns[randInt(fns.length)];
  if (f === "abs" || f === "sqrt" || f === "floor") return f + "(" + genExpr(depth - 1) + ")";
  if (f === "clamp") return "clamp(" + genExpr(depth - 1) + ", 0, 50)";
  return f + "(" + genExpr(depth - 1) + ", " + genExpr(depth - 1) + ")";
}

function main() {
  var sources = [];
  for (var i = 0; i < SCALE; i++) sources.push(genExpr(6));
  // A few deliberately broken sources to exercise error paths.
  sources.push("1 + * 2", "foo(1", "3 $ 4", "nope(2)");

  var checksum = 0, errors = 0, tokCount = 0;
  var envs = [];
  for (var k = 0; k < 20; k++) envs.push({ x: k, y: k * 1.5 - 7, z: 13 - k, rate: 0.25 * k, count: k * k });

  for (var s = 0; s < sources.length; s++) {
    var ast;
    try {
      var toks = tokenize(sources[s]);
      tokCount += toks.length;
      var p = new Parser(toks);
      ast = p.parseExpr();
      if (p.peek().type !== T_EOF) throw new Error("trailing input");
    } catch (e) {
      errors++;
      continue;
    }
    for (var rep = 0; rep < 10; rep++) {
      for (var j = 0; j < envs.length; j++) {
        try {
          var v = ast.eval(envs[j]);
          if (v === v && v !== Infinity && v !== -Infinity) checksum = (checksum + Math.floor(v * 1000) % 1000003) % 1000000007;
        } catch (e2) {
          errors++;
        }
      }
    }
  }
  return "tokens=" + tokCount + " errors=" + errors + " checksum=" + checksum;
}

console.log(main());
