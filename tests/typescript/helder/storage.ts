// The Web Storage API and navigator's languages: localStorage and
// sessionStorage as a script sees them (helder.web.storage.Storage), the
// first of navigator.languages its language (helder.web.Navigator).
sessionStorage.setItem("b", "2");
sessionStorage.setItem("a", "1");
console.log(sessionStorage.length, sessionStorage.key(0), sessionStorage.getItem("b"), sessionStorage.getItem("c"));
sessionStorage.removeItem("a");
console.log(sessionStorage.length, sessionStorage.key(0));
sessionStorage.clear();
console.log(sessionStorage.length, localStorage instanceof Storage);
console.log(navigator.language.length > 0, navigator.languages[0] === navigator.language);
