import helder.os.Settings;
import helder.os.Locale;
import helder.os.Format;
import helder.view.*;
import helder.view.Flow.*;
import helder.view.graph.Graph.*;
import helder.web.*;
import js.Browser.document;
import js.html.*;

// The DOM renderer in a browser (bun run test web: tests/web/web.mjs
// runs it in Chromium): elements, texts and markers made, properties and
// attributes, the style, listeners, SVG's namespace, keyed lists moved
// rather than made, a region's content replaced, dispose; then hydration
// of markup written as the static renderer writes it (claimed, not made;
// empty texts; nested regions; the markup the static renderer writes, as
// a second renderer), a mismatch rendered again; the neutral elements
// (helder.view.Vocabulary's, a single-source component's) as a page's.
// Its result in window.domTest: {checks, failed: [what]}.
class DomCheck implements Markup {
	static var checks = 0;
	static final failed:Array<String> = [];

	static function check(what:String, ok:Bool, ?detail:String) {
		checks++;
		if (!ok) failed.push(what + (detail == null ? "" : ": " + detail));
	}

	// helder.web's <Surface> in the DOM: a canvas in an element, its module
	// started on it once mounted (the runner a stub: web.mjs checks what it got)
	static function surface() {
		Island.runner = "data:text/javascript,export const run = (url, o) => { window.domSurface = {url, canvas: o.canvas === document.querySelector('.surface canvas'), fonts: o.fonts, imports: o.imports}; return Promise.resolve({host: {}, instance: null}); };";
		var m = mount(<WebTags.Surface src="app.wasm" className="surface" fonts={["f.ttf"]}><p>caption</p></WebTags.Surface>);
		var c = m.el.querySelector(".surface canvas");
		check("<Surface>: a canvas the page's styles size, the children beside it", c != null && c.getAttribute("style") == "display:block;width:100%;height:100%"
			&& m.el.querySelector(".surface p").textContent == "caption", m.el.innerHTML);
	}

	static function mount(content:Any):{el:Element, dispose:Void->Void} {
		var el = document.createDivElement();
		document.body.appendChild(el);
		var dispose = DomRenderer.render(content, el);
		return {el: el, dispose: dispose};
	}

	// a single-source component (@:neutral): helder's and HTML's names, as
	// ui writes them, realised as the DOM's (NeutralMacro)
	@:neutral static function card(pressed:Void->Void):View
		return <view flexDirection="row" padding={8} aria-label="Card" tabIndex={-1}>
			<h2>Title</h2>
			<text fontStyle="italic">Hello</text>
			<button data-slot="go" onPress={pressed}>Go</button>
			<image src="a.png"/>
			<field placeholder="Name" readOnly maxLength={4}/>
		</view>;

	static function neutral() {
		var pressed = 0;
		var m = mount(card(() -> pressed++));
		var root:Element = cast m.el.firstChild;
		check("neutral: a view, a div; its style CSS's, its ARIA's and tabIndex as they are", root.localName == "div" && root.style.flexDirection == "row"
			&& root.style.padding == "8px" && root.getAttribute("aria-label") == "Card" && root.getAttribute("tabindex") == "-1", root.outerHTML);
		var h2 = m.el.querySelector("h2"), text:Element = cast m.el.querySelector("span");
		check("neutral: HTML's names their own, a text a span", h2 != null && h2.textContent == "Title" && text != null && text.style.fontStyle == "italic",
			m.el.innerHTML);
		var b:Element = cast m.el.querySelector("button");
		check("neutral: a button not a form's, its data-slot as it is", b != null && b.getAttribute("type") == "button" && b.getAttribute("data-slot") == "go",
			m.el.innerHTML);
		b.click();
		check("neutral: onPress a click", pressed == 1, Std.string(pressed));
		var img = m.el.querySelector("img"), input = m.el.querySelector("input");
		check("neutral: an image an img, a field an input, its attributes HTML's", img != null && img.getAttribute("src") == "a.png"
			&& input != null && input.getAttribute("placeholder") == "Name" && input.hasAttribute("readonly") && input.getAttribute("maxlength") == "4",
			m.el.innerHTML);
		m.dispose();
	}

