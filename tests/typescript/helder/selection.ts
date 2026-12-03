// The document's selection (the Selection API): one live range or none, the
// anchor and focus as its direction says, collapse, extend,
// setBaseAndExtent, getRangeAt's same range, document.createRange.
document.body.innerHTML = "<p id=p>one <b>two</b> three</p>";
const p = document.getElementById("p")!, text = p.firstChild!, b = p.querySelector("b")!;
const sel = window.getSelection()!;
console.log(sel === document.getSelection(), sel.rangeCount, sel.type, sel.anchorNode);
const r = document.createRange();
r.setStart(text, 1);
r.setEnd(b.firstChild!, 2);
sel.addRange(r);
console.log(sel.rangeCount, sel.getRangeAt(0) === r, sel.anchorOffset, sel.focusNode === b.firstChild, sel.type, JSON.stringify(sel.toString()));
sel.extend(text, 0);
console.log(sel.anchorNode === text, sel.anchorOffset, sel.focusOffset, sel.direction, sel.getRangeAt(0) === r);
sel.collapse(b, 0);
console.log(sel.type, sel.isCollapsed, sel.anchorNode === b);
sel.setBaseAndExtent(b.firstChild!, 3, text, 2);
console.log(sel.anchorOffset, sel.focusOffset, sel.direction, JSON.stringify(sel.toString()), sel.containsNode(b), sel.containsNode(b, true));
sel.removeAllRanges();
console.log(sel.rangeCount, sel.anchorNode);
try {
	sel.getRangeAt(0);
} catch (e) {
	console.log((e as DOMException).name);
}
sel.selectAllChildren(p);
b.remove();
console.log(sel.toString(), sel.focusOffset);
