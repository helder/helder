package studio;

import helder.ui.*;
import studio.Theme;
import helder.view.*;
import helder.view.Flow.*;
import helder.view.graph.Graph.*;
import helder.view.graph.Read;
import studio.FileTree.FileKind;
import studio.Theme.c;

using StringTools;

// A file of the tree that is neither a page nor code, in a viewer of its
// kind: an image fitted or at 1:1, its size, format and bytes, and where it
// is used (each line of the project's code and design files naming it); a
// font's specimen (its family, the alphabet, a line at several sizes); any
// other file's kind and size. glTF and audio show their size only (their
// viewers are not made yet).
@:renderer(helder.ui.view.NodeRenderer)
class FileView implements Markup {
	public static function view(studio:Studio):View {
		var path = studio.shown(), tree = studio.tree;
		if (path == null || tree == null) return null;
		var kind = FileTree.kindOf(path);
		var actual = signal(false);
		return <view tag="file-view" flexGrow={1} minHeight={0}>
			<view tag="file-head" flexDirection="row" alignItems="center" columnGap={10} height={44} padding="0 14" borderWidth="0 0 1 0" borderColor={c("line")} flexShrink={0}>
				<image src={icon(kind)} width={Theme.ICON} height={Theme.ICON} color={c(hue(kind))}/>
				<text fontWeight={Theme.MEDIUM} lineClamp={1}>{haxe.io.Path.withoutDirectory(path)}</text>
				<text fontSize={Theme.SMALL} color={c("fg3")} lineClamp={1} flexShrink={1}>{info(studio, path, kind)}</text>
				<view flexGrow={1}/>
				<Show when={kind == Image}>
					<view style={Theme.seg}>
						<button tag="view-fit" style={Theme.segItem} aria-label="Fit" data-state={actual() ? null : "selected"} onPress={() -> actual(false)}><text>Fit</text></button>
						<button tag="view-actual" style={Theme.segItem} aria-label="1:1" data-state={actual() ? "selected" : null} onPress={() -> actual(true)}><text>1:1</text></button>
					</view>
				</Show>
			</view>
			{switch kind {
				case Image: imageView(studio, path, actual);
				case Font: fontView(path);
				case _: <view flexGrow={1} alignItems="center" justifyContent="center" rowGap={6}>
						<image src={icon(kind)} width={32} height={32} color={c("fg3")}/>
						<text color={c("fg2")}>{kind == Model ? "A 3D model: its viewer is not made yet." : kind == Audio ? "A sound: its player is not made yet." : "No viewer for this file."}</text>
					</view>;
			}}
		</view>;
	}

	public static function icon(kind:FileKind):Svg
		return switch kind {
			case Dir: Icons.folder;
			case Design: Icons.penTool;
			case Story: Icons.bookOpen;
			case Code: Icons.fileCode;
			case Image: Icons.image;
			case Font: Icons.font;
			case Model: Icons.model;
			case Audio: Icons.audioLines;
			case Other: Icons.file;
		}

	// its icon's colour (Theme's kind-*)
	public static function hue(kind:FileKind):String
		return "kind-" + kind;

	// (its size on disk, an image's pixels and format)
	static function info(studio:Studio, path:String, kind:FileKind):String {
		var parts = [];
		if (kind == Image) {
			var s = try studio.designs.imageSize(path) catch (_:Dynamic) null;
			if (s != null) parts.push(Math.round(s.w) + " × " + Math.round(s.h));
			parts.push(haxe.io.Path.extension(path).toUpperCase());
		}
		var bytes = size(path);
		if (bytes >= 0) parts.push(bytes < 1024 ? '$bytes B' : bytes < 1024 * 1024 ? Math.round(bytes / 1024) + " KB" : Math.round(bytes / 1024 / 102.4) / 10 + " MB");
		return parts.join(" · ");
	}

	static function size(path:String):Int {
		#if (hxmc.target == "wasm32-wasi")
		return -1;
		#else
		return try sys.FileSystem.stat(path).size catch (_:Dynamic) -1;
		#end
	}

