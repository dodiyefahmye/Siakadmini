-- =====================================================================
--  SIAKAD Mini – Supabase (PostgreSQL)  ·  setup.sql
--  Jalankan SELURUH file ini sekali di Supabase → SQL Editor → Run.
--  Aman dijalankan ulang (tabel tidak dihapus, fungsi diperbarui).
-- =====================================================================
--  Arsitektur keamanan:
--  - Semua tabel berada di skema "siakad" yang TIDAK diekspos ke REST API.
--  - Satu-satunya pintu dari internet adalah fungsi public.api(token, action, data)
--    yang memeriksa sesi login & role sebelum menjalankan aksi apa pun.
--  - Kunci jawaban, data wajah, dan hash password tidak pernah bisa dibaca langsung.
-- =====================================================================

create schema if not exists extensions;
create extension if not exists pgcrypto with schema extensions;
create schema if not exists siakad;

-- ---------- TABEL ----------
create table if not exists siakad.pengaturan (
  key   text primary key,
  value text not null default ''
);

create table if not exists siakad.kelas (
  id            text primary key,
  nama_kelas    text not null,
  wali_kelas_id text,
  tahun_ajaran  text
);

create table if not exists siakad.users (
  id             text primary key,
  username       text not null,
  password_hash  text not null,
  salt           text,                       -- hanya untuk hash lama dari Google Sheets
  nama           text not null,
  role           text not null check (role in ('admin','guru','siswa')),
  kelas_id       text,
  status         text not null default 'AKTIF',
  wajib_ganti_pw boolean not null default true,
  created_at     timestamptz not null default now()
);
create unique index if not exists users_username_uq on siakad.users (lower(username));
create index if not exists users_kelas_idx on siakad.users (kelas_id);

create table if not exists siakad.mapel (
  id         text primary key,
  nama_mapel text not null,
  guru_id    text
);

create table if not exists siakad.face_data (
  user_id      text primary key references siakad.users(id) on delete cascade,
  descriptor   double precision[] not null,
  allow_update boolean not null default false,
  updated_at   timestamptz not null default now()
);

create table if not exists siakad.sesi_absensi (
  id       text primary key,
  kelas_id text not null,
  mapel_id text,
  guru_id  text,
  mulai    timestamptz not null,
  selesai  timestamptz not null,
  qr_token text not null,
  metode   text not null default 'QR',
  status   text not null default 'AKTIF'
);
create index if not exists sesi_absensi_kelas_idx on siakad.sesi_absensi (kelas_id, mulai);
create index if not exists sesi_absensi_guru_idx on siakad.sesi_absensi (guru_id, mulai);
create index if not exists sesi_absensi_aktif_idx on siakad.sesi_absensi (status) where status = 'AKTIF';

create table if not exists siakad.absensi (
  id          text primary key,
  sesi_id     text not null references siakad.sesi_absensi(id) on delete cascade,
  user_id     text not null,
  waktu       timestamptz not null default now(),
  metode      text,
  status      text not null,
  lokasi_lat  double precision,
  lokasi_lng  double precision,
  device_info text,
  keterangan  text,
  unique (sesi_id, user_id)          -- satu siswa hanya satu catatan per sesi (anti dobel)
);
create index if not exists absensi_user_idx on siakad.absensi (user_id);

create table if not exists siakad.bank_soal (
  id         text primary key,
  mapel_id   text not null,
  tipe       text not null default 'PG',
  pertanyaan text not null,
  gambar_url text not null default '',
  opsi_a     text not null default '',
  opsi_b     text not null default '',
  opsi_c     text not null default '',
  opsi_d     text not null default '',
  opsi_e     text not null default '',
  kunci      text not null default '',
  bobot      numeric not null default 1,
  created_at timestamptz not null default now()
);
create index if not exists bank_soal_mapel_idx on siakad.bank_soal (mapel_id);

create table if not exists siakad.ujian (
  id               text primary key,
  judul            text not null,
  jenis            text not null,
  mapel_id         text not null,
  kelas_id         text not null,
  tanggal_mulai    timestamptz not null,
  tanggal_selesai  timestamptz not null,
  durasi_menit     integer not null default 60,
  jumlah_soal      integer not null default 10,
  acak_soal        boolean not null default true,
  acak_opsi        boolean not null default true,
  token_ujian      text not null,
  maks_pelanggaran integer not null default 3,
  status           text not null default 'AKTIF',
  tampilkan_nilai  boolean not null default true,
  guru_id          text,
  created_at       timestamptz not null default now()
);
create index if not exists ujian_kelas_idx on siakad.ujian (kelas_id);

create table if not exists siakad.sesi_ujian (
  id                 text primary key,
  ujian_id           text not null references siakad.ujian(id) on delete cascade,
  user_id            text not null,
  waktu_mulai        timestamptz not null default now(),
  waktu_selesai      timestamptz,
  batas_waktu        timestamptz not null,
  urutan             jsonb not null default '[]',
  jawaban            jsonb not null default '{}',
  nilai_esai         jsonb not null default '{}',
  skor               numeric,
  jumlah_pelanggaran integer not null default 0,
  status             text not null default 'BERLANGSUNG'
);
create unique index if not exists sesi_ujian_aktif_uq on siakad.sesi_ujian (ujian_id, user_id) where status <> 'RESET';
create index if not exists sesi_ujian_user_idx on siakad.sesi_ujian (user_id);
create index if not exists sesi_ujian_status_idx on siakad.sesi_ujian (status) where status in ('BERLANGSUNG','DIKUNCI');

create table if not exists siakad.log_pelanggaran (
  id            text primary key,
  sesi_ujian_id text references siakad.sesi_ujian(id) on delete cascade,
  ujian_id      text,
  user_id       text,
  waktu         timestamptz not null default now(),
  jenis         text,
  keterangan    text
);
create index if not exists log_pelanggaran_ujian_idx on siakad.log_pelanggaran (ujian_id, waktu);

create table if not exists siakad.sesi_login (
  token       text primary key,            -- disimpan dalam bentuk hash SHA-256
  user_id     text not null references siakad.users(id) on delete cascade,
  dibuat      timestamptz not null default now(),
  kedaluwarsa timestamptz not null,
  dicabut     text                         -- alasan sesi diakhiri (login di HP lain, ganti password)
);
create index if not exists sesi_login_user_idx on siakad.sesi_login (user_id);

-- Biodata pengguna (dipisah dari tabel users agar hak akses bisa dibedakan per role)
create table if not exists siakad.profil (
  user_id        text primary key references siakad.users(id) on delete cascade,
  jenis_kelamin  text check (jenis_kelamin in ('L', 'P')),
  nisn           text,
  nip            text,
  tempat_lahir   text,
  tanggal_lahir  date,
  alamat         text,
  no_telepon     text,
  nama_wali      text,
  telepon_wali   text,
  updated_at     timestamptz not null default now()
);

-- Kartu QR statis siswa (untuk siswa tanpa HP). Isi QR = "SKC|<token acak>", bukan NIS/NISN.
create table if not exists siakad.kartu (
  user_id text primary key references siakad.users(id) on delete cascade,
  token   text not null unique,
  versi   integer not null default 1,
  dibuat  timestamptz not null default now()
);

-- Foto profil (pas foto 3×4, JPEG kecil) — tabel terpisah agar daftar pengguna tetap ringan
create table if not exists siakad.foto (
  user_id    text primary key references siakad.users(id) on delete cascade,
  data       text not null,
  updated_at timestamptz not null default now()
);

create table if not exists siakad.login_gagal (
  username text primary key,
  jumlah   integer not null default 0,
  sampai   timestamptz not null default now()
);

create table if not exists siakad.audit_log (
  id      bigserial primary key,
  waktu   timestamptz not null default now(),
  user_id text,
  nama    text,
  role    text,
  aksi    text,
  detail  jsonb
);
create index if not exists audit_log_waktu_idx on siakad.audit_log (waktu desc);

-- ---------- KUNCI AKSES: tidak ada akses langsung ke tabel dari REST API ----------
-- ---------- ABSEN HARIAN & MODE KELAS (aman dijalankan ulang di database lama) ----------
-- mode_absensi: HARIAN (sekali sehari) · MAPEL (tiap jam pelajaran) · KEDUANYA
alter table siakad.kelas add column if not exists mode_absensi text not null default 'MAPEL';
-- guru petugas piket boleh membuka & memindai absen harian semua kelas
alter table siakad.users add column if not exists piket boolean not null default false;
-- jenis sesi: MAPEL / HARIAN · tanggal lokal · jam_acuan = patokan terlambat (jam masuk / jam pelajaran)
alter table siakad.sesi_absensi add column if not exists jenis text not null default 'MAPEL';
alter table siakad.sesi_absensi add column if not exists tanggal date;
alter table siakad.sesi_absensi add column if not exists jam_acuan timestamptz;
create unique index if not exists sesi_harian_uq on siakad.sesi_absensi (kelas_id, tanggal) where jenis = 'HARIAN';

-- Jadwal pelajaran mingguan, berlaku per semester (tahun_ajaran + semester saat dibuat)
create table if not exists siakad.jadwal (
  id           text primary key,
  kelas_id     text not null,
  mapel_id     text not null,
  guru_id      text,
  hari         smallint not null check (hari between 1 and 7),   -- 1=Senin … 7=Minggu
  jam_mulai    text not null,                                     -- 'HH:MM' waktu lokal
  jam_selesai  text not null,
  ruang        text not null default '',
  tahun_ajaran text not null,
  semester     text not null,
  created_at   timestamptz not null default now()
);
create index if not exists jadwal_kelas_idx on siakad.jadwal (tahun_ajaran, semester, kelas_id, hari);
create index if not exists jadwal_guru_idx on siakad.jadwal (tahun_ajaran, semester, guru_id, hari);
-- sesi absensi yang dibuka dari jadwal (satu sesi per jadwal per tanggal)
alter table siakad.sesi_absensi add column if not exists jadwal_id text;
create unique index if not exists sesi_jadwal_uq on siakad.sesi_absensi (jadwal_id, tanggal) where jadwal_id is not null;

-- ---------- SUPER ADMIN & TINGKAT KELAS ----------
-- Super Admin = admin yang juga boleh mengelola akun admin/super admin.
alter table siakad.users add column if not exists super_admin boolean not null default false;
-- Tingkat kelas (7 = VII, 8 = VIII, …). Bank soal dipisah per tingkat; tingkat soal kosong = berlaku semua tingkat.
alter table siakad.kelas add column if not exists tingkat smallint;
alter table siakad.bank_soal add column if not exists tingkat smallint;
create index if not exists bank_soal_tingkat_idx on siakad.bank_soal (mapel_id, tingkat);

-- Menebak tingkat dari nama kelas: "VII A" → 7, "8B" → 8, "Kelas IX-1" → 9. Tidak dikenali → null.
create or replace function siakad.tebak_tingkat(nm text) returns smallint
language plpgsql immutable as $$
declare t text := upper(btrim(regexp_replace(coalesce(nm, ''), '^\s*kelas\s+', '', 'i'))); m text[];
begin
  m := regexp_match(t, '^(\d{1,2})(?!\d)');
  if m is not null and m[1]::int between 1 and 12 then return m[1]::smallint; end if;
  m := regexp_match(t, '^(XII|XI|IX|X|VIII|VII|VI|IV|V|III|II|I)(?:(?![A-Z])|(?=[A-H](?![A-Z])))');  -- "VII", "VII-A", "VIIA"
  if m is null then return null; end if;
  return array_position(array['I','II','III','IV','V','VI','VII','VIII','IX','X','XI','XII'], m[1])::smallint;
end $$;
update siakad.kelas set tingkat = siakad.tebak_tingkat(nama_kelas) where tingkat is null and siakad.tebak_tingkat(nama_kelas) is not null;

-- ---------- PERIODE UTS/UAS & NOMOR PESERTA (kartu ujian) ----------
create table if not exists siakad.periode_ujian (
  id               text primary key,
  nama             text not null,
  jenis            text not null check (jenis in ('UTS', 'UAS')),
  tanggal_mulai    date not null,
  tanggal_selesai  date not null,
  tahun_ajaran     text not null default '',
  semester         text not null default '',
  created_at       timestamptz not null default now()
);
create table if not exists siakad.peserta_ujian (
  periode_id  text not null references siakad.periode_ujian (id) on delete cascade,
  user_id     text not null references siakad.users (id) on delete cascade,
  urut        integer not null,
  nomor       text not null,
  primary key (periode_id, user_id),
  unique (periode_id, urut)
);
alter table siakad.periode_ujian enable row level security;
alter table siakad.peserta_ujian enable row level security;

-- ---------- PENJAGA SERVER (keepalive, lihat 06c_keepalive.sql) ----------
create table if not exists siakad.heartbeat (
  id        smallint primary key default 1 check (id = 1),
  terakhir  timestamptz not null default now(),
  jumlah    bigint not null default 0,
  sumber    text not null default ''
);
alter table siakad.heartbeat enable row level security;

-- ---------- DAFTAR HADIR & BERITA ACARA UJIAN (lihat 05c_hadir_ujian.sql) ----------
-- Hadir = siswa punya sesi ujian. Tabel ini hanya menyimpan keterangan siswa yang TIDAK hadir.
create table if not exists siakad.hadir_ujian (
  ujian_id    text not null references siakad.ujian (id) on delete cascade,
  user_id     text not null references siakad.users (id) on delete cascade,
  keterangan  text not null check (keterangan in ('IZIN', 'SAKIT', 'ALPA')),
  catatan     text not null default '',
  updated_by  text,
  updated_at  timestamptz not null default now(),
  primary key (ujian_id, user_id)
);
create table if not exists siakad.berita_acara (
  ujian_id      text primary key references siakad.ujian (id) on delete cascade,
  pengawas      text not null default '',
  nip_pengawas  text not null default '',
  catatan       text not null default '',
  updated_by    text,
  updated_at    timestamptz not null default now()
);
alter table siakad.hadir_ujian enable row level security;
alter table siakad.berita_acara enable row level security;

-- indeks untuk kolom relasi (hapus/pindah pengguna & sesi tetap cepat)
create index if not exists hadir_ujian_user_idx on siakad.hadir_ujian (user_id);
create index if not exists peserta_ujian_user_idx on siakad.peserta_ujian (user_id);
create index if not exists log_pelanggaran_sesi_idx on siakad.log_pelanggaran (sesi_ujian_id);

create table if not exists siakad.libur (
  tanggal    date primary key,
  keterangan text not null default ''
);

do $$
declare t text;
begin
  for t in select tablename from pg_tables where schemaname = 'siakad' loop
    execute format('alter table siakad.%I enable row level security', t);
  end loop;
end $$;

-- ---------- PENGATURAN DEFAULT ----------
-- Logo awal sekolah (dipasang sekali; bisa diganti/dihapus di menu Pengaturan)
insert into siakad.pengaturan (key, value) values ('logo', 'data:image/png;base64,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') on conflict (key) do nothing;

insert into siakad.pengaturan (key, value) values
  ('nama_sekolah', 'SMA Negeri Contoh'),
  ('tahun_ajaran', '2026/2027'),
  ('semester', 'Ganjil'),
  ('semester_mulai', '2026-07-13'),
  ('semester_selesai', '2026-12-19'),
  ('zona_waktu', 'Asia/Makassar'),
  ('toleransi_terlambat', '15'),
  ('qr_interval', '20'),
  ('geo_aktif', 'false'),
  ('geo_lat', ''),
  ('geo_lng', ''),
  ('geo_radius', '200'),
  ('face_threshold', '0.5'),
  ('maks_pelanggaran_default', '3'),
  ('bobot_hadir', '10'),
  ('bobot_kuis', '30'),
  ('bobot_uts', '25'),
  ('bobot_uas', '35'),
  ('app_secret', encode(extensions.gen_random_bytes(32), 'hex')),
  ('job_terakhir', '1970-01-01T00:00:00Z')
on conflict (key) do nothing;

insert into siakad.pengaturan (key, value) values
  ('jam_masuk', '07:15'),            -- patokan terlambat absen harian
  ('jam_tutup_harian', '10:00'),     -- absen harian ditutup otomatis (yang belum absen = Alpha)
  ('hari_sekolah', '1,2,3,4,5,6'),   -- 1=Senin … 7=Minggu
  ('metode_harian', 'QR_KARTU')
on conflict (key) do nothing;

-- ---------- AKUN ADMIN PERTAMA (admin / admin123, wajib ganti saat login pertama) ----------
insert into siakad.users (id, username, password_hash, nama, role, status, wajib_ganti_pw)
select 'UADMIN000001', 'admin', extensions.crypt('admin123', extensions.gen_salt('bf', 8)), 'Administrator', 'admin', 'AKTIF', true
where not exists (select 1 from siakad.users where role = 'admin');

-- Pemasangan pertama / pembaruan dari versi tanpa Super Admin: semua admin yang ada menjadi Super Admin
-- (hanya bila belum ada satu pun Super Admin, sehingga tidak ada yang terkunci).
update siakad.users set super_admin = true
where role = 'admin' and not exists (select 1 from siakad.users where role = 'admin' and super_admin);

-- =====================================================================
--  FUNGSI INTI: pengaturan, waktu, ID, login & sesi
-- =====================================================================

-- Nilai pengaturan (teks)
create or replace function siakad.st(k text) returns text
language sql stable set search_path = siakad, extensions, public as $$
  select value from siakad.pengaturan where key = k
$$;

-- Zona waktu aplikasi (default WITA)
create or replace function siakad.tz() returns text
language sql stable set search_path = siakad, extensions, public as $$
  select coalesce(nullif((select value from siakad.pengaturan where key = 'zona_waktu'), ''), 'Asia/Makassar')
$$;

-- Angka aman dari teks
create or replace function siakad.num(v text, def numeric default 0) returns numeric
language plpgsql immutable as $$
begin
  if v is null or btrim(v) = '' then return def; end if;
  return v::numeric;
exception when others then return def;
end $$;

create or replace function siakad.jnum(d jsonb, k text, def numeric default 0) returns numeric
language sql immutable as $$ select siakad.num(d ->> k, def) $$;

create or replace function siakad.jbool(d jsonb, k text) returns boolean
language sql immutable as $$ select coalesce(lower(d ->> k) in ('true','1','on','yes'), false) $$;

create or replace function siakad.jtxt(d jsonb, k text) returns text
language sql immutable as $$ select btrim(coalesce(d ->> k, '')) $$;

-- Format waktu lokal
create or replace function siakad.fmt(ts timestamptz) returns text
language sql stable set search_path = siakad, extensions, public as $$
  select case when ts is null then '' else to_char(ts at time zone siakad.tz(), 'YYYY-MM-DD HH24:MI:SS') end
$$;
create or replace function siakad.fmt_dhm(ts timestamptz) returns text
language sql stable set search_path = siakad, extensions, public as $$
  select case when ts is null then '' else to_char(ts at time zone siakad.tz(), 'YYYY-MM-DD HH24:MI') end
$$;
create or replace function siakad.fmt_d(ts timestamptz) returns text
language sql stable set search_path = siakad, extensions, public as $$
  select case when ts is null then '' else to_char(ts at time zone siakad.tz(), 'YYYY-MM-DD') end
$$;
create or replace function siakad.fmt_hm(ts timestamptz) returns text
language sql stable set search_path = siakad, extensions, public as $$
  select case when ts is null then '' else to_char(ts at time zone siakad.tz(), 'HH24:MI') end
$$;
create or replace function siakad.ms(ts timestamptz) returns bigint
language sql immutable as $$ select floor(extract(epoch from ts) * 1000)::bigint $$;

-- "2026-11-19T07:30" / "2026-11-19 07:30" (waktu lokal) → timestamptz
create or replace function siakad.parse_local(s text) returns timestamptz
language plpgsql stable set search_path = siakad, extensions, public as $$
begin
  if s is null or btrim(s) = '' then raise exception 'Tanggal/waktu wajib diisi'; end if;
  return (replace(btrim(s), 'T', ' ')::timestamp) at time zone siakad.tz();
exception when others then
  raise exception 'Format tanggal/waktu tidak valid: %', s;
end $$;

-- Tanggal lokal hari ini (YYYY-MM-DD)
create or replace function siakad.today() returns text
language sql stable set search_path = siakad, extensions, public as $$ select siakad.fmt_d(now()) $$;

-- ID unik pendek, mis. U3F9A1B2C4D5E
create or replace function siakad.gen_id(prefix text) returns text
language sql volatile set search_path = siakad, extensions, public as $$
  select prefix || upper(substr(encode(extensions.gen_random_bytes(8), 'hex'), 1, 12))
$$;

-- Token acak tanpa huruf membingungkan (O/0, I/1)
create or replace function siakad.rnd_token(len int) returns text
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare chars text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789'; b bytea := extensions.gen_random_bytes(len); out text := '';
begin
  for i in 0 .. len - 1 loop
    out := out || substr(chars, (get_byte(b, i) % 32) + 1, 1);
  end loop;
  return out;
end $$;

create or replace function siakad.r2(v numeric) returns numeric
language sql immutable as $$ select case when v is null then null else round(v, 2) end $$;

create or replace function siakad.predikat(n numeric) returns text
language sql immutable as $$
  select case when n is null then '-' when n >= 90 then 'A' when n >= 80 then 'B'
              when n >= 70 then 'C' when n >= 60 then 'D' else 'E' end
$$;

-- Angka laporan: null → '-'
create or replace function siakad.jn(v numeric) returns jsonb
language sql immutable as $$ select case when v is null then to_jsonb('-'::text) else to_jsonb(round(v, 2)) end $$;

-- Guru hanya boleh mengelola datanya sendiri; admin boleh semua
create or replace function siakad.can_manage(s jsonb, owner text) returns void
language plpgsql as $$
begin
  if s ->> 'role' <> 'admin' and coalesce(owner, '') <> (s ->> 'id') then
    raise exception 'Anda tidak berhak mengelola data milik guru lain';
  end if;
end $$;

-- Jarak euclidean dua face descriptor
create or replace function siakad.euclid(a double precision[], b double precision[]) returns double precision
language sql immutable as $$
  select sqrt(sum((x - y) * (x - y))) from unnest(a, b) as t(x, y)
$$;

-- Validasi descriptor wajah (128 angka) dari JSON
create or replace function siakad.desc_from_json(j jsonb) returns double precision[]
language plpgsql immutable as $$
declare arr double precision[];
begin
  if j is null or jsonb_typeof(j) <> 'array' or jsonb_array_length(j) <> 128 then
    raise exception 'Data wajah tidak valid';
  end if;
  select array_agg(value::text::double precision order by ord) into arr
  from jsonb_array_elements(j) with ordinality as t(value, ord);
  return arr;
exception when others then
  raise exception 'Data wajah tidak valid';
end $$;

-- Jarak dua koordinat (meter)
create or replace function siakad.haversine(lat1 float8, lng1 float8, lat2 float8, lng2 float8) returns float8
language sql immutable as $$
  select 2 * 6371000 * asin(sqrt(
    power(sin(radians(lat2 - lat1) / 2), 2) +
    cos(radians(lat1)) * cos(radians(lat2)) * power(sin(radians(lng2 - lng1) / 2), 2)))
$$;

-- Rentang semester (tanggal lokal teks)
create or replace function siakad.in_semester(ts timestamptz) returns boolean
language sql stable set search_path = siakad, extensions, public as $$
  select (coalesce(siakad.st('semester_mulai'), '') = '' or siakad.fmt_d(ts) >= siakad.st('semester_mulai'))
     and (coalesce(siakad.st('semester_selesai'), '') = '' or siakad.fmt_d(ts) <= siakad.st('semester_selesai'))
$$;

-- =====================================================================
--  LOGIN & SESI
-- =====================================================================
create or replace function siakad.check_pw(u siakad.users, pw text) returns boolean
language plpgsql stable set search_path = siakad, extensions, public as $$
begin
  if coalesce(u.password_hash, '') = '' or pw is null then return false; end if;
  if u.password_hash like '$2%' then
    return coalesce(extensions.crypt(pw, u.password_hash) = u.password_hash, false);
  end if;
  -- hash lama dari versi Google Sheets: SHA-256(salt + password)
  return coalesce(encode(extensions.digest(coalesce(u.salt, '') || pw, 'sha256'), 'hex') = u.password_hash, false);
end $$;

create or replace function siakad.hash_pw(pw text) returns text
language sql volatile set search_path = siakad, extensions, public as $$
  select extensions.crypt(pw, extensions.gen_salt('bf', 8))
$$;

-- Versi logo (hash pendek) agar klien cukup mengunduh logo sekali lalu menyimpannya
create or replace function siakad.logo_ver() returns text
language sql stable set search_path = siakad, extensions, public as $$
  select coalesce(left(md5(nullif(siakad.st('logo'), '')), 10), '')
$$;

create or replace function siakad.public_settings() returns jsonb
language sql stable set search_path = siakad, extensions, public as $$
  select jsonb_build_object(
    'nama_sekolah', siakad.st('nama_sekolah'), 'tahun_ajaran', siakad.st('tahun_ajaran'),
    'semester', siakad.st('semester'), 'toleransi_terlambat', siakad.st('toleransi_terlambat'),
    'geo_aktif', coalesce(siakad.st('geo_aktif') = 'true', false),
    'maks_pelanggaran_default', siakad.st('maks_pelanggaran_default'), 'qr_interval', siakad.st('qr_interval'),
    'zona_waktu', siakad.tz(), 'logo_ver', siakad.logo_ver())
$$;

create or replace function siakad.public_user(u siakad.users) returns jsonb
language sql stable set search_path = siakad, extensions, public as $$
  select jsonb_build_object('id', u.id, 'username', u.username, 'nama', u.nama, 'role', u.role,
    'kelas_id', coalesce(u.kelas_id, ''), 'kelas', coalesce((select nama_kelas from siakad.kelas where id = u.kelas_id), ''),
    'wajib_ganti_pw', u.wajib_ganti_pw, 'piket', coalesce(u.piket, false), 'super_admin', u.role = 'admin' and u.super_admin,
    'wali_kelas', coalesce((select jsonb_agg(k.id) from siakad.kelas k where k.wali_kelas_id = u.id), '[]'))
$$;

create or replace function siakad.a_public_info() returns jsonb
language sql stable set search_path = siakad, extensions, public as $$
  select jsonb_build_object('nama_sekolah', siakad.st('nama_sekolah'), 'app', 'SIAKAD Mini',
    'tahun_ajaran', siakad.st('tahun_ajaran'), 'semester', siakad.st('semester'), 'logo_ver', siakad.logo_ver())
$$;

create or replace function siakad.a_get_logo() returns jsonb
language sql stable set search_path = siakad, extensions, public as $$
  select jsonb_build_object('logo', coalesce(siakad.st('logo'), ''), 'ver', siakad.logo_ver())
$$;

