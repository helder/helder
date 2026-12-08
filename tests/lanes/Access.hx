package lanes;

import lanes.Tools.*;

class Access {
	public static final LANES:Array<Lane> = [
		{name: "aria", about: "the accessibility tree's roles and names (helder.engine.ui.access.HtmlAccess) against WPT's accname/, wai-aria/ and html-aam/ (aria-manifest.json; BLESS=1 takes it)", run: aria}
	];

	static function aria() {
		if (!sys.FileSystem.exists("bin/wpt/accname")) run(NODE, ["tests/css/import-wpt.mjs", "--checkout"]);
		exe("bin/access/AriaCheck", cps(["src", "tests/access"]).concat(["-main", "AriaCheck"]));
		run(exePath("bin/access/AriaCheck", HOST), ["bin/wpt"].concat(BLESS ? ["--bless"] : []));
	}
}
