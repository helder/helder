package helder.engine.ui;

#if !macro
import helder.tools.test.Test;

// What a sheet compiled for a closed world links of the engine.
function tests() {
	describe("CompiledSheet", () -> {
		test("a closed world links clip-path and masks where a sheet has one", () -> {
			equals(kinds("a { clip-path: circle(1px) }"), "masks");
			equals(kinds("a { clip-path: rect(0 1px 1px 0) }"), "masks,calc");
			equals(kinds("a { -webkit-mask: linear-gradient(red, blue) }"), "masks");
			equals(kinds("a { clip-path: none; mask: none; background: linear-gradient(red, blue) }"), "");
		});
	});
}
#end

private macro function kinds(css:String)
	return macro $v{CompiledSheet.compile(helder.engine.css.CssSheet.parse(css, Author)).kinds.join(",")};
