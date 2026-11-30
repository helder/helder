package lanes;

import lanes.Tools.*;

using StringTools;

class Text {
	public static final LANES:Array<Lane> = [
		{name: "text", about: "helder.text's rasterizer and layout on Eval", run: text},
		{name: "system-text", about: "helder.text on the platform's own text stack", run: systemText},
		{name: "text-quality", about: "helder.text's engine against Core Text's sheets", run: textQuality},
		{name: "syntax", about: "helder.syntax reading every source file back byte for byte", run: syntaxLane}
	];

	static function text() {
		mkdirs("bin");
		// (the faces its checks name on every machine, none of the system's: DejaVu 2.37, as CI's fonts-dejavu-core)
		run(NODE, ["tests/dejavu.mjs"]);
		Sys.putEnv("HELDER_FONT_DIRS", sys.FileSystem.fullPath("bin/fonts/dejavu-2.37"));
		interp(cps(["src", "tests/text", "tests/gfx"]), "TextCheck", BLESS ? ["--bless"] : []);
		Sys.putEnv("HELDER_FONT_DIRS", "");
	}

	// (Windows and macOS; a Windows target from Linux under Wine; macOS: a HEIC made by sips)
	static function systemText() {
		native('bin/text/$GFX_TARGET/SystemTextCheck', cps(["src", "tests/text"]).concat(["-main", "SystemTextCheck"]), GFX_TARGET);
		var exe = exePath('bin/text/$GFX_TARGET/SystemTextCheck', GFX_TARGET), env = ["HELDER_TEXT_ENGINE" => "system"];
		if (GFX_TARGET.startsWith("windows-") && !HOST.startsWith("windows-")) {
			env.set("HELDER_UNDER_WINE", "1");
			run("wine", [exe], env);
		} else run(exe, [], env);
		// (on a Mac: CoreText's sheets for the text-quality lane, bin/text/coretext: tests/text/coretext/sheets is a copy)
		if (GFX_TARGET.startsWith("macos-") && HOST.startsWith("macos-")) {
			native('bin/text/$GFX_TARGET/TextQualityCheck', cps(["src", "tests/text"]).concat(["-main", "TextQualityCheck"]), GFX_TARGET);
			run(exePath('bin/text/$GFX_TARGET/TextQualityCheck', GFX_TARGET), ["reference", "bin/text/coretext"]);
		}
	}

	// (the references: tests/text/coretext/sheets, CoreText's, drawn by the system-text lane on a Mac)
	static function textQuality() {
		native("bin/text-quality/TextQualityCheck", cps(["src", "tests/text"]).concat(["-main", "TextQualityCheck"]), HOST);
		run(exePath("bin/text-quality/TextQualityCheck", HOST), ["compare", "tests/text/coretext/sheets", "bin/text-quality"]);
	}

	static function syntaxLane() {
		var cp = cps(["src", "tests/syntax"]);
		interp(cp, "Check");
		exe("bin/syntax/Check", cp.concat(["-main", "Check"]));
		run(exePath("bin/syntax/Check", HOST), []);
	}
}
