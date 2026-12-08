package helder.engine.ui.flow;

import haxe.ds.ObjectMap;
import helder.engine.ui.box.Box;
import helder.engine.ui.flow.Fragmentation.Resume;

// Where layout resumes in the next fragmentainer (LayoutNG's break
// token): each box on the way from the root to the break and where it
// goes on, at a child or a line. Boxes, never fragments: a fragmentainer's
// fragments can be painted and dropped, the token kept.
class BreakToken {
	// (a Resume's line past its box's content: only its height left)
	public static inline var PAST = -2;
	// (a Resume's line where its parallel flows were broken, each at its own break)
	public static inline var SPLIT = -3;
	// (a Resume's line in a monolithic box past the fragmentainer's end: laid out whole again, shifted up by what the
	// ones before took of it, its overflow continuing)
	public static inline var MONO = -4;
	// (a Resume's line in its lines: the one at its from past the fragmentainer's end, monolithic: laid out again
	// shifted up by its shift, its overflow continuing, the lines after it below)
	public static inline var LINE = -5;

	public final resumes:ObjectMap<Box, Resume>;
	// a forced break's page side ("left", "right": the next page is that side, a blank one between if not)
	public final side:Null<String>;
	// the next page's name (the page property of what it starts with; null: none)
	public final name:Null<String>;
	// floats broken across the fragmentainers, their continuations' tokens
	public final floats:ObjectMap<Box, BreakToken>;

	public function new(resumes:ObjectMap<Box, Resume>, side:Null<String>, name:Null<String>, ?floats:ObjectMap<Box, BreakToken>) {
		this.resumes = resumes;
		this.side = side;
		this.name = name;
		this.floats = floats ?? new ObjectMap();
	}
}
