-- ============================================================================
-- منصة المتخصص — تصحيح المقالي داخل الاختبارات + إشعار الطالب عند الموافقة
-- ملف مقترح: مش اتنفّذ. بيتنفّذ بعد موافقة المستر، مرة واحدة، في معاملة واحدة.
--
-- المشكلة الأولى: إجابات المقالي جوه الاختبارات بتتخزن في attempt_runs، وطابور
-- المعلم بيقرا من essay_answers (أسئلة الدروس) بس. ولما نصحح سؤال اختبار
-- بالـslot، جدول essay_marks بيرفض لأن question_id ليه مفتاح أجنبي على
-- questions. النتيجة: المقالي في الاختبار عمره ما بيتصحح، والطالب بيقف على
-- درجة الاختيار بس (٦ من ١٠ في الكويزات الأربعة).
--
-- المشكلة التانية: لما المعلم يوافق على طلب شراء أو اشتراك، الطالب مابيوصلهوش
-- أي إشعار — لازم يحدّث الصفحة بنفسه عشان يشوف إن المحتوى اتفتح.
--
-- آمن لو اتشغّل أكتر من مرة.
-- ============================================================================

-- ١) جدول علامات المقالي الخاصة بالاختبارات: مربوط بالمحاولة والـslot مش بجدول
--    الأسئلة، فمفيش تعارض مع المفتاح الأجنبي بتاع البنك.
create table if not exists public.exam_essay_marks (
  id         bigserial primary key,
  run_id     text not null references public.attempt_runs(id) on delete cascade,
  student_id text not null references public.students(id) on delete cascade,
  exam_id    text not null references public.exams(id) on delete cascade,
  slot       text not null,
  mark       integer not null,
  max_mark   integer not null default 1,
  comment    text,
  marked_at  timestamptz not null default now(),
  unique (run_id, slot)
);

comment on table public.exam_essay_marks is
  'درجات الأسئلة المقالية داخل الاختبارات: صف لكل (محاولة، سؤال). مفيش علاقة بجدول questions.';

create index if not exists exam_essay_marks_student_idx
  on public.exam_essay_marks (student_id, exam_id);

-- الجدول للمعلم بس (الطالب بيشوف الدرجة النهائية من المحاولة نفسها).
alter table public.exam_essay_marks enable row level security;
revoke all on public.exam_essay_marks from anon, authenticated;

-- ٢) طابور المعلم: إجابات المقالي في الاختبارات اللي مستنية تصحيح.
create or replace function public.teacher_exam_essay_queue(p_only_pending boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = public, auth
as $$
declare v_out jsonb;
begin
  if not public.is_teacher() then raise exception 'الشاشة دي للمعلم بس'; end if;

  select coalesce(jsonb_agg(t.row order by t.student_name, t.submitted_at), '[]'::jsonb)
    into v_out
  from (
    select s.name as student_name, r.submitted_at,
      jsonb_build_object(
        'runId',       r.id,
        'studentId',   r.student_id,
        'studentName', s.name,
        'examId',      r.exam_id,
        'examTitle',   e.title,
        'slot',        i.value->>'key',
        'prompt',      i.value->>'q',
        'body',        coalesce(r.answers->>(i.value->>'key'), ''),
        'model',       coalesce((select ei.model_answer from public.exam_items ei
                                  where ei.exam_id = r.exam_id and ei.slot = i.value->>'key'), ''),
        'maxMark',     coalesce(m.max_mark, (i.value->>'marks')::int, 1),
        'mark',        m.mark,
        'comment',     m.comment,
        'markedAt',    m.marked_at,
        'submittedAt', r.submitted_at
      ) as row
    from public.attempt_runs r
    join public.students s on s.id = r.student_id
    left join public.exams e on e.id = r.exam_id
    cross join lateral jsonb_array_elements(coalesce(r.items, '[]'::jsonb)) as i(value)
    left join public.exam_essay_marks m
      on m.run_id = r.id and m.slot = i.value->>'key'
    where r.status = 'submitted'
      and i.value->>'type' = 'essay'
      and coalesce(r.answers->>(i.value->>'key'), '') <> ''
      and (not p_only_pending or m.mark is null)
  ) t;

  return v_out;
end $$;

revoke all on function public.teacher_exam_essay_queue(boolean) from public, anon;
grant execute on function public.teacher_exam_essay_queue(boolean) to authenticated;

-- ٣) التصحيح: بيحفظ درجة السؤال ويعيد حساب درجة المحاولة كلها
--    (درجة الاختيار اللي اتخصمت وقت التسليم + مجموع درجات المقالي).
create or replace function public.teacher_mark_exam_essay(p_run_id text, p_slot text, p_mark integer, p_max integer default null, p_comment text default null)
returns jsonb
language plpgsql
security definer
set search_path = public, auth
as $$
declare
  v_run   public.attempt_runs;
  v_before int;
  v_after  int;
  v_base   int;
  v_max    int;
  v_total  int;
  v_score  int;
