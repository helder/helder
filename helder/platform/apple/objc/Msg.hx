package helder.platform.apple.objc;

import hxmc.unsafe.*;

// objc_msgSend, one typed C call per shape (Sender; AppKit's, UIKit's,
// WebKit's and Metal's): a message is
// `Msg.idPtr(receiver, ObjC.sel("initWithUTF8String:"), cstring)`. Names: the
// result (id, v: void, i: an NSInteger or NSUInteger, b: BOOL, f: a double,
// or a struct), then the arguments. Structs go by value (arm64: hxmc's
// structs by value; x86-64 would need objc_msgSend_stret for results over
// 16 bytes).
@:build(helder.platform.apple.objc.Sender.build())
@:hxmc.unsafe(gc)
class Msg {
	// objc_msgSend's address (libobjc is loaded: Runtime imports from it),
	// looked up at the first message: a class's static init may send one
	// before Msg's own has run (examples/signup's Look: the fonts' cache
	// path, NSFileManager's), and a static final read then is null
	public static var send(get, never):Ptr;

	static var sender = Ptr.nil();

	static inline function get_send():Ptr
		return sender.isNull() ? (sender = Posix.dlsym(Ptr.ofI64(-2), Mem.cstr("objc_msgSend"))) : sender; // (RTLD_DEFAULT)

