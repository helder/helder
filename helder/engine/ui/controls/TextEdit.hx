package helder.engine.ui.controls;

import helder.core.input.Mods;
import helder.engine.ui.Key;

// Text edited in place, the model a text control shows (TextControl): its
// text, the caret and the selection's other end (anchor), edits undone and
// redone. The keys as text fields take them: characters (insert),
// Backspace, Delete, Left, Right, Home, End by grapheme clusters
// (Backspace taking a letter's marks one at a time), Shift extending the
// selection, Control or Alt (macOS's Option) by words, Command with Left
// and Right to the line's ends, Up and Down a line (where the caret is
// placed by the paragraph shown: lineAt), Control or Command with A, Z,
// Shift+Z and Y. One line (multiline false): line breaks typed or pasted
// become spaces, Enter left to the page.
class TextEdit {
	public var text(default, null) = "";
	public var caret(default, null) = 0;
	public var anchor(default, null) = 0;
	public var multiline = false;
	public var readOnly = false;
	// a password's: moved through by words as one, not copied
	public var secret = false;
	// the selection's ends
	public var start(get, never):Int;
	public var end(get, never):Int;
	// told of each change: whether the text changed (the user's edit: an input event)
	public var onChange:Null<Bool->Void> = null;
	// where a line up or down from i is (the paragraph shown's hit, by the caret's x): -1 none
	public var lineAt:Null<(i:Int, down:Bool) -> Int> = null;

	final undos:Array<{text:String, caret:Int, anchor:Int}> = [];
	final redos:Array<{text:String, caret:Int, anchor:Int}> = [];
	// (a run of typing, undone as one)
	var typing = false;

	public function new() {}

	inline function get_start()
		return caret < anchor ? caret : anchor;

	inline function get_end()
		return caret < anchor ? anchor : caret;

	// the text set from outside (a script's value): no undo, the caret at its end
	public function set(t:String, ?selStart:Int, ?selEnd:Int) {
		text = t;
		anchor = clamp(selStart ?? t.length);
		caret = clamp(selEnd ?? t.length);
		typing = false;
	}

	public function select(a:Int, b:Int) {
		anchor = clamp(a);
		caret = clamp(b);
		typing = false;
		changed(false);
	}

	public function selectAll()
		select(0, text.length);

	// the selected text ("" none; a password's none)
	public function selected():String
		return secret ? "" : text.substring(start, end);

	// a key pressed: whether it was the field's
	public function key(k:Int, mods:Int):Bool {
		var shift = mods & Mods.SHIFT != 0, ctrl = mods & (Mods.CONTROL | Mods.META) != 0;
		var word = mods & (Mods.CONTROL | Mods.ALT) != 0, edge = mods & Mods.META != 0;
		switch k {
			case Key.LEFT if (edge): move(lineStart(caret), shift);
			case Key.RIGHT if (edge): move(lineEnd(caret), shift);
			case Key.LEFT if (word): move(prevWord(caret), shift);
			case Key.RIGHT if (word): move(nextWord(caret), shift);
			case Key.LEFT: move(start != end && !shift ? start : prev(caret), shift);
			case Key.RIGHT: move(start != end && !shift ? end : next(caret), shift);
			case Key.UP | Key.DOWN if (multiline):
				var down = k == Key.DOWN, to = lineAt == null ? -1 : lineAt(caret, down);
				move(to >= 0 ? to : down ? text.length : 0, shift);
			case Key.HOME: move(multiline ? lineStart(caret) : 0, shift);
			case Key.END: move(multiline ? lineEnd(caret) : text.length, shift);
			case Key.BACKSPACE:
				if (start == end) anchor = word ? prevWord(caret) : backspaced(caret);
				replace("");
			case Key.DELETE:
				if (start == end) anchor = word ? nextWord(caret) : next(caret);
				replace("");
			case Key.ENTER if (multiline): insert("\n");
			case "z".code if (ctrl && shift): redo();
			case "z".code if (ctrl): undo();
			case "y".code if (ctrl): redo();
			case "a".code if (ctrl): selectAll();
			case _: return false;
		}
		return true;
	}

	// text typed over the selection (a run of typing undone as one)
	public function insert(s:String)
		edit(clean(s), true);

