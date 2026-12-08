package helder.js.dom;

import haxe.ds.ObjectMap;
import helder.core.css.Css;
import helder.core.css.CssCalc;
import helder.core.css.CssCalc.CssCalcNode;
import helder.core.css.CssColors;
import helder.core.css.CssColors.CssColorValue;
import helder.engine.css.CssAdd;
import helder.engine.css.CssAnimation;
import helder.engine.css.CssEasing;
import helder.engine.css.CssGrammars;
import helder.engine.css.CssInlineStyle;
import helder.engine.css.CssIntern;
import helder.engine.css.CssInterpolate;
import helder.engine.css.CssProperties;
import helder.engine.css.CssProperty;
import helder.engine.css.CssSheet;
import helder.engine.css.CssShorthands;
import helder.engine.css.CssStyle;
import helder.engine.css.CssStyles;
import helder.engine.css.CssTerm;
import helder.engine.css.CssText;
import helder.engine.css.CssTransition;
import helder.engine.dom.AnimationEvent;
import helder.engine.dom.DOMException;
import helder.engine.dom.Document;
import helder.engine.dom.Element;
import helder.engine.dom.Event;
import helder.engine.dom.EventTarget;
import helder.engine.dom.Node;
import helder.engine.dom.ShadowRoot;
import helder.engine.dom.ShadowRoot.StyleSheetData;
import helder.engine.dom.TransitionEvent;
import helder.engine.ui.box.Motions;
import helder.engine.ui.box.Timelines;
import helder.js.Builtins;
import helder.js.Lib.*;
import helder.js.Objects;
import helder.js.Promises;
import helder.js.Values;
import helder.js.dom.Bind.*;
import helder.js.dom.Bind.JsDom;

using StringTools;

// (its times as a script sees them: milliseconds, or a scroll timeline's CSSUnitValue)
typedef AnimationPlaybackEventInit = helder.engine.dom.Event.EventInit & {
	var ?currentTime:Dynamic;
	var ?timelineTime:Dynamic;
}

class AnimationPlaybackEvent extends Event {
	public final currentTime:Dynamic;
	public final timelineTime:Dynamic;

	public function new(type:String, ?init:AnimationPlaybackEventInit) {
		super(type, init);
		currentTime = init != null ? init.currentTime : null;
		timelineTime = init != null ? init.timelineTime : null;
	}
}

@:structInit class KeyframeProp {
	public var jsName:String;
	public var cssName:String;
	public var value:String;
}

@:structInit class ProcessedKeyframe {
	public var offset:Null<Float>;
	public var computedOffset:Float;
	public var easingStr:String;
	public var easing:CssEasing;
	public var composite:String;
	public var props:Array<KeyframeProp>;
	// (an offset in a timeline's range, "entry 20%": its terms, what offset it is now resolved as it is shown)
	public var range:Null<Array<CssTerm>> = null;
}

@:structInit class ComputedTiming {
	public var delay:Float;
	public var endDelay:Float;
	public var fill:String;
	public var iterationStart:Float;
	public var iterations:Float;
	public var duration:Float;
	public var direction:String;
	public var easing:String;
	public var endTime:Float;
	public var activeDuration:Float;
	public var localTime:Null<Float>;
	public var progress:Null<Float>;
	public var currentIteration:Null<Float>;
	// 0=idle, 1=before, 2=active, 3=after
	public var phase:Int;
}

class EffectTiming {
	public var delay:Float = 0.0;
	public var endDelay:Float = 0.0;
	public var fill:String = "auto";
	public var iterationStart:Float = 0.0;
	public var iterations:Float = 1.0;
	// -1.0 means "auto"
	public var duration:Float = -1.0;
	public var direction:String = "normal";
	public var easingStr:String = "linear";
	public var easing:CssEasing = CssEasing.LINEAR;

	public function new() {}

	public function copy():EffectTiming {
		var t = new EffectTiming();
		t.delay = delay;
		t.endDelay = endDelay;
		t.fill = fill;
		t.iterationStart = iterationStart;
		t.iterations = iterations;
		t.duration = duration;
		t.direction = direction;
		t.easingStr = easingStr;
		t.easing = easing;
		return t;
	}

	public inline function effectiveFill():String
		return fill == "auto" ? "none" : fill;

	public inline function intrinsicDuration():Float
		return duration < 0 ? 0.0 : duration;

	public function activeDuration():Float {
		var d = intrinsicDuration();
		if (d == 0.0 || iterations == 0.0) return 0.0;
		return d * iterations;
	}

	public function endTime():Float {
		var ad = activeDuration();
		var sum = delay + ad + endDelay;
		if (Math.isNaN(sum)) return 0.0;
		return sum < 0.0 ? 0.0 : sum;
	}

	// on a timeline with an end (Web Animations 2 §4.4.6): its times as shares of all, an auto or endless duration what
	// is left of it an iteration
	public function over(all:Float):EffectTiming {
		var t = copy(), end = endTime();
		if (duration < 0 || !Math.isFinite(end)) {
			t.delay = t.endDelay = 0;
			t.duration = Math.isFinite(iterations) && iterations > 0 ? all / iterations : 0;
		} else {
			var k = end == 0 ? 0 : all / end;
			t.delay *= k;
			t.endDelay *= k;
			t.duration *= k;
		}
		return t;
	}

	// (edge: at an end of its scroll timeline, still in its active phase)
	public function compute(localTime:Null<Float>, backwards:Bool, edge = false):ComputedTiming {
		var ef = effectiveFill();
		var dur = intrinsicDuration();
		var ad = activeDuration();
		var et = endTime();
		var phase = 0; // idle
		var activeTime:Null<Float> = null;
		var progress:Null<Float> = null;
		var curIter:Null<Float> = null;

		if (localTime != null) {
			var beforeB = Math.max(Math.min(delay, et), 0.0);
			var afterB = Math.max(Math.min(delay + ad, et), 0.0);
			if (localTime < beforeB || (backwards && localTime == beforeB && !edge)) {
				phase = 1; // before
			} else if (localTime > afterB || (!backwards && localTime == afterB && !edge)) {
				phase = 3; // after
			} else {
				phase = 2; // active
			}

			if (phase == 1) {
				if (ef == "backwards" || ef == "both") activeTime = Math.max(localTime - delay, 0.0);
			} else if (phase == 2) {
				activeTime = localTime - delay;
			} else if (phase == 3) {
				if (ef == "forwards" || ef == "both") activeTime = Math.max(Math.min(localTime - delay, ad), 0.0);
			}

			if (activeTime != null) {
				var overall:Float;
				if (dur == 0.0) {
					overall = phase == 1 ? iterationStart : iterationStart + iterations;
				} else {
					overall = (activeTime / dur) + iterationStart;
				}
				var simple:Float = if (!Math.isFinite(overall)) {
					iterationStart % 1.0;
				} else {
					overall % 1.0;
				};
				if (simple < 0.0) simple += 1.0;
				if (simple == 0.0 && (phase == 2 || phase == 3) && activeTime == ad && iterations != 0.0) {
					simple = 1.0;
				}
				if (phase == 3 && !Math.isFinite(iterations)) {
					curIter = Math.POSITIVE_INFINITY;
				} else if (simple == 1.0) {
					curIter = Math.floor(overall) - 1.0;
				} else {
					curIter = Math.floor(overall);
				}

				var forwards = switch direction {
					case "reverse": false;
					case "alternate":
						var di = curIter;
						!Math.isFinite(di) || (Math.floor(di) % 2 == 0);
					case "alternate-reverse":
						var di = curIter;
						Math.isFinite(di) && (Math.floor(di) % 2 != 0);
					case _: true;
				};
				var directed = forwards ? simple : 1.0 - simple;
				var beforeFlag = (phase == 1 && forwards) || (phase == 3 && !forwards);
				progress = easing.at(directed, beforeFlag);
			}
		}

		return {
			delay: delay,
			endDelay: endDelay,
			fill: ef,
			iterationStart: iterationStart,
			iterations: iterations,
			duration: dur,
			direction: direction,
			easing: easingStr,
			endTime: et,
			activeDuration: ad,
			localTime: localTime,
			progress: progress,
			currentIteration: curIter,
			phase: phase
		};
	}
}

class AnimTimeline {
	public final doc:Document;
	public final originTime:Float;
	public var script:Null<JsObject> = null;

	public function new(doc:Document, originTime = 0.0) {
		this.doc = doc;
		this.originTime = originTime;
	}

	public function isActive():Bool {
		return doc == Dom.document || doc.defaultView != null;
	}

	public function currentTime():Null<Float> {
		if (!isActive()) return null;
		var st = Animations.stateFor(doc);
		var t = st.currentDocTime();
		return t - originTime;
	}

	// whether a scroll drives it: its times shares of its length, 0 to 100
	public var driven(get, never):Bool;

	function get_driven():Bool
		return false;

	public function span():Null<Span>
		return null;
}

// A script's or a style's scroll timeline (ScrollTimeline; ViewTimeline with a subject), read once a frame.
class ScrollDriven extends AnimTimeline {
	public final on:Timeline;
	var read:Null<Span> = null;
	var frame = -1;

	public function new(doc:Document, on:Timeline) {
		super(doc);
		this.on = on;
	}

	override function get_driven()
		return true;

	override function isActive():Bool
		return super.isActive() && span() != null;

	override function currentTime():Null<Float> {
		var s = span();
		return s == null ? null : percent(s, s.offset);
	}

	override function span():Null<Span> {
		if (frame != Animations.frame) {
			frame = Animations.frame;
			read = Animations.measure(on);
		}
		return read;
	}

	// (an offset in pixels as a share of it)
	public static function percent(s:Span, px:Float):Float {
		var all = s.range("cover");
		return all[1] == all[0] ? 0 : (px - all[0]) / (all[1] - all[0]) * 100;
	}
}

@:structInit private class ComputedFrame {
	public var offset:Float;
	public var value:Array<CssTerm>;
	public var easing:CssEasing;
	public var composite:String;
}

class AnimEffect {
	public var target:Null<Element>;
	public var pseudoElement:Null<String>;
	public var composite:String = "replace";
	public var iterationComposite:String = "replace";
	public var timing:EffectTiming;
	public var keyframes:Array<ProcessedKeyframe>;
	public var animation:Null<WebAnimation> = null;
	public var script:Null<JsObject> = null;
	// (its keyframes or how they combine, since a page last showed them)
	public var changed = false;
	// Cached pre-computed frames for CSS animations / transitions
	public var cssFrames:Null<CssAnimationFrames> = null;
	public var cssFramesBase:Null<CssStyle> = null;

	public function new(target:Null<Element>, pseudoElement:Null<String>, timing:EffectTiming, keyframes:Array<ProcessedKeyframe>) {
		this.target = target;
		this.pseudoElement = pseudoElement;
		this.timing = timing;
		this.keyframes = keyframes;
	}

	// (its keyframes' values by property, and what they were computed from)
	public var longhands:Null<Map<Int, Array<ComputedFrame>>> = null;
	public var over:Null<CssStyle> = null;
	public var from:Null<Array<ProcessedKeyframe>> = null;

	public function touch() {
		changed = true;
		longhands = null;
		if (animation != null) Animations.registerAnim(animation);
	}

	// its timing on its animation's timeline
	public function timed():EffectTiming {
		if (animation == null || !animation.driven) return timing;
		var r = animation.range();
		return timing.over(Math.max(0, r[1] - r[0]));
	}

	public function computeTiming():ComputedTiming {
		var localTime:Null<Float> = animation != null ? animation.getCurrentTime() : null;
		var backwards = animation != null && animation.playbackRate < 0;
		var t = timed(), end = t.delay + t.activeDuration();
		if (t != timing && localTime != null) localTime = Math.abs(localTime - end) < 1e-9 ? end : Math.abs(localTime - t.delay) < 1e-9 ? t.delay : localTime;
		return t.compute(localTime, backwards, animation != null && animation.edge());
	}
}

@:access(helder.engine.dom.Event)
class WebAnimation extends EventTarget {
	public static inline var KIND_SCRIPT = 0;
	public static inline var KIND_CSS_ANIM = 1;
	public static inline var KIND_CSS_TRANS = 2;

	public static inline var PENDING_NONE = 0;
	public static inline var PENDING_PLAY = 1;
	public static inline var PENDING_PAUSE = 2;

	public final kind:Int;
	public final seqNum:Int;
	public var id:String = "";
	public var effect:Null<AnimEffect> = null;
	public var timeline:Null<AnimTimeline> = null;
	public var startTime:Null<Float> = null;
	public var holdTime:Null<Float> = null;
	public var previousCurrentTime:Null<Float> = null;
	public var playbackRate:Float = 1.0;
	public var pendingPlaybackRate:Null<Float> = null;
	public var pendingTask:Int = 0;
	public var replaceState:String = "active";
	public var autoRemove = false;
	// where it starts and ends on a scroll timeline (animation-range-start's and -end's terms; none: normal), its start
	// time kept there until a script sets one (Web Animations 2's auto align start time)
	public var rangeStart:Array<CssTerm> = [];
	public var rangeEnd:Array<CssTerm> = [];
	public var aligned = false;
	public var driven(get, never):Bool;

	inline function get_driven():Bool
		return timeline != null && timeline.driven;

	public var readyPromise:JsPromise;
	public var readyResolved:Bool = true;
	public var finishedPromise:JsPromise;
	public var finishedResolved:Bool = false;

	// CSS animation / transition metadata
	public var animationName:String = "";
	public var transitionProperty:String = "";
	public var owningElement:Null<Element> = null;
	public var owningPseudo:Null<String> = null;
	public var transitionGen:Int = 0;
	public var cssOrder:Int = 0;
	public var cssPlayStateOverridden:Bool = false;
	public var cssTimingMask:Int = 0; // bitmask of timing fields overridden by JS updateTiming
	public var cssKeyframesOverridden:Bool = false;
	public var cssCompositeOverridden:Bool = false;
	public var cssEffectOverridden:Bool = false;
	public var cssTimelineOverridden:Bool = false;
	// (1: its start, 2: its end)
	public var cssRangeOverridden:Int = 0;

	// (the page's transition or animation it stands for: Motions.Motion's key)
	public var motion:Null<{}> = null;
	// (a script's: where it was at the last frame a page showed, and on what)
	public var shownAt:Null<Float> = null;
	public var shownOn:Null<Element> = null;

	// CSS transition specifics
	public var transPropId:Int = -1;
	public var transStartVal:Null<Array<CssTerm>> = null;
	public var transEndVal:Null<Array<CssTerm>> = null;
	public var transRevAdjustedStart:Null<Array<CssTerm>> = null;
	public var transRevShortening:Float = 1.0;
	public var transDiscrete:Bool = false;
	public var transDurationSec:Float = 0.0;
	public var transDelaySec:Float = 0.0;

	// Event tracking for CSSAnimation & CSSTransition
	public var lastCssPhase:Int = -1; // -1=uninitialized, 0=idle, 1=before, 2=active, 3=after
	public var lastCssIter:Int = 0;
	public var transRunFired:Bool = false;

	public function new(kind:Int, seqNum:Int, effect:Null<AnimEffect>, timeline:Null<AnimTimeline>) {
		super();
		this.kind = kind;
		this.seqNum = seqNum;
		this.timeline = timeline;
		Builtins.installPromise();
		readyPromise = new JsPromise(Promises.PromiseProto);
		finishedPromise = new JsPromise(Promises.PromiseProto);
		setEffect(effect);
	}

	public function initReadyResolved() {
		readyResolved = true;
		Promises.resolve(readyPromise, script);
	}

	public inline function effectivePlaybackRate():Float
		return pendingPlaybackRate != null ? pendingPlaybackRate : playbackRate;

	public function associatedEffectEnd():Float
		return effect == null ? 0.0 : effect.timed().endTime();

	// its range on its scroll timeline, in its percents
	public function range():Array<Float> {
		var s = timeline.span();
		return s == null ? [0.0, 100] : [ScrollDriven.percent(s, s.at(rangeStart, 0)), ScrollDriven.percent(s, s.at(rangeEnd, 1))];
	}

	// whether it is where its scroller starts or ends (Web Animations 2 §4.5.5)
	public function edge():Bool {
		var s = driven && playbackRate != 0 && (startTime != null || holdTime != null) ? timeline.span() : null;
		if (s == null) return false;
		var t = startTime != null ? timeline.currentTime() : holdTime / playbackRate;
		// (held at its end, the scroll past it: not there)
		if (startTime != null && holdTime != null && Math.abs((t - startTime) * playbackRate - holdTime) > 1e-9) return false;
		return Math.abs(t - ScrollDriven.percent(s, 0)) < 1e-9 || Math.abs(t - ScrollDriven.percent(s, s.max)) < 1e-9;
	}

	// its start time where its range starts (or ends, backwards)
	public function align() {
		// (reading the layout may style anew, and change what it follows)
		if (!aligned || !driven || timeline.currentTime() == null || !aligned || !driven) return;
		if (pendingTask == PENDING_NONE && startTime == null) return;
		if (pendingTask == PENDING_PAUSE && holdTime != null) return;
		startTime = range()[effectivePlaybackRate() >= 0 ? 0 : 1];
		holdTime = null;
	}

	// whether it needs frames (one a scroll drives: that its timeline is there, then a scroll's or a layout's)
	public function ticks():Bool
		return (pendingTask != PENDING_NONE || !driven && playState() == "running") && timeline != null && timeline.isActive();

	// (a time of its timeline's as a script sees it)
	public function seen(t:Null<Float>):Dynamic
		return t == null ? null : driven ? Units.make(t, "percent") : (t : Dynamic);

	public function getCurrentTime():Null<Float> {
		if (holdTime != null) return holdTime;
		if (timeline == null || startTime == null) return null;
		var tl = timeline.currentTime();
		if (tl == null) return null;
		var at = (tl - startTime) * playbackRate;
		// (a scroll's, in pixels once: its ends where they are)
		return driven && Math.abs(at) < 1e-9 ? 0.0 : at;
	}

	public function playState():String {
		var ct = getCurrentTime();
		if (ct == null && startTime == null && pendingTask == PENDING_NONE) return "idle";
		if (pendingTask == PENDING_PAUSE || (startTime == null && pendingTask != PENDING_PLAY)) return "paused";
		var rate = effectivePlaybackRate();
		if (ct != null) {
			if (rate > 0 && ct >= associatedEffectEnd()) return "finished";
			if (rate < 0 && ct <= 0.0) return "finished";
		}
		return "running";
	}

	public function isRelevant():Bool {
		if (effect == null) return false;
		if (driven) return playState() != "idle";
		var ct = effect.computeTiming();
		var activeOrBefore = ct.phase == 2 || (ct.phase == 1 && playbackRate >= 0) || (ct.phase == 3 && playbackRate < 0);
		var inEffect = ct.progress != null;
		if (playState() == "idle") return false;
		return activeOrBefore || inEffect;
	}

	public function isCurrent():Bool {
		if (effect == null) return false;
		var ct = effect.computeTiming();
		return ct.phase == 2 || (ct.phase == 1 && playbackRate >= 0) || (ct.phase == 3 && playbackRate < 0);
	}

	public function setEffect(newEffect:Null<AnimEffect>) {
		if (effect == newEffect) return;
		var wasPhase = lastCssPhase;
		var prevElapsed = effect != null ? cssAnimElapsed("animationend") : 0.0;
		if (effect != null) {
			effect.animation = null;
		}
		if (newEffect != null) {
			if (newEffect.animation != null && newEffect.animation != this) {
				newEffect.animation.setEffect(null);
			}
			newEffect.animation = this;
		}
		effect = newEffect;
		if (kind == KIND_CSS_ANIM && owningElement != null && newEffect == null && wasPhase == 2) {
			queueCssAnimEvent("animationend", prevElapsed);
			lastCssPhase = 3;
		}
		updateFinishedState(false, false);
		Animations.registerAnim(this);
	}

