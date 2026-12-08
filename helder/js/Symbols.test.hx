package helder.js;

import helder.js.eval.Eval;
import helder.tools.test.Test;

function tests() {
	describe("Symbols & Named.only under eval", () -> {
		test("Symbol.for and Symbol.keyFor global registry semantics", () -> {
			Builtins.init();
			Builtins.installRegExp();
			var res:String = Eval.script("
				(function() {
					if (typeof Symbol.for !== 'function') return 'no-for';
					if (typeof Symbol.keyFor !== 'function') return 'no-keyFor';
					var a = Symbol.for('react.transitional.element');
					var b = Symbol.for('react.transitional.element');
					if (a !== b) return 'not-same';
					if (typeof a !== 'symbol') return 'not-symbol:' + typeof a;
					if (a.description !== 'react.transitional.element') return 'bad-desc:' + a.description;
					if (Symbol.keyFor(a) !== 'react.transitional.element') return 'bad-keyFor:' + Symbol.keyFor(a);

					var local = Symbol('react.transitional.element');
					if (local === a) return 'local-collided';
					if (Symbol.keyFor(local) !== undefined) return 'local-in-registry';

					// ToString coercion on undefined
					var u = Symbol.for(undefined);
					if (u !== Symbol.for('undefined')) return 'undef-coerce';
					if (Symbol.keyFor(u) !== 'undefined') return 'undef-keyFor';

					// Non-symbol throws TypeError
					var threw = false;
					try { Symbol.keyFor('not-a-symbol'); } catch (e) { threw = e instanceof TypeError; }
					if (!threw) return 'keyFor-no-typeerror';

					return 'ok';
				})()
			");
			equals(res, "ok");
		});

		test("String.prototype.match and replace are exposed under eval", () -> {
			Builtins.init();
			Builtins.installRegExp();
			var res:String = Eval.script("
				(function() {
					if (typeof ''.match !== 'function') return 'no-match';
					if (typeof ''.replace !== 'function') return 'no-replace';
					var m = 'foo=1; bar=2'.match(/(?:^|; )bar=([^;]*)/);
					if (!m || m[1] !== '2') return 'bad-match';
					var r = 'https://github.githubassets.com/assets/wp-runtime.js'.replace(/\\/[^\\/]+$/, '/');
					if (r !== 'https://github.githubassets.com/assets/') return 'bad-replace:' + r;
					return 'ok';
				})()
			");
			equals(res, "ok");
		});
	});
}
