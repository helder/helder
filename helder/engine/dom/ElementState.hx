package helder.engine.dom;

// An element's dynamic state, the bits an engine sets as a person uses the
// document (hover, focus...) and form controls' state no attribute holds
// (a checkbox's checkedness once clicked, indeterminate): Element.state, an
// engine's extra as source offsets are, not the DOM's. A printed page keeps
// every bit off. CHECKED counts only with CHECKED_DIRTY set (HTML's dirty
// checkedness flag); without it the checked attribute says.
enum abstract ElementState(Int) to Int {
	var HOVER = 1;
	var ACTIVE = 2;
	var FOCUS = 4;
	var FOCUS_VISIBLE = 8;
	// (the engine sets it on the focused element's ancestors and itself)
	var FOCUS_WITHIN = 16;
	var TARGET = 32;
	var CHECKED = 64;
	var CHECKED_DIRTY = 128;
	var INDETERMINATE = 256;
	// in the top layer: a modal dialog (:modal), an open popover (:popover-open)
	var MODAL = 512;
	var POPOVER_OPEN = 1024;
	// a custom element upgraded (:defined), one of a form's controls (:enabled...)
	var DEFINED = 2048;
	var ASSOCIATED = 4096;
	// its states set (:state()), counted by these bits; what they are, hashed above them
	var STATES = 0xE000;
}
