// Dev-only entry for the live class demo: http://localhost:5173/dev/live-class-demo.html
// Separate from the app so it runs without Supabase keys. Not part of `npm run build`.
import { StrictMode } from "react";
import { createRoot } from "react-dom/client";
import "../src/index.css";
import LiveClassDemo from "../src/components/liveclass/LiveClassDemo";

createRoot(document.getElementById("root")).render(<StrictMode><LiveClassDemo /></StrictMode>);
