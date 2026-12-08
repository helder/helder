# helder.engine.dom

The DOM as the WHATWG's DOM Standard defines it, and the HTML Standard's
parser and serializer: markup in, a tree of nodes out (and back), as a
browser builds it with scripting off. What helder's HTML and CSS to PDF
engine lays out.

```haxe
import helder.engine.dom.*;

var doc = Dom.parse("<!doctype html><title>Report</title><p class=lead>Hi <b>there");
doc.title;                                    // "Report"
doc.mode;                                     // NoQuirks (Quirks, LimitedQuirks: the doctype's)
var p = doc.body.firstElementChild;
p.classList.contains("lead");                 // true
p.append(" and ", doc.createElement("i"));
Dom.serialize(doc);                           // the document as markup
var cells = Dom.parseFragment("<td>a<td>b", doc.createElement("tr"));
```

## Parsing

`Dom.parse(html)` is the HTML Standard's parser as it stands today
(html.spec.whatwg.org, November 2026): the tokenizer's states, character
references by the standard's table (`Entities.hx`, made from its
entities.json by tests/dom/entities.mjs, which helder.markdown reads too),
and tree construction's insertion modes: implied tags, the adoption agency
algorithm, foster parenting, the list of active formatting elements,
templates and their insertion modes, SVG and MathML with their tag and
attribute names' case and namespaces, the quirks modes from the doctype,
`<select>`'s content and `<selectedcontent>` (the current standard's, not
the older "in select" modes), processing instructions (`<?target data?>`:
ProcessingInstruction nodes, their pseudo-attributes), and a `<template
for=name>` patching the range between its `<?start name="..."?>` and
`<?end?>` markers. Scripting is off: no script runs and `<noscript>`'s
children are parsed as markup. Nothing is sanitized and no shadow root is
attached (a declarative one stays a template).

`Dom.parseFragment(html, context)` is the fragment parsing algorithm (what
`innerHTML` sets): the markup parsed as `context`'s children would be,
into a DocumentFragment of context's document.

Neither throws, whatever the input: bad markup recovers as the standard
says. `Dom.parse(html, errors)` also collects the parse errors (`{code,
offset}`): the tokenizer's with the standard's codes, the tree builder's
with codes of its own. Each node made by the parser has its source span,
`start` and `end` (offsets into the string; `-1` for a node made by
code): an element's from its `<` to after its end tag, or to where the
token that closed it began.

The input is a Haxe String: UTF-16 natively and as wasm32-wasi (offsets in
code units, a character outside the BMP two), code points on Eval. CR and
CRLF read as LF where they are met, so the offsets are the source's own.

## XML

`Dom.parseXml(xml)` reads XML 1.0 with Namespaces in XML into the same
tree, as the HTML Standard's XML parsing section says: an XML document
(`application/xml`), each element in its namespace with its prefix (the
`xmlns` attributes kept, in the XMLNS namespace), CDATA sections as
CDATASection nodes, comments and processing instructions, the doctype, a
template's children in its contents. References are read: the five XML
predefines, character references, the internal subset's general
entities (their text parsed as content, markup included; recursion and
more than 10 million characters of expansions are errors), and, for the
XHTML and MathML public identifiers the HTML Standard lists, its named
character references. No external entity or DTD is fetched, and attribute
defaults from a DTD are not applied (it does not validate). Line ends read
as LF, attribute values' white space as spaces. The first well-formedness
error (a mismatched or unclosed tag, an unbound prefix, a duplicate
attribute, an undefined entity, `--` in a comment, a character XML does not
allow, ...) ends the parse: the document is what came before it, and
`Dom.parseXml(xml, errors)` gets the error's code and offset. The input is
a decoded string: an encoding declaration is read past, the bytes' decoding
is the caller's.

Its tree is expat's for WPT's CSS2 tests (a sample of the .xht files and
every .svg in tests/dom/fixtures/xml, with hand-written cases; all of WPT's
10,536 CSS2 XML files parse, but the 7 encoded in ISO-8859-1).

## The DOM

The interfaces and their hierarchy are the standard's, with its names:

