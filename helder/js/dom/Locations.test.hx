package helder.js.dom;

import helder.js.Builtins;
import helder.js.eval.Eval;
import helder.tools.test.Test;

function initLocations(url:String = "https://example.com:8443/a/b?q=1#top"):String {
	Builtins.init();
	Builtins.installReflect();
	Builtins.installDom();
	Builtins.installDomLocation();
	var prev = Dom.document.url;
	Dom.document.url = url;
	return prev;
}

function tests() {
	describe("Location & History (HTML 7.2.4 / 7.2.5)", () -> {
		test("Location getters, unforgeable descriptors, valueOf, toString, Symbol.toPrimitive, preventExtensions", () -> {
			var prev = initLocations();
			try {
				var res:String = Eval.script("
					(function() {
						if (window.location !== document.location) return 'identity';
						if (document.implementation.createHTMLDocument('x').location !== null) return 'detached-loc';
						if (location.href !== 'https://example.com:8443/a/b?q=1#top') return 'href:' + location.href;
						if (location.origin !== 'https://example.com:8443') return 'origin:' + location.origin;
						if (location.protocol !== 'https:') return 'protocol:' + location.protocol;
						if (location.host !== 'example.com:8443') return 'host:' + location.host;
						if (location.hostname !== 'example.com') return 'hostname:' + location.hostname;
						if (location.port !== '8443') return 'port:' + location.port;
						if (location.pathname !== '/a/b') return 'pathname:' + location.pathname;
						if (location.search !== '?q=1') return 'search:' + location.search;
						if (location.hash !== '#top') return 'hash:' + location.hash;
						if (location.toString() !== location.href) return 'toString';
						if (location.valueOf() !== location) return 'valueOf';
						if (location[Symbol.toPrimitive] !== undefined) return 'toPrimitive';
						if ('toJSON' in location) return 'toJSON';

						// Unforgeable own properties, not on Location.prototype
						if (Object.getOwnPropertyDescriptor(Location.prototype, 'href') !== undefined) return 'proto-href';
						var d = Object.getOwnPropertyDescriptor(location, 'href');
						if (!d || d.configurable !== false || typeof d.get !== 'function') return 'own-href';

						// [[PreventExtensions]] returns false, Object.preventExtensions throws TypeError
						if (Reflect.preventExtensions(location) !== false) return 'reflect-pe';
						var peThrew = false;
						try { Object.preventExtensions(location); } catch (e) { peThrew = e instanceof TypeError; }
						if (!peThrew) return 'obj-pe';

						// ancestorOrigins is an iterable DOMStringList
						if (!(location.ancestorOrigins instanceof DOMStringList)) return 'ao-proto';
						if (location.ancestorOrigins.length !== 0 || location.ancestorOrigins.item(0) !== null || location.ancestorOrigins.contains('x')) return 'ao-api';
						if (Array.from(location.ancestorOrigins).length !== 0) return 'ao-iter';
						return 'ok';
					})()
				");
				equals(res, "ok");
			} catch (e:Dynamic) {
				Dom.document.url = prev;
				throw e;
			}
			Dom.document.url = prev;
		});

		test("Location protocol SyntaxError validation, hash navigation + hashchange, assign/replace invalid URL", () -> {
			var prev = initLocations("https://example.com/dir/page.html");
			try {
				var res:String = Eval.script("
					(function() {
						// Invalid schemes throw SyntaxError
						for (var bad of ['', ':', ' ', '\\x00', '1abc', 'a!b']) {
							var threw = false;
							try { location.protocol = bad; } catch (e) { threw = e.name === 'SyntaxError'; }
							if (!threw) return 'bad-proto:' + JSON.stringify(bad);
						}
						// Valid non-HTTP(S) scheme does not throw
						location.protocol = 'ftp';
						if (location.protocol !== 'https:') return 'non-http-proto';

						// assign / replace with unparseable URL throw SyntaxError
						var aThrew = false, rThrew = false;
						try { location.assign('http://:'); } catch (e) { aThrew = e.name === 'SyntaxError'; }
						try { location.replace('//'); } catch (e) { rThrew = e.name === 'SyntaxError'; }
						if (!aThrew || !rThrew) return 'assign-replace-syntax';

						// Hash change updates URL and fires hashchange event
						var fired = null;
						var onHash = function(ev) { fired = ev.oldURL + '->' + ev.newURL; };
						window.addEventListener('hashchange', onHash);
						location.hash = 'sec 1';
						window.removeEventListener('hashchange', onHash);
						if (location.hash !== '#sec%201') return 'hash-encode:' + location.hash;
						if (fired !== 'https://example.com/dir/page.html->https://example.com/dir/page.html#sec%201') return 'hashchange:' + fired;
						location.replace('#sec2');
						if (location.hash !== '#sec2') return 'replace-hash:' + location.hash;
						return 'ok';
					})()
				");
				equals(res, "ok");
			} catch (e:Dynamic) {
				Dom.document.url = prev;
				throw e;
			}
			Dom.document.url = prev;
		});

		test("Iframe Location without browsing context is a no-op and maintains 1:1 Window identity", () -> {
			var prev = initLocations("https://example.com/");
			try {
				var res:String = Eval.script("
					(function() {
						var frame = document.createElement('iframe');
						if (frame.contentWindow !== null) return 'disconnected-win';
						document.body.appendChild(frame);
						var win = frame.contentWindow;
						var loc = win.location;
						if (!win || !loc || loc.href !== 'about:blank') return 'connected-loc';
						frame.remove();
						if (frame.contentWindow !== null) return 'removed-win';
						if (win.location !== loc) return 'identity-after-remove';
						if (loc.origin !== 'null' || loc.href !== 'about:blank' || loc.pathname !== 'blank') return 'getters';
						// All setters and navigation methods must be no-ops without throwing
						loc.href = 'http://test:test/';
						loc.protocol = ':::';
						loc.host = 'example.com';
						loc.hostname = 'example.com';
						loc.port = '80';
						loc.pathname = '/x';
						loc.search = '?a=1';
						loc.hash = '#h';
						loc.assign('http://test:test/');
						loc.replace('http://test:test/');
						loc.reload();
						if (loc.href !== 'about:blank' || loc.hash !== '' || loc.ancestorOrigins.length !== 0) return 'mutated';
						return 'ok';
					})()
				");
				equals(res, "ok");
			} catch (e:Dynamic) {
				Dom.document.url = prev;
				throw e;
			}
			Dom.document.url = prev;
		});

		test("History pushState/replaceState and Node.baseURI with <base href>", () -> {
			var prev = initLocations("https://example.com/a/b.html");
			try {
				var res:String = Eval.script("
					(function() {
						var initLen = history.length;
						history.pushState({n: 1}, '', '/a/c.html?x=2');
						if (history.length !== initLen + 1 || history.state.n !== 1 || location.pathname !== '/a/c.html' || location.search !== '?x=2') return 'push';
						history.replaceState({n: 2}, '', '#done');
						if (history.length !== initLen + 1 || history.state.n !== 2 || location.hash !== '#done') return 'replace';
						history.scrollRestoration = 'manual';
						if (history.scrollRestoration !== 'manual') return 'restoration';
						history.scrollRestoration = 'auto';

						var base = document.createElement('base');
						base.setAttribute('href', 'https://cdn.example.com/assets/');
						document.head.appendChild(base);
						var bUri = document.baseURI;
						base.remove();
						if (bUri !== 'https://cdn.example.com/assets/') return 'baseURI:' + bUri;
						return 'ok';
					})()
				");
				equals(res, "ok");
			} catch (e:Dynamic) {
				Dom.document.url = prev;
				throw e;
			}
			Dom.document.url = prev;
		});

		test("document.domain, DOMTokenList.supports, navigator.sendBeacon, and error-handler re-entrancy", () -> {
			var prev = initLocations("https://sub.example.com/page");
			Builtins.installNavigator();
			try {
				var res:String = Eval.script("
					(function() {
						if (document.domain !== 'sub.example.com') return 'domain-get:' + document.domain;
						document.domain = 'example.com';
						if (document.domain !== 'example.com') return 'domain-relax:' + document.domain;
						var secErr = false;
						try { document.domain = 'other.org'; } catch (e) { secErr = e && e.name === 'SecurityError'; }
						if (!secErr) return 'domain-sec';

						var link = document.createElement('link');
						if (!link.relList.supports('stylesheet') || !link.relList.supports('modulepreload') || !link.relList.supports('PRELOAD')) return 'rel-true';
						if (link.relList.supports('not-a-real-rel')) return 'rel-false';
						var clsErr = false;
						try { link.classList.supports('x'); } catch (e) { clsErr = e instanceof TypeError; }
						if (!clsErr) return 'classList-supports';

						if (typeof navigator.sendBeacon !== 'function') return 'no-sendBeacon';
						var beaconErr = false;
						try { navigator.sendBeacon('ftp://example.com/x'); } catch (e) { beaconErr = e instanceof TypeError; }
						if (!beaconErr) return 'beacon-scheme';
						return 'ok';
					})()
				");
				equals(res, "ok");

				// Verify Dom.report re-entrancy guard prevents stack overflow if an error listener throws
				var count = 0;
				Eval.script("
					window.__errCount = 0;
					window.__reentHandler = function() {
						window.__errCount++;
						throw new Error('boom-inside-error-listener');
					};
					window.addEventListener('error', window.__reentHandler);
				");
				Dom.report(helder.js.Builtins.makeError("Error", "initial"));
				var errCount:Int = Std.int(Eval.script("
					(function() {
						window.removeEventListener('error', window.__reentHandler);
						return window.__errCount;
					})()
				"));
				equals(errCount, 1);
			} catch (e:Dynamic) {
				Dom.document.url = prev;
				throw e;
			}
			Dom.document.url = prev;
		});
	});
}
