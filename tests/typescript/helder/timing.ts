// User Timing, document.cookie and window.onerror: marks and measures in
// the timeline by name and type; a document's cookie jar set and read as
// a script does; onerror called with the message, source, line, column
// and error, true cancelling the error.
performance.mark("a", {detail: {n: 1}});
const b = performance.mark("b", {startTime: 50});
const m = performance.measure("ab", "a", "b"), o = performance.measure("o", {start: 10, duration: 5});
console.log(b instanceof PerformanceMark, b instanceof PerformanceEntry, b.entryType, b.startTime, m.duration > -1e9, o.startTime, o.duration);
console.log(performance.getEntriesByType("mark").map(e => e.name).join(","), performance.getEntriesByName("o")[0].entryType, performance.getEntries().length);
console.log(JSON.stringify(performance.getEntriesByName("a")[0].toJSON().entryType), (performance.getEntriesByName("a")[0] as PerformanceMark).detail.n);
performance.clearMarks("a");
try {
	performance.measure("x", "a");
} catch (e) {
	console.log((e as DOMException).name, performance.getEntriesByType("mark").length);
}
document.cookie = "k=v";
document.cookie = "other=1; path=/; max-age=3600";
document.cookie = "gone=1; max-age=0";
document.cookie = "h=1; HttpOnly";
console.log(document.cookie);
document.cookie = "k=; expires=Thu, 01 Jan 1970 00:00:00 GMT";
console.log(document.cookie);
const el = document.createElement("div");
console.log("WebkitAnimation" in el.style, "webkitAnimation" in el.style, "animation" in el.style, "color" in el.style, typeof el.style, Object.getOwnPropertyNames(CSSStyleDeclaration.prototype).length);
window.onerror = (message, source, line, column, error) => {
	console.log("onerror", typeof message, source === "", line, column, (error as Error).message);
	return true;
};
setTimeout(() => {
	throw new Error("late");
}, 0);
