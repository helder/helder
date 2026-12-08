package helder.js.dom;

import helder.js.Builtins;
import helder.js.eval.Eval;
import helder.tools.test.Test;

function initDom() {
	Builtins.init();
	Builtins.installPromise();
	Builtins.installDom();
	Builtins.installDomFrames();
	Builtins.installDomStyle();
}

function tests() {
	describe("querySelector by an attribute's value", () -> {
		test("the first in tree order, as the tree and the attribute change", () -> {
			initDom();
			var res:String = Eval.script("
				(function() {
					var ul = document.createElement('ul');
					document.documentElement.appendChild(ul);
					ul.innerHTML = Array.from({length: 1500}, (_, i) => '<li data-key=\"' + i + '\">' + i + '</li>').join('');
					var at = k => document.querySelector('[data-key=\"' + k + '\"]');
					for (var i = 1490; i < 1500; i++) if (at(i).textContent != i) return 'find ' + i;
					if (at('none') !== null) return 'none';
					var last = at(1499);
					last.remove();
					if (at(1499) !== null) return 'removed';
					for (i = 0; i < 10; i++) at('none');
					ul.prepend(last);
					if (at(1499) !== last) return 'back';
					for (i = 0; i < 10; i++) at('none');
					at(3).setAttribute('data-key', 'x');
					if (at(3) !== null || at('x').textContent != '3') return 'changed';
					for (i = 0; i < 10; i++) at('none');
					last.setAttribute('data-key', '7');
					if (at(7) !== last) return 'first';
					for (i = 0; i < 10; i++) at('none');
					ul.append(last);
					if (at(7).textContent != '7' || at(7) === last) return 'moved';
					for (i = 0; i < 10; i++) at('none');
					if (document.querySelector('p[data-key=\"7\"]') !== null) return 'tag';
					if (last.querySelector('[data-key=\"7\"]') !== null) return 'itself';
					ul.remove();
					return at(7) === null ? 'ok' : 'gone';
				})()
			");
			equals(res, "ok");
		});
	});

	describe("Zero-boxing DOM bridges (JS/DOM)", () -> {
		test("el.style wrapper identity, hot inline style fast paths, and external attribute invalidation", () -> {
			initDom();
			var res:String = Eval.script("
				(function() {
					var el = document.createElement('div');
					var s1 = el.style;
					var s2 = el.style;
					if (s1 !== s2) return 'style-identity';

					// SVGElement and MathMLElement identity too
					var svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
					if (svg.style !== svg.style) return 'svg-style-identity';
					var math = document.createElementNS('http://www.w3.org/1998/Math/MathML', 'math');
					if (math.style !== math.style) return 'math-style-identity';

					// Empty reads
					if (el.style.transform !== '' || el.style.opacity !== '' || el.style.display !== '') return 'empty-read';

					// Hot property writes and reads (standalone fast serialization)
					el.style.transform = 'translateX(10px)';
					el.style.opacity = '0.5';
					el.style.display = 'flex';
					el.style.visibility = 'hidden';
					el.style.width = '120px';
					el.style.height = '80px';
					el.style.color = 'red';
					if (el.style.transform !== 'translatex(10px)') return 'transform:' + el.style.transform;
					if (el.style.opacity !== '0.5') return 'opacity:' + el.style.opacity;
					if (el.style.display !== 'flex') return 'display:' + el.style.display;
					if (el.style.visibility !== 'hidden') return 'visibility:' + el.style.visibility;
					if (el.style.width !== '120px') return 'width:' + el.style.width;
					if (el.style.height !== '80px') return 'height:' + el.style.height;
					if (el.style.color !== 'red') return 'color:' + el.style.color;

					// Update existing hot properties in place (including 0/1 opacity and display keywords)
					el.style.opacity = '1';
					el.style.display = 'none';
					el.style.visibility = 'visible';
					el.style.top = '12px';
					el.style.left = '24px';
					el.style.backgroundColor = 'blue';
					if (el.style.opacity !== '1' || el.style.display !== 'none' || el.style.visibility !== 'visible') return 'update-keywords';
					if (el.style.top !== '12px' || el.style.left !== '24px' || el.style.backgroundColor !== 'blue') return 'update-pos-bg';
					if (el.style['background-color'] !== 'blue') return 'kebab-bg';

					// Empty string removes the property
					el.style.transform = '';
					if (el.style.transform !== '') return 'remove-transform';
					// Removing already-absent property is a no-op
					var attrBefore = el.getAttribute('style');
					el.style.transform = '';
					if (el.getAttribute('style') !== attrBefore) return 'noop-remove';

					// External setAttribute / removeAttribute / style= invalidates cache
					el.setAttribute('style', 'opacity: 0; display: grid;');
					if (el.style.opacity !== '0' || el.style.display !== 'grid' || el.style.color !== '') return 'ext-setattr';
					el.style = 'width: 50px; height: 60px;';
					if (el.style.width !== '50px' || el.style.height !== '60px' || el.style.opacity !== '') return 'style-setter';
					el.removeAttribute('style');
					if (el.style.width !== '' || el.style.length !== 0) return 'ext-removeattr';

					// Computed style remains read-only and throws before value coercion
					document.body.appendChild(el);
					var cs = getComputedStyle(el);
					var coerced = false;
					var threw = false;
					try {
						cs.opacity = { toString: function() { coerced = true; return '1'; } };
					} catch (e) {
						threw = e.name === 'NoModificationAllowedError';
					}
					el.remove();
					if (!threw || coerced) return 'computed-ro:' + threw + ':' + coerced;

					return 'ok';
				})()
			");
			equals(res, "ok");
		});

		test("el.classList wrapper identity and contains/add/remove/toggle fast paths", () -> {
			initDom();
			var res:String = Eval.script("
				(function() {
					var el = document.createElement('div');
					var cl1 = el.classList;
					var cl2 = el.classList;
					if (cl1 !== cl2) return 'classList-identity';

					// Direct raw contains scan before any mutation
					el.className = 'alpha  beta-gamma\\tdelta\\nepsilon';
					if (!el.classList.contains('alpha')) return 'raw-alpha';
					if (!el.classList.contains('beta-gamma')) return 'raw-beta-gamma';
					if (!el.classList.contains('delta')) return 'raw-delta';
					if (!el.classList.contains('epsilon')) return 'raw-epsilon';
					if (el.classList.contains('beta') || el.classList.contains('gamma') || el.classList.contains('')) return 'raw-false';
					if (el.classList.contains('alpha beta')) return 'raw-ws';

					// Single & multi add, dedupe, and normalization
					el.classList.add('zeta');
					if (!el.classList.contains('zeta') || el.className !== 'alpha beta-gamma delta epsilon zeta') return 'add-1:' + el.className;
					el.classList.add('alpha', 'eta', 'eta');
					if (el.classList.length !== 6 || el.className !== 'alpha beta-gamma delta epsilon zeta eta') return 'add-multi:' + el.className;

					// Single & multi remove
					el.classList.remove('delta');
					if (el.classList.contains('delta') || el.classList.length !== 5) return 'remove-1';
					el.classList.remove('alpha', 'missing', 'eta');
					if (el.className !== 'beta-gamma epsilon zeta') return 'remove-multi:' + el.className;

					// toggle without force and with force true/false
					if (el.classList.toggle('epsilon') !== false || el.classList.contains('epsilon')) return 'toggle-off';
					if (el.classList.toggle('epsilon') !== true || !el.classList.contains('epsilon')) return 'toggle-on';
					if (el.classList.toggle('epsilon', true) !== true || !el.classList.contains('epsilon')) return 'toggle-force-true-existing';
					if (el.classList.toggle('theta', false) !== false || el.classList.contains('theta')) return 'toggle-force-false-missing';
					if (el.classList.toggle('theta', true) !== true || !el.classList.contains('theta')) return 'toggle-force-true-add';
					if (el.classList.toggle('theta', false) !== false || el.classList.contains('theta')) return 'toggle-force-false-remove';

					// External setAttribute invalidates cache
					el.setAttribute('class', 'only-one');
					if (el.classList.length !== 1 || !el.classList.contains('only-one') || el.classList.contains('zeta')) return 'ext-class';

					// Validation errors (SyntaxError for empty, InvalidCharacterError for whitespace)
					var synErr = false, invErr = false;
					try { el.classList.add(''); } catch (e) { synErr = e.name === 'SyntaxError'; }
					try { el.classList.remove('a b'); } catch (e) { invErr = e.name === 'InvalidCharacterError'; }
					if (!synErr || !invErr) return 'validation:' + synErr + ':' + invErr;

					return 'ok';
				})()
			");
			equals(res, "ok");
		});

		test("node.textContent single-text-child fast path and DOM spec edge cases", () -> {
			initDom();
			var res:String = Eval.script("
				(function() {
					var el = document.createElement('span');
					if (el.textContent !== '') return 'empty-get';

					// Setting empty on empty element is a no-op
					el.textContent = '';
					if (el.firstChild !== null || el.textContent !== '') return 'empty-set';

					// Single unreferenced text child fast path
					el.textContent = 'hello';
					if (el.textContent !== 'hello') return 'set-1';
					el.textContent = 'world';
					if (el.textContent !== 'world') return 'set-2';
					el.textContent = '42';
					if (el.textContent !== '42') return 'set-3';

					// Once script holds a reference to el.firstChild, setting textContent MUST replace it per DOM spec
					var oldText = el.firstChild;
					if (oldText.data !== '42') return 'old-data';
					el.textContent = 'replaced';
					if (el.firstChild === oldText || oldText.parentNode !== null) return 'must-replace-observed';
					if (el.textContent !== 'replaced') return 'replaced-get';

					// Setting null/undefined clears children
					el.textContent = null;
					if (el.firstChild !== null || el.textContent !== '') return 'null-clear';

					// Multi-child descendant concatenation
					el.appendChild(document.createTextNode('a'));
					var b = document.createElement('b');
					b.textContent = 'b';
					el.appendChild(b);
					el.appendChild(document.createComment('ignored'));
					el.appendChild(document.createTextNode('c'));
					if (el.textContent !== 'abc') return 'multi:' + el.textContent;

					// CharacterData, DocumentFragment, Document
					var tn = document.createTextNode('txt');
					if (tn.textContent !== 'txt') return 'tn-get';
					tn.textContent = 'txt2';
					if (tn.data !== 'txt2') return 'tn-set';
					var frag = document.createDocumentFragment();
					frag.textContent = 'frag-val';
					if (frag.textContent !== 'frag-val') return 'frag-get';
					if (document.textContent !== null) return 'doc-null';

					// MutationObserver still sees childList (not characterData) on textContent assignment
					var obsEl = document.createElement('div');
					obsEl.textContent = 'before';
					var mo = new MutationObserver(function() {});
					mo.observe(obsEl, { childList: true, characterData: true, subtree: true });
					obsEl.textContent = 'after';
					var records = mo.takeRecords();
					mo.disconnect();
					if (obsEl.textContent !== 'after') return 'mo-after';
					if (records.length !== 1 || records[0].type !== 'childList' || records[0].addedNodes.length !== 1 || records[0].removedNodes.length !== 1) return 'mo-record';

					return 'ok';
				})()
			");
			equals(res, "ok");
		});

		test("el.getBoundingClientRect returns fresh DOMRect with exact layout semantics", () -> {
			initDom();
			var res:String = Eval.script("
				(function() {
					var detached = document.createElement('div');
					var dr = detached.getBoundingClientRect();
					if (!(dr instanceof DOMRect) || !(dr instanceof DOMRectReadOnly)) return 'detached-proto';
					if (dr.x !== 0 || dr.y !== 0 || dr.width !== 0 || dr.height !== 0) return 'detached-zero';

					var style = document.createElement('style');
					style.textContent = 'body { margin: 0; } #rect-box { position: absolute; left: 30px; top: 45px; width: 150px; height: 70px; }';
					document.head.appendChild(style);
					var box = document.createElement('div');
					box.id = 'rect-box';
					document.body.appendChild(box);

					var r1 = box.getBoundingClientRect();
					var r2 = box.getBoundingClientRect();
					if (r1 === r2) return 'must-be-fresh';
					if (r1.x !== 30 || r1.y !== 45 || r1.width !== 150 || r1.height !== 70) return 'coords:' + r1.x + ',' + r1.y + ',' + r1.width + ',' + r1.height;
					if (r1.top !== 45 || r1.left !== 30 || r1.right !== 180 || r1.bottom !== 115) return 'edges';

					// Mutating returned DOMRect does not affect subsequent calls
					r1.x = 999;
					var r3 = box.getBoundingClientRect();
					if (r3.x !== 30) return 'mutated-leak';

					box.remove();
					style.remove();
					return 'ok';
				})()
			");
			equals(res, "ok");
		});
	});

	describe("pages' DOM", () -> {
		// (a script's value, in a div `d` in the body)
		function run(script:String):String {
			initDom();
			Builtins.installDomForms();
			Eval.install();
			return Std.string(Eval.script('(function () { var d = document.createElement("div"); document.body.append(d); try { $script } finally { d.remove() } })()'));
		}

		test("collections, forms and selects by name and index", () -> {
			equals(run("d.innerHTML = '<form name=f><input name=user value=a><input type=radio name=r value=1><input type=radio name=r value=2 checked></form>';
				var f = document.forms.f;
				return [f.user.value, f.r.value, f[0].name, f.elements.user.name, f.length, [...f].length, f.missing, 'user' in f, Object.keys(f)].join()"), "a,2,user,user,3,3,,true,0,1,2");
			equals(run("d.innerHTML = '<select><option>a<option>b</select>';
				var s = d.firstChild;
				s.options[1] = new Option('c');
				s[3] = new Option('d');
				s.options[0] = null;
				return [...s].map(o => o.text).join('|')"), "c||d");
			equals(run("d.innerHTML = '<b id=length></b><b id=x></b>'; return [d.children.length, d.children.x.id, Object.getOwnPropertyNames(d.children)].join()"), "2,x,0,1,length,x");
		});

		test("handlers of markup a script parsed or cloned", () -> {
			equals(run("globalThis.hits = [];
				d.innerHTML = '<form><input name=user value=u><button type=button onclick=\"hits.push(user.value, this.type)\"></button></form>';
				var b = d.querySelector('button');
				b.addEventListener('click', () => hits.push('listener'));
				b.click();
				b.onclick = null;
				b.click();
				var c = b.cloneNode();
				c.setAttribute('onclick', 'hits.push(2)');
				c.click();
				return hits.join()"), "u,button,listener,listener,2");
		});

		test("elements attributes name", () -> {
			equals(run("d.innerHTML = '<i id=a></i><i id=b></i><button aria-controls=\"b a no\" popovertarget=a></button>';
				var b = d.lastChild, list = b.ariaControlsElements;
				var out = [list.map(e => e.id), list === b.ariaControlsElements, b.popoverTargetElement.id, b.ariaOwnsElements];
				b.ariaControlsElements = [d.firstChild];
				out.push(b.getAttribute('aria-controls') === '', b.ariaControlsElements.length);
				b.ariaControlsElements = null;
				return out.concat(b.hasAttribute('aria-controls')).join()"), "b,a,true,a,,true,1,false");
		});

		test("innerText, as rendered", () -> {
			equals(run("d.innerHTML = '<p>a  <b> b</b><p>c<br>d<span hidden>x</span><table><tr><td>e<td>f</table>';
				return d.innerText"), "a b\n\nc\nd\n\ne\tf");
			equals(run("d.innerText = 'a' + String.fromCharCode(10) + 'b<'; return d.innerHTML"), "a<br>b&lt;");
		});

		test("a rule's selector changed again and again; insets as given", () -> {
			equals(run("d.innerHTML = '<style>.no { color: rgb(1, 2, 3) }</style><p></p>';
				var rule = d.firstChild.sheet.cssRules[0], p = getComputedStyle(d.lastChild);
				return ['p', '.no', 'p', 'i'].map(s => { rule.selectorText = s; return p.color === 'rgb(1, 2, 3)' }).join()"), "true,false,true,false");
			equals(run("d.style.cssText = 'position: relative; width: 200px; top: 1px; bottom: 3px; left: calc(10% - 1px)';
				var s = getComputedStyle(d);
				return [s.top, s.bottom, s.right === '-' + s.left].join()"), "1px,3px,true");
		});

		test("selector fast paths, AST cache, and live id/window-name index", () -> {
			equals(run("d.innerHTML = '<ul id=list><li class=\"a b\" data-k=\"v1\"><input type=\"checkbox\" id=c1 class=toggle></li><li class=\"a\" data-k=\"v2\" id=dup></li><li id=dup class=b></li></ul>';
				var c1 = document.getElementById('c1');
				var out = [
					d.querySelector('#c1') === c1,
					d.querySelector('.toggle') === c1,
					d.querySelector('.a.b').getAttribute('data-k'),
					d.querySelector('li.a').getAttribute('data-k'),
					d.querySelectorAll('.a').length,
					d.querySelectorAll('li').length,
					d.querySelector('[data-k=\"v2\"]').id,
					d.querySelector('input[type=\"CHECKBOX\"]') === c1,
					c1.matches('input.toggle'),
					c1.closest('li.a.b').getAttribute('data-k'),
					document.getElementById('dup').getAttribute('data-k')
				];
				document.getElementById('dup').remove();
				out.push(document.getElementById('dup').className);
				c1.id = 'c2';
				out.push(document.getElementById('c1') === null, document.getElementById('c2') === c1);
				return out.join()"), "true,true,v1,v1,2,3,dup,true,true,v1,v2,b,true,true");
		});

		test("attributes reflected: URLs resolved, enumerated ones limited, a span clamped", () -> {
			equals(run("d.innerHTML = '<img src=https://x.y/b/../a.png crossorigin=x><table><td colspan=5000 scope=no>';
				var i = d.firstChild, c = d.querySelector('td');
				return [i.src, i.crossOrigin, i.loading, c.colSpan, c.scope === ''].join()"),
				"https://x.y/a.png,anonymous,eager,1000,true");
		});

		test("a table's rows: its thead's, its tbody's, its tfoot's", () -> {
			equals(run("d.innerHTML = '<table><tfoot><tr id=c><tbody><tr id=b><thead><tr id=a></table>';
				var t = d.firstChild, r = t.insertRow(1);
				r.insertCell().id = 'x';
				return [[...t.rows].map(r => r.id || r.cells[0].id), r.rowIndex, r.sectionRowIndex, r.parentNode.localName, t.createCaption() === t.firstChild].join()"),
				"a,x,b,c,1,0,tbody,true");
		});

		test("popovers: removed while open, hints beside autos, a button's command", () -> {
			Builtins.installDomForms();
			equals(run("d.innerHTML = '<p popover id=a></p><p popover id=b></p><p popover=hint id=h></p><button commandfor=a command=show-popover></button>';
				var [a, b, h, button] = d.children, open = () => [a, b, h].filter(e => e.matches(':popover-open')).map(e => e.id).join('');
				var out = [], log = x => out.push(open() || x);
				button.click(); log();
				h.showPopover(); log();
				b.showPopover(); log();
				b.remove(); log('none');
				return out.join()"), "a,ah,b,none");
		});

		test("details of one name: one open", () -> {
			equals(run("d.innerHTML = '<details name=n open></details><details name=n></details>';
				d.lastChild.open = true;
				return [d.firstChild.open, d.lastChild.open].join()"), "false,true");
		});
	});
}
