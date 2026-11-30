-- Isolated database only. Run after pickup-service-limits.sql.
\set ON_ERROR_STOP on
begin;

create function pg_temp.assert_true(ok boolean, label text) returns void language plpgsql as $$
begin
  if ok is not true then raise exception 'FAIL: %', label; end if;
  raise notice 'PASS: %', label;
end;
$$;

create function pg_temp.expect_error(statement text, expected text) returns void language plpgsql as $$
begin
  execute statement;
  raise exception 'Expected error: %', expected;
exception when sqlstate 'P0001' then
  if not starts_with(sqlerrm, expected) then raise; end if;
  raise notice 'PASS: %', expected;
end;
$$;

insert into auth.users (id, email, raw_user_meta_data) values
 ('11000000-0000-0000-0000-000000000001', 'pickup-buyer@local.test', '{"full_name":"Ani"}'),
 ('11000000-0000-0000-0000-000000000002', 'pickup-vendor@local.test', '{"full_name":"Pedagang","role":"vendor"}');
insert into public.profiles (id, display_name, role) values
 ('11000000-0000-0000-0000-000000000001', 'Ani', 'customer'),
 ('11000000-0000-0000-0000-000000000002', 'Pedagang', 'vendor');
update public.vendors
set is_verified = true, online = true, last_seen_at = now(), location = '{"lat":1.47,"lng":124.84}',
    mobility_type = 'walking', service_radius_km = 9, payment_details = '{"bank_account_number":"123456"}'
where id = '11000000-0000-0000-0000-000000000002';
insert into public.products(id, vendor_id, name, price, stock)
values ('22000000-0000-0000-0000-000000000001', '11000000-0000-0000-0000-000000000002', 'Roti', 5000, 20);

create function pg_temp.checkout(point jsonb, method text default 'cod', collector text default 'self_pickup')
returns uuid language sql as $$
  select id from public.create_pickup_order(
    '11000000-0000-0000-0000-000000000002', method, collector, 'asap', null,
    'Titik pengambilan', point, '', null,
    '[{"product_id":"22000000-0000-0000-0000-000000000001","quantity":1}]',
    'Ani', collector = 'customer_courier'
  );
$$;

set local role authenticated;
select set_config('request.jwt.claim.sub', '11000000-0000-0000-0000-000000000001', true);
select pg_temp.expect_error(
  $sql$select pg_temp.checkout('{"lat":1.476,"lng":124.84}')$sql$,
  'Titik pengambilan berada di luar batas 500 m'
);
select pg_temp.assert_true(
  (select reserved_stock = 0 from public.products where id = '22000000-0000-0000-0000-000000000001'),
  'checkout ditolak tanpa mencadangkan stok'
);
select pg_temp.checkout(null) as fallback_id \gset
select pg_temp.checkout('{"lat":1.48,"lng":124.84}', 'cod', 'customer_courier') as courier_id \gset
select pg_temp.assert_true((
  select count(*) = 2 from public.orders
  where id in (:'fallback_id', :'courier_id') and pickup_limits_applied
    and pickup_window_ends_at is null and meeting_point_location = '{"lat":1.47,"lng":124.84}'
), 'ambil sendiri tanpa GPS dan kurir menggunakan titik awal pedagang');
select pg_temp.checkout('{"lat":1.4702,"lng":124.84}') as third_id \gset
select pg_temp.checkout('{"lat":1.4701,"lng":124.84}', 'bank_transfer') as prepaid_id \gset
select pg_temp.checkout('{"lat":1.472,"lng":124.84}') as other_stop_id \gset
select pg_temp.expect_error(
  format('select public.update_pickup_details(%L, %L, null, %L)', :'fallback_id', 'Titik lain', 'Titik pedagang saat permintaan dibuat'),
  'Titik peta pesanan ini tetap'
);

select set_config('request.jwt.claim.sub', '11000000-0000-0000-0000-000000000002', true);
update public.orders set status = 'accepted' where id = :'fallback_id';
update public.orders set status = 'accepted' where id = :'courier_id';
select pg_temp.expect_error(
  format('update public.orders set status = %L where id = %L', 'accepted', :'other_stop_id'),
  'Titik pesanan ini berbeda dari titik henti yang sedang dilayani'
);
update public.orders set status = 'accepted' where id = :'third_id';
select pg_temp.assert_true((
  select count(*) = 3 and count(distinct pickup_window_ends_at) = 1
    and min(pickup_window_ends_at) between transaction_timestamp() + interval '10 minutes'
      and clock_timestamp() + interval '10 minutes'
  from public.orders where id in (:'fallback_id', :'courier_id', :'third_id')
), 'tiga pesanan berbagi batas 10 menit dari penerimaan pertama');
select pg_temp.expect_error(
  format('update public.orders set status = %L where id = %L', 'accepted', :'prepaid_id'),
  'Kapasitas tiga pesanan pada titik henti ini sudah penuh'
);
select pg_temp.expect_error(
  format('update public.orders set status = %L where id = %L', 'cancelled', :'fallback_id'),
  'Urutan status pengambilan tidak valid'
);

