package helder.platform.windows;

import helder.web.Preferences.PreferenceValues;
import helder.platform.windows.User32;
import hxmc.unsafe.*;

@:hxmc.unsafe(gc)
class Settings {
	public static function read(v:PreferenceValues) {
		Arena.scoped(a -> {
			var data:Ptr<Int32> = a.alloc(4), size:Ptr<Int32> = a.alloc(4);
			size.value = 4;
			var hkcu = Ptr.ofI64(haxe.Int64.make(0xFFFFFFFF, 0x80000001));
			if (Advapi32.RegGetValueW(hkcu, a.wstring("Software\\Microsoft\\Accessibility"), a.wstring("TextScaleFactor"), 0x10,
				Ptr.nil(), data, size) == 0 && data.value > 0) v.textScale = data.value / 100;
			if (User32.SystemParametersInfoW(0x1042, 0, data, 0) != 0) v.reducedMotion = data.value == 0;
			// (Personalization's Transparency effects off; RRF_RT_REG_DWORD)
			size.value = 4;
			if (Advapi32.RegGetValueW(hkcu, a.wstring("Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize"), a.wstring("EnableTransparency"),
				0x10, Ptr.nil(), data, size) == 0) v.reducedTransparency = data.value == 0;
			// HIGHCONTRASTW: length, flags, scheme pointer.
			var hc:Ptr<Int32> = a.alloc(16);
			hc[0] = 16;
			// (a contrast theme on: its few colours forced, Media Queries 5's forced-colors)
			if (User32.SystemParametersInfoW(0x42, 16, hc, 0) != 0 && hc[1] & 1 != 0) {
				v.contrast = More;
				v.forcedColors = true;
			}
		});
	}
}
