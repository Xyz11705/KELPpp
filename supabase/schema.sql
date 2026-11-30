-- =====================================================================
-- Kelp — Supabase database setup
-- Paste this whole file into Supabase → SQL Editor → New query → Run.
-- Safe to run again: it only creates what is missing and never
-- overwrites staff you have already edited.
-- =====================================================================

-- ---------- tables ----------
create table if not exists public.staff (
  key        text primary key,
  data       jsonb not null,               -- name/role/area/duties/hours/tasks in 3 languages
  active     boolean not null default true,
  sort       int not null default 0,
  start_min  int,                          -- first shift start, minutes after midnight (for auto "Late")
  updated_at timestamptz not null default now()
);

create table if not exists public.profiles (
  id        uuid primary key references auth.users(id) on delete cascade,
  username  text not null unique check (username ~ '^[a-z0-9._-]{3,20}$'),
  role      text not null check (role in ('admin','supervisor','staff')),
  staff_key text unique references public.staff(key) on delete set null
);
alter table public.profiles add column if not exists label text;
alter table public.profiles add column if not exists code_hash text;   -- keyed fingerprint of the password (never the password)
create unique index if not exists profiles_code_hash on public.profiles(code_hash);

-- wrong-password counter for the login lockout (only the server can see it)
create table if not exists public.login_fails (
  id bigserial primary key,
  ip text not null,
  at timestamptz not null default now()
);
create index if not exists login_fails_ip_at on public.login_fails(ip, at);

create table if not exists public.attendance (
  day       date not null,
  staff_key text not null references public.staff(key) on delete cascade,
  status    text not null check (status in ('P','A','L','T')),
  at        timestamptz not null default now(),
  by        uuid default auth.uid(),
  primary key (day, staff_key)
);

create table if not exists public.task_done (
  day       date not null,
  staff_key text not null references public.staff(key) on delete cascade,
  task_id   text not null,
  at        timestamptz not null default now(),
  by        uuid default auth.uid(),
  primary key (day, staff_key, task_id)
);

create table if not exists public.extra_jobs (
  id         uuid primary key default gen_random_uuid(),
  day        date not null,
  staff_key  text not null references public.staff(key) on delete cascade,
  text       text not null check (char_length(text) between 1 and 200),
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now()
);
create index if not exists extra_jobs_day on public.extra_jobs(day);

-- ---------- helper functions ----------
-- The household's local date (change the time zone here if you move).
create or replace function public.kelp_today() returns date
language sql stable as $$ select (now() at time zone 'Asia/Kolkata')::date $$;

create or replace function public.kelp_role() returns text
language sql stable security definer set search_path = public
as $$ select role from public.profiles where id = auth.uid() $$;

create or replace function public.kelp_staff() returns text
language sql stable security definer set search_path = public
as $$ select staff_key from public.profiles where id = auth.uid() $$;

create or replace function public.kelp_team() returns boolean
language sql stable security definer set search_path = public
as $$ select coalesce((select role in ('admin','supervisor') from public.profiles where id = auth.uid()), false) $$;

-- Staff check in themselves. The server decides Present or Late
-- (late = more than 15 minutes after their first shift starts),
-- so nobody can mark themselves present for another day.
create or replace function public.kelp_check_in() returns text
language plpgsql security definer set search_path = public as $$
declare
  k text := public.kelp_staff();
  s int;
  m int;
  local_now timestamp := now() at time zone 'Asia/Kolkata';
  result text;
begin
  if k is null then raise exception 'not linked to a staff member'; end if;
  select start_min into s from public.staff where key = k and active;
  if not found then raise exception 'staff member is not active'; end if;
  m := extract(hour from local_now)::int * 60 + extract(minute from local_now)::int;
  insert into public.attendance(day, staff_key, status, at, by)
  values (public.kelp_today(), k, case when s is not null and m > s + 15 then 'T' else 'P' end, now(), auth.uid())
  on conflict (day, staff_key) do nothing;
  select status into result from public.attendance where day = public.kelp_today() and staff_key = k;
  return result;
