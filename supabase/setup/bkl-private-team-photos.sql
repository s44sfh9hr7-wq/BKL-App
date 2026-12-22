-- Private team images, scoped to an exact BKL and active membership.
create table bkl_team_internal.team_photos (
 team_id uuid primary key references public.teams(id) on delete cascade,
 jpeg_base64 text not null,
 constraint bkl_team_photo_jpeg check (
  length(jpeg_base64) between 4 and 196608 and length(jpeg_base64)%4=0
  and left(jpeg_base64,4)='/9j/'
  and jpeg_base64 ~ '^[A-Za-z0-9+/]+={0,2}$'
  and substring(decode(jpeg_base64,'base64') from 1 for 3)=decode('ffd8ff','hex')
  and right(encode(decode(jpeg_base64,'base64'),'hex'),4)='ffd9'
 )
);
alter table bkl_team_internal.team_photos enable row level security;
revoke all on bkl_team_internal.team_photos from public, anon, authenticated;
create function bkl_team_internal.team_photo(p_event_id uuid,p_team_id uuid,p_action text,p_jpeg text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
 v_uid uuid := auth.uid();
 v_team_event uuid;
 v_status text;
 v_test boolean;
 v_captain uuid;
 v_member_captain boolean;
 v_team_status text;
 v_photo text;
 v_write boolean;
begin
 if v_uid is null or bkl_account_internal.active_session() is not true
   or not exists(select 1 from public.profiles p where p.id=v_uid and p.account_locked is not true)
   or coalesce(auth.jwt()->>'is_anonymous','false')='true'
 then raise exception 'Kein Zugriff auf das Teamfoto.' using errcode='42501';end if;
 if p_action is null or p_action not in ('get','save','remove') then raise exception 'Ungültige Aktion.';end if;
 select coalesce(s.teams_event_id,e.id),e.app_data->>'status',coalesce(e.app_data->>'type','regular')='test'
 into v_team_event,v_status,v_test
 from public.bkl_event_state e left join public.bkl_race_settings s on s.event_id=e.id
 where e.id=p_event_id
   and e.app_data->>'status' in ('published','registration-open','registration-closed','running','completed','archived')
   and coalesce(e.app_data->>'historicalEntry','false')<>'true'
 for share of e;
 if not found or v_team_event is null
  or v_test is distinct from coalesce(public.is_admin(),false)
  or (v_test and bkl_team_internal.rehearsal_link_ok(p_event_id,v_team_event) is not true)
  or exists(select 1 from public.bkl_event_state x left join public.bkl_race_settings s on s.event_id=x.id
     where x.id<>p_event_id and coalesce(s.teams_event_id,x.id)=v_team_event)
 then raise exception 'Kein Zugriff auf das Teamfoto.' using errcode='42501';end if;
 -- Lock exact membership, captain and team. A concurrent removal/transfer must wait
 -- for the photo transaction and vice versa.
 select t.captain_id,m.is_captain,t.status::text into v_captain,v_member_captain,v_team_status
 from public.teams t join public.team_members m on m.team_id=t.id and m.event_id=t.event_id
 where t.id=p_team_id and t.event_id=v_team_event and m.user_id=v_uid
 and m.status='active' and m.removed_at is null and t.status<>'withdrawn'
 for share of t,m;
 if not found then raise exception 'Kein Zugriff auf das Teamfoto.' using errcode='42501';end if;
 v_write := (v_captain=v_uid) is true and v_member_captain is true and v_status not in ('completed','archived');
 if p_action<>'get' and not v_write then raise exception 'Nur der aktive Teamkapitän kann das Foto bearbeiten.' using errcode='42501';end if;
 if p_action='save' then
   insert into bkl_team_internal.team_photos(team_id,jpeg_base64) values(p_team_id,p_jpeg)
     on conflict(team_id) do update set jpeg_base64=excluded.jpeg_base64;
 elsif p_action='remove' then
   delete from bkl_team_internal.team_photos where team_id=p_team_id;
 end if;
 select jpeg_base64 into v_photo from bkl_team_internal.team_photos where team_id=p_team_id;
 return jsonb_build_object('ok',true,'team_id',p_team_id,'can_edit',v_write,'jpeg_base64',v_photo);
end; $$;
revoke all on function bkl_team_internal.team_photo(uuid,uuid,text,text) from public, anon, authenticated;
grant execute on function bkl_team_internal.team_photo(uuid,uuid,text,text) to authenticated;
create function public.bkl_team_photo(p_event_id uuid,p_team_id uuid,p_action text,p_jpeg text default null)
returns jsonb language sql set search_path='' as $$
 select bkl_team_internal.team_photo(p_event_id,p_team_id,p_action,p_jpeg);
$$;
revoke all on function public.bkl_team_photo(uuid,uuid,text,text) from public, anon, authenticated;
grant execute on function public.bkl_team_photo(uuid,uuid,text,text) to authenticated;
