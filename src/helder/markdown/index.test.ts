// helder/markdown from TypeScript (the test lane: natively and as
// wasm32-wasi): a document parsed, its front matter, its headings' ids.
import { describe, test, equals } from "helder/test";
import { Markdown } from "helder/markdown";

describe("helder/markdown", () => {
	test("a document parsed", () => {
		const doc = Markdown.parse("---\ntitle: x\n---\n# Hello there\n\nSome *text*.\n\n## Again\n");
		equals(doc.frontMatter, "title: x\n");
		equals(doc.blocks.length, 3);
		equals(Markdown.slug("Set up, again!"), "set-up-again");
	});
});
