package engine;

#if (target.name == "hxmc" && (hxmc.target == "macos-arm64" || hxmc.target == "macos-x86_64" || (!hxmc.target && helder.os == "macos")))
import helder.core.async.OsThread;
import helder.platform.apple.objc.*;
import hxmc.unsafe.*;
#end

// macOS native menubar integration for "Check for Updates…".
@:typescript
#if (target.name == "hxmc" && (hxmc.target == "macos-arm64" || hxmc.target == "macos-x86_64" || (!hxmc.target && helder.os == "macos")))
@:hxmc.unsafe(gc)
#end
class AppMenu {
	#if (target.name == "hxmc" && (hxmc.target == "macos-arm64" || hxmc.target == "macos-x86_64" || (!hxmc.target && helder.os == "macos")))
	static var installed:Bool = false;
	static var target:Ptr = Ptr.nil();
	static var checkCallback:Null<Void->Void> = null;

	@:hxmc.callback static function onCheckForUpdates(self:Ptr, cmd:Ptr, sender:Ptr):Void {
		var cb = checkCallback;
		if (cb != null) {
			OsThread.back(() -> {
				try cb() catch (_:Dynamic) {}
			});
		}
	}
	#end

	@:typescript public static function installUpdateMenu(onCheck:Void->Void):Void {
		#if (target.name == "hxmc" && (hxmc.target == "macos-arm64" || hxmc.target == "macos-x86_64" || (!hxmc.target && helder.os == "macos")))
		if (BuildInfo.isHeadless()) return;
		checkCallback = onCheck;
		if (installed) return;
		installed = true;

		OsThread.run(() -> {
			var pool = Runtime.objc_autoreleasePoolPush();
			var app = Msg.id(ObjC.cls("NSApplication"), ObjC.sel("sharedApplication"));
			if (!app.isNull()) {
				var mainMenu = Msg.id(app, ObjC.sel("mainMenu"));
				if (!mainMenu.isNull()) {
					var appItem = Msg.idInt(mainMenu, ObjC.sel("itemAtIndex:"), 0);
					if (!appItem.isNull()) {
						var appSubmenu = Msg.id(appItem, ObjC.sel("submenu"));
						if (!appSubmenu.isNull()) {
							var cls = Runtime.objc_getClass(Mem.cstr("HelderUpdateMenuTarget"));
							if (cls.isNull()) {
								cls = Runtime.objc_allocateClassPair(ObjC.cls("NSObject"), Mem.cstr("HelderUpdateMenuTarget"), 0);
								Runtime.class_addMethod(cls, ObjC.sel("checkForUpdates:"), Callback.addr(onCheckForUpdates), Mem.cstr("v@:@"));
								Runtime.objc_registerClassPair(cls);
							} else {
								Runtime.class_replaceMethod(cls, ObjC.sel("checkForUpdates:"), Callback.addr(onCheckForUpdates), Mem.cstr("v@:@"));
							}
							if (target.isNull()) {
								target = Msg.id(Msg.id(cls, ObjC.sel("alloc")), ObjC.sel("init"));
							}

							var sep = Msg.id(ObjC.cls("NSMenuItem"), ObjC.sel("separatorItem"));
							var title = ObjC.str("Check for Updates\u2026");
							var key = ObjC.str("");
							var item = Msg.idPtrPtrPtr(
								Msg.id(ObjC.cls("NSMenuItem"), ObjC.sel("alloc")),
								ObjC.sel("initWithTitle:action:keyEquivalent:"),
								title,
								ObjC.sel("checkForUpdates:"),
								key
							);
							Msg.vPtr(item, ObjC.sel("setTarget:"), target);
							Msg.vPtrInt(appSubmenu, ObjC.sel("insertItem:atIndex:"), sep, 0);
							Msg.vPtrInt(appSubmenu, ObjC.sel("insertItem:atIndex:"), item, 0);
							ObjC.release(item);
							ObjC.release(title);
							ObjC.release(key);
						}
					}
				}
			}
			Runtime.objc_autoreleasePoolPop(pool);
		});
		#end
	}
}
