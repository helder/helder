package helder.platform.android;

import hxmc.unsafe.*;

// JNI from Haxe: JNIEnv and JavaVM are function tables behind a pointer,
// bound as COM's vtables are (helder.app.os.VTable: @:slot is the index in jni.h's
// JNINativeInterface and JNIInvokeInterface). Java's methods are called
// with the *A variants (arguments as an array of jvalue: 8 bytes each, so
// one Int64 per argument here), never the variadic ones. Jni's helpers are
// for the activity's main thread (MainThread), whose JNIEnv NativeActivity
// gives: classes found by the app's class loader (also those of
// classes.dex: helder.tools.pack.android.Glue's), a Java exception thrown after a call
// described in logcat, cleared and thrown again as a Haxe one with its text
// (a JNI call with one pending aborts the app), strings copied as UTF-16.
@:build(helder.app.os.VTable.build())
@:hxmc.unsafe(gc)
class JniEnv {
	@:slot(6) static function FindClass(env:Ptr, name:Ptr):Ptr;
	@:slot(15) static function ExceptionOccurred(env:Ptr):Ptr;
	@:slot(16) static function ExceptionDescribe(env:Ptr):Void;
	@:slot(17) static function ExceptionClear(env:Ptr):Void;
	@:slot(19) static function PushLocalFrame(env:Ptr, capacity:Int):Int;
	@:slot(20) static function PopLocalFrame(env:Ptr, result:Ptr):Ptr;
	@:slot(21) static function NewGlobalRef(env:Ptr, o:Ptr):Ptr;
	@:slot(22) static function DeleteGlobalRef(env:Ptr, o:Ptr):Void;
	@:slot(23) static function DeleteLocalRef(env:Ptr, o:Ptr):Void;
	@:slot(30) static function NewObjectA(env:Ptr, cls:Ptr, ctor:Ptr, args:Ptr):Ptr;
	@:slot(31) static function GetObjectClass(env:Ptr, o:Ptr):Ptr;
	@:slot(33) static function GetMethodID(env:Ptr, cls:Ptr, name:Ptr, sig:Ptr):Ptr;
	@:slot(36) static function CallObjectMethodA(env:Ptr, o:Ptr, m:Ptr, args:Ptr):Ptr;
	@:slot(39) static function CallBooleanMethodA(env:Ptr, o:Ptr, m:Ptr, args:Ptr):Int;
	@:slot(51) static function CallIntMethodA(env:Ptr, o:Ptr, m:Ptr, args:Ptr):Int;
	@:slot(54) static function CallLongMethodA(env:Ptr, o:Ptr, m:Ptr, args:Ptr):Int64;
	@:slot(57) static function CallFloatMethodA(env:Ptr, o:Ptr, m:Ptr, args:Ptr):Float32;
	@:slot(60) static function CallDoubleMethodA(env:Ptr, o:Ptr, m:Ptr, args:Ptr):Float;
	@:slot(63) static function CallVoidMethodA(env:Ptr, o:Ptr, m:Ptr, args:Ptr):Void;
	@:slot(94) static function GetFieldID(env:Ptr, cls:Ptr, name:Ptr, sig:Ptr):Ptr;
	@:slot(95) static function GetObjectField(env:Ptr, o:Ptr, f:Ptr):Ptr;
	@:slot(100) static function GetIntField(env:Ptr, o:Ptr, f:Ptr):Int;
	@:slot(102) static function GetFloatField(env:Ptr, o:Ptr, f:Ptr):Float32;
	@:slot(104) static function SetObjectField(env:Ptr, o:Ptr, f:Ptr, v:Ptr):Void;
	@:slot(109) static function SetIntField(env:Ptr, o:Ptr, f:Ptr, v:Int):Void;
	@:slot(113) static function GetStaticMethodID(env:Ptr, cls:Ptr, name:Ptr, sig:Ptr):Ptr;
	@:slot(116) static function CallStaticObjectMethodA(env:Ptr, cls:Ptr, m:Ptr, args:Ptr):Ptr;
	@:slot(119) static function CallStaticBooleanMethodA(env:Ptr, cls:Ptr, m:Ptr, args:Ptr):Int;
	@:slot(134) static function CallStaticLongMethodA(env:Ptr, cls:Ptr, m:Ptr, args:Ptr):Int64;
	@:slot(131) static function CallStaticIntMethodA(env:Ptr, cls:Ptr, m:Ptr, args:Ptr):Int;
	@:slot(143) static function CallStaticVoidMethodA(env:Ptr, cls:Ptr, m:Ptr, args:Ptr):Void;
	@:slot(144) static function GetStaticFieldID(env:Ptr, cls:Ptr, name:Ptr, sig:Ptr):Ptr;
	@:slot(145) static function GetStaticObjectField(env:Ptr, cls:Ptr, f:Ptr):Ptr;
	@:slot(150) static function GetStaticIntField(env:Ptr, cls:Ptr, f:Ptr):Int;
	@:slot(163) static function NewString(env:Ptr, chars:Ptr, length:Int):Ptr;
	@:slot(164) static function GetStringLength(env:Ptr, s:Ptr):Int;
	@:slot(171) static function GetArrayLength(env:Ptr, a:Ptr):Int;
	@:slot(172) static function NewObjectArray(env:Ptr, length:Int, cls:Ptr, init:Ptr):Ptr;
	@:slot(173) static function GetObjectArrayElement(env:Ptr, a:Ptr, i:Int):Ptr;
	@:slot(174) static function SetObjectArrayElement(env:Ptr, a:Ptr, i:Int, v:Ptr):Void;
	@:slot(176) static function NewByteArray(env:Ptr, length:Int):Ptr;
	@:slot(179) static function NewIntArray(env:Ptr, length:Int):Ptr;
	@:slot(200) static function GetByteArrayRegion(env:Ptr, a:Ptr, start:Int, length:Int, buf:Ptr):Void;
	@:slot(203) static function GetIntArrayRegion(env:Ptr, a:Ptr, start:Int, length:Int, buf:Ptr):Void;
	@:slot(208) static function SetByteArrayRegion(env:Ptr, a:Ptr, start:Int, length:Int, buf:Ptr):Void;
	@:slot(215) static function RegisterNatives(env:Ptr, cls:Ptr, methods:Ptr, count:Int):Int;
	@:slot(220) static function GetStringRegion(env:Ptr, s:Ptr, start:Int, length:Int, buf:Ptr):Void;
	@:slot(228) static function ExceptionCheck(env:Ptr):Int;
	@:slot(229) static function NewDirectByteBuffer(env:Ptr, address:Ptr, capacity:Int64):Ptr;
}

