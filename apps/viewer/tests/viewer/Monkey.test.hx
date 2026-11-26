package viewer;

import helder.scenario.Monkey;
import helder.scenario.Scenario.scenario;
import helder.test.Test;
import helder.ui.Hosting;
import viewer.Shell.act;

// (the made folder, beside the viewer's own moments: a folder of names and kinds a case draws)
final made = scenario({name: "Monkey/Made folder", size: [1100, 700], dark: true, boot: () -> act(Go(Sandbox.MADE))});
final madePhone = scenario({name: "Monkey/Made folder, phone", size: [390, 844], boot: () -> act(Go(Sandbox.MADE))});

// The viewer under a UI monkey (helder.scenario.Monkey): its scenarios and a
// made folder (huge, right to left, emoji and combining names, many
// entries, broken and cut files, video and audio) in the Sandbox's memory,
// under a HELDER_HOME of its own; the monkey's invariants and media's: at
// most one player playing, the shown file's in the viewer
function tests() {
	#if (hxmc.target != "wasm32-wasi")
	var home = Sys.getEnv("HELDER_HOME") ?? "";
	Sys.putEnv("HELDER_HOME", haxe.io.Path.join([Sys.getCwd(), "bin/monkey-home"]));
	afterAll(() -> Sys.putEnv("HELDER_HOME", home));
	// (no sound device: each player silent, on the monotonic clock)
	@:privateAccess helder.media.Player.quiet = true;
	if (Hosting.root == null) {
		Hosting.on = true;
		Shell.main([]);
		Hosting.on = false;
	}
	test("the viewer under a monkey", () -> Monkey.check({
		from: Monkey.from("viewer.Viewer_scenario", made, madePhone),
		atoms: [Monkey.atom(Sandbox.made)],
		checks: [{name: "media", check: media}]
	}, {cases: 20, limit: 60}));
	#end
}

#if (hxmc.target != "wasm32-wasi")
// (what plays: one player at most, the viewer's, its file shown)
function media():Null<String> {
	var playing = [for (p in @:privateAccess helder.media.Player.live) if (p.playing()) p];
	if (playing.length == 0) return null;
	if (playing.length > 1) return '${playing.length} players playing at once';
	var x = Shell.explorer.peek(), v = x?.viewer;
	if (x == null || v == null) return "a player playing with no explorer";
	var node = v.video, path = v.media.peek();
	if (node == null || node.player != playing[0]) return 'a player playing that is not the viewer\'s ($path)';
	if (node.ui == null) return 'the viewer\'s player playing, out of the tree ($path)';
	if (path == "") return "the viewer's player playing, no media shown";
	if (!x.full.value) return 'the viewer\'s player playing, the viewer closed ($path)';
	return null;
}
#end
