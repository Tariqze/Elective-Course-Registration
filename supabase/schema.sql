-- =====================================================================
-- Elective Course Registration — Supabase schema
-- تسجيل المقررات الاختيارية — قاعدة البيانات
--
-- كيفية التشغيل: Supabase → SQL Editor → New query → الصق الملف كاملًا → Run.
-- الملف قابل لإعادة التشغيل أكثر من مرة دون فقدان بيانات.
--
-- التصميم: لا يصل المتصفح إلى الجداول مباشرة أبدًا. كل العمليات تمر عبر
-- دوال (RPC) تتحقق من هوية المستخدم برمز جلسة، وتُرجع لكل دور ما يحق له فقط.
-- (للنموذج التجريبي: بديل الدخول الموحد SSO وسجل التدقيق الكامل مستقبلًا.)
-- =====================================================================

create schema if not exists extensions;
create extension if not exists pgcrypto with schema extensions;

-- ---------------------------------------------------------------- tables
create table if not exists app_admin (
  id int primary key default 1 check (id = 1),
  pw_hash text not null
);

create table if not exists app_meta (
  id int primary key default 1 check (id = 1),
  version bigint not null default 0
);
insert into app_meta (id) values (1) on conflict do nothing;

create table if not exists app_config (
  year int primary key check (year in (3, 6)),
  is_open boolean not null default false,
  require_all boolean not null default true,
  published boolean not null default false,
  stale boolean not null default false
);
insert into app_config (year) values (3), (6) on conflict do nothing;

create table if not exists app_courses (
  id text primary key,
  year int not null check (year in (3, 6)),
  code text not null,
  name_ar text not null default '',
  name_en text not null default '',
  seats_m int not null default 0 check (seats_m >= 0),
  seats_f int not null default 0 check (seats_f >= 0),
  criterion text not null default 'gpa' check (criterion in ('gpa', 'time', 'both', 'none')),
  w_gpa int not null default 50 check (w_gpa between 0 and 100)
);

create table if not exists app_students (
  id text primary key,
  year int not null check (year in (3, 6)),
  name_ar text not null default '',
  name_en text not null default '',
  gender text not null check (gender in ('M', 'F')),
  gpa numeric(4, 2) not null check (gpa between 0 and 5),
  eligible boolean not null default true,
  pw_hash text,
  init_pw text not null default ''
);

create table if not exists app_prefs (
  sid text primary key references app_students (id) on delete cascade,
  rank jsonb not null default '[]',
  submitted_at bigint not null,
  updated_at bigint not null
);

create table if not exists app_results (
  year int not null,
  track text not null check (track in ('M', 'F')),
  data jsonb not null,
  primary key (year, track)
);

create table if not exists app_log (
  n bigserial primary key,
  at bigint,
  usr text,
  ar text,
  en text
);

create table if not exists app_sessions (
  token uuid primary key default gen_random_uuid(),
  role text not null check (role in ('admin', 'student')),
  sid text,
  expires timestamptz not null
);

create table if not exists app_attempts (
  k text primary key,
  fails int not null default 0,
  locked_until timestamptz
);

-- الجداول مغلقة تمامًا أمام المتصفح (RLS مفعّل بلا سياسات + سحب الصلاحيات)
do $$
declare t text;
begin
  foreach t in array array['app_admin','app_meta','app_config','app_courses','app_students',
                           'app_prefs','app_results','app_log','app_sessions','app_attempts']
  loop
    execute format('alter table %I enable row level security', t);
    execute format('revoke all on table %I from public', t);
    begin
      execute format('revoke all on table %I from anon, authenticated', t);
    exception when undefined_object then null;
    end;
  end loop;
end $$;

-- ---------------------------------------------------------------- helpers
create or replace function app_now_ms() returns bigint
language sql stable as $$ select (extract(epoch from clock_timestamp()) * 1000)::bigint $$;

-- يتحقق من رمز الجلسة ويرجع المعرّف ('admin' أو الرقم الجامعي)
create or replace function app_auth(p_token uuid, p_role text) returns text
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare s app_sessions;
begin
  select * into s from app_sessions where token = p_token and expires > now();
  if not found or s.role <> p_role then
    raise exception 'unauthorized';
  end if;
  return coalesce(s.sid, 'admin');
end $$;

