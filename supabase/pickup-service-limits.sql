-- Apply after pickup-cod-progress.sql. Previously created pickups retain their existing rules.
begin;

alter table public.orders
  add column if not exists pickup_limits_applied boolean not null default false,
  add column if not exists pickup_window_ends_at timestamptz;

create or replace function public.pickup_point_coordinates(location jsonb)
returns jsonb language sql immutable set search_path = public as $$
  select jsonb_build_object('lat', lat, 'lng', lng)
  from (values (location->'lat', location->'lng', 1),
               (location->'latitude', location->'longitude', 2),
               (location->'coordinates'->1, location->'coordinates'->0, 3)) as pair(lat,lng,priority)
  where case when jsonb_typeof(lat) = 'number' and jsonb_typeof(lng) = 'number'
    then (lat::text)::numeric between -90 and 90 and (lng::text)::numeric between -180 and 180
    else false
  end
  order by priority limit 1;
$$;

create or replace function public.pickup_point_distance(a jsonb, b jsonb)
returns double precision language sql immutable strict set search_path = public as $$
  select 12742000 * asin(sqrt(least(1::double precision,
    power(sin(radians(((b->>'lat')::double precision - (a->>'lat')::double precision) / 2)), 2)
    + cos(radians((a->>'lat')::double precision)) * cos(radians((b->>'lat')::double precision))
      * power(sin(radians(((b->>'lng')::double precision - (a->>'lng')::double precision) / 2)), 2)
  )));
$$;

create or replace function public.apply_pickup_service_limits()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  vendor public.vendors%rowtype;
  vendor_point jsonb;
  pickup_point jsonb;
  limit_meters numeric;
  active_count integer;
  current_window timestamptz;
  different_point boolean;
  check_time timestamptz;
begin
  if new.service_flow <> 'pickup_v1' then return new; end if;

  if tg_op = 'UPDATE' then
    if not old.pickup_limits_applied then return new; end if;
    if new.meeting_point_location is distinct from old.meeting_point_location then
      raise exception 'Titik peta pesanan ini tetap. Batalkan permintaan dan kirim ulang jika titik perlu diganti.';
    end if;
    if old.status <> 'pending' or new.status <> 'accepted' then return new; end if;
    -- Serialize acceptances for this seller before checking the group capacity.
    perform pg_advisory_xact_lock(43872, hashtext(new.vendor_id::text));
  end if;

  check_time := clock_timestamp();
  select * into vendor from public.vendors where id = new.vendor_id;
  vendor_point := public.pickup_point_coordinates(vendor.location);
  if vendor.online is not true or vendor.is_verified is not true or vendor_point is null
     or vendor.last_seen_at is null or vendor.last_seen_at < check_time - interval '2 minutes'
     or vendor.last_seen_at > check_time + interval '30 seconds' then
    raise exception 'Lokasi pedagang belum aktif. Perbarui posisi sebelum melanjutkan pesanan.';
  end if;

  limit_meters := case vendor.mobility_type
    when 'bicycle' then 1000 when 'motor_vehicle' then 2000 else 500 end;
  if vendor.service_radius_km > 0 then
    limit_meters := least(limit_meters, vendor.service_radius_km * 1000);
  end if;

  if tg_op = 'INSERT' then
    new.pickup_limits_applied := true;
    new.pickup_window_ends_at := null;
    if new.meeting_point_location is null or new.fulfillment_type = 'customer_courier' then
      new.meeting_point_location := vendor_point;
      new.meeting_point_label := 'Titik pedagang saat permintaan dibuat';
    end if;
  end if;

  pickup_point := public.pickup_point_coordinates(new.meeting_point_location);
  if pickup_point is null or public.pickup_point_distance(vendor_point, pickup_point) > limit_meters then
    raise exception 'Titik pengambilan berada di luar batas % m pedagang. Pilih titik pedagang atau kirim ulang dari lokasi yang lebih dekat.', trim_scale(limit_meters);
  end if;

  if tg_op = 'UPDATE' then
    select count(*)::integer, min(o.pickup_window_ends_at),
      coalesce(bool_or(public.pickup_point_distance(pickup_point, o.meeting_point_location) > 50), false)
      into active_count, current_window, different_point
    from public.orders o
    where o.vendor_id = new.vendor_id and o.pickup_limits_applied
      and o.status in ('accepted', 'ready') and o.pickup_window_ends_at > check_time;
    if active_count >= 3 then
      raise exception 'Kapasitas tiga pesanan pada titik henti ini sudah penuh.';
    end if;
    if different_point then
      raise exception 'Titik pesanan ini berbeda dari titik henti yang sedang dilayani.';
    end if;
    new.pickup_window_ends_at := coalesce(current_window, check_time + interval '10 minutes');
  end if;
  return new;
