package helder.view;

// The renderer contract: what markup and helder.view's runtime do to a tree
// of nodes. A renderer is a class of static functions over its node type N
// that implements Renders<N>, its nodes' class naming it (@:rendered(R));
// no define names it: a program reaches it when markup is compiled for it or
// content mounted into its nodes. Each place content is mounted in belongs
// to the renderer whose nodes it is (Render.render picks it by the parent's
// type), and everything mounted there, components included, is made by
// that renderer with direct, inlinable calls: markup is compiled for the
// renderer that owns it (or for each one reached), the runtime copied for
// each (ViewRuntime, HostMacro). A component that makes one renderer's node
// and renders into it with another is a boundary (a tag: <Scene>). The functions, checked when the renderer is first used:
//
//   // nodes
//   static function createElement(tag:String):N;
//   static function createText(text:String):N;
//   // an invisible node marking where content goes (before it): a region's,
//   // a list's (ui: a hidden node; the DOM: a comment)
//   static function createMarker(name:String):N;
//   // a text node's text, or the own text of an element that holdsText
//   static function setText(node:N, text:String):Void;
//   // whether an element takes its text children as its own text (setText)
//   // and its child elements as spans (ui's TextNode; the DOM: never)
//   static function holdsText(el:N):Bool;
//   // attributes: a property or attribute, the style, a listener (on*)
//   static function setProperty(el:N, name:String, value:Dynamic):Void;
//   static function setStyle(el:N, value:Dynamic):Void;
//   static function listen(el:N, name:String, handler:Dynamic):Void;
//   // the tree: node put before before (null: at the end; moved when it is
//   // already in parent), removed, its parent; nodes (children of parent)
//   // put in that order just before before (a keyed list's rows)
//   static function insert(parent:N, node:N, before:Null<N>):Void;
//   static function remove(parent:N, node:N):Void;
//   static function parentOf(node:N):Null<N>;
//   static function arrange(parent:N, nodes:Array<N>, before:N):Void;
//   // content that is a node already (rendered as it is)
//   static function isNode(v:Dynamic):Bool;
//
// Optional: a macro giving the function that sets one property, named by a
// literal, (el, name, value): markup binds a reactive attribute with it
// instead of calling setProperty with the name, so that a renderer whose
// setProperty is a macro resolving literal names (ui's) links only the
// properties a program's markup names:
//
//   static macro function setter(name:String):Expr;
//
// With it, optionally, what it resolves: each name's function, by its path
// (a prefix ending in *: data-*; * alone: any other name), which
// helder.typescript's manifest lists, so that a TypeScript program's markup
// calls the same functions:
//
//   static macro function setterTable():Expr;  // [{name: "padding", fn: "pack.Class.setPadding"}, ...]
//
// Optional: a macro giving a style attribute's value as the renderer
// takes it, where markup writes it (setStyle is then given only what it
// makes), and the function it calls for a value read when the program runs,
// which a TypeScript program's markup calls; so that a renderer whose
// styles may be objects (ui's) reads objects only where markup gives one:
//
//   static macro function styleOf(value:Expr):Expr;
//   static function styleValue(value:Dynamic):Dynamic;
//
// Optional: an element's own function, element_<its tag>, for any of its
// elements: markup makes an element of that literal name with it instead of
// createElement(tag), Haxe's and TypeScript's, so that what the element
// links (helder.scene.view's material tags: their shading models'
// shaders) is linked only when markup names it, not by createElement's
// switch on every name. createElement still makes the others.
//
//   static function element_toonMaterial():N;
//
// Optional: a function cloneNode, a node as it was made without its
// children: markup then sets an element's fixed attributes (strings, flags,
// literal numbers and strings) once, on a template kept for that element's
// place in its file, and each mount clones it (ViewRuntime.cloneOf), its
// other attributes and its children set on the clone (Haxe's markup; the
// TypeScript lowering and the interpreter make every element anew).
//
//   static function cloneNode(node:N):N;
//
// Optional: a function markEnds (its body empty): a region that ends its
// parent gets a marker too, which hydration reads (the page's renderers:
// helder.web's DOM and static ones); without it such a region needs none.
//
//   static function markEnds():Void;
//
// Optional: a function leaving (ui's): whether a node just removed (remove)
// is still leaving, drawn until its exit settles, done called when it has
// left (not when it comes back first); a keyed For keeps a row whose nodes
// are leaving, unmounted once they have left, and takes it back, its nodes
// put back where they are drawn, when its key comes back meanwhile.
//
//   static function leaving(node:N, done:Void->Void):Bool;
//
// Optional metadata on the class: @:elements("a", "b"), its elements when
// it has a closed set (another name an error); @:events(T), its events,
// T a structure of each event attribute's event type:
//
//   typedef SceneEvents = {onClick:SceneEvent, onTap:SceneEvent, ...}
//   @:events(helder.scene.view.SceneEvents) class SceneRenderer ...
//
// Markup checks each on* attribute of its elements against it: a function
// of that event or of none (given one it ignores), an untyped parameter
// typed as it; a name not in T, a function of another type or a value of no
// static type (Dynamic) an error at the attribute; a field named on types
// its custom events, on:name (the DOM's). A neutral element's events are
// ui's (helder.ui.view.NodeEvents) in every renderer. Without @:events any
// on* name, the handler a function of one argument or none. The structure is
// data, which helder.typescript's manifest and declarations read (DESIGN.md
// 7.3) as they read the elements: ui's NodeEvents, helder.web's DomEvents
// (the DOM's and the static renderer's), helder.scene.view's SceneEvents.
//
// Optional metadata @:props(T), its elements' props when it declares them:
// T a structure of each element's (by its name) props, a structure; markup
// checks each attribute of an element T names (but on*, key, ref and
// style) against its structure's fields, a name not there an error at the
// attribute when compiling (helder.scene.view's SceneProps: a geometry or
// material tag's props its factory's options). Haxe's markup checks them;
// TypeScript's are its declarations' to its checker.
//
// Optional with @:props, @:setters(S): the props' typed setters, S a class
// of static functions <element>_<prop>(el:N, value:T) and any_<prop>(el:N,
// value:T), T the prop's type as @:props declares it, and prop(el:N,
// name:String, value:Dynamic) for a prop of neither. Haxe's markup then
// types each attribute's value against its prop's type where the literal
// is (another type an error at the attribute; a Signal, a Memo, a Read or
// a function of none bound by what it reads) and calls the prop's own
// function, once or from one binding, never setProperty by name; a struct
// value (a Quat) never goes through a function of Dynamic. Spreads, an
// agnostic literal's own elements and TypeScript's markup set by name.
//
//   @:props(helder.scene.view.SceneProps) @:setters(helder.scene.view.SceneSet) class SceneRenderer ...
interface Renders<N> {}
