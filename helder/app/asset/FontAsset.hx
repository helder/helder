package helder.app.asset;

import helder.web.assets.Assets;
import helder.web.assets.Files;

import helder.engine.text.FontFile;
import helder.engine.text.SystemFonts;

// Asset.font's loader: the file's faces added to the program's fonts
// (SystemFonts.add: ui finds them by their family's name, before the
// system's), the first face the value. A reload's face is put in the old
// one (FontFile.replace: a new id, so atlases draw its glyphs again, and
// ui's texts laid out again), not added again.
class FontAsset {
	static final added = new Map<String, Bool>();

	public static function load(key:String, ?file:String):Asset<FontFile>
		return AssetHandles.handle("font", key, _ -> {
			helder.engine.text.Woff.use();
			var bytes = Files.read(key, file);
			var face = if (added.exists(key)) FontFile.parse(bytes) else {
				var faces = SystemFonts.get().add(bytes);
				if (faces.length == 0) throw 'not a font this reads (OpenType: TrueType or CFF outlines)';
				added.set(key, true);
				faces[0];
			}
			face;
		}, (old, fresh) -> {
			old.replace(fresh);
			old;
		});
}
