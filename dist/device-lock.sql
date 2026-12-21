-- ============================================================================
-- منصة المتخصص — قفل الكود على جهاز واحد + سجل الأجهزة عند المعلم
-- ملف مقترح: مش اتنفّذ. بيتنفّذ بعد موافقة المستر، مرة واحدة، في معاملة واحدة.
-- آمن لو اتشغّل أكتر من مرة (كل أمر either if not exists أو create or replace).
--
-- الفكرة: أول جهاز يدخل بالكود بيتسجل معرّفه (device_id) في student_users.
-- أي جهاز تاني بنفس الكود بيترفض من شاشة الدخول برسالة واضحة، وكل محاولة
-- (ناجحة أو مرفوضة) بتتكتب في سجل device_log اللي المعلم بيشوفه.
-- لو الطالب غيّر موبايله: المعلم بيدوس «افتح القفل» → الصف بيتشال → أول جهاز
-- جديد يدخل يبقى هو المقفول.
-- ============================================================================

-- ١) عمود معرّف الجهاز على ربط الطالب.
--    student_users حاليًا: user_id (مستخدم مجهول في المتصفح) + student_id.
--    العمود الجديد بيخلي الدالة تعرف: ده نفس الجهاز اللي دخل قبل كده، ولا جهاز تاني؟
alter table public.student_users
  add column if not exists device_id text;

comment on column public.student_users.device_id is
  'معرّف الجهاز اللي الطالب دخل منه (بيتولد في المتصفح وبيتبعت مع الكود). القفل بيتقارن بيه.';

-- ٢) جدول السجل: كل محاولة دخول بالكود، ناجحة أو مرفوضة، بجهازها ووقتها.
create table if not exists public.device_log (
  id         bigserial primary key,
  student_id text not null references public.students(id) on delete cascade,
  code       text,
  device_id  text,
  ua         text,          -- المتصفح/الجهاز كما وصف نفسه
  ip         text,
  ok         boolean not null,
  reason     text,          -- 'entered' | 'device_locked' | 'unlocked'
  at         timestamptz not null default now()
);

comment on table public.device_log is
  'سجل أجهزة الدخول بالكود: كل محاولة، ناجحة أو مرفوضة، وكل فتح قفل عمله المعلم.';

create index if not exists device_log_student_at_idx
  on public.device_log (student_id, at desc);

-- السجل للمعلم بس: RLS مقفولة، ومفيش أي سياسة، فالقراءة بتمر من دالة المعلم فقط.
alter table public.device_log enable row level security;
revoke all on public.device_log from anon, authenticated;

-- ٣) الدالة اللي شاشة الدخول بتنادي عليها.
--    التغيير: بقت بتاخد معرّف الجهاز كوسيط تاني، وبترفض أي جهاز غير الأول.
--    الدالة القديمة (وسيط واحد) بتتشال عشان مفيش استدعاء يعدي من غير فحص الجهاز.
drop function if exists public.student_claim_code(text);

create or replace function public.student_claim_code(p_code text, p_device text default null)
returns jsonb
language plpgsql
security definer
set search_path = public, auth
as $$
declare
  v_code    public.student_codes;
  v_student public.students;
  v_link    public.student_users;
  v_hdr     json;
  v_ua      text;
  v_ip      text;
begin
  if auth.uid() is null then
    raise exception 'لازم جلسة دخول الأول';
  end if;

  -- بيانات المتصفح زي ما وصلت للسيرفر (للِّسجل بس، مش للقرار)
  begin
    v_hdr := coalesce(nullif(current_setting('request.headers', true), ''), '{}')::json;
  exception when others then
    v_hdr := '{}'::json;
  end;
  v_ua := left(coalesce(v_hdr->>'user-agent', ''), 300);
  v_ip := left(coalesce(split_part(coalesce(v_hdr->>'x-forwarded-for', ''), ',', 1), ''), 60);

  select * into v_code
  from public.student_codes
  where code = btrim(p_code) and active
  for update;

  if not found then
    raise exception 'الكود غير صحيح';
  end if;

  if v_code.expires_at <= now() then
    raise exception 'الكود ده خلص — اطلب من المعلم كود جديد';
  end if;

  select * into v_student from public.students where id = v_code.student_id;

  -- القفل: لو الطالب داخل أصلًا من جهاز تاني، ارفض وسجّل المحاولة.
  select * into v_link
  from public.student_users
  where student_id = v_student.id
  limit 1;

  if found and v_link.user_id <> auth.uid() then
    if p_device is null or v_link.device_id is null or v_link.device_id <> p_device then
      insert into public.device_log (student_id, code, device_id, ua, ip, ok, reason)
      values (v_student.id, v_code.code, p_device, v_ua, v_ip, false, 'device_locked');

      raise exception 'الكود ده مفتوح على جهاز تاني. لو غيّرت موبايلك، قول للمستر يفتح القفل من لوحة التحكم.';
    end if;
  end if;

  -- مسموح: سجّل الدخول، وثبّت الجهاز على الطالب.
  insert into public.device_log (student_id, code, device_id, ua, ip, ok, reason)
  values (v_student.id, v_code.code, p_device, v_ua, v_ip, true, 'entered');

  update public.student_codes
     set used_at = coalesce(used_at, now())
   where id = v_code.id;

  delete from public.student_users
   where student_id = v_student.id and user_id <> auth.uid();

  insert into public.student_users (user_id, student_id, device_id)
  values (auth.uid(), v_student.id, p_device)
  on conflict (user_id) do update
    set student_id = excluded.student_id,
        device_id  = coalesce(excluded.device_id, public.student_users.device_id);

  return to_jsonb(v_student) || jsonb_build_object('code_expires_at', v_code.expires_at);
