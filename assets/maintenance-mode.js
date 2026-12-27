(function(){
"use strict";
const pathname=String(window.location.pathname||"/").replace(/\\/+$/,"")||"/";
const isStoreEntry=pathname==="/"||pathname.endsWith("/index.html");
if(!isStoreEntry)return;

const screen=document.getElementById("castleMaintenanceScreen");
if(!screen)return;
const statusNode=document.getElementById("castleMaintenanceStatus");
const accessLink=document.getElementById("castleMaintenanceAdminAccess");
document.documentElement.classList.add("castle-maintenance-open");
document.body.classList.add("castle-maintenance-open");
window.castleMaintenanceActive=true;

function setStatus(message){
 if(statusNode)statusNode.textContent=String(message||"");
}
function keepClosed(message){
 if(!document.getElementById("castleMaintenanceScreen"))return;
 screen.style.display="grid";
 document.documentElement.classList.add("castle-maintenance-open");
 document.body.classList.add("castle-maintenance-open");
 ["siteHeader","auth","store","bottomNav"].forEach(id=>document.getElementById(id)?.classList.add("hidden"));
 setStatus(message||"La tienda continúa en mantenimiento.");
}
function pauseForAdminLogin(){
 screen.style.display="none";
 document.documentElement.classList.remove("castle-maintenance-open");
 document.body.classList.remove("castle-maintenance-open");
}
function unlockForAdmin(){
 document.getElementById("castleMaintenanceScreen")?.remove();
 document.documentElement.classList.remove("castle-maintenance-open");
 document.body.classList.remove("castle-maintenance-open");
 window.castleMaintenanceActive=false;
}
async function waitForSupabaseClient(){
 for(let i=0;i<48;i++){
  if(typeof db!=="undefined"&&db?.auth)return true;
  await new Promise(resolve=>setTimeout(resolve,250));
 }
 return false;
}
async function openAdminLogin(){
 if(accessLink)accessLink.setAttribute("aria-disabled","true");
 setStatus("Preparando el acceso administrativo…");
 try{
  const ready=await waitForSupabaseClient();
  if(!ready)throw new Error("No se pudo establecer conexión. Comprueba Internet y vuelve a intentarlo.");
  const {data,error}=await db.auth.getSession();
  if(error)throw error;
  if(data?.session){
   window.castleExpectedLocalSignout=true;
   const {error:signOutError}=await db.auth.signOut({scope:"local"});
   if(signOutError){
    window.castleExpectedLocalSignout=false;
    throw signOutError;
   }
  }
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
   back.addEventListener("click",()=>{
    keepClosed("La tienda continúa en mantenimiento.");
   });
   panel.appendChild(back);
  }
  document.getElementById("auth")?.classList.remove("hidden");
  pauseForAdminLogin();
  document.getElementById("email")?.focus();
 }catch(error){
  keepClosed(error?.message||"No se pudo preparar el acceso administrativo. Vuelve a intentarlo.");
 }finally{
  if(accessLink)accessLink.removeAttribute("aria-disabled");
 }
}

const originalOpenStore=window.openStore;
if(typeof originalOpenStore!=="function"){
 keepClosed("No se pudo preparar la validación de administrador. Recarga la página.");
 return;
}
window.openStore=async function(user){
 keepClosed("Verificando los permisos de administrador…");
 if(!user?.id){
  keepClosed("Inicia sesión con la cuenta administradora para acceder durante el mantenimiento.");
  return;
 }
 try{
  if(typeof db==="undefined"||!db)throw new Error("La conexión con la tienda todavía no está disponible.");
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
  }else{
   keepClosed("No se pudo confirmar el rol de administrador. La tienda permanece cerrada.");
  }
 }catch(error){
  keepClosed(error?.message||"No se pudo verificar el acceso. La tienda permanece cerrada.");
 }
};
window.castleMaintenanceOpenAdmin=openAdminLogin;
if(accessLink){
 accessLink.addEventListener("click",event=>{
  event.preventDefault();
  openAdminLogin();
 });
}
})();