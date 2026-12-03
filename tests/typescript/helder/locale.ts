import {Format, strings} from "helder/app";
import {Navigator, Plural} from "helder/web";

const t = strings("tests/os/locales");
console.log(Navigator.language().length > 0, Navigator.languages()[0] === Navigator.language(), Plural.category("pl", 22));
console.log(Format.number(1234.5, { locale: "de-DE", decimals: 2 }));
console.log(Format.number(0.25, { percent: true }), Format.date(new Date(2025, 0, 2, 12), { date: "full" }));
const nl = Navigator.language().split("-")[0] === "nl";
console.log(t.get("cart.items", { count: 0 }) === (nl ? "Lege winkelwagen" : "Empty cart"));
console.log(t.get("hello", { name: "Ada" }) === (nl ? "Hallo, Ada!" : "Hello, Ada!"));
