package helder.app.asset;

#if macro
import helder.web.assets.AssetMacro;
import haxe.macro.Expr;
import helder.core.compiler.HaxeAdapter;
import helder.core.compiler.Kernel;

// Asset.image(path), font, sound, bytes and embed as definitions
// (helder/tools/compiler/README.md 4): the argument, a path literal relative
// to the asset root, read through the definitions' kernel (anything else is
// rejected as not static, at its position), and handled as AssetMacro has
// it: the file found and bundled, the typed handle returned.
class AssetDefinition implements Definition<HaxeAdapter, Expr> {
	public final name:String;

	final kind:String;

	public function new(kind:String) {
		this.kind = kind;
		name = "Asset." + kind;
	}

	public function generate(arg:KNode, a:HaxeAdapter):Expr {
		// (the check: AssetCheck's, TypeScript's the same)
		var path = new AssetCheck(kind).generate(arg, a);
		return switch kind {
			case "strings": StringsMacro.make(path);
			case "embed": AssetMacro.embed(path);
			case k: handle(path, k);
		}
	}

	// a typed asset's handle (Asset.image, font, sound, bytes): the file found
	// and bundled, its kind's loader called with its key
	static function handle(path:String, kind:String):Expr {
		var f = AssetMacro.find(path, kind);
		AssetMacro.bundle(path, f, false);
		var loader = switch kind {
			case "image": macro helder.app.asset.ImageAsset.load;
			case "font": macro helder.app.asset.FontAsset.load;
			case "sound": macro helder.app.asset.BytesAsset.sound;
			case _: macro helder.app.asset.BytesAsset.load;
		}
		return macro @:pos(haxe.macro.Context.currentPos()) $loader(${AssetMacro.key(path, false)}, $v{AssetMacro.devPath(f)});
	}

	// (the forwarders': Asset's @:definition macros)
	public static function forward(kind:String, path:Expr):Expr {
		var d = new AssetDefinition(kind);
		var a = new HaxeAdapter(d.name);
		return d.generate(a.node(path), a);
	}
}
#end
