// Form controls as a script sees them (HTML 4.10): value, checked and
// selectedIndex over helder.engine.dom's state, value modes, the reflected
// attributes, a select's options, a form's elements, reset and submit, a
// label's control, the text selection, a script's click() on a checkbox.
document.body.innerHTML = `<form id=f>
<label for=t id=lt>T</label><input id=t name=t value=start maxlength=5>
<label><input type=checkbox id=c name=c> C</label>
<select id=s name=s><option value=a>A<option selected>B<optgroup label=g><option>C</optgroup></select>
<textarea id=a>area</textarea><button id=go>Go</button><input type=reset id=r></form>`;
const t = document.getElementById("t") as HTMLInputElement, c = document.getElementById("c") as HTMLInputElement;
const s = document.getElementById("s") as HTMLSelectElement, a = document.getElementById("a") as HTMLTextAreaElement;
const f = document.getElementById("f") as HTMLFormElement;
console.log(t.value, t.defaultValue, t.type, t.name, t.maxLength, t.size, t.form === f, t.labels!.length, (document.getElementById("lt") as HTMLLabelElement).control === t);
t.value = "typed";
console.log(t.value, t.getAttribute("value"), t.selectionStart, t.selectionEnd);
t.setSelectionRange(1, 3, "backward");
t.setRangeText("X");
console.log(t.value, t.selectionStart, t.selectionEnd, t.selectionDirection);
console.log(c.value, c.checked, c.selectionStart, (c.value = "yes", c.getAttribute("value")));
const log: string[] = [];
for (const type of ["click", "input", "change", "submit", "reset"]) document.addEventListener(type, e => log.push(`${type} ${(e.target as Element).id} ${c.checked}`));
c.click();
console.log(c.checked, log.join(", "));
console.log(s.value, s.selectedIndex, s.options.length, s.options[2].text, s.options[1].index, s.type, s.length, s.item(0)!.value);
s.selectedIndex = 0;
s.options.add(new Option("D", "d", false, true));
console.log(s.value, s.options.length, s.selectedOptions.length, s.options.selectedIndex);
console.log(a.value, a.defaultValue, a.textLength, a.rows, a.cols, a.type);
a.value = "new";
console.log(f.elements.length, f.length, (f.elements[0] as HTMLInputElement).id, f.method, f.action);
log.length = 0;
f.addEventListener("submit", e => {
	console.log("submitter", (e as SubmitEvent).submitter ? ((e as SubmitEvent).submitter as Element).id : "none");
	e.preventDefault();
});
f.requestSubmit();
(document.getElementById("go") as HTMLButtonElement).click();
f.reset();
console.log(t.value, c.checked, s.value, a.value, log.join(", "));
const desc = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value")!;
console.log(typeof desc.get, typeof desc.set, desc.configurable, Object.getOwnPropertyDescriptor(t, "value") === undefined);
