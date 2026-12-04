package helder.web.devtools;

import haxe.Json;
import helder.web.async.http.Http;

// The HTTP side of a devtools endpoint, as Chrome's --remote-debugging-port
// has it: /json/version (the browser's WebSocket), /json/list (each
// target's), and the WebSockets' paths: /devtools/browser/<id> and
// /devtools/page/<id>. What `helder dev` relays (helder.tools.cli.Devtools)
// and a program serves itself (DevtoolsServer) answer alike.
class Endpoints {
	public static inline var BROWSER = "/devtools/browser/helder";

	// /json/version, /json/list (or /json): null for another path
	public static function answer(req:Request, product:String, targets:Array<Dynamic>):Null<Response> {
		var host = req.header("host") ?? "127.0.0.1";
		var path = req.path.length > 1 && StringTools.endsWith(req.path, "/") ? req.path.substr(0, req.path.length - 1) : req.path;
		return switch path {
			case "/json/version":
				json({
					"Browser": "helder/" + product,
					"Protocol-Version": helder.core.dev.Agent.PROTOCOL,
					"User-Agent": "Mozilla/5.0 (helder) " + product,
					"V8-Version": "",
					"WebKit-Version": "",
					"webSocketDebuggerUrl": 'ws://$host$BROWSER'
				});
			case "/json" | "/json/list":
				json([for (t in targets) {
					description: "",
					devtoolsFrontendUrl: '/devtools/inspector.html?ws=$host/devtools/page/${t.targetId}',
					id: t.targetId,
					title: t.title,
					type: t.type,
					url: t.url,
					webSocketDebuggerUrl: 'ws://$host/devtools/page/${t.targetId}'
				}]);
			case "/json/protocol":
				Response.text("{}", 200, "application/json; charset=UTF-8");
			case "/" | "/devtools/inspector.html":
				Response.text(inspectorHtml(host, targets), 200, "text/html; charset=UTF-8");
			case _: null;
		}
	}

	// a WebSocket's path: the browser's (target null) or a target's id; null: none of ours
	public static function socket(path:String):Null<{target:Null<String>}> {
		if (StringTools.startsWith(path, "/devtools/browser")) return {target: null};
		if (StringTools.startsWith(path, "/devtools/page/")) return {target: path.substr("/devtools/page/".length)};
		return null;
	}

	static function json(v:Dynamic):Response
		return Response.text(Json.stringify(v, null, "  "), 200, "application/json; charset=UTF-8");

