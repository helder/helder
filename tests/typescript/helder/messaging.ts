// MessageChannel's ports: a message structured-cloned and delivered as a
// task of its own, after the microtasks; held until the port starts
// (onmessage or start()); none once a port is closed.
const channel = new MessageChannel();
const log: string[] = [];
channel.port2.onmessage = e => {
	log.push(`message ${JSON.stringify(e.data)} ${e instanceof MessageEvent} ${e.isTrusted}`);
	if (e.data.n === 2) {
		const held = new MessageChannel();
		held.port1.postMessage("early");
		held.port2.addEventListener("message", e => {
			log.push(`held ${e.data}`);
			held.port1.close();
			held.port1.postMessage("after close");
			setTimeout(() => console.log(log.join("\n")), 10);
		});
		held.port2.start();
	}
};
const sent = {n: 1, list: [1, 2]};
channel.port1.postMessage(sent);
sent.n = 99;
channel.port1.postMessage({n: 2});
Promise.resolve().then(() => log.push("microtask"));
log.push("posted");
console.log(channel.port1 === channel.port1, String(channel.port1), typeof MessagePort);
