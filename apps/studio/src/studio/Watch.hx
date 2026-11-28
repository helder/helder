package studio;

import helder.gfx.Color;
import helder.ui.*;
import studio.Theme;
import helder.view.*;
import helder.view.Flow.*;
import helder.view.graph.Graph.*;
import helder.view.graph.Read;
import helder.ui.controls.WindowButtons;
import helder.ui.controls.WindowButtons.WindowControls;
import studio.Theme.c;

// The studio's shell (not --classic): a header (the window's buttons, the
// project's tab, its dot the working agent's colour, pulsing while it
// works; Play), then the chat (Chat) left of the canvas (Board, watched:
// panned, zoomed, a frame aimed at and played, nothing edited), a file's
// code over the canvas' left part (CodePanel). A blank sheet (nothing on
// the canvas, nothing asked yet) is the dots and one prompt in the middle;
// the first prompt moves it into the chat (matched: it flies there) as the
// column slides in.
@:renderer(helder.ui.view.NodeRenderer)
class Watch implements Markup {
	public static function view(studio:Studio):View
		return <view tag="watch" position="absolute" inset={0} background={c("ground")} color={c("ink")} fontFamily={Theme.UI} fontSize={Theme.BODY}>
			{header(studio)}
			<view flexDirection="row" flexGrow={1} minHeight={0}>
				<Show when={!blank(studio) && studio.talk.open()}>{Chat.view(studio)}</Show>
				<view tag="canvas" flexGrow={1} minWidth={0}>
					<view position="absolute" inset={0}>{Board.view(studio)}</view>
					<Show when={!studio.classic && !blank(studio) && studio.waiting()}>{blocks(studio)}</Show>
					{CodePanel.view(studio)}
					<Show when={blank(studio)}>
						<view tag="blank" position="absolute" inset={0} alignItems="center" justifyContent="center" pointerEvents="none">
							<view width={Theme.BLANK} maxWidth="90%" margin="-40 0 0 0" pointerEvents="auto">{Chat.input(studio, true)}</view>
						</view>
					</Show>
					<Show when={studio.playing() != null}>
						<view tag="player-card" position="absolute" inset={0} background={c("ground")} transition="fade scale(0.98)" motion="snappy">
							<view flexGrow={1} minHeight={0} instant>{Play.view(studio)}</view>
						</view>
					</Show>
				</view>
			</view>
		</view>;

	// (the first frames' places, held: frame-sized blocks shimmering, no
	// caption, until the agent's first change makes them; then they fade as
	// the frames rise into place)
	static inline var BLOCK_W = 210;
	static inline var BLOCK_H = 300;

	static function blocks(studio:Studio):View {
		studio.marks.hold();
		return <view tag="queued" position="absolute" inset={0} flexDirection="row" alignItems="center" justifyContent="center" columnGap={24} pointerEvents="none"
			transition="fade">
			<For each={[0, 1, 2]}>{(k:Read<Int>) ->
				<view tag={"queued-" + k()} width={BLOCK_W} height={BLOCK_H} borderRadius={Theme.CARD} overflow="hidden" flexShrink={0} background={c("skeleton")}>
					<For each={[for (j in 0...STRIPES) j]}>{(j:Read<Int>) ->
						<view position="absolute" top={0} bottom={0} width={SWEEP / STRIPES + 1} left={sweep(studio) + j() * SWEEP / STRIPES}
							background={c("shimmer")} opacity={1 - Math.abs((j() + 0.5) / STRIPES * 2 - 1)}/>
					}</For>
				</view>
			}</For>
		</view>;
	}

	// (the shimmer: a band SWEEP wide, the queued frames' 1.6 s sweep, of solid
	// stripes rising to #25252b and back, so that the blocks' corners clip it)
	static inline var SWEEP = 260;
	static inline var STRIPES = 26;

	static function sweep(studio:Studio):Float
		return ((studio.marks.time() / 1.6) % 1) * (BLOCK_W + SWEEP) - SWEEP;

	// a blank sheet: nothing on the canvas, nothing asked yet
	public static function blank(studio:Studio):Bool
		return studio.talk.turns().length == 0 && (studio.layout.screens().length == 0 || studio.starter);

