// Custom elements, dataset and XPath: an element parsed before its
// definition upgraded by define, its attributes' and connection's
// callbacks; createElement and new constructing one; disconnected,
// attributeChanged of observedAttributes only, whenDefined; an element's
// data-* attributes as dataset; document.evaluate and XPathEvaluator.
const log: string[] = [];
document.body.innerHTML = `<x-greet id=early name=Ann other=1></x-greet>`;
class Greet extends HTMLElement {
	static observedAttributes = ["name"];
	constructor() {
		super();
		log.push("constructed " + (this.getAttribute("name") ?? "-"));
	}
	connectedCallback() {
		log.push("connected " + this.id);
	}
	disconnectedCallback() {
		log.push("disconnected " + this.id);
	}
	attributeChangedCallback(name: string, old: string | null, value: string | null) {
		log.push(`changed ${name} ${old} ${value}`);
	}
	hello() {
		return "hello " + this.getAttribute("name");
	}
}
customElements.whenDefined("x-greet").then(c => log.push("defined " + (c === Greet)));
customElements.define("x-greet", Greet);
const early = document.getElementById("early") as Greet;
console.log(early instanceof Greet, early.hello(), customElements.get("x-greet") === Greet, customElements.getName(Greet));
const made = document.createElement("x-greet") as Greet;
made.id = "made";
made.setAttribute("name", "Bo");
made.setAttribute("other", "2");
document.body.append(made);
made.remove();
const direct = new Greet();
console.log(direct.localName, direct instanceof HTMLElement, String(Object.getPrototypeOf(direct) === Greet.prototype));
try {
	customElements.define("no", class extends HTMLElement {});
} catch (e) {
	console.log((e as DOMException).name);
}
try {
	new (class extends HTMLElement {})();
} catch (e) {
	console.log((e as Error).name);
}
const d = document.createElement("div");
d.dataset.userId = "7";
d.setAttribute("data-long-name", "x");
console.log(d.getAttribute("data-user-id"), d.dataset.longName, Object.keys(d.dataset).join(","), "userId" in d.dataset, delete d.dataset.userId, d.hasAttribute("data-user-id"));
document.body.innerHTML = `<p id=a hx-on:click="go">x</p><p id=b>y</p>`;
const r = document.evaluate(`//*[@*[starts-with(name(), "hx-on:")]]`, document, null, XPathResult.ORDERED_NODE_SNAPSHOT_TYPE, null);
const it = new XPathEvaluator().evaluate("count(//p)", document);
console.log(r.snapshotLength, (r.snapshotItem(0) as Element).id, it.resultType === XPathResult.NUMBER_TYPE, it.numberValue);
queueMicrotask(() => console.log(log.join("\n")));
