// Opens a box sealed by the PC companion (Python) with the phone app's own unseal(), taken from site/index.html,
// in Node's WebCrypto (the same API as the phone's browser). Usage: node tests/app/unseal.js box.json passphrase
const fs = require("fs");
const page = fs.readFileSync("site/index.html", "utf8");
const start = page.indexOf("const b64bytes");
const end = page.indexOf("const salesHist");
const code = page.slice(start, end);
const unseal = new Function("atob", "crypto", "TextEncoder", "TextDecoder", code + "\nreturn unseal;")(
  s => Buffer.from(s, "base64").toString("binary"), globalThis.crypto, TextEncoder, TextDecoder);
const box = JSON.parse(fs.readFileSync(process.argv[2], "utf8"));
unseal(box, process.argv[3]).then(v => console.log(JSON.stringify(v)), e => { console.log("ERROR " + e.message); });
