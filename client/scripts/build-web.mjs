import esbuild from "esbuild";
import crypto from "crypto";
import fs from "fs";
import path from "path";
import { fileURLToPath } from "url";

const scriptDir = path.dirname(fileURLToPath(import.meta.url));
const clientDir = path.resolve(scriptDir, "..");
const webDir = path.join(clientDir, "web");
const distDir = path.join(webDir, "dist");
fs.mkdirSync(distDir, { recursive: true });

const wasmFiles = [
  path.join(clientDir, "node_modules/@noir-lang/acvm_js/web/acvm_js_bg.wasm"),
  path.join(clientDir, "node_modules/@noir-lang/noirc_abi/web/noirc_abi_wasm_bg.wasm"),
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

const workerOut = path.join(distDir, "worker.js");
const appOut = path.join(distDir, "app.js");

await esbuild.build({
  ...common,
  entryPoints: [path.join(webDir, "worker.js")],
  outfile: workerOut,
});

await esbuild.build({
  ...common,
  entryPoints: [path.join(webDir, "app.js")],
  outfile: appOut,
});

const indexHtml = fs.readFileSync(path.join(webDir, "index.html"), "utf8");
if (!indexHtml.includes('src="./dist/app.js"')) {
  throw new Error("index.html script src mismatch: expected ./dist/app.js");
}
if (!fs.existsSync(appOut) || !fs.existsSync(workerOut)) {
  throw new Error("Build verification failed: web/dist/app.js or web/dist/worker.js missing");
}

const appContent = fs.readFileSync(appOut, "utf8");
if (appContent.includes("aether-snapshot")) {
  throw new Error("Build verification failed: legacy aether-snapshot residue detected in web/dist/app.js");
}
const sha256 = (fp) => crypto.createHash("sha256").update(fs.readFileSync(fp)).digest("hex");
const buildManifest = {
  appSha256: sha256(appOut),
  workerSha256: sha256(workerOut),
  builtAt: new Date().toISOString(),
};
fs.writeFileSync(path.join(distDir, "build-manifest.json"), JSON.stringify(buildManifest, null, 2) + "\n", "utf8");

console.log(`Built ${path.relative(clientDir, workerOut)}, ${path.relative(clientDir, appOut)} (sha256=${buildManifest.appSha256.slice(0, 12)}...), and copied Noir WASM assets.`);
