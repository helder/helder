package helder.js.dom;

import helder.js.Builtins;
import helder.js.eval.Eval;
import helder.tools.test.Test;

function initCookies(url:String = "https://sub.example.com/a/b/page.html"):String {
	Builtins.init();
	Builtins.installDom();
	Builtins.installDomLocation();
	Builtins.installDomCookie();
	var prev = Dom.document.url;
	Dom.document.url = url;
	return prev;
}

function tests() {
	describe("Cookies (RFC 6265bis document.cookie)", () -> {
		test("Basic set/read, SP/HTAB trimming, nameless/valueless cookies, and CTL rejection", () -> {
			var prev = initCookies();
			try {
				var res:String = Eval.script("
					(function() {
						if (document.cookie !== '') return 'init-not-empty:' + document.cookie;
						document.cookie = '  foo  = \t bar \t ';
						if (document.cookie !== 'foo=bar') return 'trim:' + document.cookie;

						// HTAB inside name/value is accepted per RFC 6265bis
						document.cookie = 'a\\tb=c\\td';
						if (document.cookie.indexOf('a\\tb=c\\td') < 0) return 'htab:' + document.cookie;

						// CTL chars (0x00-0x08, 0x0A-0x1F, 0x7F) rejected
						document.cookie = 'bad\\x00=1';
						document.cookie = 'bad\\x07=1';
						document.cookie = 'bad\\x0a=1';
						document.cookie = 'bad\\x0d=1';
						document.cookie = 'bad\\x1f=1';
						document.cookie = 'bad\\x7f=1';
						if (document.cookie.indexOf('bad') >= 0) return 'ctl:' + document.cookie;

						// Empty name & value ignored
						document.cookie = '';
						document.cookie = '=';
						document.cookie = '   =   ';
						document.cookie = '; Path=/';

						// Valueless and nameless cookies
						document.cookie = 'emptyval=';
						if (document.cookie.indexOf('emptyval=') < 0) return 'emptyval:' + document.cookie;
						document.cookie = 'namelessVal';
						if (document.cookie.indexOf('namelessVal') < 0) return 'nameless:' + document.cookie;
						document.cookie = '=nameless2';
						if (document.cookie.indexOf('nameless2') < 0 || document.cookie.indexOf('namelessVal') >= 0) return 'nameless-overwrite:' + document.cookie;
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

		test("Path matching, defaultPath, non-ASCII Path rejection, and longest-path sorting", () -> {
			var prev = initCookies("https://example.com/a/b/page.html");
			try {
				var res:String = Eval.script("
					(function() {
						// Default path is /a/b
						document.cookie = 'def=1';
						// Root path
						document.cookie = 'root=2; Path=/';
						// Non-matching path
						document.cookie = 'other=3; Path=/other';
						// Segment boundary mismatch (/a/b does not match /a/bc)
						document.cookie = 'seg=4; Path=/a/bc';
						// Longest path first: def (/a/b) before root (/)
						if (document.cookie !== 'def=1; root=2') return 'order:' + document.cookie;

						// Winning non-ASCII Path is rejected
						document.cookie = 'badpath=1; Path=/a/\\u4e2d';
						if (document.cookie.indexOf('badpath') >= 0) return 'nonascii-path:' + document.cookie;

						// Non-ASCII Path overridden by later valid ASCII Path is accepted
						document.cookie = 'okpath=1; Path=/a/\\u4e2d; Path=/a';
						if (document.cookie.indexOf('okpath=1') < 0) return 'overridden-path:' + document.cookie;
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

		test("Domain matching, IP addresses, Secure origins, Leave Secure Cookies Alone, HttpOnly, SameSite", () -> {
			var prev = initCookies("https://sub.example.com/");
			try {
				var res:String = Eval.script("
					(function() {
						document.cookie = 'd1=1; Domain=example.com';
						document.cookie = 'd2=2; Domain=.example.com';
						document.cookie = 'bad1=1; Domain=other.com';
						document.cookie = 'bad2=1; Domain=..example.com';
						document.cookie = 'bad3=1; Domain=ex\\u00e4mple.com';
						document.cookie = 'sec=ok; Secure; SameSite=None';
						document.cookie = 'badss=1; SameSite=None';
						document.cookie = 'badhttp=1; HttpOnly';
						var c = document.cookie;
						if (c.indexOf('d1=1') < 0 || c.indexOf('d2=2') < 0 || c.indexOf('sec=ok') < 0) return 'missing:' + c;
						if (c.indexOf('bad') >= 0) return 'unexpected:' + c;
						return 'ok';
					})()
				");
				equals(res, "ok");

				// Switch to non-secure http://sub.example.com/ on the SAME document:
				// Secure cookie is hidden AND cannot be overwritten or deleted!
				Dom.document.url = "http://sub.example.com/";
				var res2:String = Eval.script("
					(function() {
						if (document.cookie.indexOf('sec=') >= 0) return 'sec-leaked:' + document.cookie;
						// Attempt to overwrite or delete Secure cookie from insecure origin
						document.cookie = 'sec=hijacked';
						document.cookie = 'sec=; Max-Age=0';
						document.cookie = 'insec_s=1; Secure';
						if (document.cookie.indexOf('insec_s') >= 0) return 'insec-set-secure:' + document.cookie;
						return 'ok';
					})()
				");
				equals(res2, "ok");

				// Switch back to https://sub.example.com/: Secure cookie must still be intact!
				Dom.document.url = "https://sub.example.com/";
				var res3:String = Eval.script("document.cookie.indexOf('sec=ok') >= 0 ? 'ok' : document.cookie");
				equals(res3, "ok");

				// Localhost is a potentially trustworthy (secure) origin
				Dom.document.url = "http://localhost:8080/";
				var res4:String = Eval.script("
					(function() {
						document.cookie = 'loc=1; Secure';
						return document.cookie === 'loc=1' ? 'ok' : document.cookie;
					})()
				");
				equals(res4, "ok");
			} catch (e:Dynamic) {
				Dom.document.url = prev;
				throw e;
			}
			Dom.document.url = prev;
		});

		test("Expires, Max-Age, prefixes (__Secure-, __Host-, __Http-), 4096-byte limit, and cookie-averse docs", () -> {
			var prev = initCookies("https://example.com/dir/page.html");
			try {
				var res:String = Eval.script("
					(function() {
						// Expires & Max-Age deletion
						document.cookie = 'e1=1; Expires=Fri, 01 Jan 2038 00:00:00 GMT';
						document.cookie = 'e2=2; Expires=Thu Apr 10 1980 16:33:12 GMT-0700 (Pacific Daylight Time)';
						document.cookie = 'e3=3; Expires=Thu, 10 Apr 1980 16:33:12 GMT; Max-Age=1000';
						document.cookie = 'e4=4; Expires=Fri Jan 01 03:14:07 2038';
						if (document.cookie.indexOf('e1=1') < 0 || document.cookie.indexOf('e2=') >= 0 || document.cookie.indexOf('e3=3') < 0 || document.cookie.indexOf('e4=4') < 0)
							return 'expires:' + document.cookie;
						document.cookie = 'e1=x; Max-Age=0';
						if (document.cookie.indexOf('e1=') >= 0) return 'maxage-del:' + document.cookie;

						// Prefixes
						document.cookie = '__Secure-ok=1; Secure';
						document.cookie = '__Secure-bad=1';
						document.cookie = '__Host-ok=1; Secure; Path=/';
						document.cookie = '__Host-nopath=1; Secure';
						document.cookie = '__Host-dom=1; Secure; Path=/; Domain=example.com';
						document.cookie = '__Http-bad=1; Secure; Path=/';
						document.cookie = '__Host-Http-bad=1; Secure; Path=/';
						document.cookie = '__Host-nameless; Secure; Path=/';
						var c = document.cookie;
						if (c.indexOf('__Secure-ok=1') < 0 || c.indexOf('__Host-ok=1') < 0) return 'prefix-ok:' + c;
						if (c.indexOf('-bad') >= 0 || c.indexOf('-nopath') >= 0 || c.indexOf('-dom') >= 0 || c.indexOf('nameless') >= 0) return 'prefix-bad:' + c;

						// 4096-byte size limit
						var v4094 = 'x'.repeat(4094);
						document.cookie = 'ab=' + v4094;
						if (document.cookie.indexOf('ab=') < 0) return '4096-exact';
						document.cookie = 'abc=' + v4094;
						if (document.cookie.indexOf('abc=') >= 0) return '4097-accepted';

						// Cookie-averse detached document
						var d2 = document.implementation.createHTMLDocument('detached');
						d2.cookie = 'nope=1';
						if (d2.cookie !== '') return 'detached:' + d2.cookie;
						return 'ok';
					})()
				");
				equals(res, "ok");

				// Explicit Path=/ check for __Host- even when document URL is at root (defaultPath == '/')
				Dom.document.url = "https://host-explicit.example.org/";
				var resRoot:String = Eval.script("
					(function() {
						document.cookie = '__Host-implicit=1; Secure';
						if (document.cookie !== '') return 'implicit-host:' + document.cookie;
						document.cookie = '__Host-explicit=1; Secure; Path=/';
						return document.cookie === '__Host-explicit=1' ? 'ok' : document.cookie;
					})()
				");
				equals(resRoot, "ok");
			} catch (e:Dynamic) {
				Dom.document.url = prev;
				throw e;
			}
			Dom.document.url = prev;
		});

		test("document.cookie always returns a string supporting .match() and .replace()", () -> {
			Builtins.installRegExp();
			var prev = initCookies("https://github.com/");
			try {
				var res:String = Eval.script("
					(function() {
						if (typeof document.cookie !== 'string') return 'not-string:' + typeof document.cookie;
						if (document.cookie.match(/foo/) !== null) return 'non-null-match';
						document.cookie = 'tz=UTC; path=/; secure';
						var m = document.cookie.match(/(?:^|; )tz=([^;]*)/);
						if (!m || m[1] !== 'UTC') return 'match-failed:' + document.cookie;
						var detached = document.implementation.createHTMLDocument('d');
						if (typeof detached.cookie !== 'string' || detached.cookie.match(/x/) !== null) return 'detached-match-failed';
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
	});
}