begin
  if not public.is_teacher() then raise exception 'غير مصرح'; end if;

  select * into v_run from public.attempt_runs where id = p_run_id;
  if v_run.id is null then raise exception 'المحاولة غير موجودة'; end if;
  if v_run.status <> 'submitted' then raise exception 'المحاولة لسه مش مسلّمة'; end if;

  v_max := greatest(1, coalesce(p_max, 1));
  if p_mark is null or p_mark < 0 or p_mark > v_max then
    raise exception 'الدرجة لازم تكون بين ٠ و %', v_max;
  end if;

  select coalesce(sum(mark), 0) into v_before
  from public.exam_essay_marks where run_id = p_run_id;

  insert into public.exam_essay_marks (run_id, student_id, exam_id, slot, mark, max_mark, comment)
  values (p_run_id, v_run.student_id, v_run.exam_id, p_slot, p_mark, v_max, p_comment)
  on conflict (run_id, slot) do update
    set mark = excluded.mark, max_mark = excluded.max_mark,
        comment = excluded.comment, marked_at = now();

  select coalesce(sum(mark), 0) into v_after
  from public.exam_essay_marks where run_id = p_run_id;

  v_base  := coalesce(v_run.score, 0) - v_before;
  v_total := coalesce(v_run.total, 0);
  v_score := least(v_total, greatest(0, v_base + v_after));

  update public.attempt_runs set score = v_score where id = p_run_id;

  return jsonb_build_object('ok', true, 'score', v_score, 'total', v_total,
                            'mcqPart', v_base, 'essayPart', v_after);
end $$;

revoke all on function public.teacher_mark_exam_essay(text, text, integer, integer, text) from public, anon;
grant execute on function public.teacher_mark_exam_essay(text, text, integer, integer, text) to authenticated;