end $$;

revoke all on function public.student_claim_code(text, text) from public, anon;
grant execute on function public.student_claim_code(text, text) to authenticated;

-- ٤) «افتح القفل»: المعلم بيفكّ ربط الجهاز، وأول جهاز جديد يدخل يبقى هو المقفول.
create or replace function public.teacher_unlock_device(p_student_id text)
returns jsonb
language plpgsql
security definer
set search_path = public, auth
as $$
declare
  v_n   int;
  v_hdr json;
  v_ua  text;
begin
  if not public.is_teacher() then raise exception 'مسموح للمعلم بس'; end if;

  begin
    v_hdr := coalesce(nullif(current_setting('request.headers', true), ''), '{}')::json;
  exception when others then
    v_hdr := '{}'::json;
  end;
  v_ua := left(coalesce(v_hdr->>'user-agent', ''), 300);

  delete from public.student_users where student_id = p_student_id;
  get diagnostics v_n = row_count;

  insert into public.device_log (student_id, code, device_id, ua, ip, ok, reason)
  values (p_student_id, null, null, v_ua, null, true, 'unlocked');

  return jsonb_build_object('ok', true, 'released', v_n);
end $$;

revoke all on function public.teacher_unlock_device(text) from public, anon;
grant execute on function public.teacher_unlock_device(text) to authenticated;

-- ٥) سجل الأجهزة اللي المعلم بيقراه: آخر ٦٠ محاولة للطالب.
create or replace function public.teacher_device_log(p_student_id text)
returns json
language plpgsql
security definer
set search_path = public, auth
as $$
begin
  if not public.is_teacher() then raise exception 'مسموح للمعلم بس'; end if;

  return coalesce((
    select json_agg(row_to_json(x) order by x.at desc)
    from (
      select id, code, device_id, ua, ip, ok, reason, at
      from public.device_log
      where student_id = p_student_id
      order by at desc
      limit 60
    ) x
  ), '[]'::json);
end $$;

revoke all on function public.teacher_device_log(text) from public, anon;
grant execute on function public.teacher_device_log(text) to authenticated;

-- ٦) تحقق بعد التنفيذ: كل سطر المفروض يرجّع true (أو العدد المتوقع).
select 'عمود device_id موجود' as البند,
       exists (select 1 from information_schema.columns
               where table_schema='public' and table_name='student_users' and column_name='device_id') as النتيجة
union all
select 'جدول device_log موجود',
       exists (select 1 from information_schema.tables
               where table_schema='public' and table_name='device_log')
union all
select 'RLS مقفولة على السجل',
       (select relrowsecurity from pg_class where oid='public.device_log'::regclass)
union all
select 'الدالة القديمة (وسيط واحد) اتشالت',
       not exists (select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace
                   where n.nspname='public' and p.proname='student_claim_code'
                     and pg_get_function_identity_arguments(p.oid)='p_code text')
union all
select 'student_claim_code بقت بوسيطين',
       exists (select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace
               where n.nspname='public' and p.proname='student_claim_code'
                 and pg_get_function_identity_arguments(p.oid) like '%p_device text%')
union all
select 'teacher_unlock_device موجودة',
       exists (select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace
               where n.nspname='public' and p.proname='teacher_unlock_device')
union all
select 'teacher_device_log موجودة',
       exists (select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace
               where n.nspname='public' and p.proname='teacher_device_log')
union all
select 'anon مش بينفّذ student_claim_code',
       not has_function_privilege('anon','public.student_claim_code(text,text)','execute')
union all
select 'authenticated بينفّذ student_claim_code',
       has_function_privilege('authenticated','public.student_claim_code(text,text)','execute')
union all
select 'anon مش بيقرا device_log',
       not has_table_privilege('anon','public.device_log','select')
union all
select 'عدد صفوف student_users (المفروض زي ما هو)',
       (select count(*)::int from public.student_users) > 0;
