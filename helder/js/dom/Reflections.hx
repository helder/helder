package helder.js.dom;

import helder.engine.dom.Document;
import helder.engine.dom.Element;
import helder.engine.dom.Names;
import helder.core.url.Url;
import helder.js.Lib.*;
import helder.js.Values;
import helder.js.dom.Bind.*;
import helder.js.dom.Bind.JsDom;

// HTML's reflected content attributes (2.6.1), by interface: a property's
// kind, its name and what its kind takes; its attribute is the name in
// lowercase, or after =. The kinds: $ a string, 0 one where null is the empty
// string, ? a boolean, @ a URL, - a long and # an unsigned long (,default),
// % a clamped one (,default,min,max), ! an enumerated one
// (,missing,invalid,keywords), * one that can be null.
class Reflections {
	// (what Nodes sets first: Media and others have their own of some)
	public static inline var PLAIN = "Image: $name $alt $srcset $sizes $useMap ?isMap #width #height
Source: $type $srcset $sizes $media #width #height
Area: $alt $coords $shape $target $download $ping $rel
Anchor: $target $download $ping $rel $hreflang $type
Mod Time: $dateTime
TableCell: $headers $abbr
Details: ?open $name
Link: $rel $media $type $integrity ?disabled
Meta: $name $content $media $httpEquiv=http-equiv
Data: $value
OList: ?reversed $type
Map: $name
Script: $type $integrity $charset $event $nonce $htmlFor=for ?async ?defer ?noModule
Style: $media ?disabled
Track: $srclang $label ?default
Media: ?controls ?defaultMuted=muted
Video: ?playsInline
IFrame: $srcdoc $name $allow $width $height ?allowFullscreen
Embed: $type $width $height
Object: $type $name $width $height";

	static inline var TABLE = "Paragraph Div Heading Legend TableCaption IFrame Embed Object Image HR Table TableCol TableSection TableRow TableCell: $align
TableCol TableSection TableRow TableCell: $ch=char $chOff=charoff $vAlign
Anchor Area Image IFrame Link Script: !referrerPolicy,,,no-referrer|no-referrer-when-downgrade|same-origin|origin|strict-origin|origin-when-cross-origin|strict-origin-when-cross-origin|unsafe-url
Image Link Media Script: *crossOrigin,,anonymous,anonymous|use-credentials
Image Link Script: !fetchPriority,auto,auto,high|low|auto
Image IFrame Media: !loading,eager,eager,lazy|eager
Image Object Marquee: #hspace #vspace
Image IFrame Frame: @longDesc
Image IFrame Embed Frame Source Script Track Input: @src
IFrame Frame: $scrolling $frameBorder 0marginHeight 0marginWidth
OList UList DList Directory Menu: ?compact
Quote Mod: @cite
Image: !decoding,auto,auto,async|sync|auto @lowsrc 0border
Object: @data $archive $code ?declare $standby @codeBase $codeType 0border
Embed Frame Anchor: $name
Frame: ?noResize
FrameSet: $cols $rows
Param: $name $value $type $valueType
Video: @poster #width #height
Track: !kind,subtitles,metadata,subtitles|captions|descriptions|chapters|metadata
Area: $hreflang $type ?noHref
Anchor: $coords $charset $rev $shape
Link: !as,,,fetch|audio|document|embed|font|image|manifest|object|report|script|sharedworker|style|track|video|worker|xslt @href $hreflang $charset $rev $target
Base: $target
Meta: $scheme
Pre: -width,0
HR: $color ?noShade $size $width
UList LI: $type
LI: -value,0
OList: -start,1
BR: $clear
Table: $border $frame $rules $summary $width 0bgColor 0cellPadding 0cellSpacing
TableCol: $width %span,1,1,1000
TableRow: 0bgColor
TableCell: $axis $height $width ?noWrap 0bgColor %colSpan,1,1,1000 %rowSpan,1,0,65534 !scope,,,row|col|rowgroup|colgroup
Marquee: $bgColor $height ?trueSpeed $width #scrollAmount,6 #scrollDelay,85
Font: 0color $face $size
Body: 0text 0link 0vLink 0aLink 0bgColor $background
Html: $version
Document: 0fgColor=text 0linkColor=link 0vlinkColor=vlink 0alinkColor=alink 0bgColor";

	public static function define(table:String)
		for (line in table.split("\n")) {
			var at = line.indexOf(":");
			for (name in line.substr(0, at).split(" ")) {
				var p = proto(name == "Document" ? name : "HTML" + name + "Element");
				for (entry in line.substr(at + 2).split(" ")) add(p, entry);
			}
		}

	public static function setup() {
		define(TABLE);
		#if helder.eval
		attr(proto("HTMLImageElement"), "currentSrc", currentSrc);
		#end
	}

	#if helder.eval
	// (the source an img's srcset, sizes and <picture> choose)
	static function currentSrc(t:Dynamic):Dynamic {
		var el = self(t, Element), media = Frames.context();
		var v = helder.engine.ui.box.ImageSource.pick(el, media.width, media.height, media.resolution);
		return v == null ? "" : url(el, v);
	}
	#end

	static function add(p:JsObject, entry:String) {
		final kind = entry.charCodeAt(0), args = entry.substr(1).split(","), names = args[0].split("=");
		final name = names[1] ?? names[0].toLowerCase(), words = args.length > 3 ? args[3].split("|") : [], fallback = Std.parseInt(args[1] ?? "") ?? 0;
		function read(t:Dynamic):Dynamic {
			var el = target(t), v = el?.getAttribute(name);
			return switch kind {
				case "?".code: v != null;
				case "@".code: v == null ? "" : url(el, v);
				case "-".code: int(@:privateAccess Element.parseInteger(v) ?? fallback);
				case "#".code: int(@:privateAccess Element.parseNonNegativeInteger(v) ?? fallback);
				case "%".code:
					// (over a long too: clamped, not invalid)
					var digits = ~/^[ \t\n\x0C\r]*(\+?[0-9]+|-0+(?![0-9]))/;
					v == null || !digits.match(v) ? int(fallback) : Math.max(Std.parseInt(args[2]), Math.min(Std.parseInt(args[3]), Math.abs(Std.parseFloat(digits.matched(1)))));
				case "!".code | "*".code:
					var k = v == null ? null : Names.lower(v);
					k == null ? (kind == "*".code ? null : args[1]) : words.contains(k) ? k : args[2];
				case _: v ?? "";
			}
		}
		attr(p, names[0], read, (t, v) -> {
			var el = target(t);
			if (el == null) return;
			switch kind {
				case "?".code: if (bool(v)) el.setAttribute(name, "") else el.removeAttribute(name);
				case "-".code: el.setAttribute(name, Std.string(long(v)));
				case "#".code | "%".code:
					var f = toUint32(v);
					el.setAttribute(name, Std.string(f > 2147483647.0 ? fallback : Std.int(f)));
				case "*".code if (v == null || absent(v)): el.removeAttribute(name);
				case "0".code if (v == null): el.setAttribute(name, "");
				case _: el.setAttribute(name, str(v));
			}
		});
	}

	// (a document's colors are its body's)
	static function target(t:Dynamic):Null<Element>
		return Std.isOfType(t, JsDom) && Std.isOfType((t : JsDom).target, Document) ? ((t : JsDom).target : Document).body : self(t, Element);

	public static function url(el:Element, v:String):String {
		var u = Url.parse(v, Url.parse(el.ownerDocument.baseUrl()));
		return u == null ? v : u.href();
	}
}
