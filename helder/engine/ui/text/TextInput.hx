package helder.engine.ui.text;

import helder.engine.dom.Element;
import helder.core.input.TextKind;
import helder.app.os.Window;

// The page's text input mirrored to its window (Window.textInput, the one
// seam): while a text field has the focus, its caret (where an input
// method shows its composition and candidates), the text around it and its
// selection (what an input method reads and edits: TSF's document,
// Wayland's surrounding text, Android's InputConnection; a password's not
// given, its input secure), and what it takes (TextKind: the soft
// keyboard's keys, Enter key, capitalisation, corrections, from the
// element's type, inputmode, enterkeyhint, autocapitalize, autocorrect and
// spellcheck, as main's README "Text input" has it). The fields stay drawn
// (helder.engine.ui.controls.TextControl); the input method's edits come back as
// TextReplace and TextSelect (Page.replaceText, selectText), its
// composition as TextEditing (Page.composition). While the soft keyboard
// is up the focused field is kept in its nearest scroller's view above it,
// 16 points clear, scrolled with the keyboard's animation, whenever a field
// takes the focus or the keyboard's height changes (main's Ui.reveal and
// Scrolling.reveal: Page.scrollIntoView, the DOM's scrollIntoView path).
class TextInput {
	static inline var KEYBOARD_MARGIN = 16.0;

	// (the field and the keyboard's height last revealed for)
	var revealed:Null<Element> = null;
	var revealedAt = 0.0;

	public function new() {}

	// the page's focused field to its window (scale: its pixels a point), each frame
	public function send(window:Window, page:helder.engine.ui.Page, scale:Float) {
		var f = page.textField();
		reveal(window, page, f == null ? null : f.element);
		if (f == null) {
			window.textInput(false, 0, 0, 0, 0);
			return;
		}
		var r = f.caret, k = scale;
		window.textInput(true, Math.round(r.x * k), Math.round(r.y * k), Math.round(Math.max(1, r.width * k)), Math.round(r.height * k), f.text, f.start,
			f.end, kindOf(f.element, f.multiline));
	}

	// (the keyboard up: a field newly focused, or the keyboard's height changed, kept in view above it)
	function reveal(window:Window, page:helder.engine.ui.Page, el:Null<Element>) {
		var k = window.keyboard.peek();
		if (k <= 0 || el == null) {
			revealed = null;
			revealedAt = 0;
			return;
		}
		if (el == revealed && k == revealedAt) return;
		revealed = el;
		revealedAt = k;
		page.scrollIntoView(el, "nearest", window.keyboardDuration, KEYBOARD_MARGIN, page.height - k);
	}

	// what a field takes, from its element's attributes (HTML's)
	public static function kindOf(el:Element, multiline:Bool):TextKind {
		var type = (el.getAttribute("type") ?? "text").toLowerCase(), mode = el.getAttribute("inputmode");
		var keyboard:Keyboard = switch mode ?? type {
			case "email": Email;
			case "url": Url;
			case "tel": Phone;
			case "numeric" | "number": Number;
			case "decimal": Decimal;
			case "search": Search;
			case _: Text;
		}
		var enter:EnterKey = switch el.getAttribute("enterkeyhint") {
			case "done": Done;
			case "next": Next;
			case "go": Go;
			case "search": Search;
			case "send": Send;
			case _: Default;
		}
		var capitalize:Null<Capitalize> = switch el.getAttribute("autocapitalize") {
			case "none" | "off": None;
			case "words": Words;
			case "characters": Characters;
			case "sentences" | "on": Sentences;
			case _: null;
		}
		var correct = el.getAttribute("autocorrect"), spell = el.getAttribute("spellcheck");
		var autocorrect:Null<Bool> = correct == "off" || spell == "false" ? false : correct == "on" ? true : null;
		var secure = type == "password";
		return new TextKind(keyboard, enter, capitalize, autocorrect, secure, multiline, secure && el.getAttribute("autocomplete") == "new-password");
	}
}
