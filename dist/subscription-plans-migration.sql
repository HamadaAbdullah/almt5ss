-- ============================================================================
-- منصة المتخصص — دالتان لصفحة الاشتراك (الخطط + فحص الكوبون قبل التحويل)
-- المشكلة اللي بيحلها: جدولا plans و coupons عليهما RLS من غير أي سياسة،
-- فالطالب مش بيقدر يقرأ الخطط ولا يتأكد من الكوبون قبل ما يحوّل.
-- الحل: دالتان SECURITY DEFINER بيرجّعوا الحاجات العامة بس (مفيش بيانات طلاب).
-- آمنة إنها تتشغّل أكتر من مرة.
-- ============================================================================

-- ١) الخطط الشغّالة للطلاب
create or replace function public.public_plans()
returns json
language sql
security definer
set search_path = public
as $$
  select coalesce(json_agg(row_to_json(x) order by x.price), '[]'::json)
  from (
    select id, title, months, price, kind, active
    from public.plans
    where active
  ) x;
$$;

-- ٢) فحص كوبون لخطة معيّنة: بيرجّع السعر والخصم والمطلوب دفعه قبل التحويل
create or replace function public.coupon_preview(p_code text, p_plan_id text)
returns json
language plpgsql
security definer
set search_path = public
as $$
declare
  v_price numeric;
  v_off   numeric := 0;
  v_row   public.coupons;
  v_note  text;
begin
  select price into v_price from public.plans where id = p_plan_id and active;
  if v_price is null then return null; end if;
  if coalesce(btrim(p_code), '') = '' then
    return json_build_object('price', v_price, 'discount', 0, 'amount_due', v_price);
  end if;

  select * into v_row from public.coupons where upper(code) = upper(btrim(p_code)) limit 1;
  if v_row.code is null or not v_row.active then
    return json_build_object('price', v_price, 'discount', 0, 'amount_due', v_price, 'note', 'الكود مش صحيح');
  end if;
  if v_row.expires_at is not null and v_row.expires_at < now() then
    return json_build_object('price', v_price, 'discount', 0, 'amount_due', v_price, 'note', 'الكود منتهي');
  end if;
  if v_row.max_uses is not null and v_row.used_count >= v_row.max_uses then
    return json_build_object('price', v_price, 'discount', 0, 'amount_due', v_price, 'note', 'الكود خلص عدد مراته');
  end if;

  v_off := coalesce(v_price * v_row.percent_off / 100, v_row.amount_off, 0);
  return json_build_object(
    'price', v_price,
    'discount', v_off,
    'amount_due', greatest(0, v_price - v_off),
    'note', null
  );
end $$;

-- ٣) الصلاحيات: الطالب المسجّل والزائر يقدر ينادي عليهم، ومفيش وصول مباشر للجداول
revoke all on function public.public_plans() from public;
revoke all on function public.coupon_preview(text, text) from public;
grant execute on function public.public_plans() to authenticated, anon;
grant execute on function public.coupon_preview(text, text) to authenticated, anon;

-- ٤) تأكيد سريع
select 'خطط شغّالة: ' || json_array_length(public.public_plans())::text as النتيجة;
