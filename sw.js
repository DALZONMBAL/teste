const CACHE='teste-shell-v1-1-1';
const ASSETS=['./index.html','./manifest.webmanifest','./icon.svg','./app.js','./wallet.js'];
self.addEventListener('install',event=>{
 event.waitUntil(caches.open(CACHE).then(cache=>cache.addAll(ASSETS)));
 self.skipWaiting();
});
self.addEventListener('activate',event=>{
 event.waitUntil(caches.keys().then(keys=>Promise.all(keys.filter(key=>key!==CACHE).map(key=>caches.delete(key)))));
 self.clients.claim();
});
self.addEventListener('fetch',event=>{
 const request=event.request;
 if(request.method!=='GET')return;
 const url=new URL(request.url);
 // Never intercept or cache Supabase, authentication, API, or third-party requests.
 if(url.origin!==self.location.origin)return;
 if(request.mode==='navigate'){
  event.respondWith(fetch(request).then(response=>{
   const copy=response.clone();
   caches.open(CACHE).then(cache=>cache.put('./index.html',copy));
   return response;
  }).catch(()=>caches.match('./index.html')));
  return;
 }
 if(!ASSETS.some(path=>url.pathname===new URL(path,self.location.href).pathname))return;
 event.respondWith(caches.match(request).then(cached=>cached||fetch(request).then(response=>{
  if(response.ok){const copy=response.clone();caches.open(CACHE).then(cache=>cache.put(request,copy));}
  return response;
 })));
});