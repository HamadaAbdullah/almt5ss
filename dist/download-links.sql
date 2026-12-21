-- ============================================================================
--  v103 — تحميل الملازم مربوط بالطلب نفسه + لينك تحميل مؤقت لكل طلب
--  شغّل الملف مرة واحدة في SQL Editor. آمن لو اتشغّل أكتر من مرة.
--  محتاج تشغيله قبل ما زراير «ابعت الملزمة» / «إلغاء اللينك» تشتغل على الموقع.
-- ============================================================================

-- 1) جدول لينكات التحميل ------------------------------------------------------
create table if not exists public.download_links (
  token       text primary key,
  booking_id  text not null references public.bookings(id) on delete cascade,
  product_id  text,
  file_path   text not null,
  object_path text not null,
  created_at  timestamptz not null default now(),
  expires_at  timestamptz not null default (now() + interval '7 days'),
  revoked_at  timestamptz,
  created_by  uuid
);

create index if not exists download_links_booking_idx on public.download_links (booking_id);
create index if not exists download_links_object_idx  on public.download_links (object_path);

alter table public.download_links enable row level security;

drop policy if exists dl_teacher_read on public.download_links;
create policy dl_teacher_read on public.download_links
  for select to authenticated using (public.is_teacher());

-- 2) هل الطالب الحالي هو صاحب الطلب؟ -----------------------------------------
--    الترتيب: صاحب الجلسة اللي عمل الطلب ← حساب الطالب ← آخر ٩ أرقام من الموبايل.
create or replace function public.owns_booking(p_booking_id text)
returns boolean
language sql stable security definer set search_path = public, auth
as $function$
  select exists (
    select 1
    from public.bookings b
    left join public.students s on s.id = public.current_student_id()
    where b.id = p_booking_id
      and b.status = 'approved'
      and (
        b.user_id = auth.uid()
        or (public.current_student_id() is not null and b.student_id = public.current_student_id())
        or (
          coalesce(s.phone, '') <> ''
          and length(regexp_replace(b.phone, '\D', '', 'g')) >= 9
          and right(regexp_replace(b.phone, '\D', '', 'g'), 9)
              = right(regexp_replace(s.phone, '\D', '', 'g'), 9)
        )
      )
  );
$function$;

-- 3) مسار ملف المنتج — للطالب اللي عنده طلب مقبول هو صاحبه ------------------
create or replace function public.my_product_file(p_item_id text)
returns jsonb
language plpgsql stable security definer set search_path = public, auth
as $function$
declare
  v_path text;
begin
  if auth.uid() is null then
    return null;
  end if;

  select p.file_path into v_path from public.products p where p.id = p_item_id;
  if coalesce(v_path, '') = '' then
    return null;
  end if;

  if not exists (
    select 1
    from public.bookings b
    left join public.students s on s.id = public.current_student_id()
    where b.item_id = p_item_id
      and b.status = 'approved'
      and (
        b.user_id = auth.uid()
        or (public.current_student_id() is not null and b.student_id = public.current_student_id())
        or (
          coalesce(s.phone, '') <> ''
          and length(regexp_replace(b.phone, '\D', '', 'g')) >= 9
          and right(regexp_replace(b.phone, '\D', '', 'g'), 9)
              = right(regexp_replace(s.phone, '\D', '', 'g'), 9)
        )
      )
  ) then
    return null;
  end if;

  return jsonb_build_object('file_path', v_path);
end
$function$;

-- 4) المعلم: توليد لينك لطلب مقبول (٧ أيام) ----------------------------------
--    بيرجّع source_path (الملف الأصلي) و object_path (نسخة اللينك) —
--    المتصفح بينسخ الملف من الأول للتاني، فالملف الأصلي مبيبقاش مكشوف.
create or replace function public.teacher_create_download_link(p_booking_id text)
returns jsonb
language plpgsql security definer set search_path = public, auth, extensions
as $function$
declare
  b record;
  p record;
  v_token text;
  v_obj   text;
  v_exp   timestamptz;
  v_name  text;
begin
  if not public.is_teacher() then
    raise exception 'forbidden';
  end if;

  select * into b from public.bookings where id = p_booking_id;
  if b.id is null then
    raise exception 'booking not found';
  end if;
  if b.status <> 'approved' then
    raise exception 'not approved';
  end if;

  select * into p from public.products where id = b.item_id;
  if p.id is null then
    raise exception 'product not found';
  end if;
  if coalesce(p.file_path, '') = '' then
    raise exception 'no file';
  end if;

  -- لينك شغّال موجود للطلب ده؟ نرجّعه زي ما هو.
  select token, expires_at into v_token, v_exp
    from public.download_links
   where booking_id = b.id and revoked_at is null and expires_at > now()
   order by created_at desc
   limit 1;

  if v_token is not null then
    select object_path into v_obj from public.download_links where token = v_token;
    return jsonb_build_object(
      'token', v_token, 'expires_at', v_exp, 'object_path', v_obj,
      'source_path', p.file_path, 'created', false, 'product_title', p.title
    );
  end if;

  v_token := encode(extensions.gen_random_bytes(24), 'hex');
  v_name  := regexp_replace(p.file_path, '^.*/', '');
  v_obj   := 'links/' || v_token || '/' || v_name;

  insert into public.download_links (token, booking_id, product_id, file_path, object_path, created_by)
  values (v_token, b.id, p.id, p.file_path, v_obj, auth.uid());

  select expires_at into v_exp from public.download_links where token = v_token;

  return jsonb_build_object(
    'token', v_token, 'expires_at', v_exp, 'object_path', v_obj,
    'source_path', p.file_path, 'created', true, 'product_title', p.title
  );
