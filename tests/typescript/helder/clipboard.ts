// The Clipboard API: navigator.clipboard's text (the program's own with no
// window), ClipboardItem, a copy event carrying its DataTransfer.
async function main() {
	await navigator.clipboard.writeText("hello");
	console.log(await navigator.clipboard.readText());
	await navigator.clipboard.write([new ClipboardItem({ "text/plain": Promise.resolve("from an item") })]);
	const [item] = await navigator.clipboard.read();
	console.log(item.types, await (await item.getType("text/plain")).text());
	const data = new DataTransfer();
	document.addEventListener("copy", e => {
		e.clipboardData!.setData("text", "copied");
		e.preventDefault();
	});
	const copy = new ClipboardEvent("copy", { bubbles: true, cancelable: true, clipboardData: data });
	console.log(document.body.dispatchEvent(copy), data.getData("text/plain"), data.types);
}
main();
