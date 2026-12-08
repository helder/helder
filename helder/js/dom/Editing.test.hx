package helder.js.dom;

import helder.js.Builtins;
import helder.js.eval.Eval;
import helder.tools.test.Test;

function initEditing() {
	Builtins.init();
	Builtins.installPromise();
	Builtins.installDom();
	Builtins.installDomSelection();
	Builtins.installDomShadow();
	Builtins.installDomStyle();
}

function tests() {
	describe("HTML Editing: designMode, contentEditable, execCommand & queryCommand*", () -> {
		test("designMode and contentEditable / isContentEditable inheritance & Shadow DOM", () -> {
			initEditing();
			var res:String = Eval.script("
				(function() {
					if (document.designMode !== 'off') return 'default-designMode:' + document.designMode;
					var d = document.createElement('div');
					var child = document.createElement('span');
					d.appendChild(child);
					document.body.appendChild(d);

					if (d.contentEditable !== 'inherit') return 'default-ce:' + d.contentEditable;
					if (d.isContentEditable !== false) return 'default-ice';

					d.contentEditable = 'true';
					if (d.contentEditable !== 'true' || !d.isContentEditable || !child.isContentEditable) return 'ce-true';

					child.contentEditable = 'false';
					if (child.contentEditable !== 'false' || child.isContentEditable !== false) return 'ce-false';

					child.contentEditable = 'plaintext-only';
					if (child.contentEditable !== 'plaintext-only' || !child.isContentEditable) return 'ce-plaintext';

					child.contentEditable = 'inherit';
					if (child.contentEditable !== 'inherit' || !child.isContentEditable) return 'ce-inherit';

					var threw = false;
					try { d.contentEditable = 'bogus'; } catch (e) { threw = e && e.name === 'SyntaxError'; }
					if (!threw) return 'ce-syntax-error';

					d.contentEditable = 'inherit';
					if (d.isContentEditable !== false) return 'ce-reset';

					// designMode
					document.designMode = 'ON';
					if (document.designMode !== 'on') return 'dm-on';
					if (!d.isContentEditable || !child.isContentEditable) return 'dm-propagates';

					// Invalid value ignored
					document.designMode = 'invalid';
					if (document.designMode !== 'on') return 'dm-invalid-ignored';

					// Explicit contenteditable=false still overrides designMode
					var ceFalse = document.createElement('div');
					ceFalse.setAttribute('contenteditable', 'false');
					document.body.appendChild(ceFalse);
					if (ceFalse.isContentEditable !== false) return 'dm-false-override';

					// Shadow DOM does not inherit designMode
					var host = document.createElement('div');
					var sr = host.attachShadow({mode: 'open'});
					var inShadow = document.createElement('span');
					sr.appendChild(inShadow);
					document.body.appendChild(host);
					if (inShadow.isContentEditable !== false) return 'dm-shadow';

					document.designMode = 'off';
					if (document.designMode !== 'off' || d.isContentEditable !== false) return 'dm-off';
					return 'ok';
				})()
			");
			equals(res, "ok");
		});

		test("inline formatting commands (HTML & styleWithCSS modes, split/toggle, removeFormat)", () -> {
			initEditing();
			var res:String = Eval.script("
				(function() {
					var ed = document.createElement('div');
					ed.contentEditable = 'true';
					ed.textContent = 'hello world';
					document.body.appendChild(ed);

					var sel = document.getSelection();
					var r = document.createRange();
					r.setStart(ed.firstChild, 0);
					r.setEnd(ed.firstChild, 5);
					sel.removeAllRanges();
					sel.addRange(r);

					if (!document.queryCommandSupported('bold')) return 'sup-bold';
					if (document.queryCommandSupported('nonexistentCmd')) return 'sup-fake';
					if (!document.queryCommandEnabled('bold')) return 'en-bold';
					if (document.queryCommandState('bold')) return 'state-bold-before';

					// HTML mode bold
					document.execCommand('styleWithCSS', false, 'false');
					document.execCommand('bold');
					if (ed.innerHTML !== '<b>hello</b> world') return 'bold-html:' + ed.innerHTML;
					if (!document.queryCommandState('bold')) return 'state-bold-after';

					// Toggle bold off on middle slice 'ell'
					var bText = ed.querySelector('b').firstChild;
					r = document.createRange();
					r.setStart(bText, 1);
					r.setEnd(bText, 4);
					sel.removeAllRanges();
					sel.addRange(r);
					document.execCommand('bold');
					if (ed.innerHTML !== '<b>h</b>ell<b>o</b> world') return 'unbold-mid:' + ed.innerHTML;

					// Indeterminate state across bold + non-bold
					sel.selectAllChildren(ed);
					if (!document.queryCommandIndeterm('bold')) return 'indeterm-bold';

					// CSS mode italic + foreColor
					document.execCommand('styleWithCSS', false, 'true');
					if (!document.queryCommandState('styleWithCSS')) return 'state-css-on';
					if (document.queryCommandState('useCSS')) return 'state-usecss-off';

					ed.innerHTML = 'abcdef';
					r = document.createRange();
					r.setStart(ed.firstChild, 1);
					r.setEnd(ed.firstChild, 4);
					sel.removeAllRanges();
					sel.addRange(r);
					document.execCommand('italic');
					document.execCommand('foreColor', false, '#ff0000');
					if (!document.queryCommandState('italic')) return 'css-italic-state';
					if (document.queryCommandValue('foreColor') !== 'rgb(255, 0, 0)') return 'css-color-val:' + document.queryCommandValue('foreColor');

					// removeFormat
					document.execCommand('removeFormat');
					if (document.queryCommandState('italic')) return 'rm-italic';
					if (ed.textContent !== 'abcdef') return 'rm-text:' + ed.textContent;

					// sub / sup mutual exclusion
					document.execCommand('styleWithCSS', false, 'false');
					ed.innerHTML = 'x2';
					r = document.createRange();
					r.setStart(ed.firstChild, 1);
					r.setEnd(ed.firstChild, 2);
					sel.removeAllRanges();
					sel.addRange(r);
					document.execCommand('superscript');
					if (ed.innerHTML !== 'x<sup>2</sup>') return 'sup:' + ed.innerHTML;
					document.execCommand('subscript');
					if (ed.innerHTML !== 'x<sub>2</sub>') return 'sub:' + ed.innerHTML;

					// Collapsed typing override
					ed.innerHTML = 'hi';
					sel.collapse(ed.firstChild, 2);
					document.execCommand('bold');
					document.execCommand('insertText', false, '!');
					if (ed.innerHTML !== 'hi<b>!</b>') return 'override:' + ed.innerHTML;

					return 'ok';
				})()
			");
			equals(res, "ok");
		});

		test("insertion and deletion commands (insertText, insertHTML, insertLineBreak, insertParagraph, insertHR, insertImage, delete, forwardDelete)", () -> {
			initEditing();
			var res:String = Eval.script("
				(function() {
					var ed = document.createElement('div');
					ed.contentEditable = 'true';
					ed.textContent = 'hello';
					document.body.appendChild(ed);

					var sel = document.getSelection();
					sel.collapse(ed.firstChild, 5);
					document.execCommand('insertText', false, ' world');
					if (ed.textContent !== 'hello world') return 'insertText:' + ed.textContent;

					// delete (backspace)
					document.execCommand('delete');
					if (ed.textContent !== 'hello worl') return 'delete:' + ed.textContent;

					// forwardDelete
					sel.collapse(ed.firstChild, 0);
					document.execCommand('forwardDelete');
					if (ed.textContent !== 'ello worl') return 'fwdDelete:' + ed.textContent;

					// insertHTML
					sel.collapse(ed.firstChild, 4);
					document.execCommand('insertHTML', false, '<em>!</em>');
					if (ed.innerHTML !== 'ello<em>!</em> worl') return 'insertHTML:' + ed.innerHTML;

					// insertLineBreak
					document.execCommand('insertLineBreak');
					if (ed.querySelectorAll('br').length !== 1) return 'insertBR:' + ed.innerHTML;

					// insertHorizontalRule & insertImage
					document.execCommand('insertHorizontalRule');
					document.execCommand('insertImage', false, 'https://example.com/a.png');
					if (ed.querySelectorAll('hr').length !== 1) return 'insertHR';
					var img = ed.querySelector('img');
					if (!img || img.getAttribute('src') !== 'https://example.com/a.png') return 'insertImg';

					// insertParagraph with defaultParagraphSeparator = 'p'
					document.execCommand('defaultParagraphSeparator', false, 'p');
					if (document.queryCommandValue('defaultParagraphSeparator') !== 'p') return 'sep-val';
					ed.innerHTML = 'firstsecond';
					sel.collapse(ed.firstChild, 5);
					document.execCommand('insertParagraph');
					if (ed.innerHTML !== '<p>first</p><p>second</p>') return 'insertP:' + ed.innerHTML;

					// Backspace at start of second paragraph merges blocks
					document.execCommand('delete');
					if (ed.innerHTML !== '<p>firstsecond</p>') return 'mergeP:' + ed.innerHTML;

					return 'ok';
				})()
			");
			equals(res, "ok");
		});

		test("block, list, indent/outdent, justify, createLink, unlink & selectAll", () -> {
			initEditing();
			var res:String = Eval.script("
				(function() {
					var ed = document.createElement('div');
					ed.contentEditable = 'true';
					ed.innerHTML = '<p>one</p><p>two</p>';
					document.body.appendChild(ed);

					var sel = document.getSelection();
					var p1 = ed.firstChild;
					sel.collapse(p1.firstChild, 1);

					// formatBlock
					document.execCommand('formatBlock', false, '<h1>');
					if (ed.firstChild.tagName !== 'H1') return 'formatBlock:' + ed.innerHTML;
					if (document.queryCommandValue('formatBlock') !== 'h1') return 'qcv-fb:' + document.queryCommandValue('formatBlock');

					// justifyCenter
					document.execCommand('justifyCenter');
					if (!document.queryCommandState('justifyCenter')) return 'justify-state';
					if (ed.firstChild.style.textAlign !== 'center') return 'justify-style:' + ed.firstChild.getAttribute('style');

					// insertOrderedList -> toggle to UL -> toggle off
					document.execCommand('insertOrderedList');
					if (!document.queryCommandState('insertOrderedList')) return 'ol-state';
					if (!ed.querySelector('ol > li')) return 'ol-dom:' + ed.innerHTML;

					document.execCommand('insertUnorderedList');
					if (!document.queryCommandState('insertUnorderedList')) return 'ul-state';
					if (!ed.querySelector('ul > li')) return 'ul-dom:' + ed.innerHTML;

					document.execCommand('insertUnorderedList');
					if (ed.querySelector('ul')) return 'ul-off:' + ed.innerHTML;

					// indent & outdent
					ed.innerHTML = '<p>hello</p>';
					sel.collapse(ed.firstChild.firstChild, 2);
					document.execCommand('indent');
					if (!ed.querySelector('blockquote > p')) return 'indent:' + ed.innerHTML;
					document.execCommand('outdent');
					if (ed.querySelector('blockquote')) return 'outdent:' + ed.innerHTML;

					// createLink & unlink
					ed.innerHTML = 'visit helder now';
					var r = document.createRange();
					r.setStart(ed.firstChild, 6);
					r.setEnd(ed.firstChild, 12);
					sel.removeAllRanges();
					sel.addRange(r);
					document.execCommand('createLink', false, 'https://helder.build');
					if (ed.innerHTML !== 'visit <a href=\"https://helder.build\">helder</a> now') return 'link:' + ed.innerHTML;
					document.execCommand('unlink');
					if (ed.querySelector('a')) return 'unlink:' + ed.innerHTML;

					// selectAll scopes to editing host
					document.execCommand('selectAll');
					if (sel.toString() !== 'visit helder now') return 'selectAll:' + sel.toString();

					return 'ok';
				})()
			");
			equals(res, "ok");
		});

		test("lines, formatting and islands as browsers have them", () -> {
			initEditing();
			var res:String = Eval.script("
				(function() {
					var ed = document.createElement('div');
					ed.contentEditable = 'true';
					document.body.appendChild(ed);
					var sel = document.getSelection();
					function run(html, find, offset, commands) {
						ed.innerHTML = html;
						sel.collapse(find(ed), offset);
						for (var c of commands) document.execCommand(c[0], false, c[1]);
						return ed.innerHTML;
					}
					var text = function(e) { while (e.firstChild) e = e.firstChild; return e; };
					return [
						// a new line keeps its formatting, not its link
						run('<p><b>ab</b></p>', text, 2, [['insertParagraph'], ['insertText', 'c']]),
						run('<p><a href=\"x\">ab</a></p>', text, 2, [['insertParagraph'], ['insertText', 'c']]),
						// what can't be edited goes whole
						run('a<span contenteditable=\"false\">x</span>b', function(e) { return e.lastChild; }, 0, [['delete']]),
						// an emoji is one character
						run('a' + String.fromCodePoint(0x1f600), text, 3, [['delete']]),
						run('<p></p>', function(e) { return e.firstChild; }, 0, [['insertUnorderedList'], ['insertText', 'a']]),
						run('a', text, 1, [['insertText', '  b']])
					].join('|');
				})()
			");
			equals(res, '<p><b>ab</b></p><p><b>c</b></p>|<p><a href="x">ab</a></p><p>c</p>|ab|a|<ul><li>a</li></ul>|a&nbsp; b');
		});

		test("interactive keyboard editing dispatches beforeinput/input and mutates contenteditable", () -> {
			initEditing();
			var res:String = Eval.script("
				(function() {
					var ed = document.createElement('div');
					ed.contentEditable = 'true';
					ed.textContent = 'ab';
					document.body.appendChild(ed);
					ed.focus();

					var sel = document.getSelection();
					sel.collapse(ed.firstChild, 2);

					var log = [];
					ed.addEventListener('beforeinput', function(e) {
						log.push('bi:' + e.inputType + ':' + (e.data || ''));
						if (e.data === 'X') e.preventDefault();
					});
					ed.addEventListener('input', function(e) {
						log.push('in:' + e.inputType + ':' + (e.data || ''));
					});

					ed.dispatchEvent(new KeyboardEvent('keydown', {key: 'c', bubbles: true, cancelable: true}));
					if (ed.textContent !== 'abc') return 'type-c:' + ed.textContent;

					ed.dispatchEvent(new KeyboardEvent('keydown', {key: 'X', bubbles: true, cancelable: true}));
					if (ed.textContent !== 'abc') return 'cancel-X:' + ed.textContent;

					ed.dispatchEvent(new KeyboardEvent('keydown', {key: 'Backspace', bubbles: true, cancelable: true}));
					if (ed.textContent !== 'ab') return 'bs:' + ed.textContent;

					var expected = 'bi:insertText:c,in:insertText:c,bi:insertText:X,bi:deleteContentBackward:,in:deleteContentBackward:';
					if (log.join(',') !== expected) return 'log:' + log.join(',');

					return 'ok';
				})()
			");
			equals(res, "ok");
		});
	});
}
