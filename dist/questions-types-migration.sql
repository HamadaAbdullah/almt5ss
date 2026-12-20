-- ============================================================================
-- منصة المتخصص — أنواع الأسئلة الخمسة + تصحيح تلقائي متسامح لأكمل واذكر المصطلح
-- شغّل الملف ده كله مرة واحدة في Supabase → SQL Editor.
-- آمن إنك تشغله أكتر من مرة.
-- ============================================================================

-- 1) عمودا النوع والمصدر على جدول الأسئلة (لو مش موجودين)
alter table public.questions add column if not exists kind text;
alter table public.questions add column if not exists source text;


-- 1-ب) أسئلة «خاص» لطالب مالوش كتاب: بتتحفظ بمعرّف درس رمزي own:<student_id>،
--      فبنفكّ ارتباط lesson_id بجدول الدروس (الأسئلة العادية زي ما هي).
do $do$
declare c record;
begin
  for c in
    select conname from pg_constraint
    where conrelid = 'public.questions'::regclass and contype = 'f'
      and pg_get_constraintdef(oid) ilike '%lessons%'
  loop
    execute format('alter table public.questions drop constraint %I', c.conname);
  end loop;
end $do$;

-- 2) تطبيع النص العربي: همزات + تاء مربوطة + ألف مقصورة + تشكيل + علامات ترقيم
create or replace function public.mt_norm_text(t text)
returns text
language sql immutable
as $fn$
  select btrim(regexp_replace(
           translate(lower(coalesce(t, '')),
                     'أإآٱةىؤئءًٌٍَُِّْـ',
                     'ااااهيوي'),
           '[^ء-يa-z0-9]+', ' ', 'g'));
$fn$;

-- 3) مقارنة متسامحة: الإجابة صح لو كتب المصطلح، أو كتبه وسط كلام، أو كتب كلماته كلها
create or replace function public.mt_text_match(given text, key text)
returns boolean
language plpgsql immutable
as $fn$
declare
  g text := public.mt_norm_text(given);
  k text := public.mt_norm_text(key);
  w text;
begin
  if coalesce(k, '') = '' or coalesce(g, '') = '' then return false; end if;
  if g = k then return true; end if;
  if position(k in g) > 0 then return true; end if;
  if public.mt_near(g, k) then return true; end if;
  foreach w in array string_to_array(k, ' ') loop
    if w <> '' and position(w in g) = 0 then return false; end if;
  end loop;
  return true;
end
$fn$;


-- 3-ب) قرب حرف واحد (زيادة أو نقص أو تبديل): الميتوكندريا = الميتوكوندريا
create or replace function public.mt_near(a text, b text)
returns boolean
language plpgsql immutable
as $fn$
declare
  la int := char_length(coalesce(a, ''));
  lb int := char_length(coalesce(b, ''));
  i int;
begin
  if coalesce(a, '') = coalesce(b, '') then return true; end if;
  if abs(la - lb) > 1 then return false; end if;
  if la = lb then
    for i in 1..la loop
      if substr(a, i, 1) <> substr(b, i, 1) then
        return substr(a, i + 1) = substr(b, i + 1);
      end if;
    end loop;
    return true;
  elsif la = lb + 1 then
    for i in 1..lb loop
      if substr(a, i, 1) <> substr(b, i, 1) then
        return substr(a, i + 1) = substr(b, i);
      end if;
    end loop;
    return true;
  else
    for i in 1..la loop
      if substr(a, i, 1) <> substr(b, i, 1) then
        return substr(a, i) = substr(b, i + 1);
      end if;
    end loop;
    return true;
  end if;
end
$fn$;

-- 4) تسليم الواجب: صح وخطأ + اختر من متعدد بدرجة كاملة، أكمل واذكر المصطلح بتصحيح تلقائي متسامح،
--    والمقالي يفضل للتصحيح اليدوي عند المعلم.
create or replace function public.submit_homework(p_homework_id text, p_answers jsonb)
returns jsonb
language plpgsql security definer
set search_path = public, auth
as $$
declare
  v_student text := public.current_student_id();
  v_hw      public.homework;
  v_item    jsonb;
  v_kind    text;
  v_given   text;
  v_marks   int;
  v_score   int := 0;
  v_total   int := 0;
begin
  if v_student is null then raise exception 'لازم تسجّل دخول كطالب'; end if;

  select * into v_hw from public.homework where id = p_homework_id;
  if not found then raise exception 'الواجب غير موجود'; end if;
  if not (v_hw.audience = 'all' or v_hw.audience_students ? v_student) then
    raise exception 'الواجب ده مش ليك';
  end if;

  for v_item in select * from jsonb_array_elements(v_hw.items) loop
    v_marks := coalesce((v_item->>'marks')::int, 1);
    v_total := v_total + v_marks;
    v_kind := coalesce(v_item->>'kind', v_item->>'type');
    v_given := coalesce(p_answers, '{}'::jsonb) #>> array[v_item->>'key'];

    if v_kind in ('mcq', 'tf') then
      if v_given is not null and v_given ~ '^[0-9]+$'
         and (v_item ? 'a') and v_given::int = (v_item->>'a')::int then
        v_score := v_score + v_marks;
      end if;
    elsif v_kind in ('fill', 'term') then
      if v_given is not null and public.mt_text_match(v_given, coalesce(v_item->>'model', '')) then
        v_score := v_score + v_marks;
      end if;
    end if;
  end loop;

  insert into public.homework_submissions (homework_id, student_id, answers, score, total)
  values (p_homework_id, v_student, coalesce(p_answers, '{}'::jsonb), v_score, v_total)
  on conflict (homework_id, student_id) do update
    set answers = excluded.answers, score = excluded.score, total = excluded.total, submitted_at = now();

  return jsonb_build_object('score', v_score, 'total', v_total);
end $$;

-- 5) الصلاحيات زي الأصل
revoke all on function public.submit_homework(text, jsonb) from public;
revoke all on function public.submit_homework(text, jsonb) from anon;
grant execute on function public.submit_homework(text, jsonb) to authenticated;
revoke all on function public.mt_norm_text(text) from public;
revoke all on function public.mt_norm_text(text) from anon;
grant execute on function public.mt_norm_text(text) to authenticated;
revoke all on function public.mt_near(text, text) from public;
revoke all on function public.mt_near(text, text) from anon;
grant execute on function public.mt_near(text, text) to authenticated;
revoke all on function public.mt_text_match(text, text) from public;
revoke all on function public.mt_text_match(text, text) from anon;
grant execute on function public.mt_text_match(text, text) to authenticated;

-- 6) تأكيد سريع
select count(*) as عدد_الأسئلة,
       count(*) filter (where kind is not null) as فيها_نوع
from public.questions;