end $$;

create or replace function public.kelp_touch() returns trigger language plpgsql as $$
begin new.updated_at := now(); return new; end $$;
drop trigger if exists staff_touch on public.staff;
create trigger staff_touch before update on public.staff for each row execute function public.kelp_touch();

-- ---------- permissions ----------
revoke all on public.staff, public.profiles, public.attendance, public.task_done, public.extra_jobs, public.login_fails from anon;
revoke all on public.login_fails from authenticated;
grant select, insert, update, delete on public.staff, public.attendance, public.task_done, public.extra_jobs to authenticated;
revoke all on public.profiles from authenticated;
grant select (id, label, role, staff_key) on public.profiles to authenticated;
revoke execute on function public.kelp_check_in() from public, anon;
grant execute on function public.kelp_check_in(), public.kelp_today(), public.kelp_role(), public.kelp_staff(), public.kelp_team() to authenticated;

alter table public.staff      enable row level security;
alter table public.profiles   enable row level security;
alter table public.attendance enable row level security;
alter table public.task_done  enable row level security;
alter table public.extra_jobs enable row level security;
alter table public.login_fails enable row level security;  -- no policies: server only

-- staff list: team sees everyone, staff see only themselves; only admin edits
drop policy if exists staff_read  on public.staff;
drop policy if exists staff_admin on public.staff;
create policy staff_read  on public.staff for select to authenticated using (public.kelp_team() or key = public.kelp_staff());
create policy staff_admin on public.staff for all    to authenticated using (public.kelp_role() = 'admin') with check (public.kelp_role() = 'admin');

-- logins: you see your own; admin sees all. Changes only via the Netlify functions.
drop policy if exists profiles_read on public.profiles;
create policy profiles_read on public.profiles for select to authenticated using (id = auth.uid() or public.kelp_role() = 'admin');

-- attendance: team marks anyone (any day); staff can only read their own (they check in via kelp_check_in)
drop policy if exists att_read on public.attendance;
drop policy if exists att_team on public.attendance;
create policy att_read on public.attendance for select to authenticated using (public.kelp_team() or staff_key = public.kelp_staff());
create policy att_team on public.attendance for all    to authenticated using (public.kelp_team()) with check (public.kelp_team() and by = auth.uid());

-- jobs done: team ticks for anyone; staff tick only their own, only today
drop policy if exists done_read       on public.task_done;
drop policy if exists done_team       on public.task_done;
drop policy if exists done_own_insert on public.task_done;
drop policy if exists done_own_update on public.task_done;
drop policy if exists done_own_delete on public.task_done;
create policy done_read       on public.task_done for select to authenticated using (public.kelp_team() or staff_key = public.kelp_staff());
create policy done_team       on public.task_done for all    to authenticated using (public.kelp_team()) with check (public.kelp_team());
create policy done_own_insert on public.task_done for insert to authenticated with check (staff_key = public.kelp_staff() and day = public.kelp_today() and by = auth.uid());
create policy done_own_update on public.task_done for update to authenticated using (staff_key = public.kelp_staff() and day = public.kelp_today()) with check (staff_key = public.kelp_staff() and day = public.kelp_today() and by = auth.uid());
create policy done_own_delete on public.task_done for delete to authenticated using (staff_key = public.kelp_staff() and day = public.kelp_today());

-- one-day jobs: team adds/removes; staff see their own
drop policy if exists extra_read on public.extra_jobs;
drop policy if exists extra_team on public.extra_jobs;
create policy extra_read on public.extra_jobs for select to authenticated using (public.kelp_team() or staff_key = public.kelp_staff());
create policy extra_team on public.extra_jobs for all    to authenticated using (public.kelp_team()) with check (public.kelp_team());

-- ---------- live updates between phones ----------
do $$
declare t text;
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    foreach t in array array['staff','attendance','task_done','extra_jobs','profiles'] loop
      begin
        execute format('alter publication supabase_realtime add table public.%I', t);
      exception when duplicate_object then null;
      end;
    end loop;
  end if;