end
$function$;

-- 5) المعلم: إلغاء لينك ------------------------------------------------------
create or replace function public.teacher_revoke_download_link(p_token text)
returns jsonb
language plpgsql security definer set search_path = public, auth
as $function$
declare
  v_obj text;
begin
  if not public.is_teacher() then
    raise exception 'forbidden';
  end if;

  update public.download_links
     set revoked_at = now()
   where token = p_token and revoked_at is null
  returning object_path into v_obj;

  return jsonb_build_object('ok', v_obj is not null, 'object_path', v_obj);
end
$function$;

-- 6) المعلم: اللينكات الشغّالة -------------------------------------------------
create or replace function public.teacher_download_links()
returns jsonb
language sql stable security definer set search_path = public, auth
as $function$
  select coalesce(
    jsonb_agg(jsonb_build_object(
      'token', token, 'booking_id', booking_id,
      'expires_at', expires_at, 'object_path', object_path
    ) order by created_at desc),
    '[]'::jsonb
  )
  from public.download_links
  where public.is_teacher()
    and revoked_at is null
    and expires_at > now();
$function$;

-- 7) عام: معلومات اللينك — من غير أي بيانات عن المشتري ----------------------
create or replace function public.download_link_info(p_token text)
returns jsonb
language sql stable security definer set search_path = public, auth
as $function$
  select jsonb_build_object(
    'ok', (d.revoked_at is null and d.expires_at > now()),
    'revoked', (d.revoked_at is not null),
    'expires_at', d.expires_at,
    'product_title', coalesce(p.title, 'ملزمة'),
    'object_path', case
      when d.revoked_at is null and d.expires_at > now() then d.object_path
      else null
    end
  )
  from public.download_links d
  left join public.products p on p.id = d.product_id
  where d.token = p_token;
$function$;

-- 8) الصلاحيات ---------------------------------------------------------------
revoke all on function public.download_link_info(text) from public;
grant execute on function public.download_link_info(text) to anon, authenticated;

revoke all on function public.my_product_file(text) from public;
grant execute on function public.my_product_file(text) to authenticated;

revoke all on function public.owns_booking(text) from public;
grant execute on function public.owns_booking(text) to authenticated;

revoke all on function public.teacher_create_download_link(text) from public;
grant execute on function public.teacher_create_download_link(text) to authenticated;

revoke all on function public.teacher_revoke_download_link(text) from public;
grant execute on function public.teacher_revoke_download_link(text) to authenticated;

revoke all on function public.teacher_download_links() from public;
grant execute on function public.teacher_download_links() to authenticated;

-- 9) صلاحيات المخزن -----------------------------------------------------------
-- نسخة اللينك: مفتوحة بس طول ما اللينك شغّال (مالوش علاقة بالملف الأصلي).
drop policy if exists "product files by token" on storage.objects;
create policy "product files by token" on storage.objects
  for select to anon, authenticated
  using (
    bucket_id = 'materials'
    and split_part(name, '/', 1) = 'links'
    and exists (
      select 1 from public.download_links d
      where d.object_path = storage.objects.name
        and d.revoked_at is null
        and d.expires_at > now()
    )
  );

-- الملف الأصلي: للمعلم، وللطالب اللي عنده طلب مقبول هو صاحبه بس.
drop policy if exists "product files for buyers" on storage.objects;
create policy "product files for buyers" on storage.objects
  for select to authenticated
  using (
    bucket_id = 'materials'
    and split_part(name, '/', 1) = 'products'
    and (
      public.is_teacher()
      or exists (
        select 1
        from public.bookings b
        left join public.students s on s.id = public.current_student_id()
        where b.status = 'approved'
          and b.item_id = split_part(storage.objects.name, '/', 2)
          and (
            b.user_id = auth.uid()
            or (public.current_student_id() is not null and b.student_id = public.current_student_id())
            or (
              coalesce(s.phone, '') <> ''
              and length(regexp_replace(b.phone, '\D', '', 'g')) >= 9
              and right(regexp_replace(b.phone, '\D', '', 'g'), 9)
                  = right(regexp_replace(s.phone, '\D', '', 'g'), 9)
            )
          )
      )
    )
  );

-- 10) تأكيد سريع -------------------------------------------------------------
select
  (select count(*) from public.download_links)                        as download_links_rows,
  (select count(*) from pg_policies
    where schemaname = 'storage' and policyname = 'product files by token')  as token_policy,
  (select count(*) from pg_policies
    where schemaname = 'storage' and policyname = 'product files for buyers') as buyer_policy,
  (select count(*) from pg_proc
    where proname in ('my_product_file','teacher_create_download_link',
                      'teacher_revoke_download_link','teacher_download_links',
                      'download_link_info','owns_booking'))               as functions_count;