	static function imageView(studio:Studio, path:String, actual:Read<Bool>):View {
		var img:Dynamic = try studio.designs.image(path) catch (e:Dynamic) null;
		var s = try studio.designs.imageSize(path) catch (_:Dynamic) {w: 0.0, h: 0.0};
		var uses = usesOf(studio, path);
		return <view flexGrow={1} minHeight={0}>
			<scroll tag="image-stage" flexGrow={1} minHeight={0} background={c("canvas")} padding={24}>
				<view minHeight="100%" alignItems="center" justifyContent="center">
					{img == null ? <text color={c("fg3")}>{"Images are read natively (not in the browser yet)."}</text>
						: <image tag="image-shown" src={img} width={actual() ? s.w : s.w * fit(s)} height={actual() ? s.h : s.h * fit(s)}/>}
				</view>
			</scroll>
			<view tag="image-uses" style={Theme.section} flexShrink={0} maxHeight="40%">
				<view style={Theme.sectionHead}><image src={Icons.fileCode} width={12} height={12}/><text>{uses.length == 0 ? "Not used yet" : "Used in " + uses.length + " place" + (uses.length == 1 ? "" : "s")}</text></view>
				<scroll minHeight={0}>
					{[for (u in uses) <button style={Theme.navItem} aria-label={u.file} onPress={() -> studio.openCode(u.path)}>
						<text fontFamily={Theme.CODE} fontSize={Theme.SMALL} color={c("fg2")} flexShrink={0}>{u.file + ":" + u.line}</text>
						<text fontFamily={Theme.CODE} fontSize={Theme.SMALL} color={c("fg3")} lineClamp={1} textOverflow="ellipsis" flexShrink={1}>{u.text}</text>
					</button>]}
				</scroll>
			</view>
		</view>;
	}

	// (fitted: at most 720 by 440 points, never past 1:1)
	static function fit(s:{w:Float, h:Float}):Float
		return Math.min(1, Math.min(720 / Math.max(1, s.w), 440 / Math.max(1, s.h)));

	// each line of the project's code and design files naming the file (by its name)
	public static function usesOf(studio:Studio, path:String):Array<{path:String, file:String, line:Int, text:String}> {
		var name = haxe.io.Path.withoutDirectory(path), out = [];
		for (f in studio.project.sources()) {
			var text = try Files.read(f) catch (_:Dynamic) continue;
			if (text.indexOf(name) < 0) continue;
			var lines = text.split("\n");
			for (i in 0...lines.length)
				if (lines[i].indexOf(name) >= 0) out.push({path: f, file: studio.tree.relative(f), line: i + 1, text: lines[i].trim()});
		}
		return out;
	}

	// a font's specimen: the face added to the studio's fonts, its family drawn
	static function fontView(path:String):View {
		var family = try {
			#if (hxmc.target == "wasm32-wasi")
			null;
			#else
			var faces = helder.text.SystemFonts.get().add(sys.io.File.getBytes(path));
			faces.length == 0 ? null : faces[0].family;
			#end
		} catch (_:Dynamic) null;
		if (family == null) return <view flexGrow={1} alignItems="center" justifyContent="center"><text color={c("fg3")}>{"This font could not be read here."}</text></view>;
		return <scroll tag="font-specimen" flexGrow={1} minHeight={0} padding="20 24" rowGap={14}>
			<text fontFamily={family} fontSize={64} color={c("fg")}>Aa</text>
			<text fontFamily={family} fontSize={20} color={c("fg")}>{family}</text>
			<text fontFamily={family} fontSize={16} color={c("fg2")}>ABCDEFGHIJKLMNOPQRSTUVWXYZ</text>
			<text fontFamily={family} fontSize={16} color={c("fg2")}>abcdefghijklmnopqrstuvwxyz 0123456789</text>
			{[for (size in [12, 16, 24, 36]) <view flexDirection="row" alignItems="baseline" columnGap={12}>
				<text fontFamily={Theme.CODE} fontSize={Theme.SMALL} color={c("fg3")} width={28}>{Std.string(size)}</text>
				<text fontFamily={family} fontSize={size} color={c("fg")} lineClamp={1}>Sphinx of black quartz, judge my vow.</text>
			</view>]}
		</scroll>;
	}
}
