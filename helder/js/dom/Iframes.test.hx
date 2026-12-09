package helder.js.dom;

import helder.js.Promises;
import helder.js.eval.Eval;
import helder.js.eval.Scripts;
import helder.tools.test.Test;

// a page's scripts run until nothing is left to do: its log
private function page(html:String, url = "https://site.test/dir/page"):String {
	Promises.eventHost = null;
	Scripts.load('<!doctype html><script>var log = []</script>$html', url, u -> switch u {
		case "https://site.test/dir/lib.js": "var lib = 'lib' + typeof parentOnly";
		case "https://site.test/dir/m.js": "export const m = window.name";
		case _: null;
	});
	Promises.runEventLoop();
	return Eval.run("log.join('|')");
}

function tests() {
	describe("iframes", () -> {
		var host = null;
		beforeEach(() -> {
			host = Promises.eventHost;
			Iframes.fetch = null;
		});
		afterEach(() -> {
			Promises.eventHost = host;
			Dom.adopt(new helder.engine.dom.DOMImplementation().createHTMLDocument());
		});

		test("about:blank: a window and a document at once, gone with the element", () -> {
			equals(page("<body><script>
				var f = document.createElement('iframe');
				log.push(f.contentWindow, f.contentDocument, length);
				f.name = 'kid';
				f.onload = e => log.push('load', e.isTrusted);
				document.body.append(f);
				var w = f.contentWindow, d = f.contentDocument;
				log.push(w.document === d, d.defaultView === w, d.body.localName, d.URL, d.baseURI, w.origin);
				log.push(w.parent === window, w.top === window, w.frameElement === f, w.self === w, w instanceof Window);
				log.push(length, window[0] === w, frames.kid === w, kid === w, frames === window, w.length, w.name);
				log.push(parent === window, top === window, frameElement, closed);
				setTimeout(() => {
					f.remove();
					log.push(f.contentWindow, w.closed, w.parent, w.top, length, 0 in window, typeof kid);
				});
			</script>"),
				"||0|load|true|true|true|body|about:blank|https://site.test/dir/page|https://site.test|true|true|true|true|true|1|true|true|true|true|0|kid|true|true||false||true|||0|false|undefined");
		});

		test("srcdoc: scripts in globals of their own, loaded before the page", () -> {
			equals(page("<script>var parentOnly = 1; let shared = 'page'</script>
				<iframe name=kid onload='log.push(\"frame load\")' srcdoc=\"<body onload='parent.log.push(`body `+(this===window))'><p id=x>hi</p>
					<script>var leaked = 1; let shared = 'frame'; window.prop = 2; top.log.push(typeof parentOnly, document.currentScript.ownerDocument === document, x.textContent, this === window, location.href)</script>
					<script src=lib.js></script>
					<script type=module>import {m} from './m.js'; parent.log.push(m, lib)</script>
					<script>addEventListener('DOMContentLoaded', () => parent.log.push('ready ' + shared)); eval('var direct = 3'); function f() { var local = 5; return eval('local') } parent.log.push(direct + f(), new Text('a').ownerDocument === document)</script>\"></iframe>
				<script>
					addEventListener('load', () => log.push('page load', typeof leaked, typeof prop, typeof direct, shared, kid.leaked, kid.prop, kid.document.querySelector('p').textContent));
				</script>"),
				"undefined|true|hi|true|about:srcdoc|8|true|kid|libundefined|ready frame|body true|frame load|page load|undefined|undefined|undefined|page|1|2|hi");
		});

		test("postMessage both ways: data cloned, origin, source, target origins", () -> {
			equals(page("<iframe srcdoc=\"<script>
					onmessage = e => { e.data.n++; parent.log.push(e.origin, e.source === parent, e.target === window); e.source.postMessage(e.data, e.origin) };
					parent.postMessage('no', 'https://other.test'); parent.postMessage('hello', '*')</script>\"></iframe>
				<script>
					var sent = {n: 1}, f = document.querySelector('iframe');
					addEventListener('message', e => {
						log.push(JSON.stringify(e.data), e.origin, e.source === f.contentWindow, e.isTrusted);
						if (e.data !== 'hello') return log.push(sent.n);
						f.contentWindow.postMessage('no', 'https://other.test');
						f.contentWindow.postMessage(sent, '/');
					});
				</script>"),
				"\"hello\"|https://site.test|true|true|https://site.test|true|true|{\"n\":2}|https://site.test|true|true|1");
		});

		test("another origin: no document, the few members HTML shows, no script run", () -> {
			equals(page("<iframe src='https://other.test/'></iframe><iframe sandbox='allow-scripts' srcdoc=\"<script>parent.log.push('ran')</script>\"></iframe>
				<iframe sandbox='allow-same-origin' srcdoc=\"<b>x</b><script>parent.log.push('ran')</script>\"></iframe>
				<script>
					var name = f => { try { return f() } catch (e) { return e.name } };
					onload = () => {
						for (const i of [0, 1]) {
							const f = document.querySelectorAll('iframe')[i], w = f.contentWindow;
							log.push(f.contentDocument, w === window[i], w.parent === window, w.closed, w.length, name(() => w.postMessage(1, '*')));
							log.push(name(() => w.document), name(() => w.location.href), name(() => { w.x = 1 }), name(() => 'x' in w), Object.getPrototypeOf(w));
						}
						log.push(window[2].document.body.textContent.startsWith('x'));
					};
				</script>"),
				"|true|true|false|0||SecurityError|SecurityError|SecurityError|SecurityError||"
				+ "|true|true|false|0||SecurityError|SecurityError|SecurityError|SecurityError||true");
		});

		test("eval, document.write, timers and errors are the frame's", () -> {
			equals(page("<body><script>
				var f = document.body.appendChild(document.createElement('iframe')), w = f.contentWindow;
				w.eval('var a = 1; function up() { return window.frameElement.localName }');
				log.push(typeof a, w.a, w.up());
				w.onerror = m => { log.push(m); return true };
				onerror = () => log.push('leaked');
				w.eval('setTimeout(() => { throw new Error(\"late\") })');
				w.setTimeout('b = 2');
				w.document.open();
				w.document.write('<p>one</p><script>parent.log.push(document.body.textContent.slice(0, 3)); throw new Error(\"now\")<\\/script>');
				w.document.close();
				f.onload = () => {
					log.push('load');
					w.document.write('<i>two</i>');
					w.document.close();
				};
				setTimeout(() => {
					log.push(w.document.body.textContent);
					log.push(typeof b, w.b);
					w.setInterval(() => log.push('tick'), 1);
					setTimeout(() => f.remove(), 0);
				}, 20);
			</script>").split("|tick").join(""), "undefined|1|iframe|one|Uncaught now|load|Uncaught late|two|undefined|2");
		});

		test("a navigation: the same window, a clean one; same-origin pages by fetch", () -> {
			Iframes.fetch = (u, done) -> switch u {
				case "https://site.test/dir/a": done("<p>a</p><script>var page = 'a'; let l = 1; setInterval(() => parent.log.push('old'), 1)</script>", []);
				case "https://site.test/b": done("<p>b</p><iframe src='/b'></iframe><script>let l = 2; parent.log.push(typeof page, location.pathname, length)</script>", []);
				case _:
			};
			equals(page("<iframe src=a></iframe><script>
				var f = document.querySelector('iframe'), w = f.contentWindow;
				f.onload = () => {
					log.push(f.contentDocument.URL, f.contentWindow === w);
					if (w.page === 'a') return w.location = '/b';
					if (f.contentDocument.URL === 'about:blank') return;
					setTimeout(() => f.src = 'about:blank', 5);
				};
			</script>"), "https://site.test/dir/a|true|undefined|/b|1|https://site.test/b|true|about:blank|true");
		});

		test("history and fragments are the frame's: its entries, popstate, hashchange", () -> {
			Iframes.fetch = (u, done) -> done("<p>a</p>", []);
			equals(page("<iframe src=a></iframe><script>
				document.querySelector('iframe').onload = () => {
					const w = frames[0], h = w.history;
					log.push(h === w.history, h !== history, h.length, h.state);
					w.onpopstate = e => log.push('pop ' + (e.state && e.state.n));
					w.onhashchange = e => log.push(e.newURL);
					h.pushState({n: 1}, '', 'b?x');
					h.replaceState({n: 2}, '', 'c');
					w.location.hash = 'd';
					log.push(h.length, w.location.pathname, location.pathname, history.length);
					h.back();
					setTimeout(() => log.push(h.state.n, w.location.href), 5);
				};
			</script>"), "true|true|1||pop null|https://site.test/dir/c#d|3|/dir/c|/dir/page|1|pop 2|https://site.test/dir/c|2|https://site.test/dir/c");
		});

		test("custom elements of its own, a template's contents' too", () -> {
			equals(page("<script>customElements.define('x-a', class extends HTMLElement {})</script>
				<iframe srcdoc=\"<x-a></x-a><template><x-b></x-b></template><script>
					customElements.define('x-b', class extends HTMLElement { connectedCallback() { parent.log.push('b', this.ownerDocument === document) } });
					customElements.define('x-a', class extends HTMLElement { constructor() { super(); parent.log.push('a') } });
					document.body.append(document.importNode(document.querySelector('template').content, true));
					parent.log.push(customElements !== parent.customElements);
				</script>\"></iframe>"), "a|b|true|true");
		});

		test("the built-ins it changes are its own while it runs, the page's after", () -> {
			equals(page("<script>var append = Element.prototype.append</script><iframe srcdoc=\"<script>
					var own = Element.prototype.append = function() {};
					Element.prototype.added = 1;
					function same() { return Element.prototype.append === own }
				</script>\"></iframe><script>
				onload = () => {
					const f = document.querySelector('iframe'), same = frames[0].same;
					log.push(Element.prototype.append === append, same(), Element.prototype.append === append);
					f.remove();
					log.push(Element.prototype.append === append, 'added' in f);
				};
			</script>"), "true|true|true|true|false");
		});

		test("frameset frames: nested browsing contexts, named targets, base target, relative urls", () -> {
			Iframes.fetch = (u, done) -> switch u {
				case "https://site.test/sub/nav.html":
					done('<base target="main"><a id=b href="b.html">b</a><a id=top href="/fs.html#sec" target="_top">t</a>', []);
				case "https://site.test/sub/a.html":
					done('<a id=c href="c.html">c</a>', []);
				case "https://site.test/sub/b.html":
					done('<p>B</p><a id=c href="c.html">c</a>', []);
				case "https://site.test/sub/c.html":
					done('<p>C</p>', []);
				case _:
			};
			Promises.eventHost = null;
			Scripts.load('<frameset rows="70,*"><frame name="nav" src="/sub/nav.html"><frame name="main" src="/sub/a.html"></frameset>', "https://site.test/fs.html", _ -> null);
			Promises.runEventLoop();
			equals(Eval.run("[frames.length, frames.nav === frames[0], frames.main === frames[1], frames.nav.document.URL, frames.main.document.URL].join('|')"),
				"2|true|true|https://site.test/sub/nav.html|https://site.test/sub/a.html");
			Eval.run("frames.nav.document.getElementById('b').click()");
			Promises.runEventLoop();
			equals(Eval.run("frames.main.document.URL + '|' + frames.main.document.body.textContent"), "https://site.test/sub/b.html|Bc");
			Eval.run("frames.main.document.getElementById('c').click()");
			Promises.runEventLoop();
			equals(Eval.run("frames.main.document.URL + '|' + frames.main.document.body.textContent"), "https://site.test/sub/c.html|C");
			Eval.run("frames.nav.document.getElementById('top').click()");
			Promises.runEventLoop();
			equals(Eval.run("location.href"), "https://site.test/fs.html#sec");
		});

		test("a javascript: link runs its script, the page and its frames'", () -> {
			Promises.eventHost = null;
			Scripts.load('<a id=a href="javascript:void(ran = 1 + 1)">a</a><iframe srcdoc="<a id=a href=\'javascript:void(ran = 3)\'>a</a>"></iframe>', "https://site.test/", _ -> null);
			Promises.runEventLoop();
			Eval.run("document.getElementById('a').click(); frames[0].document.getElementById('a').click()");
			Promises.runEventLoop();
			equals(Eval.run("[ran, frames[0].ran, location.href].join('|')"), "2|3|https://site.test/");
		});
	});
}
