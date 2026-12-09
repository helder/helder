package engine;

using StringTools;

typedef MenuItem = {
	var label:String;
	// what it does ("" a separator)
	var action:String;
}

// A page's right-click menu, by what it was at, as Chrome's and Safari's: a
// field's edits, a link's and an image's, a selection's, else the page's
// history; then the page's source and DevTools; in Developer mode, Ask an agent
@:typescript
class PageMenu {
	@:typescript public static function of(t:Null<MenuTarget>, canBack:Bool, canForward:Bool, source:Bool, developer:Bool, search:String):Array<MenuItem> {
		var groups:Array<Array<MenuItem>> = [];
		function item(label:String, action:String):MenuItem
			return {label: label, action: action};
		if (t != null && t.edit) {
			groups.push([item("Cut", "cut"), item("Copy", "copy"), item("Paste", "paste"), item("Select All", "selectAll")]);
		} else {
			if (t != null && t.link != "") groups.push([item("Open Link in New Tab", "openLink"), item("Copy Link Address", "copyLink")]);
			if (t != null && t.src != "") {
				var image = [item("Open Image in New Tab", "openImage"), item("Copy Image Address", "copyImage")];
				if (t.src.startsWith("http:") || t.src.startsWith("https:")) image.push(item("Save Image to Downloads", "saveImage"));
				groups.push(image);
			}
			var sel = t == null ? "" : ~/\s+/g.replace(t.sel, " ").trim();
			if (sel != "") groups.push([item("Copy", "copy"), item('Search $search for “${short(sel)}”', "search")]);
		}
		if (groups.length == 0) {
			var nav = [];
			if (canBack) nav.push(item("Back", "back"));
			if (canForward) nav.push(item("Forward", "forward"));
			nav.push(item("Reload", "reload"));
			groups.push(nav);
		}
		groups.push(source ? [item("View Page Source", "source"), item("Inspect", "inspect")] : [item("Inspect", "inspect")]);
		if (developer) groups.push([item("Ask an agent…", "ask")]);
		var out = [];
		for (g in groups) {
			if (out.length > 0) out.push(item("-", ""));
			for (i in g) out.push(i);
		}
		return out;
	}

	static function short(s:String):String
		return s.length > 24 ? s.substr(0, 23).rtrim() + "…" : s;
}