-- يُستدعى من محرر SQL فقط (بصلاحيات المالك) لتعيين كلمة مرور المدير
create or replace function app_set_admin_password(p_pw text) returns text
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
begin
  if p_pw is null or length(p_pw) < 8 or upper(p_pw) like 'CHANGE%ME%' then
    raise exception 'كلمة المرور قصيرة أو افتراضية: استخدم 8 أحرف على الأقل وكلمة خاصة بك';
  end if;
  insert into app_admin (id, pw_hash) values (1, crypt(p_pw, gen_salt('bf', 10)))
  on conflict (id) do update set pw_hash = excluded.pw_hash;
  delete from app_sessions where role = 'admin';
  return 'ok';
end $$;

create or replace function app_register_fail(p_key text) returns void
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
begin
  insert into app_attempts (k, fails) values (p_key, 1)
  on conflict (k) do update set fails = app_attempts.fails + 1;
  update app_attempts set fails = 0, locked_until = now() + interval '30 seconds'
  where k = p_key and fails >= 5;
end $$;

-- ---------------------------------------------------------------- login
create or replace function app_login(p_user text, p_pw text) returns jsonb
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare
  v_key text := lower(trim(coalesce(p_user, '')));
  a app_attempts;
  s app_students;
  v_hash text;
  v_tok uuid;
begin
  if v_key = '' or p_pw is null or p_pw = '' then
    return jsonb_build_object('error', 'invalid');
  end if;
  select * into a from app_attempts where k = v_key;
  if found and a.locked_until is not null and a.locked_until > now() then
    return jsonb_build_object('error', 'locked',
      'wait', ceil(extract(epoch from a.locked_until - now()))::int);
  end if;
  delete from app_sessions where expires < now();

  if v_key = 'admin' then
    select pw_hash into v_hash from app_admin where id = 1;
    if v_hash is null then return jsonb_build_object('error', 'admin_not_set'); end if;
    if crypt(p_pw, v_hash) <> v_hash then
      perform app_register_fail(v_key);
      return jsonb_build_object('error', 'invalid');
    end if;
    insert into app_sessions (role, expires) values ('admin', now() + interval '12 hours')
    returning token into v_tok;
    delete from app_attempts where k = v_key;
    return jsonb_build_object('role', 'admin', 'token', v_tok, 'id', 'admin');
  end if;

  select * into s from app_students where id = trim(p_user);
  if not found then
    perform app_register_fail(v_key);
    return jsonb_build_object('error', 'not_listed');
  end if;
  if s.pw_hash is null or crypt(p_pw, s.pw_hash) <> s.pw_hash then
    perform app_register_fail(v_key);
    return jsonb_build_object('error', 'invalid');
  end if;
  if not s.eligible then
    return jsonb_build_object('error', 'not_eligible');
  end if;
  insert into app_sessions (role, sid, expires) values ('student', s.id, now() + interval '12 hours')
  returning token into v_tok;
  delete from app_attempts where k = v_key;
  return jsonb_build_object('role', 'student', 'token', v_tok, 'id', s.id);
end $$;

create or replace function app_logout(p_token uuid) returns void
language sql security definer set search_path = public, pg_temp as $$
  delete from app_sessions where token = p_token;
$$;

-- ---------------------------------------------------------------- student
create or replace function app_student_get(p_token uuid) returns jsonb
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare
  v_sid text := app_auth(p_token, 'student');
  s app_students;
  c app_config;
  p app_prefs;
  r app_results;
  v_res jsonb := null;
begin
  select * into s from app_students where id = v_sid;
  if not found or not s.eligible then raise exception 'unauthorized'; end if;
  select * into c from app_config where year = s.year;
  select * into p from app_prefs where sid = s.id;
  if c.published then
    select * into r from app_results where year = s.year and track = s.gender;
    if found then
      v_res := jsonb_build_object(
        'runAt', r.data->'runAt',
        'assign', coalesce((select jsonb_agg(x) from jsonb_array_elements(r.data->'assign') x
                            where x->>'sid' = s.id), '[]'::jsonb),
        'un', '[]'::jsonb, 'warn', '[]'::jsonb);
    end if;
  end if;
  return jsonb_build_object(
    'student', jsonb_build_object('id', s.id, 'nameAr', s.name_ar, 'nameEn', s.name_en,
               'gender', s.gender, 'gpa', s.gpa, 'eligible', s.eligible, 'year', s.year),
    'config', jsonb_build_object('open', c.is_open, 'requireAll', c.require_all, 'published', c.published),
    'courses', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'year', year, 'code', code,
        'nameAr', name_ar, 'nameEn', name_en, 'seatsM', seats_m, 'seatsF', seats_f,
        'criterion', criterion, 'wGpa', w_gpa) order by code)
        from app_courses where year = s.year), '[]'::jsonb),
    'prefs', case when p.sid is null then null else
        jsonb_build_object('rank', p.rank, 'submittedAt', p.submitted_at, 'updatedAt', p.updated_at) end,
    'result', v_res);
