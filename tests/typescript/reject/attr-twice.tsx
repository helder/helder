// an attribute given twice: TypeScript's own error (TS17001) before markup's
// expect: TS17001
import { UiWindow } from "helder/ui";

function Row() {
	return <button onClick={() => console.log("a")} onClick={() => console.log("b")}>hi</button>;
}

UiWindow.run(<Row/>, { title: "x", width: 100, height: 100 });
