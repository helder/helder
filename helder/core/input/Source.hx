package helder.core.input;

// The window an input came from (Event.window, Pointer.window: the web's
// UIEvent.view): helder.app.os.Window, told apart by identity; its size in
// pixels and its pixels per point
interface Source {
	var width(get, never):Int;
	var height(get, never):Int;
	var scale(get, never):Float;
}
