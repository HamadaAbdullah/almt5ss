-- ============================================================================
-- أكواد الدخول بقت ٨ أرقام بدل ٤ — ترحيل شامل
--
-- شغّل الملف ده مرة واحدة في Supabase → SQL Editor → Run.
-- آمن لو اشتغّل أكتر من مرة.
--
-- اللي بيعمله:
--   ١) دالة توليد كود ٨ أرقام فريد (public.mt_code8).
--   ٢) كود طالب جديد ٨ أرقام لكل طالب، والأكواد القديمة بتتقفل (active = false).
--   ٣) كود ولي أمر جديد ٨ أرقام لكل طالب (والقديم بيتغيّر)، وأي طالب مالوش كود ولي أمر بيتعمله.
--   ٤) parent_code_for بقى بيولّد كود جديد كل مرة — فزرار «كود جديد» في اللوحة بيجدد كود ولي الأمر مع كود الطالب.
--   ٥) في الآخر بيطبع جدول بكل الأكواد الجديدة (انسخه أو نزّله CSV من نتيجة الاستعلام).
--
-- ملحوظة: الأكواد القديمة (٤ أرقام) مش هتشتغل بعد الملف ده.
-- ============================================================================

-- ١) مولّد كود ٨ أرقام فريد على مستوى الطلاب وأولياء الأمور
create or replace function public.mt_code8()
returns text
language plpgsql
as $$
declare v text;
begin
  loop
    v := lpad((floor(random() * 90000000) + 10000000)::bigint::text, 8, '0');
    exit when not exists (select 1 from public.student_codes where code = v)
              and not exists (select 1 from public.parent_codes  where code = v);
  end loop;
  return v;
end $$;

revoke all on function public.mt_code8() from public, anon, authenticated;

-- ٢) كود طالب جديد لكل الطلاب
do $$
declare
  r record;
begin
  for r in select id from public.students loop
    update public.student_codes set active = false where student_id = r.id and active;
    insert into public.student_codes (student_id, code, expires_at)
    values (r.id, public.mt_code8(), now() + interval '30 days');
    delete from public.student_users where student_id = r.id;  -- الجهاز القديم يخرج، يدخل من جديد بالكود
  end loop;
end $$;

-- ٣) كود ولي أمر جديد لكل الطلاب اللي ليهم صف، وأي طالب مالوش صف يتعمله
update public.parent_codes pc
   set code = public.mt_code8();

insert into public.parent_codes (student_id, code)
select s.id, public.mt_code8()
  from public.students s
 where not exists (select 1 from public.parent_codes p where p.student_id = s.id);

-- ٤) «كود جديد» في اللوحة يجدد كود ولي الأمر كمان
create or replace function public.parent_code_for(p_student_id text)
returns text
language plpgsql security definer
set search_path = public, auth
as $$
declare v_code text;
begin
  v_code := public.mt_code8();
  update public.parent_codes set code = v_code where student_id = p_student_id;
  if not found then
    insert into public.parent_codes (student_id, code) values (p_student_id, v_code);
  end if;
  return v_code;
end $$;

revoke all on function public.parent_code_for(text) from public, anon;
grant execute on function public.parent_code_for(text) to authenticated;


-- ٤-ب) كود الطالب الجديد من اللوحة يبقى ٨ أرقام (نفس نسخة 14) — عشان مهما كانت النسخة القديمة اللي متشغّلة
create or replace function public.teacher_new_code(p_student_id text)
returns text
language plpgsql security definer
set search_path = public, auth
as $$
declare v_code text;
begin
  if not public.is_teacher() then raise exception 'مسموح للمعلم بس'; end if;

  update public.student_codes set active = false where student_id = p_student_id and active;
  v_code := public.mt_code8();
  insert into public.student_codes (student_id, code, expires_at)
  values (p_student_id, v_code, now() + interval '30 days');
  delete from public.student_users where student_id = p_student_id;
  return v_code;
end $$;

revoke all on function public.teacher_new_code(text) from public, anon;
grant execute on function public.teacher_new_code(text) to authenticated;

-- ٥) قائمة الأكواد الجديدة
select s.name                            as "الطالب",
       sc.code                           as "كود الطالب",
       to_char(sc.expires_at, 'YYYY-MM-DD') as "صالح لحد",
       pc.code                           as "كود ولي الأمر"
  from public.students s
  left join public.student_codes sc on sc.student_id = s.id and sc.active
  left join public.parent_codes  pc on pc.student_id = s.id
 order by s.name;