end $$;

create or replace function app_student_submit(p_token uuid, p_rank jsonb) returns jsonb
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare
  v_sid text := app_auth(p_token, 'student');
  s app_students;
  c app_config;
  v_rank jsonb;
  v_avail int;
  v_n int;
  v_now bigint := app_now_ms();
  v_sub bigint;
begin
  select * into s from app_students where id = v_sid;
  if not found or not s.eligible then raise exception 'unauthorized'; end if;
  select * into c from app_config where year = s.year;
  if not c.is_open then return jsonb_build_object('error', 'closed'); end if;
  if p_rank is null or jsonb_typeof(p_rank) <> 'array' then
    return jsonb_build_object('error', 'empty');
  end if;

  select count(*) into v_avail from app_courses
   where year = s.year and case when s.gender = 'M' then seats_m else seats_f end > 0;

  -- يُبقي المقررات المتاحة لشطر الطالب فقط، دون تكرار، وبنفس الترتيب
  select coalesce(jsonb_agg(id order by ord), '[]'::jsonb) into v_rank from (
    select distinct on (e.v) e.v as id, e.ord
    from jsonb_array_elements_text(p_rank) with ordinality as e(v, ord)
    join app_courses co on co.id = e.v and co.year = s.year
     and case when s.gender = 'M' then co.seats_m else co.seats_f end > 0
    order by e.v, e.ord
  ) q;
  v_n := jsonb_array_length(v_rank);
  if v_n = 0 then return jsonb_build_object('error', 'empty'); end if;
  if c.require_all and v_n < v_avail then
    return jsonb_build_object('error', 'need_all', 'n', v_avail);
  end if;

  select submitted_at into v_sub from app_prefs where sid = s.id;
  insert into app_prefs (sid, rank, submitted_at, updated_at)
  values (s.id, v_rank, coalesce(v_sub, v_now), v_now)
  on conflict (sid) do update set rank = excluded.rank, updated_at = excluded.updated_at;

  update app_config set stale = exists (select 1 from app_results where year = s.year)
   where year = s.year;
  insert into app_log (at, usr, ar, en) values (v_now, s.id, 'اعتماد رغبات', 'Submitted preferences');
  return jsonb_build_object('rank', v_rank, 'submittedAt', coalesce(v_sub, v_now), 'updatedAt', v_now);
end $$;

create or replace function app_student_change_pw(p_token uuid, p_old text, p_new text) returns jsonb
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare v_sid text := app_auth(p_token, 'student'); s app_students;
begin
  select * into s from app_students where id = v_sid;
  if not found or s.pw_hash is null or crypt(coalesce(p_old, ''), s.pw_hash) <> s.pw_hash then
    return jsonb_build_object('error', 'old');
  end if;
  if p_new is null or length(p_new) < 4 then return jsonb_build_object('error', 'short'); end if;
  update app_students set pw_hash = crypt(p_new, gen_salt('bf', 8)), init_pw = '' where id = s.id;
  return jsonb_build_object('ok', true);
end $$;

-- ---------------------------------------------------------------- admin
create or replace function app_admin_prefs(p_token uuid) returns jsonb
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
begin
  perform app_auth(p_token, 'admin');
  return coalesce((select jsonb_object_agg(sid, jsonb_build_object('rank', rank,
          'submittedAt', submitted_at, 'updatedAt', updated_at)) from app_prefs), '{}'::jsonb);
end $$;