	static function header(studio:Studio):View
		return <view tag="header" dragRegion height={Theme.HEADER} flexShrink={0} flexDirection="row" alignItems="center" columnGap={8}
			padding={'0 ${WindowButtons.side() == "end" ? 0 : 12} 0 12'} borderWidth="0 0 1 0" borderColor={c("hair")}>
			<Show when={WindowButtons.side() == "start"}><WindowControls/></Show>
			<view tag="tab" flexDirection="row" alignItems="center" columnGap={8} height={28} padding="0 12" borderRadius={7} background={c("tab")}>
				<view tag="tab-dot" width={6} height={6} borderRadius={3} background={Color.parse(dot(studio))} ref={(n:Node) -> pulse(n, () -> busy(studio))}
					outline={studio.talk.questions() > 0 ? {width: 1.5, offset: 1.5, color: Color.parse(dot(studio))} : null}/>
				<text fontSize={Theme.CHAT_SIZE} lineClamp={1}>{studio.project?.name ?? "helder studio"}</text>
			</view>
			<view flexGrow={1}/>
			<Show when={playable(studio)}>{play(studio)}</Show>
			<Show when={WindowButtons.side() == "end"}><WindowControls side="end"/></Show>
		</view>;

	// (a frame to play: not on the blank sheet, nor while the first frames' places are held)
	static function playable(studio:Studio):Bool
		return studio.layout.screens().length > 0 && !blank(studio) && !studio.waiting();

	// Play app: the app from its start (Studio.play), whatever is selected, in
	// a window of its own (a frame's own moment: its bar's Play from here):
	// "Starting…" at once (its build's last line beside it), "Stop" while it
	// (or a Play from here) runs, Play app again when it closes; what failed
	// beside it (a click: its file at the line), until the next Play or its ×
	static function play(studio:Studio):View
		return <view flexDirection="row" alignItems="center" columnGap={8} minWidth={0} flexShrink={1}>
			<Show when={studio.launched() != null && (studio.launched().state != "running" || shown(studio) != "")}>{launchNote(studio)}</Show>
			<Show when={studio.shared() != null}>{shareNote(studio)}</Show>
			<button tag="share" aria-label="Share" flexDirection="row" alignItems="center" height={28} padding="0 12" borderRadius={8} flexShrink={0}
				background={c("tab")} color={c("ink")} cursor="pointer" onPress={() -> studio.share()}>
				<text fontSize={12} fontWeight={Theme.MEDIUM}>{switch studio.shared()?.state {
					case "sharing": "Sharing…";
					case "live": "Stop live";
					case _: "Share";
				}}</text>
			</button>
			<button tag="play" aria-label={playLabel(studio)} flexDirection="row" alignItems="center" columnGap={6} height={28} padding="0 12" borderRadius={8}
				flexShrink={0} background={c("ink")} color={c("ground")} cursor="pointer" onPress={() -> pressed(studio)}>
				<image src={playLabel(studio) == "Play app" ? Icons.play : Icons.element} width={Theme.ICON_XS} height={Theme.ICON_XS}/>
				<text fontSize={12} fontWeight={Theme.MEDIUM}>{playLabel(studio)}</text>
			</button>
		</view>;

	static function playLabel(studio:Studio):String {
		if (studio.playing() != null) return "Stop";
		return switch studio.launched()?.state {
			case "starting": "Starting…";
			case "running": "Stop";
			case _: "Play app";
		}
	}

	static function pressed(studio:Studio) {
		var l = studio.launched.peek();
		if (studio.playing.peek() != null) studio.stopPlay() else if (l != null && l.state != "failed") studio.stopWindow() else studio.play();
	}

	// (running: what it plays, "Playing: Dusk sweep", or a switch waiting for a build; "": nothing to say)
	static function shown(studio:Studio):String {
		var l = studio.launched();
		if (l == null) return "";
		return l.playing != null ? "Playing: " + l.playing : StringTools.startsWith(l.note, "Playing: ") ? l.note : "";
	}

