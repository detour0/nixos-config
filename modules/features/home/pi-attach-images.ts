// Attaches image files named in a prompt (a pasted clipboard image becomes such a path) to the message itself,
// so a model that can't reliably call the read tool still sees them. The path leaves the text: the small model
// argued about file names that didn't match what it saw ("this is no charizard battery").
import { existsSync, readFileSync, statSync } from "node:fs";
import { homedir } from "node:os";
import { resolve } from "node:path";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

const types: Record<string, string> = { jpg: "image/jpeg", jpeg: "image/jpeg", png: "image/png", webp: "image/webp", gif: "image/gif" };

export default function (pi: ExtensionAPI) {
  pi.on("input", async (event, ctx) => {
    if (event.source === "extension") return { action: "continue" };
    const images = [...(event.images ?? [])];
    let text = event.text;
    for (const m of event.text.matchAll(/@?((?:~|\.{0,2}\/)?[^\s'"]+\.(jpe?g|png|webp|gif))\b/gi)) {
      const path = resolve(ctx.cwd, m[1].replace(/^~(?=\/)/, homedir()));
      if (!existsSync(path) || !statSync(path).isFile()) continue;
      images.push({ type: "image", data: readFileSync(path).toString("base64"), mimeType: types[m[2].toLowerCase()] });
      text = text.split(m[0]).join(" ");
    }
    if (images.length === (event.images ?? []).length) return { action: "continue" };
    return { action: "transform", text: text.replace(/\s+/g, " ").trim() || "Describe this image.", images };
  });
}
