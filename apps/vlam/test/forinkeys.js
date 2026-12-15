// for-in over objects, its key used as an element key; typeof of either kind; == null and != null of references;
// a call's result of the other kind than it was, the value it bails with (a reference) the one the code resumes with
{
const has = Object.prototype.hasOwnProperty;
function attrs(out, props) {
  let children = null, html = null;
  for (var k in props)
    if (has.call(props, k)) {
      var v = props[k];
      if (v != null)
        switch (k) {
          case "children": children = v; break;
          case "html": html = v; break;
          default: out.push(k + "=" + v);
        }
    }
  return typeof children === "string" ? children.length : html == null ? -1 : 1;
}
let s = 0;
for (let i = 0; i < 6000; i++) {
  const out = [];
  const p = i % 5 == 0 ? {className: "a", id: i, children: "xy"} : i % 5 == 1 ? {html: {}, title: null} : {className: i & 1 ? "odd" : "even", children: undefined};
  s += attrs(out, p) + out.length + out.join("").length;
}
console.log(s);
}
{
function kind(v) { return typeof v; }
function leaf(x) { return x > 3 ? "s" : x * 1.5; }
function useLeaf(x) { const r = leaf(x); return typeof r === "string" ? 1 : r; }
function cat(a, b) { const r = a + b; return typeof r === "string" ? r.length : r; }
let s = 0, t = "";
for (let i = 0; i < 20000; i++) {
  s += useLeaf(i & 7) + cat(i & 3 ? 1.5 : "q", i & 1 ? 2 : "z");
  if ((i & 1023) == 0) t += kind(i) + kind("") + kind(null) + kind(undefined) + kind({}) + kind(kind);
}
console.log(s, t.length);
}
