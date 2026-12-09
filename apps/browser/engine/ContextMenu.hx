package engine;

import helder.app.os.Window;
import helder.app.ui.UiWindow;
#if (!helder.headless && target.name == "hxmc" && (hxmc.target == "windows-x86_64" || hxmc.target == "windows-arm64" || (!hxmc.target && helder.os == "windows")))
import helder.core.async.OsThread;
import helder.platform.windows.User32;
import hxmc.Platform;
import hxmc.unsafe.*;
#elseif (!helder.headless && target.name == "hxmc" && (hxmc.target == "macos-arm64" || hxmc.target == "macos-x86_64" || (!hxmc.target && helder.os == "macos")))
import helder.core.async.OsThread;
import helder.platform.apple.objc.*;
import hxmc.unsafe.*;
#end

// Native OS right-click context menu anchored at the current cursor position.
// Returns the 0-based index of the chosen item, or -1 if dismissed/unsupported.
@:typescript
#if (!helder.headless && target.name == "hxmc" && (hxmc.target == "windows-x86_64" || hxmc.target == "windows-arm64" || (!hxmc.target && helder.os == "windows")))
@:hxmc.unsafe(gc)
#elseif (!helder.headless && target.name == "hxmc" && (hxmc.target == "macos-arm64" || hxmc.target == "macos-x86_64" || (!hxmc.target && helder.os == "macos")))
@:hxmc.unsafe(gc)
#end
class ContextMenu {
	#if (!helder.headless && target.name == "hxmc" && (hxmc.target == "macos-arm64" || hxmc.target == "macos-x86_64" || (!hxmc.target && helder.os == "macos")))
	static var target:Ptr = Ptr.nil();
	static var chosen = -1;

	// (NSMenu sends the action inside popUpMenuPositioningItem's tracking, on the main thread, while the
	// program's thread waits in OsThread.get: the tag is read as that returns)
	@:hxmc.callback static function onPick(self:Ptr, cmd:Ptr, sender:Ptr):Void {
		chosen = sender.isNull() ? -1 : Msg.i(sender, ObjC.sel("tag")).toInt();
	}

	static function macTarget():Ptr {
		if (!target.isNull()) return target;
		var cls = Runtime.objc_getClass(Mem.cstr("HelderContextMenuTarget"));
		if (cls.isNull()) {
			cls = Runtime.objc_allocateClassPair(ObjC.cls("NSObject"), Mem.cstr("HelderContextMenuTarget"), 0);
			Runtime.class_addMethod(cls, ObjC.sel("pick:"), Callback.addr(onPick), Mem.cstr("v@:@"));
			Runtime.objc_registerClassPair(cls);
		} else {
			Runtime.class_replaceMethod(cls, ObjC.sel("pick:"), Callback.addr(onPick), Mem.cstr("v@:@"));
		}
		return target = Msg.id(Msg.id(cls, ObjC.sel("alloc")), ObjC.sel("init"));
	}

	static function macPopup(items:Array<String>):Int {
		var pool = Runtime.objc_autoreleasePoolPush();
		var empty = ObjC.str("");
		var menu = Msg.idPtr(Msg.id(ObjC.cls("NSMenu"), ObjC.sel("alloc")), ObjC.sel("initWithTitle:"), empty);
		Msg.vBool(menu, ObjC.sel("setAutoenablesItems:"), false);
		var to = macTarget();
		for (i in 0...items.length) {
			if (items[i] == "-") {
				Msg.vPtr(menu, ObjC.sel("addItem:"), Msg.id(ObjC.cls("NSMenuItem"), ObjC.sel("separatorItem")));
				continue;
			}
			var title = ObjC.str(items[i]);
			var item = Msg.idPtrPtrPtr(menu, ObjC.sel("addItemWithTitle:action:keyEquivalent:"), title, ObjC.sel("pick:"), empty);
			Msg.vPtr(item, ObjC.sel("setTarget:"), to);
			Msg.vInt(item, ObjC.sel("setTag:"), i);
			ObjC.release(title);
		}
		chosen = -1;
		// (nil view: the location is the screen's, where the pointer is now)
		var at = Msg.point(ObjC.cls("NSEvent"), ObjC.sel("mouseLocation"));
		Msg.bPtrPointPtr(menu, ObjC.sel("popUpMenuPositioningItem:atLocation:inView:"), Ptr.nil(), at, Ptr.nil());
		ObjC.release(menu);
		ObjC.release(empty);
		Runtime.objc_autoreleasePoolPop(pool);
		var pick = chosen;
		chosen = -1;
		return pick >= 0 && pick < items.length && items[pick] != "-" ? pick : -1;
	}
	#end

	// the browser's own: a menu over its window, an edit of its focused field ("cut", "copy", "paste",
	// "selectAll"), the clipboard's text
	@:typescript public static function show(ui:UiWindow, items:Array<String>):Int
		return popup(ui.window, items);

	@:typescript public static function edit(ui:UiWindow, op:String):Void
		ui.page.edit(op);

	@:typescript public static function paste(ui:UiWindow, then:String->Void):Void
		helder.app.os.Clipboard.read(ui.window, text -> then(text ?? ""));

	public static function popup(window:Null<Window>, items:Array<String>):Int {
		if (window == null || items == null || items.length == 0) return -1;
		#if (!helder.headless && target.name == "hxmc" && (hxmc.target == "windows-x86_64" || hxmc.target == "windows-arm64" || (!hxmc.target && helder.os == "windows")))
		if (Platform.os() == 2) {
			var hwnd = window.surface.handle;
			if (hwnd.isNull()) return -1;
			return OsThread.get(() -> Arena.scopedValue(a -> {
				var menu = User32.CreatePopupMenu();
				if (menu.isNull()) return -1;
				for (i in 0...items.length) {
					var label = items[i];
					if (label == "-") {
						// (MF_SEPARATOR = 0x0800)
						User32.AppendMenuW(menu, 0x0800, 0, Ptr.nil());
					} else {
						// (MF_STRING = 0x0000; 1-based command ID so 0 means cancelled)
						User32.AppendMenuW(menu, 0, i + 1, a.wstring(label));
					}
				}
				var pt = a.make(POINT);
				User32.GetCursorPos(pt);
				User32.SetForegroundWindow(hwnd);
				// (TPM_RIGHTBUTTON 0x0002 | TPM_NONOTIFY 0x0080 | TPM_RETURNCMD 0x0100)
				var cmd = User32.TrackPopupMenuEx(menu, 0x0002 | 0x0080 | 0x0100, pt.value.x, pt.value.y, hwnd, Ptr.nil());
				User32.DestroyMenu(menu);
				// (Per MSDN TrackPopupMenuEx docs: post a harmless WM_NULL to dismiss menu state cleanly)
				User32.PostMessageW(hwnd, 0, 0, 0);
				cmd > 0 ? cmd - 1 : -1;
			}));
		}
		#elseif (!helder.headless && target.name == "hxmc" && (hxmc.target == "macos-arm64" || hxmc.target == "macos-x86_64" || (!hxmc.target && helder.os == "macos")))
		if (BuildInfo.isHeadless()) return -1;
		return OsThread.get(() -> macPopup(items));
		#end
		return -1;
	}
}