@:build(helder.app.os.VTable.build())
@:hxmc.unsafe(gc)
class JavaVm {
	@:slot(4) static function AttachCurrentThread(vm:Ptr, env:Ptr<Ptr>, args:Ptr):Int;
	@:slot(5) static function DetachCurrentThread(vm:Ptr):Int;
	@:slot(6) static function GetEnv(vm:Ptr, env:Ptr<Ptr>, version:Int):Int;
}

@:hxmc.android
@:hxmc.unsafe(gc)
class Jni {
	// the main thread's JNIEnv (ANativeActivity.env), the activity (.clazz: a global reference)
	public static var env(get, never):Ptr;
	public static var activity(get, never):Ptr;

	static inline function get_env():Ptr
		return Mem.getPtr(Activity.activity, 16);

	static inline function get_activity():Ptr
		return Mem.getPtr(Activity.activity, 24);

	// the arguments of the next call (jvalue[8])
	static var args = Ptr.nil();
	static final classes = new Map<String, Ptr>();
	static var loadClass = Ptr.nil();
	static var loader = Ptr.nil();

	// a class by its Java name (android.widget.Button), a global reference
	// kept for the process: through the app's class loader (the activity's
	// getClassLoader), which knows classes.dex's (FindClass from a callback of
	// the system's looper would ask the system's loader, and NativeActivity's
	// own class is the framework's)
	public static function cls(name:String):Ptr {
		var c = classes.get(name);
		if (c != null) return c;
		var e = env;
		if (loader.isNull()) {
			args = LibC.malloc(64);
			var ac = JniEnv.GetObjectClass(e, activity);
			loader = JniEnv.NewGlobalRef(e, obj(activity, method(ac, "getClassLoader", "()Ljava/lang/ClassLoader;")));
			loadClass = method(JniEnv.GetObjectClass(e, loader), "loadClass", "(Ljava/lang/String;)Ljava/lang/Class;");
		}
		var s = string(name);
		var local = obj(loader, loadClass, s.toI64());
		c = JniEnv.NewGlobalRef(e, local);
		JniEnv.DeleteLocalRef(e, local);
		JniEnv.DeleteLocalRef(e, s);
		classes.set(name, c);
		return c;
	}

	public static function method(cls:Ptr, name:String, sig:String):Ptr {
		var m = Arena.scopedValue(a -> JniEnv.GetMethodID(env, cls, a.cstring(name), a.cstring(sig)));
		check();
		return m;
	}

	public static function staticMethod(cls:Ptr, name:String, sig:String):Ptr {
		var m = Arena.scopedValue(a -> JniEnv.GetStaticMethodID(env, cls, a.cstring(name), a.cstring(sig)));
		check();
		return m;
	}