| | |
| --- | --- |
| `Node` | `nodeType`, `nodeName`, `parentNode`, `firstChild`, `lastChild`, `previousSibling`, `nextSibling`, `childNodes`, `ownerDocument`, `textContent`, `nodeValue`, `insertBefore`, `appendChild`, `replaceChild`, `removeChild`, `cloneNode`, `isEqualNode`, `compareDocumentPosition`, `contains`, `normalize`, `getRootNode`, `lookupPrefix`, `lookupNamespaceURI`, `isDefaultNamespace` |
| `Document` | `documentElement`, `doctype`, `head`, `body`, `title`, `mode` and `compatMode`, `contentType`, `createElement(NS)`, `createTextNode`, `createComment`, `createCDATASection`, `createProcessingInstruction`, `createDocumentFragment`, `createAttribute(NS)`, `importNode`, `adoptNode`, `getElementById`, `getElementsByTagName(NS)`, `getElementsByClassName` |
| `Element` | `namespaceURI`, `prefix`, `localName`, `tagName`, `id`, `className`, `classList`, `slot`, `attributes`, `getAttribute(NS)`, `setAttribute(NS)`, `removeAttribute(NS)`, `toggleAttribute`, `hasAttribute(NS)`, `getAttributeNames`, `getAttributeNode(NS)`, `setAttributeNode(NS)`, `removeAttributeNode`, `insertAdjacentElement`, `insertAdjacentText`, `innerHTML`, `outerHTML` |
| `CharacterData` | `data`, `length`, `substringData`, `appendData`, `insertData`, `deleteData`, `replaceData`; `Text` (`splitText`, `wholeText`), `CDATASection`, `Comment`, `ProcessingInstruction` (`target`, its attributes) |
| `Attr`, `DocumentType`, `DocumentFragment` | |
| `NodeList`, `HTMLCollection`, `NamedNodeMap`, `DOMTokenList` | live views: a node's children, its descendants a filter keeps, its attributes, an attribute's tokens |
| `DOMException` | `name` as the standard names the error: `HierarchyRequestError`, `NotFoundError`, `InvalidCharacterError`, `NamespaceError`, `InUseAttributeError`, `IndexSizeError`, `NotSupportedError`, `SyntaxError`, ... |

ParentNode's members (`children`, `firstElementChild`, `lastElementChild`,
`childElementCount`, `prepend`, `append`, `replaceChildren`,
`moveBefore`) are on Document, DocumentFragment and Element; ChildNode's
(`before`, `after`, `replaceWith`, `remove`) on Element, CharacterData and
DocumentType; NonDocumentTypeChildNode's (`previousElementSibling`,
`nextElementSibling`) on Element and CharacterData. Their arguments are
nodes or strings (`p.append("text", node)`). `new Document()` is the
standard's constructor's: an XML document; `Dom.parse`'s are HTML ones.

The algorithms are the standard's, with their errors: pre-insert's
validity checks (a second document element, a doctype after it, text in a
document, a node into its own descendant or its template's contents),
insert and remove, replace and replace all, adopt (into another document:
the node, its descendants, their attributes, a template's contents into
that document's inert one), clone (a template's contents with it),
`normalize`, the qualified names' validation and namespaces of
`createElementNS` and `setAttributeNS` (the 2025 rules: any name the parser
can make), `compareDocumentPosition`'s attributes and disconnected nodes.
Every change to a child list goes through insert and remove, every
attribute change through its one step: where mutation records and live
ranges will hook in.

Element creation is one path, the standard's "create an element", which
picks the element's class: `HTMLTemplateElement` (its `content`),
`HTMLOptionElement` (`selected`: its selectedness, dirty once set;
`defaultSelected`: its selected attribute), and the select and
selectedcontent elements' own (their HTML behaviour: a select's
selectedcontent showing a copy of its selected option, kept up as options
and attributes change). Every other
element is an `Element`; HTML's other element classes come later.

