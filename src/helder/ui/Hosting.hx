package helder.ui;

// A preview host's way into a program (helder.scenario, helder.story):
// while on (a studio host build's, -D helder.scenarios), main runs once as
// always but UiWindow.run opens no window and does not block: it keeps
// what it was given, which each scenario renders in a screen of its own.
// helder run and Play are never on
class Hosting {
	public static var on = #if helder.scenarios true #else false #end;
	// what main gave UiWindow.run (null: not yet)
	public static var root:Null<Hosted> = null;
}

// a window's content and options, as UiWindow.run takes them
typedef Hosted = {content:Null<HtmlView>, options:UiWindow.WindowProps};