	public static function field(cls:Ptr, name:String, sig:String):Ptr {
		var f = Arena.scopedValue(a -> JniEnv.GetFieldID(env, cls, a.cstring(name), a.cstring(sig)));
		check();
		return f;
	}

	public static function staticField(cls:Ptr, name:String, sig:String):Ptr {
		var f = Arena.scopedValue(a -> JniEnv.GetStaticFieldID(env, cls, a.cstring(name), a.cstring(sig)));
		check();
		return f;
	}

	static var toString = Ptr.nil();

	// a pending Java exception: described in logcat, cleared, thrown as a
	// Haxe one (its toString)
	public static function check() {
		var e = env;
		if (JniEnv.ExceptionCheck(e) & 0xff == 0) return;
		var t = JniEnv.ExceptionOccurred(e);
		JniEnv.ExceptionDescribe(e);
		JniEnv.ExceptionClear(e);
		if (toString.isNull()) toString = method(cls("java.lang.Throwable"), "toString", "()Ljava/lang/String;");
		throw "helder.app.os: Java threw " + fromString(JniEnv.CallObjectMethodA(e, t, toString, args));
	}

	// the arguments of a call: a..d (an object's .toI64(), an Int, a bool's 0
	// or 1, a float's f(x))
	static inline function set(a:Int64, b:Int64, c:Int64, d:Int64):Ptr {
		var p = args;
		Mem.setI64(p, 0, a);
		Mem.setI64(p, 8, b);
		Mem.setI64(p, 16, c);
		Mem.setI64(p, 24, d);
		return p;
	}

	// a float argument (jfloat: its bits in the low half)
	public static function f(x:Float):Int64 {
		var p = args.add(56);
		Mem.setI64(p, 0, 0);
		Mem.setF32(p, 0, x);
		return Mem.getI64(p, 0);
	}

	public static function z(b:Bool):Int64
		return b ? 1 : 0;

	public static function newObject(cls:Ptr, ctor:Ptr, a:Int64 = 0, b:Int64 = 0, c:Int64 = 0, d:Int64 = 0):Ptr {
		var r = JniEnv.NewObjectA(env, cls, ctor, set(a, b, c, d));
		check();
		return r;
	}

	public static function call(o:Ptr, m:Ptr, a:Int64 = 0, b:Int64 = 0, c:Int64 = 0, d:Int64 = 0) {
		JniEnv.CallVoidMethodA(env, o, m, set(a, b, c, d));
		check();
	}

	// (a call of five arguments: LocationManager.requestLocationUpdates')
	public static function call5(o:Ptr, m:Ptr, a:Int64, b:Int64, c:Int64, d:Int64, e:Int64) {
		var p = set(a, b, c, d);
		Mem.setI64(p, 32, e);
		JniEnv.CallVoidMethodA(env, o, m, p);
		check();
	}

	public static function obj(o:Ptr, m:Ptr, a:Int64 = 0, b:Int64 = 0, c:Int64 = 0, d:Int64 = 0):Ptr {
		var r = JniEnv.CallObjectMethodA(env, o, m, set(a, b, c, d));
		check();
		return r;
	}

	public static function int(o:Ptr, m:Ptr, a:Int64 = 0, b:Int64 = 0, c:Int64 = 0, d:Int64 = 0):Int {
		var r = JniEnv.CallIntMethodA(env, o, m, set(a, b, c, d));
		check();
		return r;
	}

	public static function bool(o:Ptr, m:Ptr, a:Int64 = 0, b:Int64 = 0, c:Int64 = 0, d:Int64 = 0):Bool {
		var r = JniEnv.CallBooleanMethodA(env, o, m, set(a, b, c, d)) & 0xff;
		check();
		return r != 0;
	}

	public static function float(o:Ptr, m:Ptr, a:Int64 = 0, b:Int64 = 0, c:Int64 = 0, d:Int64 = 0):Float {
		var r:Float = JniEnv.CallFloatMethodA(env, o, m, set(a, b, c, d));
		check();
		return r;
	}

	public static function double(o:Ptr, m:Ptr, a:Int64 = 0, b:Int64 = 0, c:Int64 = 0, d:Int64 = 0):Float {
		var r:Float = JniEnv.CallDoubleMethodA(env, o, m, set(a, b, c, d));
		check();
		return r;
	}

	public static function long(o:Ptr, m:Ptr, a:Int64 = 0, b:Int64 = 0, c:Int64 = 0, d:Int64 = 0):Int64 {
		var r = JniEnv.CallLongMethodA(env, o, m, set(a, b, c, d));
		check();
		return r;
	}

