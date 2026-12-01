import helder.ui.UiWindow;
import helder.view.*;

// World's report: what helder.css supports held; a custom property, which a closed world can't hold, warns at its line in the module
class ModuleMiss implements Markup {
	static function main() {
		final m = helder.css.CssModule.load("card.module.css");
		UiWindow.run(<div className={m.card}><div className={m.odd}>a</div></div>, {title: "Module", width: 200, height: 100});
	}
}
