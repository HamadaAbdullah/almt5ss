-- ============================================================================
-- إصلاح قفل الفيديو على جهاز واحد — صلاحيات service_role
--
-- المشكلة: دالة video-token بتشتغل بمفتاح service_role، والمفتاح ده بقى مالوش
-- أي صلاحية قراءة أو كتابة على الجداول اللي الدالة بتستعملها (الصلاحيات اللي
-- عنده: TRUNCATE و REFERENCES و TRIGGER بس). فالدالة بتفشل عند أول قراءة لجدول
-- videos، ومابتوصلش لكتابة صف في video_sessions — يعني القفل عمره ما اشتغل.
--
-- الحل: نرجّع الصلاحيات المطلوبة لـ service_role بس.
-- ملحوظة أمان: مفتاح service_role ما بيوصلش للمتصفح أبدًا، فده مش بيفتح الجداول
-- للطلاب ولا للزوار. ممنوع ندي نفس الصلاحيات لـ anon.
--
-- آمن إنه يتشغّل أكتر من مرة.
-- ============================================================================

grant usage on schema public to service_role;

-- قراءة اللي دالة الفيديو بتقراه
grant select on public.videos            to service_role;
grant select on public.students          to service_role;
grant select on public.student_codes     to service_role;
grant select on public.student_users     to service_role;

-- الكتابة في جدول الجلسات (قلب القفل)
grant select, insert, update, delete on public.video_sessions to service_role;

-- تأكيد
select 'service_role يقرا videos: ' || has_table_privilege('service_role','public.videos','select')::text as النتيجة
union all select 'service_role يكتب video_sessions: ' || has_table_privilege('service_role','public.video_sessions','insert')::text
union all select 'service_role يقرا students: ' || has_table_privilege('service_role','public.students','select')::text;
