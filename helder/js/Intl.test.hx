package helder.js;

import helder.js.eval.Eval;
import helder.tools.test.Test;

private function js(src:String):String {
	Seed.libInit();
	Seed.libInstallDate();
	Seed.libInstallIntl();
	Seed.libInstallJson();
	Eval.install();
	return try Seed.consoleText(Eval.run(src)) catch (e:Dynamic) "threw " + (try Seed.consoleText(e) catch (_:Dynamic) "?");
}

function tests() {
	describe("Intl", () -> {
		test("namespace, toStringTag, and Groups registration", () -> {
			equals(Groups.named("intl")?.installer, "Intl");
			equals(js("typeof Intl"), "object");
			equals(js("Object.prototype.toString.call(Intl)"), "[object Intl]");
			equals(js("globalThis.Intl === Intl"), "true");
		});

		test("getCanonicalLocales", () -> {
			equals(js("JSON.stringify(Intl.getCanonicalLocales())"), "[]");
			equals(js("JSON.stringify(Intl.getCanonicalLocales('EN-us'))"), '["en-US"]');
			equals(js("JSON.stringify(Intl.getCanonicalLocales(['EN-US', 'en-us', 'zh-hans-cn', 'iw-il']))"), '["en-US","zh-Hans-CN","he-IL"]');
			equals(js("try { Intl.getCanonicalLocales('en_US'); 'ok' } catch (e) { e instanceof RangeError }"), "true");
			equals(js("try { Intl.getCanonicalLocales(''); 'ok' } catch (e) { e instanceof RangeError }"), "true");
		});

		test("supportedValuesOf", () -> {
			equals(js("Intl.supportedValuesOf('calendar').includes('gregory')"), "true");
			equals(js("Intl.supportedValuesOf('currency').includes('USD')"), "true");
			equals(js("Intl.supportedValuesOf('numberingSystem').includes('latn')"), "true");
			equals(js("Intl.supportedValuesOf('timeZone').includes('UTC')"), "true");
			equals(js("Intl.supportedValuesOf('unit').includes('kilometer')"), "true");
			equals(js("Intl.supportedValuesOf('collation').includes('default')"), "true");
			equals(js("try { Intl.supportedValuesOf('invalid'); 'ok' } catch (e) { e instanceof RangeError }"), "true");
		});

		test("NumberFormat decimal, percent, currency, unit, compact", () -> {
			// Decimal & grouping
			equals(js("new Intl.NumberFormat('en-US').format(1234567.89)"), "1,234,567.89");
			equals(js("Intl.NumberFormat('en-US', { useGrouping: false }).format(1234567.89)"), "1234567.89");
			equals(js("new Intl.NumberFormat('de-DE').format(1234567.89)"), "1.234.567,89");
			equals(js("new Intl.NumberFormat('en-US', { minimumFractionDigits: 2, maximumFractionDigits: 2 }).format(42)"), "42.00");
			equals(js("new Intl.NumberFormat('en-US', { maximumFractionDigits: 1 }).format(3.16)"), "3.2");
			equals(js("new Intl.NumberFormat('en-US', { minimumIntegerDigits: 4, useGrouping: false }).format(7)"), "0007");
			equals(js("new Intl.NumberFormat('en-US', { useGrouping: 'min2' }).format(1234)"), "1234");
			equals(js("new Intl.NumberFormat('en-US', { useGrouping: 'min2' }).format(12345)"), "12,345");

			// Bound format getter
			equals(js("const nf = new Intl.NumberFormat('en-US'); const f = nf.format; f(1000) + '|' + (nf.format === f)"), "1,000|true");

			// Percent
			equals(js("new Intl.NumberFormat('en-US', { style: 'percent' }).format(0.75)"), "75%");
			equals(js("new Intl.NumberFormat('en-US', { style: 'percent', minimumFractionDigits: 1 }).format(0.125)"), "12.5%");

			// Currency
			equals(js("new Intl.NumberFormat('en-US', { style: 'currency', currency: 'USD' }).format(1234.5)"), "$1,234.50");
			equals(js("new Intl.NumberFormat('en-US', { style: 'currency', currency: 'JPY' }).format(1234)"), "¥1,234");
			equals(js("new Intl.NumberFormat('en-US', { style: 'currency', currency: 'EUR', currencyDisplay: 'code' }).format(10)"), "EUR\u00A010.00");
			equals(js("try { new Intl.NumberFormat('en-US', { style: 'currency' }); 'ok' } catch (e) { e instanceof TypeError }"), "true");

			// Unit
			equals(js("new Intl.NumberFormat('en-US', { style: 'unit', unit: 'kilometer' }).format(50)"), "50 km");
			equals(js("new Intl.NumberFormat('en-US', { style: 'unit', unit: 'kilometer', unitDisplay: 'long' }).format(50)"), "50 kilometers");
			equals(js("new Intl.NumberFormat('en-US', { style: 'unit', unit: 'second', unitDisplay: 'narrow' }).format(5)"), "5s");

			// Compact notation
			equals(js("new Intl.NumberFormat('en-US', { notation: 'compact' }).format(1500)"), "1.5K");
			equals(js("new Intl.NumberFormat('en-US', { notation: 'compact' }).format(2500000)"), "2.5M");
			equals(js("new Intl.NumberFormat('en-US', { notation: 'compact', compactDisplay: 'long' }).format(1000000000)"), "1 billion");

			// formatToParts, resolvedOptions, supportedLocalesOf
			equals(js("JSON.stringify(new Intl.NumberFormat('en-US').formatToParts(1234.5))"),
				'[{"type":"integer","value":"1"},{"type":"group","value":","},{"type":"integer","value":"234"},{"type":"decimal","value":"."},{"type":"fraction","value":"5"}]');
			equals(js("const o = new Intl.NumberFormat('en-US', { style: 'currency', currency: 'USD' }).resolvedOptions(); o.locale + ':' + o.style + ':' + o.currency + ':' + o.minimumFractionDigits"),
				"en-US:currency:USD:2");
			equals(js("JSON.stringify(Intl.NumberFormat.supportedLocalesOf(['en-us', 'fr-fr']))"), '["en-US","fr-FR"]');
			equals(js("new Intl.NumberFormat('en-US').format(NaN) + '|' + new Intl.NumberFormat('en-US').format(Infinity)"), "NaN|∞");
		});

		test("DateTimeFormat styles, components, timeZone, formatRange", () -> {
			// Fixed UTC instant: 2026-12-04T15:30:45Z (Friday)
			var t = "Date.UTC(2026, 11, 4, 15, 30, 45)";
			equals(js('new Intl.DateTimeFormat("en-US", { timeZone: "UTC" }).format($t)'), "12/4/2026");
			equals(js('Intl.DateTimeFormat("en-US", { timeZone: "UTC", dateStyle: "full" }).format($t)'), "Friday, December 4, 2026");
			equals(js('new Intl.DateTimeFormat("en-US", { timeZone: "UTC", dateStyle: "long" }).format($t)'), "December 4, 2026");
			equals(js('new Intl.DateTimeFormat("en-US", { timeZone: "UTC", dateStyle: "medium" }).format($t)'), "Dec 4, 2026");
			equals(js('new Intl.DateTimeFormat("en-US", { timeZone: "UTC", dateStyle: "short" }).format($t)'), "12/4/26");
			equals(js('new Intl.DateTimeFormat("en-US", { timeZone: "UTC", timeStyle: "short" }).format($t)'), "3:30 PM");
			equals(js('new Intl.DateTimeFormat("en-US", { timeZone: "UTC", timeStyle: "medium" }).format($t)'), "3:30:45 PM");
			equals(js('new Intl.DateTimeFormat("en-US", { timeZone: "UTC", hour: "2-digit", minute: "2-digit", second: "2-digit", hour12: false }).format($t)'), "15:30:45");
			equals(js('new Intl.DateTimeFormat("en-US", { timeZone: "Asia/Tokyo", year: "numeric", month: "2-digit", day: "2-digit", hour: "2-digit", minute: "2-digit", hour12: false }).format($t)'), "12/05/2026, 00:30");
			equals(js('new Intl.DateTimeFormat("en-US", { timeZone: "UTC", weekday: "short", month: "short", day: "numeric" }).format(new Date($t))'), "Fri, Dec 4");

			// formatRange
			equals(js('new Intl.DateTimeFormat("en-US", { timeZone: "UTC", year: "numeric", month: "short", day: "numeric" }).formatRange(Date.UTC(2026, 0, 1), Date.UTC(2026, 0, 10))'),
				"Jan 1, 2026 \u2013 Jan 10, 2026");
			equals(js('new Intl.DateTimeFormat("en-US", { timeZone: "UTC", year: "numeric", month: "short", day: "numeric" }).formatRange($t, $t)'),
				"Dec 4, 2026");

			// formatToParts & resolvedOptions & supportedLocalesOf
			equals(js('new Intl.DateTimeFormat("en-US", { timeZone: "UTC", year: "numeric", month: "long" }).formatToParts($t).map(p => p.type + "=" + p.value).join("|")'),
				"month=December|literal= |year=2026");
			equals(js('const o = new Intl.DateTimeFormat("en-US", { timeZone: "UTC", dateStyle: "medium" }).resolvedOptions(); o.locale + ":" + o.timeZone + ":" + o.dateStyle'),
				"en-US:UTC:medium");
			equals(js('JSON.stringify(Intl.DateTimeFormat.supportedLocalesOf(["en-gb"]))'), '["en-GB"]');

			// Errors
			equals(js('try { new Intl.DateTimeFormat("en-US", { timeZone: "Mars/Olympus" }); "ok" } catch (e) { e instanceof RangeError }'), "true");
			equals(js('try { new Intl.DateTimeFormat("en-US", { dateStyle: "short", year: "numeric" }); "ok" } catch (e) { e instanceof TypeError }'), "true");
		});

		test("RelativeTimeFormat", () -> {
			equals(js("new Intl.RelativeTimeFormat('en-US').format(-1, 'day')"), "1 day ago");
			equals(js("new Intl.RelativeTimeFormat('en-US').format(3, 'hours')"), "in 3 hours");
			equals(js("new Intl.RelativeTimeFormat('en-US', { numeric: 'auto' }).format(-1, 'day')"), "yesterday");
			equals(js("new Intl.RelativeTimeFormat('en-US', { numeric: 'auto' }).format(0, 'day')"), "today");
			equals(js("new Intl.RelativeTimeFormat('en-US', { numeric: 'auto' }).format(1, 'day')"), "tomorrow");
			equals(js("new Intl.RelativeTimeFormat('en-US', { numeric: 'auto' }).format(0, 'second')"), "now");
			equals(js("new Intl.RelativeTimeFormat('en-US', { style: 'short' }).format(-5, 'minute')"), "5 min. ago");
			equals(js("new Intl.RelativeTimeFormat('en-US', { style: 'narrow' }).format(2, 'year')"), "in 2y");
			equals(js("new Intl.RelativeTimeFormat('en-US').format(1, 'quarter')"), "in 1 quarter");
			equals(js("new Intl.RelativeTimeFormat('en-US').formatToParts(-2, 'week').map(p => p.type + ':' + p.value + (p.unit ? '/' + p.unit : '')).join('|')"),
				"integer:2/week|literal: weeks ago");
			equals(js("const o = new Intl.RelativeTimeFormat('en-US', { numeric: 'auto', style: 'short' }).resolvedOptions(); o.numeric + ':' + o.style"), "auto:short");
			equals(js("try { Intl.RelativeTimeFormat('en-US'); 'ok' } catch (e) { e instanceof TypeError }"), "true");
			equals(js("try { new Intl.RelativeTimeFormat('en-US').format(1, 'century'); 'ok' } catch (e) { e instanceof RangeError }"), "true");
		});

		test("Collator", () -> {
			equals(js("new Intl.Collator('en-US', { sensitivity: 'base' }).compare('a', 'A')"), "0");
			equals(js("new Intl.Collator('en-US', { sensitivity: 'base' }).compare('e', 'é')"), "0");
			equals(js("new Intl.Collator('en-US', { sensitivity: 'accent' }).compare('e', 'é') !== 0"), "true");
			equals(js("new Intl.Collator('en-US', { sensitivity: 'accent' }).compare('e', 'E')"), "0");
			equals(js("new Intl.Collator('en-US', { sensitivity: 'case' }).compare('a', 'A') !== 0"), "true");
			equals(js("new Intl.Collator('en-US', { numeric: true }).compare('file2', 'file10')"), "-1");
			equals(js("new Intl.Collator('en-US', { ignorePunctuation: true }).compare('a-b', 'ab')"), "0");
			equals(js("['file10', 'file2', 'file1'].sort(Intl.Collator('en-US', { numeric: true }).compare).join(',')"), "file1,file2,file10");
			equals(js("const o = new Intl.Collator('en-US', { numeric: true, sensitivity: 'base' }).resolvedOptions(); o.numeric + ':' + o.sensitivity"), "true:base");
			equals(js("JSON.stringify(Intl.Collator.supportedLocalesOf('en-us'))"), '["en-US"]');
		});

		test("PluralRules", () -> {
			equals(js("const pr = new Intl.PluralRules('en-US'); [0, 1, 2, 5].map(n => pr.select(n)).join(',')"), "other,one,other,other");
			equals(js("const pr = new Intl.PluralRules('en-US', { type: 'ordinal' }); [1, 2, 3, 4, 11, 12, 13, 21, 22, 23].map(n => pr.select(n)).join(',')"),
				"one,two,few,other,other,other,other,one,two,few");
			equals(js("new Intl.PluralRules('en-US', { minimumFractionDigits: 1 }).select(1)"), "other");
			equals(js("const o = new Intl.PluralRules('en-US', { type: 'ordinal' }).resolvedOptions(); o.type + ':' + o.pluralCategories.join(',')"),
				"ordinal:few,one,other,two");
			equals(js("try { Intl.PluralRules('en-US'); 'ok' } catch (e) { e instanceof TypeError }"), "true");
		});

		test("ListFormat", () -> {
			equals(js("new Intl.ListFormat('en-US').format([])"), "");
			equals(js("new Intl.ListFormat('en-US').format(['a'])"), "a");
			equals(js("new Intl.ListFormat('en-US').format(['a', 'b'])"), "a and b");
			equals(js("new Intl.ListFormat('en-US').format(['a', 'b', 'c'])"), "a, b, and c");
			equals(js("new Intl.ListFormat('en-US', { type: 'disjunction' }).format(['a', 'b', 'c'])"), "a, b, or c");
			equals(js("new Intl.ListFormat('en-US', { type: 'unit', style: 'short' }).format(['1 ft', '2 in'])"), "1 ft, 2 in");
			equals(js("new Intl.ListFormat('en-US', { type: 'unit', style: 'narrow' }).format(['1 ft', '2 in'])"), "1 ft 2 in");
			equals(js("JSON.stringify(new Intl.ListFormat('en-US').formatToParts(['a', 'b']))"),
				'[{"type":"element","value":"a"},{"type":"literal","value":" and "},{"type":"element","value":"b"}]');
			equals(js("const o = new Intl.ListFormat('en-US', { type: 'disjunction', style: 'short' }).resolvedOptions(); o.type + ':' + o.style"), "disjunction:short");
			equals(js("try { new Intl.ListFormat('en-US').format([123]); 'ok' } catch (e) { e instanceof TypeError }"), "true");
		});

		test("Segmenter", () -> {
			equals(js("[...new Intl.Segmenter('en-US', { granularity: 'grapheme' }).segment('a\\r\\nb')].map(s => s.segment + '@' + s.index).join('|')"),
				"a@0|\r\n@1|b@3");
			equals(js("[...new Intl.Segmenter('en-US', { granularity: 'word' }).segment('Hello, world!')].filter(s => s.isWordLike).map(s => s.segment).join(',')"),
				"Hello,world");
			equals(js("[...new Intl.Segmenter('en-US', { granularity: 'sentence' }).segment('Hi there! How are you?')].map(s => s.segment).join('|')"),
				"Hi there! |How are you?");
			equals(js("const segs = new Intl.Segmenter('en-US', { granularity: 'word' }).segment('Hello world'); segs.containing(7).segment + ':' + segs.containing(99)"),
				"world:undefined");
			equals(js("new Intl.Segmenter('en-US', { granularity: 'word' }).resolvedOptions().granularity"), "word");
			equals(js("try { Intl.Segmenter('en-US'); 'ok' } catch (e) { e instanceof TypeError }"), "true");
		});

		test("Locale", () -> {
			equals(js("const l = new Intl.Locale('en-latn-us-u-ca-gregory-hc-h23-kn-true'); [l.baseName, l.language, l.script, l.region, l.calendar, l.hourCycle, l.numeric].join('|')"),
				"en-Latn-US|en|Latn|US|gregory|h23|true");
			equals(js("new Intl.Locale('en', { region: 'gb', hourCycle: 'h23' }).toString()"), "en-GB-u-hc-h23");
			equals(js("new Intl.Locale('en').maximize().toString()"), "en-Latn-US");
			equals(js("new Intl.Locale('en-Latn-US').minimize().toString()"), "en");
			equals(js("new Intl.Locale('en-Latn-GB').minimize().toString()"), "en-GB");
			equals(js("try { Intl.Locale('en'); 'ok' } catch (e) { e instanceof TypeError }"), "true");
			equals(js("try { new Intl.Locale('bad_tag'); 'ok' } catch (e) { e instanceof RangeError }"), "true");
		});
	});
}
