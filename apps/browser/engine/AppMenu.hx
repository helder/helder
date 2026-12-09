package engine;

#if (target.name == "hxmc" && (hxmc.target == "macos-arm64" || hxmc.target == "macos-x86_64" || (!hxmc.target && helder.os == "macos")))
import helder.core.async.OsThread;
import helder.platform.apple.objc.*;
import hxmc.unsafe.*;
#end

// macOS native menubar integration for "Check for Updates…" and, in
// Developer mode, "Change Helder…".
@:typescript
#if (target.name == "hxmc" && (hxmc.target == "macos-arm64" || hxmc.target == "macos-x86_64" || (!hxmc.target && helder.os == "macos")))
@:hxmc.unsafe(gc)
#end
class AppMenu {
	#if (target.name == "hxmc" && (hxmc.target == "macos-arm64" || hxmc.target == "macos-x86_64" || (!hxmc.target && helder.os == "macos")))
	static var installed:Bool = false;
	static var target:Ptr = Ptr.nil();
	static var checkCallback:Null<Void->Void> = null;
	static var changeCallback:Null<Void->Void> = null;
	static var changeItem:Ptr = Ptr.nil();

	@:hxmc.callback static function onCheckForUpdates(self:Ptr, cmd:Ptr, sender:Ptr):Void {
		var cb = checkCallback;
		if (cb != null) {
			OsThread.back(() -> {
				try cb() catch (_:Dynamic) {}
			});
		}
	}

	@:hxmc.callback static function onChangeHelder(self:Ptr, cmd:Ptr, sender:Ptr):Void {
		var cb = changeCallback;
		if (cb != null) {
			OsThread.back(() -> {
				try cb() catch (_:Dynamic) {}
			});
		}
	}
	#end

	// "Change Helder…" under Check for Updates…, shown while there is a callback (null hides it)
	@:typescript public static function setChangeHelder(onChange:Null<Void->Void>):Void {
		#if (target.name == "hxmc" && (hxmc.target == "macos-arm64" || hxmc.target == "macos-x86_64" || (!hxmc.target && helder.os == "macos")))
		if (BuildInfo.isHeadless()) return;
		changeCallback = onChange;
		var hidden = onChange == null;
		OsThread.run(() -> {
			if (changeItem.isNull() && !hidden) {
				var pool = Runtime.objc_autoreleasePoolPush();
				var app = Msg.id(ObjC.cls("NSApplication"), ObjC.sel("sharedApplication"));
				var mainMenu = app.isNull() ? Ptr.nil() : Msg.id(app, ObjC.sel("mainMenu"));
				var appItem = mainMenu.isNull() ? Ptr.nil() : Msg.idInt(mainMenu, ObjC.sel("itemAtIndex:"), 0);
				var appSubmenu = appItem.isNull() ? Ptr.nil() : Msg.id(appItem, ObjC.sel("submenu"));
				if (!appSubmenu.isNull() && !target.isNull()) {
					var title = ObjC.str("Change Helder\u2026");
					var key = ObjC.str("");
					changeItem = Msg.idPtrPtrPtr(
						Msg.id(ObjC.cls("NSMenuItem"), ObjC.sel("alloc")),
						ObjC.sel("initWithTitle:action:keyEquivalent:"),
						title,
						ObjC.sel("changeHelder:"),
						key
					);
					Msg.vPtr(changeItem, ObjC.sel("setTarget:"), target);
					Msg.vPtrInt(appSubmenu, ObjC.sel("insertItem:atIndex:"), changeItem, 1);
					ObjC.release(title);
					ObjC.release(key);
				}
				Runtime.objc_autoreleasePoolPop(pool);
			}
			if (!changeItem.isNull()) Msg.vBool(changeItem, ObjC.sel("setHidden:"), hidden);
		});
		#end
	}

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
								Runtime.class_addMethod(cls, ObjC.sel("changeHelder:"), Callback.addr(onChangeHelder), Mem.cstr("v@:@"));
								Runtime.objc_registerClassPair(cls);
							} else {
								Runtime.class_replaceMethod(cls, ObjC.sel("checkForUpdates:"), Callback.addr(onCheckForUpdates), Mem.cstr("v@:@"));
								Runtime.class_replaceMethod(cls, ObjC.sel("changeHelder:"), Callback.addr(onChangeHelder), Mem.cstr("v@:@"));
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
