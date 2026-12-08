package helder.engine.dom;

import helder.tools.test.Test;

function tests() {
	test("capture, target, bubble", () -> {
		var doc = Dom.parse("<div><p><b>x</b></p></div>");
		var div = doc.body.firstElementChild, p = div.firstElementChild, b = p.firstElementChild;
		var seen = [];
		function log(name:String)
			return (e:Event) -> seen.push('$name ${e.eventPhase}');
		div.addEventListener("go", log("div capture"), true);
		div.addEventListener("go", log("div"));
		b.addEventListener("go", log("b"));
		b.addEventListener("go", log("b capture"), {capture: true});
		p.addEventListener("go", log("p"));
		b.dispatchEvent(new Event("go", {bubbles: true}));
		equals(seen, ["div capture 1", "b capture 2", "b 2", "p 3", "div 3"]);
	});
	test("no bubbles", () -> {
		var doc = Dom.parse("<p><b>x</b></p>");
		var p = doc.body.firstElementChild, b = p.firstElementChild, seen = [];
		p.addEventListener("go", e -> seen.push("p"));
		b.addEventListener("go", e -> seen.push("b"));
		b.dispatchEvent(new Event("go"));
		equals(seen, ["b"]);
	});
	test("stopPropagation and stopImmediatePropagation", () -> {
		var doc = Dom.parse("<p><b>x</b></p>");
		var p = doc.body.firstElementChild, b = p.firstElementChild, seen = [];
		b.addEventListener("go", e -> {
			seen.push("b1");
			e.stopPropagation();
		});
		b.addEventListener("go", e -> seen.push("b2"));
		p.addEventListener("go", e -> seen.push("p"));
		b.dispatchEvent(new Event("go", {bubbles: true}));
		equals(seen, ["b1", "b2"]);
		seen = [];
		var q = doc.createElement("q");
		q.addEventListener("go", e -> {
			seen.push("q1");
			e.stopImmediatePropagation();
		});
		q.addEventListener("go", e -> seen.push("q2"));
		q.dispatchEvent(new Event("go"));
		equals(seen, ["q1"]);
	});
	test("preventDefault, cancelable and passive", () -> {
		var doc = new Document(), el = doc.createElement("a");
		el.addEventListener("go", e -> e.preventDefault());
		equals(el.dispatchEvent(new Event("go")), true);
		equals(el.dispatchEvent(new Event("go", {cancelable: true})), false);
		var other = doc.createElement("a");
		other.addEventListener("go", e -> e.preventDefault(), {passive: true});
		equals(other.dispatchEvent(new Event("go", {cancelable: true})), true);
	});
	test("once, duplicates, removal", () -> {
		var doc = new Document(), el = doc.createElement("a"), n = 0;
		var f = (e:Event) -> n++;
		el.addEventListener("go", f);
		el.addEventListener("go", f);
		el.dispatchEvent(new Event("go"));
		equals(n, 1);
		el.removeEventListener("go", f);
		el.dispatchEvent(new Event("go"));
		equals(n, 1);
		el.addEventListener("go", f, {once: true});
		el.dispatchEvent(new Event("go"));
		el.dispatchEvent(new Event("go"));
		equals(n, 2);
	});
	test("target, currentTarget and the path", () -> {
		var doc = Dom.parse("<p><b>x</b></p>");
		var p = doc.body.firstElementChild, b = p.firstElementChild, got = [];
		p.addEventListener("go", e -> {
			got.push(e.target == b);
			got.push(e.currentTarget == p);
			got.push(e.composedPath().length == 5);
		});
		var e = new Event("go", {bubbles: true});
		b.dispatchEvent(e);
		equals(got, [true, true, true]);
		equals(e.currentTarget, null);
		equals(e.eventPhase, Event.NONE);
		equals(e.isTrusted, false);
	});
	test("legacy prefixed animation and transition events", () -> {
		var doc = new Document(), el = doc.createElement("div");
		var seen = [];
		el.addEventListener("webkitAnimationEnd", e -> seen.push(e.type));
		// Untrusted animationend must not trigger legacy webkitAnimationEnd listener
		el.dispatchEvent(new Event("animationend"));
		equals(seen, []);
		// Trusted animationend triggers legacy listener with rewritten type, then restores event.type
		var trusted = new Event("animationend");
		@:privateAccess trusted.isTrusted = true;
		@:privateAccess el.dispatch(trusted);
		equals(seen, ["webkitAnimationEnd"]);
		equals(trusted.type, "animationend");
		// Once an unprefixed listener exists, legacy listener is not triggered
		seen = [];
		el.addEventListener("animationend", e -> seen.push('unprefixed:${e.type}'));
		var trusted2 = new Event("animationend");
		@:privateAccess trusted2.isTrusted = true;
		@:privateAccess el.dispatch(trusted2);
		equals(seen, ["unprefixed:animationend"]);
	});
	test("AbortSignal removes listeners and ignores pre-aborted signals", () -> {
		var el = new EventTarget();
		var ac = new AbortController();
		var n = 0;
		el.addEventListener("go", _ -> n++, {signal: ac.signal});
		el.dispatchEvent(new Event("go"));
		equals(n, 1);
		ac.abort();
		el.dispatchEvent(new Event("go"));
		equals(n, 1);
		// Pre-aborted signal never registers
		el.addEventListener("go", _ -> n++, {signal: ac.signal});
		el.dispatchEvent(new Event("go"));
		equals(n, 1);
	});
	test("cancelBubble, returnValue, initEvent, and re-entrant dispatch", () -> {
		var doc = Dom.parse("<p><b>x</b></p>");
		var p = doc.body.firstElementChild, b = p.firstElementChild;
		var seen = [];
		b.addEventListener("go", e -> {
			seen.push("b");
			e.cancelBubble = true;
			e.returnValue = false;
			// initEvent while dispatching is a no-op
			e.initEvent("other");
			equals(e.type, "go");
			// Re-entrant dispatch throws InvalidStateError
			var threw = false;
			try b.dispatchEvent(e) catch (err:DOMException) threw = err.name == "InvalidStateError";
			equals(threw, true);
		});
		p.addEventListener("go", _ -> seen.push("p"));
		var ev = new Event("go", {bubbles: true, cancelable: true});
		equals(b.dispatchEvent(ev), false);
		equals(ev.defaultPrevented, true);
		equals(ev.returnValue, false);
		equals(seen, ["b"]);
		// initEvent after dispatch resets flags and type
		ev.initEvent("reset", false, false);
		equals(ev.type, "reset");
		equals(ev.defaultPrevented, false);
		equals(ev.returnValue, true);
	});
}
