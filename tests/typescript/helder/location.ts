// window.location and document.location: the document's URL (a page's
// address), each part; a fragment's change the document's URL with a
// hashchange, any other navigation the host's (a page's onLink).
import {Page} from "helder/engine";

const page = new Page(400, 300, undefined, {url: "https://site.example/docs/a?x=1#top"});
const went: string[] = [];
page.onLink = url => went.push(url);
console.log(location === document.location, document.URL, location.href, location.protocol, location.host, location.pathname, location.search, location.hash, location.origin);
addEventListener("hashchange", () => console.log("hashchange", location.hash, document.URL));
location.hash = "#next";
location.href = "../b";
location.search = "y=2";
location.assign("https://other.example/");
console.log(went.join(" "), String(location));
