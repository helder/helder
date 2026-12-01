// compiler-web's TypeScript program: a title whose text is a literal (the
// lane patches it), an empty list's text (todos.ts)
import { signal } from "helder/view";
import { UiWindow } from "helder/ui";
import { shown } from "./todos";

const items = signal<string[]>([]);

UiWindow.run(
	<div style="padding: 24px">
		<h1>todos</h1>
		<p>{shown(items())}</p>
	</div>,
	{ title: "Todo", width: 480, height: 560 }
);
