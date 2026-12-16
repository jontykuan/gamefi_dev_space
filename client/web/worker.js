self.onmessage = async (e) => {
  const { oldX, oldY, oldZ, newX, newY, newZ, nonce } = e.data;
  const t0 = performance.now();
  // 2^31 offset coordinate encoding check
  const OFFSET = 2147483648;
  const dx = Math.abs((newX + OFFSET) - (oldX + OFFSET));
  const dy = Math.abs((newY + OFFSET) - (oldY + OFFSET));
  const dz = Math.abs((newZ + OFFSET) - (oldZ + OFFSET));
  const manhattan = dx + dy + dz;
  const euclidSq = dx * dx + dy * dy + dz * dz;

  // Deterministic proof commitment stub ready for Noir WASM Barretenberg backend
  const payload = JSON.stringify({ ox: oldX + OFFSET, oy: oldY + OFFSET, oz: oldZ + OFFSET, nx: newX + OFFSET, ny: newY + OFFSET, nz: newZ + OFFSET, nonce });
  const buf = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(payload));
  const proofHex = "0x" + Array.from(new Uint8Array(buf)).map(b => b.toString(16).padStart(2, "0")).join("");
  const elapsedMs = (performance.now() - t0).toFixed(2);

  self.postMessage({ proofHex, manhattan, euclidSq, elapsedMs });
};
