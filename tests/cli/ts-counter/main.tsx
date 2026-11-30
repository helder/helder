// The counter in TypeScript: a signal, TSX bound to it, a button that changes it.
import { signal } from "helder/view";
import { UiWindow, Surface } from "helder/ui";

const count = signal(0);

UiWindow.run(
	<Surface title="Counter" width={320} height={200}>
		<div style="display: flex; flex-direction: column; align-items: center; gap: 12px; padding: 24px">
			<span style="font-size: 32px">{count}</span>
			<button onClick={() => count(c => c + 1)}>+1</button>
		</div>
	</Surface>
);