-- Login. Kegagalan dikembalikan sebagai {"__error"} (bukan exception) agar hitungan gagal tersimpan.
create or replace function siakad.a_login(d jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare
  uname text := siakad.jtxt(d, 'username');
  pw text := coalesce(d ->> 'password', '');
  g siakad.login_gagal;
  u siakad.users;
  tok text;
begin
  if uname = '' or pw = '' then raise exception 'Username dan password wajib diisi'; end if;
  select * into g from siakad.login_gagal where username = lower(uname);
  if found and g.jumlah >= 5 and g.sampai > now() then
    raise exception 'Terlalu banyak percobaan gagal. Coba lagi 5 menit lagi.';
  end if;
  select * into u from siakad.users where lower(username) = lower(uname);
  if not found or not siakad.check_pw(u, pw) then
    insert into siakad.login_gagal (username, jumlah, sampai) values (lower(uname), 1, now() + interval '5 minutes')
    on conflict (username) do update set
      jumlah = case when siakad.login_gagal.sampai < now() then 1 else siakad.login_gagal.jumlah + 1 end,
      sampai = now() + interval '5 minutes';
    return jsonb_build_object('__error', 'Username atau password salah');
  end if;
  if u.status = 'NONAKTIF' then raise exception 'Akun Anda dinonaktifkan. Hubungi admin.'; end if;
  delete from siakad.login_gagal where username = lower(uname);
  -- tingkatkan hash lama (SHA-256) menjadi bcrypt
  if u.password_hash not like '$2%' then
    update siakad.users set password_hash = siakad.hash_pw(pw), salt = null where id = u.id;
  end if;
  -- siswa: hanya satu sesi aktif (login di HP lain memutus sesi lama)
  if u.role = 'siswa' then
    update siakad.sesi_login set dicabut = 'Akun Anda login di perangkat lain. Sesi ini diakhiri.'
    where user_id = u.id and dicabut is null;
  end if;
  tok := encode(extensions.gen_random_bytes(24), 'hex');
  insert into siakad.sesi_login (token, user_id, kedaluwarsa)
  values (encode(extensions.digest(tok, 'sha256'), 'hex'), u.id, now() + interval '12 hours');
  return jsonb_build_object('token', tok, 'user', siakad.public_user(u), 'settings', siakad.public_settings());
end $$;

-- Memeriksa token. Gagal → SQLSTATE P0401 (dibaca klien sebagai "harus login ulang")
create or replace function siakad.auth(p_token text) returns jsonb
language plpgsql stable set search_path = siakad, extensions, public as $$
declare l siakad.sesi_login; u siakad.users; h text;
begin
  if p_token is null or p_token = '' then
    raise exception 'Silakan login terlebih dahulu' using errcode = 'P0401';
  end if;
  h := encode(extensions.digest(p_token, 'sha256'), 'hex');
  select * into l from siakad.sesi_login where token = h;
  if not found then raise exception 'Sesi berakhir, silakan login ulang' using errcode = 'P0401'; end if;
  if l.dicabut is not null then raise exception '%', l.dicabut using errcode = 'P0401'; end if;
  if l.kedaluwarsa < now() then raise exception 'Sesi berakhir, silakan login ulang' using errcode = 'P0401'; end if;
  select * into u from siakad.users where id = l.user_id;
  if not found or u.status = 'NONAKTIF' then raise exception 'Akun tidak aktif' using errcode = 'P0401'; end if;
  return jsonb_build_object('id', u.id, 'username', u.username, 'nama', u.nama, 'role', u.role,
    'kelas_id', coalesce(u.kelas_id, ''), 'wajib_ganti_pw', u.wajib_ganti_pw, 'token_hash', h,
    'super_admin', u.role = 'admin' and u.super_admin);
end $$;

create or replace function siakad.is_super(s jsonb) returns boolean
language sql immutable as $$ select s ->> 'role' = 'admin' and coalesce((s ->> 'super_admin')::boolean, false) $$;

-- Akun admin/super admin hanya boleh dikelola Super Admin (admin biasa tetap boleh mengubah akunnya sendiri).
create or replace function siakad.cek_kelola_akun(s jsonb, p_target text) returns void
language plpgsql stable set search_path = siakad, extensions, public as $$
begin
  if siakad.is_super(s) or p_target is null or p_target = s ->> 'id' then return; end if;
  if exists (select 1 from siakad.users where id = p_target and role = 'admin') then
    raise exception 'Hanya Super Admin yang dapat mengelola akun admin';
  end if;
end $$;

-- Jumlah Super Admin aktif selain akun p_kecuali (untuk mencegah sekolah kehilangan Super Admin terakhir)
create or replace function siakad.super_lain(p_kecuali text) returns integer
language sql stable set search_path = siakad, extensions, public as $$
  select count(*)::int from siakad.users where role = 'admin' and super_admin and status = 'AKTIF' and id is distinct from p_kecuali
$$;

create or replace function siakad.a_logout(d jsonb, s jsonb) returns jsonb
language sql volatile set search_path = siakad, extensions, public as $$
  delete from siakad.sesi_login where token = s ->> 'token_hash';
  select 'true'::jsonb;
$$;

create or replace function siakad.a_me(d jsonb, s jsonb) returns jsonb
language sql stable set search_path = siakad, extensions, public as $$
  select jsonb_build_object('user', siakad.public_user(u), 'settings', siakad.public_settings())
  from siakad.users u where u.id = s ->> 'id'
$$;

create or replace function siakad.a_change_password(d jsonb, s jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare u siakad.users; baru text := coalesce(d ->> 'password_baru', '');
begin
  if length(baru) < 6 then raise exception 'Password baru minimal 6 karakter'; end if;
  if baru <> coalesce(d ->> 'konfirmasi', '') then raise exception 'Konfirmasi password tidak sama'; end if;
  select * into u from siakad.users where id = s ->> 'id';
  if not siakad.check_pw(u, coalesce(d ->> 'password_lama', '')) then raise exception 'Password lama salah'; end if;
  if lower(baru) = lower(u.username) then raise exception 'Password tidak boleh sama dengan username'; end if;
  if siakad.check_pw(u, baru) then raise exception 'Password baru harus berbeda dari password lama'; end if;
  update siakad.users set password_hash = siakad.hash_pw(baru), salt = null, wajib_ganti_pw = false where id = u.id;
  -- putuskan semua sesi lain milik akun ini
  update siakad.sesi_login set dicabut = 'Password akun diganti. Silakan login ulang.'
  where user_id = u.id and token <> (s ->> 'token_hash') and dicabut is null;
  return 'true'::jsonb;
end $$;
-- =====================================================================
--  ADMIN: master data, pengguna, pengaturan, dashboard, log, backup
-- =====================================================================

create or replace function siakad.siswa_kelas(p_kelas text) returns setof siakad.users
language sql stable set search_path = siakad, extensions, public as $$
  select * from siakad.users where role = 'siswa' and kelas_id = p_kelas and status <> 'NONAKTIF' order by nama
$$;

create or replace function siakad.jumlah_siswa(p_kelas text) returns integer
language sql stable set search_path = siakad, extensions, public as $$
  select count(*)::int from siakad.users where role = 'siswa' and kelas_id = p_kelas and status <> 'NONAKTIF'
$$;

create or replace function siakad.a_master_data(d jsonb, s jsonb) returns jsonb
language sql stable set search_path = siakad, extensions, public as $$
  select jsonb_build_object(
    'kelas', coalesce((select jsonb_agg(jsonb_build_object(
        'id', k.id, 'nama_kelas', k.nama_kelas, 'wali_kelas_id', coalesce(k.wali_kelas_id, ''),
        'wali_kelas', coalesce(g.nama, ''), 'tahun_ajaran', coalesce(k.tahun_ajaran, ''), 'mode_absensi', k.mode_absensi, 'tingkat', k.tingkat,
        'jumlah_siswa', siakad.jumlah_siswa(k.id),
        'jumlah_l', (select count(*) from siakad.users u join siakad.profil p on p.user_id = u.id where u.kelas_id = k.id and u.role = 'siswa' and u.status <> 'NONAKTIF' and p.jenis_kelamin = 'L'),
        'jumlah_p', (select count(*) from siakad.users u join siakad.profil p on p.user_id = u.id where u.kelas_id = k.id and u.role = 'siswa' and u.status <> 'NONAKTIF' and p.jenis_kelamin = 'P')) order by k.nama_kelas)
      from siakad.kelas k left join siakad.users g on g.id = k.wali_kelas_id), '[]'),
    'mapel', coalesce((select jsonb_agg(jsonb_build_object(
        'id', m.id, 'nama_mapel', m.nama_mapel, 'guru_id', coalesce(m.guru_id, ''), 'guru', coalesce(g.nama, ''))
        order by m.nama_mapel)
      from siakad.mapel m left join siakad.users g on g.id = m.guru_id), '[]'),
    'guru', case when s ->> 'role' = 'siswa' then '[]'::jsonb else coalesce((select jsonb_agg(jsonb_build_object(
        'id', u.id, 'nama', u.nama, 'role', u.role) order by u.nama)
      from siakad.users u where u.role in ('guru', 'admin')), '[]') end)
$$;

/* ---------------- PENGGUNA ---------------- */
create or replace function siakad.a_list_users(d jsonb, s jsonb) returns jsonb
language plpgsql stable set search_path = siakad, extensions, public as $$
declare r text := coalesce(nullif(d ->> 'role', ''), 'siswa');
begin
  if s ->> 'role' = 'guru' then r := 'siswa'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object(
      'id', u.id, 'username', u.username, 'nama', u.nama, 'role', u.role, 'kelas_id', coalesce(u.kelas_id, ''),
      'kelas', coalesce(k.nama_kelas, ''), 'status', u.status, 'created_at', siakad.fmt(u.created_at),
      'wajib_ganti_pw', u.wajib_ganti_pw, 'jk', coalesce(p.jenis_kelamin, ''),
      'foto', exists (select 1 from siakad.foto f2 where f2.user_id = u.id), 'piket', u.piket, 'super_admin', u.role = 'admin' and u.super_admin,
      'face', case when f.user_id is null then 'BELUM' when f.allow_update then 'RESET' else 'TERDAFTAR' end)
      order by coalesce(k.nama_kelas, ''), u.nama)
    from siakad.users u
    left join siakad.kelas k on k.id = u.kelas_id
    left join siakad.face_data f on f.user_id = u.id
    left join siakad.profil p on p.user_id = u.id
    where u.role = r and (coalesce(d ->> 'kelas_id', '') = '' or u.kelas_id = d ->> 'kelas_id')), '[]');
end $$;

