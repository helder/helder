// Text statistics: generate pseudo-English text from a syllable grammar, then
// tokenize it by hand, count word and bigram frequencies, sentence lengths,
// and letter histograms; report the top words and a checksum.
var SCALE = 20000; // number of sentences

var state = 987654321;
function rnd(n) {
  state ^= state << 13; state ^= state >>> 17; state ^= state << 5;
  return (state >>> 0) % n;
}

var ONSETS = ["b", "c", "d", "f", "g", "h", "l", "m", "n", "p", "r", "s", "t", "th", "st", "tr", "pl", ""];
var VOWELS = ["a", "e", "i", "o", "u", "ea", "ou", "ai"];
var CODAS = ["", "", "n", "r", "s", "t", "nd", "ck", "ll"];
var COMMON = ["the", "of", "and", "a", "to", "in", "is", "it", "that", "was"];

function makeLexicon(size) {
  var words = [];
  var seen = {};
  while (words.length < size) {
    var syl = 1 + rnd(3), w = "";
    for (var i = 0; i < syl; i++) w += ONSETS[rnd(ONSETS.length)] + VOWELS[rnd(VOWELS.length)] + CODAS[rnd(CODAS.length)];
    if (!seen[w]) { seen[w] = true; words.push(w); }
  }
  return words;
}

function generateText(lex, sentences) {
  var parts = [];
  for (var s = 0; s < sentences; s++) {
    var len = 4 + rnd(12);
    var words = [];
    for (var i = 0; i < len; i++) {
      var r = rnd(100);
      var w;
      if (r < 35) w = COMMON[rnd(COMMON.length)];
      else {
        // Zipf-ish: favour low indices
        var a = rnd(lex.length), b = rnd(lex.length);
        w = lex[a < b ? a : b];
      }
      if (i === 0) w = w.charAt(0).toUpperCase() + w.substring(1);
      words.push(w);
      if (i < len - 1 && rnd(10) === 0) words.push(",");
    }
    var end = rnd(10);
    parts.push(words.join(" ").split(" , ").join(", ") + (end === 0 ? "?" : end === 1 ? "!" : "."));
  }
  return parts.join(" ");
}

function WordCounter() {
  this.counts = Object.create(null);
  this.distinct = 0;
  this.total = 0;
}
WordCounter.prototype.add = function (w) {
  var c = this.counts[w];
  if (c === undefined) { this.counts[w] = 1; this.distinct++; }
  else this.counts[w] = c + 1;
  this.total++;
};
WordCounter.prototype.top = function (k) {
  var entries = [];
  for (var w in this.counts) entries.push({ word: w, n: this.counts[w] });
  entries.sort(function (a, b) { return b.n - a.n || (a.word < b.word ? -1 : a.word > b.word ? 1 : 0); });
  return entries.slice(0, k);
};

function analyze(text) {
  var words = new WordCounter();
  var bigrams = new WordCounter();
  var letters = [];
  for (var i = 0; i < 26; i++) letters.push(0);
  var sentenceLens = [];
  var curLen = 0, prev = null, longest = "";
  var i = 0, n = text.length;
  while (i < n) {
    var c = text.charCodeAt(i);
    if ((c >= 65 && c <= 90) || (c >= 97 && c <= 122)) {
      var start = i;
      while (i < n) {
        var d = text.charCodeAt(i);
        if (d >= 65 && d <= 90) { letters[d - 65]++; i++; }
        else if (d >= 97 && d <= 122) { letters[d - 97]++; i++; }
        else break;
      }
      var word = text.substring(start, i).toLowerCase();
      words.add(word);
      if (prev !== null) bigrams.add(prev + " " + word);
      prev = word;
      if (word.length > longest.length) longest = word;
      curLen++;
    } else {
      if (c === 46 || c === 33 || c === 63) {
        sentenceLens.push(curLen);
        curLen = 0;
        prev = null;
      }
      i++;
    }
  }
  return { words: words, bigrams: bigrams, letters: letters, sentenceLens: sentenceLens, longest: longest };
}

function histogram(values, buckets) {
  var h = [];
  for (var i = 0; i < buckets; i++) h.push(0);
  values.forEach(function (v) { h[v < buckets ? v : buckets - 1]++; });
  return h;
}

function mean(arr) {
  return arr.reduce(function (a, b) { return a + b; }, 0) / arr.length;
}

function main() {
  var lex = makeLexicon(1500);
  var text = generateText(lex, SCALE);
  var r = analyze(text);
  var top = r.words.top(5).map(function (e) { return e.word + ":" + e.n; });
  var topBi = r.bigrams.top(3).map(function (e) { return e.word.replace(" ", "_") + ":" + e.n; });
  var h = histogram(r.sentenceLens, 20);
  var vowelShare = 0, total = 0;
  for (var i = 0; i < 26; i++) {
    total += r.letters[i];
    if ("aeiou".indexOf(String.fromCharCode(97 + i)) >= 0) vowelShare += r.letters[i];
  }
  var cs = 0;
  for (var j = 0; j < h.length; j++) cs = (cs * 131 + h[j]) % 1000000007;
  return "chars=" + text.length + " words=" + r.words.total + " distinct=" + r.words.distinct +
    " bigrams=" + r.bigrams.distinct + " top=" + top.join(",") + " bi=" + topBi.join(",") +
    " meanLen=" + mean(r.sentenceLens).toFixed(3) + " vowels=" + (vowelShare / total).toFixed(4) +
    " longest=" + r.longest + " hist=" + cs;
}

console.log(main());
