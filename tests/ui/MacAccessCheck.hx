import helder.platform.apple.objc.*;
import helder.engine.ui.*;
import helder.app.ui.*;
import helder.app.ui.UiWindow;
import helder.app.view.*;
import helder.app.view.graph.Graph.*;
import helder.app.view.Flow.*;
import hxmc.unsafe.*;

// A window's HTML in macOS's accessibility (MacAccess): a page of an HTML
// button, ARIA's checkbox and slider, an input; its tree read back as
// assistive technology reads it, through the NSAccessibility protocol (the
// view's children, their roles, labels, values and frames; the focused
// element; a hit test), and the actions performed on its elements (press,
// increment) reaching the page as DOM events.
//   MacAccessCheck
class MacAccessCheck implements Markup {
	static var failed = 0;
	static var checks = 0;
	// (a point passed by value)
	static final pt:Ptr<CGRect> = LibC.malloc(32);

	static function check(what:String, ok:Bool, ?detail:String) {
		checks++;
		if (!ok) {
			failed++;
			Sys.println('MacAccessCheck: FAIL: $what' + (detail == null ? "" : ": " + detail));
		}
	}

	static function str(o:Ptr, sel:String):String {
		var v = Msg.id(o, Arena.scopedValue(a -> Runtime.sel_registerName(a.cstring(sel))));
		if (v.isNull()) return "";
		var d = Msg.id(v, ObjC.sel("description"));
		return ObjC.string(d) ?? "";
	}

	static function main() {
		var saved = 0, checked = signal(false), volume = signal(0.5);
		UiWindow.run(<div style="display: flex; flex-direction: column; align-items: start; gap: 8px; padding: 12px">
			<p>Settings</p>
			<button onClick={() -> saved++}>Save</button>
			<div role="checkbox" tabindex="0" aria-checked={() -> checked() ? "true" : "false"} onClick={() -> checked(c -> !c)}>Remember</div>
			<div role="slider" tabindex="0" aria-label="Volume" aria-valuemin="0" aria-valuemax="1" aria-valuenow={() -> Std.string(volume())}
				onKeyDown={(e:helder.engine.dom.KeyboardEvent) -> if (e.key == "ArrowRight") volume(v -> Math.round(v * 10 + 1) / 10) else if (e.key == "ArrowLeft") volume(v -> Math.round(v * 10 - 1) / 10)}>volume</div>
			<input aria-label="Name" placeholder="Name"/>
		</div>, {title: "MacAccessCheck", width: 320, height: 240, ref: w -> checkTree(w, () -> saved, () -> checked.peek(), () -> volume.peek())});
		Sys.println('MacAccessCheck: $checks checks' + (failed == 0 ? ", ok" : ', $failed FAILED'));
		Sys.exit(failed == 0 && checks >= 9 ? 0 : 1);
	}

	static function checkTree(w:UiWindow, saved:Void->Int, checked:Void->Bool, volume:Void->Float) {
		var view = w.window.surface.handle;
		var frames = 0, step = 0;
		var elements:Array<Ptr> = [];
		function children(o:Ptr):Array<Ptr> {
			var a = Msg.id(o, ObjC.sel("accessibilityChildren"));
			if (a.isNull()) return [];
			return [for (i in 0...Msg.i(a, ObjC.sel("count")).toInt()) Msg.idInt(a, ObjC.sel("objectAtIndex:"), i)];
		}
		w.onFrame = () -> {
			frames++;
			// (assistive technology and the fields asking AppKit as the system does: on the main thread)
			helder.app.os.OsThread.run(() -> switch step {
					case 0:
						var ma:Null<helder.platform.apple.MacAccess> = cast @:privateAccess w.adapter;
						check("no tree before a question", ma != null && @:privateAccess ma.tree == null);
						elements = children(view);
						var shape = [for (e in elements) str(e, "accessibilityRole") + ":" + (str(e, "accessibilityRole") == "AXStaticText" ? str(e, "accessibilityValue") : str(e, "accessibilityLabel"))];
						check("the view's children: roles and names", shape.join(",") == "AXStaticText:Settings,AXButton:Save,AXCheckBox:Remember,AXSlider:Volume,AXTextField:Name", shape.join(","));
						if (elements.length == 5) {
							check("a checkbox's value", str(elements[2], "accessibilityValue") == "0", str(elements[2], "accessibilityValue"));
							check("a slider's value and range", str(elements[3], "accessibilityValue") == "0.5" && str(elements[3], "accessibilityMaxValue") == "1",
								str(elements[3], "accessibilityValue") + " " + str(elements[3], "accessibilityMaxValue"));
							var f = Msg.rect(elements[1], ObjC.sel("accessibilityFrame"));
							check("a frame in screen points", f.size.width > 20 && f.size.height > 10, '${f.size.width}x${f.size.height}');
							check("its parent the view", Msg.id(elements[1], ObjC.sel("accessibilityParent")) == view);
							// a hit test at the button's centre
							pt.value.origin.x = f.origin.x + f.size.width / 2;
							pt.value.origin.y = f.origin.y + f.size.height / 2;
							var hit = @:privateAccess Msg.c_idPoint(Msg.send, view, ObjC.sel("accessibilityHitTest:"), pt.value.origin);
							check("a hit test finds the button", hit == elements[1]);
							// actions
							check("press", Msg.i(elements[1], ObjC.sel("accessibilityPerformPress")).toInt() & 255 == 1 && saved() == 1, '${saved()}');
							Msg.i(elements[2], ObjC.sel("accessibilityPerformPress"));
							Msg.i(elements[3], ObjC.sel("accessibilityPerformIncrement"));
						}
						step = 1;
					case 1:
						if (elements.length == 5) {
							check("the checkbox pressed", checked() && str(elements[2], "accessibilityValue") == "1", str(elements[2], "accessibilityValue"));
							check("the slider incremented", Math.abs(volume() - 0.6) < 1e-9 && Math.abs(Std.parseFloat(str(elements[3], "accessibilityValue")) - 0.6) < 1e-6,
								'${volume()} ' + str(elements[3], "accessibilityValue"));
							check("the focused element", Msg.id(view, ObjC.sel("accessibilityFocusedUIElement")) == elements[3]);
						}
						step = 2;
						w.close();
					case _:
			});
			// (a frame again: the next step)
			w.page.requestFrame();
		};
	}
}
