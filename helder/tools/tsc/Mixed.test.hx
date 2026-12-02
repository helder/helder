package helder.tools.tsc;

import helder.tools.test.Test;

function tests() {
	// (WASI has no /tmp: the folder these need is the host's alone)
	#if !(hxmc.target == "wasm32-wasi")
	// (the compiler's helder: a home of its own (a package.json naming its root, as helder's checkout has), its
	// root holding helder/core/math; not a folder alone, whose home Roots looks for above it: a package.json there, a CI
	// machine's /tmp's, made it another's)
	var home = haxe.io.Path.normalize((Sys.getEnv("TMPDIR") ?? "/tmp") + "/helder-mixed-" + Std.random(1000000));
	var src = '$home/src';
	sys.FileSystem.createDirectory('$src/helder/math');
	sys.io.File.saveContent('$home/package.json', '{"haxe": {"classPath": ["src"]}}');
	describe("Mixed", () -> {
		test("another checkout's helder/core/math: named", () -> {
			equals(Mixed.of(["/p/app.tsx", "/old/src/helder/math/index.ts"], src), "/old/src");
			equals(Mixed.explain("TSHX004: helder/core/math's Vec3 is not in the program", ["/old/src/helder/math/index.ts"], src).indexOf("two helder sources mixed") > 0, true);
		});
		test("the compiler's own, or no helder: none", () -> {
			equals(Mixed.of(['$src/helder/math/index.ts', "/p/helder/app.tsx"], src), null);
			equals(Mixed.explain("TSHX001: x", ["/old/src/helder/math/index.ts"], src), "TSHX001: x");
		});
	});
	afterAll(() -> {
		sys.FileSystem.deleteDirectory('$src/helder/math');
		sys.FileSystem.deleteDirectory('$src/helder');
		sys.FileSystem.deleteDirectory(src);
		sys.FileSystem.deleteFile('$home/package.json');
		sys.FileSystem.deleteDirectory(home);
	});
	#end
}
