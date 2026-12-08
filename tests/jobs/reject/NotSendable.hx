import helder.core.jobs.Jobs;

// helder.core.jobs' sendable check: a class instance in a job's input is
// rejected at compile time, with where it is (the jobs lane expects
// "helder.core.jobs: count's input cannot be sent: .items[]: Item is a class")
class Item {
	public var n = 0;

	public function new() {}
}

class NotSendable {
	static function count(p:{items:Array<Item>}):Int
		return p.items.length;

	static function main() {
		helder.core.async.Async.main(_ -> {
			Jobs.job(count).run({items: [new Item()]});
		});
	}
}
