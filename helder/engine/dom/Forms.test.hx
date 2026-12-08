package helder.engine.dom;

import helder.tools.test.Test;

function tests() {
	test("input type ASCII normalization and value sanitization", () -> {
		var doc = Dom.parse("");
		var inp:HTMLInputElement = cast doc.createElement("input");
		equals(inp.type, "text");

		inp.type = "EMAIL";
		equals(inp.type, "email");
		// Non-ASCII case-folding characters must not match HTML keywords
		inp.setAttribute("type", "ema\u0130l");
		equals(inp.type, "text");
		inp.setAttribute("type", "wee\u212A");
		equals(inp.type, "text");

		inp.type = "text";
		inp.value = "a\r\nb\rc\nd";
		equals(inp.value, "abcd");

		inp.type = "email";
		inp.value = "  user@example.com \r\n";
		equals(inp.value, "user@example.com");

		inp.type = "range";
		inp.value = "";
		equals(inp.value, "50");
		inp.setAttribute("min", "10");
		inp.setAttribute("max", "20");
		inp.value = "100";
		equals(inp.value, "20");
		inp.value = "0";
		equals(inp.value, "10");

		inp.type = "color";
		inp.value = "#AbCdEf";
		equals(inp.value, "#abcdef");
		inp.value = "not-a-color";
		equals(inp.value, "#000000");

		inp.type = "number";
		inp.value = "42.5";
		equals(inp.value, "42.5");
		inp.value = "abc";
		equals(inp.value, "");
	});

	test("input valueAsNumber, valueAsDate, stepUp and stepDown", () -> {
		var doc = Dom.parse("");
		var numInp:HTMLInputElement = cast doc.createElement("input");
		numInp.type = "number";
		numInp.setAttribute("min", "0");
		numInp.setAttribute("max", "10");
		numInp.setAttribute("step", "2");
		numInp.valueAsNumber = 4;
		equals(numInp.value, "4");
		equals(numInp.valueAsNumber, 4.0);
		numInp.stepUp();
		equals(numInp.value, "6");
		numInp.stepDown(2);
		equals(numInp.value, "2");

		var dateInp:HTMLInputElement = cast doc.createElement("input");
		dateInp.type = "date";
		dateInp.value = "2024-03-15";
		var ms = dateInp.getValueAsDateMs();
		equals(ms != null, true);
		dateInp.stepUp(3);
		equals(dateInp.value, "2024-03-18");
		dateInp.stepDown(1);
		equals(dateInp.value, "2024-03-17");

		var timeInp:HTMLInputElement = cast doc.createElement("input");
		timeInp.type = "time";
		timeInp.value = "10:30";
		equals(timeInp.valueAsNumber, (10 * 60 + 30) * 60000.0);
		timeInp.stepUp();
		equals(timeInp.value, "10:31");

		var monthInp:HTMLInputElement = cast doc.createElement("input");
		monthInp.type = "month";
		monthInp.value = "2024-12";
		monthInp.stepUp();
		equals(monthInp.value, "2025-01");

		var weekInp:HTMLInputElement = cast doc.createElement("input");
		weekInp.type = "week";
		weekInp.value = "2024-W01";
		weekInp.stepUp();
		equals(weekInp.value, "2024-W02");

		var textInp:HTMLInputElement = cast doc.createElement("input");
		textInp.type = "text";
		equals(Math.isNaN(textInp.valueAsNumber), true);
		equals(textInp.getValueAsDateMs(), null);
		throws(() -> textInp.valueAsNumber = 5);
		throws(() -> textInp.setValueAsDateMs(0));
		throws(() -> textInp.stepUp());
	});

	test("constraint validation: willValidate, validity flags and invalid event", () -> {
		var doc = Dom.parse('<form id="f"><fieldset disabled><legend><input id="in-legend" required></legend><input id="in-fs" required></fieldset><input id="req" required><input id="num" type="number" min="5" max="10" step="2" value="6"><input id="hid" type="hidden" required><datalist><input id="in-dl" required></datalist></form>');
		var form = doc.getElementById("f");
		var inLegend:HTMLInputElement = cast doc.getElementById("in-legend");
		var inFs:HTMLInputElement = cast doc.getElementById("in-fs");
		var req:HTMLInputElement = cast doc.getElementById("req");
		var num:HTMLInputElement = cast doc.getElementById("num");
		var hid:HTMLInputElement = cast doc.getElementById("hid");
		var inDl:HTMLInputElement = cast doc.getElementById("in-dl");

		equals(inLegend.willValidate, true);
		equals(inFs.willValidate, false);
		equals(hid.willValidate, false);
		equals(inDl.willValidate, false);

		// valueMissing & invalid event
		equals(req.validity.valueMissing, true);
		equals(req.validity.valid, false);
		equals(req.validationMessage != "", true);
		var invalidEvents = 0;
		req.addEventListener("invalid", e -> {
			invalidEvents++;
			equals(e.bubbles, false);
			equals(e.cancelable, true);
			equals(e.isTrusted, true);
		});
		equals(req.checkValidity(), false);
		equals(invalidEvents, 1);

		req.value = "ok";
		equals(req.validity.valid, true);
		equals(req.checkValidity(), true);

		// customValidity newline normalization
		req.setCustomValidity("line1\r\nline2\rline3");
		equals(req.validity.customError, true);
		equals(req.validationMessage, "line1\nline2\nline3");
		req.setCustomValidity("");
		equals(req.validity.valid, true);

		// rangeUnderflow, rangeOverflow, stepMismatch
		equals(num.validity.stepMismatch, true); // min=5, step=2 -> 5, 7, 9
		num.value = "7";
		equals(num.validity.valid, true);
		num.value = "3";
		equals(num.validity.rangeUnderflow, true);
		num.value = "12";
		equals(num.validity.rangeOverflow, true);
		num.value = "9";
		equals(num.validity.valid, true);

		// Form checkValidity & submit interactive validation
		inLegend.value = "filled";
		equals(Forms.checkValidity(form), true);
		var submitted = 0;
		form.addEventListener("submit", e -> {
			submitted++;
			e.preventDefault();
		});
		Forms.submit(form, null, true);
		equals(submitted, 1);

		req.value = "";
		equals(Forms.checkValidity(form), false);
		Forms.submit(form, null, true);
		equals(submitted, 1);
		form.setAttribute("novalidate", "");
		Forms.submit(form, null, true);
		equals(submitted, 2);
	});

	test("email, tooShort, tooLong and radio group validation", () -> {
		var doc = Dom.parse("");
		var email:HTMLInputElement = cast doc.createElement("input");
		email.type = "email";
		email.value = "invalid";
		equals(email.validity.typeMismatch, true);
		email.value = "a@b.com";
		equals(email.validity.valid, true);
		email.setAttribute("multiple", "");
		email.value = "a@b.com, c@d.org";
		equals(email.validity.valid, true);
		email.value = "a@b.com, bad";
		equals(email.validity.typeMismatch, true);

		// tooShort / tooLong respect userEdited flag
		var txt:HTMLInputElement = cast doc.createElement("input");
		txt.setAttribute("minlength", "4");
		txt.setAttribute("maxlength", "6");
		txt.value = "ab";
		equals(txt.validity.tooShort, false);
		txt.setUserValue("ab");
		equals(txt.validity.tooShort, true);
		txt.setUserValue("abcdefg");
		equals(txt.validity.tooLong, true);
		txt.setUserValue("abcd");
		equals(txt.validity.valid, true);

		// Radio group works in disconnected tree
		var wrap = doc.createElement("div");
		var r1:HTMLInputElement = cast doc.createElement("input");
		r1.type = "radio";
		r1.setAttribute("name", "g");
		r1.setAttribute("required", "");
		var r2:HTMLInputElement = cast doc.createElement("input");
		r2.type = "radio";
		r2.setAttribute("name", "g");
		wrap.append(r1);
		wrap.append(r2);
		equals(r1.validity.valueMissing, true);
		r2.checked = true;
		equals(r1.validity.valueMissing, false);
		r1.checked = true;
		equals(r2.checked, false);
	});

	test("textarea normalization, cloning, selection and coalesced select event", () -> {
		var doc = Dom.parse("");
		var ta:HTMLTextAreaElement = cast doc.createElement("textarea");
		ta.textContent = "a\r\nb\rc";
		equals(ta.value, "a\nb\nc");

		var queued:Array<Element> = [];
		var prevHook = Element.queueSelect;
		Element.queueSelect = el -> queued.push(el);
		try {
			ta.setSelectionRange(0, 3);
			equals(ta.selectionStart, 0);
			equals(ta.selectionEnd, 3);
			equals(queued.length, 1);

			// Calling again with same range or while already queued does not enqueue twice
			ta.setSelectionRange(0, 3);
			equals(queued.length, 1);
			ta.setSelectionRange(1, 4);
			equals(queued.length, 1);

			// Flushing clears selectQueued
			ta.fireSelect();
			ta.setSelectionRange(1, 4); // unchanged
			equals(queued.length, 1);
			ta.setSelectionRange(1, 4, "backward"); // direction changed
			equals(queued.length, 2);

			// setRangeText preserve/select modes
			ta.fireSelect();
			ta.setRangeText("XY", 1, 3, "select");
			equals(ta.value, "aXY\nc");
			equals(ta.selectionStart, 1);
			equals(ta.selectionEnd, 3);
			equals(queued.length, 3);

			// cloning preserves dirty value
			var copy:HTMLTextAreaElement = cast ta.cloneNode(true);
			equals(copy.value, "aXY\nc");
		} catch (e:Dynamic) {
			Element.queueSelect = prevHook;
			throw e;
		}
		Element.queueSelect = prevHook;
	});

	test("option text/label, form owner/reset, insertAdjacentHTML and focus blur phase", () -> {
		var doc = Dom.parse('<form id="f"><output id="out">initial</output><input id="a"><input id="b"><input id="detached" form=""></form>');
		var form = doc.getElementById("f");
		var out = doc.getElementById("out");
		var a = doc.getElementById("a");
		var b = doc.getElementById("b");
		var detached = doc.getElementById("detached");

		equals(Forms.owner(a), form);
		equals(Forms.owner(detached), null);

		// Output reset
		@:privateAccess out.outputDefault = "initial";
		out.textContent = "changed";
		Forms.reset(form);
		equals(out.textContent, "initial");

		// Option text excludes script, label preserves empty attribute
		var optDoc = Dom.parse('<select><option id="o1" label="">hello<script>ignored</script>  world</option></select>');
		var opt:HTMLOptionElement = cast optDoc.getElementById("o1");
		equals(opt.text, "hello world");
		equals(opt.label, "");

		// insertAdjacentHTML
		var box = doc.createElement("div");
		doc.body.append(box);
		box.insertAdjacentHTML("beforeend", "<span>one</span>");
		box.insertAdjacentHTML("afterbegin", "<em>zero</em>");
		equals(box.firstElementChild.localName, "em");
		equals(box.lastElementChild.localName, "span");

		// Two-phase focus: focused is cleared during blur handler
		a.focus();
		equals(doc.focused, a);
		var focusedDuringBlur:Null<Element> = a;
		a.addEventListener("blur", _ -> focusedDuringBlur = doc.focused);
		b.focus();
		equals(focusedDuringBlur, null);
		equals(doc.focused, b);
	});

	test("color alpha/colorspace, defaultIndeterminate, time fractional step, select/option/textarea fixes", () -> {
		var doc = Dom.parse("");

		// <input type=color> alpha & colorspace
		var col:HTMLInputElement = cast doc.createElement("input");
		col.type = "color";
		col.setAttribute("value", "#ffffff08");
		equals(col.value, "#ffffff");
		col.setAttribute("alpha", "");
		equals(col.value, "color(srgb 1 1 1 / 0.031373)");
		col.setAttribute("colorspace", "display-p3");
		equals(col.value, "color(display-p3 1 1 1 / 0.031373)");
		col.value = "color(display-p3 3 none .2 / .6)";
		equals(col.value, "color(display-p3 3 0 0.2 / 0.6)");
		col.removeAttribute("alpha");
		col.removeAttribute("colorspace");
		col.value = "color(display-p3 .5 0 0)";
		equals(col.value, "#8c0000");
		col.value = "ActiveBorder";
		equals(col.value != "#000000", true);

		// <input type=checkbox> defaultIndeterminate
		var cb:HTMLInputElement = cast doc.createElement("input");
		cb.type = "checkbox";
		cb.defaultIndeterminate = true;
		equals(cb.indeterminate, true);
		cb.indeterminate = true; // marks dirty even without value change
		cb.defaultIndeterminate = false;
		equals(cb.indeterminate, true);
		var cbClone:HTMLInputElement = cast cb.cloneNode(false);
		equals(cbClone.indeterminate, true);
		cb.reset();
		equals(cb.indeterminate, false);

		// <input type=time> fractional second stepUp
		var tm:HTMLInputElement = cast doc.createElement("input");
		tm.type = "time";
		tm.value = "12:00";
		tm.setAttribute("step", "0.001");
		tm.stepUp();
		equals(tm.value, "12:00:00.001");

		// <select> selectedIndex = -1 stays -1 & option non-namespaced label/value
		var sel:HTMLSelectElement = cast doc.createElement("select");
		var o1:HTMLOptionElement = cast doc.createElement("option");
		o1.textContent = "A";
		var o2:HTMLOptionElement = cast doc.createElement("option");
		o2.setAttributeNS("http://example.com", "ex:label", "nslabel");
		o2.setAttributeNS("http://example.com", "ex:value", "nsval");
		sel.append(o1);
		sel.append(o2);
		equals(sel.selectedIndex, 0);
		sel.selectedIndex = -1;
		equals(sel.selectedIndex, -1);
		equals(sel.value, "");
		equals(o2.label, "");
		equals(o2.value, "");

		// <textarea> defaultValue excludes child element text
		var ta:HTMLTextAreaElement = cast doc.createElement("textarea");
		ta.append(doc.createTextNode("direct "));
		var sp = doc.createElement("span");
		sp.textContent = "nested";
		ta.append(sp);
		ta.append(doc.createTextNode("text"));
		equals(ta.defaultValue, "direct text");
		equals(ta.value, "direct text");
	});
}
