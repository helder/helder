package helder.scenario;

import helder.async.Errors;
import helder.ui.*;
import helder.view.Render;
import helder.view.graph.Graph;

// A scenario played in a screen (helder.story.Host's), its context and
// store current: its boot run, then the content main gave UiWindow.run
// rendered into the screen's document's body (Hosting), its
// wall clock its time, its zone, language and settings its own
class Act {
	// mounted: what lets it go
	// (resumed: a reload's, its signals the last build's: no boot, no steps over them)
	public static function mount(sc:Scenario, root:Hosting.Hosted, context:ScreenContext, ui:Page, ?missed:(method:String, url:String) -> Void, resumed = false):Void->Void {
		// (its requests its fixtures' to answer, strictly: none goes out, one unanswered its screen's failure)
		if (context.atoms != null) context.atoms.http = new helder.async.http.Fixtures(sc.http ?? {}, #if sys Sys.getCwd() #else "" #end, missed ?? (_, _) -> {});
		context.epoch = sc.time == null ? null : sc.time - context.now * 1000;
		context.zone = sc.zone;
		context.locale = sc.locale;
		// (its orientation its size's, unless given)
		var o = sc.settings.orientation ?? (ui.width > ui.height ? helder.os.Settings.Orientation.Landscape : helder.os.Settings.Orientation.Portrait);
		context.settings = {
			textScale: sc.settings.textScale,
			reducedMotion: sc.settings.reducedMotion,
			reducedTransparency: sc.settings.reducedTransparency,
			contrast: sc.settings.contrast,
			orientation: o
		};
		context.reducedMotion = sc.settings.reducedMotion;
		// (run's own: what helder.os reads from here on is the scenario's)
		@:privateAccess ScreenContext.environ(context);
		var boot = resumed ? null : sc.boot;
		if (boot != null) {
			boot();
			// (what it wrote committed: the root reads it as it renders)
			Graph.flush();
		}
		var d = root.content == null ? () -> {} : Render.render(root.content, ui.document.body);
		Graph.flush();
		if (resumed || sc.steps.length == 0) return d;
		// (its steps after boot, before the still; one going wrong lets the root go and fails the screen)
		var p = sc.pos, at = p == null ? null : new helder.view.Source(p.fileName, 0, 0, p.lineNumber, 1, p.lineNumber, 1);
		try Steps.run(sc.steps, ui, context, at) catch (e:haxe.Exception) {
			d();
			throw Errors.kept(e);
		}
		return d;
	}

	// the size and title the program's window has
	public static function size(root:Hosting.Hosted):{width:Null<Int>, height:Null<Int>, title:Null<String>}
		return {width: root.options.width, height: root.options.height, title: root.options.title};
}
