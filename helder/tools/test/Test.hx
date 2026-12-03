package helder.tools.test;

import haxe.PosInfos;
import haxe.coro.Coroutine;
import helder.tools.test.Property;
import helder.tools.test.Runner;

// helder.tools.test's API, module-level functions (`import helder.tools.test.Test;`):
// registering tests and hooks, and assertions located by their caller's
// position. No macros. A body is a plain function, or async(coroutine)
// for one on helder.core.async's loop, with a timeout.
//
//   function tests() {
//     describe("math", () -> {
//       test("adds", () -> equals(1 + 1, 2));
//       test("waits", async(() -> { Async.delay(0.01); assert(true); })).timeout(1);
//     });
//   }

function test(name:String, body:Body):Entry
	return Runner.test(name, body);

// a test that takes seconds (a soak, a long document, an allocation
// budget): run when HELDER_SLOW=1 (CI's test and fuzz lanes), else skipped,
// so that a local run keeps to the fast ones
function slow(name:String, body:Body):Entry
	return Runner.test(name, body).slow();

// a coroutine as a body (helder.core.async linked only where one is)
extern inline function async(body:Coroutine<() -> Void>):Body
	return AsyncBody.of(body);

// a group: body registers its tests, hooks and groups (at once)
function describe(name:String, body:() -> Void):Entry
	return Runner.describe(name, body);

// before each test of this group (or file) and its groups, outer ones first
function beforeEach(body:Body)
	Runner.hook(0, body);

// after each test, inner ones first, also after a failure
function afterEach(body:Body)
	Runner.hook(1, body);

// once before the group's first test (a failure leaves its tests out)
function beforeAll(body:Body)
	Runner.hook(2, body);

// once after its last
function afterAll(body:Body)
	Runner.hook(3, body);

// --- properties: body run on values of gen (helder.tools.test.Gen), each
// case's failures its assertions' (or what it threw); the first failing
// case shrunk and reported smallest, with its seed and choices to replay

// body holds for gen's values (100 cases, else options.cases)
function property<T>(gen:Gen<T>, body:T->Void, ?options:PropertyOptions, ?pos:PosInfos)
	Property.check(gen, body, null, options, pos);

// steps of m drawn and run on its system, its check holding after each
function stateful<S>(m:Machine<S>, ?options:PropertyOptions, ?pos:PosInfos)
	Property.stateful(m, options, pos);

// the case left out when cond is false (rejected, not failed)
function assume(cond:Bool)
	if (!cond) throw Property.control = new helder.tools.test.Choices.Rejected();

// --- assertions: a failure is recorded and the test goes on, except for
// require and fail, which stop it

function assert(cond:Bool, ?msg:String, ?pos:PosInfos) {
	Runner.check();
	if (!cond) Runner.failure(msg ?? "assertion failed", pos);
}

// deeply equal (Equal: arrays, maps, structures, instances, enums, Bytes)
function equals<T>(actual:T, expected:T, ?msg:String, ?pos:PosInfos) {
	Runner.check();
	var at = Equal.diff(actual, expected);
	if (at == null) return;
	var lines = [msg ?? "not equal", '  expected: ${Equal.show(expected)}', '  actual:   ${Equal.show(actual)}'];
	if (at != "") lines.push('  (differing at $at)');
	Runner.failure(lines.join("\n"), pos);
}

function notEquals<T>(actual:T, expected:T, ?msg:String, ?pos:PosInfos) {
	Runner.check();
	if (Equal.diff(actual, expected) == null) Runner.failure((msg ?? "equal, expected a difference") + '\n  both: ${Equal.show(actual)}', pos);
}

// |actual - expected| <= epsilon
function approx(actual:Float, expected:Float, epsilon = 1e-6, ?msg:String, ?pos:PosInfos) {
	Runner.check();
	if (!(Math.abs(actual - expected) <= epsilon))
		Runner.failure('${msg ?? "not within " + epsilon}\n  expected: $expected\n  actual:   $actual', pos);
}

// the error f throws (as thrown: an exception, or a value); a failure if none
function throws(f:() -> Void, ?msg:String, ?pos:PosInfos):Dynamic {
	Runner.check();
	try {
		f();
	} catch (e:Stop) {
		throw e;
	} catch (e:Dynamic) {
		return e;
	}
	Runner.failure(msg ?? "nothing thrown", pos);
	return null;
}

// the same for a coroutine
@:coroutine function throwsAsync(f:Coroutine<() -> Void>, ?msg:String, ?pos:PosInfos):Dynamic {
	Runner.check();
	try {
		f();
	} catch (e:Stop) {
		throw e;
	} catch (e:Dynamic) {
		return e;
	}
	Runner.failure(msg ?? "nothing thrown", pos);
	return null;
}

// v, not null; null stops the test
function require<T>(v:Null<T>, ?msg:String, ?pos:PosInfos):T {
	Runner.check();
	if (v == null) {
		Runner.failure(msg ?? "required a value, got null", pos);
		throw new Stop("required");
	}
	return v;
}

// a failure, the test stopped
function fail(msg:String, ?pos:PosInfos):Dynamic {
	Runner.failure(msg, pos);
	throw new Stop(msg);
}

// value (a String, or shown as a literal) against the snapshot of this
// name in the test file's `.snap` (Foo.test.hx's Foo.test.snap): written
// when missing, rewritten by `helder test -u`
extern inline function snapshot(name:String, value:Dynamic, ?pos:PosInfos)
	Snapshots.check(name, value is String ? value : Equal.show(value), pos);