	static function inspectorHtml(host:String, targets:Array<Dynamic>):String {
		var defaultWs = targets.length > 0 ? 'ws://$host/devtools/page/${targets[0].targetId}' : 'ws://$host$BROWSER';
		var chromeUrl = 'devtools://devtools/bundled/inspector.html?ws=${StringTools.replace(defaultWs, "ws://", "")}';
		return '<!doctype html><html lang="en"><head><meta charset="utf-8"><title>Helder DevTools</title><style>
*{box-sizing:border-box}html,body{margin:0;height:100%;background:#111317;color:#e6eaf0;font:13px/1.45 ui-sans-serif,system-ui,-apple-system,sans-serif}
.app{display:flex;flex-direction:column;height:100%}
header{display:flex;align-items:center;gap:10px;padding:8px 12px;background:#181b21;border-bottom:1px solid #262b35}
.dot{width:8px;height:8px;border-radius:50%;background:#f59e0b}.dot.on{background:#22c55e}.dot.err{background:#ef4444}
.tabs{display:flex;gap:4px;margin-left:8px}
.tabs button{background:transparent;color:#9aa3b2;border:1px solid transparent;border-radius:6px;padding:4px 10px;cursor:pointer;font:inherit}
.tabs button.active{background:#232833;color:#fff;border-color:#343b4a}
.spacer{flex:1}
.pill{font:11px ui-monospace,SFMono-Regular,Menlo,monospace;color:#9aa3b2;background:#111317;border:1px solid #262b35;border-radius:6px;padding:4px 8px;cursor:pointer}
.pill:hover{color:#fff;border-color:#4b5563}
main{flex:1;overflow:hidden;display:flex;flex-direction:column}
.panel{display:none;flex:1;overflow:auto;padding:10px 12px;font:12px/1.5 ui-monospace,SFMono-Regular,Menlo,monospace}
.panel.active{display:flex;flex-direction:column}
.log{flex:1;overflow:auto;white-space:pre-wrap;word-break:break-word}
.row{padding:3px 6px;border-bottom:1px solid #1d2129}.row.err{color:#fca5a5;background:#2a1418}.row.warn{color:#fcd34d;background:#261f12}.row.out{color:#93c5fd}
.repl{display:flex;gap:8px;padding-top:8px;border-top:1px solid #262b35}
.repl input{flex:1;background:#181b21;color:#fff;border:1px solid #2c3240;border-radius:6px;padding:6px 10px;font:12px ui-monospace,monospace;outline:none}
.repl input:focus{border-color:#3b82f6}
.btn{background:#2563eb;color:#fff;border:0;border-radius:6px;padding:6px 12px;cursor:pointer;font:12px inherit}
.btn.sec{background:#232833;color:#d1d5db;border:1px solid #343b4a}
.tree{white-space:pre;line-height:1.55;color:#cbd5e1}.tag{color:#7dd3fc}.attr{color:#c4b5fd}.val{color:#86efac}.txt{color:#94a3b8}
.shot{max-width:100%;border:1px solid #262b35;border-radius:6px;margin-top:8px;background:#fff}
</style></head><body><div class="app">
<header><span id="dot" class="dot"></span><strong id="title">Helder DevTools</strong>
<div class="tabs"><button data-tab="console" class="active">Console</button><button data-tab="elements">Elements</button><button data-tab="network">Network</button><button data-tab="preview">Preview</button></div>
<span class="spacer"></span><button id="copyChrome" class="pill" title="Copy Chrome DevTools URL">Chrome DevTools URL</button></header>
<main>
<section id="p-console" class="panel active"><div id="log" class="log"></div><form id="repl" class="repl"><input id="expr" placeholder="Evaluate JS expression in page..." autocomplete="off"><button class="btn">Run</button></form></section>
<section id="p-elements" class="panel"><div style="margin-bottom:8px"><button id="refreshDom" class="btn sec">Refresh DOM</button></div><div id="dom" class="tree"></div></section>
<section id="p-network" class="panel"><div id="net" class="log"></div></section>
<section id="p-preview" class="panel"><div style="margin-bottom:8px"><button id="snap" class="btn sec">Capture Screenshot</button></div><img id="shot" class="shot" alt=""></section>
</main></div><script>
const params=new URLSearchParams(location.search);
const wsParam=params.get("ws");
const wsUrl=wsParam?(wsParam.startsWith("ws")?wsParam:"ws://"+wsParam):' + Json.stringify(defaultWs) + ';
const chromeUrl=' + Json.stringify(chromeUrl) + ';
const dot=document.getElementById("dot"),logEl=document.getElementById("log"),domEl=document.getElementById("dom"),netEl=document.getElementById("net"),shotEl=document.getElementById("shot");
let seq=1,pending=new Map(),ws;
function addRow(el,text,cls){const d=document.createElement("div");d.className="row"+(cls?" "+cls:"");d.textContent=text;el.appendChild(d);el.scrollTop=el.scrollHeight;}
function send(method,params={}){return new Promise((res,rej)=>{const id=seq++;pending.set(id,{res,rej});ws.send(JSON.stringify({id,method,params}));});}
function renderNode(n,indent){indent=indent||"";if(!n)return "";if(n.nodeType===3){var t=(n.nodeValue||"").trim();return t?indent+"<span class=txt>"+esc(t.slice(0,140))+"</span>\n":"";}
if(n.nodeType===9)return (n.children||[]).map(function(c){return renderNode(c,"");}).join("");
if(n.nodeType!==1)return "";
var name=(n.localName||n.nodeName||"").toLowerCase(),attrs="",a=n.attributes||[];
for(var i=0;i<a.length;i+=2)attrs+=" <span class=attr>"+esc(a[i])+"</span>=<span class=val>\""+esc(String(a[i+1]).slice(0,60))+"\"</span>";
var kids=(n.children||[]).map(function(c){return renderNode(c,indent+"  ");}).join("");
if(!kids)return indent+"&lt;<span class=tag>"+esc(name)+"</span>"+attrs+"&gt;&lt;/<span class=tag>"+esc(name)+"</span>&gt;\n";
return indent+"&lt;<span class=tag>"+esc(name)+"</span>"+attrs+"&gt;\n"+kids+indent+"&lt;/<span class=tag>"+esc(name)+"</span>&gt;\n";}
function esc(s){return s.replace(/[&<>"]/g,function(c){return({"&":"&amp;","<":"&lt;",">":"&gt;","\"":"&quot;"})[c];});}
async function loadDom(){try{const r=await send("DOM.getDocument",{depth:-1});domEl.innerHTML=renderNode(r.root,"");}catch(e){domEl.textContent=String(e);}}
async function loadShot(){try{const r=await send("Page.captureScreenshot",{});if(r&&r.data)shotEl.src="data:image/png;base64,"+r.data;}catch(e){addRow(logEl,"Screenshot error: "+e,"err");}}
function connect(){
ws=new WebSocket(wsUrl);
ws.onopen=async()=>{dot.className="dot on";addRow(logEl,"Connected to "+wsUrl,"out");await send("Runtime.enable");await send("DOM.enable");await send("Network.enable");await send("Page.enable");loadDom();};
ws.onclose=()=>{dot.className="dot err";addRow(logEl,"Disconnected from target","warn");};
ws.onmessage=ev=>{const m=JSON.parse(ev.data);if(m.id&&pending.has(m.id)){const p=pending.get(m.id);pending.delete(m.id);m.error?p.rej(m.error.message||JSON.stringify(m.error)):p.res(m.result);return;}
if(m.method==="Runtime.consoleAPICalled"){const txt=(m.params.args||[]).map(a=>a.value!==undefined?String(a.value):(a.description||a.type)).join(" ");addRow(logEl,"["+m.params.type+"] "+txt,m.params.type==="error"?"err":m.params.type==="warning"?"warn":"");}
else if(m.method==="Runtime.exceptionThrown"){const ex=m.params.exceptionDetails||{};addRow(logEl,"Uncaught "+(ex.exception&&ex.exception.description||ex.text||"error"),"err");}
else if(m.method==="Network.requestWillBeSent"){addRow(netEl,"-> "+m.params.request.method+" "+m.params.request.url);}
else if(m.method==="Network.responseReceived"){addRow(netEl,"<- "+m.params.response.status+" "+m.params.response.url,"out");}
else if(m.method==="Network.loadingFailed"){addRow(netEl,"x "+m.params.errorText+" ("+m.params.requestId+")","err");}};
}
document.querySelectorAll(".tabs button").forEach(b=>b.onclick=()=>{document.querySelectorAll(".tabs button").forEach(x=>x.classList.remove("active"));document.querySelectorAll(".panel").forEach(x=>x.classList.remove("active"));b.classList.add("active");document.getElementById("p-"+b.dataset.tab).classList.add("active");if(b.dataset.tab==="elements")loadDom();if(b.dataset.tab==="preview")loadShot();});
document.getElementById("repl").onsubmit=async e=>{e.preventDefault();const inp=document.getElementById("expr"),v=inp.value.trim();if(!v)return;inp.value="";addRow(logEl,"> "+v);try{const r=await send("Runtime.evaluate",{expression:v,returnByValue:true});if(r.exceptionDetails)addRow(logEl,r.exceptionDetails.exception&&r.exceptionDetails.exception.description||r.exceptionDetails.text||"Error","err");else addRow(logEl,"< "+(r.result&&(r.result.value!==undefined?JSON.stringify(r.result.value):r.result.description||r.result.type)),"out");}catch(err){addRow(logEl,String(err),"err");}};
document.getElementById("refreshDom").onclick=loadDom;
document.getElementById("snap").onclick=loadShot;
document.getElementById("copyChrome").onclick=()=>{navigator.clipboard&&navigator.clipboard.writeText(chromeUrl);document.getElementById("copyChrome").textContent="Copied devtools:// URL";setTimeout(()=>document.getElementById("copyChrome").textContent="Chrome DevTools URL",1800);};
connect();
</script></body></html>';
	}
}
