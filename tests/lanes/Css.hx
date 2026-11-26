package lanes;

import lanes.Tools.*;

class Css {
	public static final LANES:Array<Lane> = [
		{name: "css", about: "helder.css's property table, grammars and values against WPT's and css-parsing-tests' cases", run: css}
	];

	static function css() {
		var cp = cps(["src", "tests/css"]);
		for (check in ["CssCheck", "CssValuesCheck"]) {
			exe('bin/css/$check', cp.concat(["-main", check]));
			run(exePath('bin/css/$check', HOST), []);
		}
	}
}