	public function setTimeline(newTl:Null<AnimTimeline>) {
		if (timeline == newTl) return;
		var prevCt = getCurrentTime();
		var prevPhase = effect != null ? effect.computeTiming().phase : 0;
		var was = playState(), from = driven, end = associatedEffectEnd();
				var at:Null<Float> = prevCt == null ? null : end == 0 || !Math.isFinite(end) ? 0.0 : prevCt / end;
		timeline = newTl;
		if (driven) {
			applyPendingPlaybackRate();
			aligned = true;
			startTime = null;
			holdTime = null;
			if (was == "running" || was == "finished") {
				if (readyResolved) {
					readyPromise = new JsPromise(Promises.PromiseProto);
					readyResolved = false;
				}
				pendingTask = PENDING_PLAY;
			} else if (was == "paused" && at != null) holdTime = at * associatedEffectEnd();
			if (pendingTask != PENDING_NONE) Animations.schedulePending(this);
		} else if (from) {
			aligned = false;
			if (at != null) setCurrentTime(at * associatedEffectEnd());
			if (pendingTask != PENDING_NONE && timeline != null) Animations.schedulePending(this);
		} else if (timeline == null) {
			if (startTime != null) holdTime = null;
		} else if (timeline.currentTime() != null) {
			if (pendingTask != PENDING_NONE) Animations.schedulePending(this);
		}
		// CSS animations/transitions becoming idle when timeline becomes null fire cancel event
		if (prevCt != null && getCurrentTime() == null && owningElement != null) {
			var wasActiveOrBefore = prevPhase == 1 || prevPhase == 2 || lastCssPhase == 1 || lastCssPhase == 2;
			if (kind == KIND_CSS_ANIM && wasActiveOrBefore) {
				var elapsed = cssAnimElapsedAt("animationcancel", prevCt);
				queueCssAnimEvent("animationcancel", elapsed);
				lastCssPhase = 0;
			} else if (kind == KIND_CSS_TRANS && (wasActiveOrBefore || (transRunFired && lastCssPhase != 3))) {
				var elapsed = prevPhase == 3 ? 0.0 : cssTransElapsedAt("transitioncancel", prevCt);
				queueCssTransEvent("transitioncancel", elapsed);
				lastCssPhase = 0;
			}
		}
		updateFinishedState(false, false);
		Animations.registerAnim(this);
	}

	public function applyPendingPlaybackRate() {
		if (pendingPlaybackRate != null) {
			playbackRate = pendingPlaybackRate;
			pendingPlaybackRate = null;
		}
	}

	public function silentlySetCurrentTime(seekTime:Null<Float>) {
		if (seekTime == null) {
			if (getCurrentTime() != null) {
				throw new DOMException("Failed to set the 'currentTime' property on 'Animation': currentTime may not be changed from resolved to unresolved.", "TypeError");
			}
			return;
		}
		var tlTime = timeline != null ? timeline.currentTime() : null;
		if (holdTime != null || startTime == null || tlTime == null || playbackRate == 0.0) {
			holdTime = seekTime;
		} else {
			startTime = tlTime - (seekTime / playbackRate);
		}
		if (tlTime == null) startTime = null;
		previousCurrentTime = null;
	}

	public function setCurrentTime(seekTime:Null<Float>) {
		silentlySetCurrentTime(seekTime);
		aligned = false;
		if (pendingTask == PENDING_PAUSE) {
			holdTime = seekTime;
			applyPendingPlaybackRate();
			startTime = null;
			pendingTask = PENDING_NONE;
			resolveReady();
		}
		updateFinishedState(true, false);
		if (owningElement != null) Animations.scheduleCssEventCheck(this);
		Animations.registerAnim(this);
	}

	public function setStartTime(newStartTime:Null<Float>) {
		aligned = false;
		var tlTime = timeline != null ? timeline.currentTime() : null;
		if (tlTime == null && newStartTime != null) {
			holdTime = null;
		}
		var prevCt = getCurrentTime();
		if (newStartTime == null && prevCt != null && holdTime == null) {
			holdTime = prevCt;
		}
		startTime = newStartTime;
		if (newStartTime != null && playbackRate != 0.0) {
			holdTime = null;
		}
		if (pendingTask != PENDING_NONE) {
			applyPendingPlaybackRate();
			pendingTask = PENDING_NONE;
			resolveReady();
		}
		updateFinishedState(true, false);
		if (owningElement != null) Animations.scheduleCssEventCheck(this);
		Animations.registerAnim(this);
	}

	public function setPlaybackRate(newRate:Float) {
		pendingPlaybackRate = null;
		var prevCt = getCurrentTime(), back = playbackRate < 0;
		playbackRate = newRate;
		if (driven) {
			if (back != (newRate < 0) && startTime != null) startTime = associatedEffectEnd() - startTime;
			updateFinishedState(false, false);
			Animations.registerAnim(this);
		} else if (prevCt != null) {
			setCurrentTime(prevCt);
		}
	}

	public function updatePlaybackRate(newRate:Float) {
		var prevState = playState();
		pendingPlaybackRate = newRate;
		if (pendingTask != PENDING_NONE) return;
		if (prevState == "idle" || prevState == "paused") {
			applyPendingPlaybackRate();
			return;
		}
		if (prevState == "finished") {
			var unconstrained = getCurrentTime();
			var tlTime = timeline != null ? timeline.currentTime() : null;
			applyPendingPlaybackRate();
			if (playbackRate == 0.0) {
				startTime = tlTime;
			} else if (tlTime != null && unconstrained != null) {
				startTime = tlTime - (unconstrained / playbackRate);
				holdTime = null;
			}
			updateFinishedState(false, false);
			return;
		}
		// Running: play-pending to seamlessly switch rate on next frame
		play(false);
	}

	public function play(autoRewind = true) {
		var effRate = effectivePlaybackRate();
		var endT = associatedEffectEnd();
		var ct = getCurrentTime();

		var seekTime:Null<Float> = null;
		if (driven) {
			// (kept where it is until it is ready, then where the scroll is)
			if (autoRewind || ct == null) {
				aligned = true;
				startTime = null;
				holdTime = ct;
			}
		} else if (effRate > 0 && (ct == null || (autoRewind && (ct < 0.0 || ct >= endT)))) {
			seekTime = 0.0;
		} else if (effRate < 0 && (ct == null || (autoRewind && (ct <= 0.0 || ct > endT)))) {
			if (!Math.isFinite(endT)) {
				throw new DOMException("Failed to execute 'play' on 'Animation': Cannot play reversed Animation with infinite target effect end.", "InvalidStateError");
			}
			seekTime = endT;
		} else if (effRate == 0.0 && ct == null) {
			seekTime = 0.0;
		}

		if (seekTime != null) {
			holdTime = seekTime;
			startTime = null;
		}

		var hasPending = pendingTask != PENDING_NONE;
		if (hasPending || startTime == null || pendingPlaybackRate != null) {
			if (readyResolved) {
				readyPromise = new JsPromise(Promises.PromiseProto);
				readyResolved = false;
			}
			pendingTask = PENDING_PLAY;
			if (holdTime != null) startTime = null;
			Animations.schedulePending(this);
		}
		updateFinishedState(false, false);
		Animations.registerAnim(this);
	}

	public function pause() {
		if (playState() == "paused" && pendingTask != PENDING_PAUSE) return;
		var ct = getCurrentTime();
		var effRate = effectivePlaybackRate();
		var endT = associatedEffectEnd();
		if (ct == null) {
			if (driven) aligned = true;
			else if (effRate >= 0.0) {
				holdTime = 0.0;
			} else if (!Math.isFinite(endT)) {
				throw new DOMException("Failed to execute 'pause' on 'Animation': Cannot pause reversed Animation with infinite target effect end.", "InvalidStateError");
			} else {
				holdTime = endT;
			}
		}
		if (readyResolved) {
			readyPromise = new JsPromise(Promises.PromiseProto);
			readyResolved = false;
		}
		pendingTask = PENDING_PAUSE;
		Animations.schedulePending(this);
		updateFinishedState(false, false);
		Animations.registerAnim(this);
	}

	public function finish() {
		var effRate = effectivePlaybackRate();
		if (effRate == 0.0) {
			throw new DOMException("Failed to execute 'finish' on 'Animation': Cannot finish Animation with a playbackRate of 0.", "InvalidStateError");
		}
		var endT = associatedEffectEnd();
		if (effRate > 0.0 && !Math.isFinite(endT)) {
			throw new DOMException("Failed to execute 'finish' on 'Animation': Cannot finish Animation with an infinite target effect end.", "InvalidStateError");
		}
		applyPendingPlaybackRate();
		aligned = false;
		var limit = effRate > 0.0 ? endT : 0.0;
		var tlTime = timeline != null ? timeline.currentTime() : null;
		holdTime = limit;
		if (tlTime == null) {
			startTime = null;
		} else {
			startTime = tlTime - (limit / playbackRate);
		}
		if (pendingTask != PENDING_NONE && startTime != null) {
			pendingTask = PENDING_NONE;
			resolveReady();
		}
		updateFinishedState(true, true);
		if (owningElement != null) Animations.scheduleCssEventCheck(this);
		Animations.registerAnim(this);
	}

	public function cancel() {
		var wasState = playState();
		if (wasState != "idle") {
			pendingTask = PENDING_NONE;
			pendingPlaybackRate = null;
			if (!readyResolved) {
				readyPromise.handled = true;
				Promises.reject(readyPromise, toError(new DOMException("The user aborted a request.", "AbortError")));
				readyPromise = new JsPromise(Promises.PromiseProto);
				readyResolved = true;
				Promises.resolve(readyPromise, script);
			}
			if (!finishedResolved) {
				finishedPromise.handled = true;
				Promises.reject(finishedPromise, toError(new DOMException("The user aborted a request.", "AbortError")));
			}
			finishedPromise = new JsPromise(Promises.PromiseProto);
			finishedResolved = false;
			var tlTime = timeline != null ? timeline.currentTime() : null;
			queuePlaybackEvent("cancel", null, tlTime);
		}
		// Fire CSS cancel event if applicable
		if (kind == KIND_CSS_ANIM && owningElement != null && (lastCssPhase == 1 || lastCssPhase == 2)) {
			var elapsed = cssAnimElapsed("animationcancel");
			queueCssAnimEvent("animationcancel", elapsed);
		} else if (kind == KIND_CSS_TRANS && owningElement != null && (lastCssPhase == 1 || lastCssPhase == 2 || transRunFired)) {
			if (lastCssPhase != 3) {
				var elapsed = cssTransElapsed("transitioncancel");
				queueCssTransEvent("transitioncancel", elapsed);
			}
		}
		lastCssPhase = 0;
		holdTime = null;
		startTime = null;
		previousCurrentTime = null;
		if (wasState != "idle" && kind == KIND_SCRIPT) Animations.registerAnim(this);
	}

	public function reverse() {
		if (timeline == null || timeline.currentTime() == null) {
			throw new DOMException("Failed to execute 'reverse' on 'Animation': Cannot reverse an animation with no active timeline.", "InvalidStateError");
		}
		var origPending = pendingPlaybackRate;
		var newRate = effectivePlaybackRate() == 0 ? 0.0 : -effectivePlaybackRate();
		pendingPlaybackRate = newRate;
		try {
			play(true);
		} catch (e:Dynamic) {
			pendingPlaybackRate = origPending;
			throw e;
		}
	}

	public function runPendingTask(readyTime:Float) {
		var task = pendingTask;
		if (task == PENDING_NONE) return;
		var tlTime = timeline != null ? timeline.currentTime() : null;
		if (tlTime == null) return;
		// Use timeline's current time for readyTime (accounts for originTime)
		var rt = tlTime;
		align();
		pendingTask = PENDING_NONE;
		if (task == PENDING_PLAY) {
			var prevHold = holdTime;
			var prevStart = startTime, at = prevStart == null ? 0.0 : (rt - prevStart) * playbackRate;
			applyPendingPlaybackRate();
			if (prevHold != null) {
				if (playbackRate == 0.0) {
					startTime = rt;
				} else {
					startTime = rt - (prevHold / playbackRate);
					holdTime = null;
				}
			} else if (prevStart != null) {
				// (its current time kept as its rate changes)
				if (aligned && driven) {} else if (playbackRate == 0.0) holdTime = at;
				else startTime = rt - at / playbackRate;
			} else {
				startTime = rt;
			}
		} else if (task == PENDING_PAUSE) {
			if (startTime != null && holdTime == null) {
				holdTime = (rt - startTime) * playbackRate;
			}
			applyPendingPlaybackRate();
			startTime = null;
		}
		resolveReady();
		updateFinishedState(false, false);
		checkCssEvents(false);
	}

	public function resolveReady() {
		if (!readyResolved) {
			readyResolved = true;
			Promises.resolve(readyPromise, script);
		}
	}

	public function updateFinishedState(didSeek:Bool, synchronously:Bool) {
		var unconstrained = didSeek ? getCurrentTime() : (startTime != null && timeline != null && timeline.currentTime() != null ? (timeline.currentTime() - startTime) * playbackRate : getCurrentTime());
		var endT = associatedEffectEnd();
		if (unconstrained != null && startTime != null && pendingTask == PENDING_NONE) {
			if (playbackRate > 0 && unconstrained >= endT) {
				if (didSeek) holdTime = unconstrained
				else if (previousCurrentTime != null) holdTime = Math.max(previousCurrentTime, endT)
				else holdTime = endT;
			} else if (playbackRate < 0 && unconstrained <= 0.0) {
				if (didSeek) holdTime = unconstrained
				else if (previousCurrentTime != null) holdTime = Math.min(previousCurrentTime, 0.0)
				else holdTime = 0.0;
			} else if (playbackRate != 0.0 && timeline != null && timeline.currentTime() != null) {
				if (didSeek && holdTime != null) {
					startTime = timeline.currentTime() - (holdTime / playbackRate);
				}
				holdTime = null;
			}
		}
		previousCurrentTime = getCurrentTime();
		var state = playState();
		if (state == "finished" && !finishedResolved) {
			if (synchronously) return finished();
			if (finishing) return;
			finishing = true;
			Promises.enqueue(() -> {
				finishing = false;
				if (!finishedResolved && playState() == "finished") finished();
			});
		} else if (state != "finished" && finishedResolved) {
			finishedResolved = false;
			finishedPromise = new JsPromise(Promises.PromiseProto);
		}
	}

	// (its finish notification: queued as it ends, so that one seeked back at once has none)
	var finishing = false;

	function finished() {
		finishedResolved = true;
		Promises.resolve(finishedPromise, script);
		queuePlaybackEvent("finish", getCurrentTime(), timeline != null ? timeline.currentTime() : null);
	}

	// (a local time on its timeline)
	function due(local:Float):Float
		return startTime == null || playbackRate == 0 ? timeline?.currentTime() ?? 0.0 : startTime + local / playbackRate;

	function queuePlaybackEvent(type:String, ct:Null<Float>, tlTime:Null<Float>) {
		var ev = new AnimationPlaybackEvent(type, {bubbles: false, cancelable: false, currentTime: seen(ct), timelineTime: seen(tlTime)});
		ev.isTrusted = true;
		ev.script = Events.object(ev, proto("AnimationPlaybackEvent"));
		Animations.queueEvent(this, ev, this, type == "finish" ? due(associatedEffectEnd()) : Math.NEGATIVE_INFINITY);
	}

	function cssAnimElapsed(type:String):Float {
		return cssAnimElapsedAt(type, getCurrentTime());
	}

	function cssAnimElapsedAt(type:String, local:Null<Float>):Float {
		if (effect == null) return 0.0;
		var t = effect.timing;
		var durSec = t.intrinsicDuration() / 1000.0;
		var delaySec = t.delay / 1000.0;
		var activeSec = t.activeDuration() / 1000.0;
		return switch type {
			case "animationstart": Math.min(Math.max(-delaySec, 0.0), activeSec);
			case "animationend": activeSec;
			case "animationiteration":
				var ct = effect.computeTiming();
				var it = ct.currentIteration != null ? Math.floor(ct.currentIteration) : 0;
				it * durSec;
			case _:
				var lSec = local != null ? local / 1000.0 : 0.0;
				Math.max(0.0, Math.min(lSec - delaySec, activeSec));
		};
	}

	function cssTransElapsed(type:String):Float {
		return cssTransElapsedAt(type, getCurrentTime());
	}

	function cssTransElapsedAt(type:String, local:Null<Float>):Float {
		if (effect == null) return 0.0;
		var t = effect.timing;
		var durSec = t.intrinsicDuration() / 1000.0;
		var delaySec = t.delay / 1000.0;
		return switch type {
			case "transitionrun" | "transitionstart": Math.min(Math.max(-delaySec, 0.0), durSec);
			case "transitionend": durSec;
			case _:
				var lSec = local != null ? local / 1000.0 : 0.0;
				Math.max(0.0, Math.min(lSec - delaySec, durSec));
		};
	}

	function queueCssAnimEvent(type:String, elapsed:Float) {
		var el = owningElement;
		// (a page's own, as it shows them: helder.engine.ui.box's)
		if (el == null || Animations.live(el.ownerDocument)) return;
		var pseudo = owningPseudo != null ? owningPseudo : "";
		var ev = new AnimationEvent(type, {bubbles: true, cancelable: false, animationName: animationName, elapsedTime: elapsed, pseudoElement: pseudo});
		ev.isTrusted = true;
		Animations.queueEvent(el, ev, this, type == "animationcancel" ? Math.NEGATIVE_INFINITY : due(effect == null ? 0 : effect.timing.delay + (type == "animationstart" && effect.timing.delay >= 0 ? 0 : elapsed * 1000)));
	}

	function queueCssTransEvent(type:String, elapsed:Float) {
		var el = owningElement;
		// (a page's own, as it shows them: helder.engine.ui.box's)
		if (el == null || Animations.live(el.ownerDocument)) return;
		var pseudo = owningPseudo != null ? owningPseudo : "";
		var ev = new TransitionEvent(type, {bubbles: true, cancelable: false, propertyName: transitionProperty, elapsedTime: elapsed, pseudoElement: pseudo});
		ev.isTrusted = true;
		Animations.queueEvent(el, ev, this, type == "transitioncancel" ? Math.NEGATIVE_INFINITY : due(type == "transitionrun" ? 0 : effect == null ? 0 : effect.timing.delay + elapsed * 1000));
	}

	public function checkCssEvents(immediate:Bool) {
		if (effect == null || owningElement == null) return;
		var ct = effect.computeTiming();
		var phase = ct.phase;
		var it = ct.currentIteration != null && Math.isFinite(ct.currentIteration) ? Std.int(Math.floor(ct.currentIteration)) : 0;
		var was = lastCssPhase;

		if (kind == KIND_CSS_ANIM) {
			if (phase == was && it == lastCssIter) return;
			if (was <= 1 && phase == 2) {
				queueCssAnimEvent("animationstart", cssAnimElapsed("animationstart"));
			} else if (was <= 1 && phase == 3) {
				queueCssAnimEvent("animationstart", cssAnimElapsed("animationstart"));
				queueCssAnimEvent("animationend", cssAnimElapsed("animationend"));
			} else if (was == 2 && phase == 2 && it != lastCssIter) {
				var bound = it > lastCssIter ? it : lastCssIter;
				queueCssAnimEvent("animationiteration", bound * (effect.timing.intrinsicDuration() / 1000.0));
			} else if (was == 2 && phase == 3) {
				queueCssAnimEvent("animationend", cssAnimElapsed("animationend"));
			} else if (was == 2 && phase == 1) {
				queueCssAnimEvent("animationend", cssAnimElapsed("animationstart"));
			} else if (was == 3 && phase == 2) {
				queueCssAnimEvent("animationstart", cssAnimElapsed("animationend"));
			} else if (was == 3 && phase == 1) {
				queueCssAnimEvent("animationstart", cssAnimElapsed("animationend"));
				queueCssAnimEvent("animationend", cssAnimElapsed("animationstart"));
			}
			lastCssPhase = phase;
			lastCssIter = it;
		} else if (kind == KIND_CSS_TRANS) {
			if (phase == was) return;
			if (!transRunFired && phase != 0) {
				transRunFired = true;
				queueCssTransEvent("transitionrun", cssTransElapsed("transitionrun"));
			}
			if (was <= 1 && phase == 2) {
				queueCssTransEvent("transitionstart", cssTransElapsed("transitionstart"));
			} else if (was <= 1 && phase == 3) {
				queueCssTransEvent("transitionstart", cssTransElapsed("transitionstart"));
				queueCssTransEvent("transitionend", cssTransElapsed("transitionend"));
			} else if (was == 2 && phase == 3) {
				queueCssTransEvent("transitionend", cssTransElapsed("transitionend"));
			} else if (was == 2 && phase == 1) {
				queueCssTransEvent("transitionend", cssTransElapsed("transitionstart"));
			} else if (was == 3 && phase == 2) {
				queueCssTransEvent("transitionstart", cssTransElapsed("transitionend"));
			} else if (was == 3 && phase == 1) {
				queueCssTransEvent("transitionstart", cssTransElapsed("transitionend"));
				queueCssTransEvent("transitionend", cssTransElapsed("transitionstart"));
			}
			lastCssPhase = phase;
		}
		if (immediate) Animations.scheduleEventFlush();
	}
}

