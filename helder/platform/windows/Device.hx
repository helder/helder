package helder.platform.windows;

import helder.app.os.DeviceInfo.DeviceDetails;
#if (hxmc.target == "windows-x86_64" || hxmc.target == "windows-arm64" || (!hxmc.target && helder.os == "windows"))
import helder.platform.windows.User32;
import hxmc.unsafe.*;
#end

// Device on Windows: RtlGetVersion's version, the registry's BIOS product
// name and maker.
@:hxmc.unsafe(gc)
class Device {
	public static function details():DeviceDetails {
		var d:DeviceDetails = {model: "", manufacturer: "", os: "Windows", osVersion: "", kind: Desktop};
		#if (hxmc.target == "windows-x86_64" || hxmc.target == "windows-arm64" || (!hxmc.target && helder.os == "windows"))
		Arena.scoped(a -> {
			// (RTL_OSVERSIONINFOW: its size, major, minor, build, platform, a service pack's 128 characters)
			var v:Ptr<Int32> = a.alloc(276, 4);
			v[0] = 276;
			var f = Procs.GetProcAddress(Kernel.GetModuleHandleW(a.wstring("ntdll.dll")), a.cstring("RtlGetVersion"));
			if (!f.isNull() && Version.call(f, v) == 0) d.osVersion = '${v[1]}.${v[2]}.${v[3]}';
			var hklm = Ptr.ofI64(haxe.Int64.make(0xFFFFFFFF, 0x80000002));
			function value(name:String):String {
				var buf = a.alloc(512, 2), size:Ptr<Int32> = a.alloc(4);
				size.value = 510;
				// (RRF_RT_REG_SZ)
				if (Advapi32.RegGetValueW(hklm, a.wstring("HARDWARE\\DESCRIPTION\\System\\BIOS"), a.wstring(name), 2, Ptr.nil(), buf, size) != 0) return "";
				var w:Ptr<UInt16> = cast buf, b = new StringBuf(), k = 0;
				while (w[k] != 0)
					b.addChar(w[k++]);
				return StringTools.trim(b.toString());
			}
			d.model = value("SystemProductName");
			d.manufacturer = value("SystemManufacturer");
		});
		#end
		return d;
	}
}

#if (hxmc.target == "windows-x86_64" || hxmc.target == "windows-arm64" || (!hxmc.target && helder.os == "windows"))
// (each as the rest of helder.app.os declares it: GetModuleHandleW fast as
// User32.hx's Kernel32, GetProcAddress not, as Library.hx; an app with a
// window links them all)
@:hxmc.c @:hxmc.fast @:hxmc.lib("kernel32") private extern class Kernel {
	static function GetModuleHandleW(name:Ptr):Ptr;
}

@:hxmc.c @:hxmc.lib("kernel32") private extern class Procs {
	static function GetProcAddress(module:Ptr, name:Ptr):Ptr;
}

@:hxmc.c private extern class Version {
	@:hxmc.indirect static function call(f:Ptr, info:Ptr):Int;
}
#end
