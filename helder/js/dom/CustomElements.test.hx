package helder.js.dom;

import helder.js.Builtins;
import helder.js.eval.Eval;
import helder.tools.test.Test;

function setup() {
	Builtins.init();
	Builtins.installDom();
	Builtins.installDomOpen();
	Builtins.installDomShadow();
	Builtins.installDomForms();
	Builtins.installDomCustom();
	Builtins.installDomXPath();
	@:privateAccess Builtins.publish();
}

function tests() {
	describe("CustomElements & DOM JS bindings", () -> {
		test("customized built-in elements, constructor, is attribute, and autonomous precedence", () -> {
			setup();
			var res:String = Eval.run("(() => {
				class MyBtn extends HTMLButtonElement {
					constructor() { super(); this.made = true; }
				}
				customElements.define('my-btn', MyBtn, { extends: 'button' });
				const a = new MyBtn();
				const b = document.createElement('button', { is: 'my-btn' });
				const c = document.createElement('div', { is: 'my-btn' });
				class AutoEl extends HTMLElement {}
				customElements.define('auto-el', AutoEl);
				const d = document.createElement('auto-el', { is: 'my-btn' });
				return [
					a instanceof MyBtn,
					a instanceof HTMLButtonElement,
					a.tagName,
					a.made,
					a.getAttribute('is') === null,
					b instanceof MyBtn,
					b.getAttribute('is'),
					c instanceof MyBtn,
					d instanceof AutoEl,
					d instanceof MyBtn,
					customElements.getName(MyBtn),
					customElements.getName(AutoEl)
				].join(',');
			})()");
			equals(res, "true,true,BUTTON,true,true,true,my-btn,false,true,false,my-btn,auto-el");
		});

		test("per-element CEReactions queue order and cloneNode upgrade", () -> {
			setup();
			var res:String = Eval.run("(() => {
				const log = [];
				class OrderEl extends HTMLElement {
					static get observedAttributes() { return ['a']; }
					constructor() { super(); log.push('ctor:' + this.id); }
					attributeChangedCallback(n, o, v) { log.push('attr:' + this.id + ':' + n + '=' + v); }
					connectedCallback() { log.push('conn:' + this.id); }
				}
				customElements.define('order-el', OrderEl);
				const host = document.createElement('div');
				host.innerHTML = '<order-el id=\"x\" a=\"1\"></order-el><order-el id=\"y\" a=\"2\"></order-el>';
				customElements.upgrade(host);
				const clone = host.cloneNode(true);
				return [
					log.join('|'),
					clone.firstChild instanceof OrderEl,
					clone.lastChild instanceof OrderEl
				].join(';;');
			})()");
			equals(res, "ctor:x|attr:x:a=1|ctor:y|attr:y:a=2|ctor:x|attr:x:a=1|ctor:y|attr:y:a=2;;true;;true");
		});

		test("CustomStateSet on ElementInternals.states", () -> {
			setup();
			var res:String = Eval.run("(() => {
				let internals;
				class StateEl extends HTMLElement {
					constructor() { super(); internals = this.attachInternals(); }
				}
				customElements.define('state-el', StateEl);
				const el = document.createElement('state-el');
				const s = internals.states;
				s.add('active');
				s.add('active');
				s.add('open');
				const entries = Array.from(s).join(',');
				const hasA = s.has('active');
				const delA = s.delete('active');
				const sizeAfter = s.size;
				s.clear();
				return [entries, hasA, delA, sizeAfter, s.size].join('|');
			})()");
			equals(res, "active,open|true|true|1|0");
		});

		test("connectedMoveCallback via moveBefore", () -> {
			setup();
			var res:String = Eval.run("(() => {
				const log = [];
				class MoveEl extends HTMLElement {
					connectedCallback() { log.push('conn'); }
					disconnectedCallback() { log.push('disc'); }
					connectedMoveCallback() { log.push('move'); }
				}
				customElements.define('move-el', MoveEl);
				const wrap = document.createElement('div');
				const a = document.createElement('span');
				const b = document.createElement('move-el');
				wrap.appendChild(a);
				wrap.appendChild(b);
				document.body.appendChild(wrap);
				wrap.moveBefore(b, a);
				document.body.removeChild(wrap);
				return log.join(',');
			})()");
			equals(res, "conn,move,disc");
		});

		test("form-associated custom elements callbacks and fieldset disabled propagation", () -> {
			setup();
			var res:String = Eval.run("(() => {
				const log = [];
				class FormEl extends HTMLElement {
					static get formAssociated() { return true; }
					constructor() { super(); this._i = this.attachInternals(); }
					formAssociatedCallback(f) { log.push('form:' + (f ? f.id : 'null')); }
					formDisabledCallback(d) { log.push('dis:' + d); }
				}
				customElements.define('form-el', FormEl);
				const form = document.createElement('form');
				form.id = 'f1';
				const fs = document.createElement('fieldset');
				const el = document.createElement('form-el');
				fs.appendChild(el);
				form.appendChild(fs);
				document.body.appendChild(form);
				fs.disabled = true;
				fs.disabled = false;
				const ownerId = el._i.form ? el._i.form.id : 'none';
				document.body.removeChild(form);
				return ownerId + '|' + log.join(',');
			})()");
			equals(res, "f1|form:f1,dis:true,dis:false");
		});

		test("ShadowRoot.customElementRegistry, getName TypeError, AbortSignal.abort(null)", () -> {
			setup();
			var res:String = Eval.run("(() => {
				const host = document.createElement('div');
				const sr = host.attachShadow({ mode: 'open' });
				let threw = false;
				try { customElements.getName(123); } catch (e) { threw = e instanceof TypeError; }
				const sig = AbortSignal.abort(null);
				return [
					sr.customElementRegistry === customElements,
					threw,
					sig.aborted,
					sig.reason === null
				].join(',');
			})()");
			equals(res, "true,true,true,true");
		});

		test(":defined once upgraded, :state() as its states are", () -> {
			setup();
			equals(Eval.run("(() => {
				const el = document.createElement('late-el'), out = [el.matches(':defined')];
				document.body.append(el);
				customElements.define('late-el', class extends HTMLElement { i = this.attachInternals() });
				out.push(el.matches(':defined'), el.matches(':state(on)'));
				el.i.states.add('on');
				out.push(el.matches(':state(on)'));
				el.remove();
				return out.join();
			})()"), "false,true,false,true");
		});
	});
}