class AnimDocState {
	public final doc:Document;
	public var defaultTimeline:Null<AnimTimeline> = null;
	public var docTime:Float = 0.0;
	public var hasDocTime:Bool = false;
	public var originOffset:Float = 0.0;

	public final all:Array<WebAnimation> = [];
	public final cssAnims = new ObjectMap<Element, Map<String, Array<WebAnimation>>>();
	public final cssTrans = new ObjectMap<Element, Map<String, Array<WebAnimation>>>();
	public final lastStyle = new ObjectMap<Element, Map<String, CssStyle>>();
	public final lastParent = new ObjectMap<Element, Null<Node>>();
	public final trackedEls:Array<Element> = [];
	public final trackedSet = new ObjectMap<Element, Bool>();
	public final animatedTargets = new ObjectMap<Element, Bool>();
	public var followed = false;

	public var lastDocVer = -1;
	public var lastSheetVer = -1;
	public var lastGlobalSheetVer = -1;
	public var lastShadowVer = -1;
	public var lastStateVer = -1;
	public var lastWalkVer = -1;
	public var transitionGen = 0;

	public function new(doc:Document) {
		this.doc = doc;
		if (doc != Dom.document) {
			originOffset = Frames.nowTimestamp();
		}
	}

	public function currentDocTime():Float {
		if (!hasDocTime) {
			var now = Frames.nowTimestamp() - originOffset;
			docTime = now < 0.0 ? 0.0 : now;
			hasDocTime = true;
		}
		return docTime;
	}

	public function setFrameTime(ms:Float) {
		var t = ms - originOffset;
		if (t < 0.0) t = 0.0;
		if (hasDocTime && t < docTime) t = docTime;
		docTime = t;
		hasDocTime = true;
	}

	public inline function track(el:Element) {
		if (!trackedSet.exists(el)) {
			trackedSet.set(el, true);
			trackedEls.push(el);
		}
	}

	public function getTimeline():AnimTimeline {
		if (defaultTimeline == null) {
			defaultTimeline = new AnimTimeline(doc, 0.0);
			defaultTimeline.script = new JsDom(proto("DocumentTimeline"), defaultTimeline);
		}
		return defaultTimeline;
	}
}

@:access(helder.engine.dom.Document)
@:access(helder.engine.dom.EventTarget)
@:access(helder.engine.dom.Event)
@:access(helder.engine.css.CssStyles)
@:access(helder.js.Builtins)
class Animations {
	static var made = false;
	static var nextSeq = 1;
	static final activeDocs:Array<AnimDocState> = [];
	static final pendingAnims:Array<WebAnimation> = [];
	static final pendingCssEventAnims:Array<WebAnimation> = [];
	static final eventQueue:Array<Queued> = [];
	static var eventFlushScheduled = false;
	static var syncing = false;
	// (the frame: what scroll timelines are read once in)
	public static var frame(default, null) = 0;

	// Hook wired by Styles.hx so Animations can obtain CssStyles for any document
	@:noCompletion public static var ensureStylesHook:Null<Document->CssStyles> = null;

	static final AXES = helder.core.Embed.words(["block", "inline", "x", "y"]);
	static final FILL_MODES = helder.core.Embed.words(["none", "forwards", "backwards", "both", "auto"]);
	static final DIRECTIONS = helder.core.Embed.words(["normal", "reverse", "alternate", "alternate-reverse"]);
	static final COMPOSITES = helder.core.Embed.words(["replace", "add", "accumulate"]);
	static final KF_COMPOSITES = helder.core.Embed.words(["replace", "add", "accumulate", "auto"]);
	static final ITER_COMPOSITES = helder.core.Embed.words(["replace", "accumulate"]);
	static final PSEUDO_SIMPLE = helder.core.Embed.words(["::before", "::after", "::first-line", "::first-letter", "::marker", "::backdrop", "::placeholder", "::selection"]);

	public static function stateFor(doc:Document):AnimDocState {
		var st:Null<AnimDocState> = cast doc.animations;
		if (st == null) {
			st = new AnimDocState(doc);
			doc.animations = st;
		}
		return st;
	}

	// a timeline in pixels now (its document's page, or the headless layout's)
	@:access(helder.js.dom.Frames)
	public static function measure(t:Timeline):Null<Span> {
		var from = t.subject ?? t.source, doc = from == null ? Dom.document : from.ownerDocument;
		if (doc == null || !t.given || from != null && !from.isConnected) return null;
		var source = scroller(t), vertical = false, host = doc.host, inset = t.inset;
		if (source != null && Frames.isViewportScroller(source, doc)) source = null;
		var on:Timeline = source == t.source ? t : {source: source, axis: t.axis, subject: t.subject, inset: inset};
		function layout(el:Null<Element>):Null<Array<Float>> {
			if (el == null) return null;
			if (host != null) return host.layout(el);
			var m = Frames.metricsOf(el);
			return m == null || m.rects.length == 0 ? null : Frames.unionRects(m.rects).concat(m.border);
		}
		var area:Null<Array<Float>> = null;
		if (host != null) {
			if (!Frames.observing) host.flush();
			area = host.scrollArea(source);
		} else if (Frames.headless != null) {
			var root = doc.documentElement, el = source ?? root, m = el == null ? null : Frames.metricsOf(el);
			vertical = m != null && Frames.isVerticalMode(m.writingMode);
			if (m != null && (source == null || m.isScrollContainer && !m.isInline)) {
				var size = source == null ? Frames.headless.rootScrollSize(doc) : null, s = source == null ? Frames.getWinScroll(doc) : null;
				area = source == null ? [Frames.viewportSize(true, doc), Frames.viewportSize(false, doc), size.w, size.h, s.x, s.y, 1]
					: [Frames.clientSizeFromMetrics(el, m, true), Frames.clientSizeFromMetrics(el, m, false), m.scrollWidth, m.scrollHeight, Frames.getElScroll(el, true), Frames.getElScroll(el, false), 1];
			}
		}
		return Timelines.span(on, t.axis == "x" || t.axis != "y" && (t.axis == "inline") != vertical, area, layout(t.subject), layout(source));
	}

	// (doc's scrolls and layouts: a frame for the animations they drive)
	static function follows(doc:Document) {
		var st = stateFor(doc);
		if (st.followed) return;
		st.followed = true;
		doc.addEventListener("scroll", _ -> moved(doc), {capture: true, passive: true});
		Motions.laid = moved;
	}

	static function moved(doc:Document) {
		var st:Null<AnimDocState> = cast doc.animations;
		if (st == null || !st.followed || !Lambda.exists(st.all, a -> a.driven)) return;
		touchActiveDoc(st);
		Frames.requestFrame();
	}

	static function touchActiveDoc(st:AnimDocState) {
		if (!activeDocs.contains(st)) activeDocs.push(st);
	}

	public static function registerAnim(anim:WebAnimation) {
		var doc:Null<Document> = null;
		if (anim.timeline != null) doc = anim.timeline.doc;
		else if (anim.effect != null && anim.effect.target != null) doc = anim.effect.target.ownerDocument;
		else doc = Dom.document;
		if (doc == null) return;
		var st = stateFor(doc);
		if (!st.all.contains(anim)) st.all.push(anim);
		if (anim.driven) follows(doc);
		if (anim.effect != null && anim.effect.target != null) st.animatedTargets.set(anim.effect.target, true);
		if (live(doc) || anim.pendingTask != WebAnimation.PENDING_NONE || anim.playState() == "running") {
			touchActiveDoc(st);
			Frames.requestFrame();
		}
	}

	public static function schedulePending(anim:WebAnimation) {
		if (!pendingAnims.contains(anim)) pendingAnims.push(anim);
		if (anim.timeline != null) touchActiveDoc(stateFor(anim.timeline.doc));
		Frames.requestFrame();
	}

	public static function scheduleCssEventCheck(anim:WebAnimation) {
		if (!pendingCssEventAnims.contains(anim)) pendingCssEventAnims.push(anim);
		if (anim.timeline != null) touchActiveDoc(stateFor(anim.timeline.doc));
		Frames.requestFrame();
	}

	// (at: when it should have fired, on the timeline; a cancel's before all)
	public static function queueEvent(target:EventTarget, ev:Event, anim:WebAnimation, at = Math.NEGATIVE_INFINITY) {
		// (one animation's in the order they come)
		for (e in eventQueue) if (e.anim == anim && e.at > at) at = e.at;
		eventQueue.push({target: target, event: ev, anim: anim, at: at, order: eventQueue.length});
		scheduleEventFlush();
	}

	public static function scheduleEventFlush() {
		if (eventFlushScheduled) return;
		eventFlushScheduled = true;
		Frames.requestFrame();
	}

	static function flushEvents() {
		eventFlushScheduled = false;
		if (eventQueue.length == 0) return;
		var due = eventQueue.copy();
		eventQueue.resize(0);
		due.sort((a, b) -> a.at != b.at ? (a.at < b.at ? -1 : 1) : a.anim == b.anim ? a.order - b.order : compareCompositeOrder(a.anim, b.anim));
		for (item in due) {
			try item.target.dispatch(item.event) catch (e:Dynamic) Dom.report(e);
		}
	}

	public static function reset() {
		activeDocs.resize(0);
		pendingAnims.resize(0);
		pendingCssEventAnims.resize(0);
		eventQueue.resize(0);
		eventFlushScheduled = false;
		syncing = false;
	}

	static function hasPendingFrames():Bool {
		if (waiting()) return true;
		for (st in activeDocs) if (Lambda.exists(st.all, a -> a.ticks())) return true;
		return false;
	}

	static function waiting():Bool
		return pendingCssEventAnims.length > 0 || eventQueue.length > 0 || Lambda.exists(pendingAnims, a -> !a.driven || a.timeline.isActive());


	static function syncIfCss(anim:Null<WebAnimation>) {
		if (anim == null || anim.owningElement == null || ensureStylesHook == null) return;
		var doc = anim.owningElement.ownerDocument;
		if (doc == null || live(doc)) return;
		syncDoc(doc, ensureStylesHook(doc), false, anim.owningElement, anim.owningPseudo);
	}

	public static function needsTick(doc:Null<Document>):Bool {
		if (doc == null) return false;
		if (waiting()) return true;
		var st:Null<AnimDocState> = cast doc.animations;
		if (st != null) {
			var gv = StyleSheetData.globalVersion;
			var dirty = st.lastDocVer != doc.version || st.lastWalkVer != doc.version || st.lastSheetVer != doc.sheetVersion
				|| st.lastGlobalSheetVer != gv || st.lastShadowVer != doc.shadowVersion || st.lastStateVer != doc.stateVersion;
			if (dirty && (st.all.length > 0 || st.trackedEls.length > 0 || docHasAnimMarkup(doc))) return true;
			return Lambda.exists(st.all, a -> a.ticks());
		}
		// Document hasn't initialized animations yet: check if DOM has any style/animation attributes
		return docHasAnimMarkup(doc);
	}

	static function docHasAnimMarkup(doc:Document):Bool {
		function walk(n:Node):Bool {
			if (n.nodeType == Node.ELEMENT_NODE) {
				var e:Element = cast n;
				if (e.localName == "style") {
					var txt = e.textContent;
					if (txt != null && (txt.indexOf("animation") >= 0 || txt.indexOf("transition") >= 0 || txt.indexOf("@keyframes") >= 0)) return true;
				}
				var sa = e.getAttribute("style");
				if (sa != null && (sa.indexOf("animation") >= 0 || sa.indexOf("transition") >= 0)) return true;
			}
			var c = n.firstChild;
			while (c != null) {
				if (walk(c)) return true;
				c = c.nextSibling;
			}
			return false;
		}
		return walk(doc);
	}

	public static function tickDocumentFrame(doc:Document) {
		touchActiveDoc(stateFor(doc));
		Frames.requestFrame();
	}

	static function runPending(ms:Float) {
		for (a in pendingAnims.splice(0, pendingAnims.length)) {
			if (a.timeline != null && a.timeline.isActive()) a.runPendingTask(ms);
			else if (a.pendingTask != WebAnimation.PENDING_NONE) pendingAnims.push(a);
		}
	}

	static function onFrame(ms:Float) {
		frame++;
		// 1. Update timeline timestamps for all active documents (including Dom.document)
		if (Dom.document != null && Dom.document.animations != null) {
			touchActiveDoc(stateFor(Dom.document));
		}
		for (st in activeDocs.copy()) {
			st.setFrameTime(ms);
		}

		// 2. Run pending play/pause tasks
		runPending(ms);

		// 3. Sync styles & update finished states / CSS events for active documents
		var keep:Array<AnimDocState> = [];
		for (st in activeDocs.copy()) {
			if (st.doc != Dom.document && st.doc.defaultView == null) continue;
			for (a in st.all) a.align();
			if (live(st.doc)) paint(st);
			else if (ensureStylesHook != null) {
				var gv = StyleSheetData.globalVersion;
				var dirty = st.lastDocVer != st.doc.version || st.lastWalkVer != st.doc.version || st.lastSheetVer != st.doc.sheetVersion
					|| st.lastGlobalSheetVer != gv || st.lastShadowVer != st.doc.shadowVersion || st.lastStateVer != st.doc.stateVersion;
				syncDoc(st.doc, ensureStylesHook(st.doc), dirty);
			}
			var anyActive = false;
			for (a in st.all.copy()) {
				// (its finish among this frame's events)
				a.updateFinishedState(false, true);
				a.checkCssEvents(false);
				if (a.driven || a.pendingTask != WebAnimation.PENDING_NONE || a.playState() == "running") anyActive = true;
			}
			if (anyActive || st.doc == Dom.document) keep.push(st);
		}
		activeDocs.resize(0);
		for (k in keep) activeDocs.push(k);

		// (those the styles started: ready as the frame is)
		runPending(ms);

		// 3b. Check CSS events on animations that seeked/finished since last frame
		if (pendingCssEventAnims.length > 0) {
			var list = pendingCssEventAnims.copy();
			pendingCssEventAnims.resize(0);
			for (a in list) a.checkCssEvents(false);
		}

		// 3c. Remove replaced animations (Web Animations 1 §5.4.1)
		for (st in activeDocs) removeReplacedAnimations(st);

		// 4. Flush queued events
		flushEvents();
	}

	// Whether a page shows doc: it runs its CSS transitions and animations, fires their events and shows a script's
	// (Motions), nothing of them followed here but what getAnimations asks for.
	public static inline function live(doc:Null<Document>):Bool
		return doc != null && doc.host != null;

	static function motions(doc:Document):Null<Motions> {
		var page = helder.engine.ui.Page.of(doc);
		return page == null || page.view.styles == null ? null : Std.downcast(@:privateAccess page.view.moving(), Motions);
	}

	// (what a script's animations changed since the last frame, shown; those done and without effect let go: played
	// again, they are registered again)
	static function paint(st:AnimDocState) {
		var m:Null<Motions> = null;
		for (a in st.all.copy()) {
			if (a.kind != WebAnimation.KIND_SCRIPT) continue;
			var ef = a.effect, target = ef == null || ef.pseudoElement != null ? null : ef.target;
			var at = a.replaceState == "removed" || ef == null ? null : ef.computeTiming().progress;
			if (at != a.shownAt || target != a.shownOn || ef != null && ef.changed) {
				m ??= motions(st.doc);
				if (m != null) {
					if (a.shownOn != null && a.shownOn != target) m.move(a.shownOn);
					if (target != null) m.move(target);
				}
				a.shownAt = at;
				a.shownOn = target;
				if (ef != null) ef.changed = false;
			}
			if (at == null && a.pendingTask == WebAnimation.PENDING_NONE && (!a.driven && a.finishedResolved || a.playState() == "idle")) {
				st.all.remove(a);
				if (target != null && !Lambda.exists(st.all, x -> x.effect != null && x.effect.target == target)) st.animatedTargets.remove(target);
			}
		}
	}

	// (el's values by a script's animations, over the style a page shows: Motions.scripted)
	static function scripted(el:Element, base:CssStyle):Null<Map<Int, Array<CssTerm>>> {
		var doc = el.ownerDocument;
		if (doc == null || doc.animations == null || ensureStylesHook == null) return null;
		var st = stateFor(doc);
		if (!st.animatedTargets.exists(el)) return null;
		var m = motions(doc);
		return m == null ? null : sample(st, m.styles(), el, "", base, a -> a.kind == WebAnimation.KIND_SCRIPT);
	}

	// (the CSSTransitions and CSSAnimations of what the page runs now, at the times it has them)
	static function follow(doc:Document) {
		var m = motions(doc);
		if (m == null) return;
		var st = stateFor(doc), runs = m.running();
		for (a in st.all.copy()) if (a.motion != null && !Lambda.exists(runs, r -> r.key == a.motion)) {
			if (!a.finishedResolved) a.cancel();
			st.all.remove(a);
		}
		for (r in runs) {
			if (Lambda.exists(st.all, a -> a.motion == r.key)) continue;
			var t = r.transition, anim:WebAnimation;
			if (t != null) anim = makeCssTransition(st, r.el, null, t, r.base, t.duration, t.delay, null, 1.0);
			else {
				var built = buildCssKeyframes(m.styles(), r.el, r.animation.name, r.base);
				if (built == null) continue;
				anim = makeCssAnimation(st, m.styles(), r.el, null, r.animation, r.base, built, 0);
			}
			anim.motion = r.key;
			anim.pendingTask = WebAnimation.PENDING_NONE;
			anim.resolveReady();
			if (r.animation?.timeline != null) {
				// (its scroll timeline's, where that is)
				anim.startTime = 0;
				anim.aligned = true;
				anim.align();
				if (r.paused >= 0) {
					anim.holdTime = anim.getCurrentTime();
					anim.startTime = null;
				}
				continue;
			}
			anim.holdTime = r.paused >= 0 ? r.paused * 1000 : null;
			anim.startTime = r.paused >= 0 ? null : Frames.nowTimestamp() - st.originOffset - (helder.engine.ui.Clock.now - r.begin) * 1000;
		}
	}

