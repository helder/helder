package engine;

#if (target.name == "hxmc" && (hxmc.target == "macos-arm64" || hxmc.target == "macos-x86_64" || (!hxmc.target && helder.os == "macos")))
import helder.core.async.OsThread;
import helder.platform.apple.objc.*;
import hxmc.unsafe.*;
#end

// macOS native menubar integration for "Check for Updates…" and, in
// Developer mode, "Ask an agent…".
@:typescript
#if (target.name == "hxmc" && (hxmc.target == "macos-arm64" || hxmc.target == "macos-x86_64" || (!hxmc.target && helder.os == "macos")))
@:hxmc.unsafe(gc)
#end
class AppMenu {
	#if (target.name == "hxmc" && (hxmc.target == "macos-arm64" || hxmc.target == "macos-x86_64" || (!hxmc.target && helder.os == "macos")))
	static var installed:Bool = false;
	static var target:Ptr = Ptr.nil();
	static var checkCallback:Null<Void->Void> = null;
	static var askCallback:Null<Void->Void> = null;
	static var askItem:Ptr = Ptr.nil();

	@:hxmc.callback static function onCheckForUpdates(self:Ptr, cmd:Ptr, sender:Ptr):Void {
		var cb = checkCallback;
		if (cb != null) {
			OsThread.back(() -> {
				try cb() catch (_:Dynamic) {}
			});
		}
	}

	@:hxmc.callback static function onAskAgent(self:Ptr, cmd:Ptr, sender:Ptr):Void {
		var cb = askCallback;
		if (cb != null) {
			OsThread.back(() -> {
				try cb() catch (_:Dynamic) {}
			});
		}
	}
	#end

	// "Ask an agent…" under Check for Updates…, shown while there is a callback (null hides it)
	@:typescript public static function setAskAgent(onAsk:Null<Void->Void>):Void {
		#if (target.name == "hxmc" && (hxmc.target == "macos-arm64" || hxmc.target == "macos-x86_64" || (!hxmc.target && helder.os == "macos")))
		if (BuildInfo.isHeadless()) return;
		askCallback = onAsk;
		var hidden = onAsk == null;
		OsThread.run(() -> {
			if (askItem.isNull() && !hidden) {
				var pool = Runtime.objc_autoreleasePoolPush();
				var app = Msg.id(ObjC.cls("NSApplication"), ObjC.sel("sharedApplication"));
				var mainMenu = app.isNull() ? Ptr.nil() : Msg.id(app, ObjC.sel("mainMenu"));
				var appItem = mainMenu.isNull() ? Ptr.nil() : Msg.idInt(mainMenu, ObjC.sel("itemAtIndex:"), 0);
				var appSubmenu = appItem.isNull() ? Ptr.nil() : Msg.id(appItem, ObjC.sel("submenu"));
				if (!appSubmenu.isNull() && !target.isNull()) {
					var title = ObjC.str("Ask an agent\u2026");
					var key = ObjC.str("");
					askItem = Msg.idPtrPtrPtr(
						Msg.id(ObjC.cls("NSMenuItem"), ObjC.sel("alloc")),
						ObjC.sel("initWithTitle:action:keyEquivalent:"),
						title,
						ObjC.sel("askAgent:"),
						key
					);
					Msg.vPtr(askItem, ObjC.sel("setTarget:"), target);
					Msg.vPtrInt(appSubmenu, ObjC.sel("insertItem:atIndex:"), askItem, 1);
					ObjC.release(title);
					ObjC.release(key);
				}
				Runtime.objc_autoreleasePoolPop(pool);
			}
			if (!askItem.isNull()) Msg.vBool(askItem, ObjC.sel("setHidden:"), hidden);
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
								Runtime.class_addMethod(cls, ObjC.sel("askAgent:"), Callback.addr(onAskAgent), Mem.cstr("v@:@"));
								Runtime.objc_registerClassPair(cls);
							} else {
								Runtime.class_replaceMethod(cls, ObjC.sel("checkForUpdates:"), Callback.addr(onCheckForUpdates), Mem.cstr("v@:@"));
								Runtime.class_replaceMethod(cls, ObjC.sel("askAgent:"), Callback.addr(onAskAgent), Mem.cstr("v@:@"));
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
