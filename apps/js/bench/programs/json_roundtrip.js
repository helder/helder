// A hand-written JSON serializer and recursive-descent parser, round-tripping
// generated documents (nested objects, arrays, strings with escapes, numbers,
// booleans, null), checked with a deep-equality walk and against JSON.stringify.
var SCALE = 300; // documents

var seed = 99991;
function rnd(n) { seed = (Math.imul(seed, 1103515245) + 12345) >>> 0; return (seed >>> 8) % n; }

var KEYS = ["id", "name", "tags", "value", "items", "meta", "enabled", "owner", "score", "path", "note"];
var WORDS = ["alpha", "beta", "gamma", "delta", "quote\"d", "back\\slash", "new\nline", "tab\there", "unicode-é", "ctl\u0001"];

function genValue(depth) {
  var r = rnd(depth > 3 ? 6 : 9);
  switch (r) {
    case 0: return null;
    case 1: return rnd(2) === 0;
    case 2: return rnd(100000) - 50000;
    case 3: return (rnd(2000000) - 1000000) / 64;
    case 4: case 5: return WORDS[rnd(WORDS.length)] + rnd(100);
    case 6: case 7: {
      var arr = [], n = rnd(6);
      for (var i = 0; i < n; i++) arr.push(genValue(depth + 1));
      return arr;
    }
    default: {
      var obj = {}, m = 1 + rnd(5);
      for (var j = 0; j < m; j++) obj[KEYS[rnd(KEYS.length)] + (j > 2 ? j : "")] = genValue(depth + 1);
      return obj;
    }
  }
}

function hex4(n) {
  var s = n.toString(16);
  while (s.length < 4) s = "0" + s;
  return s;
}

function quote(str) {
  var out = "\"";
  var last = 0;
  for (var i = 0; i < str.length; i++) {
    var c = str.charCodeAt(i), esc = null;
    switch (c) {
      case 34: esc = "\\\""; break;
      case 92: esc = "\\\\"; break;
      case 10: esc = "\\n"; break;
      case 13: esc = "\\r"; break;
      case 9: esc = "\\t"; break;
      case 8: esc = "\\b"; break;
      case 12: esc = "\\f"; break;
      default: if (c < 32) esc = "\\u" + hex4(c);
    }
    if (esc !== null) { out += str.substring(last, i) + esc; last = i + 1; }
  }
  return out + str.substring(last) + "\"";
}

function serialize(v) {
  if (v === null) return "null";
  switch (typeof v) {
    case "boolean": return v ? "true" : "false";
    case "number": return isFinite(v) ? String(v) : "null";
    case "string": return quote(v);
    case "object":
      if (Array.isArray(v)) {
        var parts = [];
        for (var i = 0; i < v.length; i++) parts.push(serialize(v[i]));
        return "[" + parts.join(",") + "]";
      }
      var fields = [];
      for (var k in v) {
        if (Object.prototype.hasOwnProperty.call(v, k)) fields.push(quote(k) + ":" + serialize(v[k]));
      }
      return "{" + fields.join(",") + "}";
  }
  throw new TypeError("cannot serialize " + typeof v);
}

function ParseError(msg, pos) { this.message = msg + " at " + pos; this.pos = pos; }

