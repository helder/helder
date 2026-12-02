package lanes;

import lanes.Tools.*;

class Dom {
	public static final LANES:Array<Lane> = [
		{name: "dom", about: "helder.engine.dom against html5lib's and WPT's parser tests, parse5 and expat", run: dom},
		{name: "dom-api", about: "the DOM's API as a script sees it against WPT's dom/, uievents/ and pointerevents/ testharness.js tests, natively through helder's TypeScript frontend (tests/dom-api: manifest.json the gate; args: parts of paths)", run: () -> run(NODE, ["tests/dom-api/run.mjs"].concat(Css.laneArgs))}
	];

	// (natively: the conformance check, each generated document's tree against
	// parse5's, then the XML parser's trees against expat's)
	static function dom() {
		var cp = cps(["src", "tests/dom"]);
		exe("bin/dom/DomConformanceCheck", cp.concat(["-main", "DomConformanceCheck"]));
		run(exePath("bin/dom/DomConformanceCheck", HOST), []);
		exe("bin/dom/DomDump", cp.concat(["-main", "DomDump"]));
		run(NODE, ["tests/dom/parse5.mjs", exePath("bin/dom/DomDump", HOST)]);
		exe("bin/dom/XmlCheck", cp.concat(["-main", "XmlCheck"]));
		run(exePath("bin/dom/XmlCheck", HOST), []);
	}
}