	static function removeReplacedAnimations(st:AnimDocState) {
		if (st.all.length < 2) return;
		// Group removable/covering finished filling animations by (target, pseudoElement)
		var byTarget = new ObjectMap<Element, Map<String, Array<WebAnimation>>>();
		for (a in st.all) {
			if (a.replaceState == "removed" || a.effect == null || a.effect.target == null) continue;
			if (a.playState() != "finished") continue;
			var ct = a.effect.computeTiming();
			if (ct.phase != 3 || ct.progress == null) continue;
			var pKey = a.effect.pseudoElement ?? "";
			var m = byTarget.get(a.effect.target);
			if (m == null) {
				m = new Map();
				byTarget.set(a.effect.target, m);
			}
			var arr = m.get(pKey);
			if (arr == null) {
				arr = [];
				m.set(pKey, arr);
			}
			arr.push(a);
		}
		for (m in byTarget) {
			for (list in m) {
				if (list.length < 2) continue;
				list.sort(compareCompositeOrder);
				// Walk from highest priority down, accumulating properties fully replaced by higher animations
				var covered = new Map<String, Bool>();
				var i = list.length - 1;
				while (i >= 0) {
					var a = list[i];
					var ef = a.effect;
					// Collect properties targeted by this animation
					var props:Array<String> = [];
					var allReplace = ef.composite == "replace";
					for (kf in ef.keyframes) {
						if (kf.composite != "auto" && kf.composite != "replace") allReplace = false;
						for (pr in kf.props) if (!props.contains(pr.cssName)) props.push(pr.cssName);
					}
					if (a.replaceState == "active" && a.owningElement == null && props.length > 0) {
						var isCovered = true;
						for (pr in props) if (!covered.exists(pr)) { isCovered = false; break; }
						if (isCovered) {
							a.replaceState = "removed";
							var tlTime = a.timeline != null ? a.timeline.currentTime() : null;
							var ev = new AnimationPlaybackEvent("remove", {bubbles: false, cancelable: false, currentTime: a.seen(a.getCurrentTime()), timelineTime: a.seen(tlTime)});
							ev.isTrusted = true;
							ev.script = Events.object(ev, proto("AnimationPlaybackEvent"));
							queueEvent(a, ev, a);
						}
					}
					if (allReplace && a.replaceState != "removed") {
						for (pr in props) covered.set(pr, true);
					}
					i--;
				}
			}
		}
	}

	// ---- Public Setup ----

	public static function setup() {
		if (made) return;
		made = true;

		Frames.onFrame = onFrame;
		Frames.hasPendingFrames = hasPendingFrames;
		Frames.onReset = reset;
		Motions.scripted = scripted;
		Styles.animateStyleHook = applyToStyle;
		Styles.hasAnimatedHook = hasActiveScriptAnimation;
		Dom.unloads.push(scope -> {
			var doc = Dom.documentOf(scope);
			if (doc != null && doc.animations != null) {
				var st:AnimDocState = cast doc.animations;
				activeDocs.remove(st);
			}
		});

		// 1. AnimationPlaybackEvent
		var ape = iface("AnimationPlaybackEvent", "Event", 1, (a, nt) -> {
			var d = dict(arg(a, 1));
			var ctVal:Dynamic = member(d, "currentTime");
			var ttVal:Dynamic = member(d, "timelineTime");
			function time(v:Dynamic):Dynamic
				return absent(v) || v == null ? null : Units.of(v) != null ? v : (finiteNum(v, "time") : Dynamic);
			var ct:Dynamic = time(ctVal), tt:Dynamic = time(ttVal);
			var e = new AnimationPlaybackEvent(str(a[0]), {
				bubbles: memberBool(d, "bubbles"),
				cancelable: memberBool(d, "cancelable"),
				composed: memberBool(d, "composed"),
				currentTime: ct,
				timelineTime: tt
			});
			var o = Events.object(e, protoFor(nt, "AnimationPlaybackEvent"));
			e.script = o;
			return o;
		});
		attr(ape, "currentTime", t -> self(t, AnimationPlaybackEvent).currentTime);
		attr(ape, "timelineTime", t -> self(t, AnimationPlaybackEvent).timelineTime);

		// 2. AnimationTimeline & DocumentTimeline
		var at = iface("AnimationTimeline", null);
		attr(at, "currentTime", t -> {
			var tl = self(t, AnimTimeline), v = tl.currentTime();
			return v == null ? null : tl.driven ? Units.make(v, "percent") : (v : Dynamic);
		});
		attr(at, "duration", t -> self(t, AnimTimeline).driven ? Units.make(100, "percent") : null);
		var dt = iface("DocumentTimeline", "AnimationTimeline", 0, (a, nt) -> {
			var d = dict(arg(a, 0));
			var otVal:Dynamic = member(d, "originTime");
			var origin = absent(otVal) ? 0.0 : finiteNum(otVal, "originTime");
			var tl = new AnimTimeline(Dom.here(), origin);
			var obj = new JsDom(protoFor(nt, "DocumentTimeline"), tl);
			tl.script = obj;
			return obj;
		});

		Units.setup();
		function axis(d:Dynamic):String {
			var v:Dynamic = member(d, "axis");
			var a = absent(v) ? "block" : str(v);
			if (!AXES.contains(a)) throw new DOMException("The provided value '" + a + "' is not a valid enum value of type ScrollAxis.", "TypeError");
			return a;
		}
		function timeline(nt:Dynamic, name:String, doc:Document, on:Timeline):Dynamic {
			var tl = new ScrollDriven(doc, on);
			return tl.script = new JsDom(protoFor(nt, name), tl);
		}
		var sc = iface("ScrollTimeline", "AnimationTimeline", 0, (a, nt) -> {
			var d = dict(arg(a, 0)), v:Dynamic = member(d, "source"), doc = Dom.here();
			var source = absent(v) ? @:privateAccess Frames.scrollingElementOf(doc) : of(v, Element, "Element", true);
			return timeline(nt, "ScrollTimeline", source?.ownerDocument ?? doc, {source: source, axis: axis(d), given: source != null});
		});
		attr(sc, "source", t -> {
			var tl = self(t, ScrollDriven);
			return wrap(tl.on.given && !lost(tl.on.subject) ? scroller(tl.on) ?? @:privateAccess Frames.scrollingElementOf(tl.doc) : null);
		});
		attr(sc, "axis", t -> self(t, ScrollDriven).on.axis);
		var vt = iface("ViewTimeline", "ScrollTimeline", 0, (a, nt) -> {
			var d = dict(arg(a, 0)), subject:Element = of(member(d, "subject"), Element, "Element"), doc = subject.ownerDocument;
			var v:Dynamic = member(d, "inset"), text = absent(v) ? "auto" : Std.isOfType(v, JsArray) ? [for (i in 0...Std.int((v : JsArray).length)) insetOf(get(v, Std.string(i)))].join(" ") : insetOf(v);
			var inset = computedTerms(subject, "view-timeline-inset", text);
			if (inset == null || CssText.layers(inset).length != 1) throw new DOMException("Invalid inset '" + text + "'.", "TypeError");
			return timeline(nt, "ViewTimeline", doc, {source: null, axis: axis(d), subject: subject, inset: inset});
		});
		op(sc, "getCurrentTime", 0, (t, a) -> {
			var tl = self(t, ScrollDriven), s = tl.span(), r = s == null ? null : s.range(absent(arg(a, 0)) ? "cover" : str(a[0]));
			return r == null || r[0] == r[1] ? null : Units.make((s.offset - r[0]) / (r[1] - r[0]) * 100, "percent");
		});
		attr(vt, "subject", t -> wrap(self(t, ScrollDriven).on.subject));
		for (k in 0...2) attr(vt, k == 0 ? "startOffset" : "endOffset", t -> {
			var s = self(t, ScrollDriven).span();
			return s == null ? null : Units.make(s.range("cover")[k], "px");
		});

		// 3. AnimationEffect & KeyframeEffect
		var ae = iface("AnimationEffect", null);
		op(ae, "getTiming", 0, (t, _) -> {
			var ef = self(t, AnimEffect);
			syncIfCss(ef.animation);
			return timingToJs(ef.timing);
		});
		op(ae, "getComputedTiming", 0, (t, _) -> {
			var ef = self(t, AnimEffect);
			syncIfCss(ef.animation);
			return computedTimingToJs(ef);
		});
		op(ae, "updateTiming", 0, (t, a) -> {
			var ef = self(t, AnimEffect);
			syncIfCss(ef.animation);
			var opts:Dynamic = arg(a, 0);
			if (!absent(opts) && opts != null) {
				var mask = applyTimingDict(ef.timing, opts, true, ef.animation != null && ef.animation.driven);
				if (ef.animation != null) {
					ef.animation.cssTimingMask |= mask;
					ef.animation.updateFinishedState(false, false);
				}
				ef.touch();
			}
			return undef();
		});

		var ke = iface("KeyframeEffect", "AnimationEffect", 1, (a, nt) -> {
			var a0:Dynamic = a[0];
			// Copy constructor: new KeyframeEffect(source)
			if (Std.isOfType(a0, JsDom) && Std.isOfType((cast a0 : JsDom).target, AnimEffect)) {
				var src:AnimEffect = cast (cast a0 : JsDom).target;
				var kfCopy:Array<ProcessedKeyframe> = [for (f in src.keyframes) {
					offset: f.offset,
					computedOffset: f.computedOffset,
					easingStr: f.easingStr,
					easing: f.easing,
					composite: f.composite,
					range: f.range,
					props: f.props.copy()
				}];
				var ef = new AnimEffect(src.target, src.pseudoElement, src.timing.copy(), kfCopy);
				ef.composite = src.composite;
				ef.iterationComposite = src.iterationComposite;
				var obj = new JsDom(protoFor(nt, "KeyframeEffect"), ef);
				ef.script = obj;
				return obj;
			}
			// Standard constructor: new KeyframeEffect(target, keyframes, options)
			var target:Null<Element> = null;
			if (a0 != null && !absent(a0)) {
				target = of(a0, Element, "Element");
			}
			var timing = new EffectTiming();
			var composite = "replace";
			var iterComposite = "replace";
			var pseudo:Null<String> = null;
			var opts:Dynamic = arg(a, 2);
			if (!absent(opts) && opts != null) {
				if (Std.isOfType(opts, Float) || Std.isOfType(opts, Int)) {
					var dur = num(opts);
					if (Math.isNaN(dur) || dur < 0) return error("TypeError", "Failed to construct 'KeyframeEffect': duration must be non-negative.");
					timing.duration = dur;
				} else if (isObject(opts)) {
					applyTimingDict(timing, opts, false);
					var cv:Dynamic = get(opts, "composite");
					if (!absent(cv)) {
						var cs = str(cv);
						if (!COMPOSITES.contains(cs)) return error("TypeError", "Invalid composite operation '" + cs + "'.");
						composite = cs;
					}
					var icv:Dynamic = get(opts, "iterationComposite");
					if (!absent(icv)) {
						var ics = str(icv);
						if (!ITER_COMPOSITES.contains(ics)) return error("TypeError", "Invalid iterationComposite '" + ics + "'.");
						iterComposite = ics;
					}
					var pv:Dynamic = get(opts, "pseudoElement");
					if (!absent(pv) && pv != null) {
						pseudo = parsePseudoElement(str(pv));
					}
				} else {
					var dur = num(opts);
					if (Math.isNaN(dur) || dur < 0) return error("TypeError", "Failed to construct 'KeyframeEffect': duration must be non-negative.");
					timing.duration = dur;
				}
			}
			var kfs = processKeyframes(arg(a, 1));
			var ef = new AnimEffect(target, pseudo, timing, kfs);
			ef.composite = composite;
			ef.iterationComposite = iterComposite;
			var obj = new JsDom(protoFor(nt, "KeyframeEffect"), ef);
			ef.script = obj;
			return obj;
		});
		attr(ke, "target", t -> {
			var el = self(t, AnimEffect).target;
			return el == null ? null : wrap(el);
		}, (t, v) -> {
			var ef = self(t, AnimEffect);
			ef.target = (v == null || absent(v)) ? null : of(v, Element, "Element");
			ef.touch();
		});
		attr(ke, "pseudoElement", t -> self(t, AnimEffect).pseudoElement, (t, v) -> {
			var ef = self(t, AnimEffect);
			ef.pseudoElement = (v == null || absent(v)) ? null : parsePseudoElement(str(v));
			ef.touch();
		});
		attr(ke, "composite", t -> self(t, AnimEffect).composite, (t, v) -> {
			var cs = str(v);
			if (!COMPOSITES.contains(cs)) throw new DOMException("Invalid composite '" + cs + "'.", "TypeError");
			var ef = self(t, AnimEffect);
			ef.composite = cs;
			if (ef.animation != null) ef.animation.cssCompositeOverridden = true;
			ef.touch();
		});
		attr(ke, "iterationComposite", t -> self(t, AnimEffect).iterationComposite, (t, v) -> {
			var ics = str(v);
			if (!ITER_COMPOSITES.contains(ics)) throw new DOMException("Invalid iterationComposite '" + ics + "'.", "TypeError");
			self(t, AnimEffect).iterationComposite = ics;
		});
		op(ke, "getKeyframes", 0, (t, _) -> {
			var ef = self(t, AnimEffect);
			syncIfCss(ef.animation);
			return keyframesToJs(ef);
		});
		op(ke, "setKeyframes", 1, (t, a) -> {
			var ef = self(t, AnimEffect);
			ef.keyframes = processKeyframes(a[0]);
			ef.cssFrames = null;
			if (ef.animation != null) ef.animation.cssKeyframesOverridden = true;
			ef.touch();
			return undef();
		});

		// 4. Animation, CSSAnimation, CSSTransition
		var animProto = iface("Animation", "EventTarget", 0, (a, nt) -> {
			var efArg:Dynamic = arg(a, 0);
			var ef:Null<AnimEffect> = (absent(efArg) || efArg == null) ? null : of(efArg, AnimEffect, "AnimationEffect");
			var tlArg:Dynamic = arg(a, 1);
			var tl:Null<AnimTimeline>;
			if (absent(tlArg)) {
				tl = stateFor(Dom.here()).getTimeline();
			} else if (tlArg == null) {
				tl = null;
			} else {
				tl = of(tlArg, AnimTimeline, "AnimationTimeline");
			}
			var anim = new WebAnimation(WebAnimation.KIND_SCRIPT, nextSeq++, ef, tl);
			var obj = new JsDom(protoFor(nt, "Animation"), anim);
			anim.script = obj;
			anim.initReadyResolved();
			registerAnim(anim);
			return obj;
		});
		attr(animProto, "id", t -> self(t, WebAnimation).id, (t, v) -> self(t, WebAnimation).id = str(v));
		attr(animProto, "effect", t -> {
			var ef = self(t, WebAnimation).effect;
			return ef == null ? null : ef.script;
		}, (t, v) -> {
			var anim = self(t, WebAnimation);
			var ef:Null<AnimEffect> = (v == null || absent(v)) ? null : of(v, AnimEffect, "AnimationEffect");
			if (anim.kind == WebAnimation.KIND_CSS_ANIM) anim.cssEffectOverridden = true;
			anim.setEffect(ef);
		});
		attr(animProto, "timeline", t -> {
			var a = self(t, WebAnimation), tl = a.timeline;
			syncIfCss(a);
			return tl == null || a.kind == WebAnimation.KIND_CSS_ANIM && Std.isOfType(tl, ScrollDriven) && !(cast tl : ScrollDriven).on.given ? null : tl.script;
		}, (t, v) -> {
			var anim = self(t, WebAnimation);
			var tl:Null<AnimTimeline> = (v == null || absent(v)) ? null : of(v, AnimTimeline, "AnimationTimeline");
			anim.cssTimelineOverridden = true;
			anim.setTimeline(tl);
		});
		for (k in 0...2) attr(animProto, k == 0 ? "rangeStart" : "rangeEnd", t -> {
			var a = self(t, WebAnimation), terms = k == 0 ? a.rangeStart : a.rangeEnd;
			return terms.length == 0 ? ("normal" : Dynamic) : rangeToJs(terms, k);
		}, (t, v) -> {
			var a = self(t, WebAnimation);
			setRange(a, k, v);
			a.cssRangeOverridden |= 1 << k;
			a.align();
			a.updateFinishedState(false, false);
			registerAnim(a);
		});
		attr(animProto, "overallProgress", t -> {
			var a = self(t, WebAnimation), at = a.getCurrentTime(), end = a.associatedEffectEnd();
			return a.effect == null || at == null ? null : end == 0 ? (at < 0 ? 0.0 : 1.0) : !Math.isFinite(end) ? 0.0 : Math.min(1, Math.max(0, at / end));
		});
		attr(animProto, "startTime", t -> {
			var a = self(t, WebAnimation);
			return a.seen(a.startTime);
		}, (t, v) -> {
			var anim = self(t, WebAnimation);
			if (v == null || absent(v)) anim.setStartTime(null)
			else anim.setStartTime(timeOf(v, anim.driven, "startTime"));
			if (anim.kind == WebAnimation.KIND_CSS_ANIM) anim.cssPlayStateOverridden = true;
		});
		attr(animProto, "currentTime", t -> {
			var a = self(t, WebAnimation);
			return a.seen(a.getCurrentTime());
		}, (t, v) -> {
			var anim = self(t, WebAnimation);
			if (v == null || absent(v)) anim.setCurrentTime(null)
			else anim.setCurrentTime(timeOf(v, anim.driven, "currentTime"));
		});
		attr(animProto, "playbackRate", t -> (self(t, WebAnimation).playbackRate : Float), (t, v) -> {
			self(t, WebAnimation).setPlaybackRate(finiteNum(v, "playbackRate"));
		});
		attr(animProto, "playState", t -> {
			var a = self(t, WebAnimation);
			syncIfCss(a);
			return a.playState();
		});
		attr(animProto, "replaceState", t -> self(t, WebAnimation).replaceState);
		attr(animProto, "pending", t -> {
			var a = self(t, WebAnimation);
			syncIfCss(a);
			return a.pendingTask != WebAnimation.PENDING_NONE;
		});
		attr(animProto, "ready", t -> {
			var a = self(t, WebAnimation);
			syncIfCss(a);
			return a.readyPromise;
		});
		attr(animProto, "finished", t -> {
			var a = self(t, WebAnimation);
			syncIfCss(a);
			return a.finishedPromise;
		});
		Events.handler(animProto, "onfinish", "finish");
		Events.handler(animProto, "oncancel", "cancel");
		Events.handler(animProto, "onremove", "remove");
		op(animProto, "cancel", 0, (t, _) -> {
			var a = self(t, WebAnimation);
			a.cancel();
			if (a.kind == WebAnimation.KIND_CSS_ANIM) a.cssPlayStateOverridden = true;
			return undef();
		});
		op(animProto, "finish", 0, (t, _) -> {
			self(t, WebAnimation).finish();
			return undef();
		});
		op(animProto, "play", 0, (t, _) -> {
			var a = self(t, WebAnimation);
			a.play(true);
			if (a.kind == WebAnimation.KIND_CSS_ANIM) a.cssPlayStateOverridden = true;
			return undef();
		});
		op(animProto, "pause", 0, (t, _) -> {
			var a = self(t, WebAnimation);
			a.pause();
			if (a.kind == WebAnimation.KIND_CSS_ANIM) a.cssPlayStateOverridden = true;
			return undef();
		});
		op(animProto, "updatePlaybackRate", 1, (t, a) -> {
			self(t, WebAnimation).updatePlaybackRate(finiteNum(a[0], "playbackRate"));
			return undef();
		});
		op(animProto, "reverse", 0, (t, _) -> {
			var a = self(t, WebAnimation);
			var wasRunning = a.playState() == "running" && a.pendingTask != WebAnimation.PENDING_PAUSE;
			a.reverse();
			if (a.kind == WebAnimation.KIND_CSS_ANIM && !wasRunning) a.cssPlayStateOverridden = true;
			return undef();
		});
		op(animProto, "persist", 0, (t, _) -> {
			self(t, WebAnimation).replaceState = "persisted";
			return undef();
		});
		op(animProto, "commitStyles", 0, (t, _) -> {
			commitStylesOf(self(t, WebAnimation));
			return undef();
		});

		// CSSAnimation & CSSTransition subclasses
		var cssAnimProto = iface("CSSAnimation", "Animation");
		attr(cssAnimProto, "animationName", t -> self(t, WebAnimation).animationName);

		var cssTransProto = iface("CSSTransition", "Animation");
		attr(cssTransProto, "transitionProperty", t -> self(t, WebAnimation).transitionProperty);

		// 5. Document.prototype.timeline & Document.prototype.getAnimations
		var docProto = proto("Document");
		if (docProto != null) {
			attr(docProto, "timeline", t -> {
				var doc = self(t, Document);
				return stateFor(doc).getTimeline().script;
			});
			op(docProto, "getAnimations", 0, (t, _) -> {
				var doc = self(t, Document);
				return array(getAnimationsForRoot(doc, doc));
			});
		}

		// 6. ShadowRoot.prototype.getAnimations
		function installShadow(sr:JsObject) {
			op(sr, "getAnimations", 0, (t, _) -> {
				var root = self(t, ShadowRoot);
				var doc = root.ownerDocument;
				if (doc == null) return array([]);
				return array(getAnimationsForRoot(doc, root));
			});
		}
		var srProto = Bind.protos.get("ShadowRoot");
		if (srProto != null) {
			installShadow(srProto);
		} else {
			var prevHook = Shadows.onShadowRootProto;
			Shadows.onShadowRootProto = sr -> {
				if (prevHook != null) prevHook(sr);
				installShadow(sr);
			};
		}

		// 7. Element.prototype.animate & Element.prototype.getAnimations
		var elProto = proto("Element");
		if (elProto != null) {
			op(elProto, "animate", 1, (t, a) -> {
				var targetEl = self(t, Element);
				var kfs = processKeyframes(a[0]);
				var timing = new EffectTiming();
				var composite = "replace";
				var iterComposite = "replace";
				var pseudo:Null<String> = null;
				var animId = "";
				var tlArg:Dynamic = undef();
				var opts:Dynamic = arg(a, 1);
				if (!absent(opts) && opts != null) {
					if (Std.isOfType(opts, Float) || Std.isOfType(opts, Int)) {
						var dur = num(opts);
						if (Math.isNaN(dur) || dur < 0) return error("TypeError", "Failed to execute 'animate' on 'Element': duration must be non-negative.");
						timing.duration = dur;
					} else if (isObject(opts)) {
						applyTimingDict(timing, opts, false);
						var cv:Dynamic = get(opts, "composite");
						if (!absent(cv)) {
							var cs = str(cv);
							if (!COMPOSITES.contains(cs)) return error("TypeError", "Invalid composite '" + cs + "'.");
							composite = cs;
						}
						var icv:Dynamic = get(opts, "iterationComposite");
						if (!absent(icv)) {
							var ics = str(icv);
							if (!ITER_COMPOSITES.contains(ics)) return error("TypeError", "Invalid iterationComposite '" + ics + "'.");
							iterComposite = ics;
						}
						var pv:Dynamic = get(opts, "pseudoElement");
						if (!absent(pv) && pv != null) {
							pseudo = parsePseudoElement(str(pv));
						}
						var idv:Dynamic = get(opts, "id");
						if (!absent(idv)) animId = str(idv);
						tlArg = get(opts, "timeline");
					} else {
						var dur = num(opts);
						if (Math.isNaN(dur) || dur < 0) return error("TypeError", "Failed to execute 'animate' on 'Element': duration must be non-negative.");
						timing.duration = dur;
					}
				}
				var ef = new AnimEffect(targetEl, pseudo, timing, kfs);
				ef.composite = composite;
				ef.iterationComposite = iterComposite;
				ef.script = new JsDom(proto("KeyframeEffect"), ef);

				var tl:Null<AnimTimeline>;
				if (absent(tlArg)) {
					var doc = targetEl.ownerDocument ?? Dom.here();
					tl = stateFor(doc).getTimeline();
				} else if (tlArg == null) {
					tl = null;
				} else {
					tl = of(tlArg, AnimTimeline, "AnimationTimeline");
				}
				var anim = new WebAnimation(WebAnimation.KIND_SCRIPT, nextSeq++, ef, tl);
				anim.id = animId;
				var obj = new JsDom(proto("Animation"), anim);
				anim.script = obj;
				anim.initReadyResolved();
				if (!absent(opts) && isObject(opts)) for (k in 0...2) {
					var v:Dynamic = get(opts, k == 0 ? "rangeStart" : "rangeEnd");
					if (!absent(v)) setRange(anim, k, v);
				}
				anim.play(true);
				return obj;
			});

			op(elProto, "getAnimations", 0, (t, a) -> {
				var targetEl = self(t, Element);
				var subtree = false;
				var pseudoFilter:Null<String> = null;
				var hasPseudoFilter = false;
				var opts:Dynamic = arg(a, 0);
				if (!absent(opts) && opts != null && isObject(opts)) {
					var sv:Dynamic = get(opts, "subtree");
					if (!absent(sv)) subtree = bool(sv);
					var pv:Dynamic = get(opts, "pseudoElement");
					if (!absent(pv) && pv != null) {
						pseudoFilter = parsePseudoElement(str(pv));
						hasPseudoFilter = true;
					}
				}
				return array(getAnimationsForElement(targetEl, subtree, hasPseudoFilter, pseudoFilter));
			});
		}
	}

