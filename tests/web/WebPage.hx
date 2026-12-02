import helder.app.ui.UiWindow;
import helder.app.view.*;

// The web's own scrolling and text input, end to end (web.mjs: wasm32-wasi
// in headless Chromium): a scroll container the browser's scroll view
// drives, a text field typed into through the page's textarea mirror. After
// each frame whose state changed it prints "state box=<scroll> value=<value>",
// and once "ready" with the field's place.
class WebPage implements Markup {
	static function main() {
		UiWindow.run(<div style="margin: 0">
			<div style="height: 100px; width: 300px; overflow: auto"><div style="height: 400px; background: #dbeafe"></div></div>
			<input style="width: 200px"/>
		</div>, {title: "Web", width: 400, height: 300, ref: w -> {
			var last = "", ready = false;
			w.onFrame = () -> {
				var doc = w.document, box = doc.body.firstElementChild.firstElementChild;
				var input:helder.engine.dom.HTMLInputElement = cast box.nextElementSibling;
				if (!ready) {
					var v = w.page.view, id = v.fragmentOf(v.boxesOf(input)[0]), a = v.fragments.absolute(id);
					Sys.println('ready ${Math.round(a.x + v.fragments.width(id) / 2)} ${Math.round(a.y + v.fragments.height(id) / 2)}');
					ready = true;
				}
				var s = "state box=" + Math.round((w.page.view.scrolls.get(box) ?? [0.0, 0.0])[1]) + " value=" + input.value;
				if (s != last) {
					Sys.println(s);
					last = s;
				}
				w.page.requestFrame();
			};
		}});
	}
}
