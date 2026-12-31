const fs = require("node:fs");
const path = require("node:path");
const test = require("node:test");
const assert = require("node:assert/strict");

const html = fs.readFileSync(path.join(__dirname, "../index.html"), "utf8");

function functionSlice(startMarker, endMarker) {
  const start = html.indexOf(startMarker);
  assert.notEqual(start, -1, `Missing source function: ${startMarker}`);
  const end = html.indexOf(endMarker, start + startMarker.length);
  assert.notEqual(end, -1, `Missing next function marker: ${endMarker}`);
  return html.slice(start, end);
}

test("login opens a dedicated password-recovery request view", () => {
  assert.match(html, /id="forgotPasswordBtn"[^>]*onclick="showPasswordRecoveryRequest\(\)"/);
  assert.match(html, /id="passwordRecoveryRequestWrap"/);
  assert.match(html, /id="recoveryEmail"/);
  assert.match(html, /id="requestPasswordRecoveryBtn"/);
  assert.match(html, /id="passwordRecoveryWrap"/);
});

test("recovery request reads and normalizes the separate recovery email", () => {
  const source = functionSlice(
    "async function sendPasswordRecovery(){",
    "async function saveRecoveredPassword(){"
  );
  assert.match(source, /\$\("recoveryEmail"\)/);
  assert.match(source, /\.trim\(\)\.toLowerCase\(\)/);
  assert.match(source, /resetPasswordForEmail\(email/);
  assert.match(source, /redirectTo:\s*location\.origin\+location\.pathname/);
  assert.doesNotMatch(source, /\$\("email"\)/);
});

test("recovery responses do not reveal whether an account exists", () => {
  const source = functionSlice(
    "async function sendPasswordRecovery(){",
    "async function saveRecoveredPassword(){"
  );
  assert.match(source, /Si el correo corresponde a una cuenta|Si existe una cuenta/);
  assert.match(source, /catch\s*\(error\)/);
  assert.doesNotMatch(source, /user not found|email not found|no existe una cuenta|correo no registrado/i);
  assert.doesNotMatch(source, /error\.message\s*\|\|/);
});

test("the PASSWORD_RECOVERY event opens the dedicated password-setting view", () => {
  assert.match(html, /event===["']PASSWORD_RECOVERY["'][\s\S]{0,180}showPasswordRecovery\(\)/);
  const source = functionSlice(
    "function showPasswordRecovery(){",
    "async function sendPasswordRecovery(){"
  );
  assert.match(source, /passwordRecoveryWrap/);
  assert.match(source, /passwordRecoveryRequestWrap/);
  assert.match(source, /authMainView/);
});

test("new passwords are validated before Supabase updates the account", () => {
  const source = functionSlice(
    "async function saveRecoveredPassword(){",
    "async function login("
  );
  assert.match(source, /password\.length<8/);
  assert.match(source, /password!==confirm/);
  assert.ok(source.indexOf("password.length<8") < source.indexOf("db.auth.updateUser"));
  assert.ok(source.indexOf("password!==confirm") < source.indexOf("db.auth.updateUser"));
  assert.match(source, /db\.auth\.updateUser\(\{password\}\)/);
});

test("returning to login hides both recovery views and resets recovery state", () => {
  const source = functionSlice(
    "function setAuthMode(mode){",
    "function openAccount("
  );
  assert.match(source, /passwordRecoveryRequestWrap/);
  assert.match(source, /passwordRecoveryWrap/);
  assert.match(source, /passwordRecoveryActive=false/);
});
