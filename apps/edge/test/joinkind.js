// A join's operand stack slot a reference one way and a number another: a
// switch's discriminant over a destructuring default, a ternary's arms, and
// a call's result dropped at a join.
function tag(type, props) {
  let out = 0;
  switch (type) {
    case "div": case "span":
      out = 1;
      break;
    case "link": {
      const {rel, href} = props ?? {rel: "x", href: 2};
      out = (rel === "stylesheet" ? 10 : 20) + (typeof href === "number" ? href : href.length);
      break;
    }
    case "meta":
      out = (props ? props.n : 0) + 3;
      break;
    default:
      out = type.length;
  }
  return out;
}

function mix(i, o) {
  const v = i % 3 === 0 ? i : i % 3 === 1 ? "s" + i : o;
  return typeof v === "number" ? v + 1 : typeof v === "string" ? v.length : v.k;
}

function push(t, name, value) {
  typeof value !== "function" && typeof value !== "boolean" && t.push(name, String(value));
}

const tags = ["div", "span", "link", "meta", "p", "section"];
let s = 0, t = [];
for (let i = 0; i < 30000; i++) {
  const ty = tags[i % tags.length];
  s += tag(ty, i % 5 === 0 ? undefined : ty === "link" ? {rel: i % 2 ? "stylesheet" : "icon", href: "abc"} : {n: i % 7});
  s += mix(i, {k: 5});
  push(t, "a", i % 4 ? i : true);
  if (t.length > 1000) t = [];
}
console.log(s, t.length);
