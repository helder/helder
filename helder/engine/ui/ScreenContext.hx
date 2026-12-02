package helder.engine.ui;

import helder.app.os.Edges;
import helder.app.os.Rect;
import helder.app.view.graph.Graph;
import helder.app.view.graph.Signal;
import helder.core.async.Errors;

// What one screen of a program has of its own, instead of the program's
// globals: the animation clock's steps and its timers (Clock),
// the safe area markup reads (SafeArea.insets), dark or
// light, reduced motion, and its settings (helder.app.os.Store's stores, in
// memory). A program has one, main, which is what those globals have
// always been; a host of previews makes one a screen, so that fifty screens in one program each animate,
// bind keys, keep settings and wait on timers apart, and a screen
// suspended stops all of it at once. A screen's Ui (its focus, its theme)
// is its own already.
//
// The current one is what the globals read: run(f) makes this one current
// while f runs (its build, its events, its frame), then puts the last one
// back. Nothing in a context points at another, and current is the only
// static: a screen could move to a thread of its own with current made
// the thread's.
//
//   var screen = new ScreenContext("Todo/Empty");
//   screen.run(() -> Render.render(story.build(controls), ui.root));
//   screen.run(() -> Clock.tick(now));    // its animations only
class ScreenContext {
	static var cur:Null<ScreenContext> = null;
	static var first:Null<ScreenContext> = null;

	// the program's own (the globals as they always were)
	public static var main(get, never):ScreenContext;
	// the one the globals read now
	public static var current(get, never):ScreenContext;

	public final name:String;
	// the safe area its markup reads (SafeArea.insets), in UI pixels
	public final safeArea:Signal<Edges>;
	// an inset title bar's area free of the window's buttons (env(titlebar-area-*); null: not inset)
	public final titlebarArea:Signal<Null<Rect>>;
	// dark or light: a host gives it to the screen's Ui (Ui.dark), and
	// what code outside a Ui reads (UiWindow: the system's,
	// Settings.dark, or a <Surface dark>'s)
	public final dark:Signal<Bool>;
	// its surface's width and height in points and its size class
	// (SizeClass.current): the Ui made last in it, as it resizes (a window's,
	// a story's)
	public final width:Signal<Float>;
	public final height:Signal<Float>;
	public final sizeClass:Signal<SizeClass>;
	// (the Ui whose width it is)
	@:allow(helder.engine.ui, helder.platform) var surface:Null<Page> = null;
	// reduced motion (Clock.reducedMotion while current)
	public var reducedMotion = false;
	// its atoms' store (helder.app.view.graph.Atoms: a preview host's screen's; null: the default)
	public final atoms:Null<helder.app.view.graph.Atoms>;
	// the wall clock's ms at its clock's 0 (a scenario's time: helder.app.os.Now; null: the system's)
	public var epoch:Null<Float> = null;
	// its time zone (minutes east of UTC), language and settings over the
	// system's (a scenario's zone, locale and settings: helder.app.os.Now, Locale,
	// Settings while it is current; null: the system's)
	public var zone:Null<Int> = null;
	public var locale:Null<String> = null;
	public var settings:Null<helder.app.os.Settings.SettingsOverride> = null;
	// (a screen with a store of its own: TypeScript's timers on its clock
	// (helder.app.os.Now.after), Math.random a sequence of its own, swapped in
	// while it is current: screens side by side draw the same as alone)
	final after:Null<(Float, Void->Void)->(Void->Void)>;
	#if (target.name == "hxmc")
	final random:Null<helder.app.os.Seed.SeedState>;
	static final outside = new helder.app.os.Seed.SeedState();
	#end
	final wall:Void->Float;
	// suspended: its clock is not ticked, its timers do not run (a host's screen off screen)
	public var suspended = false;
	#if (target.name == "hxmc")
	// its settings: helder.app.os.Store.open's stores while it is current (null:
	// the platform's, as the main context's); in memory, kept for the run
	public final stores:Null<Map<String, helder.app.os.Store>>;
	#end
	// sealed off the machine while it is current (helder.app.os.Seal: a
	// scenario's screen, a monkey's case; null: not)
	public var seal:Null<helder.app.os.Seal> = null;

	// its clock's time (its last tick); Clock's steps and timers
	@:allow(helder.engine.ui.Clock) public var now(default, null) = 0.0;
	@:allow(helder.engine.ui.Clock) final steps:Array<Float->Bool> = [];
	@:allow(helder.engine.ui.Clock) final timers:Array<Timer> = [];
	// (ticked since a Ui's last update: now is the frame's time, not an idle clock's)
	@:allow(helder.engine.ui, helder.platform) var ticked = false;

