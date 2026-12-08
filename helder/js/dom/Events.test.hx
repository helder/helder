package helder.js.dom;

import helder.engine.dom.AnimationEvent;
import helder.engine.dom.Event;
import helder.js.Builtins;
import helder.js.eval.Eval;
import helder.tools.test.Test;

function initDom() {
	Builtins.init();
	Builtins.installPromise();
	Builtins.installDom();
}

function tests() {
	describe("AnimationEvent (JS/DOM)", () -> {
		test("JS constructor exposes animationName, elapsedTime, pseudoElement and defaults", () -> {
			initDom();
			var res:String = Eval.script("
				(function() {
					var d = new AnimationEvent('animationstart');
					if (!(d instanceof AnimationEvent) || !(d instanceof Event)) return 'proto-default';
					if (d.type !== 'animationstart') return 'type:' + d.type;
					if (d.animationName !== '' || d.elapsedTime !== 0 || d.pseudoElement !== '') return 'defaults';

					var e = new AnimationEvent('animationend', {
						bubbles: true,
						cancelable: false,
						animationName: 'fadeIn',
						elapsedTime: 0.25,
						pseudoElement: '::before'
					});
					if (!(e instanceof AnimationEvent)) return 'proto';
					if (!e.bubbles || e.cancelable) return 'flags';
					if (e.animationName !== 'fadeIn') return 'name:' + e.animationName;
					if (e.elapsedTime !== 0.25) return 'elapsed:' + e.elapsedTime;
					if (e.pseudoElement !== '::before') return 'pseudo:' + e.pseudoElement;
					return 'ok';
				})()
			");
			equals(res, "ok");
		});

		test("engine-dispatched AnimationEvent wraps as JS AnimationEvent with fields intact", () -> {
			initDom();
			var setup:String = Eval.script("
				(function() {
					window.__animLog = [];
					var el = document.createElement('div');
					el.id = 'anim-target';
					document.body.appendChild(el);
					el.addEventListener('animationend', function(e) {
						window.__animLog.push({
							isAnim: e instanceof AnimationEvent,
							type: e.type,
							name: e.animationName,
							elapsed: e.elapsedTime,
							pseudo: e.pseudoElement,
							bubbles: e.bubbles
						});
					});
					return 'ready';
				})()
			");
			equals(setup, "ready");

			var target = Dom.document.getElementById("anim-target");
			equals(target != null, true);
			target.dispatchEvent(new AnimationEvent("animationend", {
				bubbles: true,
				cancelable: false,
				animationName: "heroReveal",
				elapsedTime: 0.5,
				pseudoElement: "::after"
			}));

			var check:String = Eval.script("
				(function() {
					var log = window.__animLog;
					if (!log || log.length !== 1) return 'len:' + (log ? log.length : -1);
					var r = log[0];
					if (!r.isAnim) return 'not-instanceof';
					if (r.type !== 'animationend') return 'type:' + r.type;
					if (r.name !== 'heroReveal') return 'name:' + r.name;
					if (r.elapsed !== 0.5) return 'elapsed:' + r.elapsed;
					if (r.pseudo !== '::after') return 'pseudo:' + r.pseudo;
					if (!r.bubbles) return 'bubbles';
					return 'ok';
				})()
			");
			equals(check, "ok");
		});

		test("a body's onload in markup is its window's", () -> {
			Eval.install();
			Dom.adopt(helder.engine.dom.Dom.parse("<body onload='seen = event.type + (this === window)'>"));
			equals(Eval.script("typeof window.onload"), "function");
			Dom.window.dispatchEvent(new Event("load"));
			equals(Eval.script("seen"), "loadtrue");
			Eval.script("seen = ''; window.onload = null");
			Dom.window.dispatchEvent(new Event("load"));
			equals(Eval.script("seen + document.body.onload"), "null");
		});
	});
}
