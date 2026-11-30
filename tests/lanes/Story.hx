package lanes;

import lanes.Tools.*;

using StringTools;

class Story {
	public static final LANES:Array<Lane> = [
		{name: "story-shared", about: "helder.story's native preview host end to end", run: storyShared},
		{name: "compiler-web", about: "helder's toolchain as wasm in a worker", run: compilerWeb}
	];

	static function storyShared() {
		var b = 'bin/story-shared/$GFX_TARGET', cp = cps(["src", "tests/story/host"]);
		native('$b/SmokeHost', cp.concat(["-main", "SmokeHost", "-D", "hxmc.dev", "-D", "helder.headless"]), GFX_TARGET);
		native('$b/SmokeStudio', cp.concat(["-main", "SmokeStudio"]), GFX_TARGET);
		var require = GFX_TARGET == HOST && (HOST.startsWith("macos-") || HOST.startsWith("windows-"));
		var args = [exePath('$b/SmokeHost', GFX_TARGET)].concat(require ? ["--require"] : []);
		if (GFX_TARGET.startsWith("windows-") && !HOST.startsWith("windows-")) run("wine", [exePath('$b/SmokeStudio', GFX_TARGET)].concat(args)) else
			run(exePath('$b/SmokeStudio', GFX_TARGET), args);
	}

	static function compilerWeb() {
		run(NODE, ["src/helder/compiler/web/build.mjs", "bin/compiler-web"]);
		run(NODE, ["tests/compiler-web/node.mjs", "bin/compiler-web"]);
		run(NODE, ["tests/compiler-web/browser.mjs", "bin/compiler-web"]);
	}
}