	static function main() {
		rendering();
		hydration();
		surface();
		neutral();
		effect(() -> {
			dark: Settings.dark(),
			motion: Settings.reducedMotion(),
			contrast: Settings.contrast(),
			orientation: Settings.orientation()
		},
			v -> js.Syntax.code("window.domSettings = {0}", v));
		effect(() -> Locale.current(), value -> js.Syntax.code("window.domLocale = {0}", value));
		check("Locale uses Intl for numbers", Format.number(1234.5, {locale: "ar-EG-u-nu-arab"}) == js.Syntax.code("new Intl.NumberFormat('ar-EG-u-nu-arab').format(1234.5)"));
		flush();
		js.Syntax.code("window.domTest = {0}", {checks: checks, failed: failed});
	}

	static function rendering() {
		var m = mount(<div id="a" className="x" data-n={1} hidden={false} title={null} aria-busy={true}>text</div>);
		check("attributes", m.el.innerHTML == '<div id="a" class="x" data-n="1" aria-busy="true">text</div>', m.el.innerHTML);
		var on = signal(false), v = signal("one");
		m = mount(<form><input class="c" type="checkbox" checked={on}/><input class="t" value={v}/><textarea value={v}/><button disabled={on}/></form>);
		var box:InputElement = cast m.el.querySelector(".c"), text:InputElement = cast m.el.querySelector(".t");
		var area:TextAreaElement = cast m.el.querySelector("textarea"), button:ButtonElement = cast m.el.querySelector("button");
		check("checked: a property", !box.checked && !box.hasAttribute("checked"));
		on(true);
		flush();
		check("checked set", box.checked && button.disabled && button.getAttribute("disabled") == "");
		check("value: a property", text.value == "one" && area.value == "one" && !text.hasAttribute("value"));
		text.value = "typed";
		v("two");
		flush();
		check("value set again", text.value == "two" && area.value == "two");
		on(false);
		flush();
		check("a boolean attribute removed", !button.hasAttribute("disabled"));
		var st = signal(true);
		m = mount(<p style={() -> st() ? ({color: "red", fontSize: 12} : Dynamic) : "margin: 0px"}/>);
		var p:Element = cast m.el.firstChild;
		check("a style object", (cast p : DOMElement).style.color == "red" && (cast p : DOMElement).style.fontSize == "12px", p.getAttribute("style"));
		st(false);
		flush();
		check("a style string, the object's properties gone", (cast p : DOMElement).style.color == "" && (cast p : DOMElement).style.margin == "0px",
			p.getAttribute("style"));
		var clicks = 0, custom = 0, key = "";
		// (onKeyDown's parameter typed by DomEvents: a KeyboardEvent)
		m = mount(<button onClick={() -> clicks++} onDoubleClick={() -> clicks += 10} on:my-event={(e:Event) -> custom++} onKeyDown={e -> key = e.key}>b</button>);
		var b:Element = cast m.el.firstChild;
		b.click();
		b.dispatchEvent(new MouseEvent("dblclick"));
		b.dispatchEvent(new CustomEvent("my-event"));
		b.dispatchEvent(new js.html.KeyboardEvent("keydown", {key: "x"}));
		check("listeners", clicks == 11 && custom == 1 && key == "x", '$clicks $custom $key');
		m = mount(<svg viewBox="0 0 4 4"><g><circle r="1"/></g><foreignObject><div/></foreignObject><svg:a href="#"/></svg>);
		var svg = m.el.firstChild, circle:Element = cast m.el.querySelector("circle");
		check("SVG's namespace", (cast svg : Element).namespaceURI == Html.SVG_NS && circle.namespaceURI == Html.SVG_NS
			&& (cast m.el.querySelector("svg > a") : Element).namespaceURI == Html.SVG_NS && circle.getAttribute("r") == "1");
		check("HTML inside foreignObject", (cast m.el.querySelector("foreignObject div") : Element).namespaceURI == "http://www.w3.org/1999/xhtml");
		// keyed rows moved, not made
		var items = signal(["a", "b", "c"]);
		m = mount(<ul><For each={items}>{i -> <li>{i}</li>}</For></ul>);
		var lis = [for (n in m.el.querySelectorAll("li")) n];
		items(["c", "a", "b", "d"]);
		flush();
		var after = [for (n in m.el.querySelectorAll("li")) n];
		check("For: rows moved", after.length == 4 && after[0] == lis[2] && after[1] == lis[0] && after[2] == lis[1],
			m.el.innerHTML);
		check("For: markup", m.el.innerHTML == "<ul><li>c</li><li>a</li><li>b</li><li>d</li><!--for--></ul>", m.el.innerHTML);
		var show = signal(true);
		m = mount(<div><Show when={show} fallback={<i>no</i>}><b>yes</b></Show></div>);
		show(false);
		flush();
		check("Show: a region replaced", m.el.innerHTML == "<div><i>no</i><!--anchor--></div>", m.el.innerHTML);
		m.dispose();
		check("dispose removes it", m.el.innerHTML == "", m.el.innerHTML);
	}