create or replace function app_admin_get(p_token uuid) returns jsonb
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
begin
  perform app_auth(p_token, 'admin');
  return jsonb_build_object(
    'version', (select version from app_meta where id = 1),
    'years', (select jsonb_object_agg(year::text, jsonb_build_object('open', is_open,
              'requireAll', require_all, 'published', published)) from app_config),
    'stale', (select jsonb_object_agg(year::text, stale) from app_config),
    'courses', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'year', year, 'code', code,
        'nameAr', name_ar, 'nameEn', name_en, 'seatsM', seats_m, 'seatsF', seats_f,
        'criterion', criterion, 'wGpa', w_gpa) order by year, code) from app_courses), '[]'::jsonb),
    'students', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'year', year, 'nameAr', name_ar,
        'nameEn', name_en, 'gender', gender, 'gpa', gpa, 'eligible', eligible, 'initPw', init_pw)
        order by year, id) from app_students), '[]'::jsonb),
    'prefs', coalesce((select jsonb_object_agg(sid, jsonb_build_object('rank', rank,
        'submittedAt', submitted_at, 'updatedAt', updated_at)) from app_prefs), '{}'::jsonb),
    'results', coalesce((select jsonb_object_agg(year::text, m) from (
        select year, jsonb_object_agg(track, data) m from app_results group by year) r), '{}'::jsonb),
    'log', coalesce((select jsonb_agg(jsonb_build_object('at', at, 'user', usr, 'ar', ar, 'en', en) order by n desc)
        from (select * from app_log order by n desc limit 300) l), '[]'::jsonb));
end $$;

-- يحفظ كل بيانات المدير (المقررات، الطلاب، الإعدادات، النتائج، السجل) دفعة واحدة.
-- الرغبات لا تُكتب هنا أبدًا (يكتبها الطلاب فقط)، وتُنظَّف هنا إن حُذف مقرر أو تغيّر شطر الطالب.
create or replace function app_admin_put(p_token uuid, p_expected bigint, p_state jsonb) returns jsonb
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare
  v_ver bigint;
  y int;
  yc jsonb;
begin
  perform app_auth(p_token, 'admin');
  select version into v_ver from app_meta where id = 1 for update;
  if p_expected is distinct from v_ver then
    return jsonb_build_object('error', 'conflict', 'version', v_ver);
  end if;

  foreach y in array array[3, 6] loop
    yc := p_state->'years'->(y::text);
    if yc is not null then
      update app_config set
        is_open = coalesce((yc->>'open')::boolean, is_open),
        require_all = coalesce((yc->>'requireAll')::boolean, require_all),
        published = coalesce((yc->>'published')::boolean, published),
        stale = coalesce((p_state->'stale'->>(y::text))::boolean, false)
      where year = y;
    end if;
  end loop;

  insert into app_courses (id, year, code, name_ar, name_en, seats_m, seats_f, criterion, w_gpa)
  select c.id, c.year, c.code, coalesce(c."nameAr", ''), coalesce(c."nameEn", ''),
         coalesce(c."seatsM", 0), coalesce(c."seatsF", 0), coalesce(c.criterion, 'gpa'), coalesce(c."wGpa", 50)
  from jsonb_to_recordset(coalesce(p_state->'courses', '[]'::jsonb)) as c(
       id text, year int, code text, "nameAr" text, "nameEn" text,
       "seatsM" int, "seatsF" int, criterion text, "wGpa" int)
  on conflict (id) do update set year = excluded.year, code = excluded.code, name_ar = excluded.name_ar,
       name_en = excluded.name_en, seats_m = excluded.seats_m, seats_f = excluded.seats_f,
       criterion = excluded.criterion, w_gpa = excluded.w_gpa;
  delete from app_courses where id not in (
    select x.id from jsonb_to_recordset(coalesce(p_state->'courses', '[]'::jsonb)) as x(id text));

  insert into app_students (id, year, name_ar, name_en, gender, gpa, eligible)
  select s.id, s.year, coalesce(s."nameAr", ''), coalesce(s."nameEn", ''), s.gender, s.gpa,
         coalesce(s.eligible, true)
  from jsonb_to_recordset(coalesce(p_state->'students', '[]'::jsonb)) as s(
       id text, year int, "nameAr" text, "nameEn" text, gender text, gpa numeric, eligible boolean)
  on conflict (id) do update set year = excluded.year, name_ar = excluded.name_ar,
       name_en = excluded.name_en, gender = excluded.gender, gpa = excluded.gpa,
       eligible = excluded.eligible;
  delete from app_students where id not in (
    select x.id from jsonb_to_recordset(coalesce(p_state->'students', '[]'::jsonb)) as x(id text));

  -- تنظيف الرغبات: مقررات محذوفة أو غير متاحة لسنة/شطر الطالب الحالي
  update app_prefs p set rank = coalesce((
      select jsonb_agg(e.v order by e.ord)
      from jsonb_array_elements_text(p.rank) with ordinality as e(v, ord)
      join app_students st on st.id = p.sid
      join app_courses co on co.id = e.v and co.year = st.year
       and case when st.gender = 'M' then co.seats_m else co.seats_f end > 0
    ), '[]'::jsonb)
  where true;  -- Supabase (pg_safeupdate) rejects UPDATE/DELETE without WHERE

  delete from app_results where true;
  insert into app_results (year, track, data)
  select (yr.key)::int, t.key, t.value
  from jsonb_each(coalesce(p_state->'results', '{}'::jsonb)) yr,
       jsonb_each(case when jsonb_typeof(yr.value) = 'object' then yr.value else '{}'::jsonb end) t
  where t.key in ('M', 'F') and jsonb_typeof(t.value) = 'object' and yr.key in ('3', '6');

  delete from app_log where true;
  insert into app_log (at, usr, ar, en)
  select (e.v->>'at')::bigint, e.v->>'user', e.v->>'ar', e.v->>'en'
  from jsonb_array_elements(coalesce(p_state->'log', '[]'::jsonb)) with ordinality as e(v, ord)
  order by e.ord desc;

  update app_meta set version = version + 1 where id = 1 returning version into v_ver;
  return jsonb_build_object('version', v_ver);
