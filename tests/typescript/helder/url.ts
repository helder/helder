// URL and URLSearchParams (the WHATWG URL Standard): parsing against a
// base, each part read and set, searchParams kept with the URL's query,
// URL.parse and URL.canParse, a malformed URL a TypeError.
const u = new URL("../b/./c?x=1&y=two words#frag", "HTTPS://user:pw@Example.COM:443/a/z");
console.log(u.href, u.origin, u.host, u.pathname, u.search, u.hash, u.username);
u.searchParams.append("z", "é&=");
u.searchParams.set("x", "9");
console.log(u.search, u.searchParams.get("y"), [...u.searchParams.keys()].join(","), u.searchParams.size);
u.protocol = "http";
u.port = "8080";
u.hostname = "bücher.de";
u.hash = "";
u.search = "?q";
console.log(u.href, u.searchParams.get("q"), u.toString() === u.href, JSON.stringify({u}));
const p = new URLSearchParams({b: "2", a: "1"});
p.sort();
console.log(p.toString(), new URLSearchParams("?a=1&a=2").getAll("a").join("|"), new URLSearchParams([["k", "v"]]).has("k"));
console.log(URL.canParse("nope"), URL.canParse("x", "http://h/"), URL.parse("http://[::1]:80/")?.href, new URL("blob:https://a.org/id").origin);
try {
	new URL("http://a b/");
} catch (e) {
	console.log((e as Error).name);
}
