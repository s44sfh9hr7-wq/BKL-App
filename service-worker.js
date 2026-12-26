const CACHE = "bkl-v1.0-password-recovery-1";
const ASSETS = [
  "./","./index.html","./styles.css","./manifest.webmanifest","./app.js?v=1.0-password-recovery-1","./registration-status.js?v=1.0","./race-v0987.js?v=1.0","./sponsors-v0989.js?v=1.0","./results-v0990.js?v=1.0","./news-v0991.js?v=1.0","./archive-v09934f.js?v=1.0","./own-account-delete.js?v=1.0","./supabase-config.js?v=1.0-password-recovery-1",
  "./assets/bkl-banner.jpeg","./assets/bkl-news-banner.jpeg","./assets/bkl-logo.png","./assets/youtube-kvUARHZ64sc.jpg",
  "./assets/apple-touch-icon.png","./assets/icon-192.png","./assets/icon-512.png",
  "./assets/bkl-streckenkarte-oeffentlich.jpg","./assets/bkl-qr-core.js","./assets/bkl-live-karte.jpg",
  "./bkl-hymne.mp3"
];
self.addEventListener("install",e=>e.waitUntil(caches.open(CACHE).then(c=>c.addAll(ASSETS)).then(()=>self.skipWaiting())));
self.addEventListener("activate",e=>e.waitUntil(caches.keys().then(keys=>Promise.all(keys.filter(k=>k!==CACHE).map(k=>caches.delete(k)))).then(()=>self.clients.claim())));
self.addEventListener("fetch",e=>{
  const u=new URL(e.request.url);
  // Never handle/cache cross-origin Supabase requests or other non-GET traffic.
  if(u.origin!==location.origin||e.request.method!=="GET")return;
  const core=u.origin===location.origin&&(u.pathname.endsWith("/")||/\/(index\.html|app\.js|registration-status\.js|race-v0987\.js|sponsors-v0989\.js|news-v0991\.js|archive-v09934f\.js|results-v0990\.js|own-account-delete\.js|manifest\.webmanifest|styles\.css|supabase-config\.js)$/.test(u.pathname));
  if(core)e.respondWith(fetch(e.request).then(r=>{const c=r.clone();caches.open(CACHE).then(x=>x.put(e.request,c));return r}).catch(()=>caches.match(e.request)));
  else e.respondWith(caches.match(e.request).then(r=>r||fetch(e.request)));
});