package game;

// a player's score
class Score {
	public var points(default, null):Int = 0;

	public function new() {}

	public function add(n:Int):Score {
		points += n;
		return this;
	}
}

function double(n:Int):Int
	return n * 2;
