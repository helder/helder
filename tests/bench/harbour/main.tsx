// The app in a window (`helder run .`); its screens are the stories (app.story.tsx)
import {UiWindow} from "helder/app";
import { App } from "./app";

UiWindow.run(<App/>, {title: "Pop-up Harbour", width: 1280, height: 720});
