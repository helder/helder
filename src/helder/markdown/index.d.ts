// helder.markdown for TypeScript programs (helder.typescript): Markdown.parse
// (a Doc: its blocks are Haxe's enums) and slug.
//
// Generated from helder's Haxe types (helder.typescript.api.Declarations: node
// src/helder/typescript/api/declarations.mjs); edit the Haxe, not this file.

declare const __haxe: {Markdown: "helder.markdown.Markdown", __module: "helder.markdown.TypeScript"};

// A Markdown document as Markdown.parse reads it: its blocks, and its
// front matter's text (the lines between a "---" first line and the next
// "---" or "...", unparsed; null: none)
export type Doc = { blocks: unknown[]; frontMatter: string | null };

// Markdown as CommonMark reads it (0.31: its block structure, inline
// rules, entities, reference definitions) with GFM's tables, task list
// items, strikethrough and extended autolinks; raw HTML kept as text
// (Html blocks and inlines), a front matter's text taken off the top.
//
//   var doc = Markdown.parse(File.getContent("README.md"));
//   for (b in doc.blocks) switch b {
//     case Heading(level, id, content): trace(level, Markdown.plain(content));
//     case _:
//   }
export declare class Markdown {
	// containers (quotes, lists' items) and inlines nested deeper are text (markdown-it's limit too)
	static readonly MAX_NESTING: number;
	static parse(text: string): Doc;
	// the text of inlines, without their markup (an image's its alt)
	static plain(content: unknown[]): string;
	// a heading's id from its text, as GitHub makes it: lower case, spaces as
	// hyphens, punctuation but - and _ left out ("Set up, again!" is set-up-again)
	static slug(text: string): string;
}

export {};
