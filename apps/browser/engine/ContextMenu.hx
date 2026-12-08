package engine;

import helder.app.os.Window;
#if (!helder.headless && target.name == "hxmc" && (hxmc.target == "windows-x86_64" || hxmc.target == "windows-arm64" || (!hxmc.target && helder.os == "windows")))
import helder.core.async.OsThread;
import helder.platform.windows.User32;
import hxmc.Platform;
import hxmc.unsafe.*;
#end

// Native OS right-click context menu anchored at the current cursor position.
// Returns the 0-based index of the chosen item, or -1 if dismissed/unsupported.
#if (!helder.headless && target.name == "hxmc" && (hxmc.target == "windows-x86_64" || hxmc.target == "windows-arm64" || (!hxmc.target && helder.os == "windows")))
@:hxmc.unsafe(gc)
#end
class ContextMenu {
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
		#end
		return -1;
	}
}
