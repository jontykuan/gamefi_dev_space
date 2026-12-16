import esbuild from "esbuild";
import fs from "fs";
import path from "path";

const distDir = path.resolve("web/dist");
fs.mkdirSync(distDir, { recursive: true });

const wasmFiles = [
  "node_modules/@noir-lang/acvm_js/web/acvm_js_bg.wasm",
  "node_modules/@noir-lang/noirc_abi/web/noirc_abi_wasm_bg.wasm",
];
for (const src of wasmFiles) {
  fs.copyFileSync(src, path.join(distDir, path.basename(src)));
}

const common = {
  bundle: true,
  format: "esm",
  platform: "browser",
  target: ["es2022"],
  sourcemap: false,
  define: {
    "process.env.NODE_ENV": '"production"',
  },
};

await esbuild.build({
  ...common,
  entryPoints: ["web/worker.js"],
  outfile: "web/dist/worker.js",
});

await esbuild.build({
  ...common,
  entryPoints: ["web/app.js"],
  outfile: "web/dist/app.js",
});

console.log("Built web/dist/worker.js, web/dist/app.js, and copied Noir WASM assets.");
