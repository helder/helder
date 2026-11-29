package studio;

import helder.ui.*;
import studio.Theme;
import helder.ui.code.CodeLanguage.CodeLanguages;
import helder.ui.code.CodeModel;
import helder.ui.code.CodeView;
import helder.view.*;
import helder.view.Flow.*;
import helder.view.graph.Graph.*;
import helder.view.graph.Read;
import studio.Theme.c;

// A file the chat's chip named, read only, over the canvas' left part, at
// its line (Conversation.reading); Escape or its close button puts it away
@:renderer(helder.ui.view.NodeRenderer)
class CodePanel implements Markup {
	public static function view(studio:Studio):View
		return <For each={studio.talk.reading() == null ? [] : [studio.talk.reading()]}>{(r:Read<{file:String, line:Null<Int>}>) ->
			<view tag="code-panel" position="absolute" left={0} top={0} bottom={0} width={covers(studio)} background={c("card")} borderWidth="0 1 0 0"
				borderColor={c("hair2")} onPress={e -> e.stop()} onPointerDown={e -> e.stop()}>
				<view flexDirection="row" alignItems="center" columnGap={8} height={36} padding="0 8 0 14" flexShrink={0} borderWidth="0 0 1 0" borderColor={c("hair")}>
					<text tag="code-panel-file" flexGrow={1} minWidth={0} lineClamp={1} textOverflow="ellipsis" fontFamily={Theme.CODE} fontSize={Theme.SMALL}
						color={c("ink2")}>{label(studio, r())}</text>
					<button tag="code-panel-close" style={Theme.button} aria-label="Close" onPress={() -> studio.talk.reading(null)}>
						<image src={Icons.close} width={Theme.ICON_S} height={Theme.ICON_S}/>
					</button>
				</view>
				{code(studio, r())}
			</view>
		}</For>;

	// the canvas' width it covers (its share, at least MIN; 0: closed): what is laid out beside it
	public static function covers(studio:Studio):Float {
		studio.stageSize();
		return studio.talk.reading() == null ? 0 : Math.max(MIN, studio.stageWidth * SHARE);
	}

	static inline var SHARE = 0.55;
	static inline var MIN = 320.0;

	static function label(studio:Studio, r:{file:String, line:Null<Int>}):String
		return Shell.fileLabel(studio, r.file) + (r.line == null ? "" : ':${r.line}');

	// (the file as the studio has it, unsaved edits too, its line shown)
	static function code(studio:Studio, r:{file:String, line:Null<Int>}):Node {
		var text = studio.docs.get(r.file).text;
		var m = new CodeModel(text);
		m.readOnly = true;
		m.language = CodeLanguages.forPath(r.file);
		var v = new CodeView(m);
		v.currentLine = false;
		v.fontFamily = Theme.CODE;
		v.fontSize = Theme.CODE_SIZE;
		v.lineHeight = Theme.CODE_LINE;
		v.style = v.style.with({flexGrow: 1, minHeight: 0});
		if (r.line != null) {
			var at = 0;
			for (_ in 1...r.line) {
				var n = text.indexOf("\n", at);
				if (n < 0) break;
				at = n + 1;
			}
			v.revealRange(at, at);
		}
		return v;
	}
}