	// ---- Timing & Easing Parsing ----

	static function finiteNum(v:Dynamic, name:String):Float {
		var n = num(v);
		if (!Math.isFinite(n)) throw new DOMException("Failed to convert '" + name + "': value is non-finite.", "TypeError");
		return n;
	}

	// (a time a script gave: milliseconds, a scroll timeline's percents)
	static function timeOf(v:Dynamic, driven:Bool, name:String):Float {
		var u = Units.of(v);
		if (u == null && !driven) return finiteNum(v, name);
		return switch u?.unit {
			case "percent" if (driven): u.value;
			case "number" | "ms" if (!driven): u.value;
			case "s" if (!driven): u.value * 1000;
			case _: throw new DOMException("Invalid " + name + ": " + (driven ? "a percentage is required." : "a time is required."), "TypeError");
		}
	}

	static final RELATIVE = ~/[0-9.](r?(em|ex|ch|cap|ic|lh)|[sld]?v(w|h|i|b|min|max)|cq[a-z]+)\b/i;

	// (a declaration's one value as el computes it, no font's or viewport's units in it; null: not valid)
	static function computedTerms(el:Null<Element>, property:String, text:String):Null<Array<CssTerm>>
		return RELATIVE.match(text) ? null : computed(el, property, text);

	public static function computed(el:Null<Element>, property:String, text:String):Null<Array<CssTerm>> {
		var ds = text.indexOf(";") >= 0 ? [] : CssSheet.attribute(property + ":" + text);
		if (ds.length != 1 || ds[0].important) return null;
		return switch ds[0].value {
			case Terms(t) if (el == null || el.ownerDocument == null || ensureStylesHook == null): t;
			case Terms(_):
				var styles = ensureStylesHook(el.ownerDocument);
				styles.cascaded([CssStyles.candidate(ds[0], Author, false, CssStyles.UNLAYERED, 0, 0)], styles.computed(el), null, false, false, el).terms(CssProperties.of(property));
			case _: null;
		}
	}

	// (a timeline's source: a subject's the one around it now)
	static function scroller(t:Timeline):Null<Element> {
		var el = t.subject, doc = el?.ownerDocument;
		if (doc == null || ensureStylesHook == null) return t.source;
		return Timelines.nearest(el, false, t.axis, ensureStylesHook(doc).computed.bind(_, null));
	}

	static function lost(subject:Null<Element>):Bool
		return subject != null && (!subject.isConnected || ensureStylesHook != null && isDisplayNoneOrHiddenPseudo(subject, null, ensureStylesHook(subject.ownerDocument)));

	static function insetOf(v:Dynamic):String
		return Units.text(v) ?? str(v);

	// (rangeStart's and rangeEnd's values: CSS text, a numeric value, {rangeName, offset})
	static function rangeText(v:Dynamic):String {
		var text = Units.text(v);
		if (text != null || !isObject(v)) return text ?? str(v);
		var name:Dynamic = get(v, "rangeName"), offset:Dynamic = get(v, "offset");
		return (absent(name) || name == null ? "" : str(name) + " ") + (absent(offset) ? "" : Units.text(offset) ?? "none");
	}

	static function setRange(a:WebAnimation, k:Int, v:Dynamic) {
		var text = rangeText(v), terms = computedTerms(a.effect?.target, k == 0 ? "animation-range-start" : "animation-range-end", text);
		if (terms == null || CssText.layers(terms).length != 1) throw new DOMException("Invalid animation range '" + text + "'.", "TypeError");
		if (terms.length == 1 && terms[0].match(Keyword("normal"))) terms = [];
		if (k == 0) a.rangeStart = terms else a.rangeEnd = terms;
	}

	static function rangeToJs(terms:Array<CssTerm>, edge:Int):JsObject {
		var o = new JsObject(Builtins.ObjectProto), name:Dynamic = null, offset:CssTerm = Percentage(edge * 100);
		for (t in terms) switch t {
			case Keyword(k): name = k;
			case _: offset = t;
		}
		o.setOwn("rangeName", name, 0);
		o.setOwn("offset", Units.term(offset), 0);
		return o;
	}

	static function parsePseudoElement(raw:String):Null<String> {
		if (raw == "") {
			throw new DOMException("Failed to set pseudoElement: '' is not a valid pseudo-element selector.", "SyntaxError");
		}
		// Normalize legacy single-colon pseudo-elements
		var s = raw;
		var low = Css.lower(s);
		if (low == ":before" || low == ":after" || low == ":first-line" || low == ":first-letter") return ":" + low;
		if (!s.startsWith("::")) {
			throw new DOMException("Failed to set pseudoElement: '" + raw + "' is not a valid pseudo-element selector.", "SyntaxError");
		}
		if (PSEUDO_SIMPLE.contains(low)) return low;
		var paren = s.indexOf("(");
		if (paren > 2 && s.endsWith(")")) {
			var fn = Css.lower(s.substr(0, paren));
			var argStr = s.substr(paren + 1, s.length - paren - 2);
			if (argStr.length > 0 && (fn == "::part" || fn == "::view-transition-group" || fn == "::view-transition-image-pair"
				|| fn == "::view-transition-old" || fn == "::view-transition-new" || fn == "::highlight")) {
				return fn + "(" + argStr + ")";
			}
		} else if (low == "::view-transition") {
			return low;
		}
		throw new DOMException("Failed to set pseudoElement: '" + raw + "' is not a valid pseudo-element selector.", "SyntaxError");
	}

	static function parseEasing(raw:String):Eased {
		// Reject semicolons / trailing junk that could inject extra declarations
		if (raw.indexOf(";") >= 0 || raw.indexOf("{") >= 0 || raw.indexOf("}") >= 0)
			throw new DOMException("Invalid easing '" + raw + "'.", "TypeError");
		var decls = CssSheet.attribute("animation-timing-function:" + raw);
		if (decls.length != 1 || decls[0].important)
			throw new DOMException("Invalid easing '" + raw + "'.", "TypeError");
		var terms:Null<Array<CssTerm>> = switch decls[0].value {
			case Terms(ts): ts;
			case _: null;
		};
		if (terms == null || terms.length == 0)
			throw new DOMException("Invalid easing '" + raw + "'.", "TypeError");
		var layers = CssText.layers(terms);
		if (layers.length != 1)
			throw new DOMException("Invalid easing '" + raw + "'.", "TypeError");
		var item = layers[0];
		switch item {
			case [Func("cubic-bezier", args)]:
				var ns:Array<Float> = [];
				for (a in args) switch a {
					case Number(v, _): ns.push(v);
					case _:
				}
				if (ns.length != 4 || ns[0] < 0 || ns[0] > 1 || ns[2] < 0 || ns[2] > 1)
					throw new DOMException("Invalid cubic-bezier easing '" + raw + "'.", "TypeError");
			case [Func("steps", args)]:
				var cnt:Null<Float> = null;
				var pos = "end";
				for (a in args) switch a {
					case Number(v, isInt):
						if (!isInt && v != Math.floor(v)) throw new DOMException("Invalid steps easing '" + raw + "'.", "TypeError");
						cnt = v;
					case Keyword(k): pos = k;
					case _:
				}
				if (cnt == null || cnt < 1 || (pos == "jump-none" && cnt < 2))
					throw new DOMException("Invalid steps easing '" + raw + "'.", "TypeError");
			case _:
		}
		var canonical = serializeEasing(item);
		return {str: canonical, easing: CssEasing.of(item)};
	}

	static function serializeEasing(item:Array<CssTerm>):String {
		return switch item {
			case [Keyword("step-start")]: "steps(1, start)";
			case [Keyword("step-end")]: "steps(1)";
			case [Keyword(k)]: k;
			case [Func("steps", args)]:
				var n = 1;
				var pos = "end";
				for (a in args) switch a {
					case Number(v, _): n = Std.int(v);
					case Keyword(k): pos = k;
					case _:
				}
				if (pos == "end" || pos == "jump-end") 'steps($n)'
				else if (pos == "start" || pos == "jump-start") 'steps($n, start)'
				else 'steps($n, $pos)';
			case _: CssText.join(item, CssText.term);
		};
	}

	// Returns bitmask of updated fields (for CSS timing override tracking)
	static function applyTimingDict(t:EffectTiming, obj:Dynamic, isUpdate:Bool, driven = false):Int {
		if (!isObject(obj)) return 0;
		var mask = 0;

		var delayV:Dynamic = get(obj, "delay");
		var newDelay = t.delay;
		if (!absent(delayV)) {
			newDelay = finiteNum(delayV, "delay");
			mask |= 1;
		}

		var endDelayV:Dynamic = get(obj, "endDelay");
		var newEndDelay = t.endDelay;
		if (!absent(endDelayV)) {
			newEndDelay = finiteNum(endDelayV, "endDelay");
			mask |= 2;
		}

		var fillV:Dynamic = get(obj, "fill");
		var newFill = t.fill;
		if (!absent(fillV)) {
			var fs = str(fillV);
			if (!FILL_MODES.contains(fs)) throw new DOMException("Invalid fill mode '" + fs + "'.", "TypeError");
			newFill = fs;
			mask |= 4;
		}

		var isV:Dynamic = get(obj, "iterationStart");
		var newIterStart = t.iterationStart;
		if (!absent(isV)) {
			var n = finiteNum(isV, "iterationStart");
			if (n < 0.0) throw new DOMException("iterationStart must be non-negative.", "TypeError");
			newIterStart = n;
			mask |= 8;
		}

		var itV:Dynamic = get(obj, "iterations");
		var newIters = t.iterations;
		if (!absent(itV)) {
			var n = num(itV);
			if (Math.isNaN(n) || n < 0.0) throw new DOMException("iterations must be non-negative.", "TypeError");
			if (driven && !Math.isFinite(n)) throw new DOMException("iterations must be finite on a scroll timeline.", "TypeError");
			newIters = n;
			mask |= 16;
		}

		var durV:Dynamic = get(obj, "duration");
		var newDur = t.duration;
		if (!absent(durV)) {
			if (Std.isOfType(durV, String)) {
				var ds:String = cast durV;
				if (ds == "auto") {
					newDur = -1.0;
				} else {
					throw new DOMException("Failed to set duration: '" + ds + "' is not 'auto' or a non-negative number.", "TypeError");
				}
			} else {
				var n = num(durV);
				if (Math.isNaN(n) || n < 0.0) throw new DOMException("duration must be non-negative or 'auto'.", "TypeError");
				newDur = n;
			}
			mask |= 32;
		}

		var dirV:Dynamic = get(obj, "direction");
		var newDir = t.direction;
		if (!absent(dirV)) {
			var ds = str(dirV);
			if (!DIRECTIONS.contains(ds)) throw new DOMException("Invalid direction '" + ds + "'.", "TypeError");
			newDir = ds;
			mask |= 64;
		}

		var easV:Dynamic = get(obj, "easing");
		var newEasStr = t.easingStr;
		var newEas = t.easing;
		if (!absent(easV)) {
			var parsed = parseEasing(str(easV));
			newEasStr = parsed.str;
			newEas = parsed.easing;
			mask |= 128;
		}

		// Commit atomically (so throwing on a later field leaves timing unchanged!)
		t.delay = newDelay;
		t.endDelay = newEndDelay;
		t.fill = newFill;
		t.iterationStart = newIterStart;
		t.iterations = newIters;
		t.duration = newDur;
		t.direction = newDir;
		t.easingStr = newEasStr;
		t.easing = newEas;
		return mask;
	}

	static function timingToJs(t:EffectTiming):JsObject {
		var o = new JsObject(Builtins.ObjectProto);
		o.setOwn("delay", t.delay, 0);
		o.setOwn("endDelay", t.endDelay, 0);
		o.setOwn("fill", t.fill, 0);
		o.setOwn("iterationStart", t.iterationStart, 0);
		o.setOwn("iterations", t.iterations, 0);
		o.setOwn("duration", t.duration < 0 ? ("auto" : Dynamic) : (t.duration : Dynamic), 0);
		o.setOwn("direction", t.direction, 0);
		o.setOwn("easing", t.easingStr, 0);
		return o;
	}

	static function computedTimingToJs(ef:AnimEffect):JsObject {
		var ct = ef.computeTiming(), o = new JsObject(Builtins.ObjectProto);
		function time(v:Null<Float>):Dynamic
			return ef.animation != null ? ef.animation.seen(v) : v == null ? null : (v : Dynamic);
		o.setOwn("startTime", time(0), 0);
		o.setOwn("delay", ef.timing.delay, 0);
		o.setOwn("endDelay", ef.timing.endDelay, 0);
		o.setOwn("fill", ct.fill, 0);
		o.setOwn("iterationStart", ct.iterationStart, 0);
		o.setOwn("iterations", ct.iterations, 0);
		o.setOwn("duration", time(ct.duration), 0);
		o.setOwn("direction", ct.direction, 0);
		o.setOwn("easing", ct.easing, 0);
		o.setOwn("endTime", time(ct.endTime), 0);
		o.setOwn("activeDuration", time(ct.activeDuration), 0);
		o.setOwn("localTime", time(ct.localTime), 0);
		o.setOwn("progress", ct.progress == null ? null : (ct.progress : Dynamic), 0);
		o.setOwn("currentIteration", ct.currentIteration == null ? null : (ct.currentIteration : Dynamic), 0);
		return o;
	}

	// ---- Keyframe Processing (Web Animations 1 §5.3.2) ----

	static function jsPropToCss(jsName:String):Null<String> {
		if (jsName == "offset" || jsName == "easing" || jsName == "composite") return null;
		if (jsName == "cssFloat") return "float";
		if (jsName == "cssOffset") return "offset";
		if (jsName == "float") return null;
		if (jsName.startsWith("--")) return jsName;
		if (jsName.indexOf("-") >= 0) return null;
		var buf = new StringBuf();
		for (i in 0...jsName.length) {
			var c = jsName.fastCodeAt(i);
			if (c >= 65 && c <= 90) {
				buf.addChar('-'.code);
				buf.addChar(c + 32);
			} else {
				buf.addChar(c);
			}
		}
		return buf.toString();
	}

	static function cssPropToJs(cssName:String):String {
		if (cssName == "float") return "cssFloat";
		if (cssName == "offset") return "cssOffset";
		if (cssName.startsWith("--")) return cssName;
		return Styles.camel(cssName);
	}

	static function isSupportedAnimatableCssProp(cssName:String):Bool {
		if (cssName.startsWith("--")) return true;
		if (cssName == "all" || cssName == "animation" || cssName.startsWith("animation-")
			|| cssName == "transition" || cssName.startsWith("transition-")) return false;
		if (cssName.startsWith("-helder-")) return false;
		var p = CssProperties.of(cssName);
		if (p != null) return CssProperties.animation(p) != 2;
		if (CssShorthands.isShorthand(cssName)) return true;
		var d = CssGrammars.property(cssName);
		if (d != null && d.alias != null) return isSupportedAnimatableCssProp(d.alias);
		return false;
	}

	static inline function ownEnumerableKeys(obj:Dynamic):Array<String> {
		return keys(obj);
	}

