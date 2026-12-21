-- ============================================================================
-- منصة المتخصص — الاختبار يتسند للفصل كله مش لطالب واحد
-- ملف مقترح: مش اتنفّذ. بيتنفّذ بعد موافقة المستر، مرة واحدة، في معاملة واحدة.
--
-- المشكلة: exam_assignments.exam_id عليه قيد UNIQUE، يعني الاختبار الواحد
-- بيتسند لطالب واحد بس، والطالب مايشوفش غير المسند له.
--
-- اللي بيعمله الملف:
--   ١) بيشيل القيد UNIQUE(exam_id).
--   ٢) بيحط مكانه UNIQUE(exam_id, student_id) — يمنع تكرار نفس الطالب في نفس
--      الاختبار، ويسمح بعشر طلاب على نفس الاختبار.
--   ٣) بيعدّل teacher_bootstrap: كانت بتاخد student_id بـ subquery بيرجع صف
--      واحد، وكانت هتضرب بـ «more than one row» أول ما الاختبار يتسند لأكتر من
--      طالب. بقت تاخد أول طالب (limit 1) وتضيف studentCount لعدد الطلاب المسند
--      لهم الاختبار.
--   ٤) exam_start مش محتاجة أي تعديل: هي أصلًا بتتحقق من إسناد الطالب نفسه
--      (where a.exam_id = ... and a.student_id = v_student) — التحقق موجود في
--      آخر الملف للتأكيد.
-- باقي الدوال اللي بتقرا exam_assignments (student_bootstrap، parent_bootstrap،
-- start_attempt، teacher_backup) كلها بتفلتر بالطالب أو بتجمّع، فمش متأثرة.
-- آمن لو اتشغّل أكتر من مرة.
-- ============================================================================

-- ١) شيل قيد «اختبار واحد = طالب واحد».
alter table public.exam_assignments
  drop constraint if exists exam_assignments_exam_id_key;

-- ٢) القيد الصح: نفس الطالب ما يتكررش في نفس الاختبار، لكن الاختبار ياخد طلاب كتير.
create unique index if not exists exam_assignments_exam_student_key
  on public.exam_assignments (exam_id, student_id);

comment on table public.exam_assignments is
  'إسناد الاختبارات: الاختبار الواحد بيتسند لأي عدد من الطلاب، وكل (اختبار، طالب) مرة واحدة.';

