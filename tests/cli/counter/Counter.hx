import helder.app.view.*;
import helder.app.ui.UiWindow;
import helder.app.view.graph.Graph.*;

// The cli lane's window program: a signal, markup bound to it, a button that changes it
class Counter implements Markup {
	static function main() {
		var count = signal(0);
		UiWindow.run(<div style="display: flex; flex-direction: column; align-items: center; gap: 12px; padding: 24px">
			<span style="font-size: 32px">{count}</span>
			<button onClick={() -> count(c -> c + 1)}>+1</button>
		</div>, {title: "Counter", width: 320, height: 200});
	}
}