	// text put over the selection, one edit (a paste, a cut's "")
	public function replace(s:String)
		edit(clean(s), false);

	public function undo()
		step(undos, redos);

	public function redo()
		step(redos, undos);

	// (one line: its breaks spaces)
	function clean(s:String):String {
		s = StringTools.replace(StringTools.replace(s, "\r\n", "\n"), "\r", "\n");
		return multiline ? s : StringTools.replace(s, "\n", " ");
	}

	function move(i:Int, extend:Bool) {
		typing = false;
		caret = clamp(i);
		if (!extend) anchor = caret;
		changed(false);
	}

	function edit(s:String, typed:Bool) {
		if (readOnly) return;
		var a = start, b = end;
		if (s == "" && a == b) return;
		if (!(typed && typing)) {
			undos.push({text: text, caret: caret, anchor: anchor});
			if (undos.length > 200) undos.shift();
		}
		redos.resize(0);
		text = text.substr(0, a) + s + text.substr(b);
		caret = anchor = a + s.length;
		// (a space or a line ends a run of typing)
		typing = typed && s != " " && s != "\n";
		changed(true);
	}

	function step(from:Array<{text:String, caret:Int, anchor:Int}>, to:Array<{text:String, caret:Int, anchor:Int}>) {
		if (from.length == 0 || readOnly) return;
		to.push({text: text, caret: caret, anchor: anchor});
		var s = from.pop();
		text = s.text;
		caret = clamp(s.caret);
		anchor = clamp(s.anchor);
		typing = false;
		changed(true);
	}

	function changed(edited:Bool)
		if (onChange != null) onChange(edited);

	inline function prev(i:Int):Int
		return helder.engine.text.Grapheme.prev(text, i);

	inline function next(i:Int):Int
		return helder.engine.text.Grapheme.next(text, i);

	// (where Backspace deletes back to: a cluster, but a letter's marks one at a time, as browsers do)
	function backspaced(i:Int):Int {
		var start = prev(i);
		if (i <= 0) return 0;
		var c = StringTools.fastCodeAt(text, i - 1);
		var surrogate = c >= 0xDC00 && c < 0xE000 && i >= 2;
		var last = surrogate ? i - 2 : i - 1;
		if (last > start && !surrogate && c >= 0x300 && c != 0x200D && !(c >= 0xFE00 && c <= 0xFE0F) && !(c >= 0x20D0 && c <= 0x20F0)
			&& helder.engine.text.Bidi.classOf(c) == helder.engine.text.Bidi.NSM)
			return last;
		return start;
	}

	// (words: letters, digits, _ and every non-ASCII character but spaces)
	function isWord(i:Int):Bool {
		var c = StringTools.fastCodeAt(text, i);
		return c >= "0".code && c <= "9".code || c >= "a".code && c <= "z".code || c >= "A".code && c <= "Z".code || c == "_".code
			|| c > 127 && c != 0xA0 && c != 0x3000 && c != 0x2028;
	}

	function prevWord(i:Int):Int {
		if (secret) return 0;
		while (i > 0 && !isWord(i - 1)) i--;
		while (i > 0 && isWord(i - 1)) i--;
		return i;
	}

	function nextWord(i:Int):Int {
		if (secret) return text.length;
		while (i < text.length && !isWord(i)) i++;
		while (i < text.length && isWord(i)) i++;
		return i;
	}

	// the word (or run of other characters) around i: a double click's
	public function wordAround(i:Int):{start:Int, end:Int} {
		if (text.length == 0) return {start: 0, end: 0};
		var j = i >= text.length ? text.length - 1 : i, w = isWord(j), a = j, b = j;
		while (a > 0 && isWord(a - 1) == w) a--;
		while (b < text.length && isWord(b) == w) b++;
		return {start: a, end: b};
	}

	function lineStart(i:Int):Int {
		while (i > 0 && StringTools.fastCodeAt(text, i - 1) != "\n".code) i--;
		return i;
	}

	function lineEnd(i:Int):Int {
		while (i < text.length && StringTools.fastCodeAt(text, i) != "\n".code) i++;
		return i;
	}

	inline function clamp(i:Int):Int
		return i < 0 ? 0 : i > text.length ? text.length : i;
}
