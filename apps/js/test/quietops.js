// for-in, keyed reads and hasOwnProperty.call in compiled code, from direct calls and own Frames
"use strict";
const has = Object.prototype.hasOwnProperty;
function walk(props) {
  let s = "";
  for (const k in props) if (has.call(props, k)) { const v = props[k]; s += k + "=" + v + ";"; }
  return s;
}
function outer(p) { return walk(p).length; }
function del(o) {
  let s = "";
  for (const k in o) { s += k; if (k === "a") delete o.b; }
  return s;
}
const getter = { x: 1, get y() { return "g"; } };
const proxy = new Proxy({ p: 1, q: 2 }, { get(t, k) { return k === "p" ? 7 : t[k]; } });
const inherited = Object.create({ up: 5 }); inherited.own = 1;
let out = 0, str = "";
for (let i = 0; i < 3000; i++) {
  out += outer({ className: i & 1 ? "odd" : "even", id: i, title: "t" });
  if (i % 500 === 0) {
    str += walk(getter) + walk(proxy) + walk(inherited) + del({ a: 1, b: 2, c: 3 });
    const fake = { hasOwnProperty() { return true; } };
    str += walk(fake);
  }
}
console.log(out, str);
// field reads that miss or hit the prototype, then a getter put on it; regexp exec, plain and not
function refOf(p) { return p.ref; }
function tagDefaults(t) { return t.defaultProps; }
function firstMatch(re, s) { const m = re.exec(s); return m ? m.index + ":" + m[0] : "-"; }
function viaDirect(re, s, p) { return firstMatch(re, s) + refOf(p) + tagDefaults("td"); }
const plainRe = /["'&<>]/, globalRe = /a/g, stickyRe = /b/y;
let acc = "";
for (let i = 0; i < 4000; i++) {
  const p = i & 1 ? { ref: i } : { key: 1 };
  acc += viaDirect(plainRe, i % 3 ? "td" : "a<b", p).length;
  if (i === 1500) Object.defineProperty(Object.prototype, "ref", { get() { return "G"; }, configurable: true });
  if (i === 2000) String.prototype.defaultProps = "D";
  if (i === 2500) { const odd = /x/; odd.lastIndex = { valueOf() { acc += "V"; return 0; } }; acc += firstMatch(odd, "xx"); }
  if (i === 3000) acc += firstMatch(globalRe, "aaa") + firstMatch(globalRe, "aaa") + firstMatch(stickyRe, "ab") + globalRe.lastIndex;
  if (i === 3500) { const own = /q/; own.exec = () => ({ index: 9, 0: "Z" }); acc += firstMatch(own, "q"); }
}
delete Object.prototype.ref; delete String.prototype.defaultProps;
console.log(acc.length, acc.slice(-200));
