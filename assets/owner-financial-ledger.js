(function(){
"use strict";
const $ = (id) => document.getElementById(id);
const text = (node,value) => { if(node) node.textContent = value == null ? "" : String(value); };
const adminReady = () => { if(typeof currentProfile === "undefined" || currentProfile?.role !== "admin")return false; return typeof currentUser !== "undefined" && Boolean(currentUser) && typeof db !== "undefined" && Boolean(db); };

function normalizeDecimalInput(value){
 const raw=String(value??"").trim().replace(/\s+/g,"");
 if(!raw || /[eE+-]/.test(raw))return null;
 if(raw.includes(",") && raw.includes("."))return null;
 const normalized=raw.replace(",",".");
 if(!/^[0-9]{1,16}(?:\.[0-9]{1,8})?$/.test(normalized))return null;
 const parts=normalized.split(".");
 const integer=parts[0].replace(/^0+(?=\d)/,"");
 return integer+(parts.length>1?"."+parts[1]:"");
}
function formatDecimalExact(value){
 const raw=String(value??"").trim();
 if(!/^-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?$/.test(raw))return "—";
 const negative=raw.startsWith("-");
 const unsigned=negative?raw.slice(1):raw;
 const parts=unsigned.split(".");
 const integer=parts[0].replace(/\B(?=(\d{3})+(?!\d))/g,".");
 const fraction=(parts[1]||"").replace(/0+$/,"");
 return (negative?"-":"")+integer+(fraction?","+fraction:"");
}
function buildEntryPlan(input){
 const value=input||{};
 const type=String(value.type||"");
 const source=value.sourceAccount||null;
 const destination=value.destinationAccount||null;
 const sourceAmount=normalizeDecimalInput(value.sourceAmount);
 const destinationAmount=normalizeDecimalInput(value.destinationAmount);
 const fail=(error)=>({entries:[],error});
 const make=(account,direction,amount)=>({
  account_id:String(account.id),
  direction,
  amount,
  asset_code:String(account.asset_code)
 });
 if(type==="opening_balance"||type==="income"){
  if(!destination||!destinationAmount)return fail("Selecciona la cuenta y el importe de entrada.");
  return {entries:[make(destination,"in",destinationAmount)],error:null};
 }
 if(type==="expense"||type==="fee"){
  if(!source||!sourceAmount)return fail("Selecciona la cuenta y el importe de salida.");
  return {entries:[make(source,"out",sourceAmount)],error:null};
 }
 if(type==="adjustment"){
  const account=source;
  const amount=sourceAmount;
  if(!account||!amount)return fail("Selecciona la cuenta y el importe del ajuste.");
  return {entries:[make(account,value.adjustmentDirection==="out"?"out":"in",amount)],error:null};
 }
 if(!source||!destination||!sourceAmount||!destinationAmount)return fail("Selecciona ambas cuentas e importes.");
 if(source.id===destination.id)return fail("Elige dos cuentas diferentes.");
 if(["transfer","provider_topup"].includes(type)){
  if(source.asset_code!==destination.asset_code)return fail("Una transferencia interna debe conservar la misma unidad.");
  if(sourceAmount!==destinationAmount)return fail("Una transferencia interna debe conservar el mismo importe.");
  return {entries:[make(source,"out",sourceAmount),make(destination,"in",destinationAmount)],error:null};
 }
 if(type==="conversion"){
  if(source.asset_code===destination.asset_code)return fail("Una conversión debe cambiar de unidad.");
  return {entries:[make(source,"out",sourceAmount),make(destination,"in",destinationAmount)],error:null};
 }
 if(type==="mobile_resale"){
  if(source.asset_code!=="MOBILE"||destination.asset_code!=="CUP")return fail("La venta de saldo móvil debe convertir Cubacel en CUP.");
  return {entries:[make(source,"out",sourceAmount),make(destination,"in",destinationAmount)],error:null};
 }
 if(type==="customer_liability"){
  if(source.account_kind==="customer_liability"||destination.account_kind!=="customer_liability")return fail("Selecciona primero la cuenta que recibe el dinero y como destino la obligación de Coronas.");
  return {entries:[make(source,"in",sourceAmount),make(destination,"in",destinationAmount)],error:null};
 }
 if(type==="refund"){
  if(source.account_kind!=="customer_liability"||destination.account_kind==="customer_liability")return fail("Selecciona la obligación de Coronas y la cuenta desde la que sale la devolución.");
  return {entries:[make(source,"out",sourceAmount),make(destination,"out",destinationAmount)],error:null};
 }
 return fail("El tipo de movimiento no está admitido.");
}

function stableIdempotencyKey(form,payload){
 const fingerprint=JSON.stringify(payload);
 if(!form.dataset.ownerFinancePayloadFingerprint||
    form.dataset.ownerFinancePayloadFingerprint!==fingerprint||
    !form.dataset.ownerFinanceIdempotencyKey){
  form.dataset.ownerFinancePayloadFingerprint=fingerprint;
  form.dataset.ownerFinanceIdempotencyKey=randomId();
 }
 return form.dataset.ownerFinanceIdempotencyKey;
}
function clearIdempotencyKey(form){
 delete form.dataset.ownerFinancePayloadFingerprint;
 delete form.dataset.ownerFinanceIdempotencyKey;
}
function buildBalanceDisplay(row){
 const value=row||{};
 const accountClass=String(value.account_class||"");
 const balanceSheet=["asset","liability","equity","clearing"].includes(accountClass);
 const resultAccount=["revenue","cost_of_sales","expense"].includes(accountClass);
 const hasLegacy=value.has_unvalued_v1_history===true;
 const allRatesConfirmed=value.all_v2_rates_confirmed!==false;
 const functionComplete=value.functional_balance_complete===true;
 let functionalAmount=null;
 let functionalLabel="Valoración funcional no disponible";
 let functionalStatus="";
 if(hasLegacy){
  functionalStatus="Incompleta: el historial v1 contiene movimientos sin tasa histórica.";
 }else if(!allRatesConfirmed){
  functionalStatus="Incompleta: hay tasas parciales o estimadas.";
 }else if(balanceSheet&&!functionComplete){
  functionalStatus=value.functional_balance_status==="incomplete_missing_opening_balance"
   ?"Falta registrar el saldo inicial real de esta cuenta."
   :"Saldo funcional incompleto; requiere conciliación.";
 }else if(balanceSheet&&functionComplete){
  functionalAmount=formatDecimalExact(value.calculated_functional_balance_usdt??"0");
  functionalLabel="Saldo equivalente en USDT";
  functionalStatus="Valoración funcional completa con tasas confirmadas.";
 }else if(resultAccount){
  functionalAmount=formatDecimalExact(value.calculated_functional_balance_usdt??"0");
  functionalLabel="Acumulado v2 en USDT";
  functionalStatus="Solo asientos v2 con tasas confirmadas; no representa por sí solo el beneficio neto.";
 }else{
  functionalStatus="Cuenta sin clasificación contable para valoración funcional.";
 }
 const nativeStatus=balanceSheet&&!value.opening_balance_recorded_at
  ?"Sin saldo inicial real: el saldo nativo es parcial."
  :hasLegacy
   ?"Incluye movimientos históricos v1 sin valoración funcional."
   :"Saldo nativo calculado; debe contrastarse con una observación externa.";
 return {
  nativeAmount:formatDecimalExact(value.calculated_native_balance??"0"),
  nativeStatus,
  functionalAmount,
  functionalLabel,
  functionalStatus,
  observedAmount:value.latest_observed_balance===null||value.latest_observed_balance===undefined
   ?null:formatDecimalExact(value.latest_observed_balance),
 };
}
window.castleOwnerFinanceUtils={normalizeDecimalInput,formatDecimalExact,buildEntryPlan,buildBalanceDisplay,stableIdempotencyKey,clearIdempotencyKey};

let panelRoot=null;
let accounts=[];
let latestBalances=[];
let recentTransactions=[];
let ownerFinanceQueueOffset=0;
const OWNER_FINANCE_QUEUE_PAGE_SIZE=50;
let ownerFinanceQueueHasMore=false;

function node(tag,className,label){
 const element=document.createElement(tag);
 if(className)element.className=className;
 if(label!==undefined)element.textContent=label;
 return element;
}
function field(labelText,input,id){
 const wrapper=node("label","owner-finance-field");
 wrapper.append(node("span","",labelText));
 if(id)input.id=id;
 wrapper.append(input);
 return wrapper;
}
function input(type,id,placeholder,value){
 const n=node("input");
 n.type=type;n.id=id;
 if(placeholder)n.placeholder=placeholder;
 if(value!==undefined)n.value=value;
 return n;
}
function select(id,options){
 const n=node("select");n.id=id;
 for(const item of options){
  const option=node("option","",item.label);
  option.value=item.value;n.append(option);
 }
 return n;
}
function button(label,kind,handler){
 const n=node("button","owner-finance-button "+(kind||"secondary"),label);
 n.type="button";n.addEventListener("click",handler);return n;
}
function status(id,message,kind){
 const n=$(id);if(!n)return;
 n.className="owner-finance-message"+(kind?" is-"+kind:"");
 text(n,message);
}
function amountInput(id){
 const n=input("text",id,"Ej. 1200,50");
 n.inputMode="decimal";n.autocomplete="off";n.spellcheck=false;
 return n;
}
function accountOptionLabel(a){
 return a.name+" · "+a.asset_code+" · "+(a.is_active?"activa":"inactiva");
}
function addAccountOptions(target,includeInactive){
 if(!target)return;
 target.replaceChildren();
 const empty=node("option","","Selecciona una cuenta…");
 empty.value="";target.append(empty);
 accounts.filter(a=>includeInactive||a.is_active).forEach(a=>{
  const option=node("option","",accountOptionLabel(a));option.value=a.account_id||a.id;target.append(option);
 });
}
function getAccount(id){return accounts.find(a=>String(a.account_id||a.id)===String(id))||null;}
function localDateTimeValue(){
 const date=new Date();
 const local=new Date(date.getTime()-date.getTimezoneOffset()*60000);
 return local.toISOString().slice(0,16);
}
function initOwnerFinancialLedgerPanel(admin){
 if(!admin||admin.querySelector('[data-admin-section="finance"]'))return;
 panelRoot=node("section","panel admin-section-panel owner-finance-panel");
 panelRoot.dataset.adminSection="finance";
 panelRoot.append(node("div","admin-kicker","CONTROL INTERNO DEL NEGOCIO"));
 panelRoot.append(node("h2","","Libro financiero del propietario"));
 panelRoot.append(node("p","subtle","Registra por separado CUP, Cubacel, QUSD, USDT, Central One y las obligaciones en Coronas. Los saldos calculados no se presentan como confirmados si faltan saldos iniciales o una conciliación."));
 const warning=node("div","owner-finance-notice","Este libro es independiente de la cartera de Coronas de los clientes. El diario v2 conserva importes nativos y valoración histórica en USDT. Las cifras incompletas se marcan y no se presentan como beneficio confirmado. El módulo no compra, retira, transfiere dinero ni confirma pedidos.");
 panelRoot.append(warning);

 const queueSection=node("section","owner-finance-section owner-finance-queue");
 const queueToolbar=node("div","owner-finance-queue-toolbar");
 const queueHeading=node("div");
 queueHeading.append(node("h3","","Pagos externos · revisión contable"));
 queueHeading.append(node("p","subtle","Consulta de solo lectura para pagos recibidos por saldo móvil y Transfermóvil. No confirma pagos, no contabiliza movimientos y no envía pedidos."));
 const queueRefresh=button("Actualizar cola","secondary",()=>loadOwnerFinancialQueue({reset:true}));
 queueRefresh.id="ownerFinanceQueueRefresh";
 queueToolbar.append(queueHeading,queueRefresh);
 queueSection.append(queueToolbar);

 const queueKpis=node("div","owner-finance-queue-kpis");
 [
  ["eligible_payment","Elegibles para revisión"],
  ["manual_review","Revisión manual"],
  ["delivery_ready","Entrega completada"],
  ["delivery_pending","Entrega pendiente"]
 ].forEach(([key,label])=>{
  const card=node("article","owner-finance-queue-kpi");
  card.append(node("span","",label));
  const value=node("strong","","—");
  value.dataset.queueCount=key;
  card.append(value);
  queueKpis.append(card);
 });
 queueSection.append(queueKpis);
 const queueStatus=node("p","owner-finance-queue-status","La cola se carga al abrir este apartado.");
 queueStatus.id="ownerFinanceQueueStatus";
 queueSection.append(queueStatus);
 const queueList=node("div","owner-finance-queue-list");
 queueList.id="ownerFinanceQueueList";
 queueList.append(node("p","empty-note","Pulsa «Actualizar cola» para consultar los registros."));
 queueSection.append(queueList);
 const queuePagination=node("div","owner-finance-queue-pagination");
 const queuePrevious=button("← Anterior","secondary",()=>loadOwnerFinancialQueue({offset:Math.max(0,ownerFinanceQueueOffset-OWNER_FINANCE_QUEUE_PAGE_SIZE)}));
 queuePrevious.id="ownerFinanceQueuePrevious";
 queuePrevious.disabled=true;
 const queuePageLabel=node("span","owner-finance-queue-page-label","Página 1");
 queuePageLabel.id="ownerFinanceQueuePageLabel";
 const queueNext=button("Siguiente →","secondary",()=>loadOwnerFinancialQueue({offset:ownerFinanceQueueOffset+OWNER_FINANCE_QUEUE_PAGE_SIZE}));
 queueNext.id="ownerFinanceQueueNext";
 queueNext.disabled=true;
 queuePagination.append(queuePrevious,queuePageLabel,queueNext);
 queueSection.append(queuePagination);
 panelRoot.append(queueSection);
 const top=node("div","owner-finance-section");
 top.append(node("div","owner-finance-section-heading","Cuentas y saldos"));
 top.append(node("p","subtle","Saldo nativo calculado y valoración funcional en USDT cuando la apertura, el historial y las tasas están completos. El saldo observado se muestra aparte y no reescribe el libro."));
 top.append(node("div","owner-finance-account-grid","Cargando cuentas…"));
 top.querySelector(".owner-finance-account-grid").id="ownerFinanceAccounts";
 panelRoot.append(top);

 const accountSection=node("section","owner-finance-section");
 accountSection.append(node("h3","","Añadir cuenta"));
 accountSection.append(node("p","subtle","Crea cuentas distintas cuando necesites separar bancos, wallets o fuentes."));
 const accountForm=node("form","owner-finance-form");
 accountForm.id="ownerFinanceAccountForm";
 const accountName=input("text","ownerFinanceAccountName","Ej. Banco adicional");
 accountName.required=true;accountName.maxLength=100;
 const accountCode=input("text","ownerFinanceAccountCode","Código interno");
 accountCode.required=true;accountCode.maxLength=64;
 const accountAsset=select("ownerFinanceAccountAsset",[
  {value:"CUP",label:"CUP bancario"},{value:"MOBILE",label:"Saldo móvil Cubacel"},{value:"QUSD",label:"QUSD QvaPay"},{value:"USDT",label:"USDT"},{value:"CORONA",label:"Coronas (obligación)"}
 ]);
 const accountKind=select("ownerFinanceAccountKind",[
  {value:"cash",label:"Efectivo / cuenta CUP"},{value:"mobile_credit",label:"Crédito móvil"},{value:"payment_wallet",label:"Wallet de pago"},{value:"prepaid_balance",label:"Prepago de proveedor"},{value:"customer_liability",label:"Obligación con clientes"},{value:"other",label:"Otra cuenta"}
 ]);
 accountForm.append(field("Nombre",accountName),field("Código",accountCode),field("Unidad",accountAsset),field("Tipo",accountKind));
 const accountButton=node("button","owner-finance-button primary","Crear cuenta");accountButton.type="submit";
 accountForm.append(accountButton,node("p","owner-finance-message",""));accountForm.lastChild.id="ownerFinanceAccountMessage";
 accountSection.append(accountForm);panelRoot.append(accountSection);

 const movementSection=node("section","owner-finance-section");
 movementSection.append(node("h3","","Movimiento histórico (v1)"));
 movementSection.append(node("p","subtle owner-finance-v1-warning","Este formulario conserva el registro antiguo sin valoración funcional en USDT. Úsalo solo para documentar movimientos históricos anteriores al diario v2. No lo uses para contabilizar nuevas ventas, costes, conversiones ni gastos del negocio; el formulario contable v2 se habilitará por separado."));
 const movementForm=node("form","owner-finance-form");
 movementForm.id="ownerFinanceMovementForm";
 const type=select("ownerFinanceType",[
  {value:"opening_balance",label:"Saldo inicial"},{value:"income",label:"Entrada de dinero"},{value:"expense",label:"Gasto"},{value:"fee",label:"Comisión"},{value:"transfer",label:"Transferencia entre cuentas propias"},{value:"conversion",label:"Conversión / compra entre unidades"},{value:"provider_topup",label:"Enviar saldo a Central One"},{value:"mobile_resale",label:"Venta de saldo móvil"},{value:"customer_liability",label:"Obligación por Coronas de clientes"},{value:"refund",label:"Devolución de Coronas"},{value:"adjustment",label:"Ajuste documentado"}
 ]);
 const description=input("text","ownerFinanceDescription","Ej. Compra P2P de QUSD");
 description.required=true;description.maxLength=240;
 const occurred=input("datetime-local","ownerFinanceOccurredAt","",localDateTimeValue());occurred.required=true;
 movementForm.append(field("Tipo de operación",type),field("Descripción",description),field("Fecha y hora",occurred));
 const legs=node("div","owner-finance-legs");
 const sourceWrap=node("div","owner-finance-leg");
 sourceWrap.append(node("strong","","Cuenta de origen / salida"));
 const sourceAccount=select("ownerFinanceSourceAccount",[]);sourceWrap.append(field("Cuenta",sourceAccount));
 const sourceAmount=amountInput("ownerFinanceSourceAmount");sourceWrap.append(field("Importe de salida",sourceAmount));
 const destinationWrap=node("div","owner-finance-leg");
 destinationWrap.append(node("strong","","Cuenta de destino / entrada"));
 const destinationAccount=select("ownerFinanceDestinationAccount",[]);destinationWrap.append(field("Cuenta",destinationAccount));
 const destinationAmount=amountInput("ownerFinanceDestinationAmount");destinationWrap.append(field("Importe de entrada",destinationAmount));
 legs.append(sourceWrap,destinationWrap);movementForm.append(legs);
 const adjustmentDirection=select("ownerFinanceAdjustmentDirection",[{value:"in",label:"Aumentar cuenta"},{value:"out",label:"Reducir cuenta"}]);
 movementForm.append(field("Dirección del ajuste (solo ajustes)",adjustmentDirection));
 const extSource=input("text","ownerFinanceExternalSource","Ej. proveedor o método de pago");
 const extRef=input("text","ownerFinanceExternalReference","Referencia visible, sin claves ni códigos OTP");
 extSource.maxLength=80;extRef.maxLength=120;
 movementForm.append(field("Origen o método (opcional)",extSource),field("Referencia externa (opcional)",extRef));
 const movementStatus=node("p","owner-finance-message","");movementStatus.id="ownerFinanceMovementMessage";
 const movementButton=node("button","owner-finance-button primary","Guardar movimiento histórico v1");movementButton.type="submit";
 movementForm.append(movementButton,movementStatus);
 movementSection.append(movementForm);panelRoot.append(movementSection);

 const snapshotSection=node("section","owner-finance-section");
 snapshotSection.append(node("h3","","Anotar saldo observado"));
 snapshotSection.append(node("p","subtle","Usa el saldo que ves en el banco, lector o proveedor. Registra si es completo, parcial o estimado."));
 const snapshotForm=node("form","owner-finance-form");
 snapshotForm.id="ownerFinanceSnapshotForm";
 const snapshotAccount=select("ownerFinanceSnapshotAccount",[]);
 const snapshotAmount=amountInput("ownerFinanceSnapshotAmount");
 snapshotAmount.required=true;
 const snapshotSource=select("ownerFinanceSnapshotSource",[
  {value:"owner_manual",label:"Registro manual"},{value:"provider_api",label:"API de proveedor"},{value:"bank_reader",label:"Lector bancario"},{value:"phone_reader",label:"Lector telefónico"},{value:"external_statement",label:"Extracto externo"}
 ]);
 const snapshotConfidence=select("ownerFinanceSnapshotConfidence",[
  {value:"manual",label:"Manual"},{value:"confirmed",label:"Confirmado"},{value:"partial",label:"Parcial"},{value:"estimated",label:"Estimado"}
 ]);
 const snapshotReference=input("text","ownerFinanceSnapshotReference","Referencia (opcional)");
 const snapshotNotes=input("text","ownerFinanceSnapshotNotes","Notas sobre cobertura o limitaciones");
 snapshotReference.maxLength=120;snapshotNotes.maxLength=500;
 snapshotForm.append(field("Cuenta",snapshotAccount),field("Saldo observado",snapshotAmount),field("Fuente",snapshotSource),field("Calidad",snapshotConfidence),field("Referencia",snapshotReference),field("Notas",snapshotNotes));
 const snapshotStatus=node("p","owner-finance-message","");snapshotStatus.id="ownerFinanceSnapshotMessage";
 const snapshotButton=node("button","owner-finance-button primary","Guardar observación");snapshotButton.type="submit";
 snapshotForm.append(snapshotButton,snapshotStatus);
 snapshotSection.append(snapshotForm);panelRoot.append(snapshotSection);

 const historySection=node("section","owner-finance-section");
 historySection.append(node("h3","","Movimientos recientes"));
 const history=node("div","owner-finance-history","Cargando historial…");history.id="ownerFinanceHistory";
 historySection.append(history);panelRoot.append(historySection);
 admin.append(panelRoot);

 accountName.addEventListener("input",()=>{
  if(!accountCode.dataset.userEdited)accountCode.value=slug(accountName.value);
 });
 accountCode.addEventListener("input",()=>accountCode.dataset.userEdited="1");
 type.addEventListener("change",updateMovementForm);
 movementForm.addEventListener("submit",submitMovement);
 accountForm.addEventListener("submit",submitAccount);
 snapshotForm.addEventListener("submit",submitSnapshot);
 updateMovementForm();
}

function slug(value){
 return String(value||"").normalize("NFD").replace(/[\u0300-\u036f]/g,"").toLowerCase().replace(/[^a-z0-9]+/g,"_").replace(/^_+|_+$/g,"").slice(0,64);
}
function updateMovementForm(){
 const type=$("ownerFinanceType")?.value;
 const sourceWrap=$("ownerFinanceSourceAccount")?.closest(".owner-finance-leg");
 const destWrap=$("ownerFinanceDestinationAccount")?.closest(".owner-finance-leg");
 const sourceAmount=$("ownerFinanceSourceAmount")?.closest(".owner-finance-field");
 const destAmount=$("ownerFinanceDestinationAmount")?.closest(".owner-finance-field");
 const singleOut=["expense","fee"].includes(type);
 const singleIn=["opening_balance","income"].includes(type);
 const one=singleOut||singleIn||type==="adjustment";
 if(sourceWrap)sourceWrap.classList.toggle("hidden",singleIn);
 if(destWrap)destWrap.classList.toggle("hidden",singleOut);
 if(sourceAmount)sourceAmount.classList.toggle("hidden",singleIn);
 if(destAmount)destAmount.classList.toggle("hidden",singleOut);
 $("ownerFinanceAdjustmentDirection")?.closest(".owner-finance-field")?.classList.toggle("hidden",type!=="adjustment");
 const sourceLabel=$("ownerFinanceSourceAmount")?.closest("label")?.querySelector("span");
 const destLabel=$("ownerFinanceDestinationAmount")?.closest("label")?.querySelector("span");
 const sourceTitle=sourceWrap?.querySelector("strong");
 const destTitle=destWrap?.querySelector("strong");
 if(sourceLabel)sourceLabel.textContent=type==="refund"?"Coronas a devolver":type==="customer_liability"?"Importe recibido": "Importe de salida";
 if(destLabel)destLabel.textContent=type==="refund"?"Importe del reembolso":type==="customer_liability"?"Coronas acreditadas":"Importe de entrada";
 if(sourceTitle)sourceTitle.textContent=type==="refund"?"Obligación de Coronas":type==="customer_liability"?"Cuenta que recibió el dinero":type==="mobile_resale"?"Saldo Cubacel vendido":"Cuenta de origen / salida";
 if(destTitle)destTitle.textContent=type==="refund"?"Cuenta que paga la devolución":type==="customer_liability"?"Obligación de Coronas":type==="mobile_resale"?"CUP recibido":"Cuenta de destino / entrada";
 if(one&&type==="adjustment"){
  if(sourceWrap)sourceWrap.classList.remove("hidden");
  if(destWrap)destWrap.classList.add("hidden");
  if(sourceAmount)sourceAmount.classList.remove("hidden");
  if(destAmount)destAmount.classList.add("hidden");
 }
 $("ownerFinanceSourceAccount")?.closest(".owner-finance-field")?.classList.toggle("hidden",singleIn);
 $("ownerFinanceDestinationAccount")?.closest(".owner-finance-field")?.classList.toggle("hidden",singleOut);
}

async function submitAccount(event){
 event.preventDefault();
 if(!adminReady())return status("ownerFinanceAccountMessage","La sesión administrativa no está disponible.","error");
 const name=$("ownerFinanceAccountName").value.trim();
 const code=slug($("ownerFinanceAccountCode").value);
 if(name.length<2||code.length<2)return status("ownerFinanceAccountMessage","Completa el nombre y un código válido.","error");
 const assetCode=$("ownerFinanceAccountAsset").value;
 const accountKind=$("ownerFinanceAccountKind").value;
 if((assetCode==="MOBILE"&&accountKind!=="mobile_credit")||(assetCode==="CORONA"&&accountKind!=="customer_liability")||(accountKind==="customer_liability"&&assetCode!=="CORONA")||(accountKind==="prepaid_balance"&&assetCode!=="USDT"))return status("ownerFinanceAccountMessage","La unidad y el tipo de cuenta no son compatibles.","error");
 const account={name,code,asset_code:assetCode,account_kind:accountKind,display_order:100,notes:null};
 const button=$("ownerFinanceAccountForm").querySelector('button[type="submit"]');
 button.disabled=true;
 try{
  const {error}=await db.from("owner_financial_accounts").insert(account);
  if(error)throw error;
  $("ownerFinanceAccountForm").reset();
  $("ownerFinanceAccountCode").dataset.userEdited="";
  status("ownerFinanceAccountMessage","Cuenta creada.","success");
  await loadOwnerFinancialLedger();
 }catch(error){
  status("ownerFinanceAccountMessage",error.message||"No se pudo crear la cuenta.","error");
 }finally{button.disabled=false;}
}
async function submitMovement(event){
 event.preventDefault();
 if(!adminReady())return status("ownerFinanceMovementMessage","La sesión administrativa no está disponible.","error");
 const type=$("ownerFinanceType").value;
 const source=getAccount($("ownerFinanceSourceAccount").value);
 const destination=getAccount($("ownerFinanceDestinationAccount").value);
 const plan=buildEntryPlan({
  type,sourceAccount:source,destinationAccount:destination,
  sourceAmount:$("ownerFinanceSourceAmount").value,
  destinationAmount:$("ownerFinanceDestinationAmount").value,
  adjustmentDirection:$("ownerFinanceAdjustmentDirection").value
 });
 if(plan.error)return status("ownerFinanceMovementMessage",plan.error,"error");
 const dateValue=$("ownerFinanceOccurredAt").value;
 const occurredAt=new Date(dateValue);
 if(!dateValue||!Number.isFinite(occurredAt.getTime()))return status("ownerFinanceMovementMessage","Indica una fecha y hora válidas.","error");
 const movementForm=$("ownerFinanceMovementForm");
 const payloadBase={
  transaction_type:type,
  description:$("ownerFinanceDescription").value.trim(),
  occurred_at:occurredAt.toISOString(),
  external_source:$("ownerFinanceExternalSource").value.trim()||null,
  external_reference:$("ownerFinanceExternalReference").value.trim()||null,
  entries:plan.entries
 };
 const payload={...payloadBase,idempotency_key:stableIdempotencyKey(movementForm,payloadBase)};
 const button=movementForm.querySelector('button[type="submit"]');
 button.disabled=true;
 try{
  const {data,error}=await db.rpc("owner_financial_post_transaction",{p_payload:payload});
  if(error)throw error;
  status("ownerFinanceMovementMessage","Movimiento guardado. Referencia interna: "+String(data||"—"),"success");
  $("ownerFinanceMovementForm").reset();
  clearIdempotencyKey(movementForm);
  $("ownerFinanceOccurredAt").value=localDateTimeValue();
  updateMovementForm();
  await loadOwnerFinancialLedger();
 }catch(error){
  status("ownerFinanceMovementMessage",error.message||"No se pudo guardar el movimiento.","error");
 }finally{button.disabled=false;}
}
async function submitSnapshot(event){
 event.preventDefault();
 if(!adminReady())return status("ownerFinanceSnapshotMessage","La sesión administrativa no está disponible.","error");
 const account=getAccount($("ownerFinanceSnapshotAccount").value);
 const amount=normalizeDecimalInput($("ownerFinanceSnapshotAmount").value);
 if(!account||!amount)return status("ownerFinanceSnapshotMessage","Selecciona una cuenta y escribe un saldo válido.","error");
 const button=$("ownerFinanceSnapshotForm").querySelector('button[type="submit"]');
 button.disabled=true;
 try{
  const {error}=await db.from("owner_financial_balance_snapshots").insert({
   account_id:account.account_id||account.id,observed_amount:amount,
   source:$("ownerFinanceSnapshotSource").value,
   confidence:$("ownerFinanceSnapshotConfidence").value,
   source_reference:$("ownerFinanceSnapshotReference").value.trim()||null,
   notes:$("ownerFinanceSnapshotNotes").value.trim()||null,
   captured_at:new Date().toISOString()
  });
  if(error)throw error;
  status("ownerFinanceSnapshotMessage","Saldo observado guardado; no modifica el saldo calculado.","success");
  $("ownerFinanceSnapshotForm").reset();
  await loadOwnerFinancialLedger();
 }catch(error){
  status("ownerFinanceSnapshotMessage",error.message||"No se pudo guardar el saldo observado.","error");
 }finally{button.disabled=false;}
}
function randomId(){
 if(globalThis.crypto?.randomUUID)return globalThis.crypto.randomUUID();
 return "xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx".replace(/[xy]/g,c=>{
  const r=Math.random()*16|0;return(c==="x"?r:(r&3|8)).toString(16);
 });
}
function renderBalances(rows){
 const container=$("ownerFinanceAccounts");if(!container)return;
 container.replaceChildren();
 if(!rows.length){container.append(node("p","empty-note","No hay cuentas registradas."));return;}
 const classLabels={
  asset:"Activo",liability:"Obligación",equity:"Capital",revenue:"Ingreso",
  cost_of_sales:"Coste de ventas",expense:"Gasto",clearing:"Cuenta puente",
  unclassified:"Sin clasificar"
 };
 const sourceLabels={
  owner_manual:"Registro manual",provider_api:"API de proveedor",
  bank_reader:"Lector bancario",phone_reader:"Lector telefónico",
  external_statement:"Extracto externo"
 };
 rows.forEach(row=>{
  const display=buildBalanceDisplay(row);
  const card=node("article","owner-finance-account-card");
  const head=node("div","owner-finance-account-head");
  head.append(node("strong","",row.name),node("span","owner-finance-unit",row.asset_code));
  card.append(head);
  card.append(node("small","owner-finance-class",classLabels[row.account_class]||"Cuenta"));
  card.append(node("div","owner-finance-balance",display.nativeAmount+" "+row.asset_code));
  card.append(node("small","owner-finance-quality",display.nativeStatus));
  const functional=node("div","owner-finance-functional"+(display.functionalAmount===null?" is-unavailable":""));
  functional.append(node("span","owner-finance-functional-label",display.functionalLabel));
  if(display.functionalAmount===null){
   functional.append(node("small","owner-finance-functional-status",display.functionalStatus));
  }else{
   functional.append(node("strong","",display.functionalAmount+" USDT"));
   functional.append(node("small","owner-finance-functional-status",display.functionalStatus));
  }
  card.append(functional);
  if(display.observedAmount!==null){
   card.append(node("small","owner-finance-observed","Saldo observado: "+display.observedAmount+" "+row.asset_code));
   const snapshotParts=[
    sourceLabels[row.latest_snapshot_source]||row.latest_snapshot_source,
    row.latest_snapshot_confidence
   ].filter(Boolean);
   if(row.latest_snapshot_at){
    const captured=new Date(row.latest_snapshot_at);
    if(Number.isFinite(captured.getTime()))snapshotParts.push(captured.toLocaleString("es-CU",{dateStyle:"medium",timeStyle:"short"}));
   }
   if(snapshotParts.length)card.append(node("small","owner-finance-observed-meta",snapshotParts.join(" · ")));
  }else{
   card.append(node("small","owner-finance-observed-meta","Sin observación externa registrada."));
  }
  if(!row.is_active)card.classList.add("is-inactive");
  if(display.functionalAmount===null)card.classList.add("is-incomplete");
  if(row.is_posting_enabled===false)card.classList.add("is-nonposting");
  container.append(card);
 });
}
function renderHistory(rows,entries,journalEntries){
 const container=$("ownerFinanceHistory");if(!container)return;
 container.replaceChildren();
 if(!rows.length){container.append(node("p","empty-note","Todavía no hay movimientos en el libro."));return;}
 const legacyEntries=entries||[];
 const v2Entries=journalEntries||[];
 rows.forEach(tx=>{
  const isV2=Number(tx.ledger_version)===2;
  const card=node("article","owner-finance-history-card"+(isV2?" is-v2":""));
  const title=node("div","owner-finance-history-title");
  title.append(node("strong","",tx.description));
  title.append(node("span","",tx.transaction_type+(isV2?" · Diario v2":" · Histórico v1")));
  card.append(title);
  const date=new Date(tx.occurred_at).toLocaleString("es-CU",{dateStyle:"medium",timeStyle:"short"});
  card.append(node("small","owner-finance-quality",date+" · "+tx.id));
  if(isV2){
   const txEntries=v2Entries.filter(entry=>entry.transaction_id===tx.id);
   if(!txEntries.length)card.append(node("small","owner-finance-quality","El asiento no tiene líneas visibles; revisar permisos o integridad."));
   txEntries.forEach(entry=>{
    const account=getAccount(entry.account_id);
    const side=entry.side==="debit"?"Débito":"Crédito";
    const label=side+" · "+(account?.name||"Cuenta")+": "+
     formatDecimalExact(entry.native_amount)+" "+entry.asset_code+
     " (≈ "+formatDecimalExact(entry.functional_amount_usdt)+" USDT)";
    card.append(node("div","owner-finance-entry",label));
    const rateDate=new Date(entry.rate_observed_at);
    const rateParts=[
     "Tasa "+formatDecimalExact(entry.fx_rate_to_usdt)+" USDT",
     entry.rate_source,
     entry.rate_quality
    ];
    if(Number.isFinite(rateDate.getTime()))rateParts.push(rateDate.toLocaleString("es-CU",{dateStyle:"medium",timeStyle:"short"}));
    if(entry.memo)rateParts.push(entry.memo);
    card.append(node("small","owner-finance-quality",rateParts.join(" · ")));
   });
  }else{
   card.append(node("small","owner-finance-legacy-notice","Registro histórico v1: no contiene valoración funcional en USDT."));
   const txEntries=legacyEntries.filter(entry=>entry.transaction_id===tx.id);
   txEntries.forEach(entry=>{
    const account=getAccount(entry.account_id);
    const label=(account?.name||"Cuenta")+": "+(entry.direction==="in"?"+":"−")+
     formatDecimalExact(entry.amount)+" "+entry.asset_code;
    card.append(node("div","owner-finance-entry",label));
   });
  }
  if(tx.external_source||tx.external_reference){
   card.append(node("small","owner-finance-quality",[tx.external_source,tx.external_reference].filter(Boolean).join(" · ")));
  }
  if(tx.reversal_of)card.append(node("small","owner-finance-reversed","Reversión de "+tx.reversal_of));
  else if(tx.transaction_type!=="reversal"){
   const reverse=button("Revertir","danger",async()=>{
    if(!adminReady())return;
    const reason=window.prompt("Motivo de la reversión (mínimo 5 caracteres):");
    if(!reason||reason.trim().length<5)return;
    if(!window.confirm("Se creará un movimiento contrario. El original se conservará."))return;
    reverse.disabled=true;
    try{
     const rpcName=isV2?"owner_financial_reverse_journal_v2":"owner_financial_reverse_transaction";
     const {error}=await db.rpc(rpcName,{p_transaction_id:tx.id,p_reason:reason.trim()});
     if(error)throw error;
     await loadOwnerFinancialLedger();
    }catch(error){window.alert(error.message||"No se pudo revertir.");}
    finally{reverse.disabled=false;}
   });
   card.append(reverse);
  }
  container.append(card);
 });
}
function ownerFinanceQueueReason(reason){
 const labels={
  invalid_order_reference:"Referencia de pedido no válida.",
  payment_not_confirmed:"El pago todavía no figura confirmado.",
  multiple_payment_evidence_links:"El pedido tiene más de una referencia de pago; requiere revisión.",
  enzona_requires_independent_credit_confirmation:"EnZona necesita una confirmación independiente del abono.",
  payment_source_not_automatically_supported:"Este método no está habilitado para conciliación automática.",
  not_a_direct_external_payment:"El pedido no corresponde a un pago externo directo.",
  payment_was_not_confirmed_by_automatic_source:"El pago fue confirmado manualmente.",
  stored_payment_proof_missing:"Falta el comprobante almacenado.",
  player_validation_missing_or_stale:"Falta la validación vigente del identificador del jugador.",
  customer_reported_amount_requires_manual_review:"El importe declarado requiere revisión manual.",
  canonical_payment_event_missing:"No se encontró el aviso bancario/móvil asociado.",
  ete_event_reference_mismatch:"La referencia del aviso ETECSA no coincide.",
  ete_event_not_matched_to_this_order:"El aviso ETECSA no está vinculado de forma exacta a este pedido.",
  ete_event_source_or_currency_invalid:"El origen o la moneda del aviso no son válidos.",
  ete_sender_phone_no_longer_matches_order:"El remitente del aviso ETECSA no coincide con el pedido.",
  transfer_event_reference_mismatch:"La referencia de Transfermóvil no coincide.",
  transfer_submethod_mismatch:"El submétodo de pago no es Transfermóvil.",
  transfer_event_not_matched_to_this_order:"El aviso de Transfermóvil no está vinculado exactamente al pedido.",
  transfer_event_source_or_currency_invalid:"El origen o la moneda del aviso no son válidos.",
  transfer_operational_match_markers_missing:"Faltan marcas de verificación de la notificación de Transfermóvil.",
  transfer_transaction_reference_no_longer_matches_order:"La referencia bancaria no coincide con la del pedido.",
  transfer_sender_phone_no_longer_matches_order:"El remitente de Transfermóvil no coincide con el pedido.",
  payment_event_amount_invalid:"El importe del aviso no es válido.",
  payment_amount_no_longer_matches_order:"El importe del aviso no coincide con el pedido.",
  payment_operation_timestamp_untrusted:"La fecha de operación del aviso no es fiable.",
  order_not_completed:"El pedido aún no está completado.",
  provider_delivery_not_completed:"El pedido o la entrega de Central One todavía no está completado.",
  provider_completion_reference_missing:"Falta una referencia verificable de la entrega.",
  provider_completion_confirmation_time_missing:"Falta la hora en que se comprobó la entrega.",
  invalid_order_reference:"La referencia interna del pedido no es válida."
 };
 return labels[String(reason||"")]||"La evidencia necesita una comprobación manual antes de contabilizarse.";
}

function renderOwnerFinancialQueue(page){
 const list=$("ownerFinanceQueueList");
 if(!list)return;
 list.replaceChildren();
 const counts=page?.counts||{};
 document.querySelectorAll("[data-queue-count]").forEach(value=>{
  const key=value.dataset.queueCount;
  text(value,Number.isSafeInteger(counts[key])?String(counts[key]):"0");
 });
 const items=Array.isArray(page?.items)?page.items:[];
 if(!items.length){
  list.append(node("p","empty-note","No hay registros en esta página."));
 }else{
  items.forEach(item=>{
   const card=node("article","owner-finance-queue-card");
   const top=node("div","owner-finance-queue-card-top");
   top.append(node("strong","",item.order_reference||"Pedido sin referencia"));
   const source=node("span","owner-finance-queue-source",item.payment_source==="ete_cubacel"?"Saldo móvil":"Transfermóvil");
   top.append(source);
   card.append(top);
   const amount=node("div","owner-finance-queue-amount",formatDecimalExact(item.amount)+" "+String(item.asset_code||""));
   card.append(amount);
   const date=item.payment_occurred_at?new Date(item.payment_occurred_at):null;
   const dateLabel=date&&Number.isFinite(date.getTime())
    ?date.toLocaleString("es-CU",{dateStyle:"medium",timeStyle:"short"})
    :"Fecha no disponible";
   card.append(node("small","owner-finance-queue-meta",String(item.payment_method||"Método no indicado")+" · "+dateLabel));
   const badges=node("div","owner-finance-queue-badges");
   const paymentReady=item.payment_status==="ready_for_accounting_review";
   badges.append(node("span","owner-finance-queue-badge "+(paymentReady?"is-ready":"is-review"),paymentReady?"Pago elegible para revisión":"Requiere revisión manual"));
   const deliveryReady=item.delivery_status==="ready_for_accounting_review";
   badges.append(node("span","owner-finance-queue-badge "+(deliveryReady?"is-ready":"is-pending"),deliveryReady?"Entrega completada":"Entrega pendiente"));
   card.append(badges);
   if(!paymentReady)card.append(node("p","owner-finance-queue-reason",ownerFinanceQueueReason(item.payment_reason)));
   else card.append(node("p","owner-finance-queue-reason","La evidencia del pago cumple los controles automáticos; todavía requiere revisión contable."));
   if(!deliveryReady&&item.delivery_reason)card.append(node("p","owner-finance-queue-reason",ownerFinanceQueueReason(item.delivery_reason)));
   list.append(card);
  });
 }
 const start=items.length?ownerFinanceQueueOffset+1:ownerFinanceQueueOffset;
 const end=ownerFinanceQueueOffset+items.length;
 text($("ownerFinanceQueuePageLabel"),items.length?"Registros "+start+"–"+end:"Sin registros");
 const previous=$("ownerFinanceQueuePrevious");
 const next=$("ownerFinanceQueueNext");
 if(previous)previous.disabled=ownerFinanceQueueOffset<=0;
 if(next)next.disabled=!page?.has_more;
 ownerFinanceQueueHasMore=page?.has_more===true;
 text($("ownerFinanceQueueStatus"),"Mostrando "+items.length+" registro(s) en esta página. La cola es informativa y no modifica pedidos, pagos ni saldos.");
}

async function loadOwnerFinancialQueue(options={}){
 if(!adminReady()){
  text($("ownerFinanceQueueStatus"),"Inicia sesión con una cuenta administradora para consultar la cola.");
  return;
 }
 if(options.reset===true)ownerFinanceQueueOffset=0;
 if(Number.isSafeInteger(options.offset)&&options.offset>=0)ownerFinanceQueueOffset=options.offset;
 const refresh=$("ownerFinanceQueueRefresh");
 const previous=$("ownerFinanceQueuePrevious");
 const next=$("ownerFinanceQueueNext");
 if(refresh)refresh.disabled=true;
 if(previous)previous.disabled=true;
 if(next)next.disabled=true;
 text($("ownerFinanceQueueStatus"),"Consultando la cola privada de pagos…");
 const list=$("ownerFinanceQueueList");
 if(list)list.replaceChildren(node("p","empty-note","Cargando registros…"));
 try{
  const {data,error}=await db.functions.invoke("owner-finance-queue",{
   body:{limit:OWNER_FINANCE_QUEUE_PAGE_SIZE,offset:ownerFinanceQueueOffset}
  });
  if(error)throw error;
  const page=data?.data;
  if(!data?.ok||!page||!Array.isArray(page.items))throw new Error("invalid_queue_response");
  renderOwnerFinancialQueue(page);
 }catch(_error){
  if(list)list.replaceChildren(node("p","empty-note","No se pudo consultar la cola privada. Comprueba tu sesión administrativa e inténtalo de nuevo."));
  text($("ownerFinanceQueueStatus"),"La cola no está disponible en este momento. No se ha modificado ningún pedido ni movimiento.");
  document.querySelectorAll("[data-queue-count]").forEach(value=>text(value,"—"));
  if(previous)previous.disabled=ownerFinanceQueueOffset<=0;
  if(next)next.disabled=true;
 }finally{
  if(refresh)refresh.disabled=false;
 }
}

async function loadOwnerFinancialLedger(){
 if(!adminReady()){
  status("ownerFinanceMovementMessage","Inicia sesión con una cuenta administradora para usar el libro.","error");
  return;
 }
 const accountTarget=$("ownerFinanceAccounts");
 if(accountTarget)accountTarget.replaceChildren(node("p","empty-note","Actualizando saldos y valoración…"));
 try{
  const [balanceResult,accountResult,transactionResult]=await Promise.all([
   db.from("owner_financial_account_balances_v2").select("*").order("name"),
   db.from("owner_financial_accounts").select("id,code,name,asset_code,account_kind,account_class,normal_side,is_active,is_system,is_posting_enabled,display_order").order("display_order"),
   db.from("owner_financial_transactions").select("id,transaction_type,occurred_at,description,external_source,external_reference,reversal_of,created_at,ledger_version,functional_currency").order("occurred_at",{ascending:false}).limit(40)
  ]);
  for(const result of [balanceResult,accountResult,transactionResult])if(result.error)throw result.error;
  latestBalances=balanceResult.data||[];
  accounts=accountResult.data||[];
  recentTransactions=transactionResult.data||[];
  renderBalances(latestBalances);
  ["ownerFinanceSourceAccount","ownerFinanceDestinationAccount","ownerFinanceSnapshotAccount"].forEach(id=>addAccountOptions($(id),false));
  if(recentTransactions.length){
   const ids=recentTransactions.map(row=>row.id);
   const [entryResult,journalEntryResult]=await Promise.all([
    db.from("owner_financial_entries").select("transaction_id,account_id,direction,amount,asset_code,note").in("transaction_id",ids),
    db.from("owner_financial_journal_entries").select("transaction_id,account_id,asset_code,side,native_amount,fx_rate_to_usdt,functional_amount_usdt,rate_source,rate_quality,rate_observed_at,memo").in("transaction_id",ids)
   ]);
   if(entryResult.error)throw entryResult.error;
   if(journalEntryResult.error)throw journalEntryResult.error;
   renderHistory(recentTransactions,entryResult.data||[],journalEntryResult.data||[]);
  }else renderHistory([],[],[]);
 }catch(error){
  if(accountTarget)accountTarget.replaceChildren(node("p","empty-note","No se pudo cargar el libro financiero v2: "+(error.message||"error de conexión")));
 }
 await loadOwnerFinancialQueue();
}
window.initOwnerFinancialLedgerPanel=initOwnerFinancialLedgerPanel;
window.loadOwnerFinancialLedger=loadOwnerFinancialLedger;
window.loadOwnerFinancialQueue=loadOwnerFinancialQueue;
})();