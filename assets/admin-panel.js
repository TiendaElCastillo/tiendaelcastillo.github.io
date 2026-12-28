(function(){
"use strict";
let activeOrderFilter="pending";
let activeOrderPaymentFilter="all";
let orderSearchQuery="";
const groupLabels={pending:"Pagos por revisar",incomplete:"Pedidos incompletos",ready:"Listos para autorizar",provider:"En Central One",history:"Finalizados",all:"Todos"};
function el(tag,cls,text){const n=document.createElement(tag);if(cls)n.className=cls;if(text!==undefined)n.textContent=text;return n;}
function initAdminLayout(){
 const admin=document.getElementById("admin");if(!admin||admin.dataset.organized==="1")return;
 const panels=Array.from(admin.children).filter(n=>n.classList&&n.classList.contains("panel"));
 if(panels.length!==8)return;
 admin.dataset.organized="1";
 const heading=el("div","admin-heading");
 heading.append(el("div","admin-kicker","PANEL DE CONTROL"));
 heading.append(el("h1","","Administración"));
 heading.append(el("p","subtle","Cada herramienta en su apartado. Entra solo en lo que necesitas."));
 const nav=el("nav","admin-tabs");nav.setAttribute("aria-label","Apartados de administración");
 const tabs=[["overview","Resumen"],["orders","Pedidos"],["wallet","Wallet"],["products","Productos"],["payments","Pagos"],["pricing","Precios y capital"],["central","Central One"],["support","Soporte"]];
 tabs.forEach(([key,label])=>{const b=el("button","admin-tab"+(key==="overview"?" active":""),label);b.type="button";b.dataset.adminTab=key;b.addEventListener("click",()=>showAdminSection(key));nav.append(b);});
 const overview=el("div","panel admin-overview");overview.dataset.adminSection="overview";
 overview.append(el("h2","","Resumen del negocio"));
 overview.append(el("p","subtle","Control rápido de pagos, recargas, pedidos y actividad de Central One."));
 const metrics=el("div","admin-kpi-grid");
 [["all","Pedidos totales"],["pending","Pagos por revisar"],["ready","Listos para autorizar"],["provider","En Central One"],["history","Finalizados"]].forEach(([key,label])=>{
  const metric=el("article","admin-kpi");
  metric.append(el("span","admin-kpi-label",label));
  metric.append(el("strong","admin-kpi-value","0"));
  metric.querySelector(".admin-kpi-value").dataset.adminKpi=key;
  metrics.append(metric);
 });
 overview.append(metrics);
 const shortcuts=el("div","admin-shortcuts");
 const cards=[["orders","Pedidos","Revisa pagos y autoriza recargas"],["wallet","Wallet","Revisa depósitos y acredita saldo de clientes"],["products","Productos","Crea, edita y activa paquetes"],["payments","Pagos","Configura métodos e instrucciones de cobro"],["pricing","Precios y capital","Actualiza tasas y calcula precios"],["central","Central One","Consulta catálogo y saldo mayorista"],["support","Soporte","Lee y responde las incidencias de clientes"]];
 cards.forEach(([key,title,desc])=>{const b=el("button","admin-shortcut");b.type="button";b.append(el("strong","",title),el("span","",desc));b.addEventListener("click",()=>showAdminSection(key));shortcuts.append(b);});
 overview.append(shortcuts,el("p","track-note","Flujo seguro: primero verifica que el dinero llegó. Después autoriza la recarga. Antes del envío, el sistema vuelve a comprobar el coste real de Central One y bloquea cualquier operación que produzca pérdidas. Confirmar el pago no envía diamantes; la entrega solo termina cuando Central One confirma el resultado."));
 const sectionForPanel=["central","central","pricing","products","payments","wallet","orders","support"];
 panels.forEach((panel,i)=>{panel.dataset.adminSection=sectionForPanel[i];panel.classList.add("admin-section-panel");});
 admin.insertBefore(overview,panels[0]);
 admin.insertBefore(nav,overview);
 admin.insertBefore(heading,nav);
 setupWalletDepositFilters(panels[5]);
 setupWalletAdminTabs(panels[5]);
 setupOrderFilters(panels[6]);
 setupPaymentOperationsPanel(panels[4]);
 showAdminSection("overview");
}
function showAdminSection(key){
 const valid=["overview","orders","wallet","products","payments","pricing","central","support"];
 const selected=valid.includes(key)?key:"overview";
 document.querySelectorAll("#admin [data-admin-section]").forEach(n=>n.classList.toggle("hidden",n.dataset.adminSection!==selected));
 document.querySelectorAll("#admin [data-admin-tab]").forEach(n=>n.classList.toggle("active",n.dataset.adminTab===selected));
 if(selected==="support"&&typeof window.loadAdminSupportTickets==="function")window.loadAdminSupportTickets();
 if(selected==="payments"){
  loadEteCubacelDevices({quiet:true});
  loadPaymentOperationsPanel({quiet:true});
 }
 if(selected==="wallet")showWalletAdminSection(activeWalletAdminSection);
}

let activeWalletDepositFilter="all";
let walletDepositSearchQuery="";
const walletDepositGroups=["all","pending","review","approved","rejected"];
function classifyWalletDeposit(card){
 const badge=card.querySelector(".wallet-status");
 const label=String(badge?.textContent||"").toLocaleLowerCase("es");
 if(card.querySelector(".wallet-status.approved")||label.includes("aprobado"))return "approved";
 if(card.querySelector(".wallet-status.rejected")||label.includes("rechazado"))return "rejected";
 if(label.includes("revisión")||label.includes("revision"))return "review";
 return "pending";
}
function applyWalletDepositFilter(group){
 activeWalletDepositFilter=walletDepositGroups.includes(group)?group:"all";
 const container=document.getElementById("walletDepositsAdmin");if(!container)return;
 const cards=Array.from(container.querySelectorAll(":scope > .wallet-admin-card"));
 const counts={all:cards.length,pending:0,review:0,approved:0,rejected:0};
 let visible=0;
 cards.forEach(card=>{
  const kind=classifyWalletDeposit(card);counts[kind]++;
  const matchesSearch=!walletDepositSearchQuery||card.textContent.toLocaleLowerCase("es").includes(walletDepositSearchQuery);
  const show=(activeWalletDepositFilter==="all"||kind===activeWalletDepositFilter)&&matchesSearch;
  card.classList.toggle("hidden",!show);if(show)visible++;
 });
 document.querySelectorAll("[data-wallet-deposit-filter]").forEach(button=>{
  button.classList.toggle("active",button.dataset.walletDepositFilter===activeWalletDepositFilter);
  const count=button.querySelector(".wallet-deposit-filter-count");
  if(count)count.textContent=String(counts[button.dataset.walletDepositFilter]||0);
 });
 const metrics={pending:"walletCountPending",review:"walletCountReview",approved:"walletCountApproved",rejected:"walletCountRejected"};
 Object.entries(metrics).forEach(([key,id])=>{const node=document.getElementById(id);if(node)node.textContent=String(counts[key]||0);});
 const empty=document.getElementById("walletDepositFilterEmpty");
 if(empty){
  empty.classList.toggle("show",cards.length>0&&visible===0);
  empty.textContent=walletDepositSearchQuery?"No se encontraron depósitos con esa búsqueda.":"No hay solicitudes en este estado.";
 }
}
function setupWalletDepositFilters(panel){
 const container=panel.querySelector("#walletDepositsAdmin");if(!container||container.dataset.filtersReady==="1")return;
 container.dataset.filtersReady="1";
 const filters=el("div","wallet-deposit-filters");
 filters.setAttribute("aria-label","Filtrar solicitudes de wallet");
 [["all","Todas"],["pending","Pendientes"],["review","En revisión"],["approved","Aprobadas"],["rejected","Rechazadas"]].forEach(([key,label])=>{
  const button=el("button","wallet-deposit-filter"+(key==="all"?" active":""));
  button.type="button";button.dataset.walletDepositFilter=key;
  button.append(document.createTextNode(label+" "));
  button.append(el("span","wallet-deposit-filter-count","0"));
  button.addEventListener("click",()=>applyWalletDepositFilter(key));
  filters.append(button);
 });
 const search=el("input","wallet-deposit-search");
 search.type="search";search.placeholder="Buscar cliente, importe, referencia o TxID…";
 search.setAttribute("aria-label","Buscar depósitos de wallet");search.autocomplete="off";
 search.addEventListener("input",()=>{walletDepositSearchQuery=search.value.trim().toLocaleLowerCase("es");applyWalletDepositFilter(activeWalletDepositFilter);});
 const empty=el("div","wallet-deposit-filter-empty","No hay solicitudes en este estado.");empty.id="walletDepositFilterEmpty";
 container.parentNode.insertBefore(search,container);
 container.parentNode.insertBefore(filters,container);
 container.parentNode.insertBefore(empty,container.nextSibling);
}
let activeWalletAdminSection="deposits";
const walletAdminSections=["deposits","referrals","purchases","settings"];
function showWalletAdminSection(section,loadData=true){
 activeWalletAdminSection=walletAdminSections.includes(section)?section:"deposits";
 const panel=document.querySelector("#admin .wallet-admin-panel");
 if(!panel)return;
 panel.querySelectorAll("[data-wallet-admin-section]").forEach(node=>{
  node.classList.toggle("hidden",node.dataset.walletAdminSection!==activeWalletAdminSection);
 });
 panel.querySelectorAll("[data-wallet-admin-tab]").forEach(button=>{
  const active=button.dataset.walletAdminTab===activeWalletAdminSection;
  button.classList.toggle("active",active);
  button.setAttribute("aria-pressed",active?"true":"false");
 });
 if(loadData&&activeWalletAdminSection==="deposits"&&typeof window.loadWalletDepositsAdmin==="function")window.loadWalletDepositsAdmin();
 if(loadData&&activeWalletAdminSection==="referrals"&&typeof window.loadWalletReferralAdmin==="function")window.loadWalletReferralAdmin();
 if(loadData&&activeWalletAdminSection==="purchases"&&typeof window.loadWalletPurchasesAdmin==="function")window.loadWalletPurchasesAdmin();
}
function setupWalletAdminTabs(panel){
 if(!panel||panel.dataset.walletAdminTabsReady==="1")return;
 const buttons=Array.from(panel.querySelectorAll("[data-wallet-admin-tab]"));
 if(!buttons.length)return;
 panel.dataset.walletAdminTabsReady="1";
 buttons.forEach(button=>{
  button.addEventListener("click",()=>showWalletAdminSection(button.dataset.walletAdminTab));
 });
 showWalletAdminSection(activeWalletAdminSection,false);
}

function installWalletDepositRefreshFilter(){
 if(typeof window.loadWalletDepositsAdmin!=="function"||window.loadWalletDepositsAdmin.__castleWalletFilterWrapped)return;
 const original=window.loadWalletDepositsAdmin;
 const wrapped=async function(){
  const result=await original.apply(this,arguments);
  applyWalletDepositFilter(activeWalletDepositFilter);
  return result;
 };
 wrapped.__castleWalletFilterWrapped=true;window.loadWalletDepositsAdmin=wrapped;
}

function classifyOrder(card){
 const status=String(card.dataset.orderStatus||"").toLowerCase();
 const provider=String(card.dataset.providerStatus||"").toLowerCase();
 const providerId=String(card.dataset.providerId||"");
 const paymentSource=String(card.dataset.paymentSource||"").toLowerCase();
 const proofPresent=String(card.dataset.proofPresent||"").toLowerCase()==="true";
 if(["completed","failed","rejected","cancelled"].includes(status))return "history";
 if(providerId||["created","confirmed","processing","partially_completed","completed","submitting","unknown"].includes(provider))return "provider";
 if(status==="processing")return "ready";
 if(status==="pending"&&paymentSource==="direct"&&!proofPresent)return "incomplete";
 if(["pending","payment_review"].includes(status))return "pending";
 const visible=(card.querySelector(".status")?.textContent||"").toLowerCase();
 if(visible.includes("complet")||visible.includes("fallid")||visible.includes("rechaz")||visible.includes("cancel"))return "history";
 if(card.querySelector("[data-provider-refresh]"))return "provider";
 if(card.querySelector("[data-provider-submit]"))return "ready";
 return "pending";
}
function applyOrderPaymentFilter(method){
 activeOrderPaymentFilter=["all","transfermovil","enzona","banca_remota","mitransfer","legacy"].includes(method)?method:"all";
 applyOrderFilter(activeOrderFilter);
}
function applyOrderFilter(group){
 activeOrderFilter=groupLabels[group]?group:"pending";
 const container=document.getElementById("allorders");if(!container)return;
 const cards=Array.from(container.querySelectorAll(":scope > .order-card"));
 let visible=0;
 const counts={pending:0,incomplete:0,ready:0,provider:0,history:0,all:cards.length};
 const paymentCounts={all:cards.length,transfermovil:0,enzona:0,banca_remota:0,mitransfer:0,legacy:0};
 const filteredCounts={pending:0,incomplete:0,ready:0,provider:0,history:0,all:0};
 cards.forEach(card=>{
  const category=classifyOrder(card);counts[category]++;
  const paymentMethod=String(card.dataset.paymentMethod||"");
  const rawSubmethod=String(card.dataset.paymentSubmethod||"");
  const submethod=rawSubmethod==="hipone"?"banca_remota":rawSubmethod;
  if(paymentMethod==="Transferencia CUP"&&!submethod)paymentCounts.legacy++;
  else if(Object.prototype.hasOwnProperty.call(paymentCounts,submethod))paymentCounts[submethod]++;
  const paymentMatch=activeOrderPaymentFilter==="all"||
   (activeOrderPaymentFilter==="legacy"?paymentMethod==="Transferencia CUP"&&!submethod:submethod===activeOrderPaymentFilter);
  const searchMatch=!orderSearchQuery||card.textContent.toLocaleLowerCase("es").includes(orderSearchQuery);
  if(paymentMatch){filteredCounts[category]++;filteredCounts.all++;}
  const show=(activeOrderFilter==="all"||category===activeOrderFilter)&&paymentMatch&&searchMatch;
  card.classList.toggle("hidden",!show);if(show)visible++;
 });
 document.querySelectorAll("[data-order-filter]").forEach(b=>{b.classList.toggle("active",b.dataset.orderFilter===activeOrderFilter);const badge=b.querySelector(".admin-filter-count");if(badge)badge.textContent=String(filteredCounts[b.dataset.orderFilter]||0);});
 document.querySelectorAll("[data-admin-payment-filter]").forEach(b=>{b.classList.toggle("active",b.dataset.adminPaymentFilter===activeOrderPaymentFilter);const badge=b.querySelector(".admin-payment-filter-count");if(badge)badge.textContent=String(paymentCounts[b.dataset.adminPaymentFilter]||0);});
 document.querySelectorAll("[data-admin-kpi]").forEach(node=>{node.textContent=String(counts[node.dataset.adminKpi]||0);});
 const empty=document.getElementById("adminOrderFilterEmpty");if(empty){empty.classList.toggle("show",cards.length>0&&visible===0);empty.textContent=orderSearchQuery?"No se encontraron pedidos con esa búsqueda.":"No hay pedidos en este apartado.";}
}
window.castleApplyOrderPaymentFilter=applyOrderPaymentFilter;
function setupOrderFilters(panel){
 const container=panel.querySelector("#allorders");if(!container)return;
 const intro=el("p","track-note","Cada pedido conserva su método. Selecciona primero una bandeja de pago y, debajo, filtra por la etapa de revisión. Los comprobantes son evidencia de apoyo: el abono debe verificarse antes de autorizar.");
 const filters=el("div","admin-order-filters");filters.setAttribute("aria-label","Filtrar pedidos por etapa");
 [["incomplete","Incompletos"],["pending","Revisar pagos"],["ready","Pago confirmado · autorizar"],["provider","En Central One"],["history","Finalizados"],["all","Todos los estados"]].forEach(([key,label])=>{
  const b=el("button","admin-order-filter"+(key==="pending"?" active":""));b.type="button";b.dataset.orderFilter=key;b.append(document.createTextNode(label+" "));b.append(el("span","admin-filter-count","0"));b.addEventListener("click",()=>applyOrderFilter(key));filters.append(b);
 });
 const search=el("input","admin-order-search");search.type="search";search.placeholder="Buscar folio, jugador, paquete o pago…";search.setAttribute("aria-label","Buscar pedidos por folio, jugador, paquete o pago");search.autocomplete="off";search.addEventListener("input",()=>{orderSearchQuery=search.value.trim().toLocaleLowerCase("es");applyOrderFilter(activeOrderFilter);});
 const empty=el("div","admin-filter-empty","No hay pedidos en este apartado.");empty.id="adminOrderFilterEmpty";
 container.parentNode.insertBefore(intro,container);
 container.parentNode.insertBefore(search,container);
 container.parentNode.insertBefore(filters,container);
 container.parentNode.insertBefore(empty,container.nextSibling);
}
function installOrderRefreshFilter(){
 if(typeof window.loadAllOrders!=="function"||window.loadAllOrders.__castleWrapped)return;
 const original=window.loadAllOrders;
 const wrapped=async function(){const result=await original.apply(this,arguments);applyOrderFilter(activeOrderFilter);return result;};
 wrapped.__castleWrapped=true;window.loadAllOrders=wrapped;
}
function installViewHook(){
 if(typeof window.showView!=="function"||window.showView.__castleWrapped)return;
 const original=window.showView;
 const wrapped=function(name){const result=original.apply(this,arguments);if(name==="admin")showAdminSection("overview");return result;};
 wrapped.__castleWrapped=true;window.showView=wrapped;
}

function setEteCubacelAdminMessage(message,isError=false){
 const node=document.getElementById("eteCubacelAdminMessage");
 if(!node)return;
 node.textContent=message;
 node.classList.toggle("error",Boolean(isError));
}
async function callEteCubacelAdminApi(action,extra={}){
 if(typeof db==="undefined"||!db?.functions?.invoke)throw new Error("La conexión de administración no está disponible. Inicia sesión de nuevo.");
 const {data,error}=await db.functions.invoke("ete-cubacel-api",{body:{action,...extra}});
 if(error){
  let message=error.message||"No se pudo conectar con el servicio del lector.";
  try{
   const body=await error.context?.json?.();
   if(body?.message)message=body.message;
  }catch(_){}
  throw new Error(message);
 }
 if(!data?.ok)throw new Error(data?.message||"El servidor no confirmó la operación del lector.");
 return data;
}
function formatEteCubacelDate(value){
 if(!value)return "Nunca";
 const date=new Date(value);
 if(!Number.isFinite(date.getTime()))return "Fecha no disponible";
 return date.toLocaleString("es-CU",{dateStyle:"short",timeStyle:"short"});
}
async function createEteCubacelPairingCode(){
 const button=document.getElementById("eteCubacelCreatePairingCode");
 const panel=document.getElementById("eteCubacelPairingCodePanel");
 const codeNode=document.getElementById("eteCubacelPairingCodeValue");
 const expiryNode=document.getElementById("eteCubacelPairingCodeExpiry");
 if(!button||button.disabled)return;
 button.disabled=true;
 button.textContent="Generando código…";
 panel?.classList.add("hidden");
 setEteCubacelAdminMessage("Comprobando tu sesión de administrador y generando un código de un solo uso…");
 try{
  const data=await callEteCubacelAdminApi("create_pairing_code");
  const code=String(data.code||"").trim();
  if(!/^(?:[A-F0-9]{4}-){4}[A-F0-9]{4}$/.test(code))throw new Error("El servidor devolvió un código con formato inesperado.");
  codeNode.textContent=code;
  expiryNode.textContent="Caduca: "+formatEteCubacelDate(data.expires_at)+". Solo puede utilizarse una vez.";
  panel?.classList.remove("hidden");
  setEteCubacelAdminMessage("Código creado. Escríbelo en la app antes de que caduque. Cuando el teléfono se empareje, pulsa «Actualizar teléfonos» para comprobar que aparece como activo; el código se consume en el servidor al utilizarse.");
 }catch(error){
  setEteCubacelAdminMessage(error.message||"No se pudo generar el código.",true);
 }finally{
  button.disabled=false;
  button.textContent="Generar código de emparejamiento";
 }
}
async function copyEteCubacelPairingCode(){
 const code=document.getElementById("eteCubacelPairingCodeValue")?.textContent||"";
 if(!code)return;
 try{
  await navigator.clipboard.writeText(code);
  setEteCubacelAdminMessage("Código copiado. Pégalo únicamente en el teléfono que estás emparejando.");
 }catch(_){
  setEteCubacelAdminMessage("No se pudo copiar automáticamente. Selecciona el código y cópialo manualmente.",true);
 }
}
async function loadEteCubacelDevices(options={}){
 const container=document.getElementById("eteCubacelDevicesList");
 if(!container)return;
 if(!options.quiet)container.textContent="Consultando dispositivos emparejados…";
 try{
  const data=await callEteCubacelAdminApi("list_devices");
  const devices=Array.isArray(data.devices)?data.devices:[];
  container.replaceChildren();
  if(!devices.length){
   container.append(el("p","empty-note","Todavía no hay teléfonos emparejados."));
   return devices;
  }
  devices.forEach(device=>{
   const card=el("article","order-card");
   const heading=el("div","order-toolbar");
   const identity=el("div");
   identity.append(el("strong","","Lector "+String(device.fingerprint||device.device_id||"").slice(0,16)));
   identity.append(el("span",device.status==="active"?"status status-processing":"status status-cancelled",device.status==="active"?"Activo":"Revocado"));
   heading.append(identity);
   card.append(heading);
   card.append(el("p","track-note","Emparejado: "+formatEteCubacelDate(device.paired_at)+" · Última conexión: "+formatEteCubacelDate(device.last_seen_at)));
   if(device.status==="active"){
    const revoke=el("button","secondary-btn","Revocar teléfono");
    revoke.type="button";
    revoke.addEventListener("click",()=>revokeEteCubacelDevice(String(device.device_id||""),revoke));
    card.append(revoke);
   }
   container.append(card);
  });
  return devices;
 }catch(error){
  container.textContent=error.message||"No se pudieron consultar los teléfonos.";
  setEteCubacelAdminMessage(error.message||"No se pudieron consultar los teléfonos.",true);
  return null;
 }
}
async function revokeEteCubacelDevice(deviceId,button){
 if(!deviceId||button?.disabled)return;
 if(!window.confirm("¿Revocar este teléfono? Dejará de poder sincronizar avisos y no podrá conciliar eventos pendientes."))return;
 if(button)button.disabled=true;
 setEteCubacelAdminMessage("Revocando teléfono…");
 try{
  const data=await callEteCubacelAdminApi("revoke_device",{device_id:deviceId});
  if(data.revoked!==true)throw new Error("El servidor no confirmó la revocación. Actualiza la lista antes de continuar.");
  setEteCubacelAdminMessage("Teléfono revocado. Sus futuros avisos ya no podrán sincronizarse.");
  await loadEteCubacelDevices({quiet:true});
 }catch(error){
  setEteCubacelAdminMessage(error.message||"No se pudo revocar el teléfono.",true);
  if(button)button.disabled=false;
 }
}
window.createEteCubacelPairingCode=createEteCubacelPairingCode;
window.copyEteCubacelPairingCode=copyEteCubacelPairingCode;
window.loadEteCubacelDevices=loadEteCubacelDevices;
window.revokeEteCubacelDevice=revokeEteCubacelDevice;

function callCentralOneAdminApi(action,extra={}){
 if(typeof db==="undefined"||!db?.functions?.invoke)throw new Error("La conexión administrativa no está disponible. Inicia sesión de nuevo.");
 return db.functions.invoke("central-one-order",{body:{action,...extra}});
}
function maskPaymentSender(value){
 const digits=String(value||"").replace(/\D/g,"");
 return digits.length?"•••• "+digits.slice(-4):"No disponible";
}
function paymentEventDate(value){
 if(!value)return "Fecha no disponible";
 const date=new Date(value);
 return Number.isFinite(date.getTime())?date.toLocaleString("es-CU",{dateStyle:"short",timeStyle:"short"}):"Fecha no disponible";
}
function paymentEventCard(title,details){
 const card=el("article","order-card");
 card.append(el("strong","",title));
 details.forEach(value=>{if(value)card.append(el("p","track-note",value));});
 return card;
}
function paymentDuplicateCaseLabel(row){
 const type=String(row?.case_type||"");
 if(type==="same_account_duplicate")return "Pago asignado al pedido más antiguo; pedido duplicado en revisión";
 if(type==="cross_account_collision")return "Coincidencia de pago entre cuentas diferentes; revisión obligatoria";
 return "Referencia de pago ya utilizada; no se autoriza otra recarga";
}
function notifyNewPaymentDuplicateCases(rows){
 const cases=(Array.isArray(rows)?rows:[]).filter(row=>row&&row.status==="open"&&row.case_id);
 let seen=[];
 try{seen=JSON.parse(localStorage.getItem("castle_payment_duplicate_cases_seen")||"[]");if(!Array.isArray(seen))seen=[];}catch(_){seen=[];}
 const fresh=cases.filter(row=>!seen.includes(String(row.case_id)));
 if(!fresh.length)return;
 try{localStorage.setItem("castle_payment_duplicate_cases_seen",JSON.stringify([...seen,...fresh.map(row=>String(row.case_id))].slice(-500));}catch(_){}
 fresh.forEach(row=>{
  const title="Alerta de pago duplicado";
  const message=paymentDuplicateCaseLabel(row)+". Revisa los pedidos "+(row.primary_order_code||"asociado")+".";
  if(typeof window.showPaymentAlertToast==="function")window.showPaymentAlertToast(title+" — "+message);
  if("Notification" in window&&Notification.permission==="granted"){
   try{new Notification("Tienda El Castillo: "+title,{body:message,icon:"./assets/el-castillo-logo.webp",tag:"castle-payment-duplicate-"+String(row.case_id)});}catch(_){}
  }
 });
}
function renderPaymentDuplicateCases(container,cases){
 if(!container)return;
 container.replaceChildren();
 const rows=(Array.isArray(cases)?cases:[]).filter(row=>row&&row.status==="open").slice(0,100);
 if(!rows.length){
  container.append(el("p","empty-note","No hay casos de pagos duplicados pendientes de revisión."));
  return;
 }
 rows.forEach(row=>{
  const card=el("article","order-card");
  const title=el("strong","",paymentDuplicateCaseLabel(row));
  card.append(title);
  if(row.customer_name)card.append(el("p","track-note","Cuenta: "+String(row.customer_name)+(row.customer_email?" · "+String(row.customer_email):"")));
  if(row.primary_order_code)card.append(el("p","track-note","Pedido que conserva la prioridad: "+String(row.primary_order_code)));
  const candidates=Array.isArray(row.candidate_orders)?row.candidate_orders:[];
  if(candidates.length){
   const list=el("div","track-note");
   list.append(el("strong","","Pedidos implicados"));
   candidates.forEach(order=>{
    const label=String(order.order_code||order.order_id||"Pedido sin código")+" · "+String(order.status||"estado no disponible");
    list.append(el("p","",label));
   });
   card.append(list);
  }
  if(row.reason)card.append(el("p","track-note","Motivo técnico: "+String(row.reason)));
  const action=el("button","secondary-btn","Marcar revisado");
  action.type="button";
  action.addEventListener("click",async()=>{
   if(action.disabled)return;
   action.disabled=true;action.textContent="Guardando…";
   try{
    await callEteCubacelAdminApi("resolve_duplicate_case",{case_id:String(row.case_id),resolution:"reviewed"});
    await loadPaymentEventInbox({quiet:true});
   }catch(error){
    if(typeof window.showPaymentAlertToast==="function")window.showPaymentAlertToast("No se pudo cerrar el caso: "+(error?.message||"error de conexión"));
   }finally{
    action.disabled=false;action.textContent="Marcar revisado";
   }
  });
  card.append(action);
  container.append(card);
 });
}
function renderPaymentEventList(container,events,kind){
 if(!container)return;
 container.replaceChildren();
 const rows=Array.isArray(events)?events.slice(0,100):[];
 if(!rows.length){
  container.append(el("p","empty-note","No hay notificaciones registradas en esta bandeja."));
  return;
 }
 rows.forEach(event=>{
  const amount=Number(event.amount);
  const amountText=Number.isFinite(amount)?amount.toLocaleString("es-CU",{maximumFractionDigits:2})+" "+String(event.currency||""):"Importe no disponible";
  const reference=kind==="transfer"?String(event.transaction_reference||"").trim():"";
  const sender=event.sender_last4?"•••• "+String(event.sender_last4):"No disponible";
  const date=paymentEventDate(event.posted_at||event.operation_date||event.received_at);
  const status=String(event.status||"Estado no disponible");
  const match=String(event.match_reason||"");
  const order=String(event.order_code||"");
  const credit=kind==="transfer"?(event.credit_verified===true?"Abono verificado":"Abono aún no verificado"):"";
  const details=[
   "Importe: "+amountText,
   "Remitente: "+sender,
   "Fecha: "+date,
   "Estado: "+status,
   match?"Conciliación: "+match:"",
   reference?"Referencia: "+reference:"",
   kind==="transfer"&&event.recipient_bank?"Banco receptor: "+String(event.recipient_bank):"",
   kind==="transfer"&&event.recipient_last_four?"Cuenta receptora terminada en "+String(event.recipient_last_four):"",
   credit,
   order?"Pedido: "+order:(event.order_id||event.candidate_order_id)?"Pedido asociado: "+String(event.order_id||event.candidate_order_id):"Sin pedido asociado",
  ];
  container.append(paymentEventCard(amountText,details));
 });
}
async function loadPaymentEventInbox(options={}){
 const ete=document.getElementById("paymentEventInboxEte");
 const transfer=document.getElementById("paymentEventInboxTransfer");
 if(!ete||!transfer)return;
 if(!options.quiet){
  ete.textContent="Consultando notificaciones…";
  transfer.textContent="Consultando notificaciones…";
 }
 try{
  const data=await callEteCubacelAdminApi("list_payment_events");
  if(data?.ok!==true)throw new Error(data?.message||"El servidor no confirmó la consulta de notificaciones.");
  renderPaymentEventList(ete,data.ete_events,"ete");
  renderPaymentEventList(transfer,data.transfer_events,"transfer");
  const duplicateCases=document.getElementById("paymentDuplicateCases");
  renderPaymentDuplicateCases(duplicateCases,data.duplicate_cases);
  notifyNewPaymentDuplicateCases(data.duplicate_cases);
 }catch(error){
  ete.textContent=error.message||"No se pudieron consultar los eventos ETECSA.";
  transfer.textContent=error.message||"No se pudieron consultar los eventos Transfermóvil.";
 }
}
async function loadPaymentOperationsPanel(options={}){
 const status=document.getElementById("centralOneDispatchStatus");
 const reason=document.getElementById("centralOneDispatchUpdated");
 if(!status)return;
 try{
  const {data,error}=await callCentralOneAdminApi("dispatch_control_get");
  if(error)throw new Error(error.message||"No se pudo consultar el control de despacho.");
  if(!data||data.ok!==true||typeof data.paused!=="boolean")throw new Error(data?.message||"El estado del despacho no está disponible.");
  status.className=data.paused?"msg is-error":"msg is-success";
  status.textContent=data.paused?"Despacho automático PAUSADO":"Despacho automático ACTIVO";
  if(reason){
   reason.textContent=data.paused
    ?"Motivo: "+String(data.reason||"No especificado")+". Último cambio: "+paymentEventDate(data.updated_at)
    :"Último cambio: "+paymentEventDate(data.updated_at);
  }
  const pauseButton=document.getElementById("centralOneDispatchPause");
  const resumeButton=document.getElementById("centralOneDispatchResume");
  if(pauseButton)pauseButton.disabled=data.paused;
  if(resumeButton)resumeButton.disabled=!data.paused;
 }catch(error){
  status.className="msg is-error";
  status.textContent=error.message||"No se pudo confirmar el estado del despacho.";
  const reasonText=document.getElementById("centralOneDispatchUpdated");
  if(reasonText)reasonText.textContent="Por seguridad, no se puede asumir que el despacho está pausado o activo.";
  const pauseButton=document.getElementById("centralOneDispatchPause");
  const resumeButton=document.getElementById("centralOneDispatchResume");
  if(pauseButton)pauseButton.disabled=true;
  if(resumeButton)resumeButton.disabled=true;
 }
 await loadPaymentEventInbox({quiet:true});
}
function setupPaymentOperationsPanel(panel){
 if(!panel||panel.querySelector("#paymentOperationsPanel"))return;
 const section=el("section","wallet-panel");
 section.id="paymentOperationsPanel";
 section.style.marginTop="18px";
 section.append(el("h3","","Control operativo de pagos"));
 section.append(el("p","subtle","Supervisa las notificaciones recibidas y detén nuevas recargas automáticas ante cualquier incidencia."));
 const status=el("p","msg is-info","Consultando el estado del despacho…");
 status.id="centralOneDispatchStatus";
 status.setAttribute("role","status");
 status.setAttribute("aria-live","polite");
 section.append(status);
 const updated=el("p","track-note","El estado y la última modificación aparecerán aquí.");
 updated.id="centralOneDispatchUpdated";
 section.append(updated);
 const reasonField=el("div","field");
 const reasonLabel=el("label","","Motivo de la pausa (obligatorio)");
 const reasonInput=document.createElement("textarea");
 reasonInput.id="centralOneDispatchReason";
 reasonInput.rows=2;
 reasonInput.maxLength=300;
 reasonInput.placeholder="Ej.: notificaciones retrasadas, saldo del proveedor por verificar…";
 reasonInput.setAttribute("aria-label","Motivo de la pausa del despacho");
 reasonField.append(reasonLabel,reasonInput);
 section.append(reasonField);
 const actions=el("div","field-row");
 const pause=el("button","primary-btn","Pausar nuevas recargas");
 pause.id="centralOneDispatchPause";
 pause.type="button";
 pause.addEventListener("click",()=>setCentralOneDispatchPaused(true,pause));
 const resume=el("button","secondary-btn","Reanudar recargas");
 resume.id="centralOneDispatchResume";
 resume.type="button";
 resume.addEventListener("click",()=>setCentralOneDispatchPaused(false,resume));
 actions.append(pause,resume);
 section.append(actions);
 section.append(el("p","track-note","La pausa impide iniciar nuevos envíos. Una solicitud que ya estuviera en curso en Central One antes de activarla podría terminar; las órdenes ya enviadas seguirán consultándose."));
 const message=el("p","msg","");
 message.id="centralOneDispatchActionMessage";
 message.setAttribute("role","status");
 message.setAttribute("aria-live","polite");
 section.append(message);
 const refresh=el("button","secondary-btn","Actualizar eventos y estado");
 refresh.type="button";
 refresh.addEventListener("click",()=>loadPaymentOperationsPanel());
 section.append(refresh);
 const duplicatePanel=el("section","wallet-panel");
 duplicatePanel.append(el("h4","","Alertas de pagos duplicados"));
 const duplicateList=el("div","");
 duplicateList.id="paymentDuplicateCases";
 duplicatePanel.append(duplicateList);
 section.append(duplicatePanel);
 const grid=el("div","wallet-panel-grid");
 const etePanel=el("section","wallet-panel");
 etePanel.append(el("h4","","Avisos ETECSA"));
 const eteList=el("div","");
 eteList.id="paymentEventInboxEte";
 etePanel.append(eteList);
 const transferPanel=el("section","wallet-panel");
 transferPanel.append(el("h4","","Transfermóvil / PAGOxMOVIL"));
 const transferList=el("div","");
 transferList.id="paymentEventInboxTransfer";
 transferPanel.append(transferList);
 grid.append(etePanel,transferPanel);
 section.append(grid);
 panel.append(section);
}
async function setCentralOneDispatchPaused(paused,button){
 if(button?.disabled)return;
 const status=document.getElementById("centralOneDispatchActionMessage");
 const reasonNode=document.getElementById("centralOneDispatchReason");
 const reason=String(reasonNode?.value||"").trim();
 if(paused&&(reason.length<5||reason.length>300)){
  if(status){status.className="msg is-error";status.textContent="Escribe un motivo de entre 5 y 300 caracteres.";}
  return;
 }
 if(!paused&&!window.confirm("¿Reanudar las recargas automáticas? Comprueba primero que las notificaciones y el saldo del proveedor estén correctos."))return;
 if(button)button.disabled=true;
 if(status){status.className="msg is-info";status.textContent=paused?"Solicitando pausa del despacho…":"Solicitando reanudación…";}
 try{
  const {data,error}=await callCentralOneAdminApi("dispatch_control_set",{paused,reason:paused?reason:null});
  if(error)throw new Error(error.message||"No se pudo guardar el cambio.");
  if(!data||data.ok!==true||data.paused!==paused)throw new Error(data?.message||"El servidor no confirmó el cambio del despacho.");
  if(status){status.className="msg is-success";status.textContent=paused?"Despacho pausado. No se iniciarán nuevas recargas.":"Despacho reanudado. Las colas podrán continuar.";}
  if(paused&&reasonNode)reasonNode.value="";
  await loadPaymentOperationsPanel({quiet:true});
 }catch(error){
  if(status){status.className="msg is-error";status.textContent=error.message||"No se pudo cambiar el control de despacho.";}
 }finally{
  if(button)button.disabled=false;
  await loadPaymentOperationsPanel({quiet:true});
 }
}

function refreshCheckoutButton(){
 const button=document.getElementById("placeOrderBtn");if(!button)return;
 const checkoutSubmitting=window.__castleCheckoutSubmitting===true;
 const productId=document.getElementById("product")?.value||"";
 const product=(typeof products!=="undefined"?products:[]).find(p=>String(p.id)===String(productId));
 const player=(document.getElementById("player")?.value||"").trim();
 const method=document.getElementById("payment")?.value||"";
 const isWallet=method==="Saldo de Tienda El Castillo";
 const proof=document.getElementById("paymentProof")?.files?.[0]||null;
 const reference=(document.getElementById("reference")?.value||"").trim();
 const senderPhone=(document.getElementById("senderPhone")?.value||"").trim();
 const senderDigits=senderPhone.replace(/\D/g,"");
 const consent=document.getElementById("privacyConsent")?.checked===true;
  const validationTarget=typeof currentPlayerTarget==="function"?currentPlayerTarget(product):player;
  const verified=!product?.provider_product_id||(typeof isPlayerValidationCurrent==="function"?isPlayerValidationCurrent(product.id,validationTarget):(typeof validatedPlayerCheckout!=="undefined"&&validatedPlayerCheckout&&validatedPlayerCheckout.productId===String(product.id)&&validatedPlayerCheckout.playerId===validationTarget));
 const validFile=isWallet||(Boolean(proof)&&typeof validateProofFile==="function"&&!validateProofFile(proof));
 const cupSubmethod=method==="Transferencia CUP"&&typeof checkoutPaymentSubmethod!=="undefined"?String(checkoutPaymentSubmethod||""):"";
 const hasCupSubmethod=method==="Transferencia CUP";
 const submethodReady=!hasCupSubmethod||(typeof checkoutPaymentSubmethod==="undefined"&&typeof isTransferCupSubmethodReady!=="function")||(typeof isTransferCupSubmethodReady==="function"&&isTransferCupSubmethodReady(cupSubmethod));
 const shortReference=hasCupSubmethod&&["transfermovil","enzona"].includes(cupSubmethod);
 const needsReference=method==="USDT"||shortReference||(hasCupSubmethod&&cupSubmethod==="mitransfer");
 const optionalReference=hasCupSubmethod&&cupSubmethod==="banca_remota";
 const needsSender=method==="Saldo móvil"||(hasCupSubmethod&&cupSubmethod==="transfermovil");
 const validReference=method==="USDT"?/^[a-f0-9]{64}$/i.test(reference):shortReference?/^[A-Z0-9]{8,32}$/.test(reference):needsReference?(reference.length>=3&&reference.length<=100):optionalReference?!reference:true;
 const validSender=typeof cubaMobileNational==="function"?Boolean(cubaMobileNational(senderPhone)):/^\+?[0-9\s().-]+$/.test(senderPhone)&&senderDigits.length>=8&&senderDigits.length<=15;
 const senderOptionalValid=!hasCupSubmethod||cupSubmethod!=="transfermovil"||!senderPhone||validSender;
 const price=typeof priceForMethod==="function"&&product?Number(priceForMethod(product,method)):0;
 const methodReady=isWallet?Boolean(typeof currentUser!=="undefined"&&currentUser):typeof isPaymentMethodReady==="function"?isPaymentMethodReady(method):typeof paymentMethods!=="undefined"&&paymentMethods.some(item=>item.name===method&&item.active===true&&String(item.instructions||"").trim().length>0);
 const walletBalance=typeof walletBalanceUSD!=="undefined"?Number(walletBalanceUSD):0;
 const enoughWallet=!isWallet||walletBalance>=price;
 const ready=Boolean(product&&player.length>=3&&player.length<=64&&verified&&methodReady&&submethodReady&&validFile&&(!needsReference||validReference)&&(!needsSender||validSender)&&senderOptionalValid&&enoughWallet&&consent&&price>0);
 button.disabled=checkoutSubmitting||!ready;
 button.textContent=checkoutSubmitting?"Comprobando pedido…":ready?(isWallet?"Comprar con saldo de tienda":"Ya transferí · Enviar a revisión"):!verified?"Primero verifica tu ID de jugador":!methodReady?"Este método de pago no está disponible":isWallet&&!enoughWallet?"Saldo USD insuficiente":!validFile?"Adjunta la captura del comprobante":needsReference&&!validReference?(method==="USDT"?"Escribe el TxID completo de 64 caracteres":"Escribe el N.º de transacción completo"):needsSender&&!validSender?"Escribe los 8 dígitos de tu móvil cubano (debe empezar por 5)":!consent?"Acepta la política y los términos":"Completa los datos del pedido";
}
function installCheckoutFlow(){
 // La compra se dispara directamente desde cada tarjeta y su botón; no interceptamos el toque global.
 ["player","playerZone","paymentProof","reference","senderPhone","payment","privacyConsent"].forEach(id=>{
  const node=document.getElementById(id);if(!node||node.dataset.checkoutGate==="1")return;
  node.dataset.checkoutGate="1";
  node.addEventListener("input",refreshCheckoutButton);
  node.addEventListener("change",refreshCheckoutButton);
 });
 if(typeof window.openCheckout==="function"&&!window.openCheckout.__checkoutGateWrapped){
  const original=window.openCheckout;
  const wrapped=function(){const result=original.apply(this,arguments);refreshCheckoutButton();return result;};
  wrapped.__checkoutGateWrapped=true;window.openCheckout=wrapped;
 }
 if(typeof window.validatePlayerId==="function"&&!window.validatePlayerId.__checkoutGateWrapped){
  const original=window.validatePlayerId;
  const wrapped=async function(){const result=await original.apply(this,arguments);refreshCheckoutButton();return result;};
  wrapped.__checkoutGateWrapped=true;window.validatePlayerId=wrapped;
 }
 if(typeof window.resetPlayerValidation==="function"&&!window.resetPlayerValidation.__checkoutGateWrapped){
  const original=window.resetPlayerValidation;
  const wrapped=function(){const result=original.apply(this,arguments);refreshCheckoutButton();return result;};
  wrapped.__checkoutGateWrapped=true;window.resetPlayerValidation=wrapped;
 }
 if(typeof window.previewPaymentProof==="function"&&!window.previewPaymentProof.__checkoutGateWrapped){
  const original=window.previewPaymentProof;
  const wrapped=function(){const result=original.apply(this,arguments);refreshCheckoutButton();return result;};
  wrapped.__checkoutGateWrapped=true;window.previewPaymentProof=wrapped;
 }
}

function installPaymentDuplicateCasePolling(){
 if(window.__castlePaymentDuplicateCasePolling)return;
 window.__castlePaymentDuplicateCasePolling=true;
 window.setInterval(()=>{
  if(document.visibilityState!=="visible")return;
  if(typeof currentProfile==="undefined"||currentProfile?.role!=="admin")return;
  if(!document.getElementById("paymentDuplicateCases"))return;
  loadPaymentEventInbox({quiet:true});
 },30000);
}
function start(){initAdminLayout();installCheckoutFlow();installOrderRefreshFilter();installWalletDepositRefreshFilter();installViewHook();installPaymentDuplicateCasePolling();if(document.getElementById("allorders"))applyOrderFilter(activeOrderFilter);applyWalletDepositFilter("all");refreshCheckoutButton();}
if(document.readyState==="loading")document.addEventListener("DOMContentLoaded",start);else start();
window.updateCheckoutSubmitState=refreshCheckoutButton;
window.showAdminSection=showAdminSection;
window.applyAdminOrderFilter=applyOrderFilter;
})();