	// a static String field's text (android.os.Build's)
	public static function staticString(cls:Ptr, name:String):String {
		var s = JniEnv.GetStaticObjectField(env, cls, staticField(cls, name, "Ljava/lang/String;"));
		check();
		var r = fromString(s);
		deleteLocal(s);
		return r;
	}

	public static function staticObj(cls:Ptr, m:Ptr, a:Int64 = 0, b:Int64 = 0, c:Int64 = 0, d:Int64 = 0):Ptr {
		var r = JniEnv.CallStaticObjectMethodA(env, cls, m, set(a, b, c, d));
		check();
		return r;
	}

	public static function staticBool(cls:Ptr, m:Ptr, a:Int64 = 0, b:Int64 = 0, c:Int64 = 0, d:Int64 = 0):Bool {
		var r = JniEnv.CallStaticBooleanMethodA(env, cls, m, set(a, b, c, d)) & 0xff;
		check();
		return r != 0;
	}

	public static function service(name:String):Ptr {
		var context = cls("android.content.Context");
		var key = string(name);
		var value = obj(activity, method(context, "getSystemService", "(Ljava/lang/String;)Ljava/lang/Object;"), key.toI64());
		deleteLocal(key);
		return value;
	}

	public static function staticInt(cls:Ptr, m:Ptr, a:Int64 = 0, b:Int64 = 0, c:Int64 = 0, d:Int64 = 0):Int {
		var r = JniEnv.CallStaticIntMethodA(env, cls, m, set(a, b, c, d));
		check();
		return r;
	}

	public static inline function global(o:Ptr):Ptr
		return JniEnv.NewGlobalRef(env, o);

	public static inline function deleteGlobal(o:Ptr)
		JniEnv.DeleteGlobalRef(env, o);

	public static inline function deleteLocal(o:Ptr)
		JniEnv.DeleteLocalRef(env, o);

	// a java.lang.String of s (a local reference)
	public static function string(s:String):Ptr
		return Arena.scopedValue(a -> JniEnv.NewString(env, a.wstring(s), s.length));

	// a String[] of the strings (a local reference)
	public static function strings(a:Array<String>):Ptr {
		var r = JniEnv.NewObjectArray(env, a.length, cls("java.lang.String"), Ptr.nil());
		check();
		for (i in 0...a.length) {
			var s = string(a[i]);
			JniEnv.SetObjectArrayElement(env, r, i, s);
			deleteLocal(s);
		}
		return r;
	}

	// an int[]'s values
	public static function ints(a:Ptr):Array<Int> {
		if (a.isNull()) return [];
		var n = JniEnv.GetArrayLength(env, a);
		return Arena.scopedValue(m -> {
			var buf:Ptr<Int32> = m.alloc(4 * n + 4);
			JniEnv.GetIntArrayRegion(env, a, 0, n, buf);
			[for (i in 0...n) buf[i]];
		});
	}

	// a CharSequence's text (toString first: an Editable is one)
	public static function text(cs:Ptr):String {
		if (cs.isNull()) return "";
		var s = obj(cs, method(cls("java.lang.CharSequence"), "toString", "()Ljava/lang/String;"));
		var r = fromString(s);
		deleteLocal(s);
		return r;
	}

	// a java.lang.String's text
	public static function fromString(js:Ptr):String {
		if (js.isNull()) return "";
		var e = env;
		var n = JniEnv.GetStringLength(e, js);
		return Arena.scopedValue(a -> {
			var buf = a.alloc(2 * n + 2, 2);
			JniEnv.GetStringRegion(e, js, 0, n, buf);
			var s = hxmc.rt.Str.make2(n);
			LibC.memcpy(hxmc.rt.Str.unitsAddr(s), buf, (2 * n : Int64));
			s;
		});
	}

	// natives of a class: name, JNI signature, the @:hxmc.callback's address
	public static function registerNatives(cls:Ptr, natives:Array<{name:String, sig:String, fn:Ptr}>) {
		Arena.scoped(a -> {
			var m = a.alloc(24 * natives.length);
			for (i in 0...natives.length) {
				Mem.setPtr(m, 24 * i, a.cstring(natives[i].name));
				Mem.setPtr(m, 24 * i + 8, a.cstring(natives[i].sig));
				Mem.setPtr(m, 24 * i + 16, natives[i].fn);
			}
			if (JniEnv.RegisterNatives(env, cls, m, natives.length) != 0) {
				check();
				throw "helder.app.os: RegisterNatives failed";
			}
		});
	}

	// a scope of local references (the code the system's looper calls on the
	// main thread has no Java frame that would free them)
	public static inline function pushFrame()
		JniEnv.PushLocalFrame(env, 64);

	public static inline function popFrame()
		JniEnv.PopLocalFrame(env, Ptr.nil());
}
