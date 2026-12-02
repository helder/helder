import helder.app.ui.UiWindow;
import helder.app.view.*;

// World's report: innerHTML of a run-time string warns at its line
class RuntimeInner implements Markup {
	static function main() {
		var html = Sys.args().join(" ");
		UiWindow.run(<div innerHTML={html}></div>, {title: "Inner", width: 200, height: 100});
	}
}
