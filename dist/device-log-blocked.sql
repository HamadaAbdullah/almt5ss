-- ============================================================================
-- منصة المتخصص — تسجيل محاولات الدخول المرفوضة في سجل الأجهزة
-- ملف مقترح: مش اتنفّذ. بيتنفّذ بعد موافقة المستر، مرة واحدة.
--
-- المشكلة اللي بيحلها: student_claim_code لما بترفض جهاز تاني بترفع exception،
-- والـ exception بيلغي كل حاجة في نفس المعاملة — فأي كتابة في device_log
-- جواها بتترجع. النتيجة: الدخول الناجح وفتح القفل بيتسجلوا، لكن المحاولات
-- المرفوضة مش بتتسجل.
--
-- الحل: دالة صغيرة منفصلة، الواجهة بتنادي عليها بعد الرفض (نداء لوحده = معاملة
-- لوحدها)، فالمحاولة المرفوضة تتكتب.
-- آمن لو اتشغّل أكتر من مرة.
-- ============================================================================

create or replace function public.log_blocked_device(p_code text, p_device text default null)
returns void
language plpgsql
security definer
set search_path = public, auth
as $$
declare
  v_student text;
  v_hdr     json;
  v_recent  int;
begin
  if auth.uid() is null then return; end if;

  select student_id into v_student
  from public.student_codes
  where code = btrim(p_code) and active
  limit 1;

  if v_student is null then return; end if;

  -- حد أقصى ٢٠ محاولة مرفوضة في الساعة لنفس الطالب — عشان مايتعملش سبام في السجل
  select count(*) into v_recent
  from public.device_log
  where student_id = v_student and reason = 'device_locked' and at > now() - interval '1 hour';
  if v_recent >= 20 then return; end if;

  begin
    v_hdr := coalesce(nullif(current_setting('request.headers', true), ''), '{}')::json;
  exception when others then
    v_hdr := '{}'::json;
  end;

  insert into public.device_log (student_id, code, device_id, ua, ip, ok, reason)
  values (
    v_student,
    btrim(p_code),
    p_device,
    left(coalesce(v_hdr->>'user-agent', ''), 300),
    left(coalesce(split_part(coalesce(v_hdr->>'x-forwarded-for', ''), ',', 1), ''), 60),
    false,
    'device_locked'
  );
end $$;

revoke all on function public.log_blocked_device(text, text) from public, anon;
grant execute on function public.log_blocked_device(text, text) to authenticated;

-- تحقق
select 'دالة تسجيل المحاولات المرفوضة موجودة' as البند,
       exists (select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace
               where n.nspname='public' and p.proname='log_blocked_device') as النتيجة
union all
select 'anon مش بينفّذها',
       not has_function_privilege('anon','public.log_blocked_device(text,text)','execute')
union all
select 'authenticated بينفّذها',
       has_function_privilege('authenticated','public.log_blocked_device(text,text)','execute');