	// content written by the static renderer (or as html), hydrated; the
	// nodes before (but the starts of pairs, which hydration removes)
	static function hydrate(content:Any, ?html:String):{el:Element, before:Array<Node>, dispose:Void->Void} {
		var el = document.createDivElement();
		el.innerHTML = html == null ? Static.render(content) : html;
		document.body.appendChild(el);
		var before = nodes(el).filter(n -> n.nodeType != Node.COMMENT_NODE || n.nodeValue != "[");
		var dispose = DomRenderer.hydrate(content, el);
		return {el: el, before: before, dispose: dispose};
	}

	static function nodes(el:Node):Array<Node> {
		var out = [];
		function walk(n:Node) {
			for (c in n.childNodes) {
				out.push(c);
				walk(c);
			}
		}
		walk(el);
		return out;
	}

	static function same(a:Array<Node>, b:Array<Node>):Bool {
		if (a.length != b.length) return false;
		for (i in 0...a.length)
			if (a[i] != b[i]) return false;
		return true;
	}

	static function hydration() {
		var count = signal(1), clicks = 0;
		var items = signal(["x", "y"]);
		var h = hydrate(<><p class="c">n: {count}{"!"}</p><ul><For each={items}>{i -> <li>{i}</li>}</For></ul><button onClick={() -> clicks++}>b</button></>);
		check("hydration: every node kept", same(h.before, nodes(h.el)), h.el.innerHTML);
		count(2);
		flush();
		(cast h.el.querySelector("button") : Element).click();
		check("hydration: reactive afterwards", h.el.querySelector("p").textContent == "n: 2!" && clicks == 1, h.el.innerHTML);
		var li = h.el.querySelectorAll("li");
		items(["y", "x", "z"]);
		flush();
		var after = h.el.querySelectorAll("li");
		check("hydration: a list's rows kept and moved", after.length == 3 && after[0] == li[1] && after[1] == li[0], h.el.innerHTML);
		// an empty text (<!--#-->), nested regions, a region's content replaced later
		var name = signal(""), on = signal(true);
		var view = <p>{name}{() -> on() ? [() -> <b>on</b>] : null}</p>;
		check("the static renderer's markers", Static.render(view) == "<p><!--#--><!--[--><!--[--><b>on</b><!--]--><!--]--></p>", Static.render(view));
		h = hydrate(view);
		var b = h.el.querySelector("b");
		check("hydration: nested regions kept", b != null && h.before.indexOf(b) >= 0 && h.el.innerHTML == "<p><b>on</b><!--]--><!--]--></p>",
			h.el.innerHTML);
		name("N");
		flush();
		on(false);
		flush();
		check("hydration: an empty text, a region replaced", h.el.innerHTML == "<p>N<!--]--></p>", h.el.innerHTML);
		h.dispose();
		check("hydration: dispose", h.el.innerHTML == "", h.el.innerHTML);
		// a mismatch: rendered again
		h = hydrate(<div><b>client</b></div>, "<div><i>server</i></div>");
		check("a mismatch rendered again", h.el.innerHTML == "<div><b>client</b></div>" && h.el.firstChild != h.before[0], h.el.innerHTML);
		h = hydrate(<div>a</div>, "<div>a</div><div>left over</div>");
		check("nodes left over: rendered again", h.el.innerHTML == "<div>a</div>", h.el.innerHTML);
	}
}