end $$;

-- ---------- your 11 staff (only added if missing) ----------
insert into public.staff (key, data, active, sort, start_min) values ('babitha', $kelp${"name":["Babitha","बबीता","బబిత"],"role":["Cook","रसोइया","వంటమనిషి"],"area":["Kitchen","रसोई","వంటగది"],"hours":"9:45 AM–2:00 PM; 6:00–8:30 PM","duties":["Prepare breakfast, lunch and dinner; clean kitchen and fridge","नाश्ता, दोपहर और रात का खाना बनाना; रसोई और फ्रिज साफ़ करना","అల్పాహారం, భోజనం, రాత్రి భోజనం వండడం; వంటగది, ఫ్రిజ్ శుభ్రం చేయడం"],"tasks":[{"id":"t1","t":["Prepare breakfast","नाश्ता बनाएँ","అల్పాహారం చేయండి"],"days":null},{"id":"t2","t":["Cut vegetables","सब्ज़ियाँ काटें","కూరగాయలు కోయండి"],"days":null},{"id":"t3","t":["Prepare lunch","दोपहर का खाना बनाएँ","మధ్యాహ్న భోజనం చేయండి"],"days":null},{"id":"t4","t":["Prepare dinner","रात का खाना बनाएँ","రాత్రి భోజనం చేయండి"],"days":null},{"id":"t5","t":["Clean kitchen area","रसोई साफ़ करें","వంటగది శుభ్రం చేయండి"],"days":null},{"id":"t6","t":["Clean stove","चूल्हा साफ़ करें","స్టవ్ శుభ్రం చేయండి"],"days":null},{"id":"t7","t":["Clean fridge","फ्रिज साफ़ करें","ఫ్రిజ్ శుభ్రం చేయండి"],"days":null},{"id":"t8","t":["Check vegetables for next cooking","अगली बार के लिए सब्ज़ियाँ देखें","తర్వాతి వంటకు కూరగాయలు చూడండి"],"days":null}],"off":[]}$kelp$::jsonb, true, 1, 585) on conflict (key) do nothing;
insert into public.staff (key, data, active, sort, start_min) values ('lakshmi', $kelp${"name":["Lakshmi","लक्ष्मी","లక్ష్మి"],"role":["Housekeeping / Laundry","सफ़ाई / कपड़े धोना","ఇంటి శుభ్రత / బట్టలు"],"area":["Ground, 1st and 2nd floors","भूतल, पहली और दूसरी मंज़िल","గ్రౌండ్, 1వ, 2వ అంతస్తులు"],"hours":"10:00 AM–6:00 PM","duties":["Assist in kitchen until 11:30 AM; wash, fold and arrange clothes","11:30 तक रसोई में मदद; कपड़े धोना, तह करना, रखना","11:30 వరకు వంటగదిలో సహాయం; బట్టలు ఉతకడం, మడవడం, సర్దడం"],"tasks":[{"id":"t1","t":["Assist in kitchen until 11:30 AM","11:30 तक रसोई में मदद करें","11:30 వరకు వంటగదిలో సహాయం చేయండి"],"days":null},{"id":"t2","t":["Wash clothes","कपड़े धोएँ","బట్టలు ఉతకండి"],"days":null},{"id":"t3","t":["Fold and arrange clothes in wardrobes","कपड़े तह करके अलमारी में रखें","బట్టలు మడిచి బీరువాలో పెట్టండి"],"days":null},{"id":"t4","t":["Manage laundry in/out","कपड़ों का आना-जाना संभालें","లాండ్రీ లోపలికి/బయటికి చూసుకోండి"],"days":null}],"off":[]}$kelp$::jsonb, true, 2, 600) on conflict (key) do nothing;
insert into public.staff (key, data, active, sort, start_min) values ('sushma', $kelp${"name":["Sushma","सुषमा","సుష్మ"],"role":["Housekeeping / Garden support","सफ़ाई / बगीचे में मदद","ఇంటి శుభ్రత / తోట సహాయం"],"area":["Ground floor; 3rd floor","भूतल; तीसरी मंज़िल","గ్రౌండ్ ఫ్లోర్; 3వ అంతస్తు"],"hours":"9:30 AM–4:00 PM","duties":["Sweeping, mopping, dusting; temple help; water plants","झाड़ू, पोछा, धूल; मंदिर में मदद; पौधों को पानी","ఊడ్చడం, తుడవడం, దుమ్ము దులపడం; గుడిలో సహాయం; మొక్కలకు నీరు"],"tasks":[{"id":"t1","t":["Sweeping – 3rd floor","झाड़ू – तीसरी मंज़िल","3వ అంతస్తు ఊడ్చండి"],"days":null},{"id":"t2","t":["Mopping and dusting – 3rd floor","पोछा और धूल – तीसरी मंज़िल","3వ అంతస్తు తుడిచి దుమ్ము దులపండి"],"days":null},{"id":"t3","t":["Morning temple help (ground floor)","सुबह मंदिर में मदद (भूतल)","ఉదయం గుడిలో సహాయం (గ్రౌండ్ ఫ్లోర్)"],"days":null},{"id":"t4","t":["Water the plants","पौधों को पानी दें","మొక్కలకు నీళ్లు పోయండి"],"days":null}],"off":[]}$kelp$::jsonb, true, 3, 570) on conflict (key) do nothing;
insert into public.staff (key, data, active, sort, start_min) values ('usha', $kelp${"name":["Usha","उषा","ఉష"],"role":["Housekeeping","सफ़ाई","ఇంటి శుభ్రత"],"area":["1st and 2nd floors","पहली और दूसरी मंज़िल","1వ, 2వ అంతస్తులు"],"hours":"10:00 AM–2:00 PM","duties":["Clean and mop floors; washrooms; balconies","फ़र्श की सफ़ाई और पोछा; बाथरूम; बालकनी","అంతస్తులు, బాత్రూమ్‌లు, బాల్కనీలు శుభ్రం చేయడం"],"tasks":[{"id":"t1","t":["Clean and mop 1st floor","पहली मंज़िल साफ़ करें और पोछा लगाएँ","1వ అంతస్తు శుభ్రం చేసి తుడవండి"],"days":null},{"id":"t2","t":["Clean and mop 2nd floor","दूसरी मंज़िल साफ़ करें और पोछा लगाएँ","2వ అంతస్తు శుభ్రం చేసి తుడవండి"],"days":null},{"id":"t3","t":["Clean washrooms","बाथरूम साफ़ करें","బాత్రూమ్‌లు శుభ్రం చేయండి"],"days":null},{"id":"t4","t":["Clean balcony – 1st floor","बालकनी साफ़ करें – पहली मंज़िल","బాల్కనీ శుభ్రం చేయండి – 1వ అంతస్తు"],"days":null},{"id":"t5","t":["Clean balcony – 2nd floor","बालकनी साफ़ करें – दूसरी मंज़िल","బాల్కనీ శుభ్రం చేయండి – 2వ అంతస్తు"],"days":null}],"off":[]}$kelp$::jsonb, true, 4, 600) on conflict (key) do nothing;
insert into public.staff (key, data, active, sort, start_min) values ('seema', $kelp${"name":["Seema","सीमा","సీమ"],"role":["Household supervisor","घर की सुपरवाइज़र","ఇంటి పర్యవేక్షకురాలు"],"area":["1st floor / household","पहली मंज़िल / घर","1వ అంతస్తు / ఇల్లు"],"hours":"6:30–7:30 AM; 11 AM–2 PM; 4:30–8:30 PM","duties":["Check 1st-floor work; clothes, sweeping, mopping; dog duties","पहली मंज़िल का काम जाँचना; कपड़े, झाड़ू-पोछा; कुत्ते की देखभाल","1వ అంతస్తు పని తనిఖీ; బట్టలు, ఊడ్చడం; కుక్క సంరక్షణ"],"tasks":[{"id":"t1","t":["Check completion of 1st-floor work","पहली मंज़िल का काम पूरा जाँचें","1వ అంతస్తు పని పూర్తయిందో చూడండి"],"days":null},{"id":"t2","t":["Make sure cleaning and mopping is done","सफ़ाई और पोछा हुआ है देखें","శుభ్రత, తుడవడం అయిందో చూడండి"],"days":null},{"id":"t3","t":["Dog duties","कुत्ते की देखभाल","కుక్క సంరక్షణ"],"days":null},{"id":"t4","t":["Fold and arrange clothes in wardrobes","कपड़े तह करके अलमारी में रखें","బట్టలు మడిచి బీరువాలో పెట్టండి"],"days":null}],"off":[]}$kelp$::jsonb, true, 5, 390) on conflict (key) do nothing;
insert into public.staff (key, data, active, sort, start_min) values ('madhuri', $kelp${"name":["Madhuri","माधुरी","మాధురి"],"role":["Household supervisor","घर की सुपरवाइज़र","ఇంటి పర్యవేక్షకురాలు"],"area":["2nd floor / household","दूसरी मंज़िल / घर","2వ అంతస్తు / ఇల్లు"],"hours":"6:00 AM–11:00 PM","duties":["Check work completion; attend to Varsha Madam's duties","काम पूरा जाँचना; वर्षा मैडम के काम देखना","పని తనిఖీ; వర్ష మేడమ్ పనులు చూడడం"],"tasks":[{"id":"t1","t":["Check completion of 2nd-floor work","दूसरी मंज़िल का काम पूरा जाँचें","2వ అంతస్తు పని పూర్తయిందో చూడండి"],"days":null},{"id":"t2","t":["Make sure cleaning and mopping is done","सफ़ाई और पोछा हुआ है देखें","శుభ్రత, తుడవడం అయిందో చూడండి"],"days":null},{"id":"t3","t":["Attend to Varsha Madam's duties","वर्षा मैडम के काम देखें","వర్ష మేడమ్ పనులు చూడండి"],"days":null},{"id":"t4","t":["Fold and arrange clothes in wardrobes","कपड़े तह करके अलमारी में रखें","బట్టలు మడిచి బీరువాలో పెట్టండి"],"days":null}],"off":[]}$kelp$::jsonb, true, 6, 360) on conflict (key) do nothing;
insert into public.staff (key, data, active, sort, start_min) values ('pooja', $kelp${"name":["Pooja","पूजा","పూజ"],"role":["Dishwashing","बर्तन धोना","గిన్నెలు కడగడం"],"area":["Kitchen","रसोई","వంటగది"],"hours":"12:00–2:00 PM; 6:00–7:00 PM","duties":["Wash and dry utensils","बर्तन धोना और सुखाना","గిన్నెలు కడగడం, ఆరబెట్టడం"],"tasks":[{"id":"t1","t":["Wash utensils","बर्तन धोएँ","గిన్నెలు కడగండి"],"days":null},{"id":"t2","t":["Dry utensils","बर्तन सुखाएँ","గిన్నెలు ఆరబెట్టండి"],"days":null}],"off":[]}$kelp$::jsonb, true, 7, 720) on conflict (key) do nothing;
insert into public.staff (key, data, active, sort, start_min) values ('suguna', $kelp${"name":["Suguna","सुगुना","సుగుణ"],"role":["Gardener","माली","తోటమాలి"],"area":["Garden","बगीचा","తోట"],"hours":"4:00–5:00 PM","duties":["Keep the garden clean every day","रोज़ बगीचा साफ़ रखना","ప్రతిరోజూ తోట శుభ్రంగా ఉంచడం"],"tasks":[{"id":"t1","t":["Make sure garden is cleaned","बगीचा साफ़ करें","తోట శుభ్రం చేయండి"],"days":null}],"off":[]}$kelp$::jsonb, true, 8, 960) on conflict (key) do nothing;
insert into public.staff (key, data, active, sort, start_min) values ('naresh', $kelp${"name":["Naresh","नरेश","నరేష్"],"role":["Driver / Maintenance","ड्राइवर / देखरेख","డ్రైవర్ / నిర్వహణ"],"area":["Cars / common areas","गाड़ियाँ / आम जगह","కార్లు / సాధారణ ప్రదేశాలు"],"hours":"10:30 AM–8:30 PM","duties":["Drive cars; clean cars; AC filters; water dispensers; garden check","गाड़ी चलाना; गाड़ी साफ़ करना; AC फ़िल्टर; पानी डिस्पेंसर; बगीचा जाँच","కార్లు నడపడం, శుభ్రం చేయడం; AC ఫిల్టర్లు; వాటర్ డిస్పెన్సర్లు; తోట తనిఖీ"],"tasks":[{"id":"t1","t":["Clean cars inside and outside","गाड़ियाँ अंदर-बाहर साफ़ करें","కారును లోపల, బయట శుభ్రం చేయండి"],"days":null},{"id":"t2","t":["Check cables and accessories (do not take cables)","केबल और सामान जाँचें (केबल न लें)","కేబుల్స్, వస్తువులు చూడండి (కేబుల్స్ తీసుకోవద్దు)"],"days":null},{"id":"t3","t":["Clean AC filters and fans","AC फ़िल्टर और पंखे साफ़ करें","AC ఫిల్టర్లు, ఫ్యాన్లు శుభ్రం చేయండి"],"days":[3]},{"id":"t4","t":["Check items going in/out of cars","गाड़ी में आने-जाने वाला सामान जाँचें","కారులో వచ్చే/వెళ్లే వస్తువులు చూడండి"],"days":null},{"id":"t5","t":["Check water dispensers","पानी के डिस्पेंसर जाँचें","వాటర్ డిస్పెన్సర్లు చూడండి"],"days":null},{"id":"t6","t":["Check garden and walking areas","बगीचा और चलने की जगह जाँचें","తోట, నడక ప్రదేశాలు చూడండి"],"days":null},{"id":"t7","t":["Vehicle ready and handover","गाड़ी तैयार रखें और सौंपें","కారు సిద్ధం చేసి అప్పగించండి"],"days":null},{"id":"t8","t":["Drive when needed","ज़रूरत पर गाड़ी चलाएँ","అవసరమైనప్పుడు డ్రైవ్ చేయండి"],"days":null}],"off":[]}$kelp$::jsonb, true, 9, 630) on conflict (key) do nothing;
insert into public.staff (key, data, active, sort, start_min) values ('pratam', $kelp${"name":["Pratam","प्रतम","ప్రతమ్"],"role":["Driver / Maintenance","ड्राइवर / देखरेख","డ్రైవర్ / నిర్వహణ"],"area":["Cars / common areas","गाड़ियाँ / आम जगह","కార్లు / సాధారణ ప్రదేశాలు"],"hours":"9:00 AM–7:00 PM","duties":["Drive cars; clean cars; AC filters; water dispensers; garden check","गाड़ी चलाना; गाड़ी साफ़ करना; AC फ़िल्टर; पानी डिस्पेंसर; बगीचा जाँच","కార్లు నడపడం, శుభ్రం చేయడం; AC ఫిల్టర్లు; వాటర్ డిస్పెన్సర్లు; తోట తనిఖీ"],"tasks":[{"id":"t1","t":["Clean cars inside and outside","गाड़ियाँ अंदर-बाहर साफ़ करें","కారును లోపల, బయట శుభ్రం చేయండి"],"days":null},{"id":"t2","t":["Check cables and accessories (do not take cables)","केबल और सामान जाँचें (केबल न लें)","కేబుల్స్, వస్తువులు చూడండి (కేబుల్స్ తీసుకోవద్దు)"],"days":null},{"id":"t3","t":["Clean AC filters and fans","AC फ़िल्टर और पंखे साफ़ करें","AC ఫిల్టర్లు, ఫ్యాన్లు శుభ్రం చేయండి"],"days":[3]},{"id":"t4","t":["Check items going in/out of cars","गाड़ी में आने-जाने वाला सामान जाँचें","కారులో వచ్చే/వెళ్లే వస్తువులు చూడండి"],"days":null},{"id":"t5","t":["Check water dispensers","पानी के डिस्पेंसर जाँचें","వాటర్ డిస్పెన్సర్లు చూడండి"],"days":null},{"id":"t6","t":["Check garden and walking areas","बगीचा और चलने की जगह जाँचें","తోట, నడక ప్రదేశాలు చూడండి"],"days":null},{"id":"t7","t":["Vehicle ready and handover","गाड़ी तैयार रखें और सौंपें","కారు సిద్ధం చేసి అప్పగించండి"],"days":null},{"id":"t8","t":["Drive when needed","ज़रूरत पर गाड़ी चलाएँ","అవసరమైనప్పుడు డ్రైవ్ చేయండి"],"days":null}],"off":[]}$kelp$::jsonb, true, 10, 540) on conflict (key) do nothing;
insert into public.staff (key, data, active, sort, start_min) values ('radhe', $kelp${"name":["Radhe","राधे","రాధే"],"role":["Driver / Maintenance","ड्राइवर / देखरेख","డ్రైవర్ / నిర్వహణ"],"area":["Cars / common areas","गाड़ियाँ / आम जगह","కార్లు / సాధారణ ప్రదేశాలు"],"hours":"10:30 AM–8:30 PM","duties":["Drive cars; clean cars; AC filters; water dispensers; garden check","गाड़ी चलाना; गाड़ी साफ़ करना; AC फ़िल्टर; पानी डिस्पेंसर; बगीचा जाँच","కార్లు నడపడం, శుభ్రం చేయడం; AC ఫిల్టర్లు; వాటర్ డిస్పెన్సర్లు; తోట తనిఖీ"],"tasks":[{"id":"t1","t":["Clean cars inside and outside","गाड़ियाँ अंदर-बाहर साफ़ करें","కారును లోపల, బయట శుభ్రం చేయండి"],"days":null},{"id":"t2","t":["Check cables and accessories (do not take cables)","केबल और सामान जाँचें (केबल न लें)","కేబుల్స్, వస్తువులు చూడండి (కేబుల్స్ తీసుకోవద్దు)"],"days":null},{"id":"t3","t":["Clean AC filters and fans","AC फ़िल्टर और पंखे साफ़ करें","AC ఫిల్టర్లు, ఫ్యాన్లు శుభ్రం చేయండి"],"days":[3]},{"id":"t4","t":["Check items going in/out of cars","गाड़ी में आने-जाने वाला सामान जाँचें","కారులో వచ్చే/వెళ్లే వస్తువులు చూడండి"],"days":null},{"id":"t5","t":["Check water dispensers","पानी के डिस्पेंसर जाँचें","వాటర్ డిస్పెన్సర్లు చూడండి"],"days":null},{"id":"t6","t":["Check garden and walking areas","बगीचा और चलने की जगह जाँचें","తోట, నడక ప్రదేశాలు చూడండి"],"days":null},{"id":"t7","t":["Vehicle ready and handover","गाड़ी तैयार रखें और सौंपें","కారు సిద్ధం చేసి అప్పగించండి"],"days":null},{"id":"t8","t":["Drive when needed","ज़रूरत पर गाड़ी चलाएँ","అవసరమైనప్పుడు డ్రైవ్ చేయండి"],"days":null}],"off":[]}$kelp$::jsonb, true, 11, 630) on conflict (key) do nothing;

-- ---------- done ----------
-- There is no admin to create here. The first time you log in to the app with the
-- password you set as KELP_FIRST_ADMIN_PASSWORD in Netlify, Kelp creates the admin.
select 'Kelp database is ready' as status, count(*) as staff from public.staff;