create or replace function siakad.a_save_user(d jsonb, s jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare
  uid text := nullif(d ->> 'id', '');
  uname text := siakad.jtxt(d, 'username');
  nm text := siakad.jtxt(d, 'nama');
  rl text := siakad.jtxt(d, 'role');
  kid text := nullif(siakad.jtxt(d, 'kelas_id'), '');
  pw text := coalesce(d ->> 'password', '');
  stt text := coalesce(nullif(d ->> 'status', ''), 'AKTIF');
  ex siakad.users; sup boolean;
begin
  if uid is not null then
    select * into ex from siakad.users where id = uid;
    if not found then raise exception 'Pengguna tidak ditemukan'; end if;
    perform siakad.cek_kelola_akun(s, uid);
  end if;
  if uname = '' then raise exception 'Username (NIS/NIP) wajib diisi'; end if;
  if uname !~ '^[A-Za-z0-9._-]+$' then raise exception 'Username hanya boleh huruf, angka, titik, minus, garis bawah'; end if;
  if nm = '' then raise exception 'Nama wajib diisi'; end if;
  if rl not in ('admin', 'guru', 'siswa') then raise exception 'Role tidak valid'; end if;
  if rl = 'siswa' and kid is null then raise exception 'Kelas wajib dipilih untuk siswa'; end if;
  if pw <> '' and length(pw) < 4 then raise exception 'Password minimal 4 karakter'; end if;
  if exists (select 1 from siakad.users where lower(username) = lower(uname) and id is distinct from uid) then
    raise exception 'Username "%" sudah dipakai', uname;
  end if;
  if rl <> 'siswa' then kid := null; end if;
  if rl = 'admin' and not siakad.is_super(s) and (uid is null or ex.role <> 'admin') then
    raise exception 'Hanya Super Admin yang dapat membuat atau menjadikan akun admin';
  end if;
  sup := case when rl <> 'admin' then false
              when siakad.is_super(s) and d ? 'super_admin' then siakad.jbool(d, 'super_admin')
              else coalesce(ex.super_admin, false) end;
  if uid is not null and ex.role = 'admin' and ex.super_admin and (not sup or stt = 'NONAKTIF') then
    if uid = s ->> 'id' and not sup then raise exception 'Anda tidak bisa mencabut status Super Admin akun sendiri. Minta Super Admin lain melakukannya.'; end if;
    if siakad.super_lain(uid) = 0 then raise exception 'Harus ada minimal satu Super Admin yang aktif'; end if;
  end if;
  if uid is not null then
    if uid = s ->> 'id' and rl <> 'admin' then raise exception 'Anda tidak bisa menurunkan role akun sendiri'; end if;
    if uid = s ->> 'id' and stt = 'NONAKTIF' then raise exception 'Anda tidak bisa menonaktifkan akun sendiri'; end if;
    update siakad.users set username = uname, nama = nm, role = rl, kelas_id = kid, status = stt, super_admin = sup,
      piket = case when rl <> 'guru' then false when d ? 'piket' then siakad.jbool(d, 'piket') else piket end where id = uid;
    if not found then raise exception 'Pengguna tidak ditemukan'; end if;
    if pw <> '' then
      update siakad.users set password_hash = siakad.hash_pw(pw), salt = null, wajib_ganti_pw = (uid <> s ->> 'id') where id = uid;
      update siakad.sesi_login set dicabut = 'Password direset oleh admin. Silakan login dengan password baru.'
      where user_id = uid and dicabut is null and token <> (s ->> 'token_hash');
    end if;
    if stt = 'NONAKTIF' then delete from siakad.sesi_login where user_id = uid; end if;
    perform siakad.upsert_profil(uid, d, 'admin');
    return jsonb_build_object('id', uid);
  end if;
  uid := siakad.gen_id('U');
  insert into siakad.users (id, username, password_hash, nama, role, kelas_id, status, wajib_ganti_pw, piket, super_admin)
  values (uid, uname, siakad.hash_pw(case when pw = '' then uname else pw end), nm, rl, kid, stt, true, rl = 'guru' and siakad.jbool(d, 'piket'), sup);
  perform siakad.upsert_profil(uid, d, 'admin');
  return jsonb_build_object('id', uid);
end $$;

create or replace function siakad.a_delete_user(d jsonb, s jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
begin
  if d ->> 'id' = s ->> 'id' then raise exception 'Tidak bisa menghapus akun sendiri'; end if;
  perform siakad.cek_kelola_akun(s, d ->> 'id');
  if exists (select 1 from siakad.users where id = d ->> 'id' and role = 'admin' and super_admin) and siakad.super_lain(d ->> 'id') = 0 then
    raise exception 'Harus ada minimal satu Super Admin yang aktif';
  end if;
  delete from siakad.users where id = d ->> 'id';
  return 'true'::jsonb;
end $$;

-- Import massal. rows: [{username, nama, role, kelas (NAMA kelas), password}]
create or replace function siakad.a_import_users(d jsonb, s jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare
  r jsonb; rb jsonb; i int := 0; uname text; nm text; rl text; kn text; kid text; ex siakad.users; stt text;
  added int := 0; updated int := 0; kbaru int := 0; errs jsonb := '[]'; perbarui boolean := siakad.jbool(d, 'perbarui');
begin
  if jsonb_typeof(d -> 'rows') <> 'array' or jsonb_array_length(d -> 'rows') = 0 then raise exception 'Tidak ada data untuk diimpor'; end if;
  if jsonb_array_length(d -> 'rows') > 2000 then raise exception 'Maksimal 2000 baris per impor'; end if;
  for r in select value from jsonb_array_elements(d -> 'rows') loop
    i := i + 1;
    uname := siakad.jtxt(r, 'username'); nm := siakad.jtxt(r, 'nama');
    rl := lower(coalesce(nullif(siakad.jtxt(r, 'role'), ''), 'siswa'));
    if uname = '' or nm = '' then errs := errs || to_jsonb('Baris ' || i || ': username/nama kosong'); continue; end if;
    if uname !~ '^[A-Za-z0-9._-]+$' then errs := errs || to_jsonb('Baris ' || i || ': username "' || uname || '" mengandung karakter tidak valid'); continue; end if;
    select * into ex from siakad.users where lower(username) = lower(uname);
    if found and not perbarui then
      errs := errs || to_jsonb('Baris ' || i || ': username ' || uname || ' sudah ada (dilewati)'); continue;
    end if;
    if found and ex.role <> rl then
      errs := errs || to_jsonb('Baris ' || i || ': username ' || uname || ' sudah dipakai akun ' || ex.role || ' (dilewati)'); continue;
    end if;
    if rl not in ('admin', 'guru', 'siswa') then errs := errs || to_jsonb('Baris ' || i || ': role tidak valid'); continue; end if;
    if rl = 'admin' and not siakad.is_super(s) and ex.id is distinct from (s ->> 'id') then
      errs := errs || to_jsonb('Baris ' || i || ': hanya Super Admin yang dapat mengimpor akun admin (dilewati)'); continue;
    end if;
    if siakad.jtxt(r, 'jenis_kelamin') <> '' and upper(left(siakad.jtxt(r, 'jenis_kelamin'), 1)) not in ('L', 'P') then
      errs := errs || to_jsonb('Baris ' || i || ': jenis kelamin harus L atau P'); continue;
    end if;
    -- status hanya diubah bila sel Status berisi (kosong/tidak ada kolom = status lama dipertahankan)
    stt := case when siakad.jtxt(r, 'status') = '' then null
                when lower(siakad.jtxt(r, 'status')) like 'aktif%' then 'AKTIF' else 'NONAKTIF' end;
    if stt = 'NONAKTIF' and ex.id is not null then
      if ex.id = s ->> 'id' then errs := errs || to_jsonb('Baris ' || i || ': tidak bisa menonaktifkan akun sendiri (dilewati)'); continue; end if;
      if ex.role = 'admin' and ex.super_admin and siakad.super_lain(ex.id) = 0 then
        errs := errs || to_jsonb('Baris ' || i || ': harus ada minimal satu Super Admin yang aktif (dilewati)'); continue;
      end if;
    end if;
    -- import massal: sel kosong TIDAK menghapus biodata yang sudah tersimpan
    select coalesce(jsonb_object_agg(key, value), '{}') into rb from jsonb_each(r)
    where not (jsonb_typeof(value) = 'string' and btrim(value #>> '{}') = '') and jsonb_typeof(value) <> 'null';
    kid := null;
    if rl = 'siswa' then
      kn := siakad.jtxt(r, 'kelas');
      if kn = '' and ex.id is null then errs := errs || to_jsonb('Baris ' || i || ': kelas wajib untuk siswa baru'); continue; end if;
      if kn <> '' then select id into kid from siakad.kelas where lower(nama_kelas) = lower(kn) limit 1; end if;
      if kid is null and kn <> '' then
        kid := siakad.gen_id('K');
        insert into siakad.kelas (id, nama_kelas, tahun_ajaran, tingkat) values (kid, kn, siakad.st('tahun_ajaran'), siakad.tebak_tingkat(kn));
        kbaru := kbaru + 1;
      end if;
    end if;
    begin
      if ex.id is not null then
        update siakad.users set nama = nm, kelas_id = coalesce(kid, kelas_id), status = coalesce(stt, status) where id = ex.id;
        if coalesce(stt, ex.status) = 'NONAKTIF' then delete from siakad.sesi_login where user_id = ex.id; end if;
        perform siakad.upsert_profil(ex.id, rb, 'admin');
        updated := updated + 1;
      else
        ex.id := siakad.gen_id('U');
        insert into siakad.users (id, username, password_hash, nama, role, kelas_id, status, wajib_ganti_pw)
        values (ex.id, uname, siakad.hash_pw(coalesce(nullif(r ->> 'password', ''), uname)), nm, rl, kid, coalesce(stt, 'AKTIF'), true);
        perform siakad.upsert_profil(ex.id, rb, 'admin');
        added := added + 1;
      end if;
    exception when others then
      errs := errs || to_jsonb('Baris ' || i || ': ' || sqlerrm);
    end;
    ex := null;
  end loop;
  return jsonb_build_object('added', added, 'updated', updated, 'kelas_baru', kbaru, 'errors', errs);
end $$;

/* ---------------- KELAS & MAPEL ---------------- */
create or replace function siakad.a_save_kelas(d jsonb, s jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare kid text := nullif(d ->> 'id', ''); nm text := siakad.jtxt(d, 'nama_kelas'); tk smallint;
begin
  if nm = '' then raise exception 'Nama kelas wajib diisi'; end if;
  tk := case when siakad.jtxt(d, 'tingkat') = '' then siakad.tebak_tingkat(nm)
             when siakad.jtxt(d, 'tingkat') ~ '^\d{1,2}$' then siakad.jtxt(d, 'tingkat')::smallint end;
  if siakad.jtxt(d, 'tingkat') <> '' and (tk is null or tk not between 1 and 12) then raise exception 'Tingkat kelas harus 1–12 (VII = 7, VIII = 8, IX = 9)'; end if;
  if kid is not null then
    update siakad.kelas set nama_kelas = nm, wali_kelas_id = nullif(d ->> 'wali_kelas_id', ''),
      tahun_ajaran = coalesce(nullif(d ->> 'tahun_ajaran', ''), siakad.st('tahun_ajaran')), tingkat = tk,
      mode_absensi = case when d ->> 'mode_absensi' in ('HARIAN', 'MAPEL', 'KEDUANYA') then d ->> 'mode_absensi' else mode_absensi end where id = kid;
    return jsonb_build_object('id', kid);
  end if;
  kid := siakad.gen_id('K');
  insert into siakad.kelas (id, nama_kelas, wali_kelas_id, tahun_ajaran, tingkat, mode_absensi)
  values (kid, nm, nullif(d ->> 'wali_kelas_id', ''), coalesce(nullif(d ->> 'tahun_ajaran', ''), siakad.st('tahun_ajaran')), tk,
    case when d ->> 'mode_absensi' in ('HARIAN', 'MAPEL', 'KEDUANYA') then d ->> 'mode_absensi' else 'MAPEL' end);
  return jsonb_build_object('id', kid);
end $$;

create or replace function siakad.a_delete_kelas(d jsonb, s jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
begin
  if exists (select 1 from siakad.users where kelas_id = d ->> 'id') then
    raise exception 'Kelas masih memiliki siswa. Pindahkan/hapus siswanya terlebih dahulu.';
  end if;
  delete from siakad.kelas where id = d ->> 'id';
  return 'true'::jsonb;
end $$;

create or replace function siakad.a_save_mapel(d jsonb, s jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare mid text := nullif(d ->> 'id', ''); nm text := siakad.jtxt(d, 'nama_mapel');
begin
  if nm = '' then raise exception 'Nama mapel wajib diisi'; end if;
  if mid is not null then
    update siakad.mapel set nama_mapel = nm, guru_id = nullif(d ->> 'guru_id', '') where id = mid;
    return jsonb_build_object('id', mid);
  end if;
  mid := siakad.gen_id('M');
  insert into siakad.mapel values (mid, nm, nullif(d ->> 'guru_id', ''));
  return jsonb_build_object('id', mid);
end $$;

create or replace function siakad.a_delete_mapel(d jsonb, s jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
begin
  if exists (select 1 from siakad.bank_soal where mapel_id = d ->> 'id') then
    raise exception 'Mapel masih memiliki soal di bank soal. Hapus soalnya terlebih dahulu.';
  end if;
  delete from siakad.mapel where id = d ->> 'id';
  return 'true'::jsonb;
end $$;

/* ---------------- PENGATURAN ---------------- */
create or replace function siakad.setting_keys() returns text[]
language sql immutable as $$
  select array['nama_sekolah','tahun_ajaran','semester','semester_mulai','semester_selesai','zona_waktu',
    'toleransi_terlambat','qr_interval','geo_aktif','geo_lat','geo_lng','geo_radius','face_threshold',
    'maks_pelanggaran_default','bobot_hadir','bobot_kuis','bobot_uts','bobot_uas',
    'jam_masuk','jam_tutup_harian','hari_sekolah','metode_harian','kepala_sekolah','nip_kepala_sekolah']
$$;

create or replace function siakad.a_get_settings(d jsonb, s jsonb) returns jsonb
language sql stable set search_path = siakad, extensions, public as $$
  select case when s ->> 'role' <> 'admin' then siakad.public_settings()
    else (select jsonb_object_agg(key, value) from siakad.pengaturan where key = any(siakad.setting_keys())) || '{"_db_url":""}'::jsonb
      || jsonb_build_object('_ping_terakhir', (select terakhir from siakad.heartbeat where id = 1),
                            '_ping_jumlah', coalesce((select jumlah from siakad.heartbeat where id = 1), 0),
                            '_ping_sumber', (select sumber from siakad.heartbeat where id = 1)) end
$$;

create or replace function siakad.a_save_settings(d jsonb, s jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare k text; w numeric;
begin
  if d ? 'zona_waktu' and not exists (select 1 from pg_timezone_names where name = d ->> 'zona_waktu') then
    raise exception 'Zona waktu tidak dikenal';
  end if;
  if d ? 'jam_masuk' and coalesce(d ->> 'jam_masuk', '') !~ '^([01]\d|2[0-3]):[0-5]\d$' then raise exception 'Jam masuk harus berformat JJ:MM, mis. 07:15'; end if;
  if d ? 'jam_tutup_harian' and coalesce(d ->> 'jam_tutup_harian', '') !~ '^([01]\d|2[0-3]):[0-5]\d$' then raise exception 'Batas absen harian harus berformat JJ:MM, mis. 10:00'; end if;
  if coalesce(d ->> 'jam_tutup_harian', siakad.st('jam_tutup_harian')) <= coalesce(d ->> 'jam_masuk', siakad.st('jam_masuk')) then
    raise exception 'Batas absen harian harus setelah jam masuk';
  end if;
  if d ? 'hari_sekolah' and coalesce(d ->> 'hari_sekolah', '') !~ '^[1-7](,[1-7])*$' then raise exception 'Pilih minimal satu hari sekolah'; end if;
  if d ? 'metode_harian' and d ->> 'metode_harian' not in ('QR', 'FACE', 'KEDUANYA', 'KARTU', 'QR_KARTU', 'SEMUA') then raise exception 'Metode absen harian tidak valid'; end if;
  foreach k in array siakad.setting_keys() loop
    if d ? k then
      insert into siakad.pengaturan (key, value) values (k, coalesce(d ->> k, ''))
      on conflict (key) do update set value = excluded.value;
    end if;
  end loop;
  w := siakad.num(siakad.st('bobot_hadir')) + siakad.num(siakad.st('bobot_kuis')) + siakad.num(siakad.st('bobot_uts')) + siakad.num(siakad.st('bobot_uas'));
  if w <= 0 then raise exception 'Total bobot nilai harus lebih dari 0'; end if;
  return 'true'::jsonb;
end $$;

-- Logo sekolah: data URL gambar (diperkecil di browser sebelum dikirim). Kosong = hapus logo.
create or replace function siakad.a_save_logo(d jsonb, s jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare v text := btrim(coalesce(d ->> 'logo', ''));
begin
  if v <> '' then
    if v !~ '^data:image/(png|jpeg|webp);base64,[A-Za-z0-9+/=]+$' then raise exception 'Format logo tidak valid (gunakan PNG/JPG)'; end if;
    if length(v) > 400000 then raise exception 'Ukuran logo terlalu besar (maks ±300 KB)'; end if;
  end if;
  insert into siakad.pengaturan (key, value) values ('logo', v) on conflict (key) do update set value = excluded.value;
  return jsonb_build_object('ver', siakad.logo_ver());
end $$;

/* ---------------- WAJAH (admin) ---------------- */
create or replace function siakad.a_reset_face(d jsonb, s jsonb) returns jsonb
language sql volatile set search_path = siakad, extensions, public as $$
  update siakad.face_data set allow_update = true where user_id = d ->> 'user_id';
  select 'true'::jsonb;
$$;

create or replace function siakad.a_hapus_wajah(d jsonb, s jsonb) returns jsonb
language sql volatile set search_path = siakad, extensions, public as $$
  delete from siakad.face_data where user_id = d ->> 'user_id';
  select 'true'::jsonb;
$$;

/* ---------------- DASHBOARD ADMIN ---------------- */
create or replace function siakad.a_dashboard_admin(d jsonb, s jsonb) returns jsonb
language sql stable set search_path = siakad, extensions, public as $$
  with hari as (
    select a.status, count(*) n from siakad.absensi a
    where a.waktu >= (siakad.today()::date)::timestamp at time zone siakad.tz() group by a.status
  ), days as (
    select to_char(g::date, 'YYYY-MM-DD') tgl from generate_series(siakad.today()::date - 6, siakad.today()::date, interval '1 day') g
  ), tren as (
    select dy.tgl,
      count(a.*) filter (where a.status in ('Hadir', 'Terlambat')) hadir,
      count(a.*) filter (where a.status not in ('Hadir', 'Terlambat')) tidak
    from days dy left join siakad.absensi a on siakad.fmt_d(a.waktu) = dy.tgl
      and a.waktu >= (siakad.today()::date - 7)::timestamp at time zone siakad.tz()
    group by dy.tgl order by dy.tgl
  )
  select jsonb_build_object(
    'siswa', (select count(*) from siakad.users where role = 'siswa' and status <> 'NONAKTIF'),
    'siswa_l', (select count(*) from siakad.users u join siakad.profil p on p.user_id = u.id where u.role = 'siswa' and u.status <> 'NONAKTIF' and p.jenis_kelamin = 'L'),
    'siswa_p', (select count(*) from siakad.users u join siakad.profil p on p.user_id = u.id where u.role = 'siswa' and u.status <> 'NONAKTIF' and p.jenis_kelamin = 'P'),
    'guru', (select count(*) from siakad.users where role = 'guru'),
    'kelas', (select count(*) from siakad.kelas),
    'mapel', (select count(*) from siakad.mapel),
    'soal', (select count(*) from siakad.bank_soal),
    'sesi_aktif', (select count(*) from siakad.sesi_absensi where status = 'AKTIF' and selesai >= now()),
    'ujian_aktif', (select count(*) from siakad.ujian where status = 'AKTIF' and tanggal_mulai <= now() and tanggal_selesai >= now()),
    'hari_ini', jsonb_build_object(
      'Hadir', coalesce((select n from hari where status = 'Hadir'), 0),
      'Terlambat', coalesce((select n from hari where status = 'Terlambat'), 0),
      'Izin', coalesce((select n from hari where status = 'Izin'), 0),
      'Sakit', coalesce((select n from hari where status = 'Sakit'), 0),
      'Alpha', coalesce((select n from hari where status = 'Alpha'), 0)),
    'tren', (select jsonb_agg(jsonb_build_object('tanggal', tgl, 'hadir', hadir, 'tidak', tidak) order by tgl) from tren))
$$;

/* ---------------- LOG AKTIVITAS ---------------- */
create or replace function siakad.a_audit_log(d jsonb, s jsonb) returns jsonb
language sql stable set search_path = siakad, extensions, public as $$
  select coalesce(jsonb_agg(jsonb_build_object('waktu', siakad.fmt(l.waktu), 'nama', coalesce(l.nama, '-'),
    'role', coalesce(l.role, ''), 'aksi', l.aksi, 'detail', l.detail) order by l.waktu desc), '[]')
  from (select * from siakad.audit_log
        where (coalesce(d ->> 'q', '') = '' or (coalesce(nama, '') || ' ' || aksi || ' ' || coalesce(detail::text, '')) ilike '%' || (d ->> 'q') || '%')
        order by waktu desc limit 300) l
$$;

/* ---------------- BACKUP & PULIHKAN ---------------- */
create or replace function siakad.a_backup_data(d jsonb, s jsonb) returns jsonb
language sql stable set search_path = siakad, extensions, public as $$
  select jsonb_build_object(
    'aplikasi', 'SIAKAD Mini', 'versi', 2, 'dibuat', siakad.fmt(now()), 'oleh', s ->> 'nama',
    'tables', jsonb_build_object(
      'pengaturan', (select coalesce(jsonb_agg(to_jsonb(t)), '[]') from siakad.pengaturan t where key = any(siakad.setting_keys()) or key = 'logo'),
      'kelas', (select coalesce(jsonb_agg(to_jsonb(t)), '[]') from siakad.kelas t),
      'users', (select coalesce(jsonb_agg(to_jsonb(t)), '[]') from siakad.users t),
      'profil', (select coalesce(jsonb_agg(to_jsonb(t)), '[]') from siakad.profil t),
      'mapel', (select coalesce(jsonb_agg(to_jsonb(t)), '[]') from siakad.mapel t),
      'face_data', (select coalesce(jsonb_agg(to_jsonb(t)), '[]') from siakad.face_data t),
      'kartu', (select coalesce(jsonb_agg(to_jsonb(t)), '[]') from siakad.kartu t),
      'foto', (select coalesce(jsonb_agg(to_jsonb(t)), '[]') from siakad.foto t),
      'libur', (select coalesce(jsonb_agg(to_jsonb(t)), '[]') from siakad.libur t),
      'jadwal', (select coalesce(jsonb_agg(to_jsonb(t)), '[]') from siakad.jadwal t),
      'sesi_absensi', (select coalesce(jsonb_agg(to_jsonb(t)), '[]') from siakad.sesi_absensi t),
      'absensi', (select coalesce(jsonb_agg(to_jsonb(t)), '[]') from siakad.absensi t),
      'bank_soal', (select coalesce(jsonb_agg(to_jsonb(t)), '[]') from siakad.bank_soal t),
      'ujian', (select coalesce(jsonb_agg(to_jsonb(t)), '[]') from siakad.ujian t),
      'sesi_ujian', (select coalesce(jsonb_agg(to_jsonb(t)), '[]') from siakad.sesi_ujian t),
      'log_pelanggaran', (select coalesce(jsonb_agg(to_jsonb(t)), '[]') from siakad.log_pelanggaran t),
      'periode_ujian', (select coalesce(jsonb_agg(to_jsonb(t)), '[]') from siakad.periode_ujian t),
      'peserta_ujian', (select coalesce(jsonb_agg(to_jsonb(t)), '[]') from siakad.peserta_ujian t),
      'hadir_ujian', (select coalesce(jsonb_agg(to_jsonb(t)), '[]') from siakad.hadir_ujian t),
      'berita_acara', (select coalesce(jsonb_agg(to_jsonb(t)), '[]') from siakad.berita_acara t)))
$$;

-- Mengganti SELURUH data dengan isi file backup (juga dipakai untuk migrasi dari Google Sheets).
create or replace function siakad.a_restore_data(d jsonb, s jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare t jsonb := d -> 'backup' -> 'tables'; n jsonb := '{}'; c int; sup boolean := siakad.is_super(s);
begin
  if coalesce(d ->> 'konfirmasi', '') <> 'PULIHKAN' then raise exception 'Ketik PULIHKAN untuk konfirmasi'; end if;
  if t is null or jsonb_typeof(t -> 'users') <> 'array' then raise exception 'File backup tidak valid'; end if;
  -- Admin biasa boleh memulihkan data, tetapi akun admin/super admin tetap seperti sekarang
  -- (akun admin di file backup diabaikan) agar pemulihan tidak dipakai untuk mengubah akun admin.
  drop table if exists _adm_u; drop table if exists _adm_p; drop table if exists _adm_f;
  create temp table _adm_u on commit drop as select * from siakad.users where role = 'admin' and not sup;
  create temp table _adm_p on commit drop as select * from siakad.profil where user_id in (select id from _adm_u);
  create temp table _adm_f on commit drop as select * from siakad.foto where user_id in (select id from _adm_u);
  if sup and not exists (select 1 from jsonb_array_elements(t -> 'users') u where u ->> 'role' = 'admin' and coalesce(u ->> 'password_hash', '') <> '') then
    raise exception 'File backup tidak berisi akun admin. Pemulihan dibatalkan agar Anda tidak terkunci.';
  end if;

  delete from siakad.log_pelanggaran; delete from siakad.sesi_ujian; delete from siakad.ujian;
  delete from siakad.bank_soal; delete from siakad.absensi; delete from siakad.sesi_absensi;
  delete from siakad.face_data; delete from siakad.mapel; delete from siakad.sesi_login;
  delete from siakad.users; delete from siakad.kelas;

  insert into siakad.pengaturan (key, value)
  select r.key, coalesce(r.value, '') from jsonb_populate_recordset(null::siakad.pengaturan, coalesce(t -> 'pengaturan', '[]')) r
  where r.key = any(siakad.setting_keys()) or r.key = 'logo'
  on conflict (key) do update set value = excluded.value;

  delete from siakad.libur; delete from siakad.jadwal; delete from siakad.periode_ujian;
  insert into siakad.libur select * from jsonb_populate_recordset(jsonb_populate_record(null::siakad.libur, '{"keterangan":""}'), coalesce(t -> 'libur', '[]'))
  where tanggal is not null on conflict do nothing;

  insert into siakad.kelas select * from jsonb_populate_recordset(jsonb_populate_record(null::siakad.kelas, '{"mode_absensi":"MAPEL"}'), coalesce(t -> 'kelas', '[]')) where id is not null
  on conflict do nothing;
  get diagnostics c = row_count; n := n || jsonb_build_object('kelas', c);

  insert into siakad.users select * from _adm_u on conflict do nothing;
  insert into siakad.users
  select * from jsonb_populate_recordset(jsonb_populate_record(null::siakad.users,
    '{"status":"AKTIF","wajib_ganti_pw":false,"piket":false,"super_admin":false,"created_at":"2000-01-01T00:00:00Z"}'), coalesce(t -> 'users', '[]'))
  where id is not null and username is not null and password_hash is not null and (sup or role is distinct from 'admin')
  on conflict do nothing;
  get diagnostics c = row_count; n := n || jsonb_build_object('users', c);
  insert into siakad.profil select * from _adm_p on conflict do nothing;
  insert into siakad.foto select * from _adm_f on conflict do nothing;
  -- backup versi lama (belum ada Super Admin): semua admin menjadi Super Admin
  update siakad.users set super_admin = true
  where role = 'admin' and not exists (select 1 from siakad.users where role = 'admin' and super_admin);
  update siakad.users set super_admin = false where role <> 'admin' and super_admin;
  update siakad.kelas set tingkat = siakad.tebak_tingkat(nama_kelas) where tingkat is null;

  insert into siakad.mapel select * from jsonb_populate_recordset(null::siakad.mapel, coalesce(t -> 'mapel', '[]')) where id is not null
  on conflict do nothing;

  insert into siakad.jadwal select * from jsonb_populate_recordset(jsonb_populate_record(null::siakad.jadwal,
    '{"ruang":"","tahun_ajaran":"","semester":"","created_at":"2000-01-01T00:00:00Z"}'), coalesce(t -> 'jadwal', '[]'))
  where id is not null and hari between 1 and 7 and jam_mulai is not null and jam_selesai is not null
  on conflict do nothing;

  insert into siakad.profil
  select r.* from jsonb_populate_recordset(jsonb_populate_record(null::siakad.profil, '{"updated_at":"2000-01-01T00:00:00Z"}'),
    coalesce(t -> 'profil', '[]')) r
  where r.user_id in (select id from siakad.users)
  on conflict do nothing;

  insert into siakad.face_data
  select r.* from jsonb_populate_recordset(jsonb_populate_record(null::siakad.face_data, '{"allow_update":false,"updated_at":"2000-01-01T00:00:00Z"}'),
    coalesce(t -> 'face_data', '[]')) r
  where r.user_id in (select id from siakad.users) and array_length(r.descriptor, 1) = 128
  on conflict do nothing;

  insert into siakad.kartu
  select r.* from jsonb_populate_recordset(jsonb_populate_record(null::siakad.kartu, '{"versi":1,"dibuat":"2000-01-01T00:00:00Z"}'),
    coalesce(t -> 'kartu', '[]')) r
  where r.user_id in (select id from siakad.users) and r.token is not null
  on conflict do nothing;

  insert into siakad.foto
  select r.* from jsonb_populate_recordset(jsonb_populate_record(null::siakad.foto, '{"updated_at":"2000-01-01T00:00:00Z"}'),
    coalesce(t -> 'foto', '[]')) r
  where r.user_id in (select id from siakad.users) and r.data is not null
  on conflict do nothing;

  insert into siakad.sesi_absensi
  select * from jsonb_populate_recordset(jsonb_populate_record(null::siakad.sesi_absensi, '{"metode":"QR","status":"SELESAI","qr_token":"X","jenis":"MAPEL"}'),
    coalesce(t -> 'sesi_absensi', '[]')) where id is not null and mulai is not null and selesai is not null
  on conflict do nothing;
  get diagnostics c = row_count; n := n || jsonb_build_object('sesi_absensi', c);

  insert into siakad.absensi
  select r.* from jsonb_populate_recordset(jsonb_populate_record(null::siakad.absensi, '{"waktu":"2000-01-01T00:00:00Z"}'),
    coalesce(t -> 'absensi', '[]')) r
  where r.id is not null and r.status is not null and r.sesi_id in (select id from siakad.sesi_absensi)
  on conflict do nothing;
  get diagnostics c = row_count; n := n || jsonb_build_object('absensi', c);

  insert into siakad.bank_soal
  select * from jsonb_populate_recordset(jsonb_populate_record(null::siakad.bank_soal,
    '{"tipe":"PG","gambar_url":"","opsi_a":"","opsi_b":"","opsi_c":"","opsi_d":"","opsi_e":"","kunci":"","bobot":1,"created_at":"2000-01-01T00:00:00Z"}'),
    coalesce(t -> 'bank_soal', '[]')) where id is not null and pertanyaan is not null
  on conflict do nothing;
  get diagnostics c = row_count; n := n || jsonb_build_object('bank_soal', c);

  insert into siakad.ujian
  select * from jsonb_populate_recordset(jsonb_populate_record(null::siakad.ujian,
    '{"durasi_menit":60,"jumlah_soal":10,"acak_soal":true,"acak_opsi":true,"maks_pelanggaran":3,"status":"AKTIF","tampilkan_nilai":true,"token_ujian":"TOKEN","created_at":"2000-01-01T00:00:00Z"}'),
    coalesce(t -> 'ujian', '[]')) where id is not null and tanggal_mulai is not null and tanggal_selesai is not null
  on conflict do nothing;
  get diagnostics c = row_count; n := n || jsonb_build_object('ujian', c);

  insert into siakad.sesi_ujian
  select r.* from jsonb_populate_recordset(jsonb_populate_record(null::siakad.sesi_ujian,
    '{"urutan":[],"jawaban":{},"nilai_esai":{},"jumlah_pelanggaran":0,"status":"SELESAI","waktu_mulai":"2000-01-01T00:00:00Z"}'),
    coalesce(t -> 'sesi_ujian', '[]')) r
  where r.id is not null and r.batas_waktu is not null and r.ujian_id in (select id from siakad.ujian)
  on conflict do nothing;
  get diagnostics c = row_count; n := n || jsonb_build_object('sesi_ujian', c);

  insert into siakad.log_pelanggaran
  select r.* from jsonb_populate_recordset(jsonb_populate_record(null::siakad.log_pelanggaran, '{"waktu":"2000-01-01T00:00:00Z"}'),
    coalesce(t -> 'log_pelanggaran', '[]')) r
  where r.id is not null and (r.sesi_ujian_id is null or r.sesi_ujian_id in (select id from siakad.sesi_ujian))
  on conflict do nothing;

  insert into siakad.periode_ujian
  select * from jsonb_populate_recordset(jsonb_populate_record(null::siakad.periode_ujian,
    '{"tahun_ajaran":"","semester":"","created_at":"2000-01-01T00:00:00Z"}'), coalesce(t -> 'periode_ujian', '[]'))
  where id is not null and jenis in ('UTS', 'UAS') and tanggal_mulai is not null and tanggal_selesai is not null
  on conflict do nothing;
  insert into siakad.peserta_ujian
  select r.* from jsonb_populate_recordset(null::siakad.peserta_ujian, coalesce(t -> 'peserta_ujian', '[]')) r
  where r.periode_id in (select id from siakad.periode_ujian) and r.user_id in (select id from siakad.users) and r.urut is not null and r.nomor is not null
  on conflict do nothing;
  insert into siakad.hadir_ujian
  select * from jsonb_populate_recordset(jsonb_populate_record(null::siakad.hadir_ujian, '{"catatan":"","updated_at":"2000-01-01T00:00:00Z"}'),
    coalesce(t -> 'hadir_ujian', '[]'))
  where ujian_id in (select id from siakad.ujian) and user_id in (select id from siakad.users) and keterangan in ('IZIN', 'SAKIT', 'ALPA')
  on conflict do nothing;
  insert into siakad.berita_acara
  select * from jsonb_populate_recordset(jsonb_populate_record(null::siakad.berita_acara,
    '{"pengawas":"","nip_pengawas":"","catatan":"","updated_at":"2000-01-01T00:00:00Z"}'), coalesce(t -> 'berita_acara', '[]'))
  where ujian_id in (select id from siakad.ujian)
  on conflict do nothing;

  return jsonb_build_object('jumlah', n);
end $$;
-- =====================================================================
--  BIODATA PENGGUNA (profil)
--  Hak akses:
--   - Admin : melihat & mengubah seluruh biodata siapa pun
--   - Guru  : melihat biodata siswa (tanpa alamat); mengubah HP & alamat dirinya sendiri
--   - Siswa : melihat biodatanya sendiri; mengubah HP, alamat, nama & HP orang tua/wali
-- =====================================================================

-- Tanggal lahir: terima YYYY-MM-DD, DD/MM/YYYY, DD-MM-YYYY
create or replace function siakad.parse_tgl(v text) returns date
language plpgsql immutable as $$
declare t text := btrim(coalesce(v, ''));
begin
  if t = '' then return null; end if;
  t := ltrim(t, '''');
  if t ~ '^\d{4}-\d{1,2}-\d{1,2}' then return left(t, 10)::date; end if;
  if t ~ '^\d{1,2}[/-]\d{1,2}[/-]\d{4}$' then return to_date(replace(t, '-', '/'), 'DD/MM/YYYY'); end if;
  raise exception 'Tanggal lahir tidak valid: % (gunakan format TTTT-BB-HH)', v;
exception when others then
  raise exception 'Tanggal lahir tidak valid: % (gunakan format TTTT-BB-HH)', v;
end $$;

-- Umur "14 th, 0 bln" dihitung dari tanggal lahir (tidak disimpan karena berubah setiap hari)
create or replace function siakad.umur(tgl date) returns text
language sql stable set search_path = siakad, extensions, public as $$
  select case when tgl is null then '' else
    extract(year from age((now() at time zone siakad.tz())::date, tgl))::int || ' th, ' ||
    extract(month from age((now() at time zone siakad.tz())::date, tgl))::int || ' bln' end
$$;

create or replace function siakad.bersih(v text, maks int default 200) returns text
language sql immutable as $$ select nullif(left(btrim(ltrim(coalesce(v, ''), '''')), maks), '') $$;

create or replace function siakad.bersih_telp(v text) returns text
language sql immutable as $$ select nullif(left(regexp_replace(ltrim(coalesce(v, ''), ''''), '[^0-9+]', '', 'g'), 20), '') $$;

-- Menyimpan hanya kolom yang dikirim. mode 'admin' = semua kolom; 'self' = kolom yang boleh diubah sendiri
create or replace function siakad.upsert_profil(p_user text, d jsonb, mode text) returns void
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare
  semua text[] := array['jenis_kelamin','nisn','nip','tempat_lahir','tanggal_lahir','alamat','no_telepon','nama_wali','telepon_wali'];
  boleh text[] := case when mode = 'admin' then semua else array['alamat','no_telepon','nama_wali','telepon_wali'] end;
  jk text;
begin
  if not exists (select 1 from jsonb_object_keys(d) k where k = any(boleh)) then return; end if;
  if d ? 'jenis_kelamin' and 'jenis_kelamin' = any(boleh) then
    jk := upper(left(btrim(coalesce(d ->> 'jenis_kelamin', '')), 1));
    if jk not in ('', 'L', 'P') then raise exception 'Jenis kelamin harus L atau P'; end if;
  end if;
  insert into siakad.profil (user_id) values (p_user) on conflict (user_id) do nothing;
  update siakad.profil set
    jenis_kelamin = case when d ? 'jenis_kelamin' and 'jenis_kelamin' = any(boleh) then nullif(jk, '') else jenis_kelamin end,
    nisn          = case when d ? 'nisn' and 'nisn' = any(boleh) then siakad.bersih(d ->> 'nisn', 20) else nisn end,
    nip           = case when d ? 'nip' and 'nip' = any(boleh) then siakad.bersih(d ->> 'nip', 30) else nip end,
    tempat_lahir  = case when d ? 'tempat_lahir' and 'tempat_lahir' = any(boleh) then siakad.bersih(d ->> 'tempat_lahir', 100) else tempat_lahir end,
    tanggal_lahir = case when d ? 'tanggal_lahir' and 'tanggal_lahir' = any(boleh) then siakad.parse_tgl(d ->> 'tanggal_lahir') else tanggal_lahir end,
    alamat        = case when d ? 'alamat' and 'alamat' = any(boleh) then siakad.bersih(d ->> 'alamat', 300) else alamat end,
    no_telepon    = case when d ? 'no_telepon' and 'no_telepon' = any(boleh) then siakad.bersih_telp(d ->> 'no_telepon') else no_telepon end,
    nama_wali     = case when d ? 'nama_wali' and 'nama_wali' = any(boleh) then siakad.bersih(d ->> 'nama_wali', 150) else nama_wali end,
    telepon_wali  = case when d ? 'telepon_wali' and 'telepon_wali' = any(boleh) then siakad.bersih_telp(d ->> 'telepon_wali') else telepon_wali end,
    updated_at    = now()
  where user_id = p_user;
end $$;

create or replace function siakad.a_get_profil(d jsonb, s jsonb) returns jsonb
language plpgsql stable set search_path = siakad, extensions, public as $$
declare uid text := coalesce(nullif(d ->> 'user_id', ''), s ->> 'id'); u siakad.users; p siakad.profil; lihat_alamat boolean;
begin
  select * into u from siakad.users where id = uid;
  if not found then raise exception 'Pengguna tidak ditemukan'; end if;
  if uid <> s ->> 'id' then
    if s ->> 'role' = 'siswa' then raise exception 'Anda hanya dapat melihat biodata sendiri'; end if;
    if s ->> 'role' = 'guru' and u.role <> 'siswa' then raise exception 'Guru hanya dapat melihat biodata siswa'; end if;
  end if;
  lihat_alamat := s ->> 'role' = 'admin' or uid = s ->> 'id';
  select * into p from siakad.profil where user_id = uid;
  return jsonb_build_object(
    'user_id', u.id, 'username', u.username, 'nama', u.nama, 'role', u.role, 'status', u.status,
    'kelas', coalesce((select nama_kelas from siakad.kelas where id = u.kelas_id), ''),
    'jenis_kelamin', coalesce(p.jenis_kelamin, ''), 'nisn', coalesce(p.nisn, ''), 'nip', coalesce(p.nip, ''),
    'tempat_lahir', coalesce(p.tempat_lahir, ''), 'tanggal_lahir', coalesce(to_char(p.tanggal_lahir, 'YYYY-MM-DD'), ''),
    'umur', siakad.umur(p.tanggal_lahir),
    'alamat', case when lihat_alamat then coalesce(p.alamat, '') else null end,
    'no_telepon', coalesce(p.no_telepon, ''), 'nama_wali', coalesce(p.nama_wali, ''), 'telepon_wali', coalesce(p.telepon_wali, ''),
    'foto', case when u.role = 'siswa' or uid = s ->> 'id' then siakad.foto_of(u.id) end,
    'boleh_ubah', case when s ->> 'role' = 'admin' then 'semua' when uid = s ->> 'id' then 'sebagian' else 'tidak' end);
end $$;

create or replace function siakad.a_save_profil(d jsonb, s jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare uid text := coalesce(nullif(d ->> 'user_id', ''), s ->> 'id');
begin
  if not exists (select 1 from siakad.users where id = uid) then raise exception 'Pengguna tidak ditemukan'; end if;
  if uid <> s ->> 'id' and s ->> 'role' <> 'admin' then raise exception 'Anda hanya dapat mengubah biodata sendiri'; end if;
  perform siakad.cek_kelola_akun(s, uid);
  perform siakad.upsert_profil(uid, d, case when s ->> 'role' = 'admin' then 'admin' else 'self' end);
  return siakad.a_get_profil(jsonb_build_object('user_id', uid), s);
end $$;
-- =====================================================================
--  ABSENSI: sesi, QR dinamis, wajah, kiosk  ·  WAJAH: registrasi
-- =====================================================================
--  QR dinamis: isi QR = "ABS|<sesiId>|<window>|<signature>"
--  window = floor(ms_sekarang / interval); signature = HMAC-SHA256(sesiId|window, app_secret + qr_token)
--  Server hanya menerima window sekarang atau satu sebelumnya → screenshot cepat kedaluwarsa.

-- Metode sesi: QR · FACE · KEDUANYA (QR/wajah) · KARTU · QR_KARTU · SEMUA
create or replace function siakad.metode_boleh(m text, jenis text) returns boolean
language sql immutable as $$
  select case jenis
    when 'QR'    then m in ('QR', 'KEDUANYA', 'QR_KARTU', 'SEMUA')
    when 'FACE'  then m in ('FACE', 'KEDUANYA', 'SEMUA')
    when 'KARTU' then m in ('KARTU', 'QR_KARTU', 'SEMUA')
    else false end
$$;

-- Absen harian boleh dikelola admin, guru piket, atau wali kelas tersebut
create or replace function siakad.boleh_harian(s jsonb, p_kelas text) returns boolean
language sql stable set search_path = siakad, extensions, public as $$
  select s ->> 'role' = 'admin' or (s ->> 'role' = 'guru' and (
    exists (select 1 from siakad.users where id = s ->> 'id' and piket)
    or exists (select 1 from siakad.kelas where id = p_kelas and wali_kelas_id = s ->> 'id')))
$$;

-- Hak mengelola sebuah sesi: sesi harian → admin/piket/wali; sesi mapel → guru pembuka atau admin
create or replace function siakad.cek_akses_sesi(s jsonb, x siakad.sesi_absensi) returns void
language plpgsql stable set search_path = siakad, extensions, public as $$
begin
  if x.jenis = 'HARIAN' then
    if not siakad.boleh_harian(s, x.kelas_id) then
      raise exception 'Absen harian kelas ini hanya dapat dikelola admin, wali kelas, atau guru piket';
    end if;
  elsif x.jadwal_id is not null and exists (select 1 from siakad.jadwal where id = x.jadwal_id and guru_id = s ->> 'id') then
    return;  -- guru pemilik jadwal tetap bisa mengelola sesi yang dibuka guru pengganti
  else
    perform siakad.can_manage(s, x.guru_id);
  end if;
end $$;

create or replace function siakad.nama_sesi(x siakad.sesi_absensi) returns text
language sql stable set search_path = siakad, extensions, public as $$
  select case when x.jenis = 'HARIAN' then 'Absen Harian' else coalesce((select nama_mapel from siakad.mapel where id = x.mapel_id), '-') end
$$;

create or replace function siakad.sesi_open(x siakad.sesi_absensi) returns boolean
language sql stable as $$ select x.status = 'AKTIF' and now() <= x.selesai $$;

create or replace function siakad.sesi_status(x siakad.sesi_absensi) returns text
language sql stable as $$ select case when x.status = 'AKTIF' and now() > x.selesai then 'BERAKHIR' else x.status end $$;

create or replace function siakad.get_sesi(p_id text) returns siakad.sesi_absensi
language plpgsql stable set search_path = siakad, extensions, public as $$
declare x siakad.sesi_absensi;
begin
  select * into x from siakad.sesi_absensi where id = p_id;
  if not found then raise exception 'Sesi absensi tidak ditemukan'; end if;
  return x;
end $$;

create or replace function siakad.qr_interval_ms() returns bigint
language sql stable set search_path = siakad, extensions, public as $$
  select (greatest(10, siakad.num(siakad.st('qr_interval'), 20)) * 1000)::bigint
$$;

create or replace function siakad.qr_sig(x siakad.sesi_absensi, w bigint) returns text
language sql stable set search_path = siakad, extensions, public as $$
  select left(encode(extensions.hmac(x.id || '|' || w, siakad.st('app_secret') || x.qr_token, 'sha256'), 'hex'), 20)
$$;

create or replace function siakad.status_waktu(x siakad.sesi_absensi) returns text
language sql stable set search_path = siakad, extensions, public as $$
  select case when now() > coalesce(x.jam_acuan, x.mulai) + make_interval(mins => siakad.num(siakad.st('toleransi_terlambat'), 15)::int)
    then 'Terlambat' else 'Hadir' end
$$;

/* ---------------- GURU ---------------- */
create or replace function siakad.a_open_sesi(d jsonb, s jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare
  dur int := least(600, greatest(5, siakad.jnum(d, 'durasi_menit', 60)::int));
  sid text := siakad.gen_id('SA');
  fin timestamptz := now() + make_interval(mins => dur);
  mtd text := case when d ->> 'metode' in ('QR', 'FACE', 'KEDUANYA', 'KARTU', 'QR_KARTU', 'SEMUA') then d ->> 'metode' else 'QR' end;
begin
  if siakad.jtxt(d, 'kelas_id') = '' or siakad.jtxt(d, 'mapel_id') = '' then raise exception 'Kelas dan mapel wajib dipilih'; end if;
  if not exists (select 1 from siakad.kelas where id = d ->> 'kelas_id') then raise exception 'Kelas tidak ditemukan. Muat ulang halaman.'; end if;
  if not exists (select 1 from siakad.mapel where id = d ->> 'mapel_id') then raise exception 'Mata pelajaran tidak ditemukan. Muat ulang halaman.'; end if;
  if (select mode_absensi from siakad.kelas where id = d ->> 'kelas_id') = 'HARIAN' then
    raise exception 'Kelas ini memakai absen harian saja. Ubah mode absensi kelas menjadi "Per mapel" atau "Keduanya" bila perlu absen per mapel.';
  end if;
  -- sesi tidak melewati tengah malam
  if siakad.fmt_d(fin) <> siakad.today() then
    fin := (siakad.today() || ' 23:59:59')::timestamp at time zone siakad.tz();
    if fin < now() + interval '5 minutes' then raise exception 'Sesi tidak bisa dibuka menjelang tengah malam. Coba lagi setelah pukul 00.00.'; end if;
  end if;
  insert into siakad.sesi_absensi (id, kelas_id, mapel_id, guru_id, mulai, selesai, qr_token, metode, status, jenis, tanggal, jam_acuan)
  values (sid, d ->> 'kelas_id', d ->> 'mapel_id', s ->> 'id', now(), fin, siakad.rnd_token(16), mtd, 'AKTIF', 'MAPEL', siakad.today()::date, now());
  return jsonb_build_object('id', sid, 'metode', mtd);
end $$;

-- Menutup sesi & menandai siswa yang belum absen sebagai Alpha
create or replace function siakad.finalize_sesi(p_id text) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare x siakad.sesi_absensi; n int;
begin
  select * into x from siakad.sesi_absensi where id = p_id for update;
  if not found then raise exception 'Sesi absensi tidak ditemukan'; end if;
  if x.status = 'SELESAI' then return jsonb_build_object('alpha', 0); end if;
  insert into siakad.absensi (id, sesi_id, user_id, waktu, metode, status, keterangan)
  select siakad.gen_id('AB'), x.id, u.id, now(), 'SISTEM', 'Alpha', 'Tidak absen sampai sesi ditutup'
  from siakad.siswa_kelas(x.kelas_id) u
  on conflict (sesi_id, user_id) do nothing;
  get diagnostics n = row_count;
  update siakad.sesi_absensi set status = 'SELESAI', selesai = least(selesai, now()) where id = x.id;
  return jsonb_build_object('alpha', n);
end $$;

create or replace function siakad.a_close_sesi(d jsonb, s jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare x siakad.sesi_absensi := siakad.get_sesi(d ->> 'id');
begin
  perform siakad.cek_akses_sesi(s, x);
  return siakad.finalize_sesi(x.id);
end $$;

create or replace function siakad.a_hapus_sesi(d jsonb, s jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare x siakad.sesi_absensi := siakad.get_sesi(d ->> 'id');
begin
  perform siakad.cek_akses_sesi(s, x);
  delete from siakad.sesi_absensi where id = x.id;   -- catatan absensinya ikut terhapus (cascade)
  return 'true'::jsonb;
end $$;

create or replace function siakad.a_get_qr(d jsonb, s jsonb) returns jsonb
language plpgsql stable set search_path = siakad, extensions, public as $$
declare x siakad.sesi_absensi := siakad.get_sesi(d ->> 'id'); iv bigint := siakad.qr_interval_ms(); nowms bigint := siakad.ms(now()); w bigint;
begin
  perform siakad.cek_akses_sesi(s, x);
  if not siakad.sesi_open(x) then raise exception 'Sesi absensi sudah ditutup'; end if;
  w := nowms / iv;
  return jsonb_build_object(
    'payload', 'ABS|' || x.id || '|' || w || '|' || siakad.qr_sig(x, w),
    'interval', iv, 'sisa', iv - (nowms % iv),
    'hadir', (select count(*) from siakad.absensi where sesi_id = x.id),
    'total', siakad.jumlah_siswa(x.kelas_id),
    'kelas', coalesce((select nama_kelas from siakad.kelas where id = x.kelas_id), ''),
    'mapel', siakad.nama_sesi(x), 'jenis', x.jenis,
    'jam', siakad.fmt_hm(x.mulai) || ' – ' || siakad.fmt_hm(x.selesai), 'metode', x.metode);
end $$;

create or replace function siakad.sesi_row_json(x siakad.sesi_absensi) returns jsonb
language sql stable set search_path = siakad, extensions, public as $$
  select jsonb_build_object('id', x.id, 'tanggal', siakad.fmt_d(x.mulai), 'jam_mulai', siakad.fmt_hm(x.mulai),
    'jam_selesai', siakad.fmt_hm(x.selesai), 'metode', x.metode, 'status', siakad.sesi_status(x), 'jenis', x.jenis,
    'kelas', coalesce((select nama_kelas from siakad.kelas where id = x.kelas_id), '-'),
    'mapel', siakad.nama_sesi(x),
    'guru', coalesce((select nama from siakad.users where id = x.guru_id), '-'))
$$;

create or replace function siakad.a_list_sesi(d jsonb, s jsonb) returns jsonb
language sql stable set search_path = siakad, extensions, public as $$
  select coalesce(jsonb_agg(siakad.sesi_row_json(x) || jsonb_build_object(
      'hadir', (select count(*) from siakad.absensi a where a.sesi_id = x.id and a.status in ('Hadir', 'Terlambat')),
      'tercatat', (select count(*) from siakad.absensi a where a.sesi_id = x.id),
      'jumlah_siswa', siakad.jumlah_siswa(x.kelas_id)) order by x.mulai desc), '[]')
  from (select * from siakad.sesi_absensi x
        where (s ->> 'role' = 'admin' or x.guru_id = s ->> 'id' or (x.jenis = 'HARIAN' and siakad.boleh_harian(s, x.kelas_id)))
          and (coalesce(d ->> 'tanggal', '') = '' or siakad.fmt_d(x.mulai) = d ->> 'tanggal')
          and (not siakad.jbool(d, 'aktif') or siakad.sesi_open(x))
        order by x.mulai desc limit 100) x
$$;

create or replace function siakad.a_detail_sesi(d jsonb, s jsonb) returns jsonb
language plpgsql stable set search_path = siakad, extensions, public as $$
declare x siakad.sesi_absensi := siakad.get_sesi(d ->> 'id');
begin
  perform siakad.cek_akses_sesi(s, x);
  return jsonb_build_object('sesi', siakad.sesi_row_json(x),
    'siswa', coalesce((select jsonb_agg(jsonb_build_object('user_id', u.id, 'username', u.username, 'nama', u.nama,
        'status', coalesce(a.status, case when siakad.sesi_open(x) then 'Belum' else 'Alpha' end),
        'waktu', siakad.fmt(a.waktu), 'metode', coalesce(a.metode, ''), 'keterangan', coalesce(a.keterangan, '')) order by u.nama)
      from siakad.siswa_kelas(x.kelas_id) u left join siakad.absensi a on a.sesi_id = x.id and a.user_id = u.id), '[]'));
end $$;

create or replace function siakad.a_set_status_absensi(d jsonb, s jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare x siakad.sesi_absensi := siakad.get_sesi(d ->> 'sesi_id');
begin
  perform siakad.cek_akses_sesi(s, x);
  if coalesce(d ->> 'status', '') not in ('Hadir', 'Terlambat', 'Izin', 'Sakit', 'Alpha') then raise exception 'Status tidak valid'; end if;
  if not exists (select 1 from siakad.users where id = d ->> 'user_id' and role = 'siswa' and kelas_id = x.kelas_id) then
    raise exception 'Siswa tidak terdaftar di kelas sesi ini';
  end if;
  insert into siakad.absensi (id, sesi_id, user_id, waktu, metode, status, keterangan)
  values (siakad.gen_id('AB'), x.id, d ->> 'user_id', now(), 'MANUAL', d ->> 'status',
    coalesce(nullif(d ->> 'keterangan', ''), 'Diubah oleh ' || (s ->> 'nama')))
  on conflict (sesi_id, user_id) do update set status = excluded.status, metode = 'MANUAL', keterangan = excluded.keterangan;
  return 'true'::jsonb;
end $$;

/* ---------------- PENCATATAN ---------------- */
create or replace function siakad.check_geo(d jsonb) returns void
language plpgsql stable set search_path = siakad, extensions, public as $$
declare dist float8;
begin
  if coalesce(siakad.st('geo_aktif'), 'false') <> 'true' then return; end if;
  if coalesce(siakad.st('geo_lat'), '') = '' or coalesce(siakad.st('geo_lng'), '') = '' then raise exception 'Lokasi sekolah belum diatur oleh admin'; end if;
  if siakad.jtxt(d, 'lat') = '' or siakad.jtxt(d, 'lng') = '' then raise exception 'Lokasi tidak terdeteksi. Aktifkan GPS dan izinkan akses lokasi.'; end if;
  dist := siakad.haversine(siakad.jnum(d, 'lat')::float8, siakad.jnum(d, 'lng')::float8, siakad.num(siakad.st('geo_lat'))::float8, siakad.num(siakad.st('geo_lng'))::float8);
  if dist > siakad.num(siakad.st('geo_radius'), 200) then
    raise exception 'Anda berada di luar area sekolah (±% m dari titik sekolah).', round(dist::numeric);
  end if;
end $$;

-- Mencatat absen siswa (anti dobel lewat UNIQUE(sesi_id,user_id))
create or replace function siakad.record_absensi(x siakad.sesi_absensi, p_user text, p_metode text, d jsonb) returns siakad.absensi
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare r siakad.absensi;
begin
  insert into siakad.absensi (id, sesi_id, user_id, waktu, metode, status, lokasi_lat, lokasi_lng, device_info)
  values (siakad.gen_id('AB'), x.id, p_user, now(), p_metode, siakad.status_waktu(x),
    nullif(siakad.jtxt(d, 'lat'), '')::float8, nullif(siakad.jtxt(d, 'lng'), '')::float8, left(siakad.jtxt(d, 'device'), 150))
  on conflict (sesi_id, user_id) do nothing
  returning * into r;
  if r.id is null then
    select * into r from siakad.absensi where sesi_id = x.id and user_id = p_user;
    raise exception 'Anda sudah tercatat absen pada sesi ini (%, %).', r.status, siakad.fmt_hm(r.waktu);
  end if;
  return r;
end $$;

create or replace function siakad.record_self(x siakad.sesi_absensi, s jsonb, p_metode text, d jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare r siakad.absensi;
begin
  if not siakad.sesi_open(x) then raise exception 'Sesi absensi sudah ditutup'; end if;
  if x.kelas_id <> s ->> 'kelas_id' then raise exception 'Anda tidak terdaftar di kelas untuk sesi ini'; end if;
  perform siakad.check_geo(d);
  r := siakad.record_absensi(x, s ->> 'id', p_metode, d);
  return jsonb_build_object('status', r.status, 'waktu', siakad.fmt(r.waktu), 'metode', p_metode, 'mapel', siakad.nama_sesi(x));
end $$;

/* ---------------- SISWA ---------------- */
create or replace function siakad.a_sesi_aktif_siswa(d jsonb, s jsonb) returns jsonb
language sql stable set search_path = siakad, extensions, public as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x.id, 'jenis', x.jenis,
      'mapel', siakad.nama_sesi(x),
      'guru', coalesce((select nama from siakad.users where id = x.guru_id), '-'),
      'metode', x.metode, 'jam_mulai', siakad.fmt_hm(x.mulai), 'jam_selesai', siakad.fmt_hm(x.selesai),
      'sudah', a.id is not null, 'status', coalesce(a.status, ''), 'waktu', siakad.fmt(a.waktu)) order by x.mulai), '[]')
  from siakad.sesi_absensi x
  left join siakad.absensi a on a.sesi_id = x.id and a.user_id = s ->> 'id'
  where x.kelas_id = s ->> 'kelas_id' and x.status = 'AKTIF' and x.selesai >= now()
$$;

create or replace function siakad.a_scan_qr(d jsonb, s jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare p text[] := string_to_array(coalesce(d ->> 'payload', ''), '|'); x siakad.sesi_absensi; iv bigint; cur bigint; w bigint;
begin
  if coalesce(array_length(p, 1), 0) <> 4 or p[1] <> 'ABS' then
    raise exception 'QR Code tidak dikenali. Pastikan memindai QR absensi dari guru.';
  end if;
  x := siakad.get_sesi(p[2]);
  if not siakad.metode_boleh(x.metode, 'QR') then raise exception 'Sesi ini tidak menerima absen scan QR dari HP'; end if;
  iv := siakad.qr_interval_ms(); cur := siakad.ms(now()) / iv;
  begin w := p[3]::bigint; exception when others then raise exception 'QR Code tidak valid'; end;
  if w <> cur and w <> cur - 1 then raise exception 'QR Code sudah kedaluwarsa. Pindai QR terbaru di layar guru.'; end if;
  if siakad.qr_sig(x, w) <> p[4] then raise exception 'QR Code tidak valid'; end if;
  return siakad.record_self(x, s, 'QR', d);
end $$;

create or replace function siakad.a_absen_wajah(d jsonb, s jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare x siakad.sesi_absensi := siakad.get_sesi(d ->> 'sesi_id'); q double precision[]; ref double precision[]; dist float8; r jsonb;
begin
  if not siakad.metode_boleh(x.metode, 'FACE') then raise exception 'Sesi ini tidak menerima absensi wajah'; end if;
  if not siakad.jbool(d, 'liveness') then raise exception 'Verifikasi keaktifan wajah (kedip) belum berhasil'; end if;
  q := siakad.desc_from_json(d -> 'descriptor');
  select descriptor into ref from siakad.face_data where user_id = s ->> 'id';
  if ref is null then raise exception 'Wajah Anda belum terdaftar. Buka menu "Wajah" untuk registrasi terlebih dahulu.'; end if;
  dist := siakad.euclid(q, ref);
  if dist > siakad.num(siakad.st('face_threshold'), 0.5) then
    raise exception 'Wajah tidak cocok dengan data terdaftar (jarak %). Coba lagi di tempat yang lebih terang.', round(dist::numeric, 2);
  end if;
  r := siakad.record_self(x, s, 'FACE', d);
  return r || jsonb_build_object('skor', round(dist::numeric, 2));
end $$;

-- Mode kiosk: satu perangkat memindai banyak siswa (pencocokan 1:N dalam satu kelas)
create or replace function siakad.a_kiosk_wajah(d jsonb, s jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare x siakad.sesi_absensi := siakad.get_sesi(d ->> 'sesi_id'); q double precision[]; best record; a siakad.absensi;
begin
  perform siakad.cek_akses_sesi(s, x);
  if not siakad.sesi_open(x) then raise exception 'Sesi absensi sudah ditutup'; end if;
  if not siakad.metode_boleh(x.metode, 'FACE') then raise exception 'Sesi ini tidak menerima absensi wajah'; end if;
  q := siakad.desc_from_json(d -> 'descriptor');
  select u.id, u.nama, siakad.euclid(q, f.descriptor) dist into best
  from siakad.siswa_kelas(x.kelas_id) u join siakad.face_data f on f.user_id = u.id
  order by 3 limit 1;
  if best.id is null or best.dist > siakad.num(siakad.st('face_threshold'), 0.5) then
    raise exception 'Wajah tidak dikenali di kelas ini';
  end if;
  select * into a from siakad.absensi where sesi_id = x.id and user_id = best.id;
  if found then
    return jsonb_build_object('nama', best.nama, 'status', a.status, 'sudah', true, 'skor', round(best.dist::numeric, 2));
  end if;
  a := siakad.record_absensi(x, best.id, 'FACE-KIOSK', jsonb_build_object('device', 'kiosk:' || (s ->> 'nama')));
  return jsonb_build_object('nama', best.nama, 'status', a.status, 'sudah', false, 'skor', round(best.dist::numeric, 2));
end $$;

/* =====================================================================
 *  WAJAH (siswa)
 * ===================================================================== */
create or replace function siakad.a_face_status(d jsonb, s jsonb) returns jsonb
language sql stable set search_path = siakad, extensions, public as $$
  select jsonb_build_object('terdaftar', f.user_id is not null, 'boleh_ulang', f.user_id is null or f.allow_update,
    'updated_at', siakad.fmt(f.updated_at))
  from (select 1) one left join siakad.face_data f on f.user_id = s ->> 'id'
$$;

create or replace function siakad.a_register_face(d jsonb, s jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare
  arr jsonb := d -> 'descriptors'; n int; mean double precision[] := array_fill(0::float8, array[128]);
  smp double precision[]; samples double precision[][] := '{}'; i int; j int; ex siakad.face_data; th float8;
begin
  if jsonb_typeof(arr) <> 'array' or jsonb_array_length(arr) < 3 then raise exception 'Minimal 3 sampel wajah diperlukan'; end if;
  n := least(jsonb_array_length(arr), 10);
  for i in 0 .. n - 1 loop
    smp := siakad.desc_from_json(arr -> i);
    for j in 1 .. 128 loop mean[j] := mean[j] + smp[j] / n; end loop;
  end loop;
  -- semua sampel harus konsisten (wajah yang sama)
  for i in 0 .. n - 1 loop
    if siakad.euclid(siakad.desc_from_json(arr -> i), mean) >= 0.45 then
      raise exception 'Sampel wajah tidak konsisten. Pastikan hanya wajah Anda yang terlihat, lalu ulangi.';
    end if;
  end loop;
  -- cegah satu wajah didaftarkan di akun lain (titip absen)
  th := least(0.4, siakad.num(siakad.st('face_threshold'), 0.5));
  if exists (select 1 from siakad.face_data f where f.user_id <> s ->> 'id' and siakad.euclid(mean, f.descriptor) < th) then
    raise exception 'Wajah ini sangat mirip dengan wajah yang sudah terdaftar di akun lain. Hubungi admin.';
  end if;
  select * into ex from siakad.face_data where user_id = s ->> 'id' for update;
  if found then
    if not ex.allow_update then raise exception 'Wajah sudah terdaftar. Hubungi admin untuk registrasi ulang.'; end if;
    update siakad.face_data set descriptor = mean, allow_update = false, updated_at = now() where user_id = s ->> 'id';
  else
    insert into siakad.face_data (user_id, descriptor, allow_update, updated_at) values (s ->> 'id', mean, false, now());
  end if;
  return 'true'::jsonb;
end $$;
-- =====================================================================
--  KARTU QR SISWA (statis) — untuk siswa yang tidak membawa/memiliki HP
--  - Isi QR berupa kode acak (bukan NIS) → tidak bisa dipalsukan dari NISN.
--  - Hanya akun guru/admin yang bisa memindai (siswa tidak bisa absen sendiri dari rumah).
--  - Kartu hilang → admin "ganti kartu": kartu lama otomatis tidak berlaku.
-- =====================================================================

create or replace function siakad.kartu_token(p_user text) returns text
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare t text;
begin
  select token into t from siakad.kartu where user_id = p_user;
  if t is null then
    t := siakad.rnd_token(20);
    insert into siakad.kartu (user_id, token) values (p_user, t)
    on conflict (user_id) do nothing;
    select token into t from siakad.kartu where user_id = p_user;
  end if;
  return t;
end $$;

-- Data kartu untuk dicetak: per kelas (kelas_id) atau per siswa (user_ids)
create or replace function siakad.a_kartu_siswa(d jsonb, s jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare ids text[];
begin
  if jsonb_typeof(d -> 'user_ids') = 'array' then
    select array_agg(value) into ids from jsonb_array_elements_text(d -> 'user_ids');
  elsif siakad.jtxt(d, 'kelas_id') <> '' then
    select array_agg(id) into ids from siakad.siswa_kelas(d ->> 'kelas_id');
  else
    raise exception 'Pilih kelas atau siswa';
  end if;
  return jsonb_build_object(
    'sekolah', siakad.st('nama_sekolah'), 'tahun_ajaran', siakad.st('tahun_ajaran'),
    'kartu', coalesce((select jsonb_agg(jsonb_build_object(
        'user_id', u.id, 'nama', u.nama, 'username', u.username, 'nisn', coalesce(nullif(p.nisn, ''), u.username),
        'kelas', coalesce(k.nama_kelas, ''), 'jk', coalesce(p.jenis_kelamin, ''),
        'tempat_lahir', coalesce(p.tempat_lahir, ''), 'tanggal_lahir', coalesce(to_char(p.tanggal_lahir, 'DD-MM-YYYY'), ''),
        'foto', siakad.foto_of(u.id),
        'qr', 'SKC|' || siakad.kartu_token(u.id), 'versi', coalesce(kt.versi, 1)) order by k.nama_kelas, u.nama)
      from siakad.users u
      left join siakad.kelas k on k.id = u.kelas_id
      left join siakad.profil p on p.user_id = u.id
      left join siakad.kartu kt on kt.user_id = u.id
      where u.id = any(ids) and u.role = 'siswa'), '[]'));
end $$;

-- Kartu hilang/dipinjamkan: buat kode baru, kartu lama tidak berlaku lagi
create or replace function siakad.a_ganti_kartu(d jsonb, s jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare u siakad.users;
begin
  select * into u from siakad.users where id = d ->> 'user_id' and role = 'siswa';
  if not found then raise exception 'Siswa tidak ditemukan'; end if;
  insert into siakad.kartu (user_id, token, versi, dibuat) values (u.id, siakad.rnd_token(20), 1, now())
  on conflict (user_id) do update set token = excluded.token, versi = siakad.kartu.versi + 1, dibuat = now();
  return siakad.a_kartu_siswa(jsonb_build_object('user_ids', jsonb_build_array(u.id)), s);
end $$;

-- Kartu → siswa (galat bila kosong / tidak dikenal / nonaktif)
create or replace function siakad.siswa_dari_kartu(raw text) returns siakad.users
language plpgsql stable set search_path = siakad, extensions, public as $$
declare tok text; u siakad.users;
begin
  raw := btrim(coalesce(raw, ''));
  tok := upper(case when raw ilike 'SKC|%' then substr(raw, 5) else raw end);
  if tok = '' then raise exception 'Kode kartu kosong'; end if;
  select us.* into u from siakad.kartu kt join siakad.users us on us.id = kt.user_id where kt.token = tok;
  if not found then raise exception 'Kartu tidak dikenal atau sudah diblokir (kartu lama). Minta admin mencetak ulang.'; end if;
  if u.status = 'NONAKTIF' then raise exception 'Kartu milik % — siswa berstatus nonaktif', u.nama; end if;
  return u;
end $$;

-- Mencatat kehadiran dari kartu pada sesi x (sesi sudah dicek terbuka & boleh kartu)
create or replace function siakad.catat_kartu(x siakad.sesi_absensi, u siakad.users, s jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare a siakad.absensi; kn text;
begin
  if coalesce(u.kelas_id, '') <> x.kelas_id then
    select nama_kelas into kn from siakad.kelas where id = u.kelas_id;
    raise exception 'Kartu milik % (kelas %) — bukan kelas pada sesi ini', u.nama, coalesce(kn, '-');
  end if;
  kn := coalesce((select nama_kelas from siakad.kelas where id = x.kelas_id), '');
  select * into a from siakad.absensi where sesi_id = x.id and user_id = u.id;
  if found then
    return jsonb_build_object('nama', u.nama, 'username', u.username, 'kelas', kn, 'status', a.status, 'waktu', siakad.fmt(a.waktu), 'sudah', true, 'foto', siakad.foto_of(u.id));
  end if;
  a := siakad.record_absensi(x, u.id, 'KARTU', jsonb_build_object('device', 'kartu:' || (s ->> 'nama')));
  return jsonb_build_object('nama', u.nama, 'username', u.username, 'kelas', kn, 'status', a.status, 'waktu', siakad.fmt(a.waktu), 'sudah', false, 'foto', siakad.foto_of(u.id),
    'hadir', (select count(*) from siakad.absensi where sesi_id = x.id), 'total', siakad.jumlah_siswa(x.kelas_id));
end $$;

-- Guru/petugas memindai kartu siswa pada sesi absensi yang sedang dibuka
create or replace function siakad.a_scan_kartu(d jsonb, s jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare x siakad.sesi_absensi := siakad.get_sesi(d ->> 'sesi_id');
begin
  perform siakad.cek_akses_sesi(s, x);
  if not siakad.sesi_open(x) then raise exception 'Sesi absensi sudah ditutup'; end if;
  if not siakad.metode_boleh(x.metode, 'KARTU') then raise exception 'Sesi ini tidak menerima absen dengan kartu. Buka sesi dengan metode yang memuat "Kartu".'; end if;
  return siakad.catat_kartu(x, siakad.siswa_dari_kartu(d ->> 'kode'), s);
end $$;

-- Scan gerbang (piket): kartu menentukan kelasnya, dicatat ke absen harian kelas tersebut hari ini
create or replace function siakad.a_scan_kartu_harian(d jsonb, s jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare u siakad.users := siakad.siswa_dari_kartu(d ->> 'kode'); x siakad.sesi_absensi; kn text;
begin
  kn := coalesce((select nama_kelas from siakad.kelas where id = u.kelas_id), '-');
  select * into x from siakad.sesi_absensi where kelas_id = u.kelas_id and jenis = 'HARIAN' and tanggal = siakad.today()::date;
  if not found then
    if (select mode_absensi from siakad.kelas where id = u.kelas_id) = 'MAPEL' then
      raise exception '% (%) — kelas % memakai absen per mapel, bukan absen harian', u.nama, kn, kn;
    end if;
    raise exception '% (%) — absen harian kelas % belum dibuka hari ini', u.nama, kn, kn;
  end if;
  perform siakad.cek_akses_sesi(s, x);
  if not siakad.sesi_open(x) then raise exception '% (%) — absen harian kelas ini sudah ditutup', u.nama, kn; end if;
  if not siakad.metode_boleh(x.metode, 'KARTU') then raise exception 'Absen harian kelas % tidak menerima kartu (metode: %)', kn, x.metode; end if;
  return siakad.catat_kartu(x, u, s);
end $$;
-- =====================================================================
--  FOTO PROFIL SISWA (untuk kartu pelajar, layar scan kartu, dan biodata)
--  - Hanya admin yang mengunggah/menghapus.
--  - Dilihat oleh admin, guru (siswa), dan siswa yang bersangkutan — tidak ada tautan publik.
-- =====================================================================

create or replace function siakad.cek_foto(v text) returns text
language plpgsql immutable as $$
begin
  if v !~ '^data:image/(jpeg|png|webp);base64,[A-Za-z0-9+/=]+$' then raise exception 'Format foto tidak valid (gunakan JPG/PNG)'; end if;
  if length(v) > 300000 then raise exception 'Ukuran foto terlalu besar (maks ±200 KB setelah diperkecil)'; end if;
  return v;
end $$;

create or replace function siakad.foto_of(p_user text) returns text
language sql stable set search_path = siakad, extensions, public as $$
  select data from siakad.foto where user_id = p_user
$$;

-- Satu foto: {user_id, foto} — foto kosong = hapus
create or replace function siakad.a_save_foto(d jsonb, s jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare uid text := siakad.jtxt(d, 'user_id'); v text := btrim(coalesce(d ->> 'foto', ''));
begin
  if not exists (select 1 from siakad.users where id = uid) then raise exception 'Pengguna tidak ditemukan'; end if;
  perform siakad.cek_kelola_akun(s, uid);
  if v = '' then
    delete from siakad.foto where user_id = uid;
    return jsonb_build_object('ada', false);
  end if;
  insert into siakad.foto (user_id, data, updated_at) values (uid, siakad.cek_foto(v), now())
  on conflict (user_id) do update set data = excluded.data, updated_at = now();
  return jsonb_build_object('ada', true);
end $$;

-- Banyak foto sekaligus: items [{kunci: NIS atau NISN (nama file), foto}] — dikirim bertahap dari browser
create or replace function siakad.a_import_foto(d jsonb, s jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare it jsonb; k text; uid text; nm text; ok jsonb := '[]'; gagal jsonb := '[]';
begin
  if jsonb_typeof(d -> 'items') <> 'array' then raise exception 'Tidak ada foto'; end if;
  if jsonb_array_length(d -> 'items') > 30 then raise exception 'Maksimal 30 foto per kiriman'; end if;
  for it in select value from jsonb_array_elements(d -> 'items') loop
    k := siakad.jtxt(it, 'kunci'); uid := null;
    select u.id, u.nama into uid, nm from siakad.users u left join siakad.profil p on p.user_id = u.id
    where u.role = 'siswa' and k <> '' and (lower(u.username) = lower(k) or p.nisn = k)
    order by (lower(u.username) = lower(k)) desc limit 1;
    if uid is null then gagal := gagal || jsonb_build_object('kunci', k, 'alasan', 'NIS/NISN tidak ditemukan'); continue; end if;
    begin
      insert into siakad.foto (user_id, data, updated_at) values (uid, siakad.cek_foto(coalesce(it ->> 'foto', '')), now())
      on conflict (user_id) do update set data = excluded.data, updated_at = now();
      ok := ok || jsonb_build_object('kunci', k, 'nama', nm);
    exception when others then
      gagal := gagal || jsonb_build_object('kunci', k, 'alasan', sqlerrm);
    end;
  end loop;
  return jsonb_build_object('berhasil', ok, 'gagal', gagal);
end $$;
-- =====================================================================
--  ABSEN HARIAN (sekali sehari per kelas) · MODE ABSENSI KELAS · HARI LIBUR
--  - Dibuka oleh admin, guru piket (semua kelas), atau wali kelas (kelasnya sendiri).
--  - Terlambat dihitung dari JAM MASUK sekolah (bukan saat sesi dibuka).
--  - Ditutup otomatis pada batas absen harian; yang belum absen tercatat Alpha.
-- =====================================================================

create or replace function siakad.jam_lokal(hhmm text, tgl date) returns timestamptz
language sql stable set search_path = siakad, extensions, public as $$
  select ((tgl::text || ' ' || hhmm)::timestamp) at time zone siakad.tz()
$$;

-- null = hari sekolah biasa; selain itu berisi alasan (libur / bukan hari sekolah)
create or replace function siakad.alasan_libur(tgl date) returns text
language sql stable set search_path = siakad, extensions, public as $$
  select case
    when exists (select 1 from siakad.libur where tanggal = tgl)
      then 'Hari libur: ' || coalesce(nullif((select keterangan from siakad.libur where tanggal = tgl), ''), 'tanpa keterangan')
    when not (extract(isodow from tgl)::int::text = any (string_to_array(coalesce(nullif(siakad.st('hari_sekolah'), ''), '1,2,3,4,5,6'), ',')))
      then 'Hari ini bukan hari sekolah (lihat Pengaturan → Absen Harian)'
  end
$$;

create or replace function siakad.a_buka_harian(d jsonb, s jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare
  tgl date := siakad.today()::date; alasan text := siakad.alasan_libur(siakad.today()::date);
  jm text := coalesce(nullif(siakad.st('jam_masuk'), ''), '07:15');
  jt text := coalesce(nullif(siakad.st('jam_tutup_harian'), ''), '10:00');
  mtd text := case when d ->> 'metode' in ('QR', 'FACE', 'KEDUANYA', 'KARTU', 'QR_KARTU', 'SEMUA') then d ->> 'metode'
                   else coalesce(nullif(siakad.st('metode_harian'), ''), 'QR_KARTU') end;
  ids text[]; k siakad.kelas; sid text; dibuka jsonb := '[]'; lewat jsonb := '[]';
begin
  if alasan is not null then raise exception '%', alasan; end if;
  if now() >= siakad.jam_lokal(jt, tgl) then raise exception 'Batas absen harian hari ini (pukul %) sudah lewat', jt; end if;
  if siakad.jbool(d, 'semua') then
    if not (s ->> 'role' = 'admin' or exists (select 1 from siakad.users where id = s ->> 'id' and piket)) then
      raise exception 'Membuka semua kelas hanya untuk admin atau guru piket';
    end if;
    select array_agg(id) into ids from siakad.kelas where mode_absensi in ('HARIAN', 'KEDUANYA');
  elsif jsonb_typeof(d -> 'kelas_ids') = 'array' then
    select array_agg(value) into ids from jsonb_array_elements_text(d -> 'kelas_ids');
  elsif siakad.jtxt(d, 'kelas_id') <> '' then
    ids := array[d ->> 'kelas_id'];
  end if;
  if ids is null then raise exception 'Tidak ada kelas yang memakai absen harian. Atur mode absensi kelas terlebih dahulu.'; end if;
  for k in select * from siakad.kelas where id = any (ids) order by nama_kelas loop
    if not siakad.boleh_harian(s, k.id) then lewat := lewat || jsonb_build_object('kelas', k.nama_kelas, 'alasan', 'bukan kelas perwalian Anda'); continue; end if;
    if k.mode_absensi = 'MAPEL' then lewat := lewat || jsonb_build_object('kelas', k.nama_kelas, 'alasan', 'mode kelas: per mapel'); continue; end if;
    sid := null;
    insert into siakad.sesi_absensi (id, kelas_id, mapel_id, guru_id, mulai, selesai, qr_token, metode, status, jenis, tanggal, jam_acuan)
    values (siakad.gen_id('SA'), k.id, null, s ->> 'id', now(), siakad.jam_lokal(jt, tgl), siakad.rnd_token(16), mtd, 'AKTIF', 'HARIAN', tgl, siakad.jam_lokal(jm, tgl))
    on conflict (kelas_id, tanggal) where jenis = 'HARIAN' do nothing
    returning id into sid;
    if sid is null then lewat := lewat || jsonb_build_object('kelas', k.nama_kelas, 'alasan', 'sudah dibuka hari ini');
    else dibuka := dibuka || jsonb_build_object('kelas', k.nama_kelas, 'id', sid); end if;
  end loop;
  return jsonb_build_object('dibuka', dibuka, 'dilewati', lewat, 'metode', mtd);
end $$;

-- Ringkasan absen harian hari ini untuk kelas yang boleh dikelola pengguna
create or replace function siakad.a_harian_hari_ini(d jsonb, s jsonb) returns jsonb
language plpgsql stable set search_path = siakad, extensions, public as $$
declare tgl date := siakad.today()::date; semua boolean;
begin
  semua := s ->> 'role' = 'admin' or exists (select 1 from siakad.users where id = s ->> 'id' and piket);
  return jsonb_build_object(
    'tanggal', tgl::text, 'libur', siakad.alasan_libur(tgl),
    'jam_masuk', coalesce(nullif(siakad.st('jam_masuk'), ''), '07:15'), 'jam_tutup', coalesce(nullif(siakad.st('jam_tutup_harian'), ''), '10:00'),
    'toleransi', siakad.num(siakad.st('toleransi_terlambat'), 15), 'metode_default', coalesce(nullif(siakad.st('metode_harian'), ''), 'QR_KARTU'),
    'boleh_semua', semua,
    'kelas', coalesce((select jsonb_agg(jsonb_build_object(
        'id', k.id, 'nama_kelas', k.nama_kelas, 'mode', k.mode_absensi, 'wali', coalesce(g.nama, ''),
        'boleh_mode', s ->> 'role' = 'admin' or k.wali_kelas_id = s ->> 'id',
        'total', siakad.jumlah_siswa(k.id),
        'sesi', (select jsonb_build_object('id', x.id, 'status', siakad.sesi_status(x), 'metode', x.metode,
                   'hadir', (select count(*) from siakad.absensi a where a.sesi_id = x.id and a.status in ('Hadir', 'Terlambat')),
                   'terlambat', (select count(*) from siakad.absensi a where a.sesi_id = x.id and a.status = 'Terlambat'),
                   'tercatat', (select count(*) from siakad.absensi a where a.sesi_id = x.id))
                 from siakad.sesi_absensi x where x.kelas_id = k.id and x.jenis = 'HARIAN' and x.tanggal = tgl))
      order by k.nama_kelas)
      from siakad.kelas k left join siakad.users g on g.id = k.wali_kelas_id
      where semua or k.wali_kelas_id = s ->> 'id'), '[]'));
end $$;

-- Mode absensi kelas: admin atau wali kelas tersebut
create or replace function siakad.a_set_mode_kelas(d jsonb, s jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare k siakad.kelas;
begin
  if coalesce(d ->> 'mode', '') not in ('HARIAN', 'MAPEL', 'KEDUANYA') then raise exception 'Mode absensi tidak valid'; end if;
  select * into k from siakad.kelas where id = d ->> 'kelas_id';
  if not found then raise exception 'Kelas tidak ditemukan'; end if;
  if s ->> 'role' <> 'admin' and coalesce(k.wali_kelas_id, '') <> s ->> 'id' then raise exception 'Hanya admin atau wali kelas ini yang dapat mengubah mode absensi'; end if;
  update siakad.kelas set mode_absensi = d ->> 'mode' where id = k.id;
  return jsonb_build_object('kelas', k.nama_kelas, 'mode', d ->> 'mode');
end $$;

/* ---------------- HARI LIBUR ---------------- */
create or replace function siakad.a_list_libur(d jsonb, s jsonb) returns jsonb
language sql stable set search_path = siakad, extensions, public as $$
  select coalesce(jsonb_agg(jsonb_build_object('tanggal', tanggal::text, 'keterangan', keterangan) order by tanggal), '[]')
  from siakad.libur where tanggal >= siakad.today()::date - 120
$$;

-- {tanggal, sampai (opsional, untuk libur beberapa hari), keterangan}
create or replace function siakad.a_save_libur(d jsonb, s jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare t1 date; t2 date; n int;
begin
  begin t1 := (d ->> 'tanggal')::date; t2 := coalesce(nullif(d ->> 'sampai', '')::date, t1);
  exception when others then raise exception 'Tanggal tidak valid'; end;
  if t1 is null then raise exception 'Tanggal wajib diisi'; end if;
  if t2 < t1 then raise exception 'Tanggal akhir harus sama atau setelah tanggal mulai'; end if;
  if t2 - t1 > 62 then raise exception 'Rentang libur maksimal 2 bulan sekali simpan'; end if;
  insert into siakad.libur (tanggal, keterangan)
  select g::date, left(siakad.jtxt(d, 'keterangan'), 100) from generate_series(t1, t2, interval '1 day') g
  on conflict (tanggal) do update set keterangan = excluded.keterangan;
  get diagnostics n = row_count;
  return jsonb_build_object('jumlah', n);
end $$;

create or replace function siakad.a_hapus_libur(d jsonb, s jsonb) returns jsonb
language sql volatile set search_path = siakad, extensions, public as $$
  delete from siakad.libur where tanggal = (d ->> 'tanggal')::date;
  select 'true'::jsonb;
$$;
-- =====================================================================
--  JADWAL PELAJARAN (per semester) · "Jadwal Hari Ini" · Mulai sesi dari jadwal
--  - Admin mengisi/mengimpor jadwal sekali per semester.
--  - Guru cukup menekan "Mulai": kelas, mapel, durasi otomatis; terlambat dihitung dari jam di jadwal.
--  - Guru pengganti boleh memulai jam pelajaran guru lain (tercatat sebagai pembuka sesi).
-- =====================================================================

create or replace function siakad.ta_aktif() returns text language sql stable set search_path = siakad, extensions, public as $$ select coalesce(siakad.st('tahun_ajaran'), '') $$;
create or replace function siakad.sem_aktif() returns text language sql stable set search_path = siakad, extensions, public as $$ select coalesce(siakad.st('semester'), '') $$;

-- '7.00' / '7:00' / '07:00:00' → '07:00'
create or replace function siakad.norm_jam(v text) returns text
language plpgsql immutable as $$
declare m text[];
begin
  m := regexp_match(btrim(coalesce(v, '')), '^(\d{1,2})[:.](\d{2})');
  if m is null or m[1]::int > 23 or m[2]::int > 59 then raise exception 'Jam tidak valid: "%" (gunakan JJ:MM, mis. 07:30)', v; end if;
  return lpad(m[1], 2, '0') || ':' || m[2];
end $$;

-- 'Senin' / 'senin' / '1' → 1 … 'Minggu' → 7
create or replace function siakad.norm_hari(v text) returns smallint
language plpgsql immutable as $$
declare t text := lower(regexp_replace(btrim(coalesce(v, '')), '[^a-zA-Z0-9]', '', 'g'));
begin
  return case
    when t in ('1', 'senin', 'sen', 'mon', 'monday') then 1 when t in ('2', 'selasa', 'sel', 'tue', 'tuesday') then 2
    when t in ('3', 'rabu', 'rab', 'wed', 'wednesday') then 3 when t in ('4', 'kamis', 'kam', 'thu', 'thursday') then 4
    when t in ('5', 'jumat', 'jum', 'fri', 'friday') then 5 when t in ('6', 'sabtu', 'sab', 'sat', 'saturday') then 6
    when t in ('7', 'minggu', 'ahad', 'min', 'sun', 'sunday') then 7 end;
end $$;

create or replace function siakad.nama_hari(h int) returns text language sql immutable as $$
  select (array['Senin','Selasa','Rabu','Kamis','Jumat','Sabtu','Minggu'])[h]
$$;

create or replace function siakad.jadwal_json(j siakad.jadwal) returns jsonb
language sql stable set search_path = siakad, extensions, public as $$
  select jsonb_build_object('id', j.id, 'kelas_id', j.kelas_id, 'mapel_id', j.mapel_id, 'guru_id', coalesce(j.guru_id, ''),
    'hari', j.hari, 'nama_hari', siakad.nama_hari(j.hari), 'jam_mulai', j.jam_mulai, 'jam_selesai', j.jam_selesai, 'ruang', j.ruang,
    'kelas', coalesce((select nama_kelas from siakad.kelas where id = j.kelas_id), '-'),
    'mapel', coalesce((select nama_mapel from siakad.mapel where id = j.mapel_id), '-'),
    'guru', coalesce((select nama from siakad.users where id = j.guru_id), '-'))
$$;

-- Validasi + simpan satu baris jadwal. Bentrok kelas atau bentrok guru → galat.
create or replace function siakad.simpan_jadwal(p_id text, k text, m text, g text, h smallint, jm text, js text, ru text) returns text
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare ta text := siakad.ta_aktif(); sm text := siakad.sem_aktif(); b siakad.jadwal; jid text := coalesce(nullif(p_id, ''), siakad.gen_id('J'));
begin
  if h is null then raise exception 'Hari tidak valid (Senin–Minggu)'; end if;
  if not exists (select 1 from siakad.kelas where id = k) then raise exception 'Kelas tidak ditemukan'; end if;
  if not exists (select 1 from siakad.mapel where id = m) then raise exception 'Mata pelajaran tidak ditemukan'; end if;
  if g is not null and not exists (select 1 from siakad.users where id = g and role in ('guru', 'admin')) then raise exception 'Guru tidak ditemukan'; end if;
  if js <= jm then raise exception 'Jam selesai harus setelah jam mulai (% – %)', jm, js; end if;
  select * into b from siakad.jadwal where tahun_ajaran = ta and semester = sm and hari = h and id <> jid and kelas_id = k
    and jam_mulai < js and jm < jam_selesai limit 1;
  if found then
    raise exception 'Bentrok dengan jadwal kelas ini: % % %–% (%)', siakad.nama_hari(h), (select nama_mapel from siakad.mapel where id = b.mapel_id), b.jam_mulai, b.jam_selesai,
      coalesce((select nama from siakad.users where id = b.guru_id), '-');
  end if;
  if g is not null then
    select * into b from siakad.jadwal where tahun_ajaran = ta and semester = sm and hari = h and id <> jid and guru_id = g
      and jam_mulai < js and jm < jam_selesai limit 1;
    if found then
      raise exception 'Guru sudah mengajar di kelas % pada % %–%', (select nama_kelas from siakad.kelas where id = b.kelas_id), siakad.nama_hari(h), b.jam_mulai, b.jam_selesai;
    end if;
  end if;
  insert into siakad.jadwal (id, kelas_id, mapel_id, guru_id, hari, jam_mulai, jam_selesai, ruang, tahun_ajaran, semester)
  values (jid, k, m, g, h, jm, js, left(coalesce(ru, ''), 40), ta, sm)
  on conflict (id) do update set kelas_id = excluded.kelas_id, mapel_id = excluded.mapel_id, guru_id = excluded.guru_id, hari = excluded.hari,
    jam_mulai = excluded.jam_mulai, jam_selesai = excluded.jam_selesai, ruang = excluded.ruang;
  return jid;
end $$;

create or replace function siakad.a_list_jadwal(d jsonb, s jsonb) returns jsonb
language sql stable set search_path = siakad, extensions, public as $$
  select jsonb_build_object('semester', siakad.sem_aktif() || ' ' || siakad.ta_aktif(),
    'hari_sekolah', coalesce(nullif(siakad.st('hari_sekolah'), ''), '1,2,3,4,5,6'),
    'items', coalesce((select jsonb_agg(siakad.jadwal_json(j) order by j.hari, j.jam_mulai, j.kelas_id) from siakad.jadwal j
      where j.tahun_ajaran = siakad.ta_aktif() and j.semester = siakad.sem_aktif()
        and (coalesce(d ->> 'kelas_id', '') = '' or j.kelas_id = d ->> 'kelas_id')
        and (coalesce(d ->> 'guru_id', '') = '' or j.guru_id = d ->> 'guru_id')), '[]'),
    'jumlah_total', (select count(*) from siakad.jadwal j where j.tahun_ajaran = siakad.ta_aktif() and j.semester = siakad.sem_aktif()))
$$;

create or replace function siakad.a_save_jadwal(d jsonb, s jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare jid text := nullif(d ->> 'id', '');
begin
  if jid is not null and not exists (select 1 from siakad.jadwal where id = jid) then raise exception 'Jadwal tidak ditemukan'; end if;
  jid := siakad.simpan_jadwal(jid, d ->> 'kelas_id', d ->> 'mapel_id', nullif(d ->> 'guru_id', ''), siakad.norm_hari(d ->> 'hari'),
    siakad.norm_jam(d ->> 'jam_mulai'), siakad.norm_jam(d ->> 'jam_selesai'), siakad.jtxt(d, 'ruang'));
  return jsonb_build_object('id', jid);
end $$;

create or replace function siakad.a_hapus_jadwal(d jsonb, s jsonb) returns jsonb
language sql volatile set search_path = siakad, extensions, public as $$
  delete from siakad.jadwal where id = d ->> 'id';   -- sesi yang pernah dibuka tetap tersimpan
  select 'true'::jsonb;
$$;

create or replace function siakad.a_kosongkan_jadwal(d jsonb, s jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare n int;
begin
  if coalesce(d ->> 'konfirmasi', '') <> 'HAPUS' then raise exception 'Ketik HAPUS untuk konfirmasi'; end if;
  delete from siakad.jadwal where tahun_ajaran = siakad.ta_aktif() and semester = siakad.sem_aktif()
    and (coalesce(d ->> 'kelas_id', '') = '' or kelas_id = d ->> 'kelas_id');
  get diagnostics n = row_count;
  return jsonb_build_object('dihapus', n);
end $$;

-- Impor: rows [{kelas (nama), hari, jam_mulai, jam_selesai, mapel (nama), guru (username/NIP/nama), ruang}]
-- Mapel yang belum ada dibuat otomatis; kelas & guru harus sudah ada. Baris bentrok dilewati dengan keterangan.
create or replace function siakad.a_import_jadwal(d jsonb, s jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare r jsonb; i int := 0; k text; m text; g text; n_ok int := 0; n_mapel int := 0; errs jsonb := '[]'; gt text;
begin
  if jsonb_typeof(d -> 'rows') <> 'array' or jsonb_array_length(d -> 'rows') = 0 then raise exception 'Tidak ada baris jadwal'; end if;
  if jsonb_array_length(d -> 'rows') > 1500 then raise exception 'Maksimal 1500 baris per impor'; end if;
  if siakad.jbool(d, 'ganti') then
    delete from siakad.jadwal where tahun_ajaran = siakad.ta_aktif() and semester = siakad.sem_aktif();
  end if;
  for r in select value from jsonb_array_elements(d -> 'rows') loop
    i := i + 1;
    begin
      select id into k from siakad.kelas where lower(nama_kelas) = lower(siakad.jtxt(r, 'kelas')) limit 1;
      if k is null then raise exception 'kelas "%" tidak ditemukan', siakad.jtxt(r, 'kelas'); end if;
      if siakad.jtxt(r, 'mapel') = '' then raise exception 'mapel kosong'; end if;
      select id into m from siakad.mapel where lower(nama_mapel) = lower(siakad.jtxt(r, 'mapel')) limit 1;
      if m is null then
        m := siakad.gen_id('M');
        insert into siakad.mapel (id, nama_mapel) values (m, siakad.jtxt(r, 'mapel'));
        n_mapel := n_mapel + 1;
      end if;
      gt := siakad.jtxt(r, 'guru'); g := null;
      if gt <> '' then
        select id into g from siakad.users where role in ('guru', 'admin') and (lower(username) = lower(gt) or lower(nama) = lower(gt))
        order by (lower(username) = lower(gt)) desc limit 1;
        if g is null then raise exception 'guru "%" tidak ditemukan (isi username/NIP atau nama persis)', gt; end if;
      end if;
      perform siakad.simpan_jadwal(null, k, m, g, siakad.norm_hari(r ->> 'hari'), siakad.norm_jam(r ->> 'jam_mulai'), siakad.norm_jam(r ->> 'jam_selesai'), siakad.jtxt(r, 'ruang'));
      n_ok := n_ok + 1;
    exception when others then
      errs := errs || to_jsonb('Baris ' || i || ': ' || sqlerrm);
    end;
    k := null; m := null;
  end loop;
  return jsonb_build_object('ditambah', n_ok, 'mapel_baru', n_mapel, 'errors', errs);
end $$;

-- Jadwal hari ini. Guru: miliknya (d.semua = semua jadwal, untuk guru pengganti). Admin: semua.
create or replace function siakad.a_jadwal_hari_ini(d jsonb, s jsonb) returns jsonb
language plpgsql stable set search_path = siakad, extensions, public as $$
declare tgl date := siakad.today()::date; h int := extract(isodow from (now() at time zone siakad.tz()))::int;
  sekarang text := to_char(now() at time zone siakad.tz(), 'HH24:MI'); semua boolean := s ->> 'role' = 'admin' or siakad.jbool(d, 'semua');
begin
  return jsonb_build_object('tanggal', tgl::text, 'hari', siakad.nama_hari(h), 'libur', siakad.alasan_libur(tgl), 'sekarang', sekarang,
    'items', coalesce((select jsonb_agg(siakad.jadwal_json(j) || jsonb_build_object(
        'milik', j.guru_id = s ->> 'id', 'mode_kelas', k.mode_absensi,
        'fase', case when sekarang >= j.jam_selesai then 'LEWAT'
                     when sekarang >= to_char((siakad.jam_lokal(j.jam_mulai, tgl) - interval '15 minutes') at time zone siakad.tz(), 'HH24:MI') then 'BISA'
                     else 'NANTI' end,
        'sesi', (select jsonb_build_object('id', x.id, 'status', siakad.sesi_status(x), 'metode', x.metode,
                   'pembuka', coalesce((select nama from siakad.users where id = x.guru_id), '-'),
                   'hadir', (select count(*) from siakad.absensi a where a.sesi_id = x.id and a.status in ('Hadir', 'Terlambat')),
                   'total', siakad.jumlah_siswa(x.kelas_id))
                 from siakad.sesi_absensi x where x.jadwal_id = j.id and x.tanggal = tgl))
      order by j.jam_mulai, k.nama_kelas)
      from siakad.jadwal j join siakad.kelas k on k.id = j.kelas_id
      where j.tahun_ajaran = siakad.ta_aktif() and j.semester = siakad.sem_aktif() and j.hari = h
        and (semua or j.guru_id = s ->> 'id')), '[]'));
end $$;

-- Mulai sesi absen mapel dari jadwal hari ini (sekali ketuk). Bila sudah dibuka → kembalikan sesi yang ada.
create or replace function siakad.a_mulai_jadwal(d jsonb, s jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare j siakad.jadwal; tgl date := siakad.today()::date; alasan text; sid text; x siakad.sesi_absensi;
  mtd text := case when d ->> 'metode' in ('QR', 'FACE', 'KEDUANYA', 'KARTU', 'QR_KARTU', 'SEMUA') then d ->> 'metode' else 'QR_KARTU' end;
  t_mulai timestamptz; t_selesai timestamptz;
begin
  select * into j from siakad.jadwal where id = d ->> 'jadwal_id';
  if not found then raise exception 'Jadwal tidak ditemukan'; end if;
  if s ->> 'role' <> 'admin' and coalesce(j.guru_id, '') <> s ->> 'id' and not siakad.jbool(d, 'pengganti') then
    raise exception 'Ini jadwal guru lain. Pilih "Gantikan" bila Anda guru pengganti.';
  end if;
  select * into x from siakad.sesi_absensi where jadwal_id = j.id and tanggal = tgl;
  if found then return jsonb_build_object('id', x.id, 'metode', x.metode, 'sudah', true); end if;
  if j.hari <> extract(isodow from (now() at time zone siakad.tz()))::int then raise exception 'Jadwal ini untuk hari %, bukan hari ini', siakad.nama_hari(j.hari); end if;
  alasan := siakad.alasan_libur(tgl);
  if alasan is not null then raise exception '%', alasan; end if;
  if (select mode_absensi from siakad.kelas where id = j.kelas_id) = 'HARIAN' then
    raise exception 'Kelas ini memakai absen harian saja, tidak perlu absen per mapel';
  end if;
  t_mulai := siakad.jam_lokal(j.jam_mulai, tgl); t_selesai := siakad.jam_lokal(j.jam_selesai, tgl);
  if now() < t_mulai - interval '15 minutes' then raise exception 'Belum waktunya. Jam pelajaran dimulai pukul % (bisa dibuka 15 menit sebelumnya).', j.jam_mulai; end if;
  if now() >= t_selesai then raise exception 'Jam pelajaran ini sudah berakhir (pukul %). Gunakan "Buka Sesi" manual bila tetap perlu.', j.jam_selesai; end if;
  insert into siakad.sesi_absensi (id, kelas_id, mapel_id, guru_id, mulai, selesai, qr_token, metode, status, jenis, tanggal, jam_acuan, jadwal_id)
  values (siakad.gen_id('SA'), j.kelas_id, j.mapel_id, s ->> 'id', now(), greatest(t_selesai, now() + interval '5 minutes'), siakad.rnd_token(16), mtd, 'AKTIF', 'MAPEL', tgl, t_mulai, j.id)
  on conflict (jadwal_id, tanggal) where jadwal_id is not null do nothing
  returning id into sid;
  if sid is null then
    select * into x from siakad.sesi_absensi where jadwal_id = j.id and tanggal = tgl;
    return jsonb_build_object('id', x.id, 'metode', x.metode, 'sudah', true);
  end if;
  return jsonb_build_object('id', sid, 'metode', mtd, 'sudah', false, 'pengganti', coalesce(j.guru_id, '') <> s ->> 'id');
end $$;

-- Jadwal hari ini untuk siswa (beranda): mapel, guru, jam, status sesi & absennya
create or replace function siakad.jadwal_siswa_hari_ini(s jsonb) returns jsonb
language sql stable set search_path = siakad, extensions, public as $$
  select coalesce(jsonb_agg(jsonb_build_object('mapel', coalesce(m.nama_mapel, '-'), 'guru', coalesce(g.nama, '-'), 'ruang', j.ruang,
      'jam_mulai', j.jam_mulai, 'jam_selesai', j.jam_selesai,
      'sesi', x.id is not null and siakad.sesi_open(x), 'status', coalesce(a.status, '')) order by j.jam_mulai), '[]')
  from siakad.jadwal j
  left join siakad.mapel m on m.id = j.mapel_id
  left join siakad.users g on g.id = j.guru_id
  left join siakad.sesi_absensi x on x.jadwal_id = j.id and x.tanggal = siakad.today()::date
  left join siakad.absensi a on a.sesi_id = x.id and a.user_id = s ->> 'id'
  where j.kelas_id = s ->> 'kelas_id' and j.tahun_ajaran = siakad.ta_aktif() and j.semester = siakad.sem_aktif()
    and j.hari = extract(isodow from (now() at time zone siakad.tz()))::int
    and siakad.alasan_libur(siakad.today()::date) is null
$$;
-- =====================================================================
--  BANK SOAL & UJIAN (CBT)
--  - Kunci jawaban TIDAK PERNAH dikirim ke HP siswa; penilaian di server.
--  - Waktu ujian mengikuti jam server (batas_waktu).
--  - Pelanggaran dicatat; melewati batas → DIKUNCI (hanya guru yang dapat membuka).
-- =====================================================================

/* ---------------- BANK SOAL ---------------- */
-- Tingkat dari isian bebas: 7 / "07" / "VII" / "Kelas VII" → 7; kosong / "semua" → null. Tidak valid → exception.
create or replace function siakad.norm_tingkat(v text) returns smallint
language plpgsql immutable as $$
declare t text := btrim(coalesce(v, '')); r smallint;
begin
  if t = '' or lower(t) in ('semua', 'semua tingkat', 'umum', '-', '0') then return null; end if;
  r := siakad.tebak_tingkat(t);
  if r is null or upper(btrim(regexp_replace(t, '^\s*kelas\s+', '', 'i'))) !~ '^(\d{1,2}|[IVX]+)$' then
    raise exception 'Tingkat "%" tidak dikenali (isi VII, VIII, IX, atau angka 7/8/9; kosong = semua tingkat)', t;
  end if;
  return r;
end $$;

-- Soal yang boleh dipakai ujian untuk kelas tertentu: mapel sama, dan tingkat soal = tingkat kelas atau "semua tingkat".
create or replace function siakad.soal_untuk(p_mapel text, p_kelas text) returns setof siakad.bank_soal
language sql stable set search_path = siakad, extensions, public as $$
  select b.* from siakad.bank_soal b
  where b.mapel_id = p_mapel
    and (b.tingkat is null or b.tingkat = (select k.tingkat from siakad.kelas k where k.id = p_kelas))
$$;

create or replace function siakad.romawi(n smallint) returns text
language sql immutable as $$
  select case when n between 1 and 12 then (array['I','II','III','IV','V','VI','VII','VIII','IX','X','XI','XII'])[n] else '' end
$$;

create or replace function siakad.norm_soal(d jsonb, p_mapel text) returns jsonb
language plpgsql immutable as $$
declare
  tipe text := upper(coalesce(nullif(btrim(d ->> 'tipe'), ''), 'PG'));
  k text := upper(btrim(coalesce(d ->> 'kunci', '')));
  q jsonb;
begin
  if tipe not in ('PG', 'BS', 'ESAI') then raise exception 'Tipe soal harus PG, BS, atau ESAI'; end if;
  if coalesce(p_mapel, '') = '' then raise exception 'Mapel wajib dipilih'; end if;
  if btrim(coalesce(d ->> 'pertanyaan', '')) = '' then raise exception 'Pertanyaan wajib diisi'; end if;
  q := jsonb_build_object('mapel_id', p_mapel, 'tipe', tipe, 'pertanyaan', btrim(d ->> 'pertanyaan'),
    'tingkat', siakad.norm_tingkat(d ->> 'tingkat'),
    'gambar_url', btrim(coalesce(d ->> 'gambar_url', '')), 'bobot', greatest(1, siakad.jnum(d, 'bobot', 1)),
    'opsi_a', '', 'opsi_b', '', 'opsi_c', '', 'opsi_d', '', 'opsi_e', '', 'kunci', btrim(coalesce(d ->> 'kunci', '')));
  if tipe = 'PG' then
    q := q || jsonb_build_object('opsi_a', btrim(coalesce(d ->> 'opsi_a', '')), 'opsi_b', btrim(coalesce(d ->> 'opsi_b', '')),
      'opsi_c', btrim(coalesce(d ->> 'opsi_c', '')), 'opsi_d', btrim(coalesce(d ->> 'opsi_d', '')), 'opsi_e', btrim(coalesce(d ->> 'opsi_e', '')), 'kunci', k);
    if q ->> 'opsi_a' = '' or q ->> 'opsi_b' = '' then raise exception 'Soal PG minimal memiliki opsi A dan B'; end if;
    if k not in ('A', 'B', 'C', 'D', 'E') or q ->> ('opsi_' || lower(k)) = '' then
      raise exception 'Kunci jawaban PG harus salah satu opsi yang terisi (A–E)';
    end if;
  elsif tipe = 'BS' then
    k := case when k in ('B', 'BENAR', 'TRUE') then 'B' when k in ('S', 'SALAH', 'FALSE') then 'S' else '' end;
    if k = '' then raise exception 'Kunci soal Benar/Salah harus B atau S'; end if;
    q := q || jsonb_build_object('kunci', k);
  end if;
  return q;
end $$;

create or replace function siakad.soal_json(q siakad.bank_soal) returns jsonb
language sql immutable as $$
  select (to_jsonb(q) - 'created_at') || jsonb_build_object('bobot', q.bobot)
$$;

create or replace function siakad.a_list_soal(d jsonb, s jsonb) returns jsonb
language plpgsql stable set search_path = siakad, extensions, public as $$
begin
  if siakad.jtxt(d, 'mapel_id') = '' then raise exception 'Pilih mata pelajaran'; end if;
  return coalesce((select jsonb_agg(siakad.soal_json(q) order by q.created_at, q.id) from siakad.bank_soal q where q.mapel_id = d ->> 'mapel_id'), '[]');
end $$;

create or replace function siakad.a_save_soal(d jsonb, s jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare q jsonb := siakad.norm_soal(d, d ->> 'mapel_id'); qid text := nullif(d ->> 'id', '');
begin
  if qid is not null then
    update siakad.bank_soal set mapel_id = q ->> 'mapel_id', tingkat = (q ->> 'tingkat')::smallint, tipe = q ->> 'tipe', pertanyaan = q ->> 'pertanyaan', gambar_url = q ->> 'gambar_url',
      opsi_a = q ->> 'opsi_a', opsi_b = q ->> 'opsi_b', opsi_c = q ->> 'opsi_c', opsi_d = q ->> 'opsi_d', opsi_e = q ->> 'opsi_e',
      kunci = q ->> 'kunci', bobot = (q ->> 'bobot')::numeric where id = qid;
    if not found then raise exception 'Soal tidak ditemukan'; end if;
    return jsonb_build_object('id', qid);
  end if;
  qid := siakad.gen_id('Q');
  insert into siakad.bank_soal (id, mapel_id, tingkat, tipe, pertanyaan, gambar_url, opsi_a, opsi_b, opsi_c, opsi_d, opsi_e, kunci, bobot)
  values (qid, q ->> 'mapel_id', (q ->> 'tingkat')::smallint, q ->> 'tipe', q ->> 'pertanyaan', q ->> 'gambar_url', q ->> 'opsi_a', q ->> 'opsi_b',
    q ->> 'opsi_c', q ->> 'opsi_d', q ->> 'opsi_e', q ->> 'kunci', (q ->> 'bobot')::numeric);
  return jsonb_build_object('id', qid);
end $$;

create or replace function siakad.a_delete_soal(d jsonb, s jsonb) returns jsonb
language sql volatile set search_path = siakad, extensions, public as $$
  delete from siakad.bank_soal where id = d ->> 'id';
  select 'true'::jsonb;
$$;

create or replace function siakad.a_import_soal(d jsonb, s jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare r jsonb; q jsonb; i int := 0; added int := 0; errs jsonb := '[]'; tk_default text := coalesce(d ->> 'tingkat', '');
begin
  if siakad.jtxt(d, 'mapel_id') = '' then raise exception 'Pilih mata pelajaran'; end if;
  perform siakad.norm_tingkat(tk_default);
  if jsonb_typeof(d -> 'rows') <> 'array' or jsonb_array_length(d -> 'rows') = 0 then raise exception 'Tidak ada soal untuk diimpor'; end if;
  for r in select value from jsonb_array_elements(d -> 'rows') loop
    i := i + 1;
    begin
      -- kolom "tingkat" di baris mengalahkan pilihan tingkat di dialog impor
      q := siakad.norm_soal(r || jsonb_build_object('tingkat', coalesce(nullif(btrim(r ->> 'tingkat'), ''), tk_default)), d ->> 'mapel_id');
      insert into siakad.bank_soal (id, mapel_id, tingkat, tipe, pertanyaan, gambar_url, opsi_a, opsi_b, opsi_c, opsi_d, opsi_e, kunci, bobot, created_at)
      values (siakad.gen_id('Q'), q ->> 'mapel_id', (q ->> 'tingkat')::smallint, q ->> 'tipe', q ->> 'pertanyaan', q ->> 'gambar_url', q ->> 'opsi_a', q ->> 'opsi_b',
        q ->> 'opsi_c', q ->> 'opsi_d', q ->> 'opsi_e', q ->> 'kunci', (q ->> 'bobot')::numeric, clock_timestamp());
      added := added + 1;
    exception when others then
      errs := errs || to_jsonb('Baris ' || i || ': ' || sqlerrm);
    end;
  end loop;
  return jsonb_build_object('added', added, 'errors', errs);
end $$;

-- Pindah banyak soal ke satu tingkat: {ids: [...], tingkat: "8" | "" (semua tingkat)}
create or replace function siakad.a_pindah_tingkat_soal(d jsonb, s jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare tk smallint := siakad.norm_tingkat(d ->> 'tingkat'); c int;
begin
  if jsonb_typeof(d -> 'ids') <> 'array' or jsonb_array_length(d -> 'ids') = 0 then raise exception 'Pilih soal terlebih dahulu'; end if;
  update siakad.bank_soal set tingkat = tk where id in (select jsonb_array_elements_text(d -> 'ids'));
  get diagnostics c = row_count;
  return jsonb_build_object('jumlah', c, 'tingkat', tk);
end $$;

-- Jumlah soal yang bisa dipakai untuk ujian {mapel_id, kelas_id} (ditampilkan di form Buat Ujian)
create or replace function siakad.a_hitung_soal(d jsonb, s jsonb) returns jsonb
language sql stable set search_path = siakad, extensions, public as $$
  select jsonb_build_object(
    'jumlah', (select count(*) from siakad.soal_untuk(d ->> 'mapel_id', d ->> 'kelas_id')),
    'tingkat', (select tingkat from siakad.kelas where id = d ->> 'kelas_id'))
$$;

/* ---------------- UJIAN (GURU) ---------------- */
create or replace function siakad.fase_ujian(u siakad.ujian) returns text
language sql stable as $$
  select case when u.status <> 'AKTIF' then 'NONAKTIF' when now() < u.tanggal_mulai then 'BELUM_MULAI'
              when now() > u.tanggal_selesai then 'BERAKHIR' else 'BERLANGSUNG' end
$$;

create or replace function siakad.ujian_json(u siakad.ujian) returns jsonb
language sql stable set search_path = siakad, extensions, public as $$
  select jsonb_build_object('id', u.id, 'judul', u.judul, 'jenis', u.jenis, 'mapel_id', u.mapel_id, 'kelas_id', u.kelas_id,
    'tanggal_mulai', siakad.fmt_dhm(u.tanggal_mulai), 'tanggal_selesai', siakad.fmt_dhm(u.tanggal_selesai),
    'durasi_menit', u.durasi_menit, 'jumlah_soal', u.jumlah_soal, 'acak_soal', u.acak_soal, 'acak_opsi', u.acak_opsi,
    'token_ujian', u.token_ujian, 'maks_pelanggaran', u.maks_pelanggaran, 'status', u.status, 'tampilkan_nilai', u.tampilkan_nilai,
    'guru_id', coalesce(u.guru_id, ''), 'fase', siakad.fase_ujian(u),
    'kelas', coalesce((select nama_kelas from siakad.kelas where id = u.kelas_id), '-'),
    'mapel', coalesce((select nama_mapel from siakad.mapel where id = u.mapel_id), '-'),
    'guru', coalesce((select nama from siakad.users where id = u.guru_id), '-'))
$$;

create or replace function siakad.a_list_ujian(d jsonb, s jsonb) returns jsonb
language sql stable set search_path = siakad, extensions, public as $$
  select coalesce(jsonb_agg(siakad.ujian_json(u) || jsonb_build_object(
      'peserta', (select count(*) from siakad.sesi_ujian x where x.ujian_id = u.id and x.status <> 'RESET'),
      'selesai', (select count(*) from siakad.sesi_ujian x where x.ujian_id = u.id and x.status = 'SELESAI'),
      'terkunci', (select count(*) from siakad.sesi_ujian x where x.ujian_id = u.id and x.status = 'DIKUNCI'),
      'jumlah_siswa', siakad.jumlah_siswa(u.kelas_id)) order by u.tanggal_mulai desc), '[]')
  from siakad.ujian u where s ->> 'role' = 'admin' or u.guru_id = s ->> 'id'
$$;

create or replace function siakad.get_ujian_owned(p_id text, s jsonb) returns siakad.ujian
language plpgsql stable set search_path = siakad, extensions, public as $$
declare u siakad.ujian;
begin
  select * into u from siakad.ujian where id = p_id;
  if not found then raise exception 'Ujian tidak ditemukan'; end if;
  perform siakad.can_manage(s, u.guru_id);
  return u;
end $$;

create or replace function siakad.a_save_ujian(d jsonb, s jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare
  uid text := nullif(d ->> 'id', ''); old siakad.ujian;
  mulai timestamptz; selesai timestamptz; dur int; jml int; tersedia int; tok text; maks int;
begin
  if siakad.jtxt(d, 'judul') = '' then raise exception 'Judul ujian wajib diisi'; end if;
  if coalesce(d ->> 'jenis', '') not in ('KUIS_BULANAN', 'UTS', 'UAS') then raise exception 'Jenis ujian tidak valid'; end if;
  if siakad.jtxt(d, 'mapel_id') = '' or siakad.jtxt(d, 'kelas_id') = '' then raise exception 'Mapel dan kelas wajib dipilih'; end if;
  if not exists (select 1 from siakad.kelas where id = d ->> 'kelas_id') then raise exception 'Kelas tidak ditemukan. Muat ulang halaman.'; end if;
  mulai := siakad.parse_local(d ->> 'tanggal_mulai'); selesai := siakad.parse_local(d ->> 'tanggal_selesai');
  if selesai <= mulai then raise exception 'Waktu selesai harus setelah waktu mulai'; end if;
  dur := siakad.jnum(d, 'durasi_menit', 0)::int; jml := siakad.jnum(d, 'jumlah_soal', 0)::int;
  if dur <= 0 or dur > 600 then raise exception 'Durasi harus 1–600 menit'; end if;
  if jml <= 0 then raise exception 'Jumlah soal harus lebih dari 0'; end if;
  select count(*) into tersedia from siakad.soal_untuk(d ->> 'mapel_id', d ->> 'kelas_id');
  if tersedia < jml then
    raise exception 'Soal yang tersedia untuk kelas ini hanya % (diminta %). Soal dihitung dari mapel yang sama dengan tingkat %, ditambah soal Umum (semua tingkat).',
      tersedia, jml, coalesce(nullif(siakad.romawi((select tingkat from siakad.kelas where id = d ->> 'kelas_id')), ''), 'kelas');
  end if;
  tok := upper(siakad.jtxt(d, 'token_ujian'));
  if tok = '' then tok := siakad.rnd_token(6); end if;
  maks := greatest(0, case when siakad.jtxt(d, 'maks_pelanggaran') = '' then siakad.num(siakad.st('maks_pelanggaran_default'), 3) else siakad.jnum(d, 'maks_pelanggaran', 3) end)::int;
  if uid is not null then
    old := siakad.get_ujian_owned(uid, s);
    update siakad.ujian set judul = siakad.jtxt(d, 'judul'), jenis = d ->> 'jenis', mapel_id = d ->> 'mapel_id', kelas_id = d ->> 'kelas_id',
      tanggal_mulai = mulai, tanggal_selesai = selesai, durasi_menit = dur, jumlah_soal = jml,
      acak_soal = siakad.jbool(d, 'acak_soal'), acak_opsi = siakad.jbool(d, 'acak_opsi'), token_ujian = tok, maks_pelanggaran = maks,
      status = case when d ->> 'status' = 'NONAKTIF' then 'NONAKTIF' else 'AKTIF' end, tampilkan_nilai = siakad.jbool(d, 'tampilkan_nilai')
    where id = uid;
    return jsonb_build_object('id', uid, 'token_ujian', tok);
  end if;
  uid := siakad.gen_id('UJ');
  insert into siakad.ujian (id, judul, jenis, mapel_id, kelas_id, tanggal_mulai, tanggal_selesai, durasi_menit, jumlah_soal,
    acak_soal, acak_opsi, token_ujian, maks_pelanggaran, status, tampilkan_nilai, guru_id)
  values (uid, siakad.jtxt(d, 'judul'), d ->> 'jenis', d ->> 'mapel_id', d ->> 'kelas_id', mulai, selesai, dur, jml,
    siakad.jbool(d, 'acak_soal'), siakad.jbool(d, 'acak_opsi'), tok, maks,
    case when d ->> 'status' = 'NONAKTIF' then 'NONAKTIF' else 'AKTIF' end, siakad.jbool(d, 'tampilkan_nilai'), s ->> 'id');
  return jsonb_build_object('id', uid, 'token_ujian', tok);
end $$;

create or replace function siakad.a_delete_ujian(d jsonb, s jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare u siakad.ujian := siakad.get_ujian_owned(d ->> 'id', s);
begin
  if exists (select 1 from siakad.sesi_ujian where ujian_id = u.id and status <> 'RESET') and not siakad.jbool(d, 'paksa') then
    raise exception 'Ujian sudah dikerjakan siswa. Nonaktifkan saja, atau hapus paksa (nilai ikut hilang dari laporan).';
  end if;
  delete from siakad.ujian where id = u.id;
  return 'true'::jsonb;
end $$;

create or replace function siakad.a_set_status_ujian(d jsonb, s jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare u siakad.ujian := siakad.get_ujian_owned(d ->> 'id', s);
begin
  update siakad.ujian set status = case when d ->> 'status' = 'AKTIF' then 'AKTIF' else 'NONAKTIF' end where id = u.id;
  return 'true'::jsonb;
end $$;

create or replace function siakad.a_monitor_ujian(d jsonb, s jsonb) returns jsonb
language plpgsql stable set search_path = siakad, extensions, public as $$
declare u siakad.ujian := siakad.get_ujian_owned(d ->> 'id', s);
begin
  return jsonb_build_object(
    'ujian', siakad.ujian_json(u),
    'peserta', coalesce((select jsonb_agg(
        case when x.id is null then jsonb_build_object('user_id', st.id, 'username', st.username, 'nama', st.nama, 'status', 'BELUM',
            'total_pelanggaran', coalesce(v.n, 0), 'keterangan', coalesce(h.keterangan, ''))
        else jsonb_build_object('user_id', st.id, 'username', st.username, 'nama', st.nama, 'sesi_id', x.id, 'status', x.status,
            'mulai', siakad.fmt(x.waktu_mulai), 'selesai', siakad.fmt(x.waktu_selesai),
            'terjawab', (select count(*) from jsonb_each_text(x.jawaban) j where btrim(j.value) <> ''),
            'total', jsonb_array_length(x.urutan), 'pelanggaran', x.jumlah_pelanggaran, 'total_pelanggaran', coalesce(v.n, 0),
            'skor', x.skor,
            'sisa_detik', case when x.status in ('BERLANGSUNG', 'DIKUNCI') then greatest(0, round(extract(epoch from x.batas_waktu - now())))::int else 0 end)
        end order by st.nama)
      from siakad.siswa_kelas(u.kelas_id) st
      left join siakad.sesi_ujian x on x.ujian_id = u.id and x.user_id = st.id and x.status <> 'RESET'
      left join siakad.hadir_ujian h on h.ujian_id = u.id and h.user_id = st.id
      left join (select user_id, count(*) n from siakad.log_pelanggaran where ujian_id = u.id and jenis <> 'UNLOCK' group by user_id) v on v.user_id = st.id), '[]'),
    'logs', coalesce((select jsonb_agg(jsonb_build_object('waktu', siakad.fmt(l.waktu), 'nama', coalesce(us.nama, '-'), 'jenis', l.jenis,
        'keterangan', coalesce(l.keterangan, '')) order by l.waktu desc)
      from (select * from siakad.log_pelanggaran where ujian_id = u.id order by waktu desc limit 100) l
      left join siakad.users us on us.id = l.user_id), '[]'));
end $$;

create or replace function siakad.get_sesi_ujian(p_id text) returns siakad.sesi_ujian
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare x siakad.sesi_ujian;
begin
  select * into x from siakad.sesi_ujian where id = p_id for update;
  if not found then raise exception 'Sesi ujian tidak ditemukan'; end if;
  return x;
end $$;

create or replace function siakad.a_unlock_sesi_ujian(d jsonb, s jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare x siakad.sesi_ujian := siakad.get_sesi_ujian(d ->> 'sesi_id');
begin
  perform siakad.get_ujian_owned(x.ujian_id, s);
  if x.status <> 'DIKUNCI' then raise exception 'Sesi tidak dalam keadaan terkunci'; end if;
  update siakad.sesi_ujian set status = 'BERLANGSUNG', jumlah_pelanggaran = 0 where id = x.id;
  insert into siakad.log_pelanggaran (id, sesi_ujian_id, ujian_id, user_id, waktu, jenis, keterangan)
  values (siakad.gen_id('LP'), x.id, x.ujian_id, x.user_id, now(), 'UNLOCK', 'Kunci dibuka oleh ' || (s ->> 'nama'));
  return 'true'::jsonb;
end $$;

create or replace function siakad.a_reset_sesi_ujian(d jsonb, s jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare x siakad.sesi_ujian := siakad.get_sesi_ujian(d ->> 'sesi_id');
begin
  perform siakad.get_ujian_owned(x.ujian_id, s);
  update siakad.sesi_ujian set status = 'RESET' where id = x.id;
  return 'true'::jsonb;
end $$;

create or replace function siakad.a_add_time_ujian(d jsonb, s jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare x siakad.sesi_ujian := siakad.get_sesi_ujian(d ->> 'sesi_id'); mnt int := least(180, greatest(1, siakad.jnum(d, 'menit', 10)::int));
begin
  perform siakad.get_ujian_owned(x.ujian_id, s);
  if x.status not in ('BERLANGSUNG', 'DIKUNCI') then raise exception 'Sesi sudah selesai'; end if;
  update siakad.sesi_ujian set batas_waktu = greatest(batas_waktu, now()) + make_interval(mins => mnt) where id = x.id;
  return 'true'::jsonb;
end $$;

/* ---------------- PENILAIAN ---------------- */
-- skor 0–100 berbobot. Mengembalikan {"skor": n, "esai": bool}
create or replace function siakad.grade(p_urutan jsonb, p_jawaban jsonb, p_esai jsonb) returns jsonb
language sql stable set search_path = siakad, extensions, public as $$
  with q as (
    select b.tipe, coalesce(nullif(b.bobot, 0), 1) bobot, b.kunci, e.value ->> 'id' sid
    from jsonb_array_elements(p_urutan) e join siakad.bank_soal b on b.id = e.value ->> 'id'
  )
  select jsonb_build_object(
    'skor', case when coalesce(sum(bobot), 0) = 0 then 0 else round(sum(
      case when tipe = 'ESAI' then least(bobot, greatest(0, siakad.num(p_esai ->> sid, 0)))
           when upper(coalesce(p_jawaban ->> sid, '')) = upper(kunci) then bobot else 0 end) / sum(bobot) * 100, 2) end,
    'esai', coalesce(bool_or(tipe = 'ESAI'), false))
  from q
$$;

create or replace function siakad.a_list_esai(d jsonb, s jsonb) returns jsonb
language plpgsql stable set search_path = siakad, extensions, public as $$
declare u siakad.ujian := siakad.get_ujian_owned(d ->> 'ujian_id', s);
begin
  return jsonb_build_object(
    'ujian', jsonb_build_object('id', u.id, 'judul', u.judul),
    'soal', coalesce((select jsonb_object_agg(b.id, jsonb_build_object('id', b.id, 'pertanyaan', b.pertanyaan, 'kunci', b.kunci, 'bobot', b.bobot))
      from siakad.bank_soal b where b.tipe = 'ESAI' and b.id in (
        select e.value ->> 'id' from siakad.sesi_ujian x, jsonb_array_elements(x.urutan) e where x.ujian_id = u.id and x.status = 'SELESAI')), '{}'),
    'peserta', coalesce((select jsonb_agg(p order by p ->> 'nama') from (
      select jsonb_build_object('sesi_id', x.id, 'nama', coalesce(us.nama, '-'), 'skor', x.skor,
        'items', (select jsonb_agg(jsonb_build_object('soal_id', b.id, 'jawaban', coalesce(x.jawaban ->> b.id, ''),
                    'nilai', coalesce(x.nilai_esai -> b.id, '""'::jsonb)) order by e.ord)
                  from jsonb_array_elements(x.urutan) with ordinality e(value, ord) join siakad.bank_soal b on b.id = e.value ->> 'id' and b.tipe = 'ESAI')) p
      from siakad.sesi_ujian x left join siakad.users us on us.id = x.user_id
      where x.ujian_id = u.id and x.status = 'SELESAI') t where p -> 'items' is not null and p -> 'items' <> 'null'::jsonb), '[]'));
end $$;

create or replace function siakad.a_nilai_esai(d jsonb, s jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare x siakad.sesi_ujian := siakad.get_sesi_ujian(d ->> 'sesi_id'); ne jsonb; k text; v text; mx numeric; g jsonb;
begin
  perform siakad.get_ujian_owned(x.ujian_id, s);
  ne := x.nilai_esai;
  for k, v in select key, value from jsonb_each_text(coalesce(d -> 'nilai', '{}')) loop
    if v is null or btrim(v) = '' then continue; end if;
    select coalesce(nullif(bobot, 0), 1) into mx from siakad.bank_soal where id = k;
    ne := ne || jsonb_build_object(k, least(coalesce(mx, 1), greatest(0, siakad.num(v, 0))));
  end loop;
  g := siakad.grade(x.urutan, x.jawaban, ne);
  update siakad.sesi_ujian set nilai_esai = ne, skor = (g ->> 'skor')::numeric where id = x.id;
  return jsonb_build_object('skor', (g ->> 'skor')::numeric);
end $$;

/* ---------------- UJIAN (SISWA) ---------------- */
create or replace function siakad.a_ujian_siswa(d jsonb, s jsonb) returns jsonb
language sql stable set search_path = siakad, extensions, public as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', u.id, 'judul', u.judul, 'jenis', u.jenis,
      'mapel', coalesce((select nama_mapel from siakad.mapel where id = u.mapel_id), '-'),
      'tanggal_mulai', siakad.fmt_dhm(u.tanggal_mulai), 'tanggal_selesai', siakad.fmt_dhm(u.tanggal_selesai),
      'durasi_menit', u.durasi_menit, 'jumlah_soal', u.jumlah_soal, 'fase', siakad.fase_ujian(u),
      'sesi_status', coalesce(x.status, ''),
      'skor', case when x.status = 'SELESAI' and u.tampilkan_nilai then to_jsonb(x.skor) else '""'::jsonb end,
      'tampilkan_nilai', u.tampilkan_nilai) order by u.tanggal_mulai desc), '[]')
  from siakad.ujian u
  left join siakad.sesi_ujian x on x.ujian_id = u.id and x.user_id = s ->> 'id' and x.status <> 'RESET'
  where u.kelas_id = s ->> 'kelas_id' and (u.status = 'AKTIF' or x.id is not null)
$$;

-- Paket soal untuk HP siswa — TANPA kunci jawaban
create or replace function siakad.exam_payload(u siakad.ujian, x siakad.sesi_ujian, s jsonb) returns jsonb
language sql stable set search_path = siakad, extensions, public as $$
  select jsonb_build_object(
    'sesi_id', x.id,
    'ujian', jsonb_build_object('id', u.id, 'judul', u.judul, 'jenis', u.jenis,
      'mapel', coalesce((select nama_mapel from siakad.mapel where id = u.mapel_id), ''), 'maks_pelanggaran', u.maks_pelanggaran),
    'siswa', jsonb_build_object('nama', s ->> 'nama', 'username', s ->> 'username'),
    'status', x.status, 'batas_ms', siakad.ms(x.batas_waktu), 'server_ms', siakad.ms(now()),
    'pelanggaran', x.jumlah_pelanggaran, 'jawaban', x.jawaban,
    'soal', coalesce((select jsonb_agg(jsonb_build_object(
        'no', e.ord, 'id', e.value ->> 'id', 'tipe', coalesce(b.tipe, 'PG'),
        'pertanyaan', coalesce(b.pertanyaan, '(soal telah dihapus)'), 'gambar_url', coalesce(b.gambar_url, ''),
        'opsi', case when b.tipe = 'BS' then '[{"k":"B","t":"Benar"},{"k":"S","t":"Salah"}]'::jsonb
          else coalesce((select jsonb_agg(jsonb_build_object('k', o.k, 't',
                 case o.k when 'A' then b.opsi_a when 'B' then b.opsi_b when 'C' then b.opsi_c when 'D' then b.opsi_d else b.opsi_e end)
                 order by o.ord)
               from jsonb_array_elements_text(coalesce(e.value -> 'o', '[]')) with ordinality o(k, ord)), '[]') end)
        order by e.ord)
      from jsonb_array_elements(x.urutan) with ordinality e(value, ord)
      left join siakad.bank_soal b on b.id = e.value ->> 'id'), '[]'))
$$;

create or replace function siakad.a_start_ujian(d jsonb, s jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare u siakad.ujian; x siakad.sesi_ujian; urut jsonb; batas timestamptz;
begin
  select * into u from siakad.ujian where id = d ->> 'ujian_id';
  if not found then raise exception 'Ujian tidak ditemukan'; end if;
  if u.kelas_id <> s ->> 'kelas_id' then raise exception 'Ujian ini bukan untuk kelas Anda'; end if;
  if u.status <> 'AKTIF' then raise exception 'Ujian tidak aktif'; end if;
  if now() < u.tanggal_mulai then raise exception 'Ujian belum dimulai. Dimulai %', siakad.fmt_dhm(u.tanggal_mulai); end if;
  if upper(siakad.jtxt(d, 'token')) <> upper(u.token_ujian) then raise exception 'Token ujian salah. Minta token kepada pengawas.'; end if;

  select * into x from siakad.sesi_ujian where ujian_id = u.id and user_id = s ->> 'id' and status <> 'RESET';
  if found then
    if x.status = 'SELESAI' then raise exception 'Anda sudah menyelesaikan ujian ini'; end if;
    return siakad.exam_payload(u, x, s);
  end if;
  if now() > u.tanggal_selesai then raise exception 'Waktu pelaksanaan ujian sudah berakhir'; end if;

  select jsonb_agg(jsonb_build_object('id', q.id, 'o',
      case when q.tipe = 'PG' then (select coalesce(jsonb_agg(k order by case when u.acak_opsi then random() else 0 end, k), '[]')
        from unnest(array['A', 'B', 'C', 'D', 'E']) k
        where btrim(case k when 'A' then q.opsi_a when 'B' then q.opsi_b when 'C' then q.opsi_c when 'D' then q.opsi_d else q.opsi_e end) <> '')
      else '[]'::jsonb end) order by q.rn)
  into urut
  from (select b.*, row_number() over (order by case when u.acak_soal then random() else 0 end, b.created_at, b.id) rn
        from siakad.soal_untuk(u.mapel_id, u.kelas_id) b) q
  where q.rn <= u.jumlah_soal;
  if urut is null then raise exception 'Bank soal untuk ujian ini kosong. Hubungi guru.'; end if;

  batas := least(now() + make_interval(mins => u.durasi_menit), u.tanggal_selesai);
  insert into siakad.sesi_ujian (id, ujian_id, user_id, waktu_mulai, batas_waktu, urutan, jawaban, nilai_esai, jumlah_pelanggaran, status)
  values (siakad.gen_id('SU'), u.id, s ->> 'id', now(), batas, urut, '{}', '{}', 0, 'BERLANGSUNG')
  on conflict do nothing
  returning * into x;
  if x.id is null then   -- dua permintaan bersamaan: pakai sesi yang sudah dibuat
    select * into x from siakad.sesi_ujian where ujian_id = u.id and user_id = s ->> 'id' and status <> 'RESET';
  end if;
  return siakad.exam_payload(u, x, s);
end $$;

create or replace function siakad.own_sesi(p_id text, s jsonb) returns siakad.sesi_ujian
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare x siakad.sesi_ujian := siakad.get_sesi_ujian(p_id);
begin
  if x.user_id <> s ->> 'id' then raise exception 'Sesi ujian bukan milik Anda'; end if;
  return x;
end $$;

-- Hanya soal milik sesi ini yang diterima; maks 5000 karakter per jawaban
create or replace function siakad.merge_jawaban(x siakad.sesi_ujian, inc jsonb) returns jsonb
language sql stable as $$
  select x.jawaban || coalesce((select jsonb_object_agg(j.key, left(coalesce(j.value, ''), 5000))
    from jsonb_each_text(coalesce(inc, '{}')) j
    where exists (select 1 from jsonb_array_elements(x.urutan) e where e.value ->> 'id' = j.key)), '{}')
$$;

create or replace function siakad.a_save_jawaban(d jsonb, s jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare x siakad.sesi_ujian := siakad.own_sesi(d ->> 'sesi_id', s); base jsonb;
begin
  base := jsonb_build_object('status', x.status, 'server_ms', siakad.ms(now()), 'batas_ms', siakad.ms(x.batas_waktu), 'pelanggaran', x.jumlah_pelanggaran);
  if x.status <> 'BERLANGSUNG' then return base; end if;
  if now() > x.batas_waktu + interval '30 seconds' then raise exception 'Waktu ujian sudah habis'; end if;
  update siakad.sesi_ujian set jawaban = siakad.merge_jawaban(x, d -> 'jawaban') where id = x.id;
  return base || '{"saved":true}'::jsonb;
end $$;

create or replace function siakad.a_log_pelanggaran(d jsonb, s jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare x siakad.sesi_ujian := siakad.own_sesi(d ->> 'sesi_id', s); maks int; jml int; st text;
begin
  if x.status <> 'BERLANGSUNG' then return jsonb_build_object('status', x.status, 'jumlah', x.jumlah_pelanggaran); end if;
  select coalesce(maks_pelanggaran, 3) into maks from siakad.ujian where id = x.ujian_id;
  jml := x.jumlah_pelanggaran + 1;
  st := case when maks > 0 and jml >= maks then 'DIKUNCI' else 'BERLANGSUNG' end;
  update siakad.sesi_ujian set jumlah_pelanggaran = jml, status = st where id = x.id;
  insert into siakad.log_pelanggaran (id, sesi_ujian_id, ujian_id, user_id, waktu, jenis, keterangan)
  values (siakad.gen_id('LP'), x.id, x.ujian_id, s ->> 'id', now(), left(coalesce(nullif(d ->> 'jenis', ''), 'LAINNYA'), 30), left(coalesce(d ->> 'keterangan', ''), 300));
  return jsonb_build_object('jumlah', jml, 'maks', maks, 'status', st);
end $$;

create or replace function siakad.a_cek_status_ujian(d jsonb, s jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare x siakad.sesi_ujian;
begin
  select * into x from siakad.sesi_ujian where id = d ->> 'sesi_id' and user_id = s ->> 'id';
  if not found then raise exception 'Sesi ujian tidak ditemukan'; end if;
  return jsonb_build_object('status', x.status, 'batas_ms', siakad.ms(x.batas_waktu), 'server_ms', siakad.ms(now()), 'pelanggaran', x.jumlah_pelanggaran);
end $$;

create or replace function siakad.a_submit_ujian(d jsonb, s jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare x siakad.sesi_ujian := siakad.own_sesi(d ->> 'sesi_id', s); tampil boolean; jw jsonb; g jsonb;
begin
  select tampilkan_nilai into tampil from siakad.ujian where id = x.ujian_id;
  tampil := coalesce(tampil, false);
  if x.status = 'SELESAI' then
    return jsonb_build_object('skor', case when tampil then x.skor end, 'tampilkan', tampil, 'sudah', true);
  end if;
  if x.status <> 'BERLANGSUNG' then raise exception 'Ujian Anda sedang dikunci. Hubungi pengawas.'; end if;
  -- jawaban terakhir masih diterima hingga 60 detik setelah waktu habis (toleransi jaringan)
  jw := case when now() <= x.batas_waktu + interval '60 seconds' then siakad.merge_jawaban(x, d -> 'jawaban') else x.jawaban end;
  g := siakad.grade(x.urutan, jw, x.nilai_esai);
  update siakad.sesi_ujian set jawaban = jw, skor = (g ->> 'skor')::numeric, status = 'SELESAI', waktu_selesai = now() where id = x.id;
  return jsonb_build_object('skor', case when tampil then (g ->> 'skor')::numeric end, 'tampilkan', tampil, 'ada_esai', (g ->> 'esai')::boolean);
end $$;
/* =============================================================
 * 05b_kartu_ujian.sql — Periode UTS/UAS & Kartu Peserta Ujian
 * Kartu seukuran kartu pelajar (85,6 × 54 mm). Ruang = kelas.
 * Nomor peserta dibuat sekali per periode dan tidak berubah saat dicetak ulang.
 * ============================================================= */

-- tabel periode_ujian & peserta_ujian ada di 01_schema.sql (dipakai juga oleh cadangan data)
insert into siakad.pengaturan (key, value) values ('kepala_sekolah', ''), ('nip_kepala_sekolah', '') on conflict (key) do nothing;

-- timestamptz → jam dinding sekolah (zona waktu pengaturan)
create or replace function siakad.waktu_lokal(t timestamptz) returns timestamp
language sql stable set search_path = siakad, extensions, public as $$ select t at time zone siakad.tz() $$;

-- "2026/2027" → "2627"; selain format itu → angka-angkanya saja
create or replace function siakad.kode_ta(ta text) returns text language sql immutable as $$
  select case when ta ~ '^\s*\d{4}\s*[/-]\s*\d{4}\s*$'
              then substr(regexp_replace(ta, '\D', '', 'g'), 3, 2) || substr(regexp_replace(ta, '\D', '', 'g'), 7, 2)
              else coalesce(nullif(regexp_replace(coalesce(ta, ''), '\D', '', 'g'), ''), to_char(now(), 'YY')) end
$$;

create or replace function siakad.periode_json(p siakad.periode_ujian) returns jsonb
language sql stable set search_path = siakad, extensions, public as $$
  select jsonb_build_object('id', p.id, 'nama', p.nama, 'jenis', p.jenis,
    'tanggal_mulai', to_char(p.tanggal_mulai, 'YYYY-MM-DD'), 'tanggal_selesai', to_char(p.tanggal_selesai, 'YYYY-MM-DD'),
    'tahun_ajaran', p.tahun_ajaran, 'semester', p.semester,
    'status', case when siakad.waktu_lokal(now())::date < p.tanggal_mulai then 'AKAN'
                   when siakad.waktu_lokal(now())::date > p.tanggal_selesai then 'SELESAI' else 'BERLANGSUNG' end,
    'jumlah_ujian', (select count(*) from siakad.ujian u where u.jenis = p.jenis and u.status <> 'NONAKTIF'
                       and siakad.waktu_lokal(u.tanggal_mulai)::date between p.tanggal_mulai and p.tanggal_selesai),
    'jumlah_peserta', (select count(*) from siakad.peserta_ujian pu where pu.periode_id = p.id))
$$;

create or replace function siakad.a_list_periode_ujian(d jsonb, s jsonb) returns jsonb
language sql stable set search_path = siakad, extensions, public as $$
  select coalesce(jsonb_agg(siakad.periode_json(p) order by p.tanggal_mulai desc), '[]') from siakad.periode_ujian p
$$;

create or replace function siakad.a_save_periode_ujian(d jsonb, s jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare pid text := nullif(d ->> 'id', ''); jn text := upper(siakad.jtxt(d, 'jenis')); nm text := siakad.jtxt(d, 'nama');
        m date; x date; p siakad.periode_ujian;
begin
  if jn not in ('UTS', 'UAS') then raise exception 'Kartu ujian hanya untuk periode UTS atau UAS'; end if;
  begin m := (d ->> 'tanggal_mulai')::date; x := (d ->> 'tanggal_selesai')::date;
  exception when others then raise exception 'Tanggal periode tidak valid'; end;
  if m is null or x is null then raise exception 'Isi tanggal mulai dan selesai'; end if;
  if x < m then raise exception 'Tanggal selesai harus sama atau setelah tanggal mulai'; end if;
  if x - m > 62 then raise exception 'Periode ujian paling lama 2 bulan'; end if;
  if nm = '' then nm := jn || ' ' || siakad.st('semester') || ' ' || siakad.st('tahun_ajaran'); end if;
  if pid is null then
    pid := siakad.gen_id('PU');
    insert into siakad.periode_ujian (id, nama, jenis, tanggal_mulai, tanggal_selesai, tahun_ajaran, semester)
    values (pid, nm, jn, m, x, siakad.st('tahun_ajaran'), siakad.st('semester'));
  else
    select * into p from siakad.periode_ujian where id = pid;
    if not found then raise exception 'Periode tidak ditemukan'; end if;
    if p.jenis <> jn and exists (select 1 from siakad.peserta_ujian where periode_id = pid) then
      raise exception 'Jenis periode tidak bisa diubah karena nomor peserta sudah dibuat. Buat periode baru.';
    end if;
    update siakad.periode_ujian set nama = nm, jenis = jn, tanggal_mulai = m, tanggal_selesai = x where id = pid;
  end if;
  select * into p from siakad.periode_ujian where id = pid;
  return siakad.periode_json(p);
end $$;

create or replace function siakad.a_hapus_periode_ujian(d jsonb, s jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
begin
  delete from siakad.periode_ujian where id = d ->> 'id';
  if not found then raise exception 'Periode tidak ditemukan'; end if;
  return jsonb_build_object('ok', true);
end $$;

-- Data kartu peserta: {periode_id, kelas_id} atau {periode_id, user_ids:[...]}
-- Admin: semua kelas. Guru: hanya kelas yang ia walikan.
create or replace function siakad.a_kartu_ujian(d jsonb, s jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare p siakad.periode_ujian; ids text[]; mx int;
begin
  select * into p from siakad.periode_ujian where id = d ->> 'periode_id';
  if not found then raise exception 'Pilih periode ujian (UTS/UAS)'; end if;
  if jsonb_typeof(d -> 'user_ids') = 'array' then
    select array_agg(value) into ids from jsonb_array_elements_text(d -> 'user_ids');
  elsif siakad.jtxt(d, 'kelas_id') <> '' then
    if not exists (select 1 from siakad.kelas where id = d ->> 'kelas_id') then raise exception 'Kelas tidak ditemukan'; end if;
    if s ->> 'role' <> 'admin' and not exists (select 1 from siakad.kelas where id = d ->> 'kelas_id' and wali_kelas_id = s ->> 'id') then
      raise exception 'Anda hanya dapat mencetak kartu ujian kelas yang Anda walikan';
    end if;
    select array_agg(id) into ids from siakad.siswa_kelas(d ->> 'kelas_id');
  else
    raise exception 'Pilih kelas';
  end if;
  ids := coalesce(ids, '{}');
  if s ->> 'role' <> 'admin' and exists (
      select 1 from siakad.users u left join siakad.kelas k on k.id = u.kelas_id
      where u.id = any(ids) and k.wali_kelas_id is distinct from (s ->> 'id')) then
    raise exception 'Anda hanya dapat mencetak kartu ujian kelas yang Anda walikan';
  end if;
  -- nomor peserta: dibuat sekali, berurutan per kelas lalu nama; siswa susulan mendapat nomor berikutnya
  perform pg_advisory_xact_lock(hashtext('kartu_ujian:' || p.id));
  select coalesce(max(urut), 0) into mx from siakad.peserta_ujian where periode_id = p.id;
  insert into siakad.peserta_ujian (periode_id, user_id, urut, nomor)
  select p.id, b.id, mx + b.rn, p.jenis || '-' || siakad.kode_ta(p.tahun_ajaran) || '-' || lpad((mx + b.rn)::text, 4, '0')
  from (select u.id, row_number() over (order by k.nama_kelas, u.nama, u.id) rn
        from siakad.users u left join siakad.kelas k on k.id = u.kelas_id
        where u.id = any(ids) and u.role = 'siswa' and u.status <> 'NONAKTIF'
          and not exists (select 1 from siakad.peserta_ujian x where x.periode_id = p.id and x.user_id = u.id)) b;

  return jsonb_build_object(
    'sekolah', siakad.st('nama_sekolah'), 'kepala_sekolah', siakad.st('kepala_sekolah'), 'nip_kepala_sekolah', siakad.st('nip_kepala_sekolah'),
    'periode', siakad.periode_json(p),
    'kartu', coalesce((select jsonb_agg(jsonb_build_object(
        'user_id', u.id, 'nama', u.nama, 'username', u.username, 'nisn', coalesce(nullif(pr.nisn, ''), u.username),
        'kelas_id', coalesce(u.kelas_id, ''), 'kelas', coalesce(k.nama_kelas, ''), 'jk', coalesce(pr.jenis_kelamin, ''),
        'foto', siakad.foto_of(u.id), 'nomor', pu.nomor) order by k.nama_kelas, pu.urut)
      from siakad.users u
      join siakad.peserta_ujian pu on pu.user_id = u.id and pu.periode_id = p.id
      left join siakad.kelas k on k.id = u.kelas_id
      left join siakad.profil pr on pr.user_id = u.id
      where u.id = any(ids)), '[]'),
    -- jadwal ujian CBT per kelas dalam periode (untuk lembar jadwal)
    'jadwal', coalesce((select jsonb_object_agg(kid, j) from (
        select u.kelas_id kid, jsonb_agg(jsonb_build_object(
          'tanggal', to_char(siakad.waktu_lokal(u.tanggal_mulai), 'YYYY-MM-DD'),
          'hari', siakad.nama_hari(extract(isodow from siakad.waktu_lokal(u.tanggal_mulai))::int),
          'mulai', to_char(siakad.waktu_lokal(u.tanggal_mulai), 'HH24:MI'), 'selesai', to_char(siakad.waktu_lokal(u.tanggal_selesai), 'HH24:MI'),
          'selesai_tgl', to_char(siakad.waktu_lokal(u.tanggal_selesai), 'YYYY-MM-DD'),
          'mapel', coalesce(m.nama_mapel, '-'), 'durasi', u.durasi_menit) order by u.tanggal_mulai) j
        from siakad.ujian u left join siakad.mapel m on m.id = u.mapel_id
        where u.jenis = p.jenis and u.status <> 'NONAKTIF'
          and siakad.waktu_lokal(u.tanggal_mulai)::date between p.tanggal_mulai and p.tanggal_selesai
          and u.kelas_id in (select kelas_id from siakad.users where id = any(ids))
        group by u.kelas_id) z), '{}'));
end $$;
/* =============================================================
 * 05c_hadir_ujian.sql — Daftar hadir & berita acara pelaksanaan ujian
 * - Hadir otomatis: siswa yang membuka/mengerjakan ujian (punya sesi ujian).
 * - Siswa yang tidak hadir dapat diberi keterangan Izin / Sakit / Alpa oleh pengawas.
 * - Berita acara (khusus UTS/UAS): nama pengawas & catatan kejadian.
 * Hak akses sama dengan Monitor ujian: admin, atau guru pemilik ujian.
 * ============================================================= */

-- periode UTS/UAS yang mencakup ujian ini (untuk judul & nomor peserta)
create or replace function siakad.periode_untuk_ujian(u siakad.ujian) returns siakad.periode_ujian
language sql stable set search_path = siakad, extensions, public as $$
  select p.* from siakad.periode_ujian p
  where p.jenis = u.jenis and siakad.waktu_lokal(u.tanggal_mulai)::date between p.tanggal_mulai and p.tanggal_selesai
  order by p.tanggal_mulai desc limit 1
$$;

create or replace function siakad.a_set_keterangan_ujian(d jsonb, s jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare u siakad.ujian := siakad.get_ujian_owned(d ->> 'ujian_id', s);
        uid text := siakad.jtxt(d, 'user_id'); ket text := upper(siakad.jtxt(d, 'keterangan'));
begin
  if uid = '' or not exists (select 1 from siakad.users where id = uid and role = 'siswa') then raise exception 'Siswa tidak ditemukan'; end if;
  if not exists (select 1 from siakad.siswa_kelas(u.kelas_id) where id = uid) then raise exception 'Siswa bukan peserta ujian ini'; end if;
  if exists (select 1 from siakad.sesi_ujian where ujian_id = u.id and user_id = uid and status <> 'RESET') then
    raise exception 'Siswa ini sudah mengikuti ujian (tercatat hadir)';
  end if;
  if ket = '' then
    delete from siakad.hadir_ujian where ujian_id = u.id and user_id = uid;
    return jsonb_build_object('user_id', uid, 'keterangan', '');
  end if;
  if ket not in ('IZIN', 'SAKIT', 'ALPA') then raise exception 'Keterangan harus Izin, Sakit, atau Alpa'; end if;
  insert into siakad.hadir_ujian (ujian_id, user_id, keterangan, catatan, updated_by, updated_at)
  values (u.id, uid, ket, left(siakad.jtxt(d, 'catatan'), 200), s ->> 'id', now())
  on conflict (ujian_id, user_id) do update set keterangan = excluded.keterangan, catatan = excluded.catatan,
    updated_by = excluded.updated_by, updated_at = now();
  return jsonb_build_object('user_id', uid, 'keterangan', ket);
end $$;

create or replace function siakad.a_save_berita_acara(d jsonb, s jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare u siakad.ujian := siakad.get_ujian_owned(d ->> 'ujian_id', s);
begin
  if u.jenis not in ('UTS', 'UAS') then raise exception 'Berita acara hanya untuk ujian UTS atau UAS'; end if;
  if length(siakad.jtxt(d, 'catatan')) > 2000 then raise exception 'Catatan terlalu panjang (maksimal 2000 karakter)'; end if;
  insert into siakad.berita_acara (ujian_id, pengawas, nip_pengawas, catatan, updated_by, updated_at)
  values (u.id, left(siakad.jtxt(d, 'pengawas'), 120), left(siakad.jtxt(d, 'nip_pengawas'), 40), siakad.jtxt(d, 'catatan'), s ->> 'id', now())
  on conflict (ujian_id) do update set pengawas = excluded.pengawas, nip_pengawas = excluded.nip_pengawas,
    catatan = excluded.catatan, updated_by = excluded.updated_by, updated_at = now();
  return jsonb_build_object('ok', true);
end $$;

-- Data lengkap untuk cetak daftar hadir, unduh Excel, dan berita acara
create or replace function siakad.a_daftar_hadir_ujian(d jsonb, s jsonb) returns jsonb
language plpgsql stable set search_path = siakad, extensions, public as $$
declare u siakad.ujian := siakad.get_ujian_owned(coalesce(d ->> 'ujian_id', d ->> 'id'), s);
        p siakad.periode_ujian := siakad.periode_untuk_ujian(u);
        berakhir boolean := now() > u.tanggal_selesai; rows jsonb;
begin
  select coalesce(jsonb_agg(r order by r ->> 'nama'), '[]') into rows from (
    select jsonb_build_object(
      'user_id', st.id, 'nama', st.nama, 'username', st.username,
      'nisn', coalesce(nullif(pr.nisn, ''), st.username),
      'nomor', coalesce(pu.nomor, ''),
      'status', case when x.id is not null then 'HADIR' when h.keterangan is not null then h.keterangan
                     when berakhir then 'TIDAK_HADIR' else 'BELUM' end,
      'status_sesi', coalesce(x.status, ''),
      'mulai', coalesce(to_char(siakad.waktu_lokal(x.waktu_mulai), 'HH24:MI'), ''),
      'selesai', coalesce(to_char(siakad.waktu_lokal(x.waktu_selesai), 'HH24:MI'), ''),
      'catatan', coalesce(h.catatan, '')) r
    from (select id, nama, username from siakad.siswa_kelas(u.kelas_id)
          union select us.id, us.nama, us.username from siakad.sesi_ujian x2 join siakad.users us on us.id = x2.user_id
                where x2.ujian_id = u.id and x2.status <> 'RESET') st
    left join siakad.sesi_ujian x on x.ujian_id = u.id and x.user_id = st.id and x.status <> 'RESET'
    left join siakad.hadir_ujian h on h.ujian_id = u.id and h.user_id = st.id
    left join siakad.profil pr on pr.user_id = st.id
    left join siakad.peserta_ujian pu on pu.periode_id = p.id and pu.user_id = st.id) z;

  return jsonb_build_object(
    'sekolah', siakad.st('nama_sekolah'), 'kepala_sekolah', siakad.st('kepala_sekolah'), 'nip_kepala_sekolah', siakad.st('nip_kepala_sekolah'),
    'tahun_ajaran', siakad.st('tahun_ajaran'), 'semester', siakad.st('semester'),
    'ujian', jsonb_build_object('id', u.id, 'judul', u.judul, 'jenis', u.jenis, 'durasi', u.durasi_menit,
      'mapel', coalesce((select nama_mapel from siakad.mapel where id = u.mapel_id), '-'),
      'kelas', coalesce((select nama_kelas from siakad.kelas where id = u.kelas_id), '-'),
      'guru', coalesce((select nama from siakad.users where id = u.guru_id), ''),
      'tanggal', to_char(siakad.waktu_lokal(u.tanggal_mulai), 'YYYY-MM-DD'),
      'hari', siakad.nama_hari(extract(isodow from siakad.waktu_lokal(u.tanggal_mulai))::int),
      'mulai', to_char(siakad.waktu_lokal(u.tanggal_mulai), 'HH24:MI'),
      'selesai', to_char(siakad.waktu_lokal(u.tanggal_selesai), 'HH24:MI'),
      'selesai_tgl', to_char(siakad.waktu_lokal(u.tanggal_selesai), 'YYYY-MM-DD'),
      'berakhir', berakhir),
    'periode', case when p.id is null then null else siakad.periode_json(p) end,
    'peserta', rows,
    'ringkasan', jsonb_build_object(
      'jumlah', jsonb_array_length(rows),
      'hadir', (select count(*) from jsonb_array_elements(rows) e where e ->> 'status' = 'HADIR'),
      'izin', (select count(*) from jsonb_array_elements(rows) e where e ->> 'status' = 'IZIN'),
      'sakit', (select count(*) from jsonb_array_elements(rows) e where e ->> 'status' = 'SAKIT'),
      'alpa', (select count(*) from jsonb_array_elements(rows) e where e ->> 'status' = 'ALPA'),
      'tanpa_keterangan', (select count(*) from jsonb_array_elements(rows) e where e ->> 'status' in ('TIDAK_HADIR', 'BELUM'))),
    'berita_acara', (select jsonb_build_object('pengawas', b.pengawas, 'nip_pengawas', b.nip_pengawas, 'catatan', b.catatan,
        'diperbarui', siakad.fmt(b.updated_at)) from siakad.berita_acara b where b.ujian_id = u.id));
end $$;
-- =====================================================================
--  LAPORAN: rekap absensi, rekap nilai, laporan terpadu, dashboard
--  Format seragam: { judul, sub, headers:[...], rows:[[...]], chart:{...} }
-- =====================================================================

create or replace function siakad.semester_label() returns text
language sql stable set search_path = siakad, extensions, public as $$
  select coalesce(siakad.st('semester'), '') || ' ' || coalesce(siakad.st('tahun_ajaran'), '')
$$;

/* ---------------- REKAP ABSENSI BULANAN ---------------- */
create or replace function siakad.a_rekap_absensi(d jsonb, s jsonb) returns jsonb
language plpgsql stable set search_path = siakad, extensions, public as $$
declare
  k text := siakad.jtxt(d, 'kelas_id'); m text := nullif(siakad.jtxt(d, 'mapel_id'), '');
  bln text := coalesce(nullif(siakad.jtxt(d, 'bulan'), ''), left(siakad.today(), 7));
  jn text := upper(siakad.jtxt(d, 'jenis')); md text;
  res jsonb;
begin
  if k = '' then raise exception 'Pilih kelas'; end if;
  md := coalesce((select mode_absensi from siakad.kelas where id = k), 'MAPEL');
  -- bawaan mengikuti mode kelas agar absen harian & absen mapel tidak tercampur
  if jn not in ('HARIAN', 'MAPEL', 'SEMUA') then jn := case when md = 'MAPEL' then 'MAPEL' else 'HARIAN' end; end if;
  if jn = 'HARIAN' then m := null; end if;
  with rs as (
    select x.id, x.mapel_id, x.mulai, x.status, x.jenis, row_number() over (order by x.mulai) rn
    from siakad.sesi_absensi x
    where x.kelas_id = k and to_char(x.mulai at time zone siakad.tz(), 'YYYY-MM') = bln and (m is null or x.mapel_id = m)
      and case jn when 'HARIAN' then x.jenis = 'HARIAN' when 'MAPEL' then x.jenis <> 'HARIAN' else true end
  ), siswa as (
    select u.id, u.username, u.nama, coalesce(p.jenis_kelamin, '-') jk, row_number() over (order by u.nama) rn
    from siakad.siswa_kelas(k) u left join siakad.profil p on p.user_id = u.id
  ), cell as (
    select st.id uid, r.rn,
      case when a.status is not null then case a.status when 'Hadir' then 'H' when 'Terlambat' then 'T' when 'Izin' then 'I'
                                              when 'Sakit' then 'S' when 'Alpha' then 'A' else '?' end
           when r.status = 'AKTIF' then '-' else 'A' end kd
    from siswa st cross join rs r
    left join siakad.absensi a on a.sesi_id = r.id and a.user_id = st.id
  ), per as (
    select uid, jsonb_agg(to_jsonb(kd) order by rn) cells,
      count(*) filter (where kd = 'H') h, count(*) filter (where kd = 'T') t, count(*) filter (where kd = 'I') i,
      count(*) filter (where kd = 'S') sk, count(*) filter (where kd = 'A') a
    from cell group by uid
  ), baris as (
    select st.rn, jsonb_build_array(st.rn, st.username, st.nama, st.jk) || coalesce(p.cells, '[]')
      || jsonb_build_array(coalesce(p.h, 0), coalesce(p.t, 0), coalesce(p.i, 0), coalesce(p.sk, 0), coalesce(p.a, 0),
         case when coalesce(p.h + p.t + p.i + p.sk + p.a, 0) > 0
              then to_jsonb(round((p.h + p.t)::numeric / (p.h + p.t + p.i + p.sk + p.a) * 100, 2)) else to_jsonb('-'::text) end) r,
      coalesce(p.h, 0) h, coalesce(p.t, 0) t, coalesce(p.i, 0) i, coalesce(p.sk, 0) sk, coalesce(p.a, 0) a
    from siswa st left join per p on p.uid = st.id
  )
  select jsonb_build_object(
    'judul', 'Rekap Absensi ' || case jn when 'HARIAN' then 'Harian ' when 'MAPEL' then 'per Mapel ' else '' end || coalesce((select nama_kelas from siakad.kelas where id = k), '') || ' – ' || bln,
    'jenis', jn,
    'sub', case when jn = 'HARIAN' then 'Absen harian · ' when m is not null then 'Mapel: ' || coalesce((select nama_mapel from siakad.mapel where id = m), '-') || ' · '
                when jn = 'MAPEL' then 'Semua mapel · ' else 'Absen harian + semua mapel · ' end
           || (select count(*) from rs) || case when jn = 'HARIAN' then ' hari sekolah · setiap kolom = satu hari' else ' pertemuan · setiap kolom = satu sesi absensi (tanggal, jam mulai'
           || case when m is null then ', mapel' else '' end || ')' end || ' · H=Hadir T=Terlambat I=Izin S=Sakit A=Alpha'
           || ' · L: ' || (select count(*) from siswa where jk = 'L') || ', P: ' || (select count(*) from siswa where jk = 'P'),
    'cell_start', 4,
    'headers', jsonb_build_array('No', 'NIS', 'Nama', 'L/P')
      || coalesce((select jsonb_agg(to_jsonb(case when jn = 'HARIAN'
           then left(siakad.nama_hari(extract(isodow from r.mulai at time zone siakad.tz())::int), 3) || E'\n' || to_char(r.mulai at time zone siakad.tz(), 'DD/MM')
           else to_char(r.mulai at time zone siakad.tz(), 'DD/MM HH24:MI')
           || case when m is null then E'\n' || case when r.jenis = 'HARIAN' then 'Harian' else coalesce((select nama_mapel from siakad.mapel where id = r.mapel_id), '-') end else '' end end) order by r.rn) from rs r), '[]')
      || jsonb_build_array('H', 'T', 'I', 'S', 'A', '% Hadir'),
    'rows', coalesce((select jsonb_agg(b.r order by b.rn) from baris b), '[]'),
    'matrix', true, 'sesi_count', (select count(*) from rs),
    'chart', jsonb_build_object('type', 'doughnut', 'labels', jsonb_build_array('Hadir', 'Terlambat', 'Izin', 'Sakit', 'Alpha'),
      'data', (select jsonb_build_array(coalesce(sum(h), 0), coalesce(sum(t), 0), coalesce(sum(i), 0), coalesce(sum(sk), 0), coalesce(sum(a), 0)) from baris)))
  into res;
  return res;
end $$;

/* ---------------- REKAP NILAI (KUIS, UTS, UAS) ---------------- */
create or replace function siakad.a_rekap_nilai(d jsonb, s jsonb) returns jsonb
language plpgsql stable set search_path = siakad, extensions, public as $$
declare
  k text := siakad.jtxt(d, 'kelas_id'); m text := nullif(siakad.jtxt(d, 'mapel_id'), ''); jn text := nullif(siakad.jtxt(d, 'jenis'), '');
  res jsonb;
begin
  if k = '' then raise exception 'Pilih kelas'; end if;
  with ru as (
    select u.id, u.jenis, u.judul,
      row_number() over (order by case u.jenis when 'KUIS_BULANAN' then 1 when 'UTS' then 2 else 3 end, u.tanggal_mulai) rn
    from siakad.ujian u where u.kelas_id = k and (m is null or u.mapel_id = m) and (jn is null or u.jenis = jn) and siakad.in_semester(u.tanggal_mulai)
  ), siswa as (
    select u.id, u.username, u.nama, coalesce(p.jenis_kelamin, '-') jk, row_number() over (order by u.nama) rn
    from siakad.siswa_kelas(k) u left join siakad.profil p on p.user_id = u.id
  ), cell as (
    select st.id uid, r.rn, x.skor from siswa st cross join ru r
    left join siakad.sesi_ujian x on x.ujian_id = r.id and x.user_id = st.id and x.status = 'SELESAI'
  ), per as (
    select uid, jsonb_agg(coalesce(to_jsonb(skor), to_jsonb('-'::text)) order by rn) cells, avg(skor) rata from cell group by uid
  ), kol as (
    select rn, avg(skor) v from cell group by rn
  )
  select jsonb_build_object(
    'judul', 'Rekap Nilai ' || coalesce((select nama_kelas from siakad.kelas where id = k), '')
             || case when m is not null then ' – ' || coalesce((select nama_mapel from siakad.mapel where id = m), '') else '' end,
    'sub', 'Semester ' || siakad.semester_label() || ' · ' || (select count(*) from ru) || ' ujian'
           || ' · L: ' || (select count(*) from siswa where jk = 'L') || ', P: ' || (select count(*) from siswa where jk = 'P'),
    'headers', jsonb_build_array('No', 'NIS', 'Nama', 'L/P')
      || coalesce((select jsonb_agg(to_jsonb(case r.jenis when 'KUIS_BULANAN' then 'Kuis' else r.jenis end || ': ' || r.judul) order by r.rn) from ru r), '[]')
      || jsonb_build_array('Rata-rata'),
    'rows', coalesce((select jsonb_agg(jsonb_build_array(st.rn, st.username, st.nama, st.jk) || coalesce(p.cells, '[]') || jsonb_build_array(siakad.jn(p.rata)) order by st.rn)
      from siswa st left join per p on p.uid = st.id), '[]'),
    'chart', jsonb_build_object('type', 'bar', 'label', 'Rata-rata kelas',
      'labels', coalesce((select jsonb_agg(to_jsonb(r.judul) order by r.rn) from ru r), '[]'),
      'data', coalesce((select jsonb_agg(coalesce(round(kl.v, 2), 0) order by r.rn) from ru r left join kol kl on kl.rn = r.rn), '[]')))
  into res;
  return res;
end $$;

/* ---------------- LAPORAN TERPADU ---------------- */
-- Nilai akhir = rata-rata berbobot komponen yang tersedia (komponen yang belum ada tidak dihitung).
-- Ujian AKTIF yang sudah berakhir tetapi tidak diikuti dinilai 0 (ujian yang dinonaktifkan/dibatalkan tidak).
-- Untuk rapor siswa (p_user diisi), ujian yang nilainya disembunyikan guru tidak ikut dihitung.
create or replace function siakad.compute_terpadu(p_kelas text, p_mapel text, p_user text) returns jsonb
language sql stable set search_path = siakad, extensions, public as $$
  with w as (
    select siakad.num(siakad.st('bobot_hadir')) wh, siakad.num(siakad.st('bobot_kuis')) wk,
           siakad.num(siakad.st('bobot_uts')) wu, siakad.num(siakad.st('bobot_uas')) wa
  ), sesi as (
    -- sumber kehadiran mengikuti mode kelas: HARIAN → absen harian; MAPEL → absen mapel;
    -- KEDUANYA → absen harian untuk "semua mapel", absen mapel untuk mapel tertentu
    select x.id from siakad.sesi_absensi x
    where x.kelas_id = p_kelas and siakad.in_semester(x.mulai)
      and case coalesce((select mode_absensi from siakad.kelas where id = p_kelas), 'MAPEL')
            when 'HARIAN' then x.jenis = 'HARIAN'
            when 'MAPEL' then x.jenis <> 'HARIAN' and (p_mapel is null or x.mapel_id = p_mapel)
            else case when p_mapel is null then x.jenis = 'HARIAN' else x.jenis <> 'HARIAN' and x.mapel_id = p_mapel end
          end
  ), ns as (select count(*)::numeric n from sesi
  ), uj as (
    select id, jenis, tanggal_selesai, status from siakad.ujian
    where kelas_id = p_kelas and (p_mapel is null or mapel_id = p_mapel) and siakad.in_semester(tanggal_mulai)
      and (p_user is null or tampilkan_nilai)
  ), siswa as (
    select * from siakad.siswa_kelas(p_kelas) where p_user is null or id = p_user
  ), hadir as (
    select a.user_id, count(*) filter (where a.status in ('Hadir', 'Terlambat')) h
    from siakad.absensi a where a.sesi_id in (select id from sesi) and (p_user is null or a.user_id = p_user)
    group by a.user_id
  ), nilai as (
    select st.id user_id, uj.jenis,
      case when x.id is not null then x.skor when uj.tanggal_selesai < now() and uj.status = 'AKTIF' then 0 end v
    from siswa st cross join uj
    left join siakad.sesi_ujian x on x.ujian_id = uj.id and x.user_id = st.id and x.status = 'SELESAI'
  ), agg as (
    select user_id, avg(v) filter (where jenis = 'KUIS_BULANAN') kuis, avg(v) filter (where jenis = 'UTS') uts,
           avg(v) filter (where jenis = 'UAS') uas
    from nilai group by user_id
  ), comp as (
    select st.id, st.username, st.nama, coalesce(h.h, 0) jh, (select n from ns) js,
      case when (select n from ns) > 0 then coalesce(h.h, 0) / (select n from ns) * 100 end hadir, a.kuis, a.uts, a.uas
    from siswa st left join hadir h on h.user_id = st.id left join agg a on a.user_id = st.id
  ), fin as (
    select c.*,
      (case when c.hadir is not null and w.wh > 0 then w.wh else 0 end + case when c.kuis is not null and w.wk > 0 then w.wk else 0 end
       + case when c.uts is not null and w.wu > 0 then w.wu else 0 end + case when c.uas is not null and w.wa > 0 then w.wa else 0 end) tw,
      (case when c.hadir is not null and w.wh > 0 then c.hadir * w.wh else 0 end + case when c.kuis is not null and w.wk > 0 then c.kuis * w.wk else 0 end
       + case when c.uts is not null and w.wu > 0 then c.uts * w.wu else 0 end + case when c.uas is not null and w.wa > 0 then c.uas * w.wa else 0 end) tot
    from comp c, w
  )
  select coalesce(jsonb_agg(jsonb_build_object('user_id', id, 'nis', username, 'nama', nama,
      'jk', coalesce((select jenis_kelamin from siakad.profil where user_id = fin.id), '-'), 'jml_hadir', jh, 'jml_sesi', js,
      'hadir', siakad.r2(hadir), 'kuis', siakad.r2(kuis), 'uts', siakad.r2(uts), 'uas', siakad.r2(uas),
      'akhir', siakad.r2(case when tw > 0 then tot / tw end), 'predikat', siakad.predikat(case when tw > 0 then tot / tw end)) order by nama), '[]')
  from fin
$$;

create or replace function siakad.a_laporan_terpadu(d jsonb, s jsonb) returns jsonb
language plpgsql stable set search_path = siakad, extensions, public as $$
declare k text := siakad.jtxt(d, 'kelas_id'); m text := nullif(siakad.jtxt(d, 'mapel_id'), ''); data jsonb;
begin
  if k = '' then raise exception 'Pilih kelas'; end if;
  data := siakad.compute_terpadu(k, m, null);
  return jsonb_build_object(
    'judul', 'Laporan Terpadu ' || coalesce((select nama_kelas from siakad.kelas where id = k), '') ||
             case when m is not null then ' – ' || coalesce((select nama_mapel from siakad.mapel where id = m), '') else ' – Semua Mapel' end,
    'sub', 'Semester ' || siakad.semester_label() || ' · Kehadiran dari ' ||
           case coalesce((select mode_absensi from siakad.kelas where id = k), 'MAPEL') when 'HARIAN' then 'absen harian'
                when 'MAPEL' then 'absen per mapel' else case when m is null then 'absen harian' else 'absen mapel ini' end end ||
           ' · Bobot: Kehadiran ' || siakad.st('bobot_hadir') || '%, Kuis ' || siakad.st('bobot_kuis') ||
           '%, UTS ' || siakad.st('bobot_uts') || '%, UAS ' || siakad.st('bobot_uas') || '%'
           || ' · L: ' || (select count(*) from jsonb_array_elements(data) v where v ->> 'jk' = 'L') || ', P: ' || (select count(*) from jsonb_array_elements(data) v where v ->> 'jk' = 'P'),
    'headers', jsonb_build_array('No', 'NIS', 'Nama', 'L/P', 'Hadir', '% Kehadiran', 'Rata Kuis', 'UTS', 'UAS', 'Nilai Akhir', 'Predikat'),
    'rows', coalesce((select jsonb_agg(jsonb_build_array(e.ord, e.v ->> 'nis', e.v ->> 'nama', e.v ->> 'jk', (e.v ->> 'jml_hadir') || '/' || (e.v ->> 'jml_sesi'),
        siakad.jn((e.v ->> 'hadir')::numeric), siakad.jn((e.v ->> 'kuis')::numeric), siakad.jn((e.v ->> 'uts')::numeric),
        siakad.jn((e.v ->> 'uas')::numeric), siakad.jn((e.v ->> 'akhir')::numeric), e.v ->> 'predikat') order by e.ord)
      from jsonb_array_elements(data) with ordinality e(v, ord)), '[]'),
    'chart', jsonb_build_object('type', 'doughnut',
      'labels', jsonb_build_array('A (≥90)', 'B (80–89)', 'C (70–79)', 'D (60–69)', 'E (<60)'),
      'data', (select jsonb_build_array(count(*) filter (where v ->> 'predikat' = 'A'), count(*) filter (where v ->> 'predikat' = 'B'),
          count(*) filter (where v ->> 'predikat' = 'C'), count(*) filter (where v ->> 'predikat' = 'D'), count(*) filter (where v ->> 'predikat' = 'E'))
        from jsonb_array_elements(data) v)));
end $$;

/* ---------------- DASHBOARD GURU ---------------- */
create or replace function siakad.a_dashboard_guru(d jsonb, s jsonb) returns jsonb
language plpgsql stable set search_path = siakad, extensions, public as $$
declare uj jsonb := siakad.a_list_ujian('{}', s); aktif jsonb;
begin
  select coalesce(jsonb_agg(e), '[]') into aktif from jsonb_array_elements(uj) e where e ->> 'fase' = 'BERLANGSUNG';
  return jsonb_build_object(
    'sesi', coalesce((select jsonb_agg(jsonb_build_object('id', x.id,
        'kelas', (select nama_kelas from siakad.kelas where id = x.kelas_id), 'mapel', siakad.nama_sesi(x),
        'jam', siakad.fmt_hm(x.mulai) || '–' || siakad.fmt_hm(x.selesai), 'metode', x.metode, 'status', siakad.sesi_status(x),
        'hadir', (select count(*) from siakad.absensi a where a.sesi_id = x.id and a.status in ('Hadir', 'Terlambat')),
        'total', siakad.jumlah_siswa(x.kelas_id)) order by x.mulai)
      from siakad.sesi_absensi x
      where (s ->> 'role' = 'admin' or x.guru_id = s ->> 'id' or (x.jenis = 'HARIAN' and siakad.boleh_harian(s, x.kelas_id)))
        and x.mulai >= (siakad.today()::date)::timestamp at time zone siakad.tz()), '[]'),
    'ujian_aktif', aktif,
    'ujian_total', jsonb_array_length(uj),
    'terkunci', coalesce((select sum((e ->> 'terkunci')::int) from jsonb_array_elements(aktif) e), 0),
    'soal', (select count(*) from siakad.bank_soal));
end $$;

/* ---------------- LAPORAN SISWA ---------------- */
create or replace function siakad.a_laporan_siswa(d jsonb, s jsonb) returns jsonb
language plpgsql stable set search_path = siakad, extensions, public as $$
declare k text := s ->> 'kelas_id'; uid text := s ->> 'id'; nilai jsonb; rapor jsonb := '[]'; res jsonb;
begin
  select coalesce(jsonb_agg(jsonb_build_object('judul', u.judul, 'jenis', u.jenis,
      'mapel', coalesce((select nama_mapel from siakad.mapel where id = u.mapel_id), '-'), 'skor', x.skor, 'tanggal', siakad.fmt(x.waktu_selesai))
      order by x.waktu_selesai), '[]')
  into nilai
  from siakad.sesi_ujian x join siakad.ujian u on u.id = x.ujian_id and u.tampilkan_nilai
  where x.user_id = uid and x.status = 'SELESAI';

  if not siakad.jbool(d, 'ringan') then
    select coalesce(jsonb_agg(jsonb_build_object('mapel', coalesce(m.nama_mapel, '-'),
        'hadir', t -> 'hadir', 'kuis', t -> 'kuis', 'uts', t -> 'uts', 'uas', t -> 'uas', 'akhir', t -> 'akhir',
        'predikat', coalesce(t ->> 'predikat', '-')) order by coalesce(m.nama_mapel, '-')), '[]')
    into rapor
    from (select distinct mapel_id from (
            select mapel_id from siakad.sesi_absensi where kelas_id = k and siakad.in_semester(mulai)
            union select mapel_id from siakad.ujian where kelas_id = k and siakad.in_semester(tanggal_mulai)) z
          where mapel_id is not null) mm
    left join siakad.mapel m on m.id = mm.mapel_id
    cross join lateral (select siakad.compute_terpadu(k, mm.mapel_id, uid) -> 0 t) tt;
  end if;

  with ab as (
    select siakad.fmt_d(x.mulai) tanggal, to_char(x.mulai at time zone siakad.tz(), 'YYYY-MM') bulan, siakad.fmt_hm(a.waktu) jam, a.waktu,
      siakad.nama_sesi(x) mapel, a.status, coalesce(a.metode, '') metode,
      siakad.in_semester(x.mulai) sem
    from siakad.absensi a join siakad.sesi_absensi x on x.id = a.sesi_id and x.kelas_id = k
    where a.user_id = uid
  )
  select jsonb_build_object(
    'semester', siakad.semester_label(),
    'ringkas', jsonb_build_object(
      'persen_hadir', (select case when count(*) > 0 then round(count(*) filter (where status in ('Hadir', 'Terlambat'))::numeric / count(*) * 100, 2) end from ab where sem),
      'pertemuan', (select count(*) from ab where sem),
      'rata_nilai', (select round(avg((e ->> 'skor')::numeric), 2) from jsonb_array_elements(nilai) e),
      'jml_ujian', jsonb_array_length(nilai)),
    'absensi', coalesce((select jsonb_agg(jsonb_build_object('tanggal', tanggal, 'jam', jam, 'mapel', mapel, 'status', status, 'metode', metode) order by waktu desc)
      from (select * from ab order by waktu desc limit 100) z), '[]'),
    'bulanan', coalesce((select jsonb_agg(jsonb_build_object('bulan', bulan, 'hadir', h, 'total', n, 'persen', round(h::numeric / n * 100, 2)) order by bulan)
      from (select bulan, count(*) n, count(*) filter (where status in ('Hadir', 'Terlambat')) h from ab group by bulan order by bulan desc limit 6) z), '[]'),
    'nilai', nilai,
    'rapor', rapor)
  into res;
  return res;
end $$;

create or replace function siakad.a_beranda_siswa(d jsonb, s jsonb) returns jsonb
language plpgsql stable set search_path = siakad, extensions, public as $$
declare l jsonb := siakad.a_laporan_siswa('{"ringan":true}', s);
begin
  return jsonb_build_object('sesi', siakad.a_sesi_aktif_siswa(d, s), 'ujian', siakad.a_ujian_siswa(d, s), 'jadwal', siakad.jadwal_siswa_hari_ini(s),
    'ringkas', l -> 'ringkas', 'nilai', l -> 'nilai', 'semester', l -> 'semester');
end $$;
-- =====================================================================
--  LAPORAN TAMBAHAN: Rekap Harian Sekolah · Keterlaksanaan Jam Pelajaran
-- =====================================================================

/* ---------------- REKAP HARIAN SEKOLAH (satu tanggal, semua kelas) ---------------- */
create or replace function siakad.a_rekap_harian_sekolah(d jsonb, s jsonb) returns jsonb
language plpgsql stable set search_path = siakad, extensions, public as $$
declare tgl date; semua boolean; res jsonb; lb text;
begin
  begin tgl := coalesce(nullif(d ->> 'tanggal', '')::date, siakad.today()::date); exception when others then raise exception 'Tanggal tidak valid'; end;
  semua := s ->> 'role' = 'admin' or exists (select 1 from siakad.users where id = s ->> 'id' and piket);
  lb := siakad.alasan_libur(tgl);
  with kl as (
    select k.*, coalesce(g.nama, '-') wali, siakad.jumlah_siswa(k.id) total, row_number() over (order by k.nama_kelas) rn
    from siakad.kelas k left join siakad.users g on g.id = k.wali_kelas_id
    where semua or k.wali_kelas_id = s ->> 'id'
  ), x as (
    select kl.id kid, sx.id sid, sx.status sst, sx.selesai,
      count(a.*) filter (where a.status = 'Hadir') h, count(a.*) filter (where a.status = 'Terlambat') t,
      count(a.*) filter (where a.status = 'Izin') i, count(a.*) filter (where a.status = 'Sakit') sk,
      count(a.*) filter (where a.status = 'Alpha') al, count(a.*) n
    from kl left join siakad.sesi_absensi sx on sx.kelas_id = kl.id and sx.jenis = 'HARIAN' and sx.tanggal = tgl
    left join siakad.absensi a on a.sesi_id = sx.id
    group by kl.id, sx.id, sx.status, sx.selesai
  ), b as (
    select kl.rn, kl.nama_kelas, kl.wali, kl.total, kl.mode_absensi, x.*,
      case when kl.mode_absensi = 'MAPEL' then 'Absen per mapel'
           when x.sid is null then case when lb is not null then 'Libur' when tgl < siakad.today()::date then 'Tidak dibuka' else 'Belum dibuka' end
           when x.sst = 'SELESAI' then 'Ditutup' when now() > x.selesai then 'Lewat batas' else 'Dibuka' end ket
    from kl join x on x.kid = kl.id
  )
  select jsonb_build_object(
    'judul', 'Rekap Absen Harian Sekolah – ' || siakad.nama_hari(extract(isodow from tgl)::int) || ', ' || to_char(tgl, 'DD-MM-YYYY'),
    'sub', coalesce(lb || ' · ', '') || 'Jam masuk ' || coalesce(siakad.st('jam_masuk'), '-') || ' · ' ||
           (select count(*) from b where sid is not null) || ' dari ' || (select count(*) from b where mode_absensi <> 'MAPEL') || ' kelas absen harian sudah dibuka',
    'headers', jsonb_build_array('No', 'Kelas', 'Wali Kelas', 'Siswa', 'H', 'T', 'I', 'S', 'A', 'Belum', '% Hadir', 'Keterangan'),
    'rows', coalesce((select jsonb_agg(jsonb_build_array(b.rn, b.nama_kelas, b.wali, b.total,
        case when b.mode_absensi = 'MAPEL' then to_jsonb('-'::text) else to_jsonb(b.h) end, case when b.mode_absensi = 'MAPEL' then to_jsonb('-'::text) else to_jsonb(b.t) end,
        case when b.mode_absensi = 'MAPEL' then to_jsonb('-'::text) else to_jsonb(b.i) end, case when b.mode_absensi = 'MAPEL' then to_jsonb('-'::text) else to_jsonb(b.sk) end,
        case when b.mode_absensi = 'MAPEL' then to_jsonb('-'::text) else to_jsonb(b.al) end,
        case when b.sid is null then to_jsonb('-'::text) else to_jsonb(greatest(0, b.total - b.n)) end,
        case when b.sid is null or b.total = 0 then to_jsonb('-'::text) else to_jsonb(round((b.h + b.t)::numeric / b.total * 100, 1)) end, b.ket) order by b.rn) from b), '[]')
      || coalesce((select jsonb_build_array(jsonb_build_array('', 'TOTAL (kelas yang dibuka)', '', sum(total) filter (where sid is not null), sum(h), sum(t), sum(i), sum(sk), sum(al),
        sum(greatest(0, total - n)) filter (where sid is not null),
        case when sum(total) filter (where sid is not null) > 0 then round(sum(h + t)::numeric / sum(total) filter (where sid is not null) * 100, 1) end, ''))
        from b having count(*) filter (where sid is not null) > 0), '[]'),
    'chart', jsonb_build_object('type', 'doughnut', 'labels', jsonb_build_array('Hadir', 'Terlambat', 'Izin', 'Sakit', 'Alpha'),
      'data', (select jsonb_build_array(coalesce(sum(h), 0), coalesce(sum(t), 0), coalesce(sum(i), 0), coalesce(sum(sk), 0), coalesce(sum(al), 0)) from b)))
  into res;
  return res;
end $$;

/* ---------------- KETERLAKSANAAN JAM PELAJARAN ----------------
 * Setiap jadwal pada setiap hari sekolah (bukan libur) dalam rentang tanggal dianggap "terjadwal".
 * Terlaksana  = ada sesi absen mapel untuk jadwal itu (atau sesi manual kelas+mapel yang sama di tanggal itu).
 * Digantikan  = sesi dibuka guru lain.   Tidak dibuka = tidak ada sesi sama sekali.
 * Kelas bermode "Absen harian" tidak dihitung. Jam pelajaran hari ini dihitung setelah jamnya selesai. */
create or replace function siakad.a_keterlaksanaan(d jsonb, s jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare
  t1 date; t2 date; hari_ini date := siakad.today()::date; jam_kini text := to_char(now() at time zone siakad.tz(), 'HH24:MI');
  g text := nullif(siakad.jtxt(d, 'guru_id'), ''); k text := nullif(siakad.jtxt(d, 'kelas_id'), '');
  rinci boolean := siakad.jtxt(d, 'tampilan') = 'rincian'; semua_status boolean := siakad.jbool(d, 'semua_status');
  res jsonb; ket text; sm1 date; sm2 date;
begin
  begin sm1 := nullif(siakad.st('semester_mulai'), '')::date; exception when others then sm1 := null; end;
  begin sm2 := nullif(siakad.st('semester_selesai'), '')::date; exception when others then sm2 := null; end;
  begin
    t1 := coalesce(nullif(d ->> 'dari', '')::date, date_trunc('month', hari_ini)::date);
    t2 := least(coalesce(nullif(d ->> 'sampai', '')::date, hari_ini), hari_ini);
  exception when others then raise exception 'Tanggal tidak valid'; end;
  if t2 < t1 then raise exception 'Tanggal akhir harus sama atau setelah tanggal awal'; end if;
  if t2 - t1 > 186 then raise exception 'Rentang maksimal 6 bulan'; end if;
  if s ->> 'role' = 'guru' then g := s ->> 'id'; end if;   -- guru hanya melihat dirinya sendiri
  ket := to_char(t1, 'DD-MM-YYYY') || ' s/d ' || to_char(t2, 'DD-MM-YYYY') ||
         coalesce(' · Guru: ' || (select nama from siakad.users where id = g), '') || coalesce(' · Kelas: ' || (select nama_kelas from siakad.kelas where id = k), '');
  create temp table if not exists _klj (t date, jid text, kelas text, mapel text, guru_id text, guru text, jam text, status text, pembuka text) on commit drop;
  truncate _klj;
  insert into _klj
  select o.t, o.id, o.kelas, o.mapel, o.guru_id, o.guru, o.jam_mulai || '–' || o.jam_selesai,
    case when x.id is null then 'Tidak dibuka' when coalesce(x.guru_id, '') <> coalesce(o.guru_id, '') then 'Digantikan' else 'Terlaksana' end,
    coalesce((select nama from siakad.users where id = x.guru_id), '')
  from (
    select tg.t, j.id, j.kelas_id, j.mapel_id, j.guru_id, j.jam_mulai, j.jam_selesai, kl.nama_kelas kelas,
      coalesce(mp.nama_mapel, '-') mapel, coalesce(gu.nama, 'Tanpa guru') guru
    from (select gs::date t from generate_series(t1, t2, interval '1 day') gs) tg
    join siakad.jadwal j on j.hari = extract(isodow from tg.t)::int and j.tahun_ajaran = siakad.ta_aktif() and j.semester = siakad.sem_aktif()
    join siakad.kelas kl on kl.id = j.kelas_id and kl.mode_absensi <> 'HARIAN'
    left join siakad.mapel mp on mp.id = j.mapel_id
    left join siakad.users gu on gu.id = j.guru_id
    where siakad.alasan_libur(tg.t) is null
      and (sm1 is null or tg.t >= sm1) and (sm2 is null or tg.t <= sm2)
      and (tg.t < hari_ini or j.jam_selesai <= jam_kini)
      and (g is null or j.guru_id = g) and (k is null or j.kelas_id = k)
  ) o
  left join lateral (
    select sx.id, sx.guru_id from siakad.sesi_absensi sx
    where sx.kelas_id = o.kelas_id and sx.jenis <> 'HARIAN' and coalesce(sx.tanggal, (sx.mulai at time zone siakad.tz())::date) = o.t
      and (sx.jadwal_id = o.id or (sx.jadwal_id is null and sx.mapel_id = o.mapel_id))
    order by (sx.jadwal_id = o.id) desc nulls last limit 1
  ) x on true;

  if rinci then
    select jsonb_build_object(
      'judul', 'Rincian Keterlaksanaan Jam Pelajaran', 'sub', ket || ' · ' || case when semua_status then 'semua jam pelajaran' else 'hanya jam yang tidak dibuka / digantikan' end,
      'headers', jsonb_build_array('No', 'Tanggal', 'Hari', 'Jam', 'Kelas', 'Mapel', 'Guru', 'Status', 'Dibuka oleh'),
      'badge_col', 7,
      'rows', coalesce((select jsonb_agg(jsonb_build_array(z.rn, to_char(z.t, 'DD-MM-YYYY'), siakad.nama_hari(extract(isodow from z.t)::int), z.jam, z.kelas, z.mapel, z.guru, z.status,
          case when z.status = 'Tidak dibuka' then '-' else z.pembuka end) order by z.rn)
        from (select *, row_number() over (order by t, jam, kelas) rn from _klj where semua_status or status <> 'Terlaksana') z), '[]'))
    into res;
  else
    select jsonb_build_object(
      'judul', 'Keterlaksanaan Jam Pelajaran per Guru', 'sub', ket || ' · hari libur & kelas bermode absen harian tidak dihitung',
      'headers', jsonb_build_array('No', 'Guru', 'Terjadwal', 'Diajar sendiri', 'Digantikan', 'Tidak dibuka', '% Terlaksana'),
      'rows', coalesce((select jsonb_agg(jsonb_build_array(z.rn, z.guru, z.n, z.sendiri, z.ganti, z.tidak,
          case when z.n > 0 then round((z.sendiri + z.ganti)::numeric / z.n * 100, 1) end) order by z.rn)
        from (select guru, count(*) n, count(*) filter (where status = 'Terlaksana') sendiri, count(*) filter (where status = 'Digantikan') ganti,
                count(*) filter (where status = 'Tidak dibuka') tidak, row_number() over (order by guru) rn
              from _klj group by guru) z), '[]')
        || coalesce((select jsonb_build_array(jsonb_build_array('', 'TOTAL', count(*), count(*) filter (where status = 'Terlaksana'), count(*) filter (where status = 'Digantikan'),
             count(*) filter (where status = 'Tidak dibuka'), round(count(*) filter (where status <> 'Tidak dibuka')::numeric / count(*) * 100, 1)))
           from _klj having count(*) > 0), '[]'),
      'chart', jsonb_build_object('type', 'bar', 'label', '% terlaksana',
        'labels', coalesce((select jsonb_agg(guru order by guru) from (select distinct guru from _klj) z), '[]'),
        'data', coalesce((select jsonb_agg(p order by guru) from (select guru, round(count(*) filter (where status <> 'Tidak dibuka')::numeric / count(*) * 100, 1) p from _klj group by guru) z), '[]')))
    into res;
  end if;
  return res;
end $$;
/* =============================================================
 * 06c_keepalive.sql — Penjaga server (keepalive)
 * Supabase paket gratis menjeda proyek yang sepi aktivitas database selama 7 hari.
 * Aksi publik "ping" menulis satu baris penanda (transaksi nyata di database),
 * dipanggil terjadwal oleh GitHub Actions (.github/workflows/keepalive.yml)
 * atau layanan cron luar (cron-job.org). Tidak membuka data apa pun.
 * ============================================================= */
-- tabel siakad.heartbeat ada di 01_schema.sql (dibaca juga oleh halaman Pengaturan)

create or replace function siakad.a_ping(d jsonb) returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare h siakad.heartbeat;
begin
  insert into siakad.heartbeat (id, terakhir, jumlah, sumber)
  values (1, now(), 1, left(coalesce(nullif(d ->> 'sumber', ''), 'ping'), 40))
  on conflict (id) do update set terakhir = now(), jumlah = siakad.heartbeat.jumlah + 1, sumber = excluded.sumber
    where siakad.heartbeat.terakhir < now() - interval '1 minute';   -- cegah tulis berulang bila dipanggil bertubi-tubi
  select * into h from siakad.heartbeat where id = 1;
  return jsonb_build_object('pong', true, 'terakhir', h.terakhir, 'jumlah', h.jumlah);
end $$;
-- =====================================================================
--  TUGAS OTOMATIS + PINTU API + HAK AKSES
-- =====================================================================

-- Menutup sesi absensi kedaluwarsa (Alpha otomatis), mengumpulkan ujian yang lewat waktu,
-- membersihkan sesi login lama. Dijalankan pg_cron tiap 5 menit dan/atau otomatis saat aplikasi dipakai.
create or replace function siakad.job_rutin() returns jsonb
language plpgsql volatile set search_path = siakad, extensions, public as $$
declare r record; n_sesi int := 0; n_ujian int := 0; g jsonb;
begin
  for r in select id from siakad.sesi_absensi where status = 'AKTIF' and selesai < now() loop
    perform siakad.finalize_sesi(r.id);
    n_sesi := n_sesi + 1;
  end loop;
  for r in select * from siakad.sesi_ujian where status in ('BERLANGSUNG', 'DIKUNCI') and batas_waktu + interval '2 minutes' < now() for update skip locked loop
    g := siakad.grade(r.urutan, r.jawaban, r.nilai_esai);
    update siakad.sesi_ujian set skor = (g ->> 'skor')::numeric, status = 'SELESAI', waktu_selesai = now() where id = r.id;
    n_ujian := n_ujian + 1;
  end loop;
  delete from siakad.sesi_login where kedaluwarsa < now() - interval '1 day';
  delete from siakad.login_gagal where sampai < now() - interval '1 day';
  delete from siakad.audit_log where waktu < now() - interval '400 days';
  update siakad.pengaturan set value = to_char(now() at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"') where key = 'job_terakhir';
  return jsonb_build_object('sesi_ditutup', n_sesi, 'ujian_dikumpulkan', n_ujian);
end $$;

-- Versi "malas": jalan paling sering tiap 2 menit, dipicu oleh permintaan API (cadangan bila pg_cron tidak aktif)
create or replace function siakad.job_rutin_lazy() returns void
language plpgsql volatile set search_path = siakad, extensions, public as $$
begin
  if now() - coalesce(nullif(siakad.st('job_terakhir'), '')::timestamptz, 'epoch'::timestamptz) > interval '2 minutes'
     and pg_try_advisory_xact_lock(7741001) then
    begin
      perform siakad.job_rutin();
    exception when others then
      raise warning 'job_rutin gagal: %', sqlerrm;
    end;
  end if;
end $$;

-- =====================================================================
--  public.api(p_token, p_action, p_data)  ← SATU-SATUNYA fungsi yang bisa dipanggil dari internet
--  Dipanggil: POST https://<project>.supabase.co/rest/v1/rpc/api
--  Hasil selalu: {"ok":true,"data":...}  atau  {"ok":false,"error":"...","code":"AUTH|GANTI_PW"}
-- =====================================================================
create or replace function public.api(p_token text default null, p_action text default null, p_data jsonb default '{}'::jsonb)
returns jsonb
language plpgsql volatile security definer
set search_path = siakad, extensions, public
as $$
declare
  d jsonb := coalesce(p_data, '{}'::jsonb);
  s jsonb; r jsonb; roles text[];
  A  constant text[] := array['admin'];
  AG constant text[] := array['admin', 'guru'];
  SW constant text[] := array['siswa'];
  AL constant text[] := array['admin', 'guru', 'siswa'];
begin
  perform siakad.job_rutin_lazy();

  -- aksi tanpa login
  if p_action = 'publicInfo' then return jsonb_build_object('ok', true, 'data', siakad.a_public_info()); end if;
  if p_action = 'logo' then return jsonb_build_object('ok', true, 'data', siakad.a_get_logo()); end if;
  if p_action = 'ping' then return jsonb_build_object('ok', true, 'data', siakad.a_ping(coalesce(p_data, '{}'::jsonb))); end if;
  if p_action = 'login' then
    r := siakad.a_login(d);
    if r ? '__error' then return jsonb_build_object('ok', false, 'error', r ->> '__error'); end if;
    return jsonb_build_object('ok', true, 'data', r);
  end if;

  s := siakad.auth(p_token);

  roles := case p_action
    when 'getProfil' then AL when 'saveProfil' then AL
    when 'saveFoto' then A when 'importFoto' then A
    when 'rekapHarianSekolah' then AG when 'keterlaksanaan' then AG
    when 'listJadwal' then AG when 'saveJadwal' then A when 'hapusJadwal' then A when 'importJadwal' then A when 'kosongkanJadwal' then A
    when 'jadwalHariIni' then AG when 'mulaiJadwal' then AG
    when 'bukaHarian' then AG when 'harianHariIni' then AG when 'setModeKelas' then AG when 'scanKartuHarian' then AG
    when 'listLibur' then AG when 'saveLibur' then A when 'hapusLibur' then A
    when 'kartuSiswa' then AG when 'gantiKartu' then A when 'scanKartu' then AG
    when 'logout' then AL when 'me' then AL when 'changePassword' then AL when 'serverTime' then AL when 'masterData' then AL when 'getSettings' then AL
    when 'listUsers' then AG when 'saveUser' then A when 'deleteUser' then A when 'importUsers' then A
    when 'saveKelas' then A when 'deleteKelas' then A when 'saveMapel' then A when 'deleteMapel' then A
    when 'saveSettings' then A when 'saveLogo' then A when 'resetFace' then A when 'hapusWajah' then A when 'dashboardAdmin' then A
    when 'auditLog' then A when 'backupData' then A when 'restoreData' then A
    when 'openSesi' then AG when 'closeSesi' then AG when 'hapusSesi' then AG when 'getQr' then AG when 'listSesi' then AG
    when 'detailSesi' then AG when 'setStatusAbsensi' then AG when 'kioskWajah' then AG
    when 'sesiAktifSiswa' then SW when 'scanQr' then SW when 'absenWajah' then SW
    when 'faceStatus' then SW when 'registerFace' then SW
    when 'listSoal' then AG when 'saveSoal' then AG when 'deleteSoal' then AG when 'importSoal' then AG when 'pindahTingkatSoal' then AG when 'hitungSoal' then AG when 'daftarHadirUjian' then AG when 'setKeteranganUjian' then AG when 'saveBeritaAcara' then AG when 'listPeriodeUjian' then AG when 'savePeriodeUjian' then A when 'hapusPeriodeUjian' then A when 'kartuUjian' then AG
    when 'listUjian' then AG when 'saveUjian' then AG when 'deleteUjian' then AG when 'setStatusUjian' then AG
    when 'monitorUjian' then AG when 'unlockSesiUjian' then AG when 'resetSesiUjian' then AG when 'addTimeUjian' then AG
    when 'listEsai' then AG when 'nilaiEsai' then AG
    when 'ujianSiswa' then SW when 'startUjian' then SW when 'saveJawaban' then SW when 'logPelanggaran' then SW
    when 'cekStatusUjian' then SW when 'submitUjian' then SW
    when 'dashboardGuru' then AG when 'rekapAbsensi' then AG when 'rekapNilai' then AG when 'laporanTerpadu' then AG
    when 'laporanSiswa' then SW when 'berandaSiswa' then SW
    else null end;
  if roles is null then raise exception 'Aksi tidak dikenal: %', p_action; end if;
  if not (s ->> 'role' = any (roles)) then raise exception 'Anda tidak memiliki akses untuk fitur ini'; end if;
  if (s ->> 'wajib_ganti_pw')::boolean and p_action not in ('me', 'changePassword', 'logout', 'serverTime', 'getSettings', 'masterData') then
    raise exception 'Anda wajib mengganti password terlebih dahulu' using errcode = 'P0403';
  end if;

  case p_action
    when 'rekapHarianSekolah' then r := siakad.a_rekap_harian_sekolah(d, s);
    when 'keterlaksanaan' then r := siakad.a_keterlaksanaan(d, s);
    when 'listJadwal' then r := siakad.a_list_jadwal(d, s);
    when 'saveJadwal' then r := siakad.a_save_jadwal(d, s);
    when 'hapusJadwal' then r := siakad.a_hapus_jadwal(d, s);
    when 'importJadwal' then r := siakad.a_import_jadwal(d, s);
    when 'kosongkanJadwal' then r := siakad.a_kosongkan_jadwal(d, s);
    when 'jadwalHariIni' then r := siakad.a_jadwal_hari_ini(d, s);
    when 'mulaiJadwal' then r := siakad.a_mulai_jadwal(d, s);
    when 'bukaHarian' then r := siakad.a_buka_harian(d, s);
    when 'harianHariIni' then r := siakad.a_harian_hari_ini(d, s);
    when 'setModeKelas' then r := siakad.a_set_mode_kelas(d, s);
    when 'scanKartuHarian' then r := siakad.a_scan_kartu_harian(d, s);
    when 'listLibur' then r := siakad.a_list_libur(d, s);
    when 'saveLibur' then r := siakad.a_save_libur(d, s);
    when 'hapusLibur' then r := siakad.a_hapus_libur(d, s);
    when 'saveFoto' then r := siakad.a_save_foto(d, s);
    when 'importFoto' then r := siakad.a_import_foto(d, s);
    when 'kartuSiswa' then r := siakad.a_kartu_siswa(d, s);
    when 'gantiKartu' then r := siakad.a_ganti_kartu(d, s);
    when 'scanKartu' then r := siakad.a_scan_kartu(d, s);
    when 'getProfil' then r := siakad.a_get_profil(d, s);
    when 'saveProfil' then r := siakad.a_save_profil(d, s);
    when 'logout' then r := siakad.a_logout(d, s);
    when 'me' then r := siakad.a_me(d, s);
    when 'changePassword' then r := siakad.a_change_password(d, s);
    when 'serverTime' then r := jsonb_build_object('server_ms', siakad.ms(now()));
    when 'masterData' then r := siakad.a_master_data(d, s);
    when 'pindahTingkatSoal' then r := siakad.a_pindah_tingkat_soal(d, s);
    when 'hitungSoal' then r := siakad.a_hitung_soal(d, s);
    when 'daftarHadirUjian' then r := siakad.a_daftar_hadir_ujian(d, s);
    when 'setKeteranganUjian' then r := siakad.a_set_keterangan_ujian(d, s);
    when 'saveBeritaAcara' then r := siakad.a_save_berita_acara(d, s);
    when 'listPeriodeUjian' then r := siakad.a_list_periode_ujian(d, s);
    when 'savePeriodeUjian' then r := siakad.a_save_periode_ujian(d, s);
    when 'hapusPeriodeUjian' then r := siakad.a_hapus_periode_ujian(d, s);
    when 'kartuUjian' then r := siakad.a_kartu_ujian(d, s);
    when 'getSettings' then r := siakad.a_get_settings(d, s);
    when 'listUsers' then r := siakad.a_list_users(d, s);
    when 'saveUser' then r := siakad.a_save_user(d, s);
    when 'deleteUser' then r := siakad.a_delete_user(d, s);
    when 'importUsers' then r := siakad.a_import_users(d, s);
    when 'saveKelas' then r := siakad.a_save_kelas(d, s);
    when 'deleteKelas' then r := siakad.a_delete_kelas(d, s);
    when 'saveMapel' then r := siakad.a_save_mapel(d, s);
    when 'deleteMapel' then r := siakad.a_delete_mapel(d, s);
    when 'saveSettings' then r := siakad.a_save_settings(d, s);
    when 'saveLogo' then r := siakad.a_save_logo(d, s);
    when 'resetFace' then r := siakad.a_reset_face(d, s);
    when 'hapusWajah' then r := siakad.a_hapus_wajah(d, s);
    when 'dashboardAdmin' then r := siakad.a_dashboard_admin(d, s);
    when 'auditLog' then r := siakad.a_audit_log(d, s);
    when 'backupData' then r := siakad.a_backup_data(d, s);
    when 'restoreData' then r := siakad.a_restore_data(d, s);
    when 'openSesi' then r := siakad.a_open_sesi(d, s);
    when 'closeSesi' then r := siakad.a_close_sesi(d, s);
    when 'hapusSesi' then r := siakad.a_hapus_sesi(d, s);
    when 'getQr' then r := siakad.a_get_qr(d, s);
    when 'listSesi' then r := siakad.a_list_sesi(d, s);
    when 'detailSesi' then r := siakad.a_detail_sesi(d, s);
    when 'setStatusAbsensi' then r := siakad.a_set_status_absensi(d, s);
    when 'kioskWajah' then r := siakad.a_kiosk_wajah(d, s);
    when 'sesiAktifSiswa' then r := siakad.a_sesi_aktif_siswa(d, s);
    when 'scanQr' then r := siakad.a_scan_qr(d, s);
    when 'absenWajah' then r := siakad.a_absen_wajah(d, s);
    when 'faceStatus' then r := siakad.a_face_status(d, s);
    when 'registerFace' then r := siakad.a_register_face(d, s);
    when 'listSoal' then r := siakad.a_list_soal(d, s);
    when 'saveSoal' then r := siakad.a_save_soal(d, s);
    when 'deleteSoal' then r := siakad.a_delete_soal(d, s);
    when 'importSoal' then r := siakad.a_import_soal(d, s);
    when 'listUjian' then r := siakad.a_list_ujian(d, s);
    when 'saveUjian' then r := siakad.a_save_ujian(d, s);
    when 'deleteUjian' then r := siakad.a_delete_ujian(d, s);
    when 'setStatusUjian' then r := siakad.a_set_status_ujian(d, s);
    when 'monitorUjian' then r := siakad.a_monitor_ujian(d, s);
    when 'unlockSesiUjian' then r := siakad.a_unlock_sesi_ujian(d, s);
    when 'resetSesiUjian' then r := siakad.a_reset_sesi_ujian(d, s);
    when 'addTimeUjian' then r := siakad.a_add_time_ujian(d, s);
    when 'listEsai' then r := siakad.a_list_esai(d, s);
    when 'nilaiEsai' then r := siakad.a_nilai_esai(d, s);
    when 'ujianSiswa' then r := siakad.a_ujian_siswa(d, s);
    when 'startUjian' then r := siakad.a_start_ujian(d, s);
    when 'saveJawaban' then r := siakad.a_save_jawaban(d, s);
    when 'logPelanggaran' then r := siakad.a_log_pelanggaran(d, s);
    when 'cekStatusUjian' then r := siakad.a_cek_status_ujian(d, s);
    when 'submitUjian' then r := siakad.a_submit_ujian(d, s);
    when 'dashboardGuru' then r := siakad.a_dashboard_guru(d, s);
    when 'rekapAbsensi' then r := siakad.a_rekap_absensi(d, s);
    when 'rekapNilai' then r := siakad.a_rekap_nilai(d, s);
    when 'laporanTerpadu' then r := siakad.a_laporan_terpadu(d, s);
    when 'laporanSiswa' then r := siakad.a_laporan_siswa(d, s);
    when 'berandaSiswa' then r := siakad.a_beranda_siswa(d, s);
  end case;

  -- log aktivitas untuk perubahan data oleh admin/guru
  if p_action in ('saveJadwal', 'hapusJadwal', 'importJadwal', 'kosongkanJadwal', 'mulaiJadwal', 'bukaHarian', 'setModeKelas', 'saveLibur', 'hapusLibur', 'saveFoto', 'importFoto', 'gantiKartu', 'saveProfil', 'saveUser', 'deleteUser', 'importUsers', 'saveKelas', 'deleteKelas', 'saveMapel', 'deleteMapel', 'saveSettings', 'saveLogo',
                  'resetFace', 'hapusWajah', 'restoreData', 'openSesi', 'closeSesi', 'hapusSesi', 'setStatusAbsensi',
                  'saveSoal', 'deleteSoal', 'importSoal', 'pindahTingkatSoal', 'savePeriodeUjian', 'hapusPeriodeUjian', 'kartuUjian', 'setKeteranganUjian', 'saveBeritaAcara', 'saveUjian', 'deleteUjian', 'setStatusUjian',
                  'unlockSesiUjian', 'resetSesiUjian', 'addTimeUjian', 'nilaiEsai') then
    insert into siakad.audit_log (user_id, nama, role, aksi, detail)
    values (s ->> 'id', s ->> 'nama', s ->> 'role', p_action,
      case when p_action in ('importUsers', 'importSoal', 'importJadwal') then jsonb_build_object('jumlah_baris', jsonb_array_length(coalesce(d -> 'rows', '[]')), 'hasil', r)
           when p_action = 'setKeteranganUjian' then jsonb_build_object('ujian_id', d ->> 'ujian_id', 'user_id', d ->> 'user_id', 'keterangan', d ->> 'keterangan')
           when p_action = 'saveBeritaAcara' then jsonb_build_object('ujian_id', d ->> 'ujian_id', 'pengawas', d ->> 'pengawas')
           when p_action = 'kartuUjian' then jsonb_build_object('periode', r -> 'periode' ->> 'nama', 'kelas_id', d ->> 'kelas_id', 'jumlah_kartu', jsonb_array_length(r -> 'kartu'))
           when p_action = 'pindahTingkatSoal' then jsonb_build_object('jumlah', r -> 'jumlah', 'tingkat', r -> 'tingkat')
           when p_action = 'restoreData' then jsonb_build_object('hasil', r)
           when p_action = 'saveFoto' then jsonb_build_object('user_id', d ->> 'user_id', 'foto', case when coalesce(d ->> 'foto', '') = '' then 'dihapus' else 'diganti' end)
           when p_action = 'importFoto' then jsonb_build_object('berhasil', jsonb_array_length(r -> 'berhasil'), 'gagal', r -> 'gagal')
           when p_action = 'saveLogo' then jsonb_build_object('logo', case when coalesce(d ->> 'logo', '') = '' then 'dihapus' else 'diganti' end)
           else (d - 'password' - 'descriptor' - 'descriptors' - 'backup') end);
  end if;

  return jsonb_build_object('ok', true, 'data', coalesce(r, 'null'::jsonb));
exception
  when sqlstate 'P0401' then return jsonb_build_object('ok', false, 'code', 'AUTH', 'error', sqlerrm);
  when sqlstate 'P0403' then return jsonb_build_object('ok', false, 'code', 'GANTI_PW', 'error', sqlerrm);
  when others then return jsonb_build_object('ok', false, 'error', sqlerrm);
end $$;

-- ---------- HAK AKSES ----------
-- Skema siakad & seluruh isinya tertutup untuk publik; hanya public.api yang boleh dipanggil.
do $$
begin
  if exists (select 1 from pg_roles where rolname = 'anon') then
    execute 'revoke all on schema siakad from public, anon, authenticated';
    execute 'revoke all on all tables in schema siakad from public, anon, authenticated';
    execute 'revoke all on all sequences in schema siakad from public, anon, authenticated';
    execute 'revoke all on all functions in schema siakad from public, anon, authenticated';
    execute 'revoke all on function public.api(text, text, jsonb) from public';
    execute 'grant execute on function public.api(text, text, jsonb) to anon, authenticated';
  end if;
end $$;

-- ---------- JADWAL OTOMATIS (pg_cron) ----------
-- Aktifkan dulu: Database → Extensions → pg_cron (atau Integrations → Cron). Jika belum aktif,
-- tugas otomatis tetap berjalan saat aplikasi dipakai (job_rutin_lazy).
do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.schedule('siakad-job-rutin', '*/5 * * * *', 'select siakad.job_rutin()');
    raise notice 'pg_cron: jadwal siakad-job-rutin terpasang (tiap 5 menit).';
  else
    raise notice 'pg_cron belum aktif: tugas otomatis berjalan saat aplikasi dipakai. Aktifkan pg_cron lalu jalankan ulang file ini.';
  end if;
end $$;

-- Kunci search_path semua fungsi pembantu (saran keamanan Supabase "function_search_path_mutable")
do $$
declare f record;
begin
  for f in select p.oid::regprocedure as sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'siakad' and p.prokind = 'f' and p.proconfig is null loop
    execute format('alter function %s set search_path = siakad, extensions, public', f.sig);
  end loop;
end $$;

-- Minta PostgREST memuat ulang daftar fungsi
notify pgrst, 'reload schema';

select 'SIAKAD Mini siap. Login: admin / admin123 (wajib ganti saat login pertama).' as status;