function Parser(text) { this.s = text; this.i = 0; }
Parser.prototype.ws = function () {
  var s = this.s;
  while (this.i < s.length) {
    var c = s.charCodeAt(this.i);
    if (c === 32 || c === 9 || c === 10 || c === 13) this.i++; else break;
  }
};
Parser.prototype.value = function () {
  this.ws();
  var c = this.s.charCodeAt(this.i);
  if (c === 123) return this.object();
  if (c === 91) return this.array();
  if (c === 34) return this.string();
  if (c === 45 || (c >= 48 && c <= 57)) return this.number();
  if (this.s.substr(this.i, 4) === "true") { this.i += 4; return true; }
  if (this.s.substr(this.i, 5) === "false") { this.i += 5; return false; }
  if (this.s.substr(this.i, 4) === "null") { this.i += 4; return null; }
  throw new ParseError("unexpected character", this.i);
};
Parser.prototype.object = function () {
  var obj = {};
  this.i++; this.ws();
  if (this.s.charCodeAt(this.i) === 125) { this.i++; return obj; }
  for (;;) {
    this.ws();
    if (this.s.charCodeAt(this.i) !== 34) throw new ParseError("expected key", this.i);
    var k = this.string();
    this.ws();
    if (this.s.charCodeAt(this.i) !== 58) throw new ParseError("expected ':'", this.i);
    this.i++;
    obj[k] = this.value();
    this.ws();
    var c = this.s.charCodeAt(this.i++);
    if (c === 125) return obj;
    if (c !== 44) throw new ParseError("expected ',' or '}'", this.i - 1);
  }
};
Parser.prototype.array = function () {
  var arr = [];
  this.i++; this.ws();
  if (this.s.charCodeAt(this.i) === 93) { this.i++; return arr; }
  for (;;) {
    arr.push(this.value());
    this.ws();
    var c = this.s.charCodeAt(this.i++);
    if (c === 93) return arr;
    if (c !== 44) throw new ParseError("expected ',' or ']'", this.i - 1);
  }
};
Parser.prototype.string = function () {
  var s = this.s, out = "";
  var start = ++this.i;
  for (;;) {
    if (this.i >= s.length) throw new ParseError("unterminated string", start);
    var c = s.charCodeAt(this.i);
    if (c === 34) { out += s.substring(start, this.i); this.i++; return out; }
    if (c === 92) {
      out += s.substring(start, this.i);
      var e = s.charAt(this.i + 1);
      this.i += 2;
      switch (e) {
        case "n": out += "\n"; break;
        case "t": out += "\t"; break;
        case "r": out += "\r"; break;
        case "b": out += "\b"; break;
        case "f": out += "\f"; break;
        case "u": out += String.fromCharCode(parseInt(s.substring(this.i, this.i + 4), 16)); this.i += 4; break;
        default: out += e;
      }
      start = this.i;
    } else this.i++;
  }
};
Parser.prototype.number = function () {
  var start = this.i, s = this.s;
  if (s.charCodeAt(this.i) === 45) this.i++;
  while (this.i < s.length) {
    var c = s.charCodeAt(this.i);
    if ((c >= 48 && c <= 57) || c === 46 || c === 101 || c === 69 || c === 43 || c === 45) this.i++; else break;
  }
  return Number(s.substring(start, this.i));
};

function parse(text) {
  var p = new Parser(text);
  var v = p.value();
  p.ws();
  if (p.i !== text.length) throw new ParseError("trailing data", p.i);
  return v;
}

function deepEqual(a, b) {
  if (a === b) return true;
  if (typeof a !== "object" || typeof b !== "object" || a === null || b === null) return false;
  if (Array.isArray(a) !== Array.isArray(b)) return false;
  var ka = Object.keys(a), kb = Object.keys(b);
  if (ka.length !== kb.length) return false;
  for (var i = 0; i < ka.length; i++) {
    if (ka[i] !== kb[i] || !deepEqual(a[ka[i]], b[kb[i]])) return false;
  }
  return true;
}

function main() {
  var bytes = 0, equal = 0, sameAsBuiltin = 0, hash = 0;
  for (var d = 0; d < SCALE; d++) {
    var doc = { version: d, body: genValue(0), list: [genValue(1), genValue(1), genValue(2)] };
    var text = serialize(doc);
    bytes += text.length;
    if (text === JSON.stringify(doc)) sameAsBuiltin++;
    var back = parse(text);
    if (deepEqual(doc, back)) equal++;
    var again = serialize(back);
    for (var i = 0; i < again.length; i += 3) hash = (Math.imul(hash, 31) + again.charCodeAt(i)) | 0;
  }
  var errors = [];
  ["{\"a\":1,}", "[1 2]", "\"open", "{\"k\" 1}", "tru", "[1]x"].forEach(function (bad) {
    try { parse(bad); errors.push("ok"); } catch (e) { errors.push(e instanceof ParseError ? e.pos : "?"); }
  });
  return "docs=" + SCALE + " bytes=" + bytes + " equal=" + equal + " builtin=" + sameAsBuiltin + " errs=" + errors.join(",") + " hash=" + (hash >>> 0);
}

console.log(main());