Two extras for an engine, outside the standards, as the source offsets
are: `Element.state` and `setState(bits, on)`, the dynamic state's bits
(`ElementState`: hover, active, focus, focus-visible, focus-within,
target, a dirty checkedness, indeterminate), which helder.engine.css's
`:hover` and the like match; and `Document.observer`, a `DomObserver`
told synchronously of every insert, remove, attribute change, data
change and state change (helder.engine.css's restyle tracker). With no
observer, each step pays a null check.

Focus, activation, forms and the selection are HTML's and the Selection
API's, one model for a script and for what shows the document (its
Page, through `DocumentHost`): `Document.focused` and `activeElement`,
`Element.focus()` and `blur()` as HTML's focusing steps (`moveFocus`:
`:focus` and the like set, then blur, focusout, focus, focusin; none for
the focus fixup when the focused element is removed); a click's
activation behaviours run as it is dispatched, however it came
(`HtmlActivation`, linked by use: a checkbox toggled before the click's
listeners and set back when one cancels it, a label's control clicked, a
summary's details toggled, a form's submit and reset buttons); a form's
owner, elements and reset (`Forms`); and `getSelection()`, the
document's one live range, or none (`Selection`, made when asked for).
XPath 1.0 (`XPath`): an expression parsed once and evaluated at a node,
every axis but namespace's and the core function library. Custom
elements reach the DOM through `CustomHooks` (`Element.custom`: a
script's registry, where there is one), told of each element connected,
disconnected, adopted and of each attribute changed.

The tree is linked siblings, no arrays per node; the collections are views
over it, read again after any change to the document's child lists or
attributes (a counter of its changes: a live collection's cache key).

Left out for now: events, Range, TreeWalker and NodeIterator,
MutationObserver, shadow DOM and custom elements, `querySelector` and
`matches` (selectors: helder.engine.css), and the XML serializer (a document is
serialized as HTML).

## Serialization

`Dom.serialize(node)` is the HTML fragment serialization algorithm: an
element with its own tags (`outerHTML`), a document or fragment as its
children (`innerHTML`'s getter is an element's children). Attribute values
in double quotes, `&`, `<`, `>`, U+00A0 and `"` (in attributes) escaped,
void elements without an end tag, raw text elements' text as it is. As
the standard notes, a tree the parser made does not always come back the
same when its markup is parsed again (`<a><table><a>`, a `pre`'s first
newline); the round-trip property below keeps to the markup that does.

## Tests

- **Conformance** (the dom lane, natively; tests/dom/README.md):
  html5lib-tests' tokenizer tests (7,046 cases: tokens and the errors'
  codes and positions) and WPT's tree construction tests (1,959 cases),
  all passing; the 14 that need scripting on are skipped.
- **parse5** (the dom lane): 5,000 generated documents and the
  repository's pages parsed by helder and by parse5 (scripting off), the
  same tree but for parse5's known differences from today's standard
  (tests/dom/parse5-known.json).
- **XML** (the dom lane): `Dom.parseXml`'s trees against expat's
  (tests/dom/XmlCheck.hx), its errors where expat refuses; its unit tests
  and properties (`XmlParser.test.hx`: a generated tree written as XML
  reads back the same, mutated documents never throw).
- **Unit tests and properties** (`Dom.test.hx`, natively and as
  wasm32-wasi): the DOM's algorithms and their errors, collections,
  serialization; generated markup parsed, serialized and parsed again is
  the same tree; mutated pages parse without throwing, each within a
  bound of time and memory (also soaked by the fuzz lane).

## Speed

A parse makes as few objects as the tree needs. Attributes and text are
kept as the parser's spans of the source until someone reads them, as
@lukeed/html does: an element's attributes are five ints each (no Attr
node, no string: `getAttribute`, `id`, `className`, `classList` and the
serializer read the spans; anything that needs an Attr node, or changes
one, makes them, once, in order), a Text that is a run of the source, its
character references included, keeps the run and reads it (references
decoded) the first time its data is asked for. A document parsed so keeps
its source string alive, as its nodes point into it. Nodes' views
(`childNodes`, `children`, `attributes`, `classList`) are made when first
asked for, and the tokenizer makes no string it throws away: tag tokens
reused, known tag names interned, an attribute name looked up only when it
is read.

A parse is linear in its input, but for the scope checks of deeply nested
markup, which walk the open elements (as every implementation of the
algorithm does; a tag with no element open is answered from a count). An
ordinary tag (lower-case names, quoted or plain values) is read in one
pass, anything else by the tokenizer's states; text, attribute values and
comments past a few characters are found by a SIMD kernel (`Scan.hx`:
hxmc.simd over hxmc.rt.StrView's checked spans of the string).

`bun run test bench html` (tests/bench/results/html.md, an Apple M4
laptop): within 2x of lexbor (C, the standard's algorithm) on the HTML
Standard's page, a Wikipedia article and a generated deep and wide
document, natively; @lukeed/html (JavaScript, not the standard's
recovery) is about as fast as lexbor.