	// (isolated: settings of its own, in memory; the main context's are the platform's)
	// (atoms: its store, its own signals made there)
	public function new(name:String, isolated = true, ?atoms:helder.app.view.graph.Atoms) {
		this.name = name;
		this.atoms = atoms;
		var was = helder.app.view.graph.Atoms.current;
		helder.app.view.graph.Atoms.current = atoms;
		safeArea = Graph.signalOf(Edges.ZERO, {ownedWrite: true});
		titlebarArea = Graph.signalOf((null : Null<Rect>), {ownedWrite: true});
		dark = Graph.signalOf(true, {ownedWrite: true});
		width = Graph.signalOf(0.0, {ownedWrite: true});
		height = Graph.signalOf(0.0, {ownedWrite: true});
		sizeClass = Graph.signalOf(SizeClass.Expanded, {ownedWrite: true});
		#if (target.name == "hxmc")
		stores = isolated ? new Map() : null;
		#end
		wall = () -> (epoch ?? 0) + now * 1000;
		after = atoms == null ? null : (ms, f) -> {
			var t = @:privateAccess new Timer(now + ms / 1000, f);
			timers.push(t);
			() -> t.cancel();
		};
		#if (target.name == "hxmc")
		random = atoms == null ? null : helder.app.os.Seed.seeded(1);
		#end
		helder.app.view.graph.Atoms.current = was;
		// (a new screen starts where the program's clock is, with its motion setting)
		if (first != null) {
			now = first.now;
			reducedMotion = first.reducedMotion;
		}
	}

	static function get_main():ScreenContext {
		if (first == null) {
			first = new ScreenContext("main", false);
			// (light until a UiWindow writes the system's appearance, Settings.dark, or a <Surface dark>'s)
			first.dark(false);
		}
		return first;
	}

	static inline function get_current():ScreenContext
		return cur ?? main;

	// f with this context current (its result); the one before current again after, also when f throws
	public function run<T>(f:Void->T):T {
		var was = cur;
		enter(was);
		var r = try f() catch (e:haxe.Exception) {
			leave(was);
			throw Errors.kept(e);
		}
		leave(was);
		return r;
	}

	inline function enter(was:Null<ScreenContext>) {
		cur = this;
		helder.app.view.graph.Atoms.current = atoms;
		helder.app.view.graph.Atoms.screen = true;
		environ(this);
		#if (target.name == "hxmc")
		if (random != null) {
			helder.app.os.Seed.save(was?.random ?? outside);
			helder.app.os.Seed.restore(random);
		}
		#end
		#if (target.name == "hxmc")
		helder.app.os.Store.scope = stores;
		#end
	}

	inline function leave(was:Null<ScreenContext>) {
		cur = was;
		helder.app.view.graph.Atoms.current = was?.atoms;
		helder.app.view.graph.Atoms.screen = was != null;
		environ(was);
		#if (target.name == "hxmc")
		if (random != null) {
			helder.app.os.Seed.save(random);
			helder.app.os.Seed.restore(was?.random ?? outside);
		}
		#end
		#if (target.name == "hxmc")
		helder.app.os.Store.scope = was?.stores;
		#end
	}

	// (c's clock, zone, language and settings what helder.app.os reads; none: the system's)
	static function environ(c:Null<ScreenContext>) {
		helder.app.os.Now.get = c?.epoch == null ? null : c.wall;
		helder.app.os.Now.zone = c?.zone;
		helder.app.os.Now.after = c?.after;
		helder.app.os.Locale.screen = c?.locale;
		helder.app.os.Settings.screen = c?.settings;
		helder.app.os.Seal.current = c?.seal;
	}

	// (a page: its surface's width now)
	@:allow(helder.engine.ui, helder.platform) function resized(page:Page, w:Float, h:Float) {
		if (surface != page) return;
		if (width.peek() != w) width(w);
		if (height.peek() != h) height(h);
		var c = SizeClass.of(w);
		if (sizeClass.peek() != c) sizeClass(c);
	}

	// whether anything animates in it (its clock has steps)
	public var animating(get, never):Bool;

	inline function get_animating()
		return steps.length > 0;

	// the time its next timer is due (Clock's time; infinity: none)
	public function nextTimer():Float {
		var t = Math.POSITIVE_INFINITY;
		for (x in timers)
			if (x.at < t) t = x.at;
		return t;
	}
}

// (a timer of a context's clock: Clock.after's)
@:allow(helder.engine.ui.Clock)
class Timer {
	public final at:Float;
	final f:Void->Void;
	var cancelled = false;

	function new(at:Float, f:Void->Void) {
		this.at = at;
		this.f = f;
	}

	public function cancel()
		cancelled = true;
}
