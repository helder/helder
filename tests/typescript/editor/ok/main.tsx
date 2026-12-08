// helder's globals and TSX, as the build has them
import {UiWindow} from "helder/app";

setTimeout(() => console.log("later"), 1);
UiWindow.run(<div/>, {title: "Ok", width: 100, height: 100});
