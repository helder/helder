package helder.engine.ui.controls;

import helder.core.input.Mods;
import helder.tools.test.Test;

// A text field's editing: typing, moves by clusters and words, the
// selection by Shift, Backspace, undo of a run of typing, one line's breaks
function tests() {
	describe("TextEdit", () -> {
		test("typed, moved, selected, deleted, undone", () -> {
			var t = new TextEdit();
			t.insert("hello");
			t.insert(" world");
			t.key(Key.LEFT, Mods.ALT);
			t.key(Key.LEFT, Mods.SHIFT);
			var sel = t.selected();
			t.key(Key.BACKSPACE, 0);
			var cut = t.text;
			t.undo();
			equals([sel, cut, t.text], [" ", "helloworld", "hello world"]);
		});
		test("one line: a break a space; Enter not its own", () -> {
			var t = new TextEdit();
			t.replace("a\nb");
			equals([t.text, Std.string(t.key(Key.ENTER, 0))], ["a b", "false"]);
		});
		test("a letter's marks taken one at a time by Backspace", () -> {
			var t = new TextEdit();
			t.insert("é̂");
			t.key(Key.BACKSPACE, 0);
			equals(t.text, "é");
		});
	});
}