	static function validateKeyframeDecl(cssName:String, rawVal:String):Null<String> {
		if (!isSupportedAnimatableCssProp(cssName)) return null;
		if (cssName.startsWith("--")) {
			// Custom property: reject !important
			var ds = CssInlineStyle.parseList(cssName + ":" + rawVal);
			if (ds.length == 0 || ds[0].important) return null;
			return ds[0].value;
		}
		var ds = CssInlineStyle.parseList(cssName + ":" + rawVal);
		if (ds.length == 0) return null;
		for (d in ds) if (d.important) return null;
		var ser = CssInlineStyle.getFrom(ds, cssName);
		return ser == "" ? null : ser;
	}

	static function processKeyframes(input:Dynamic):Array<ProcessedKeyframe> {
		if (absent(input) || input == null) return [];
		if (!isObject(input)) throw new DOMException("Keyframes argument must be an object or null.", "TypeError");

		var iterFn:Dynamic = get(input, Symbols.iterator);
		var frames:Array<ProcessedKeyframe> = [];

		if (!absent(iterFn) && iterFn != null) {
			if (!isCallable(iterFn)) throw new DOMException("Keyframes Symbol.iterator is not callable.", "TypeError");
			var iter:Dynamic = call0(iterFn, input);
			if (!isObject(iter)) throw new DOMException("Keyframes iterator did not return an object.", "TypeError");
			var nextFn:Dynamic = get(iter, "next");
			if (!isCallable(nextFn)) throw new DOMException("Keyframes iterator.next is not callable.", "TypeError");

			var prevOffset:Null<Float> = null;
			while (true) {
				var step:Dynamic = call0(nextFn, iter);
				if (!isObject(step)) throw new DOMException("Iterator result is not an object.", "TypeError");
				if (bool(get(step, "done"))) break;
				var item:Dynamic = get(step, "value");
				if (absent(item) || item == null) {
					frames.push({offset: null, computedOffset: 0.0, easingStr: "linear", easing: CssEasing.LINEAR, composite: "auto", props: []});
					continue;
				}
				if (!isObject(item)) throw new DOMException("Keyframes must be objects, or null or undefined.", "TypeError");

				var offV:Dynamic = get(item, "offset");
				var off:Null<Float> = null, range = absent(offV) ? null : keyRange(offV);
				if (!absent(offV) && offV != null && range == null) {
					var n = keyOffset(offV);
					if (prevOffset != null && n < prevOffset) throw new DOMException("Keyframes with specified offsets are not sorted.", "TypeError");
					off = n;
					prevOffset = n;
				}

				var easStr = "linear";
				var eas = CssEasing.LINEAR;
				var easV:Dynamic = get(item, "easing");
				if (!absent(easV)) {
					var pe = parseEasing(str(easV));
					easStr = pe.str;
					eas = pe.easing;
				}

				var comp = "auto";
				var compV:Dynamic = get(item, "composite");
				if (!absent(compV)) {
					var cs = str(compV);
					if (!KF_COMPOSITES.contains(cs)) throw new DOMException("Invalid keyframe composite '" + cs + "'.", "TypeError");
					comp = cs;
				}

				var props:Array<KeyframeProp> = [];
				var ks = ownEnumerableKeys(item);
				for (k in ks) {
					var cssName = jsPropToCss(k);
					if (cssName == null || !isSupportedAnimatableCssProp(cssName)) continue;
					var pv:Dynamic = get(item, k);
					if (absent(pv)) continue;
					var ser = validateKeyframeDecl(cssName, str(pv));
					if (ser != null) props.push({jsName: k, cssName: cssName, value: ser});
				}
				frames.push({offset: off, computedOffset: 0.0, easingStr: easStr, easing: eas, composite: comp, props: props, range: range});
			}
		} else {
			// Property-indexed keyframes
			var offsets:Array<Null<Float>> = [], ranges:Array<Null<Array<CssTerm>>> = [];
			var offV:Dynamic = get(input, "offset");
			if (!absent(offV)) for (ov in (Std.isOfType(offV, JsArray) ? [for (i in 0...Std.int((offV : JsArray).length)) get(offV, Std.string(i))] : [offV])) {
				var v:Dynamic = ov, range = absent(v) ? null : keyRange(v);
				ranges.push(range);
				offsets.push(v == null || absent(v) || range != null ? null : keyOffset(v));
			}

			var easings:Array<Eased> = [];
			var easV:Dynamic = get(input, "easing");
			if (!absent(easV)) {
				if (Std.isOfType(easV, JsArray)) {
					var arr:JsArray = cast easV;
					for (i in 0...Std.int(arr.length)) {
						var ev:Dynamic = get(arr, Std.string(i));
						easings.push(parseEasing(str(ev)));
					}
				} else {
					easings.push(parseEasing(str(easV)));
				}
			}
			if (easings.length == 0) easings.push({str: "linear", easing: CssEasing.LINEAR});

			var composites:Array<String> = [];
			var compV:Dynamic = get(input, "composite");
			if (!absent(compV)) {
				if (Std.isOfType(compV, JsArray)) {
					var arr:JsArray = cast compV;
					for (i in 0...Std.int(arr.length)) {
						var cv:Dynamic = get(arr, Std.string(i));
						var cs = str(cv);
						if (!KF_COMPOSITES.contains(cs)) throw new DOMException("Invalid composite '" + cs + "'.", "TypeError");
						composites.push(cs);
					}
				} else {
					var cs = str(compV);
					if (!KF_COMPOSITES.contains(cs)) throw new DOMException("Invalid composite '" + cs + "'.", "TypeError");
					composites.push(cs);
				}
			}
			if (composites.length == 0) composites.push("auto");

			// Collect property value lists
			var ks = ownEnumerableKeys(input);
			ks.sort((a, b) -> a < b ? -1 : a > b ? 1 : 0);
			var rawEntries:Array<RawFrame> = [];

			for (k in ks) {
				var cssName = jsPropToCss(k);
				if (cssName == null || !isSupportedAnimatableCssProp(cssName)) continue;
				var pv:Dynamic = get(input, k);
				if (absent(pv)) continue;
				var vals:Array<String> = [];
				if (Std.isOfType(pv, JsArray)) {
					var arr:JsArray = cast pv;
					for (i in 0...Std.int(arr.length)) {
						var elem:Dynamic = get(arr, Std.string(i));
						vals.push(str(elem));
					}
				} else {
					vals.push(str(pv));
				}
				var n = vals.length;
				if (n == 0) continue;
				for (i in 0...n) {
					var off = n == 1 ? 1.0 : i / (n - 1);
					rawEntries.push({offset: off, jsName: k, cssName: cssName, val: vals[i]});
				}
			}

			// Group entries by exact offset (sorted ascending)
			rawEntries.sort((a, b) -> a.offset < b.offset ? -1 : a.offset > b.offset ? 1 : 0);
			var i = 0;
			var frameIdx = 0;
			while (i < rawEntries.length) {
				var curOff = rawEntries[i].offset;
				var props:Array<KeyframeProp> = [];
				while (i < rawEntries.length && rawEntries[i].offset == curOff) {
					var e = rawEntries[i];
					var ser = validateKeyframeDecl(e.cssName, e.val);
					if (ser != null) props.push({jsName: e.jsName, cssName: e.cssName, value: ser});
					i++;
				}
				var specOff:Null<Float> = frameIdx < offsets.length ? offsets[frameIdx] : null;
				var easItem = easings[frameIdx % easings.length];
				var compItem = composites[frameIdx % composites.length];
				frames.push({offset: specOff, computedOffset: 0.0, easingStr: easItem.str, easing: easItem.easing, composite: compItem, props: props, range: ranges[frameIdx]});
				frameIdx++;
			}

			// Validate specified offsets are loosely sorted
			var prevOff:Null<Float> = null;
			for (f in frames) {
				if (f.offset != null) {
					if (prevOff != null && f.offset < prevOff) throw new DOMException("Keyframes with specified offsets are not sorted.", "TypeError");
					prevOff = f.offset;
				}
			}
		}

		// Compute missing keyframe offsets (Web Animations 1 §5.3.5)
		computeMissingOffsets(frames);
		return frames;
	}

	// (an offset in a timeline's range: "entry 20%", {rangeName, offset}; null: a number, or one as text)
	static function keyRange(v:Dynamic):Null<Array<CssTerm>> {
		var text = v == null || !isObject(v) && !Std.isOfType(v, String) || Units.of(v) != null ? null : rangeText(v);
		if (text == null || Math.isNaN(num(text)) == false || !isObject(v) && PERCENT.match(text)) return null;
		var terms = computedTerms(null, "animation-range-start", text);
		if (terms != null && terms.length == 1 && terms[0].match(Calc(_))) return null;
		return switch terms {
			case [Keyword(name), Percentage(_)] if (name != "normal"): terms;
			case [Keyword(name)] if (name != "normal"): [terms[0], Percentage(0)];
			case _: throw new DOMException("Invalid keyframe offset '" + text + "'.", "TypeError");
		}
	}

	static final PERCENT = ~/^(calc\(.*\)|[-+.0-9e]+%)$/;

	static function keyOffset(v:Dynamic):Float {
		var u = Units.of(v), terms = u == null && !Std.isOfType(v, String) ? null : computedTerms(null, "animation-range-start", u == null ? str(v) : u.toString());
		var n = switch terms {
			case [Percentage(p)]: p / 100;
			case _: finiteNum(v, "offset");
		}
		if (n < 0.0 || n > 1.0) throw new DOMException("Keyframe offset must be between 0 and 1.", "TypeError");
		return n;
	}

	static function computeMissingOffsets(all:Array<ProcessedKeyframe>) {
		var frames = all.filter(f -> f.range == null);
		var n = frames.length;
		if (n == 0) return;
		if (n == 1) {
			frames[0].computedOffset = frames[0].offset != null ? frames[0].offset : 1.0;
			return;
		}
		for (f in frames) {
			f.computedOffset = f.offset != null ? f.offset : Math.NaN;
		}
		if (Math.isNaN(frames[0].computedOffset)) frames[0].computedOffset = 0.0;
		if (Math.isNaN(frames[n - 1].computedOffset)) frames[n - 1].computedOffset = 1.0;

		var i = 0;
		while (i < n) {
			if (!Math.isNaN(frames[i].computedOffset)) {
				i++;
				continue;
			}
			var start = i - 1;
			var end = i;
			while (end < n && Math.isNaN(frames[end].computedOffset)) end++;
			var lo = frames[start].computedOffset;
			var hi = frames[end].computedOffset;
			var span = end - start;
			for (k in (start + 1)...end) {
				frames[k].computedOffset = lo + (hi - lo) * (k - start) / span;
			}
			i = end;
		}
	}

	// (a keyframe's offset on its animation's timeline now; a range's on another than a view timeline: NaN)
	static function offsetOf(ef:AnimEffect, f:ProcessedKeyframe):Float {
		if (f.range == null) return f.computedOffset;
		var a = ef.animation, s = a == null || !a.driven ? null : a.timeline.span();
		return s == null ? Math.NaN : s.share(f.range, s.at(a.rangeStart, 0), s.at(a.rangeEnd, 1));
	}

	static function keyframesToJs(ef:AnimEffect):JsArray {
		var arr:Array<Dynamic> = [];
		var frames = ef.keyframes, a = ef.animation;
		if (a != null && a.kind == WebAnimation.KIND_CSS_ANIM && a.owningElement != null && !a.cssEffectOverridden && ef.cssFrames != null && frames.length > 0) {
			var easing = frames[0];
			frames = [for (f in frames) ({offset: f.offset, computedOffset: f.computedOffset, easingStr: f.easingStr, easing: f.easing, composite: f.composite, props: f.props, range: f.range} : ProcessedKeyframe)];
			for (offset in [0.0, 1.0]) ends(frames, offset, ef.cssFramesBase, easing);
		}
		for (f in frames) {
			var o = new JsObject(Builtins.ObjectProto), at = offsetOf(ef, f);
			for (p in f.props) {
				o.setOwn(p.jsName, p.value, 0);
			}
			o.setOwn("offset", f.range != null ? rangeToJs(f.range, 0) : f.offset == null ? null : (f.offset : Dynamic), 0);
			o.setOwn("computedOffset", Math.isNaN(at) ? null : (at : Dynamic), 0);
			o.setOwn("easing", f.easingStr, 0);
			o.setOwn("composite", f.composite, 0);
			arr.push(o);
		}
		return array(arr);
	}

	// ---- CSS Animations & CSS Transitions Sync ----

	static function isDisplayNoneOrHiddenPseudo(el:Element, pName:Null<String>, styles:CssStyles):Bool {
		var cur:Null<Element> = el;
		while (cur != null) {
			if (styles.computed(cur).text("display") == "none") return true;
			cur = cur.parentElement;
		}
		if (pName != null) {
			var ps = styles.computed(el, pName);
			if (ps.text("display") == "none") return true;
			if (pName == "before" || pName == "after") {
				var c = ps.text("content");
				if (c == "" || c == "none" || c == "normal") return true;
			}
		}
		return false;
	}

	static function normalizePseudoKey(pName:Null<String>):String {
		if (pName == null || pName == "") return "";
		return pName.startsWith("::") ? pName : "::" + pName;
	}

	static function stripPseudoColons(pseudo:Null<String>):Null<String> {
		if (pseudo == null || pseudo == "") return null;
		var s = pseudo;
		while (s.startsWith(":")) s = s.substr(1);
		return s == "" ? null : s;
	}

	// Whether CSS animations and transitions are looked for as a script asks for them alone (getAnimations), not as each
	// frame changes the document: the browser's, whose view runs them (Motions) and sends their events. Looking at every
	// element's style at each change took 250 ms a frame on github.com.
	public static var asked = false;

	public static function syncDoc(doc:Document, styles:CssStyles, walkAll:Bool, ?focusEl:Element, ?focusPseudo:Null<String>, ask = false) {
		if (syncing || asked && !ask) return;
		syncing = true;
		try {
			var st = stateFor(doc);
			var gv = StyleSheetData.globalVersion;
			var dirty = st.lastDocVer != doc.version || st.lastSheetVer != doc.sheetVersion
				|| st.lastGlobalSheetVer != gv || st.lastShadowVer != doc.shadowVersion || st.lastStateVer != doc.stateVersion;

			if (!dirty && !walkAll) {
				if (focusEl == null) {
					syncing = false;
					return;
				}
				var pKeyCheck = normalizePseudoKey(stripPseudoColons(focusPseudo));
				var lmCheck = st.lastStyle.get(focusEl);
				if (lmCheck != null && lmCheck.exists(pKeyCheck)) {
					syncing = false;
					return;
				}
			}

			if (dirty) {
				st.lastDocVer = doc.version;
				st.lastSheetVer = doc.sheetVersion;
				st.lastGlobalSheetVer = gv;
				st.lastShadowVer = doc.shadowVersion;
				st.lastStateVer = doc.stateVersion;
				st.transitionGen++;
			}
			if (walkAll) {
				st.lastWalkVer = doc.version;
			}

			var toSync:Array<Element> = [];
			var seen = new ObjectMap<Element, Bool>();
			inline function addEl(e:Element) {
				if (!seen.exists(e)) {
					seen.set(e, true);
					toSync.push(e);
				}
			}

			// Always check already-tracked elements when dirty or walking
			if (dirty || walkAll) {
				for (e in st.trackedEls) addEl(e);
			}
			if (focusEl != null) {
				// Ensure ancestors of focusEl are synced before focusEl so inherited transitions start on ancestors first
				var anc = focusEl.parentElement;
				while (anc != null) {
					addEl(anc);
					anc = anc.parentElement;
				}
				addEl(focusEl);
			}
			if (walkAll) {
				function walk(n:Node) {
					if (n.nodeType == Node.ELEMENT_NODE) {
						var e:Element = cast n;
						addEl(e);
						if (e.shadowRoot != null) walk(e.shadowRoot);
					}
					var c = n.firstChild;
					while (c != null) {
						walk(c);
						c = c.nextSibling;
					}
				}
				walk(doc);
			}

			// Sort connected elements in tree order so parents sync before children
			toSync.sort((a, b) -> {
				if (!a.isConnected && !b.isConnected) return 0;
				if (!a.isConnected) return -1;
				if (!b.isConnected) return 1;
				return compareTreeOrder(a, b);
			});

			var removedDisconnected = false;
			for (el in toSync) {
				if (!el.isConnected) {
					cancelAllCssFor(st, el);
					st.lastParent.remove(el);
					st.trackedSet.remove(el);
					st.animatedTargets.remove(el);
					removedDisconnected = true;
					continue;
				}
				// Re-parenting cancels existing CSS animations/transitions before syncing under new parent
				if (st.lastParent.exists(el) && st.lastParent.get(el) != el.parentNode) {
					cancelAllCssFor(st, el);
				}
				st.lastParent.set(el, el.parentNode);
				syncElementPseudo(st, styles, el, null);
				// Also check ::before / ::after if requested or already tracked or has pseudo content
				if (focusEl == el && focusPseudo != null) {
					syncElementPseudo(st, styles, el, stripPseudoColons(focusPseudo));
				} else if (walkAll || hasPseudoTracked(st, el)) {
					syncElementPseudo(st, styles, el, "before");
					syncElementPseudo(st, styles, el, "after");
				}
			}
			if (removedDisconnected) {
				var live:Array<Element> = [];
				for (e in st.trackedEls) if (st.trackedSet.exists(e)) live.push(e);
				st.trackedEls.resize(0);
				for (e in live) st.trackedEls.push(e);
			}
		} catch (e:Dynamic) {
			syncing = false;
			throw e;
		}
		syncing = false;
	}

	static function hasPseudoTracked(st:AnimDocState, el:Element):Bool {
		var am = st.cssAnims.get(el);
		if (am != null && (am.exists("::before") || am.exists("::after"))) return true;
		var tm = st.cssTrans.get(el);
		if (tm != null && (tm.exists("::before") || tm.exists("::after"))) return true;
		var lm = st.lastStyle.get(el);
		if (lm != null && (lm.exists("::before") || lm.exists("::after"))) return true;
		return false;
	}

	static function cancelAllCssFor(st:AnimDocState, el:Element) {
		var am = st.cssAnims.get(el);
		if (am != null) {
			for (list in am) for (a in list) {
				a.cancel();
				a.owningElement = null;
				st.all.remove(a);
			}
			st.cssAnims.remove(el);
		}
		var tm = st.cssTrans.get(el);
		if (tm != null) {
			for (list in tm) for (a in list) {
				a.cancel();
				a.owningElement = null;
				st.all.remove(a);
			}
			st.cssTrans.remove(el);
		}
		st.lastStyle.remove(el);
	}

	static function cancelCssForPseudo(st:AnimDocState, el:Element, pKey:String) {
		var am = st.cssAnims.get(el);
		if (am != null) {
			var list = am.get(pKey);
			if (list != null) {
				for (a in list) {
					a.cancel();
					a.owningElement = null;
					st.all.remove(a);
				}
				am.remove(pKey);
			}
		}
		var tm = st.cssTrans.get(el);
		if (tm != null) {
			var list = tm.get(pKey);
			if (list != null) {
				for (a in list) {
					a.cancel();
					a.owningElement = null;
					st.all.remove(a);
				}
				tm.remove(pKey);
			}
		}
		var lm = st.lastStyle.get(el);
		if (lm != null) lm.remove(pKey);
	}

	static function hasAllowDiscreteDisplayTransition(st:AnimDocState, el:Element, pKey:String, before:Null<CssStyle>, after:CssStyle):Bool {
		// Check if already running a display transition keeping it visible
		var tm = st.cssTrans.get(el);
		if (tm != null) {
			var list = tm.get(pKey);
			if (list != null) {
				for (a in list) if (a.transPropId == (cast Display : Int) && a.playState() != "idle" && a.playState() != "finished") return true;
			}
		}
		if (before == null) return false;
		if (before.text("display") == "none" || after.text("display") != "none") return false;
		for (s in CssTransition.starts(before, after)) {
			if (s.property == Display) return true;
		}
		return false;
	}

