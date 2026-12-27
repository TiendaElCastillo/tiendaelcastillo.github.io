(function(){
"use strict";
const pathname=String(window.location.pathname||"/").replace(/\/+$/,"")||"/";
if(pathname!=="/"&&!pathname.endsWith("/index.html"))return;
const screen=document.getElementById("castleMaintenanceScreen");
if(!screen)return;

const statusNode=document.getElementById("castleMaintenanceStatus");
const accessLink=document.getElementById("castleMaintenanceAdminAccess");
const originalOpenStore=window.openStore;
window.castleMaintenanceActive=true;
window.castleMaintenanceUnlockedForAdmin=false;

function setStatus(message){
 if(statusNode)statusNode.textContent=String(message||"");
}
function hideStoreViews(){
 ["siteHeader","auth","store","bottomNav","adminNav"].forEach(id=>document.getElementById(id)?.classList.add("hidden"));
}
function keepClosed(message){
 window.castleMaintenanceUnlockedForAdmin=false;
 screen.style.display="grid";
 document.documentElement.classList.add("castle-maintenance-open");
 document.body.classList.add("castle-maintenance-open");
 hideStoreViews();
 setStatus(message||"La tienda continúa en mantenimiento.");
}
function pauseForAdminLogin(){
 screen.style.display="none";
 document.documentElement.classList.remove("castle-maintenance-open");
 document.body.classList.remove("castle-maintenance-open");
}
function unlockForAdmin(){
 window.castleMaintenanceUnlockedForAdmin=true;
 screen.style.display="none";
 document.documentElement.classList.remove("castle-maintenance-open");
 document.body.classList.remove("castle-maintenance-open");
}
function adminLoginForm(){
 if(typeof openAccount==="function")openAccount();
 document.getElementById("authTabs")?.classList.add("hidden");
 document.getElementById("authRegisterLink")?.classList.add("hidden");
 const title=document.getElementById("authTitle");
 const subtitle=document.getElementById("authSubtitle");
 if(title)title.textContent="Acceso administrativo";
 if(subtitle)subtitle.textContent="Inicia sesión con tu cuenta habitual que tiene permisos de administrador.";
 const panel=document.querySelector(".auth-login-panel");
 if(panel&&!document.getElementById("castleMaintenanceReturn")){
  const back=document.createElement("button");
  back.id="castleMaintenanceReturn";
  back.type="button";
  back.className="secondary-btn block-btn";
  back.textContent="Volver al aviso de mantenimiento";
  back.addEventListener("click",()=>keepClosed("La tienda continúa en mantenimiento."));
  panel.appendChild(back);
 }
 document.getElementById("auth")?.classList.remove("hidden");
 pauseForAdminLogin();
 document.getElementById("email")?.focus();
}
async function readCurrentProfile(){
 const {data:sessionData,error:sessionError}=await db.auth.getSession();
 if(sessionError)throw sessionError;
 const user=sessionData?.session?.user;
 if(!user?.id)return {user:null,role:null};
 const {data:profile,error}=await db.from("profiles").select("role").eq("id",user.id).maybeSingle();
 if(error)throw error;
 return {user,role:profile?.role||null};
}
async function openAdminLogin(){
 if(accessLink)accessLink.setAttribute("aria-disabled","true");
 setStatus("Preparando el acceso administrativo…");
 try{
  const sdkReady=await loadCastleSupabaseSdk();
  if(!sdkReady)throw new Error("No se pudo cargar la conexión segura. Comprueba Internet y vuelve a intentarlo.");
  if(typeof db==="undefined"||!db?.auth){
   await start(STORE_SUPABASE_URL,STORE_SUPABASE_KEY);
  }
  if(!screen.isConnected)return;
  const current=await readCurrentProfile();
  if(current.role==="admin"){
   if(typeof currentProfile==="undefined"||currentProfile?.role!=="admin"){
    await originalOpenStore.call(window,current.user);
   }
   if(typeof currentProfile!=="undefined"&&currentProfile?.role==="admin"){
    unlockForAdmin();
    observeAuthChanges();
    return;
   }
   throw new Error("No se pudo cargar el panel administrativo.");
  }
  if(current.user){
   window.castleExpectedLocalSignout=true;
   const {error}=await db.auth.signOut({scope:"local"});
   if(error){window.castleExpectedLocalSignout=false;throw error;}
  }
  adminLoginForm();
  observeAuthChanges();
 }catch(error){
  keepClosed(error?.message||"No se pudo preparar el acceso administrativo. Vuelve a intentarlo.");
 }finally{
  if(accessLink)accessLink.removeAttribute("aria-disabled");
 }
}
function observeAuthChanges(){
 if(typeof db==="undefined"||!db?.auth||window.castleMaintenanceAuthSubscription)return;
 const result=db.auth.onAuthStateChange((event)=>{
  if(event==="SIGNED_OUT"){
   keepClosed("La sesión administrativa terminó. La tienda continúa en mantenimiento.");
  }
 });
 window.castleMaintenanceAuthSubscription=result?.data?.subscription||null;
}
async function revalidateOnReturn(){
 if(!window.castleMaintenanceUnlockedForAdmin){
  keepClosed("La tienda continúa en mantenimiento.");
  return;
 }
 try{
  if(typeof db==="undefined"||!db?.auth)throw new Error("No hay sesión administrativa activa.");
  const current=await readCurrentProfile();
  if(current.role!=="admin")throw new Error("La sesión ya no tiene permisos administrativos.");
  if(typeof currentProfile==="undefined"||currentProfile?.role!=="admin"){
   await originalOpenStore.call(window,current.user);
  }
  if(typeof currentProfile==="undefined"||currentProfile?.role!=="admin")throw new Error("No se pudo verificar el rol administrativo.");
  unlockForAdmin();
 }catch(_){
  keepClosed("La sesión administrativa ya no está disponible. La tienda continúa en mantenimiento.");
 }
}
if(typeof originalOpenStore!=="function"){
 keepClosed("No se pudo preparar la validación administrativa. Recarga la página.");
 return;
}
window.openStore=async function(user){
 keepClosed("Verificando los permisos de administrador…");
 if(!user?.id){
  keepClosed("Inicia sesión con la cuenta administradora para acceder durante el mantenimiento.");
  return;
 }
 try{
  const {data:profile,error}=await db.from("profiles").select("role").eq("id",user.id).maybeSingle();
  if(error)throw error;
  if(profile?.role!=="admin"){
   keepClosed("Esta cuenta no tiene permisos de administrador. La tienda sigue cerrada al público.");
   return;
  }
  await originalOpenStore.call(window,user);
  const loadedProfile=typeof currentProfile!=="undefined"?currentProfile:null;
  if(loadedProfile?.role==="admin"){
   unlockForAdmin();
   observeAuthChanges();
  }else{
   keepClosed("No se pudo confirmar el rol de administrador. La tienda permanece cerrada.");
  }
 }catch(error){
  keepClosed(error?.message||"No se pudo verificar el acceso. La tienda permanece cerrada.");
 }
};
window.castleMaintenanceOpenAdmin=openAdminLogin;
window.castleMaintenanceRevalidate=revalidateOnReturn;
if(accessLink){
 accessLink.addEventListener("click",event=>{
  event.preventDefault();
  openAdminLogin();
 });
}
window.addEventListener("pageshow",event=>{
 if(event.persisted)revalidateOnReturn();
});
window.addEventListener("popstate",()=>revalidateOnReturn());
document.addEventListener("visibilitychange",()=>{
 if(document.visibilityState==="visible")revalidateOnReturn();
});
keepClosed("La tienda está temporalmente en mantenimiento.");
})();