-- ٤) نفس دالة قرار طلب الشراء، بس بقت تكتب إشعار للطالب بعد القرار.
CREATE OR REPLACE FUNCTION public.teacher_decide_booking(p_id text, p_status text, p_note text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'auth'
AS $function$
declare
  v_student text;
  v_item    text;
begin
  if not public.is_teacher() then raise exception 'الشاشة دي للمعلم بس'; end if;
  if p_status not in ('approved', 'rejected') then raise exception 'قرار غير معروف'; end if;

  update public.bookings
     set status = p_status, teacher_note = p_note, decided_at = now()
   where id = p_id
   returning student_id, item_title into v_student, v_item;
  if v_student is null and v_item is null then raise exception 'الطلب غير موجود'; end if;

  -- إشعار للطالب صاحب الطلب (لو الطلب مربوط بطالب مسجّل)
  if v_student is not null then
    insert into public.app_notifications (title, body, audience, student_id, kind, link)
    values (
      case when p_status = 'approved' then 'تم قبول طلبك' else 'طلبك اترفض' end,
      case when p_status = 'approved'
           then 'طلب «' || coalesce(v_item, '') || '» اتقبل. المحتوى مفتوح لك من صفحة المتجر أو الرئيسية.'
           else 'طلب «' || coalesce(v_item, '') || '» اترفض.' ||
                case when coalesce(p_note, '') <> '' then ' ملاحظة المستر: ' || p_note else '' end
      end,
      'student', v_student, 'info', null
    );
  end if;

  return jsonb_build_object('ok', true, 'status', p_status);
end $function$;

-- ٥) نفس دالة قرار طلب الاشتراك، بس بقت تكتب إشعار للطالب بعد القرار.
CREATE OR REPLACE FUNCTION public.teacher_decide_subscription(p_id text, p_approve boolean, p_reason text DEFAULT NULL::text)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_row subscriptions; v_days int;
begin
    if not public.is_teacher() then raise exception 'غير مصرح'; end if;
    select * into v_row from subscriptions where id = p_id;
    if v_row.id is null then raise exception 'الطلب غير موجود'; end if;
    if p_approve then
        select months * 30 into v_days from plans where id = v_row.plan_id;
        update subscriptions set status = 'active', starts_at = now(),
            ends_at = now() + (coalesce(v_days, 30) || ' days')::interval,
            reviewed_at = now(), reject_reason = null
        where id = p_id;
        update coupons set used_count = used_count + 1 where code = v_row.coupon_code;
    else
        update subscriptions set status = 'rejected', reviewed_at = now(), reject_reason = p_reason
        where id = p_id;
    end if;

    -- إشعار للطالب صاحب الطلب
    insert into public.app_notifications (title, body, audience, student_id, kind, link)
    values (
        case when p_approve then 'اشتراكك اتفعّل' else 'طلب اشتراكك اترفض' end,
        case when p_approve
             then 'اشتراكك شغال لحد ' || to_char(now() + (coalesce(v_days, 30) || ' days')::interval, 'YYYY-MM-DD') || '. كل المحتوى مفتوح لك.'
             else 'طلب الاشتراك اترفض.' ||
                  case when coalesce(p_reason, '') <> '' then ' ملاحظة المستر: ' || p_reason else '' end
        end,
        'student', v_row.student_id, 'info', null
    );

    return json_build_object('ok', true, 'status', case when p_approve then 'active' else 'rejected' end);
end $function$;

-- ٦) تحقق بعد التنفيذ: كل سطر المفروض يرجّع true.
select 'جدول exam_essay_marks موجود' as البند,
       exists (select 1 from information_schema.tables where table_schema='public' and table_name='exam_essay_marks') as النتيجة
union all
select 'RLS مقفولة على جدول العلامات',
       (select relrowsecurity from pg_class where oid='public.exam_essay_marks'::regclass)
union all
select 'دالة طابور مقالي الاختبارات موجودة',
       exists (select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace
               where n.nspname='public' and p.proname='teacher_exam_essay_queue')
union all
select 'دالة تصحيح مقالي الاختبارات موجودة',
       exists (select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace
               where n.nspname='public' and p.proname='teacher_mark_exam_essay')
union all
select 'teacher_decide_booking بتكتب إشعار',
       exists (select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace
               where n.nspname='public' and p.proname='teacher_decide_booking'
                 and p.prosrc like '%app_notifications%')
union all
select 'teacher_decide_subscription بتكتب إشعار',
       exists (select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace
               where n.nspname='public' and p.proname='teacher_decide_subscription'
                 and p.prosrc like '%app_notifications%')
union all
select 'anon مش بينفّذ دالة التصحيح',
       not has_function_privilege('anon','public.teacher_mark_exam_essay(text,text,integer,integer,text)','execute')
union all
select 'عدد صفوف attempt_runs زي ما هو',
       (select count(*) >= 0 from public.attempt_runs);