	static function hasAnimatedAncestor(st:AnimDocState, el:Element):Bool {
		if (st.all.length == 0) return false;
		var cur = el.parentElement;
		while (cur != null) {
			if (st.animatedTargets.exists(cur)) return true;
			cur = cur.parentElement;
		}
		return false;
	}

	static function computedWithAnimatedAncestors(st:AnimDocState, styles:CssStyles, el:Element, pName:Null<String>):CssStyle {
		if (!hasAnimatedAncestor(st, el)) return styles.computed(el, pName);
		var p = el.parentElement;
		if (p == null) return styles.computed(el, pName);
		var pBase = computedWithAnimatedAncestors(st, styles, p, null);
		var pAnim = sampleStyleForElement(st, styles, p, "", pBase, true);
		if (pAnim == styles.computed(p, null)) return styles.computed(el, pName);
		return pName == null ? styles.computedUnder(el, pAnim) : styles.style(el, pName, pAnim, false, true);
	}

	static function syncElementPseudo(st:AnimDocState, styles:CssStyles, el:Element, pName:Null<String>) {
		var pKey = normalizePseudoKey(pName);
		var pNorm:Null<String> = pKey == "" ? null : pKey;

		var am = st.cssAnims.get(el);
		var tm = st.cssTrans.get(el);
		var lm = st.lastStyle.get(el);
		var existingAnims = am != null ? am.get(pKey) : null;
		var existingTrans = tm != null ? tm.get(pKey) : null;
		var before = lm != null ? lm.get(pKey) : null;

		var after = computedWithAnimatedAncestors(st, styles, el, pName);

		// Check if hidden via display:none (allowing allow-discrete transitions on display itself!)
		var ancHidden = false;
		var cur = el.parentElement;
		while (cur != null) {
			if (styles.computed(cur).text("display") == "none") {
				// Unless ancestor itself has a running display transition
				if (!hasAllowDiscreteDisplayTransition(st, cur, "", null, styles.computed(cur))) {
					ancHidden = true;
					break;
				}
			}
			cur = cur.parentElement;
		}
		var selfHidden = after.text("display") == "none";
		if (!selfHidden && pName != null && (pName == "before" || pName == "after")) {
			var c = after.text("content");
			if (c == "" || c == "none" || c == "normal") selfHidden = true;
		}
		if (ancHidden || (selfHidden && !hasAllowDiscreteDisplayTransition(st, el, pKey, before, after))) {
			cancelCssForPseudo(st, el, pKey);
			return;
		}

		var animNames = after.terms(AnimationName);
		var hasAnimProp = !(animNames.length == 1 && animNames[0].match(Keyword("none")));
		var transProp = after.terms(TransitionProperty);
		var hasTransProp = !(transProp.length == 1 && transProp[0].match(Keyword("none")));

		// 1. Sync CSS Animations
		if (hasAnimProp || (existingAnims != null && existingAnims.length > 0)) {
			syncCssAnimations(st, styles, el, pKey, pNorm, after, existingAnims);
		}

		// 2. Sync CSS Transitions
		if (before != null && before != after) {
			syncCssTransitions(st, styles, el, pKey, pNorm, before, after, existingTrans);
		} else if (existingTrans != null && existingTrans.length > 0) {
			// Check if any running transition finished or lost its transition-property
			syncCssTransitions(st, styles, el, pKey, pNorm, before ?? after, after, existingTrans);
		}

		// Record before-change style for future transitions (for elements that have been observed or have transition/animation)
		if (pName == null || hasAnimProp || hasTransProp || before != null) {
			st.track(el);
			if (lm == null) {
				lm = new Map();
				st.lastStyle.set(el, lm);
			}
			lm.set(pKey, after);
		}
	}

	static function buildCssKeyframes(styles:CssStyles, el:Element, name:String, base:CssStyle):Null<{frames:Array<ProcessedKeyframe>, raw:CssAnimationFrames}> {
		var raw = styles.keyframed(el, name, base);
		if (raw == null) return null;
		styles.current();
		var rule = styles.keyframes.get(name);
		var kfList:Array<ProcessedKeyframe> = [];
		if (rule != null) {
			var rtl = base.keyword(Direction) == "rtl";
			var stops:Array<Stop> = [];
			var n = 0;
			for (f in rule.frames) for (k in 0...f.offsets.length) stops.push({offset: f.offsets[k], range: f.ranges == null ? null : f.ranges[k], order: n++, declarations: f.declarations});
			stops.sort((a, b) -> (a.range == null) != (b.range == null) ? (a.range == null ? -1 : 1) : a.range != null ? a.order - b.order : a.offset < b.offset ? -1 : a.offset > b.offset ? 1 : a.order - b.order);

			var i = 0;
			while (i < stops.length) {
				var curOff = stops[i].offset, range = stops[i].range;
				var decls:Array<CssDeclared> = [];
				while (i < stops.length && stops[i].offset == curOff && stops[i].range == range) {
					for (d in stops[i].declarations) decls.push(d);
					i++;
				}
				var j = 0;
				var s = styles.cascaded([for (d in decls) CssStyles.candidate(d, Author, false, CssStyles.UNLAYERED, 0, j++)], base, null, false, false, el);
				var easStr = "linear";
				var eas = CssEasing.LINEAR;
				var hasTiming = false, composite = "auto";
				var props:Array<KeyframeProp> = [];
				var seenP = new Map<String, Int>();
				for (d in decls) {
					if (d.id < 0) continue;
					var p = CssProperties.physical(cast d.id, rtl);
					if (p == AnimationTimingFunction) {
						var layers = CssText.layers(s.terms(p));
						if (layers.length > 0) {
							easStr = serializeEasing(layers[0]);
							eas = CssEasing.of(layers[0]);
							hasTiming = true;
						}
						continue;
					}
					if (p == AnimationComposition) composite = s.keyword(p);
					if (CssProperties.animation(p) == 2) continue;
					var cssName = CssProperties.name(p);
					var jsName = cssPropToJs(cssName);
					var val = CssText.join(CssTransition.resolved(s, p), CssText.term);
					var idx = seenP.get(cssName);
					if (idx != null) props[idx] = {jsName: jsName, cssName: cssName, value: val}
					else {
						seenP.set(cssName, props.length);
						props.push({jsName: jsName, cssName: cssName, value: val});
					}
				}
				if (props.length > 0) {
					kfList.push({
						offset: curOff,
						computedOffset: curOff,
						range: range == null ? null : [Keyword(range), Percentage(curOff * 100)],
						easingStr: hasTiming ? easStr : "",
						easing: hasTiming ? eas : CssEasing.LINEAR,
						composite: composite,
						props: props
					});
				}
			}
		}
		return {frames: kfList, raw: raw};
	}

	// (CSS Animations 2 §4.2: the properties a 0% or 100% keyframe leaves out at their own values, in it, or in one of
	// its own)
	static function ends(frames:Array<ProcessedKeyframe>, offset:Float, base:CssStyle, easing:ProcessedKeyframe) {
		var at = Lambda.find(frames, f -> f.range == null && f.offset == offset && (f.composite == "auto" || f.composite == "replace")), missing = new Map<String, KeyframeProp>();
		for (f in frames) for (p in f.props) if (!missing.exists(p.cssName) && !Lambda.exists(frames, x -> x.range == null && x.offset == offset && Lambda.exists(x.props, q -> q.cssName == p.cssName)))
			missing.set(p.cssName, {jsName: p.jsName, cssName: p.cssName, value: base.text(p.cssName)});
		var props = [for (p in missing) p];
		if (props.length == 0) return;
		if (at != null) at.props = at.props.concat(props);
		else {
			var made:ProcessedKeyframe = {offset: offset, computedOffset: offset, easingStr: easing.easingStr, easing: easing.easing, composite: "replace", props: props};
			if (offset == 0) frames.unshift(made) else frames.push(made);
		}
	}

	// (a style's timeline: one another animation has where it is the same, so that they share its object; none: null)
	static function timelineOf(st:AnimDocState, styles:CssStyles, el:Element, pseudo:Bool, tm:CssAnimationTiming):Null<AnimTimeline> {
		if (tm.timeline == null) return st.getTimeline();
		if (tm.timeline[0].match(Keyword("none"))) return null;
		// (no such name: one that never scrolls, so that what it follows later takes it up)
		var on = Timelines.find(el, pseudo, tm.timeline, styles.computed.bind(_, null)) ?? ({source: null, axis: "block", given: false} : Timeline);
		for (a in st.all) {
			var tl = Std.downcast(a.timeline, ScrollDriven);
			if (tl != null && a.kind == WebAnimation.KIND_CSS_ANIM && tl.on.is(on)) return tl;
		}
		var tl = new ScrollDriven(st.doc, on);
		tl.script = new JsDom(proto(on.subject == null ? "ScrollTimeline" : "ViewTimeline"), tl);
		return tl;
	}

	// (a style's range where a script set none)
	static function ranged(a:WebAnimation, tm:CssAnimationTiming) {
		inline function terms(t:Array<CssTerm>):Array<CssTerm>
			return t.length == 1 && t[0].match(Keyword("normal")) ? [] : t;
		if (a.cssRangeOverridden & 1 == 0) a.rangeStart = terms(tm.start);
		if (a.cssRangeOverridden & 2 == 0) a.rangeEnd = terms(tm.end);
	}

	static function makeCssAnimation(st:AnimDocState, styles:CssStyles, el:Element, pNorm:Null<String>, tm:CssAnimationTiming, after:CssStyle, built:{frames:Array<ProcessedKeyframe>, raw:CssAnimationFrames}, idx:Int):WebAnimation {
		var rawEasings = CssText.layers(after.terms(AnimationTimingFunction));
		var easStr = serializeEasing(rawEasings.length > 0 ? rawEasings[idx % rawEasings.length] : [Keyword("ease")]);
		var et = new EffectTiming();
		et.duration = tm.auto ? -1 : tm.duration * 1000.0;
		et.delay = tm.delay * 1000.0;
		et.iterations = tm.iterations;
		et.direction = tm.direction;
		et.fill = tm.fill;
		et.easingStr = "linear"; // CSS animations apply animation-timing-function per keyframe!
		et.easing = CssEasing.LINEAR;

		// Apply default keyframe easing from animation-timing-function to keyframes without their own
		var kfs = built.frames;
		for (f in kfs) {
			if (f.easingStr == "") {
				f.easingStr = easStr;
				f.easing = tm.easing;
			}
		}

		var ef = new AnimEffect(el, pNorm, et, kfs);
		ef.cssFrames = built.raw;
		ef.cssFramesBase = after;
		ef.composite = tm.composite;
		ef.script = new JsDom(proto("KeyframeEffect"), ef);

		var anim = new WebAnimation(WebAnimation.KIND_CSS_ANIM, nextSeq++, ef, timelineOf(st, styles, el, pNorm != null, tm));
		ranged(anim, tm);
		anim.animationName = tm.name;
		anim.owningElement = el;
		anim.owningPseudo = pNorm;
		anim.cssOrder = idx;
		anim.script = new JsDom(proto("CSSAnimation"), anim);
		anim.initReadyResolved();

		return anim;
	}

	static function syncCssAnimations(st:AnimDocState, styles:CssStyles, el:Element, pKey:String, pNorm:Null<String>, after:CssStyle, existing:Null<Array<WebAnimation>>) {
		var timings = CssAnimation.of(after);
		var rawEasings = CssText.layers(after.terms(AnimationTimingFunction));
		var was = existing != null ? existing.copy() : [];
		// Match from the end so prepending a duplicate animation-name preserves the earlier existing animation
		var matched:Array<Null<WebAnimation>> = [for (_ in 0...timings.length) null];
		var idx = timings.length - 1;
		while (idx >= 0) {
			var nm = timings[idx].name;
			var k = was.length - 1;
			while (k >= 0) {
				if (was[k].animationName == nm) {
					matched[idx] = was.splice(k, 1)[0];
					break;
				}
				k--;
			}
			idx--;
		}
		var nextList:Array<WebAnimation> = [];

		for (idx in 0...timings.length) {
			var tm = timings[idx];
			var built = buildCssKeyframes(styles, el, tm.name, after);
			if (built == null) {
				if (matched[idx] != null) was.push(matched[idx]);
				continue;
			}
			var found = matched[idx];

			var easTerms = rawEasings.length > 0 ? rawEasings[idx % rawEasings.length] : [Keyword("ease")];
			var easStr = serializeEasing(easTerms);

			if (found == null) {
				var anim = makeCssAnimation(st, styles, el, pNorm, tm, after, built, idx);
				if (tm.paused) {
					if (!anim.driven) anim.holdTime = 0.0;
					anim.pause();
				} else {
					anim.play(true);
				}
				// (where the scroll is at once)
				if (anim.driven) anim.runPendingTask(0);
				anim.checkCssEvents(false);
				nextList.push(anim);
			} else {
				found.cssOrder = idx;
				ranged(found, tm);
				if (!found.cssTimelineOverridden) found.setTimeline(timelineOf(st, styles, el, pNorm != null, tm));
				found.align();
				if (!found.cssEffectOverridden && found.effect != null) {
					var et = found.effect.timing;
					var mask = found.cssTimingMask;
					if ((mask & 32) == 0) et.duration = tm.auto ? -1 : tm.duration * 1000.0;
					if ((mask & 1) == 0) et.delay = tm.delay * 1000.0;
					if ((mask & 16) == 0) et.iterations = tm.iterations;
					if ((mask & 64) == 0) et.direction = tm.direction;
					if ((mask & 4) == 0) et.fill = tm.fill;
					if (!found.cssCompositeOverridden) found.effect.composite = tm.composite;
					if (!found.cssKeyframesOverridden) {
						var kfs = built.frames;
						for (f in kfs) {
							if (f.easingStr == "") {
								f.easingStr = easStr;
								f.easing = tm.easing;
							}
						}
						found.effect.keyframes = kfs;
						found.effect.cssFrames = built.raw;
						found.effect.cssFramesBase = after;
					}
				}
				if (!found.cssPlayStateOverridden) {
					var ps = found.playState();
					if (tm.paused && ps != "paused" && found.pendingTask != WebAnimation.PENDING_PAUSE) {
						found.pause();
					} else if (!tm.paused && (ps == "paused" || found.pendingTask == WebAnimation.PENDING_PAUSE)) {
						found.play(found.driven);
					}
				}
				if (found.driven) found.runPendingTask(0);
				found.updateFinishedState(false, false);
				found.checkCssEvents(false);
				nextList.push(found);
			}
		}

		// Disown & cancel animations no longer in animation-name
		for (old in was) {
			old.cancel();
			old.owningElement = null;
			st.all.remove(old);
		}

		var am = st.cssAnims.get(el);
		if (nextList.length > 0) {
			st.track(el);
			if (am == null) {
				am = new Map();
				st.cssAnims.set(el, am);
			}
			am.set(pKey, nextList);
		} else if (am != null) {
			am.remove(pKey);
		}
	}

	static function isInTransitionProperty(style:CssStyle, propId:Int):Bool {
		var names = style.terms(TransitionProperty);
		if (names.length == 1 && names[0].match(Keyword("none"))) return false;
		var prop:CssProperty = cast propId;
		for (layer in CssText.layers(names)) {
			var name = switch layer {
				case [Keyword(k)] | [Ident(k)]: k;
				case _: null;
			};
			if (name == null || name == "none") continue;
			if (name == "all") return true;
			var p = CssProperties.of(name);
			if (p != null && (cast p : Int) == propId) return true;
			if (CssShorthands.isShorthand(name)) {
				for (l in CssShorthands.longhands(name)) {
					var q = CssProperties.of(l);
					if (q != null && (cast q : Int) == propId) return true;
				}
			}
		}
		return false;
	}

	static function ancestorIsTransitioning(st:AnimDocState, el:Element, prop:CssProperty, before:CssStyle, after:CssStyle):Bool {
		var pid:Int = cast prop;
		var fsId:Int = cast FontSize;
		var cur = el.parentElement;
		while (cur != null) {
			var tm = st.cssTrans.get(cur);
			if (tm != null) {
				var list = tm.get("");
				if (list != null) {
					for (a in list) {
						if (a.playState() == "idle") continue;
						if (a.transPropId == pid) return true;
						if (a.transPropId == fsId && !termsEqual(before.terms(FontSize), after.terms(FontSize))) return true;
					}
				}
			}
			cur = cur.parentElement;
		}
		return false;
	}

	static function syncCssTransitions(st:AnimDocState, styles:CssStyles, el:Element, pKey:String, pNorm:Null<String>, before:CssStyle, after:CssStyle, existing:Null<Array<WebAnimation>>) {
		// Compute before-change style = before + currently running animations/transitions
		var beforeChange = sampleStyleForElement(st, styles, el, pKey, before, true);
		// Compute after-change style = after + currently running CSS animations (without transitions)
		var afterChange = sampleStyleForElement(st, styles, el, pKey, after, false);

		var starts = CssTransition.starts(beforeChange, afterChange);
		var was = existing != null ? existing.copy() : [];
		var nextList:Array<WebAnimation> = [];

		// Map property id -> CssTransitionStart
		var startByProp = new Map<Int, CssTransitionStart>();
		for (s in starts) startByProp.set(s.property, s);

		// 1. Reconcile existing running transitions
		for (old in was) {
			var p:CssProperty = cast old.transPropId;
			var afterVal = CssTransition.resolved(afterChange, p);
			var stillInList = isInTransitionProperty(afterChange, old.transPropId);
			var stillSameTarget = old.transEndVal != null && termsEqual(old.transEndVal, afterVal);

			if (stillInList && stillSameTarget && !startByProp.exists(old.transPropId)) {
				// Keep existing transition unless it finished and was removed
				if (old.playState() != "idle") {
					nextList.push(old);
					continue;
				}
			}

			var newStart = startByProp.get(old.transPropId);
			if (stillInList && stillSameTarget) {
				// Target didn't change: keep old transition, drop duplicate start
				startByProp.remove(old.transPropId);
				if (old.playState() != "idle") nextList.push(old);
				continue;
			}

			// Target changed or transition-property removed
			var wasRunning = old.playState() != "idle" && old.playState() != "finished";
			var oldRevStart = old.transRevAdjustedStart;
			var oldRevFactor = old.transRevShortening;
			var oldProgress:Null<Float> = old.effect != null ? old.effect.computeTiming().progress : null;

			if (wasRunning) {
				old.cancel();
			}
			old.owningElement = null;
			st.all.remove(old);

			// If a new transition is starting for this same property, apply reversing rule if returning to old start value
			if (newStart != null && oldRevStart != null && termsEqual(afterVal, oldRevStart)) {
				var pVal = oldProgress != null ? oldProgress : 0.0;
				var revFactor = Math.min(Math.max(Math.abs(pVal * oldRevFactor + (1.0 - oldRevFactor)), 0.0), 1.0);
				if (revFactor == 0.0) revFactor = 1.0;
				var adjDur = newStart.duration * revFactor;
				var adjDelay = newStart.delay < 0 ? newStart.delay * revFactor : newStart.delay;
				var tr = makeCssTransition(st, el, pNorm, newStart, afterChange, adjDur, adjDelay, old.transEndVal, revFactor);
				nextList.push(tr);
				startByProp.remove(old.transPropId);
			}
		}

		// 2. Start brand new transitions (skipping properties changing solely due to an ancestor transition)
		for (s in starts) {
			if (!startByProp.exists(s.property)) continue;
			if (ancestorIsTransitioning(st, el, s.property, beforeChange, afterChange)) continue;
			var tr = makeCssTransition(st, el, pNorm, s, afterChange, s.duration, s.delay, s.from, 1.0);
			nextList.push(tr);
		}

		var tm = st.cssTrans.get(el);
		if (nextList.length > 0) {
			st.track(el);
			if (tm == null) {
				tm = new Map();
				st.cssTrans.set(el, tm);
			}
			tm.set(pKey, nextList);
		} else if (tm != null) {
			tm.remove(pKey);
		}
	}

