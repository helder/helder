import helder.ui.UiWindow;
import helder.view.*;

// World's report: box-sizing held; a property no style holds warns at its line in the module
class ModuleMiss implements Markup {
	static function main() {
		final m = helder.css.CssModule.load("card.module.css");
		UiWindow.run(<div className={m.card}><div className={m.odd}>a</div></div>, {title: "Module", width: 200, height: 100});
	}
}