	static function id(self:Ptr, sel:Ptr):Ptr;
	static function idPtr(self:Ptr, sel:Ptr, a:Ptr):Ptr;
	static function idPtrPtr(self:Ptr, sel:Ptr, a:Ptr, b:Ptr):Ptr;
	static function idPtrPtrPtr(self:Ptr, sel:Ptr, a:Ptr, b:Ptr, c:Ptr):Ptr;
	static function idInt(self:Ptr, sel:Ptr, a:Int64):Ptr;
	static function idFloat(self:Ptr, sel:Ptr, a:Float):Ptr;
	static function idFloatBool(self:Ptr, sel:Ptr, a:Float, b:Bool):Ptr;
	static function idIntPtr(self:Ptr, sel:Ptr, a:Int64, b:Ptr):Ptr;
	static function idFloatPtrPtrPtrBool(self:Ptr, sel:Ptr, a:Float, b:Ptr, c:Ptr, d:Ptr, e:Bool):Ptr;
	static function idIntInt(self:Ptr, sel:Ptr, a:Int64, b:Int64):Ptr;
	static function idPtrIntInt(self:Ptr, sel:Ptr, a:Ptr, b:Int64, c:Int64):Ptr;
	static function idIntIntIntBool(self:Ptr, sel:Ptr, a:Int64, b:Int64, c:Int64, d:Bool):Ptr;
	static function idIntPtrPtrBool(self:Ptr, sel:Ptr, a:Int64, b:Ptr, c:Ptr, d:Bool):Ptr;
	static function idRectIntIntBool(self:Ptr, sel:Ptr, r:CGRect, a:Int64, b:Int64, c:Bool):Ptr;
	static function idRect(self:Ptr, sel:Ptr, r:CGRect):Ptr;
	static function idSize(self:Ptr, sel:Ptr, size:CGSize):Ptr;
	static function idPtrIntIntIntIntBoolBoolPtrIntIntInt(self:Ptr, sel:Ptr, planes:Ptr, width:Int64, height:Int64, bits:Int64, samples:Int64,
		alpha:Bool, planar:Bool, colorSpace:Ptr, format:Int64, stride:Int64, pixelBits:Int64):Ptr;
	static function idPoint(self:Ptr, sel:Ptr, p:CGPoint):Ptr;
	static function idPtrInt(self:Ptr, sel:Ptr, a:Ptr, b:Int64):Ptr;
	// (NSSpellChecker's: an NSRange by value as two NSUIntegers)
	static function idPtrIntIntIntPtrIntPtrPtr(self:Ptr, sel:Ptr, a:Ptr, b:Int64, c:Int64, d:Int64, e:Ptr, f:Int64, g:Ptr, h:Ptr):Ptr;
	static function idIntIntPtrPtrInt(self:Ptr, sel:Ptr, a:Int64, b:Int64, c:Ptr, d:Ptr, e:Int64):Ptr;
	// (NSEvent's otherEventWithType:location:modifierFlags:timestamp:windowNumber:context:subtype:data1:data2:)
	static function idIntPointIntFloatIntPtrIntIntInt(self:Ptr, sel:Ptr, a:Int64, p:CGPoint, b:Int64, c:Float, d:Int64, e:Ptr, f:Int64, g:Int64, h:Int64):Ptr;
	static function rectRect(self:Ptr, sel:Ptr, r:CGRect):CGRect;
	static function rectRectPtr(self:Ptr, sel:Ptr, r:CGRect, a:Ptr):CGRect;
	static function idIntPointIntFloatIntPtrPtrPtrBoolU16(self:Ptr, sel:Ptr, a:Int64, p:CGPoint, b:Int64, c:Float, d:Int64, e:Ptr, f:Ptr, g:Ptr, h:Bool,
		i:UInt16):Ptr;
	static function v(self:Ptr, sel:Ptr):Void;
	static function vPtr(self:Ptr, sel:Ptr, a:Ptr):Void;
	static function vInt(self:Ptr, sel:Ptr, a:Int64):Void;
	static function vBool(self:Ptr, sel:Ptr, a:Bool):Void;
	static function vFloat(self:Ptr, sel:Ptr, a:Float):Void;
	static function vSize(self:Ptr, sel:Ptr, a:CGSize):Void;
	static function vRect(self:Ptr, sel:Ptr, a:CGRect):Void;
	static function vPoint(self:Ptr, sel:Ptr, a:CGPoint):Void;
	static function vRectPtr(self:Ptr, sel:Ptr, frame:CGRect, contents:Ptr):Void;
	static function vRectBool(self:Ptr, sel:Ptr, a:CGRect, b:Bool):Void;
	static function rectInt(self:Ptr, sel:Ptr, a:Int64):CGRect;
	static function fIntInt(self:Ptr, sel:Ptr, a:Int64, b:Int64):Float;
	static function idPtrBool(self:Ptr, sel:Ptr, a:Ptr, b:Bool):Ptr;
	static function vPointBool(self:Ptr, sel:Ptr, a:CGPoint, b:Bool):Void;
	static function vPtrBool(self:Ptr, sel:Ptr, a:Ptr, b:Bool):Void;
	static function vPtrPtr(self:Ptr, sel:Ptr, a:Ptr, b:Ptr):Void;
	static function vPtrPtrPtr(self:Ptr, sel:Ptr, a:Ptr, b:Ptr, c:Ptr):Void;
	static function vPtrPtrPtrPtr(self:Ptr, sel:Ptr, a:Ptr, b:Ptr, c:Ptr, d:Ptr):Void;
	static function vPtrBoolPtr(self:Ptr, sel:Ptr, a:Ptr, b:Bool, c:Ptr):Void;
	// (an NSRange by value: two NSUIntegers)
	static function vPtrIntInt(self:Ptr, sel:Ptr, a:Ptr, b:Int64, c:Int64):Void;
	static function vPtrIntPtr(self:Ptr, sel:Ptr, a:Ptr, b:Int64, c:Ptr):Void;
	// (an NSRange by value: its location and length)
	static function vIntInt(self:Ptr, sel:Ptr, a:Int64, b:Int64):Void;
	static function vPtrIntIntIntInt(self:Ptr, sel:Ptr, a:Ptr, b:Int64, c:Int64, d:Int64, e:Int64):Void;
	static function vIntPtr(self:Ptr, sel:Ptr, a:Int64, b:Ptr):Void;
	static function vIntPtrPtr(self:Ptr, sel:Ptr, a:Int64, b:Ptr, c:Ptr):Void;
	static function vBoolPtr(self:Ptr, sel:Ptr, a:Bool, b:Ptr):Void;
	static function vPtrPtrIntInt(self:Ptr, sel:Ptr, a:Ptr, b:Ptr, c:Int64, d:Int64):Void;
	static function vRectPtrInt(self:Ptr, sel:Ptr, r:CGRect, a:Ptr, b:Int64):Void;
	// (NSFileCoordinator's coordinate…ItemAtURL:options:error:byAccessor:)
	static function vPtrIntPtrPtr(self:Ptr, sel:Ptr, a:Ptr, b:Int64, c:Ptr, d:Ptr):Void;
	// (NSURL's bookmarks, NSFileManager's listing: helder.platform.apple.AppleFolders)
	static function idIntPtrPtrPtr(self:Ptr, sel:Ptr, a:Int64, b:Ptr, c:Ptr, d:Ptr):Ptr;
	static function idPtrIntPtrPtrPtr(self:Ptr, sel:Ptr, a:Ptr, b:Int64, c:Ptr, d:Ptr, e:Ptr):Ptr;
	static function idPtrPtrIntPtr(self:Ptr, sel:Ptr, a:Ptr, b:Ptr, c:Int64, d:Ptr):Ptr;
	static function b(self:Ptr, sel:Ptr):Bool;
	static function bPtr(self:Ptr, sel:Ptr, a:Ptr):Bool;
	static function bPtrPtr(self:Ptr, sel:Ptr, a:Ptr, b:Ptr):Bool;
	static function bPtrPtrPtr(self:Ptr, sel:Ptr, a:Ptr, b:Ptr, c:Ptr):Bool;
	static function bInt(self:Ptr, sel:Ptr, a:Int64):Bool;
	static function bIntPtr(self:Ptr, sel:Ptr, a:Int64, b:Ptr):Bool;
	static function i(self:Ptr, sel:Ptr):Int64;
	static function iInt(self:Ptr, sel:Ptr, a:Int64):Int64;
	static function iPointInt(self:Ptr, sel:Ptr, p:CGPoint, a:Int64):Int64;
	static function iPtr(self:Ptr, sel:Ptr, a:Ptr):Int64;
	static function u16Int(self:Ptr, sel:Ptr, a:Int64):UInt16;
	static function f(self:Ptr, sel:Ptr):Float;
	// (a C float: GameController's values)
	static function f32(self:Ptr, sel:Ptr):Float32;
	static function fFloatPtr(self:Ptr, sel:Ptr, a:Float, b:Ptr):Float;
	static function rect(self:Ptr, sel:Ptr):CGRect;
	static function point(self:Ptr, sel:Ptr):CGPoint;
	static function pointPointPtr(self:Ptr, sel:Ptr, p:CGPoint, view:Ptr):CGPoint;
	static function pointPtr(self:Ptr, sel:Ptr, a:Ptr):CGPoint;
	static function pointPoint(self:Ptr, sel:Ptr, p:CGPoint):CGPoint;
	static function insets(self:Ptr, sel:Ptr):UIEdgeInsets;
	static function idPtrFloat(self:Ptr, sel:Ptr, a:Ptr, b:Float):Ptr;
	static function idFloat4(self:Ptr, sel:Ptr, a:Float, b:Float, c:Float, d:Float):Ptr;
	static function bPtrPointPtr(self:Ptr, sel:Ptr, a:Ptr, p:CGPoint, b:Ptr):Bool;
	static function vPtrInt(self:Ptr, sel:Ptr, a:Ptr, b:Int64):Void;
	static function iPtrPtr(self:Ptr, sel:Ptr, a:Ptr, b:Ptr):Int64;
	static function vInsets(self:Ptr, sel:Ptr, a:UIEdgeInsets):Void;
	static function vPtrPtrInt(self:Ptr, sel:Ptr, a:Ptr, b:Ptr, c:Int64):Void;
	static function idFloatFloat(self:Ptr, sel:Ptr, a:Float, b:Float):Ptr;
	static function idPtrIntBool(self:Ptr, sel:Ptr, a:Ptr, b:Int64, c:Bool):Ptr;
	static function idPtrIntPtrPtr(self:Ptr, sel:Ptr, a:Ptr, b:Int64, c:Ptr, d:Ptr):Ptr;
	static function idRectPtr(self:Ptr, sel:Ptr, r:CGRect, a:Ptr):Ptr;
	static function vPtrPtrIntPtr(self:Ptr, sel:Ptr, a:Ptr, b:Ptr, c:Int64, d:Ptr):Void;
	static function vPtrPtrBool(self:Ptr, sel:Ptr, a:Ptr, b:Ptr, c:Bool):Void;
	static function size(self:Ptr, sel:Ptr):CGSize;
	static function idPtrPtrInt(self:Ptr, sel:Ptr, a:Ptr, b:Ptr, c:Int64):Ptr;
	static function vClear(self:Ptr, sel:Ptr, c:MTLClearColor):Void;
	static function vViewport(self:Ptr, sel:Ptr, v:MTLViewport):Void;
	static function vRegionIntIntPtrIntInt(self:Ptr, sel:Ptr, r:MTLRegion, level:Int64, slice:Int64, bytes:Ptr, bytesPerRow:Int64, bytesPerImage:Int64):Void;
	static function vRegionIntPtrInt(self:Ptr, sel:Ptr, r:MTLRegion, level:Int64, bytes:Ptr, bytesPerRow:Int64):Void;
	static function vIntIntIntInt(self:Ptr, sel:Ptr, a:Int64, b:Int64, c:Int64, d:Int64):Void;
	static function vIntIntIntPtrIntIntIntInt(self:Ptr, sel:Ptr, a:Int64, b:Int64, c:Int64, d:Ptr, e:Int64, f:Int64, g:Int64, h:Int64):Void;
	static function vSizeSize(self:Ptr, sel:Ptr, a:MTLSize, b:MTLSize):Void;
	static function vPtrIntSize(self:Ptr, sel:Ptr, a:Ptr, b:Int64, c:MTLSize):Void;
	static function vIntPtrInt(self:Ptr, sel:Ptr, a:Int64, b:Ptr, c:Int64):Void;
	static function vIntIntPtrIntPtrInt(self:Ptr, sel:Ptr, a:Int64, b:Int64, c:Ptr, d:Int64, e:Ptr, f:Int64):Void;
	static function vCopy(self:Ptr, sel:Ptr, texture:Ptr, slice:Int64, level:Int64, origin:MTLOrigin, size:MTLSize, buffer:Ptr, offset:Int64,
		bytesPerRow:Int64, bytesPerImage:Int64):Void;
	static function vScissor(self:Ptr, sel:Ptr, r:MTLScissorRect):Void;
	static function vF32F32F32(self:Ptr, sel:Ptr, a:Float32, b:Float32, c:Float32):Void;
	static function vF32F32F32F32(self:Ptr, sel:Ptr, a:Float32, b:Float32, c:Float32, d:Float32):Void;
	static function vF32(self:Ptr, sel:Ptr, a:Float32):Void;
	static function vUpload(self:Ptr, sel:Ptr, buffer:Ptr, offset:Int64, bytesPerRow:Int64, bytesPerImage:Int64, size:MTLSize, texture:Ptr, slice:Int64,
		level:Int64, origin:MTLOrigin):Void;
	static function vCopyTexture(self:Ptr, sel:Ptr, texture:Ptr, slice:Int64, level:Int64, origin:MTLOrigin, size:MTLSize, to:Ptr, toSlice:Int64,
		toLevel:Int64, toOrigin:MTLOrigin):Void;
}
