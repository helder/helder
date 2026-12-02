import helder.app.view.*;
import helder.app.ui.UiWindow;
import helder.app.view.graph.Graph.*;

// compiler-web's Haxe program: a title whose text is a literal (the lane
// patches it), an empty list's text
class Todo implements Markup {
	static function main() {
		var items = signal(([] : Array<String>));
		UiWindow.run(<div style="padding: 24px">
			<h1>todos</h1>
			<p>{items().length == 0 ? "Nothing here." : items().join(", ")}</p>
		</div>, {title: "Todo", width: 480, height: 560});
	}
}
