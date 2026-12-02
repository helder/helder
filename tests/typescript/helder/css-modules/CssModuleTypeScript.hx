@:typescript("./probe", "probe.d.ts")
@:typescript.classes(CssModuleProbe)
@:typescript.renderers(helder.engine.ui.HtmlRenderer)
@:build(helder.tools.tsc.api.Manifest.build())
class CssModuleTypeScript {}