end;
$$;

revoke all on function public.pickup_point_coordinates(jsonb) from public, anon, authenticated;
revoke all on function public.pickup_point_distance(jsonb, jsonb) from public, anon, authenticated;
revoke all on function public.apply_pickup_service_limits() from public, anon, authenticated;

drop trigger if exists orders_pickup_service_limits_insert on public.orders;
create trigger orders_pickup_service_limits_insert before insert on public.orders
for each row execute function public.apply_pickup_service_limits();

-- This runs after the existing order guard. Only the trigger can set the window.
drop trigger if exists orders_pickup_service_limits_update on public.orders;
create trigger orders_pickup_service_limits_update before update on public.orders
for each row execute function public.apply_pickup_service_limits();

create or replace function public.guard_pickup_change(previous public.orders, proposed public.orders, actor uuid)
returns public.orders language plpgsql set search_path = public as $$
declare
  allowed text[] := array['status', 'payment_status', 'updated_at', 'accepted_at', 'completed_at',
    'cancelled_at', 'rejected_at', 'point_confirmed_at', 'ready_at', 'handed_over_at',
    'meeting_point_label', 'meeting_point_location', 'collector_name'];
begin
  if (to_jsonb(previous) - allowed) is distinct from (to_jsonb(proposed) - allowed) then
    raise exception 'Detail komersial pesanan tidak dapat diubah.';
  end if;
  if proposed.status is distinct from previous.status and proposed.payment_status is distinct from previous.payment_status then
    raise exception 'Perbarui status dan pembayaran secara terpisah.';
  end if;
  if proposed.meeting_point_label is distinct from previous.meeting_point_label
     or proposed.meeting_point_location is distinct from previous.meeting_point_location then
    if actor <> previous.buyer_id or previous.status <> 'pending' or proposed.status <> 'pending' then
      raise exception 'Titik hanya dapat diubah pelanggan sebelum disetujui.';
    end if;
  end if;
  if proposed.collector_name is distinct from previous.collector_name then
    if actor <> previous.buyer_id or previous.status <> 'ready' or proposed.status <> 'ready' then
      raise exception 'Identitas pengambil diisi pelanggan setelah barang siap.';
    end if;
  end if;
  if proposed.status is distinct from previous.status then
    if actor = previous.buyer_id then
      if not (previous.status = 'pending' and proposed.status = 'cancelled') then
        raise exception 'Pesanan hanya dapat dibatalkan sebelum persetujuan.';
      end if;
    elsif not (
      (previous.status = 'pending' and proposed.status in ('accepted', 'rejected'))
      or (previous.status = 'accepted' and proposed.status = 'ready')
      or (previous.pickup_limits_applied and previous.status in ('accepted', 'ready')
        and proposed.status = 'cancelled' and previous.pickup_window_ends_at <= clock_timestamp()
        and previous.payment_method = 'cod' and previous.payment_status = 'unpaid')
      or (previous.status = 'ready' and proposed.status = 'completed'
        and proposed.handed_over_at is not null and previous.payment_status = 'paid')
    ) then
      raise exception 'Urutan status pengambilan tidak valid.';
    end if;
    if proposed.status = 'accepted' then proposed.point_confirmed_at := now(); end if;
    if proposed.status = 'ready' then proposed.ready_at := now(); end if;
  end if;
  if proposed.payment_status is distinct from previous.payment_status then
    if previous.status not in ('accepted', 'ready') then
      raise exception 'Pembayaran hanya dapat dikonfirmasi setelah titik disetujui dan sebelum selesai.';
    end if;
    if actor = previous.buyer_id then
      if not (previous.payment_method <> 'cod' and previous.payment_status in ('unpaid', 'failed')
        and proposed.payment_status = 'pending_confirmation') then
        raise exception 'Konfirmasi pembayaran tidak valid.';
      end if;
    elsif not (
      (previous.payment_method = 'cod' and previous.status = 'ready'
        and previous.payment_status = 'unpaid' and proposed.payment_status = 'paid')
      or (previous.payment_method <> 'cod' and previous.payment_status = 'pending_confirmation'
        and proposed.payment_status in ('paid', 'failed'))
    ) then
      raise exception 'Perubahan pembayaran tidak valid.';
    end if;
  end if;
  return proposed;
end;
$$;
revoke all on function public.guard_pickup_change(public.orders, public.orders, uuid) from public, anon, authenticated;

notify pgrst, 'reload schema';
commit;