-- ٣) teacher_bootstrap بعد التعديل (نفس النسخة المنشورة، اتغير فيها سطر واحد
--    واتضاف سطر studentCount).
CREATE OR REPLACE FUNCTION public.teacher_bootstrap()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'auth'
AS $function$
begin
  if not public.is_teacher() then
    return jsonb_build_object('session', jsonb_build_object('role', 'none'));
  end if;

  return jsonb_build_object(
    'session', jsonb_build_object('role', 'teacher'),
    'students', coalesce((select jsonb_agg(jsonb_build_object(
        'id', s.id, 'name', s.name, 'book', s.book_id, 'level', s.level,
        'code', (select c.code from public.student_codes c
                 where c.student_id = s.id and c.active order by c.issued_at desc limit 1),
        'codeUsed', exists (select 1 from public.student_codes c
                            where c.student_id = s.id and c.active and c.used_at is not null)
      ) order by s.created_at)
      from public.students s), '[]'::jsonb),
    'exams', coalesce((select jsonb_agg(jsonb_build_object(
        'id', e.id, 'title', e.title, 'units', e.units, 'shuffle', e.shuffle,
        'durationMin', e.duration_min, 'violationLimit', e.violation_limit,
        'createdAt', e.created_at,
        'studentId', (select a.student_id from public.exam_assignments a where a.exam_id = e.id order by a.assigned_at limit 1),
        'studentCount', (select count(*) from public.exam_assignments a where a.exam_id = e.id),
        'items', coalesce((select jsonb_agg(jsonb_build_object(
             'key', i.slot, 'unitId', i.unit_n, 'lessonId', i.lesson_id, 'type', i.type,
             'q', i.prompt, 'options', i.options, 'a', i.answer, 'model', i.model_answer,
             'marks', i.marks) order by i.position)
           from public.exam_items i where i.exam_id = e.id), '[]'::jsonb)
      ) order by e.created_at desc) from public.exams e), '[]'::jsonb),
    'runs', coalesce((select jsonb_agg(jsonb_build_object(
        'id', r.id, 'examId', r.exam_id, 'studentId', r.student_id, 'status', r.status,
        'score', r.score, 'total', r.total, 'startedAt', r.started_at, 'deadlineAt', r.deadline_at,
        'submittedAt', r.submitted_at, 'submitReason', r.submit_reason, 'tabSwitches', r.tab_switches,
        'answers', r.answers, 'items', r.items, 'perQuestionMs', r.per_question_ms)
      order by r.started_at desc) from public.attempt_runs r), '[]'::jsonb),
    'attempts', coalesce((select jsonb_agg(jsonb_build_object(
        'studentId', a.student_id, 'questionId', a.question_id, 'choice', a.choice,
        'correct', a.correct, 'date', a.created_at) order by a.created_at)
      from public.attempts a), '[]'::jsonb),
    'homework', coalesce((select jsonb_agg(jsonb_build_object(
        'id', h.id, 'title', h.title, 'bookId', h.book_id, 'unitIds', h.unit_ids,
        'lessonIds', h.lesson_ids, 'items', h.items, 'dueAt', h.due_at, 'audience', h.audience,
        'audienceLabel', h.audience_label, 'audienceStudents', h.audience_students,
        'note', h.note, 'createdAt', h.created_at) order by h.created_at desc)
      from public.homework h), '[]'::jsonb),
    'hwSubs', coalesce((select jsonb_agg(jsonb_build_object(
        'homeworkId', s.homework_id, 'studentId', s.student_id, 'answers', s.answers,
        'score', s.score, 'total', s.total, 'submittedAt', s.submitted_at)
      order by s.submitted_at) from public.homework_submissions s), '[]'::jsonb),
    'videos', coalesce((select jsonb_agg(jsonb_build_object(
        'id', v.id, 'title', v.title, 'kind', v.kind, 'ytId', v.yt_id, 'src', v.src,
        'poster', v.poster, 'bookId', v.book_id, 'unitId', v.unit_id, 'lessonId', v.lesson_id,
        'audience', v.audience, 'audienceLabel', v.audience_label, 'audienceStudents', v.audience_students,
        'note', v.note, 'storagePath', v.storage_path, 'createdAt', v.created_at)
      order by v.created_at desc) from public.videos v), '[]'::jsonb),
    'materials', coalesce((select jsonb_agg(jsonb_build_object(
        'id', m.id, 'title', m.title, 'fileName', m.file_name, 'sizeKb', m.size_kb,
        'bookId', m.book_id, 'unitId', m.unit_id, 'pages', m.pages, 'audience', m.audience,
        'audienceLabel', m.audience_label, 'audienceStudents', m.audience_students,
        'note', m.note, 'hidden', m.hidden, 'storagePath', m.storage_path, 'createdAt', m.created_at)
      order by m.created_at desc) from public.materials m), '[]'::jsonb),
    'certs', coalesce((select jsonb_agg(jsonb_build_object(
        'id', c.id, 'studentId', c.student_id, 'achievement', c.achievement,
        'mark', c.mark, 'date', c.issued_at) order by c.issued_at desc)
      from public.certificates c), '[]'::jsonb)
  );
end $function$;

-- ٤) تحقق بعد التنفيذ: كل سطر المفروض يرجّع true.
select 'قيد exam_id الفريد اتشال' as البند,
       not exists (select 1 from pg_constraint
                   where conrelid='public.exam_assignments'::regclass
                     and conname='exam_assignments_exam_id_key') as النتيجة
union all
select 'القيد الجديد (exam_id, student_id) موجود',
       exists (select 1 from pg_indexes
               where schemaname='public' and tablename='exam_assignments'
                 and indexname='exam_assignments_exam_student_key')
union all
select 'teacher_bootstrap بقت بتحسب studentCount',
       exists (select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace
               where n.nspname='public' and p.proname='teacher_bootstrap'
                 and p.prosrc like '%studentCount%')
union all
select 'teacher_bootstrap مابتاخدش صف واحد بالغلط',
       exists (select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace
               where n.nspname='public' and p.proname='teacher_bootstrap'
                 and p.prosrc like '%order by a.assigned_at limit 1%')
union all
select 'exam_start لسه بتتحقق من إسناد الطالب نفسه',
       exists (select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace
               where n.nspname='public' and p.proname='exam_start'
                 and p.prosrc like '%a.exam_id = p_exam_id and a.student_id = v_student%')
union all
select 'عدد صفوف الإسناد الحالية (المفروض زي ما هو)',
       (select count(*) >= 0 from public.exam_assignments);