end $$;

-- تعيين كلمات مرور الطلاب على دفعات صغيرة (التجزئة مكلفة عمدًا)
create or replace function app_admin_set_pws(p_token uuid, p_items jsonb) returns jsonb
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare it jsonb; n int := 0;
begin
  perform app_auth(p_token, 'admin');
  if jsonb_array_length(p_items) > 40 then raise exception 'batch too large'; end if;
  for it in select * from jsonb_array_elements(p_items) loop
    if length(coalesce(it->>'pw', '')) >= 4 then
      update app_students set pw_hash = crypt(it->>'pw', gen_salt('bf', 8)), init_pw = it->>'pw'
       where id = it->>'id';
      n := n + 1;
    end if;
  end loop;
  return jsonb_build_object('count', n);
end $$;

create or replace function app_admin_change_pw(p_token uuid, p_old text, p_new text) returns jsonb
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare v_hash text;
begin
  perform app_auth(p_token, 'admin');
  select pw_hash into v_hash from app_admin where id = 1;
  if v_hash is null or crypt(coalesce(p_old, ''), v_hash) <> v_hash then
    return jsonb_build_object('error', 'old');
  end if;
  if p_new is null or length(p_new) < 6 then return jsonb_build_object('error', 'short'); end if;
  update app_admin set pw_hash = crypt(p_new, gen_salt('bf', 10)) where id = 1;
  return jsonb_build_object('ok', true);
end $$;

-- ---------------------------------------------------------------- grants
do $$
declare f text;
begin
  -- الدوال الداخلية: لا يستدعيها المتصفح
  foreach f in array array['app_now_ms()', 'app_auth(uuid,text)', 'app_set_admin_password(text)',
                           'app_register_fail(text)']
  loop
    execute format('revoke all on function %s from public', f);
    begin execute format('revoke all on function %s from anon, authenticated', f);
    exception when undefined_object then null; end;
  end loop;
  -- الدوال العامة (RPC)
  foreach f in array array['app_login(text,text)', 'app_logout(uuid)', 'app_student_get(uuid)',
        'app_student_submit(uuid,jsonb)', 'app_student_change_pw(uuid,text,text)',
        'app_admin_get(uuid)', 'app_admin_prefs(uuid)', 'app_admin_put(uuid,bigint,jsonb)',
        'app_admin_set_pws(uuid,jsonb)', 'app_admin_change_pw(uuid,text,text)']
  loop
    execute format('revoke all on function %s from public', f);
    begin execute format('grant execute on function %s to anon, authenticated', f);
    exception when undefined_object then null; end;
  end loop;
end $$;

-- =====================================================================
-- الخطوة الأخيرة (نفّذها مرة واحدة في استعلام منفصل، بعد تغيير الكلمة):
--   select app_set_admin_password('ضع-هنا-كلمة-مرور-قوية-خاصة-بك');
-- بعدها تدخل للتطبيق باسم المستخدم: admin
-- =====================================================================
