const env = (key) => Deno.env.get(key) || "";
const response = (data, status=200) => Response.json(data, {status});
const esc = s => String(s).replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
const subject = "Zahlung eingegangen: Euer BKL-Team ist bestätigt";
function buildMail(row, from, replyTo) {
  const amount = new Intl.NumberFormat("de-DE",{style:"currency",currency:"EUR"}).format(Number(row.paid_amount));
  const app = "https://s44sfh9hr7-wq.github.io/BKL-App/";
  const event = esc(row.event_name), team = esc(row.team_name);
  const html = '<div lang="de" style="max-width:560px;margin:0 auto;background:#151515;color:#fff;padding:24px;font:16px Arial,sans-serif"><img alt="Bierkistenlauf Polch" width="100" src="'+app+'assets/bkl-logo.png"><h1 style="color:#ff882f;font-size:26px">Euer Team ist bestätigt!</h1><p>Hallo Team <b>'+team+'</b>,</p><p>wir haben den vollständigen Zahlungseingang von <b>'+esc(amount)+'</b> verbucht. Euer Team ist damit verbindlich für <b>'+event+'</b> angemeldet.</p><p>Bis zum Start!<br>Euer BKL-Orga-Team</p></div>';
  const text = 'Hallo Team '+row.team_name+',\n\nwir haben den vollständigen Zahlungseingang von '+amount+' verbucht. Euer Team ist damit verbindlich für '+row.event_name+' angemeldet.\n\nBis zum Start!\nEuer BKL-Orga-Team';
  return {from,to:[row.recipient],reply_to:replyTo,subject,html,text};
}
Deno.serve(async req => {
  const worker=env("BKL_MAIL_WORKER_TOKEN");
  if(req.method!=="POST"||!worker||req.headers.get("authorization")!=="Bearer "+worker)
    return response({error:"unauthorized"},401);
  const base=env("SUPABASE_URL"), role=env("SUPABASE_SERVICE_ROLE_KEY"), provider=env("RESEND_API_KEY"),
    from=env("BKL_MAIL_FROM"), replyTo=env("BKL_MAIL_REPLY_TO")||"bkl-polch@gmx.de";
  if(!base||!role||!provider||!from)return response({error:"mail_not_configured"},503);
  const rpc = async (name, body) => {
    const res=await fetch(base+"/rest/v1/rpc/"+name,{method:"POST",
      headers:{authorization:"Bearer "+role,apikey:role,"content-type":"application/json"},
      body:JSON.stringify(body),signal:AbortSignal.timeout(6000)});
    if(!res.ok)throw new Error("database_not_available");
    return await res.json();
  };
  let rows;
  try { rows=await rpc("bkl_claim_confirmation_mail",{}); }
  catch { return response({error:"queue_not_available"},503); }
  let sent=0, failed=0;
  for(const row of rows) {
    let providerId=null, error=null;
    try {
      const res=await fetch("https://api.resend.com/emails",{method:"POST",
        headers:{authorization:"Bearer "+provider,"content-type":"application/json",
          "idempotency-key":"bkl-team-confirmation/"+row.id},
        body:JSON.stringify(buildMail(row,from,replyTo)),signal:AbortSignal.timeout(8000)});
      if(res.ok) {
        const data=await res.json();
        if(typeof data.id==="string"&&data.id)providerId=data.id;
        else error="provider_response_missing_id";
      } else error="provider_http_"+res.status;
    } catch { error="provider_connection_error"; }
    try {
      const recorded=await rpc("bkl_finish_confirmation_mail",{p_id:row.id,p_claim:row.claim,p_provider_id:providerId,p_error:error});
      if(recorded&&providerId)sent++;else failed++;
    } catch { failed++; }
  }
  return response({sent,failed});
});