	static function makeCssTransition(st:AnimDocState, el:Element, pNorm:Null<String>, s:CssTransitionStart, afterStyle:CssStyle, durSec:Float, delaySec:Float, revAdjustedStart:Null<Array<CssTerm>>, revFactor:Float):WebAnimation {
		var propName = CssProperties.name(s.property);
		var jsName = cssPropToJs(propName);
		var fromStr = CssText.join(s.from, CssText.term);
		var toStr = CssText.join(s.to, CssText.term);

		// Determine canonical easing string for this property
		var easTerms = CssText.layers(afterStyle.terms(TransitionTimingFunction));
		var easStr = easTerms.length > 0 ? serializeEasing(easTerms[0]) : "ease";

		var et = new EffectTiming();
		et.duration = durSec * 1000.0;
		et.delay = delaySec * 1000.0;
		et.fill = "backwards";
		et.iterations = 1.0;
		et.direction = "normal";
		et.easingStr = easStr;
		et.easing = s.easing;

		var kfs:Array<ProcessedKeyframe> = [
			{offset: 0.0, computedOffset: 0.0, easingStr: "linear", easing: CssEasing.LINEAR, composite: "auto", props: [{jsName: jsName, cssName: propName, value: fromStr}]},
			{offset: 1.0, computedOffset: 1.0, easingStr: "linear", easing: CssEasing.LINEAR, composite: "auto", props: [{jsName: jsName, cssName: propName, value: toStr}]}
		];

		var ef = new AnimEffect(el, pNorm, et, kfs);
		ef.script = new JsDom(proto("KeyframeEffect"), ef);

		var anim = new WebAnimation(WebAnimation.KIND_CSS_TRANS, nextSeq++, ef, st.getTimeline());
		anim.transitionProperty = propName;
		anim.owningElement = el;
		anim.owningPseudo = pNorm;
		anim.transitionGen = st.transitionGen;
		anim.transPropId = s.property;
		anim.transStartVal = s.from;
		anim.transEndVal = s.to;
		anim.transRevAdjustedStart = revAdjustedStart;
		anim.transRevShortening = revFactor;
		anim.transDiscrete = s.discrete;
		anim.transDurationSec = durSec;
		anim.transDelaySec = delaySec;
		anim.script = new JsDom(proto("CSSTransition"), anim);
		anim.initReadyResolved();
		anim.play(true);
		anim.checkCssEvents(false);
		return anim;
	}

	static inline function termsEqual(a:Array<CssTerm>, b:Array<CssTerm>):Bool {
		return a == b || CssIntern.key(a) == CssIntern.key(b);
	}

	// ---- Sampling & Computed Style Application ----

	static function hasActiveScriptAnimation(doc:Document, el:Element, pseudo:Null<String>):Bool {
		var st:Null<AnimDocState> = cast doc.animations;
		if (st == null || st.all.length == 0) return false;
		var pKey = normalizePseudoKey(stripPseudoColons(pseudo));
		for (a in st.all) {
			if (a.kind != WebAnimation.KIND_SCRIPT || a.replaceState == "removed") continue;
			if (a.effect == null || a.effect.target != el) continue;
			if ((a.effect.pseudoElement ?? "") != pKey) continue;
			if (a.playState() != "idle" && a.effect.computeTiming().progress != null) return true;
		}
		return false;
	}

	// Hook called by Styles.hx HeadlessLayout.computed()
	static function applyToStyle(doc:Document, styles:CssStyles, el:Element, pName:Null<String>, base:CssStyle):CssStyle {
		var pKey = normalizePseudoKey(pName);
		if (live(doc)) {
			if (doc.animations == null) return base;
			var values = sample(stateFor(doc), styles, el, pKey, base, a -> a.kind == WebAnimation.KIND_SCRIPT);
			return values == null ? base : base.with(values);
		}
		syncDoc(doc, styles, false, el, pName);
		var st = stateFor(doc);
		var effectiveBase = hasAnimatedAncestor(st, el) ? computedWithAnimatedAncestors(st, styles, el, pName) : base;
		return sampleStyleForElement(st, styles, el, pKey, effectiveBase, true);
	}

	static function sampleStyleForElement(st:AnimDocState, styles:CssStyles, el:Element, pKey:String, base:CssStyle, includeTransitions:Bool):CssStyle {
		var values = sample(st, styles, el, pKey, base, a -> includeTransitions || a.kind != WebAnimation.KIND_CSS_TRANS);
		return values == null ? base : base.with(values);
	}

	// (the values the animations of el that counts takes give it, over base; null: none in effect)
	static function sample(st:AnimDocState, styles:CssStyles, el:Element, pKey:String, base:CssStyle, counts:WebAnimation->Bool):Null<Map<Int, Array<CssTerm>>> {
		// Gather all active animations targeting (el, pKey)
		var anims:Array<WebAnimation> = [];
		for (a in st.all) {
			if (a.replaceState == "removed") continue;
			if (a.effect == null || a.effect.target != el) continue;
			var ap = a.effect.pseudoElement ?? "";
			if (ap != pKey) continue;
			if (!counts(a)) continue;
			if (a.playState() == "idle") continue;
			var ct = a.effect.computeTiming();
			if (ct.progress == null) continue;
			anims.push(a);
		}
		if (anims.length == 0) return null;

		// Sort in cascade application order: CSS Animations -> Script Animations -> CSS Transitions
		// (Wait: CSS Transitions override CSS Animations & normal styles; Script Animations override CSS Animations)
		anims.sort((a, b) -> {
			var oa = cascadePriority(a);
			var ob = cascadePriority(b);
			if (oa != ob) return oa - ob;
			return compareCompositeOrder(a, b);
		});

		var values = new Map<Int, Array<CssTerm>>();
		var currentBase = base;
		for (a in anims) {
			var ct = a.effect.computeTiming();
			if (ct.progress == null) continue;
			var p:Float = ct.progress;
			if (a.kind == WebAnimation.KIND_CSS_TRANS && !a.cssKeyframesOverridden && a.transPropId >= 0 && a.transStartVal != null && a.transEndVal != null) {
				var prop:CssProperty = cast a.transPropId;
				var val = a.transDiscrete
					? CssInterpolate.discrete(prop, a.transStartVal, a.transEndVal, p)
					: (CssInterpolate.values(prop, a.transStartVal, a.transEndVal, p) ?? CssInterpolate.discrete(prop, a.transStartVal, a.transEndVal, p));
				values.set(a.transPropId, val);
			} else if (a.kind == WebAnimation.KIND_CSS_ANIM && !a.cssKeyframesOverridden && a.effect.cssFrames != null) {
				var raw = a.effect.cssFrames, s = a.driven ? a.timeline.span() : null;
				if (Lambda.exists(a.effect.keyframes, f -> f.range != null)) raw = Timelines.resolve(raw, s, s == null ? 0 : s.at(a.rangeStart, 0), s == null ? 0 : s.at(a.rangeEnd, 1));
				// Note: CSS animation timing function was applied per-keyframe in keyframes, or use CssAnimation.apply with LINEAR if effect easing is linear
				var defaultEas = a.effect.keyframes.length > 0 ? a.effect.keyframes[0].easing : CssEasing.LINEAR;
				CssAnimation.apply(raw, currentBase, p, defaultEas, values, a.effect.composite);
			} else {
				applyKeyframeEffect(styles, el, currentBase, a.effect, p, values);
			}
		}

		if (!values.keys().hasNext()) return null;
		// Clamp final composited opacity to [0, 1] after all additive/accumulative layers have combined
		var opVal = values.get(cast Opacity);
		if (opVal != null) {
			switch opVal {
				case [Number(v, _)]:
					var clamped = Math.min(1.0, Math.max(0.0, v));
					values.set(cast Opacity, [Number(clamped, false)]);
				case _:
			}
		}
		return values;
	}

	static inline function cascadePriority(a:WebAnimation):Int {
		return switch a.kind {
			case WebAnimation.KIND_CSS_ANIM: 0;
			case WebAnimation.KIND_SCRIPT: 1;
			case WebAnimation.KIND_CSS_TRANS: 2;
			case _: 1;
		};
	}

	// (each keyframe's properties as longhands, computed over base)
	static function longhands(styles:CssStyles, el:Element, base:CssStyle, ef:AnimEffect):Map<Int, Array<ComputedFrame>> {
		var rtl = base.keyword(Direction) == "rtl";
		var byProp = new Map<Int, Array<ComputedFrame>>();
		for (kf in ef.keyframes) {
			var offset = offsetOf(ef, kf);
			if (kf.props.length == 0 || Math.isNaN(offset)) continue;
			var cssBuf = new StringBuf();
			var rawOpacity:Null<Float> = null;
			for (pr in kf.props) {
				if (pr.cssName == "opacity") rawOpacity = parseRawOpacity(pr.value);
				cssBuf.add(pr.cssName);
				cssBuf.add(":");
				cssBuf.add(pr.value);
				cssBuf.add(";");
			}
			var decls = CssSheet.attribute(cssBuf.toString());
			if (decls.length == 0) continue;
			var j = 0;
			var computedStyle = styles.cascaded([for (d in decls) CssStyles.candidate(d, Author, false, CssStyles.UNLAYERED, 0, j++)], base, null, false, false, el);
			var effComp = kf.composite == "auto" ? ef.composite : kf.composite;
			var seen = new Map<Int, Bool>();
			for (d in decls) {
				if (d.id < 0) continue;
				var p = CssProperties.physical(cast d.id, rtl);
				if (seen.exists(p)) continue;
				seen.set(p, true);
				var list = byProp.get(p);
				if (list == null) {
					list = [];
					byProp.set(p, list);
				}
				var resolved = (p == Opacity && rawOpacity != null) ? [Number(rawOpacity, false)] : CssTransition.resolved(computedStyle, p);
				var entry:ComputedFrame = {offset: offset, value: resolved, easing: kf.easing, composite: effComp};
				var k = list.length;
				while (k > 0 && list[k - 1].offset > offset) k--;
				if (k > 0 && list[k - 1].offset == offset) list[k - 1] = entry else list.insert(k, entry);
			}
		}
		return byProp;
	}

	static function applyKeyframeEffect(styles:CssStyles, el:Element, base:CssStyle, ef:AnimEffect, progress:Float, values:Map<Int, Array<CssTerm>>) {
		if (ef.keyframes.length == 0) return;
		if (Lambda.exists(ef.keyframes, f -> f.range != null)) ef.longhands = null;
		if (ef.longhands == null || ef.over != base || ef.from != ef.keyframes) {
			ef.longhands = longhands(styles, el, base, ef);
			ef.over = base;
			ef.from = ef.keyframes;
		}
		for (id => list in ef.longhands) {
			var p:CssProperty = cast id;
			var underlying = values.exists(id) ? values.get(id) : CssTransition.resolved(base, p);

			// Composite each keyframe value against underlying if "add" or "accumulate"
			function composedVal(item:ComputedFrame):Array<CssTerm> {
				if (item.composite == "add" || item.composite == "accumulate") {
					return CssAdd.values(p, underlying, item.value, item.composite == "accumulate");
				}
				return item.value;
			}

			var first = list[0], last = list[list.length - 1];
			var fromOff:Float, toOff:Float;
			var fromVal:Array<CssTerm>, toVal:Array<CssTerm>;
			var eas = CssEasing.LINEAR;

			if (progress < first.offset) {
				if (first.offset > 0.0) {
					fromOff = 0.0;
					fromVal = underlying;
					toOff = first.offset;
					toVal = composedVal(first);
				} else if (list.length >= 2) {
					fromOff = list[0].offset;
					fromVal = composedVal(list[0]);
					toOff = list[1].offset;
					toVal = composedVal(list[1]);
					eas = list[0].easing;
				} else {
					values.set(id, composedVal(first));
					continue;
				}
			} else if (progress > last.offset) {
				if (last.offset < 1.0) {
					fromOff = last.offset;
					fromVal = composedVal(last);
					toOff = 1.0;
					toVal = underlying;
					eas = last.easing;
				} else if (list.length >= 2) {
					fromOff = list[list.length - 2].offset;
					fromVal = composedVal(list[list.length - 2]);
					toOff = last.offset;
					toVal = composedVal(last);
					eas = list[list.length - 2].easing;
				} else {
					values.set(id, composedVal(last));
					continue;
				}
			} else {
				var k = 0;
				while (k < list.length - 1 && list[k + 1].offset <= progress) k++;
				if (list[k].offset == progress) {
					values.set(id, composedVal(list[k]));
					continue;
				}
				fromOff = list[k].offset;
				fromVal = composedVal(list[k]);
				eas = list[k].easing;
				if (k + 1 < list.length) {
					toOff = list[k + 1].offset;
					toVal = composedVal(list[k + 1]);
				} else {
					values.set(id, fromVal);
					continue;
				}
			}

			var span = toOff - fromOff;
			var local = span <= 0.0 ? 1.0 : (progress - fromOff) / span;
			var eased = eas.at(local);
			var interp = if (p == Opacity) {
				switch [fromVal, toVal] {
					case [[Number(u, _)], [Number(v, _)]]: [Number(u + (v - u) * eased, false)];
					case _: CssInterpolate.values(p, fromVal, toVal, eased) ?? CssInterpolate.discrete(p, fromVal, toVal, eased);
				}
			} else {
				CssInterpolate.values(p, fromVal, toVal, eased) ?? CssInterpolate.discrete(p, fromVal, toVal, eased);
			};
			values.set(id, interp);
		}
	}

	static function parseRawOpacity(s:String):Null<Float> {
		var t = s.trim();
		if (t.endsWith("%")) {
			var n = Std.parseFloat(t.substr(0, t.length - 1));
			return Math.isNaN(n) ? null : n / 100.0;
		}
		var n = Std.parseFloat(t);
		return Math.isNaN(n) ? null : n;
	}

	// ---- commitStyles() ----

	static function commitStylesOf(anim:WebAnimation) {
		var ef = anim.effect;
		if (ef == null || ef.target == null || ef.pseudoElement != null) {
			throw new DOMException("Failed to execute 'commitStyles' on 'Animation': Target element is not rendered.", "InvalidStateError");
		}
		var el = ef.target;
		var doc = el.ownerDocument;
		if (doc == null || !el.isConnected || ensureStylesHook == null) {
			throw new DOMException("Failed to execute 'commitStyles' on 'Animation': Target element is not rendered.", "InvalidStateError");
		}
		var styles = ensureStylesHook(doc);
		if (isDisplayNoneOrHiddenPseudo(el, null, styles)) {
			throw new DOMException("Failed to execute 'commitStyles' on 'Animation': Target element is not rendered.", "InvalidStateError");
		}
		if (Styles.block == null) return;
		var base = styles.computed(el);
		var animated = sampleStyleForElement(stateFor(doc), styles, el, "", base, true);
		var seen = new Map<String, Bool>();
		for (kf in ef.keyframes) {
			for (pr in kf.props) {
				if (seen.exists(pr.cssName)) continue;
				seen.set(pr.cssName, true);
				var val = animated.text(pr.cssName);
				if (val != "") Styles.block.set(el, pr.cssName, val, "");
			}
		}
	}

	// ---- getAnimations() & Composite Ordering (Web Animations 1 §5.4 / CSS Animations 2 / CSS Transitions 2) ----

	static function getAnimationsForRoot(doc:Document, root:Node):Array<Dynamic> {
		if (live(doc)) follow(doc);
		else if (ensureStylesHook != null) syncDoc(doc, ensureStylesHook(doc), true, null, null, true);
		var st = stateFor(doc);
		var list:Array<WebAnimation> = [];
		for (a in st.all) {
			if (!a.isRelevant()) continue;
			if (a.replaceState == "removed") continue;
			if (a.effect == null || a.effect.target == null) continue;
			var target = a.effect.target;
			if (!target.isConnected) continue;
			if (root == doc) {
				// Document.getAnimations() includes animations on elements in the document's tree (not inside shadow roots unless root is shadowRoot)
				if (target.getRootNode() != doc) continue;
			} else {
				if (target.getRootNode() != root) continue;
			}
			list.push(a);
		}
		list.sort(compareCompositeOrder);
		return [for (a in list) a.script];
	}

	static function getAnimationsForElement(el:Element, subtree:Bool, hasPseudoFilter:Bool, pseudoFilter:Null<String>):Array<Dynamic> {
		var doc = el.ownerDocument;
		if (doc == null) return [];
		if (live(doc)) follow(doc);
		else if (ensureStylesHook != null) syncDoc(doc, ensureStylesHook(doc), subtree, el, pseudoFilter, true);
		var st = stateFor(doc);
		var list:Array<WebAnimation> = [];
		for (a in st.all) {
			if (!a.isRelevant()) continue;
			if (a.replaceState == "removed") continue;
			if (a.effect == null || a.effect.target == null) continue;
			var target = a.effect.target;
			var ap = a.effect.pseudoElement;
			if (hasPseudoFilter) {
				if (target != el || ap != pseudoFilter) continue;
			} else if (subtree) {
				if (target != el && !el.contains(target)) continue;
			} else {
				if (target != el || ap != null) continue;
			}
			list.push(a);
		}
		list.sort(compareCompositeOrder);
		return [for (a in list) a.script];
	}

	// Web Animations 1 §5.4 + CSS Transitions 2 + CSS Animations 2 composite order:
	// 1. Owned CSSTransition (tree order -> pseudo order -> transitionGen -> transitionProperty lexicographic)
	// 2. Owned CSSAnimation (tree order -> pseudo order -> animation-name list order)
	// 3. Script Animations & disowned CSS animations (creation sequence order)
	static function compareCompositeOrder(a:WebAnimation, b:WebAnimation):Int {
		if (a == b) return 0;
		var ga = compositeGroup(a);
		var gb = compositeGroup(b);
		if (ga != gb) return ga - gb;

		if (ga == 0 || ga == 1) {
			// Both owned CSSTransition or both owned CSSAnimation
			var ea = a.owningElement;
			var eb = b.owningElement;
			if (ea != eb && ea != null && eb != null) {
				var cmp = compareTreeOrder(ea, eb);
				if (cmp != 0) return cmp;
			}
			var pa = pseudoRank(a.owningPseudo);
			var pb = pseudoRank(b.owningPseudo);
			if (pa != pb) return pa - pb;
			if (ga == 0) {
				if (a.transitionGen != b.transitionGen) return a.transitionGen - b.transitionGen;
				return a.transitionProperty < b.transitionProperty ? -1 : a.transitionProperty > b.transitionProperty ? 1 : a.seqNum - b.seqNum;
			} else {
				if (a.cssOrder != b.cssOrder) return a.cssOrder - b.cssOrder;
				return a.seqNum - b.seqNum;
			}
		}
		return a.seqNum - b.seqNum;
	}

	static function compositeGroup(a:WebAnimation):Int {
		if (a.owningElement != null) {
			if (a.kind == WebAnimation.KIND_CSS_TRANS) return 0;
			if (a.kind == WebAnimation.KIND_CSS_ANIM) return 1;
		}
		return 2;
	}

	static function pseudoRank(p:Null<String>):Int {
		return switch p {
			case null | "": 0;
			case "::marker": 1;
			case "::before": 2;
			case "::after": 3;
			case _: 4;
		};
	}

	static function compareTreeOrder(a:Node, b:Node):Int {
		if (a == b) return 0;
		var pos = a.compareDocumentPosition(b);
		if ((pos & Node.DOCUMENT_POSITION_FOLLOWING) != 0) return -1;
		if ((pos & Node.DOCUMENT_POSITION_PRECEDING) != 0) return 1;
		return 0;
	}
}

@:structInit private class Stop {
	public var offset:Float;
	public var range:Null<String>;
	public var order:Int;
	public var declarations:Array<CssDeclared>;
}

@:structInit private class Queued {
	public var target:EventTarget;
	public var event:Event;
	public var anim:WebAnimation;
	public var at:Float;
	public var order:Int;
}

@:structInit private class Eased {
	public var str:String;
	public var easing:CssEasing;
}

@:structInit private class RawFrame {
	public var offset:Float;
	public var jsName:String;
	public var cssName:String;
	public var val:String;
}
