const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");

const root = path.resolve(__dirname, "..");
const sitemap = fs.readFileSync(path.join(root, "sitemap.xml"), "utf8");
const publicPaths = [...sitemap.matchAll(/<loc>https:\/\/tiendaelcastillo\.github\.io\/([^<]*)<\/loc>/g)]
  .map(match => match[1] || "index.html");

test("every public sitemap page is covered by the maintenance screen", () => {
  assert.ok(publicPaths.length >= 10, "sitemap should include the public pages");
  for (const publicPath of publicPaths) {
    const filename = publicPath === "index.html" ? "index.html" : publicPath;
    const html = fs.readFileSync(path.join(root, filename), "utf8");
    assert.match(html, /id="castleMaintenanceScreen"/, filename + " must contain the maintenance screen");
    assert.match(html, /maintenance-mode\.css\?v=2/, filename + " must load maintenance styles");
    assert.match(html, /Pedidos durante el mantenimiento/, filename + " must explain WhatsApp ordering");
    assert.match(html, /whatsapp\.com\/channel\/0029Vb8tq5vGufJ4yLhEcS0X/, filename + " must link the official channel");
  }
});

test("storefront root does not initialize the customer app before maintenance access is granted", () => {
  const html = fs.readFileSync(path.join(root, "index.html"), "utf8");
  assert.match(html, /CASTLE_MAINTENANCE_ENABLED=true/);
  assert.match(html, /if\(window\.CASTLE_MAINTENANCE_ENABLED===true\)return/);
  assert.match(html, /maintenance-mode\.js\?v=2/);
});

test("storefront root only unlocks after Supabase confirms administrator role", () => {
  const script = fs.readFileSync(path.join(root, "assets", "maintenance-mode.js"), "utf8");
  assert.match(script, /db\.from\("profiles"\)\.select\("role"\)/);
  assert.match(script, /profile\?\.role!=="admin"/);
  assert.match(script, /await originalOpenStore\.call\(window,user\)/);
  assert.match(script, /signOut\(\{scope:"local"\}\)/);
  assert.ok(
    script.indexOf('if(profile?.role!=="admin")') < script.indexOf("await originalOpenStore.call(window,user)"),
    "non-admins must be rejected before the normal store is opened"
  );
});

test("maintenance gate reappears when the browser restores the page from history", () => {
  const script = fs.readFileSync(path.join(root, "assets", "maintenance-mode.js"), "utf8");
  assert.match(script, /window\.addEventListener\("pageshow"/);
  assert.match(script, /document\.addEventListener\("visibilitychange"/);
  assert.match(script, /window\.castleMaintenanceUnlockedForAdmin/);
});

test("PWA cache is refreshed and includes the maintenance gate assets", () => {
  const sw = fs.readFileSync(path.join(root, "sw.js"), "utf8");
  assert.match(sw, /shell-v251/);
  assert.match(sw, /maintenance-mode\.css\?v=2/);
  assert.match(sw, /maintenance-mode\.js\?v=2/);
});
