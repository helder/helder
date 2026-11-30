import helder.view.*;
import helder.ui.UiWindow;
import helder.ui.UiWindow.Surface;
import helder.view.graph.Graph.*;

// The cli lane's window program: a signal, markup bound to it, a button that changes it
class Counter implements Markup {
	static function main() {
		var count = signal(0);
		UiWindow.run(<Surface title="Counter" width={320} height={200}>
			<div style="display: flex; flex-direction: column; align-items: center; gap: 12px; padding: 24px">
				<span style="font-size: 32px">{count}</span>
				<button onClick={() -> count(c -> c + 1)}>+1</button>
			</div>
		</Surface>);
	}
}
