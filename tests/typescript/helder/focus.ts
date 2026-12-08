// Focus as a script moves it: focus() and blur() through the document's
// focus (helder.engine.dom), activeElement, the events in order, tabIndex
// and its default, and the focus fixup when the focused element is moved.
document.body.innerHTML = "<input id=a><button id=b>B</button><span id=s>S</span><div id=wrap></div>";
const a = document.getElementById("a") as HTMLInputElement, b = document.getElementById("b")!, s = document.getElementById("s")!;
const log: string[] = [];
for (const type of ["focus", "blur", "focusin", "focusout"])
	document.addEventListener(type, e => log.push(`${type} ${(e.target as Element).id} ${(e as FocusEvent).relatedTarget ? ((e as FocusEvent).relatedTarget as Element).id : "-"}`), true);
console.log(document.activeElement === document.body, document.hasFocus());
a.focus();
b.focus();
console.log(log.join(", "));
console.log(document.activeElement === b, a.tabIndex, b.tabIndex, s.tabIndex);
s.focus();
console.log(document.activeElement === b);
s.tabIndex = -1;
s.focus();
console.log(document.activeElement === s, s.getAttribute("tabindex"));
s.blur();
console.log(document.activeElement === document.body);
a.focus();
document.getElementById("wrap")!.append(a);
console.log(document.activeElement === document.body);
a.focus();
console.log(document.activeElement === a, a.autofocus, (a.autofocus = true, a.hasAttribute("autofocus")));
