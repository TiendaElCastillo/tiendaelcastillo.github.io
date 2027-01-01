const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");

const root = path.join(__dirname, "..");
const indexHtml = fs.readFileSync(path.join(root, "index.html"), "utf8");
const uploadJs = fs.readFileSync(path.join(root, "assets/checkout-reliability.js"), "utf8");
const uploadCss = fs.readFileSync(path.join(root, "assets/checkout-reliability.css"), "utf8");
const serviceWorker = fs.readFileSync(path.join(root, "sw.js"), "utf8");
const migration = fs.readFileSync(path.join(root, "supabase/migrations/20261221160000_atomic_direct_order_proof_upload.sql"), "utf8");
const hardeningMigration = fs.readFileSync(path.join(root, "supabase/migrations/20261221161000_harden_direct_proof_rpc_security.sql"), "utf8");
const rollback = fs.readFileSync(path.join(root, "backups/rollback-atomic-direct-order-proof-upload-2026-12-21.sql"), "utf8");
const insertLockdown = fs.readFileSync(path.join(root, "supabase/migrations/20261221181000_restrict_direct_order_table_insert.sql"), "utf8");
const insertRollback = fs.readFileSync(path.join(root, "backups/rollback-restrict-direct-order-inserts-2026-12-21.sql"), "utf8");

function functionSource(name, nextName) {
  const start = indexHtml.indexOf(name);
  assert.ok(start >= 0, "No se encontró " + name);
  const end = indexHtml.indexOf(nextName, start + name.length);
  assert.ok(end > start, "No se encontró el final de " + name);
  return indexHtml.slice(start, end);
}

