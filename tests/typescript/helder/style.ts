// An element's inline style: CSSStyleDeclaration over the style attribute,
// both ways (CSSOM 6.6): camel-cased, dashed and cssFloat attributes,
// setProperty with custom properties and priority, removeProperty, cssText
// as the block serializes (longhands as their shorthand), length and item.
const el = document.createElement("div");
document.body.append(el);
const s = el.style;
s.color = "red";
s.marginTop = "1px";
s["margin-bottom" as any] = "2px";
s.setProperty("--accent", " blue ");
s.setProperty("width", "10px", "important");
s.cssFloat = "left";
console.log(el.getAttribute("style"));
console.log(s.length, s[0], s.item(1), s.getPropertyValue("--accent"), s.getPropertyPriority("width"), s.cssFloat);
s.setProperty("color", "not a colour");
s.setProperty("height", "1px", "bogus");
console.log(s.color, s.height === "");
s.margin = "0";
console.log(s.cssText);
console.log(s.removeProperty("margin"), s.marginTop === "", s.cssText);
el.setAttribute("style", "padding: 1px 2px; color: green !important");
console.log(el.style === s, s.paddingLeft, s.padding, s.getPropertyPriority("color"));
s.cssText = "opacity: 0.5; --x: 1";
console.log(el.getAttribute("style"), s.length);
s.color = null as any;
s.opacity = "";
console.log(JSON.stringify(s.cssText));
const computed = getComputedStyle(el);
try {
	computed.setProperty("color", "red");
} catch (e) {
	console.log((e as DOMException).name);
}
