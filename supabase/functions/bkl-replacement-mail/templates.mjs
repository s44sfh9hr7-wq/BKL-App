const app = 'https://s44sfh9hr7-wq.github.io/BKL-App/';
const escape = s => String(s).replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const labels = Object.freeze({date:'Datum',start_time:'Startzeit',venue:'Veranstaltungsort',rules:'Regelwerk'});
function field(row,key) {
  const v=row[key];
  if(typeof v!=='string'||!v.trim()||v.length>300||/[\u0000-\u001f]/.test(v)) throw Error('invalid_'+key);
  return v.trim();
}
export function renderAppMail(row) {
  let subject, lines, link=true;
  switch (row.kind ?? 'participation_confirmed') {
    case 'participation_confirmed': {
      const team=field(row,'team_name'), event=field(row,'event_name');
      const amount=Number(row.paid_amount);
      if(row.paid_amount==null||row.paid_amount===''||!Number.isFinite(amount)||amount<0) throw Error('invalid_paid_amount');
      const euros=new Intl.NumberFormat('de-DE',{style:'currency',currency:'EUR'}).format(amount);
      subject=amount===0?'Euer BKL-Team ist bestätigt':'Zahlung eingegangen: Euer BKL-Team ist bestätigt';
      lines=['Hallo Team '+team+',',amount===0?'Euer Team ist verbindlich für '+event+' angemeldet. Für diese Anmeldung fällt kein Startgeld an.':'Wir haben das vollständige Startgeld von '+euros+' verbucht. Euer Team ist verbindlich für '+event+' angemeldet.'];
      break;
    }
    case 'replacement_confirmed':
      subject='Deine Teilnahme am BKL ist bestätigt';
      lines=['Du bist jetzt verbindlich für '+field(row,'event_name')+' im Team '+field(row,'team_name')+' angemeldet.'];
      break;
    case 'event_changed': {
      const changes=row.changes;
      if(!Array.isArray(changes)||!changes.length||!changes.every(k=>Object.hasOwn(labels,k))) throw Error('invalid_changes');
      if(row.reaccept_rules===true && !changes.includes('rules')) throw Error('invalid_reacceptance');
      subject='Wichtige Änderung zum Bierkistenlauf';
      lines=['Bei '+field(row,'event_name')+' hat sich Folgendes geändert: '+[...new Set(changes)].map(k=>labels[k]).join(', ')+'.','Die aktualisierten Angaben findest du in der BKL-App.'];
      if(row.reaccept_rules===true && row.active_participant===true) lines.push('Bitte bestätige das aktualisierte Regelwerk in der App erneut.');
      break;
    }
    case 'account_deleted':
      subject='Dein BKL-Konto wurde gelöscht';
      lines=['Dein Konto beim Bierkistenlauf Polch wurde erfolgreich gelöscht.'];link=false;
      break;
    default: throw Error('unsupported_mail_kind');
  }
  const sign='Euer Orga-Team vom Bierkistenlauf Polch';
  const text=[...lines,...(link?['BKL-App: '+app]:[]),sign].join('\n\n');
  const html='<html lang="de"><body bgcolor="#000000" style="margin:0;background:#000000;color:#ffffff;font:16px Arial,sans-serif"><table role="presentation" width="100%" bgcolor="#000000"><tr><td align="center"><table role="presentation" width="100%" bgcolor="#000000" style="max-width:600px;color:#ffffff"><tr><td><img width="600" src="'+app+'assets/bkl-logo.png" alt="Bierkistenlauf Polch" style="display:block;width:100%;height:auto"></td></tr><tr><td style="padding:24px;color:#ffffff"><h1 style="color:#ffffff">'+escape(subject)+'</h1>'+lines.map(x=>'<p>'+escape(x)+'</p>').join('')+(link?'<p><a style="display:inline-block;padding:12px 16px;background:#ff882f;color:#151515;text-decoration:none;font-weight:bold" href="'+app+'">Zur BKL-App</a></p>':'')+'<p>'+escape(sign)+'</p></td></tr></table></td></tr></table></body></html>';

  return {subject,text,html};
}
