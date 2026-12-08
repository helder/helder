package helder.js.dom;

import helder.js.Builtins;
import helder.js.Promises;
import helder.js.eval.Eval;
import helder.tools.test.Test;

function initCssOm() {
	Builtins.init();
	Builtins.installPromise();
	Builtins.installDom();
	Builtins.installDomFrames();
	Builtins.installDomStyle();
	Builtins.installDomShadow();
}

function tests() {
	describe("CSSOM (JS/DOM)", () -> {
		test("CSS.escape and CSS.supports (2-arg and condition forms)", () -> {
			initCssOm();
			var res:String = Eval.script("
				(function() {
					if (Object.prototype.toString.call(CSS) !== '[object CSS]') return 'tag';
					var threw = false;
					try { new CSS(); } catch (e) { threw = e instanceof TypeError; }
					if (!threw) return 'non-constructible';
					if (CSS.escape('') !== '') return 'esc-empty';
					if (CSS.escape('-') !== '\\\\-') return 'esc-dash';
					if (CSS.escape('--foo') !== '--foo') return 'esc-custom';
					if (CSS.escape('0a') !== '\\\\30 a') return 'esc-digit';
					if (CSS.escape('-0a') !== '-\\\\30 a') return 'esc-dash-digit';
					if (CSS.escape('a:b.c') !== 'a\\\\:b\\\\.c') return 'esc-punct';
					if (CSS.escape('\\0') !== '\\uFFFD') return 'esc-null';
					if (CSS.escape('\\x01a') !== '\\\\1 a') return 'esc-ctrl';
					if (CSS.escape('caf\\u00e9') !== 'caf\\u00e9') return 'esc-nonascii';

					if (!CSS.supports('display', 'flex')) return 'sup-flex';
					if (CSS.supports('display', 'not-a-display')) return 'sup-bad-val';
					if (CSS.supports('not-a-prop', '1px')) return 'sup-bad-prop';
					if (CSS.supports('display', 'flex !important')) return 'sup-imp';
					if (!CSS.supports('--my-var', '123px')) return 'sup-custom';
					if (!CSS.supports('(display: grid) and (not (display: bogus))')) return 'sup-cond';
					if (!CSS.supports('display: block')) return 'sup-cond-bare';
					if (!CSS.supports('selector(div > span)')) return 'sup-selector';
					if (CSS.supports('selector(div >> span)')) return 'sup-bad-selector';
					return 'ok';
				})()
			");
			equals(res, "ok");
		});

		test("Constructable CSSStyleSheet, rules, MediaList, and adoptedStyleSheets interop", () -> {
			initCssOm();
			var res:String = Eval.script("
				(function() {
					var s = new CSSStyleSheet({media: 'screen, print', disabled: true});
					if (!(s instanceof CSSStyleSheet) || !(s instanceof StyleSheet)) return 'proto';
					if (s.type !== 'text/css' || !s.disabled || s.ownerNode !== null || s.ownerRule !== null || s.title !== null) return 'props';
					if (!(s.media instanceof MediaList) || s.media.length !== 2 || s.media[0] !== 'screen' || s.media.item(1) !== 'print') return 'media';
					s.media.appendMedium('speech');
					if (s.media.length !== 3 || s.media.mediaText !== 'screen, print, speech') return 'media-append';
					s.media.deleteMedium('print');
					if (s.media.mediaText !== 'screen, speech') return 'media-delete';

					var idx = s.insertRule('.a { color: red; }', 0);
					if (idx !== 0 || s.cssRules.length !== 1 || s.rules.length !== 1) return 'insert';
					var r = s.cssRules[0];
					if (!(r instanceof CSSStyleRule) || !(r instanceof CSSRule) || r.type !== CSSRule.STYLE_RULE) return 'rule-type';
					if (r.parentStyleSheet !== s || r.style.parentRule !== r) return 'rule-links';
					if (r.selectorText !== '.a' || r.style.color !== 'red') return 'rule-vals';
					r.selectorText = '.b';
					r.style.setProperty('background-color', 'blue');
					if (r.cssText !== '.b { color: red; background-color: blue; }') return 'rule-mut:' + r.cssText;

					var threwImport = false;
					try { s.insertRule('@import url(foo.css);'); } catch (e) { threwImport = e.name === 'SyntaxError'; }
					if (!threwImport) return 'import-err';

					var threwBase = false;
					try { new CSSStyleSheet({baseURL: 'https://test:test/'}); } catch (e) { threwBase = e.name === 'NotAllowedError'; }
					if (!threwBase) return 'base-err';

					s.replaceSync('@media screen { .x { margin: 10px; } }');
					if (s.cssRules.length !== 1) return 'replaceSync';
					var mr = s.cssRules[0];
					if (!(mr instanceof CSSMediaRule) || !(mr instanceof CSSConditionRule) || !(mr instanceof CSSGroupingRule)) return 'mr-proto';
					var nested = mr.cssRules[0];
					if (nested.parentRule !== mr || nested.parentStyleSheet !== s) return 'nested-links';

					s.replaceSync('p { color: green; }');
					if (mr.parentStyleSheet !== null || nested.parentStyleSheet !== null) return 'detach-old';

					document.adoptedStyleSheets = [s];
					if (document.adoptedStyleSheets.length !== 1 || document.adoptedStyleSheets[0] !== s) return 'doc-adopted';
					var host = document.createElement('div');
					var sr = host.attachShadow({mode: 'open'});
					sr.adoptedStyleSheets = [s];
					if (sr.adoptedStyleSheets.length !== 1 || sr.adoptedStyleSheets[0] !== s) return 'sr-adopted';
					document.adoptedStyleSheets = [];
					return 'ok';
				})()
			");
			equals(res, "ok");
		});

		test("Live <style> element sheet, document.styleSheets, and CSSRule subclasses", () -> {
			initCssOm();
			var res:String = Eval.script("
				(function() {
					var style = document.createElement('style');
					style.title = 'Main';
					style.textContent = [
						'@namespace svg url(\"http://www.w3.org/2000/svg\");',
						'@layer base, theme;',
						'@supports (display: grid) { div { display: grid; } }',
						'@keyframes spin { from { opacity: 0; } to { opacity: 1; } }',
						'@page :first { size: a4 landscape; margin: 10px 20px; }',
						'@font-face { font-family: \"Inter\"; src: url(https://example.com/inter.woff2); }',
						'@layer base { span { color: blue; } }',
						'@counter-style thumbs { system: cyclic; symbols: \"*\"; }',
						'@container (min-width: 400px) { .card { width: 100%; } }',
						'@scope (.card) { p { color: green; } }'
					].join('\\n');
					if (style.sheet !== null) return 'disconnected-sheet';
					document.head.appendChild(style);
					var sh = style.sheet;
					if (sh === null || sh.ownerNode !== style || sh.title !== 'Main') return 'attached-sheet';
					if (!(document.styleSheets instanceof StyleSheetList) || document.styleSheets.length < 1) return 'doc-sheets';
					if (document.styleSheets[document.styleSheets.length - 1] !== sh) return 'doc-sheet-identity';

					var rules = sh.cssRules;
					if (rules.length !== 10) return 'rule-count:' + rules.length;
					if (!(rules[0] instanceof CSSNamespaceRule) || rules[0].prefix !== 'svg' || rules[0].type !== CSSRule.NAMESPACE_RULE) return 'ns';
					if (!(rules[1] instanceof CSSLayerStatementRule) || rules[1].type !== 0 || rules[1].nameList.join(',') !== 'base,theme') return 'layer-stmt';
					if (!(rules[2] instanceof CSSSupportsRule) || rules[2].type !== CSSRule.SUPPORTS_RULE) return 'supports';
					if (!(rules[3] instanceof CSSKeyframesRule) || rules[3].name !== 'spin' || rules[3].length !== 2) return 'keyframes';
					if (rules[3].findRule('0%').keyText !== '0%' || rules[3][1].keyText !== '100%') return 'keyframe-find';
					if (!(rules[4] instanceof CSSPageRule) || rules[4].selectorText !== ':first' || !(rules[4].style instanceof CSSPageDescriptors)) return 'page';
					if (rules[4].style.size !== 'a4 landscape' || rules[4].style.marginTop !== '10px' || rules[4].style.marginRight !== '20px') return 'page-desc';
					if (!(rules[5] instanceof CSSFontFaceRule) || !(rules[5].style instanceof CSSFontFaceDescriptors)) return 'fontface';
					if (rules[5].style.src !== 'url(\"https://example.com/inter.woff2\")') return 'fontface-src:' + rules[5].style.src;
					if (!(rules[6] instanceof CSSLayerBlockRule) || rules[6].name !== 'base' || rules[6].type !== 0) return 'layer-block';
					if (!(rules[7] instanceof CSSCounterStyleRule) || rules[7].type !== CSSRule.COUNTER_STYLE_RULE || rules[7].name !== 'thumbs') return 'counter';
					if (!(rules[8] instanceof CSSContainerRule) || rules[8].type !== 0) return 'container';
					if (!(rules[9] instanceof CSSScopeRule) || rules[9].type !== 0) return 'scope';

					style.remove();
					if (style.sheet !== null || sh.ownerNode !== null) return 'removed-sheet';
					return 'ok';
				})()
			");
			equals(res, "ok");
		});

		test("CSSStyleDeclaration serialization (all shorthand, logical groups, custom props, iterator, getComputedStyle pseudo)", () -> {
			initCssOm();
			var res:String = Eval.script("
				(function() {
					var el = document.createElement('div');
					el.style.cssText = 'direction: ltr; all: inherit; unicode-bidi: plaintext;';
					if (el.style.cssText !== 'direction: ltr; all: inherit; unicode-bidi: plaintext;') return 'all-order:' + el.style.cssText;

					el.style.cssText = 'margin: 10px; margin-inline: 10px; margin-block: 10px; margin-inline-end: 10px; margin-bottom: 10px;';
					if (el.style.cssText.indexOf('margin: 10px') >= 0) return 'logical-interleave:' + el.style.cssText;

					el.style.cssText = '';
					el.style.setProperty('--a;b', 'hello');
					if (el.style.getPropertyValue('--a;b') !== 'hello') return 'custom-special';

					el.style.cssText = 'color: red; width: 10px;';
					var props = [];
					for (var p of el.style) props.push(p);
					if (props.join(',') !== 'color,width') return 'iter:' + props.join(',');

					if (getComputedStyle(el, '::invalid-pseudo').length !== 0) return 'pseudo-invalid';
					if (getComputedStyle(el, '::before(bad)').length !== 0) return 'pseudo-fn-invalid';
					if (getComputedStyle(el, '::before').length === 0) return 'pseudo-valid';
					if (getComputedStyle(el, '::highlight(foo)').length === 0) return 'pseudo-highlight';
					if (getComputedStyle(el, '::picker(div)').length !== 0) return 'picker-div';
					if (getComputedStyle(el, '::picker(select)').length === 0) return 'picker-select';

					// Whitespace-only custom property value
					el.style.cssText = '';
					el.style.setProperty('--ws', ' ');
					if (el.style.getPropertyValue('--ws') !== ' ') return 'ws-custom:' + JSON.stringify(el.style.getPropertyValue('--ws'));

					// all shorthand excludes internal -helder-* and page-break-* aliases
					el.style.cssText = 'all: initial;';
					for (var i = 0; i < el.style.length; i++) {
						var pn = el.style[i];
						if (pn.indexOf('-helder-') === 0 || pn.indexOf('page-break-') === 0) return 'all-leak:' + pn;
					}
					return 'ok';
				})()
			");
			equals(res, "ok");
		});

		test("Layout-backed getComputedStyle, scroll-behavior, and CSSFontFeatureValuesRule", () -> {
			initCssOm();
			var res:String = Eval.script("
				(function() {
					var s = document.createElement('style');
					s.textContent = '@font-feature-values MyFont { @styleset { nice: 1 2; } } #t { width: 200px; height: 80px; padding: 10px; scroll-behavior: smooth; }';
					document.head.appendChild(s);
					var div = document.createElement('div');
					div.id = 't';
					document.body.appendChild(div);

					var cs = getComputedStyle(div);
					if (cs.width !== '200px' || cs.height !== '80px' || cs.paddingTop !== '10px') return 'layout-cs:' + cs.width + ',' + cs.height + ',' + cs.paddingTop;
					if (cs.scrollBehavior !== 'smooth') return 'scroll-behavior:' + cs.scrollBehavior;

					var ffv = s.sheet.cssRules[0];
					if (!(ffv instanceof CSSFontFeatureValuesRule) || ffv.fontFamily !== 'MyFont') return 'ffv-rule';
					if (!(ffv.styleset instanceof CSSFontFeatureValuesMap) || ffv.styleset.get('nice').join(',') !== '1,2') return 'ffv-map';
					s.remove();
					div.remove();
					return 'ok';
				})()
			");
			equals(res, "ok");
		});

		test("Live CssCascade sees CSSOM insertRule on <style> and document.fonts.ready resolves", () -> {
			initCssOm();
			var res:String = Eval.script("
				(function() {
					var s = document.createElement('style');
					document.head.appendChild(s);
					s.sheet.insertRule('#om-live { color: rgb(12, 34, 56); }', 0);
					var div = document.createElement('div');
					div.id = 'om-live';
					document.body.appendChild(div);
					if (!document.fonts || document.fonts.status !== 'loaded') return 'fonts-status';
					if (typeof document.fonts.ready.then !== 'function') return 'fonts-ready';
					if (!document.fonts.check('16px sans-serif')) return 'fonts-check';
					return 'ok';
				})()
			");
			equals(res, "ok");
			var div = Dom.document.getElementById("om-live");
			var styles = helder.engine.css.CssCascade.styles(Dom.document);
			equals(styles.computed(div).text("color"), "rgb(12, 34, 56)");
			div.remove();
		});

		test("Page-hosted document reuses live Page DocumentView and CascadeStyles on getComputedStyle and layout queries", () -> {
			initCssOm();
			Styles.liveReuseCount = 0;
			var prevUrl = Dom.document.url;
			var link = Dom.document.createElement("link");
			link.setAttribute("rel", "stylesheet");
			link.setAttribute("href", "ext.css");
			Dom.document.head.appendChild(link);
			var page = helder.engine.ui.Page.html(800, 600, Dom.document, {
				url: "https://example.test/",
				load: url -> url == "https://example.test/ext.css" ? ".ext-styled { background-color: rgb(1, 2, 3); }" : null
			});
			try {
				page.update();
				var initialStyles = page.view.styles;
				equals(initialStyles != null, true);
				equals(Std.isOfType(initialStyles, helder.engine.ui.box.CascadeStyles), true);

				var res:String = Eval.script("
					(function() {
						var div = document.createElement('div');
						div.id = 'page-reuse';
						div.className = 'ext-styled';
						div.style.width = '180px';
						div.style.height = '40px';
						div.style.color = 'rgb(10, 20, 30)';
						document.body.appendChild(div);

						var cs = getComputedStyle(div);
						if (cs.color !== 'rgb(10, 20, 30)') return 'init-color:' + cs.color;
						if (cs.backgroundColor !== 'rgb(1, 2, 3)') return 'ext-bg:' + cs.backgroundColor;
						if (div.offsetWidth !== 180) return 'init-width:' + div.offsetWidth;

						div.style.color = 'rgb(40, 50, 60)';
						div.style.width = '240px';
						if (getComputedStyle(div).color !== 'rgb(40, 50, 60)') return 'mut-color:' + getComputedStyle(div).color;
						if (div.offsetWidth !== 240) return 'mut-width:' + div.offsetWidth;

						// Reading custom property names & layout-backed Range rects also reuses live Page DocumentView/styles
						div.style.setProperty('--live-var', '42px');
						if (getComputedStyle(div).getPropertyValue('--live-var') !== '42px') return 'custom-prop:' + getComputedStyle(div).getPropertyValue('--live-var');
						if (getComputedStyle(div).length === 0) return 'len';
						var r = document.createRange();
						r.selectNode(div);
						if (r.getBoundingClientRect().width !== 240) return 'range-width:' + r.getBoundingClientRect().width;

						// Laid out as asked, used values in pixels, no border without a style
						div.style.width = '50%';
						if (div.getBoundingClientRect().width !== 392) return 'flush:' + div.getBoundingClientRect().width;
						if (getComputedStyle(div).width !== '392px') return 'used:' + getComputedStyle(div).width;
						if (div.clientWidth !== 392) return 'client:' + div.clientWidth;
						div.style.border = '2px solid';
						if (div.clientWidth !== 392 || div.offsetWidth !== 396) return 'border:' + div.clientWidth + ',' + div.offsetWidth;
						return 'ok';
					})()
				");
				equals(res, "ok");

				// Verify Page's incremental DocumentView and CascadeStyles were reused (not rebuilt from scratch)
				equals(page.view.styles, initialStyles);
				equals(Styles.liveReuseCount > 0, true);
			} catch (e:Dynamic) {
				var el = Dom.document.getElementById("page-reuse");
				if (el != null) el.remove();
				link.remove();
				page.dispose();
				Dom.document.host = null;
				Dom.document.url = prevUrl;
				throw e;
			}
			var el = Dom.document.getElementById("page-reuse");
			if (el != null) el.remove();
			link.remove();
			page.dispose();
			Dom.document.host = null;
			Dom.document.url = prevUrl;
		});

		test("Hot inline style fast paths match CSSOM serialization and reject invalid values", () -> {
			initCssOm();
			var res:String = Eval.script("
				(function() {
					var el = document.createElement('div');
					var ref = document.createElement('div');

					// Valid canonical transforms: must match setProperty/CssInlineStyle 1:1
					var validTransforms = [
						'none',
						'translate(10px)',
						'translate(10px, -20.5%)',
						'translateX(12px)',
						'translateY(-50%)',
						'translateZ(8px)',
						'translate3d(10px, 0px, 0px)',
						'translate3d(50%, -12.5px, 4px)',
						'scale(1.5)',
						'scale(2, 0.5)',
						'scaleX(-1)',
						'scaleY(0.25)',
						'rotate(45deg)',
						'rotate(-1.5rad)',
						'rotate(0.5turn)',
						'matrix(1, 0, 0, 1, 10, -20)',
						'translate3d(10px, 0px, 0px) scale(1.25) rotate(15deg)'
					];
					for (var i = 0; i < validTransforms.length; i++) {
						var v = validTransforms[i];
						el.style.transform = v;
						ref.setAttribute('style', 'transform: ' + v);
						if (el.style.transform !== ref.style.transform) return 'tf-val:' + v + ' => ' + el.style.transform + ' vs ' + ref.style.transform;
						if (el.getAttribute('style') !== 'transform: ' + ref.style.transform + ';') return 'tf-attr:' + v + ' => ' + el.getAttribute('style');
						if (el.style.cssText !== 'transform: ' + ref.style.transform + ';') return 'tf-css:' + v + ' => ' + el.style.cssText;
					}

					// Invalid transforms: must be rejected (leave previous value intact)
					el.style.transform = 'translateX(10px)';
					var badTransforms = [
						'translate3d(10px, 0px, 50%)',
						'translateZ(50%)',
						'translateX(10px, 20px)',
						'scale(1, 2, 3)',
						'rotate(10px)',
						'matrix(1, 0, 0, 1, 10)',
						'bogus(10px)',
						'translateX(10px) !important',
						'translateX(10px); color: red'
					];
					for (var i = 0; i < badTransforms.length; i++) {
						el.style.transform = badTransforms[i];
						if (el.style.transform !== 'translatex(10px)') return 'tf-bad:' + badTransforms[i] + ' => ' + el.style.transform;
					}

					// Non-canonical valid transforms: must still canonicalize cleanly via fallback
					el.style.transform = 'rotate(0)';
					if (el.style.transform !== 'rotate(0deg)') return 'tf-rot0:' + el.style.transform;
					el.style.transform = 'translateX( 10.0px )';
					if (el.style.transform !== 'translatex(10px)') return 'tf-canon:' + el.style.transform;

					// Opacity fast path + invalid rejection
					el.style.cssText = '';
					var validOpacities = ['0', '1', '0.5', '0.25', '0.125', '2', '-0.5'];
					for (var i = 0; i < validOpacities.length; i++) {
						var ov = validOpacities[i];
						el.style.opacity = ov;
						if (el.style.opacity !== ov) return 'op-val:' + ov + ' => ' + el.style.opacity;
						if (el.getAttribute('style') !== 'opacity: ' + ov + ';') return 'op-attr:' + ov;
					}
					el.style.opacity = '0.5';
					el.style.opacity = 'not-a-number';
					if (el.style.opacity !== '0.5') return 'op-bad:' + el.style.opacity;
					el.style.opacity = '0.5px';
					if (el.style.opacity !== '0.5') return 'op-unit:' + el.style.opacity;

					// width/height/top/left fast path + negative rejection on width/height
					el.style.cssText = '';
					el.style.width = '120px';
					el.style.height = '50%';
					el.style.top = '-12.5px';
					el.style.left = 'auto';
					if (el.style.width !== '120px' || el.style.height !== '50%' || el.style.top !== '-12.5px' || el.style.left !== 'auto') return 'box-vals';
					el.style.width = '-10px';
					el.style.height = '-5%';
					if (el.style.width !== '120px' || el.style.height !== '50%') return 'box-neg:' + el.style.width + ',' + el.style.height;

					// External setAttribute / removeAttribute coherence with cachedAttrNode
					el.setAttribute('style', 'transform: scale(2);');
					if (el.style.transform !== 'scale(2)') return 'ext-set:' + el.style.transform;
					el.removeAttribute('style');
					if (el.style.transform !== '') return 'ext-rem:' + el.style.transform;
					el.style.transform = 'translateY(8px)';
					if (el.getAttribute('style') !== 'transform: translatey(8px);') return 'post-rem:' + el.getAttribute('style');

					// Logical property conflict ordering preserved on width update
					el.style.cssText = 'width: 10px; inline-size: 20px;';
					el.style.width = '30px';
					if (el.style.cssText !== 'inline-size: 20px; width: 30px;') return 'logical-order:' + el.style.cssText;

					return 'ok';
				})()
			");
			equals(res, "ok");
		});
	});
}