test("el checkout nuevo sube y verifica la captura antes de crear el pedido", () => {
  const placeOrder = functionSource("async function placeOrder(){", "\nasync function ");
  assert.ok(placeOrder.includes("uploadAndCreateDirectOrderWithProof"));
  assert.doesNotMatch(placeOrder, /db\.from\(["']orders["']\)\.insert/);
  const uploadFlow = functionSource("async function uploadAndCreateDirectOrderWithProof(args){", "\nfunction getWalletRequestIdentity");
  assert.ok(uploadFlow.indexOf('db.rpc("prepare_direct_order_proof"') < uploadFlow.indexOf("castleUploadProofBinary"));
  assert.ok(uploadFlow.indexOf("castleUploadProofBinary") < uploadFlow.indexOf('db.rpc("create_direct_order_with_payment_context"'));
  assert.ok(uploadFlow.includes("clearDirectOrderProofAttempt(requestInfo)"));
});

test("el identificador del intento se conserva para reintentar sin duplicar pedidos", () => {
  const attempt = functionSource("function getDirectOrderProofAttempt(", "\nfunction clearDirectOrderProofAttempt");
  assert.ok(attempt.includes("localStorage.getItem(storageKey)"));
  assert.ok(attempt.includes("localStorage.setItem(storageKey,orderId)"));
  assert.ok(attempt.includes("castle_direct_proof_attempt_v1"));
  const rpc = migration.slice(migration.indexOf("CREATE OR REPLACE FUNCTION public.create_direct_order_with_payment_proof"));
  assert.ok(rpc.includes("v_draft.state = 'attached'"));
  assert.ok(rpc.includes("'already_processed', true"));
});

test("la base solo crea el pedido cuando existe el objeto y lo asocia de manera atómica", () => {
  assert.ok(migration.includes("private.direct_order_proof_uploads"));
  assert.ok(migration.includes("private.can_upload_direct_order_proof"));
  assert.ok(migration.includes("bucket_id = 'payment-proofs'"));
  assert.ok(migration.includes("FROM storage.objects so"));
  assert.ok(migration.includes("v_metadata->>'size'"));
  assert.ok(migration.includes("private.submit_payment_proof("));
  assert.ok(migration.includes("CREATE POLICY \"Customers upload prepared direct proofs\""));
  assert.ok(migration.includes("CREATE POLICY \"Customers replace prepared direct proofs\""));
  assert.ok(migration.includes("GRANT EXECUTE ON FUNCTION public.create_direct_order_with_payment_proof"));
  assert.ok(hardeningMigration.includes("SECURITY INVOKER"));
  assert.ok(hardeningMigration.includes("CREATE OR REPLACE FUNCTION private.create_direct_order_with_payment_proof"));
  assert.ok(hardeningMigration.includes("SELECT private.create_direct_order_with_payment_proof"));
  assert.ok(hardeningMigration.includes("REVOKE ALL ON FUNCTION public.create_direct_order_with_payment_proof(uuid, uuid, text, text, text, uuid, text, text, text) FROM PUBLIC, anon"));
  assert.ok(rollback.includes("DROP TABLE IF EXISTS private.direct_order_proof_uploads"));
});

test("la subida reutilizable solo permite reintentar el mismo objeto preparado", () => {
  assert.ok(uploadJs.includes('xhr.setRequestHeader("x-upsert",upsert===true?"true":"false")'));
  assert.ok(uploadJs.includes("event.loaded,event.total"));
  assert.ok(uploadJs.includes("xhr.onerror"));
  assert.ok(uploadJs.includes("xhr.onabort"));
  assert.ok(uploadJs.includes("xhr.ontimeout"));
  assert.ok(migration.includes("private.direct_order_proof_uploads.user_id = v_uid"));
  assert.ok(migration.includes("private.direct_order_proof_uploads.state = 'ready'"));
});

test("la interfaz no muestra progreso de subida antes de transferir bytes y comunica cuándo se registra el pedido", () => {
  const uploadFlow = functionSource("async function uploadAndCreateDirectOrderWithProof(args){", "\nfunction getWalletRequestIdentity");
  assert.ok(uploadFlow.includes("if(Number(loaded)>0)"));
  assert.ok(indexHtml.includes('castleSetProofUploadProgress?.("error",0,uploadError?.message||"No se pudo confirmar el comprobante.")'));
  assert.ok(indexHtml.includes("El pedido solo se registrará cuando el servidor confirme que recibió la captura."));
  assert.match(indexHtml, /No repitas el pago\."\s*;\s*return;/);
  assert.ok(uploadCss.includes(".proof-upload-reassurance"));
});

test("Coronas, su RPC y la recarga automática quedan fuera de la ruta modificada", () => {
  const walletStart = indexHtml.indexOf('if(isWallet){');
  const directHelper = indexHtml.indexOf("async function uploadAndCreateDirectOrderWithProof(args){");
  assert.ok(walletStart >= 0 && directHelper >= 0);
  assert.ok(indexHtml.includes('db.rpc("create_wallet_order"'));
  assert.ok(indexHtml.includes("requestWalletAutoOrder(result.data.order_id)"));
  assert.doesNotMatch(migration, /CREATE OR REPLACE FUNCTION\\s+(?:public|private)\\.[^(]*(?:wallet|central_one)/i);
  assert.doesNotMatch(migration, /DROP FUNCTION.*(submit_payment_proof|create_wallet_order|admin_update_order_status)/i);
});

test("los pedidos antiguos pendientes conservan la opción de adjuntar el comprobante al mismo pedido", () => {
  assert.ok(indexHtml.includes("async function retryMissingOrderProof(orderId,button)"));
  assert.ok(indexHtml.includes("await uploadProofForOrder(orderId,method,file,reference,sender,null)"));
  assert.ok(indexHtml.includes("Completar comprobante de este pedido"));
});

test("la versión nueva de los recursos y la caché se publicará a los móviles", () => {
  assert.ok(indexHtml.includes("checkout-reliability.js?v=8"));
  assert.ok(indexHtml.includes("checkout-reliability.css?v=5"));
  assert.ok(serviceWorker.includes('shell-v266'));
  assert.ok(serviceWorker.includes("checkout-reliability.js?v=8"));
  assert.ok(serviceWorker.includes("checkout-reliability.css?v=5"));
});


test("los clientes no pueden crear pedidos directamente sin pasar por el RPC protegido", () => {
  assert.ok(insertLockdown.includes("REVOKE INSERT ON TABLE public.orders FROM authenticated"));
  assert.ok(insertLockdown.includes("REVOKE INSERT (%s) ON TABLE public.orders FROM authenticated"));
  assert.ok(insertLockdown.includes('DROP POLICY IF EXISTS "Pedidos: insertar propio o admin" ON public.orders'));
  assert.doesNotMatch(insertLockdown, /REVOKE (?:SELECT|UPDATE|DELETE).*public\.orders/i);
  assert.ok(insertRollback.includes("GRANT INSERT ON TABLE public.orders TO authenticated"));
  assert.ok(insertRollback.includes('CREATE POLICY "Pedidos: insertar propio o admin"'));
  const placeOrder = functionSource("async function placeOrder(){", "\nasync function ");
  assert.doesNotMatch(placeOrder, /db\.from\(["']orders["']\)\.insert/);
  assert.ok(indexHtml.includes('db.rpc("create_direct_order_with_payment_context"'));
  assert.ok(indexHtml.includes('db.rpc("create_wallet_order"'));
});