reset role;
select set_config('request.jwt.claim.sub', '', true);
update public.orders set pickup_window_ends_at = clock_timestamp() - interval '1 minute'
where id in (:'fallback_id', :'courier_id', :'third_id');

set local role authenticated;
select set_config('request.jwt.claim.sub', '11000000-0000-0000-0000-000000000002', true);
update public.orders set status = 'cancelled' where id = :'fallback_id';
select pg_temp.assert_true((
  select stock = 20 and reserved_stock = 4 from public.products
  where id = '22000000-0000-0000-0000-000000000001'
), 'akhiri COD terlambat melepas cadangan tanpa mengurangi stok fisik');
update public.orders set status = 'accepted' where id = :'prepaid_id';
select pg_temp.assert_true((
  select pickup_window_ends_at > clock_timestamp() from public.orders where id = :'prepaid_id'
), 'kelompok kedaluwarsa tidak menghalangi kelompok berikutnya');
select set_config('request.jwt.claim.sub', '11000000-0000-0000-0000-000000000001', true);
update public.orders set payment_status = 'pending_confirmation' where id = :'prepaid_id';
select set_config('request.jwt.claim.sub', '11000000-0000-0000-0000-000000000002', true);
update public.orders set payment_status = 'paid' where id = :'prepaid_id';

reset role;
select set_config('request.jwt.claim.sub', '', true);
update public.orders set pickup_window_ends_at = clock_timestamp() - interval '1 minute' where id = :'prepaid_id';
update public.vendors set location = '{"lat":1.49,"lng":124.84}' where id = '11000000-0000-0000-0000-000000000002';

set local role authenticated;
select set_config('request.jwt.claim.sub', '11000000-0000-0000-0000-000000000002', true);
select pg_temp.expect_error(
  format('update public.orders set status = %L where id = %L', 'cancelled', :'prepaid_id'),
  'Urutan status pengambilan tidak valid'
);
select pg_temp.expect_error(
  format('update public.orders set status = %L where id = %L', 'accepted', :'other_stop_id'),
  'Titik pengambilan berada di luar batas 500 m'
);
select pg_temp.assert_true((
  select status = 'pending' and pickup_window_ends_at is null from public.orders where id = :'other_stop_id'
), 'posisi terbaru diperiksa ulang sebelum menerima pesanan');

reset role;
select set_config('request.jwt.claim.sub', '', true);
update public.vendors set location = '{"lat":1.47,"lng":124.84}', mobility_type = 'bicycle'
where id = '11000000-0000-0000-0000-000000000002';
set local role authenticated;
select set_config('request.jwt.claim.sub', '11000000-0000-0000-0000-000000000001', true);
select pg_temp.assert_true(pg_temp.checkout('{"lat":1.476,"lng":124.84}') is not null, 'sepeda dapat melayani titik sejauh 667 m');
select pg_temp.expect_error(
  $sql$select pg_temp.checkout('{"lat":1.481,"lng":124.84}')$sql$,
  'Titik pengambilan berada di luar batas 1000 m'
);

reset role;
select set_config('request.jwt.claim.sub', '', true);
update public.vendors set mobility_type = 'motor_vehicle'
where id = '11000000-0000-0000-0000-000000000002';
set local role authenticated;
select set_config('request.jwt.claim.sub', '11000000-0000-0000-0000-000000000001', true);
select pg_temp.assert_true(pg_temp.checkout('{"lat":1.481,"lng":124.84}') is not null, 'kendaraan bermotor dapat melayani titik sejauh 1223 m');
select pg_temp.expect_error(
  $sql$select pg_temp.checkout('{"lat":1.49,"lng":124.84}')$sql$,
  'Titik pengambilan berada di luar batas 2000 m'
);

reset role;
select set_config('request.jwt.claim.sub', '', true);
update public.vendors set mobility_type = 'pushcart', service_radius_km = 0.15
where id = '11000000-0000-0000-0000-000000000002';
set local role authenticated;
select set_config('request.jwt.claim.sub', '11000000-0000-0000-0000-000000000001', true);
select pg_temp.expect_error(
  $sql$select pg_temp.checkout('{"lat":1.472,"lng":124.84}')$sql$,
  'Titik pengambilan berada di luar batas 150 m'
);
rollback;
