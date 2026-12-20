-- ============================================================================
-- الصفوف والمجموعات: المعلم بيحدد لكل طالب صفه أو مجموعته من لوحة التحكم
--
-- شغّله مرة واحدة في Supabase → SQL Editor → Run. آمن لو اشتغّل أكتر من مرة.
--
-- القيم المقبولة في students.book_id:
--   'g1'  = الصف الأول الثانوي (كتاب أولى ثانوي)
--   'b1'  = تانية ثانوي — الكتاب الأول
--   'b2'  = تانية ثانوي — الكتاب الثاني
--   'x'   = قديم: مجموعة خاصة واحدة (بيتحوّل تلقائيًا لأول مجموعة)
--   'own' = منهج خاص: مفيش كتاب ومفيش مجموعة — دروسه اللي بتتسند له بالاسم بس
--   'grp:<id>' = الطالب في مجموعة بعينها (المجموعات بتتعمل من صفحة «المجموعات»)
-- ============================================================================

create or replace function public.teacher_set_student_book(p_student_id text, p_book text)
returns jsonb
language plpgsql security definer
set search_path = public, auth
as $$
begin
  if not public.is_teacher() then raise exception 'مسموح للمعلم بس'; end if;
  if p_book not in ('g1', 'b1', 'b2', 'x', 'own') and p_book not like 'grp:%' then
    raise exception 'صف غير معروف: %', p_book;
  end if;
  if p_book like 'grp:%' and not exists (select 1 from public.student_groups where id = substr(p_book, 5)) then
    raise exception 'المجموعة مش موجودة: %', substr(p_book, 5);
  end if;

  update public.students set book_id = p_book where id = p_student_id;
  return jsonb_build_object('ok', true, 'student', p_student_id, 'book', p_book);
end $$;

revoke all on function public.teacher_set_student_book(text, text) from public, anon;
grant execute on function public.teacher_set_student_book(text, text) to authenticated;

-- ترحيل: أي طالب على 'x' القديمة يتحول لأول مجموعة (ولو مفيش مجموعات، نعمل واحدة)
do $$
declare v_group text;
begin
  if exists (select 1 from public.students where book_id = 'x') then
    select id into v_group from public.student_groups order by created_at limit 1;
    if v_group is null then
      insert into public.student_groups (name, note) values ('مجموعة خاصة', 'اتعملت تلقائيًا عند ترحيل طلاب المجموعة الخاصة')
      returning id into v_group;
    end if;
    update public.students set book_id = 'grp:' || v_group where book_id = 'x';
  end if;
end $$;

-- عرض سريع: كل طالب وصفه الحالي
select id, name,
       case book_id when 'g1' then 'أولى ثانوي' when 'b1' then 'تانية — الكتاب الأول'
                    when 'b2' then 'تانية — الكتاب الثاني'
                    when 'own' then 'منهج خاص'
                    else 'مجموعة: ' || coalesce((select name from public.student_groups g where 'grp:' || g.id = students.book_id), book_id) end as "الصف"
  from public.students
 order by name;