	// (beside Share: its build's line, dim; the link once there (a click opens it); what failed, red)
	static function shareNote(studio:Studio):View {
		var failed = () -> studio.shared()?.state == "failed", url = () -> studio.shared()?.url;
		return <button tag="share-note" flexDirection="row" alignItems="center" columnGap={6} height={24} padding="0 10" borderRadius={12} flexShrink={1} minWidth={0}
			maxWidth={360} background={failed() ? c("error-soft") : null} cursor={url() == null ? "default" : "pointer"}
			onPress={() -> if (url() != null) helder.os.Links.show(url(), false)}>
			<text fontSize={Theme.SMALL} lineClamp={1} textWrap="nowrap" textOverflow="ellipsis" flexShrink={1} minWidth={0}
				color={failed() ? c("error") : url() != null ? c("ink") : c("fg3")} textDecoration={url() != null ? 1 : 0}>{url() == null ? studio.shared()?.note ?? "" : (studio.shared()?.state == "live" ? "Live: " : "Shared: ") + url()}</text>
		</button>;
	}

	// (beside Play: its build on its way, dim; what failed, red, its place a link)
	static function launchNote(studio:Studio):View {
		var failed = () -> studio.launched()?.state == "failed";
		return <view tag="launch-note" flexDirection="row" alignItems="center" columnGap={6} height={24} padding="0 4 0 10" borderRadius={12} flexShrink={1}
			minWidth={0} maxWidth={420} background={failed() ? c("error-soft") : null}>
			<Show when={failed()}><view width={6} height={6} borderRadius={3} flexShrink={0} background={c("error")}/></Show>
			<button tag="launch-at" flexDirection="row" columnGap={6} flexShrink={1} minWidth={0} cursor={studio.launched()?.at == null ? "default" : "pointer"}
				onPress={() -> {
					var at = studio.launched.peek()?.at;
					if (at != null) studio.follow(at);
				}}>
				<Show when={failed()}><text fontSize={Theme.SMALL} fontWeight={Theme.MEDIUM} color={c("error")} flexShrink={0}>Play failed</text></Show>
				<Show when={studio.launched()?.at != null}>
					<text fontSize={Theme.SMALL} color={c("error")} textDecoration={1} flexShrink={0}>{studio.launched()?.at}</text>
				</Show>
				<text tag="launch-text" fontSize={Theme.SMALL} lineClamp={1} textWrap="nowrap" textOverflow="ellipsis" flexShrink={1} minWidth={0}
					color={failed() ? c("error") : c("fg3")}>{studio.launched()?.state == "running" ? shown(studio) : studio.launched()?.note ?? ""}</text>
			</button>
			<Show when={failed()}>
				<button tag="launch-close" aria-label="Dismiss" width={18} height={18} alignItems="center" justifyContent="center" flexShrink={0}
					cursor="pointer" onPress={() -> studio.stopWindow()}>
					<image src={Icons.close} width={Theme.ICON_XS} height={Theme.ICON_XS} color={c("error")}/>
				</button>
			</Show>
		</view>;
	}

	// (an agent works: the prompt's turn runs, or one over MCP says it does;
	// a question for the user holds the dot still, ringed)
	static function busy(studio:Studio):Bool
		return studio.talk.questions() == 0 && (Chat.working(studio) || Lambda.exists(studio.presence.peers(), p -> p.working));

	// (the tab's dot: the working agent's colour, the prompt's agent's when none works)
	static function dot(studio:Studio):String {
		if (studio.talk.waits()) return Chat.waiter(studio).colour;
		if (Chat.working(studio)) return studio.agentColour();
		var p = Lambda.find(studio.presence.peers(), p -> p.working);
		return p != null ? p.colour : studio.agentColour();
	}

	// a node's opacity breathing while on() (1.4 s), still otherwise
	public static function pulse(n:Node, on:Void->Bool) {
		var running = false;
		effect(() -> on(), (yes:Bool) -> {
			if (!yes || running) return;
			running = true;
			Clock.addFor(n, now -> {
				var still = !on();
				n.style = n.style.with({opacity: still ? 1 : 0.35 + 0.65 * (0.5 - 0.5 * Math.cos(now / 1.4 * Math.PI * 2))});
				if (still) running = false;
				return !still;
			});
		});
	}
}
