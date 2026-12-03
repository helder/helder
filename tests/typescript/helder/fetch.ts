// Fetch API (Headers, Request, Response, fetch) through WebBind and the
// "fetch" group: works on both native and wasm32-wasi.
function testHeaders() {
	const h1 = new Headers({ "X-Alpha": "1", "x-beta": "2" });
	h1.append("x-alpha", "3");
	h1.append("Set-Cookie", "a=1; Path=/");
	h1.append("set-cookie", "b=2; Expires=Wed, 21 Oct 2015 07:28:00 GMT");
	console.log("h1", h1.get("X-ALPHA"), h1.has("x-beta"), h1.getSetCookie().join(" | "));
	h1.set("x-alpha", "9");
	h1.delete("x-beta");
	const pairs: string[] = [];
	h1.forEach((v, k) => pairs.push(`${k}=${v}`));
	console.log("h1-iter", [...h1.keys()].join(","), [...h1].map(([k, v]) => `${k}:${v}`).join(";"), pairs.join(";"));

	const h2 = new Headers([["B", "2"], ["a", "1"], ["A", "3"]]);
	console.log("h2", h2.get("a"), [...h2.values()].join("|"));
	const h3 = new Headers(h2);
	h2.set("a", "changed");
	console.log("h3", h3.get("a"));
	try {
		h1.set("bad header", "x");
	} catch (e) {
		console.log("h-err", (e as Error).name);
	}
}

async function testRequest() {
	const r1 = new Request("https://example.com/items");
	console.log("r1", r1.method, r1.url, r1.redirect, r1.bodyUsed);

	const r2 = new Request("https://example.com/post", {
		method: "post",
		headers: { "X-Custom": "yes" },
		body: '{"n":7,"s":"ok"}',
		redirect: "manual",
	});
	const r2c = r2.clone();
	const r2json = await r2.json() as { n: number; s: string };
	console.log("r2", r2.method, r2.redirect, r2.headers.get("x-custom"), r2.bodyUsed, r2json.n, r2json.s);
	console.log("r2c", r2c.bodyUsed, await r2c.text(), r2c.bodyUsed);
	try {
		await r2.text();
	} catch (e) {
		console.log("r2-used", (e as Error).name);
	}

	const r3 = new Request(new Request("https://example.com/bin"), {
		method: "PUT",
		body: new Uint8Array([72, 105, 33]),
	});
	const r3c = r3.clone();
	const ab = await r3.arrayBuffer();
	const u8 = new Uint8Array(ab);
	const b3 = await r3c.bytes();
	console.log("r3", r3.method, ab.byteLength, u8[0], u8[1], u8[2], b3.length, b3[2]);

	try {
		new Request("https://example.com/", { method: "GET", body: "nope" });
	} catch (e) {
		console.log("r-get-body", (e as Error).name);
	}
	try {
		new Request("https://example.com/", { method: "CONNECT" });
	} catch (e) {
		console.log("r-forbidden", (e as Error).name);
	}
}

async function testResponse() {
	const res1 = new Response("hello", {
		status: 201,
		statusText: "Created",
		headers: { "X-Res": "v" },
	});
	const res1c = res1.clone();
	console.log("res1", res1.status, res1.statusText, res1.ok, res1.type, res1.redirected, res1.headers.get("x-res"), res1.headers.get("content-type"));
	console.log("res1-body", await res1.text(), res1.bodyUsed, (await res1c.bytes()).length);

	const resJson = Response.json({ a: 1, b: "two" }, { status: 202 });
	const parsed = await resJson.json() as { a: number; b: string };
	console.log("res-json", resJson.status, resJson.headers.get("content-type"), parsed.a, parsed.b);

	const resErr = Response.error();
	console.log("res-err", resErr.type, resErr.status, resErr.ok);

	const resRedir = Response.redirect("https://example.com/next", 301);
	console.log("res-redir", resRedir.status, resRedir.headers.get("location"));

	try {
		new Response("nope", { status: 204 });
	} catch (e) {
		console.log("res-204", (e as Error).name);
	}
}

async function testFetch() {
	const f1 = await fetch("data:text/plain;charset=utf-8,hello%20fetch");
	console.log("f1", f1.status, f1.ok, f1.headers.get("content-type"), await f1.text());

	const f2 = await fetch("data:application/json;base64,eyJvayI6dHJ1ZSwidiI6NDJ9");
	const f2j = await f2.json() as { ok: boolean; v: number };
	console.log("f2", f2.status, f2.headers.get("content-type"), f2j.ok, f2j.v);

	const f3 = await fetch(new Request("data:,from-request"));
	console.log("f3", f3.status, await f3.text());

	const badP = fetch("not a valid url");
	try {
		await badP;
	} catch (e) {
		console.log("f-bad", (e as Error).name);
	}

	const ac1 = new AbortController();
	ac1.abort();
	try {
		await fetch("data:,never", { signal: ac1.signal });
	} catch (e) {
		console.log("f-abort1", (e as Error).name);
	}

	const ac2 = new AbortController();
	ac2.abort("custom-stop");
	try {
		await fetch("data:,never", { signal: ac2.signal });
	} catch (e) {
		console.log("f-abort2", e);
	}
}

async function main() {
	testHeaders();
	await testRequest();
	await testResponse();
	await testFetch();
}

main();
