-- PENDEKAR ARENA: SANDARAN SQL INDUK (Fasa 1-30 + Panel Admin)
-- Jalankan mengikut turutan pada projek Supabase baharu untuk membina semula game.


-- ===== pendekar_arena_fasa1.sql =====
-- ============================================================
-- PENDEKAR ARENA - PROJECT SQL BAHARU
-- FASA 1: Watak + Wallet + Ledger + RLS
-- Jalankan SEKALI dalam Supabase SQL Editor (project baharu/kosong)
-- ============================================================

begin;

create extension if not exists pgcrypto;

-- ---------- TABLE ----------
create table public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  display_name text check (char_length(display_name) between 1 and 40),
  theme text not null default 'gelap',
  language text not null default 'ms' check (language in ('ms','en')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table public.characters (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null unique references auth.users(id) on delete cascade,
  nickname text not null check (char_length(trim(nickname)) between 3 and 24),
  gender text not null check (gender in ('lelaki','perempuan')),
  aliran text not null,
  clan_code text,
  level int not null default 1 check (level between 1 and 100),
  xp bigint not null default 0 check (xp >= 0),
  hp int not null default 100 check (hp >= 0),
  max_hp int not null default 100 check (max_hp > 0),
  attack int not null default 10 check (attack >= 0),
  defense int not null default 5 check (defense >= 0),
  wins int not null default 0 check (wins >= 0),
  losses int not null default 0 check (losses >= 0),
  biodata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (hp <= max_hp)
);
create unique index characters_nickname_lower_uidx
  on public.characters (lower(trim(nickname)));
create index characters_level_idx on public.characters(level desc, wins desc);

create table public.wallets (
  character_id uuid primary key references public.characters(id) on delete cascade,
  coins bigint not null default 0 check (coins >= 0),
  arena_tokens bigint not null default 0 check (arena_tokens >= 0),
  updated_at timestamptz not null default now()
);

-- Setiap perubahan mata wang mesti ada rekod. Client TIDAK boleh insert/update table ini.
create table public.currency_ledger (
  id uuid primary key default gen_random_uuid(),
  character_id uuid not null references public.characters(id) on delete cascade,
  currency text not null check (currency in ('coins','arena_tokens')),
  amount bigint not null check (amount <> 0),
  balance_after bigint not null check (balance_after >= 0),
  reason text not null,
  reference_type text,
  reference_id text,
  idempotency_key text unique,
  created_at timestamptz not null default now()
);
create index currency_ledger_character_idx
  on public.currency_ledger(character_id, created_at desc);

-- ---------- RLS ----------
alter table public.profiles enable row level security;
alter table public.characters enable row level security;
alter table public.wallets enable row level security;
alter table public.currency_ledger enable row level security;

-- Profil: hanya pemilik. Client hanya boleh ubah display_name/theme/language
-- (kolum lain tidak wujud dalam table ini, jadi selamat).
create policy profiles_select_own on public.profiles
  for select to authenticated using (id = auth.uid());
create policy profiles_update_own on public.profiles
  for update to authenticated
  using (id = auth.uid()) with check (id = auth.uid());
revoke insert, delete on public.profiles from authenticated;
grant select on public.profiles to authenticated;
grant update (display_name, theme, language) on public.profiles to authenticated;

-- Watak: semua pemain login boleh LIHAT data asas (untuk leaderboard/bayangan),
-- tetapi TIADA update terus dari client. Level/XP/ATK/DEF hanya berubah melalui RPC server.
create policy characters_select_authenticated on public.characters
  for select to authenticated using (true);
revoke insert, update, delete on public.characters from authenticated;
grant select on public.characters to authenticated;

-- Wallet & ledger: hanya pemilik watak boleh lihat. Tiada tulis terus.
create policy wallets_select_own on public.wallets
  for select to authenticated using (
    exists (select 1 from public.characters c
            where c.id = wallets.character_id and c.owner_id = auth.uid())
  );
revoke insert, update, delete on public.wallets from authenticated;
grant select on public.wallets to authenticated;

create policy ledger_select_own on public.currency_ledger
  for select to authenticated using (
    exists (select 1 from public.characters c
            where c.id = currency_ledger.character_id and c.owner_id = auth.uid())
  );
revoke insert, update, delete on public.currency_ledger from authenticated;
grant select on public.currency_ledger to authenticated;

-- ---------- RPC: CIPTA WATAK ----------
-- Client TIDAK hantar user_id. Server ambil auth.uid() sendiri.
create or replace function public.create_character(
  p_nickname text,
  p_gender text,
  p_aliran text,
  p_clan_code text default null
)
returns public.characters
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid uuid := auth.uid();
  v_char public.characters;
begin
  if v_uid is null then
    raise exception 'Tidak log masuk';
  end if;
  if exists (select 1 from public.characters where owner_id = v_uid) then
    raise exception 'Watak sudah wujud';
  end if;

  insert into public.profiles(id, display_name)
  values (v_uid, trim(p_nickname))
  on conflict (id) do nothing;

  insert into public.characters(owner_id, nickname, gender, aliran, clan_code)
  values (v_uid, trim(p_nickname), p_gender, p_aliran, p_clan_code)
  returning * into v_char;

  insert into public.wallets(character_id, coins, arena_tokens)
  values (v_char.id, 500, 0);

  insert into public.currency_ledger(
    character_id, currency, amount, balance_after, reason, idempotency_key)
  values (v_char.id, 'coins', 500, 500, 'starting_coins',
          'starting:' || v_char.id::text);

  return v_char;
end;
$$;

revoke all on function public.create_character(text,text,text,text) from public;
grant execute on function public.create_character(text,text,text,text) to authenticated;

-- ---------- RPC: DASHBOARD SENDIRI ----------
create or replace function public.get_my_dashboard()
returns jsonb
language sql
security definer
set search_path = public
stable
as $$
  select jsonb_build_object(
    'profile', to_jsonb(p),
    'character', to_jsonb(c),
    'wallet', to_jsonb(w)
  )
  from public.characters c
  join public.wallets w on w.character_id = c.id
  left join public.profiles p on p.id = c.owner_id
  where c.owner_id = auth.uid();
$$;

revoke all on function public.get_my_dashboard() from public;
grant execute on function public.get_my_dashboard() to authenticated;

commit;

-- ============================================================
-- SEMAKAN SELEPAS RUN (optional):
-- select tablename, rowsecurity from pg_tables where schemaname='public';
-- Semua rowsecurity mesti = true.
-- ============================================================


-- ===== pendekar_arena_fasa2.sql =====
-- PENDEKAR ARENA FASA 2: Item + Inventori + Equipment + Kedai selamat
-- Jalankan SEKALI selepas Fasa 1 berjaya.
begin;

create table public.item_definitions (
  code text primary key,
  name text not null,
  jenis text not null check (jenis in ('senjata','perisai','jurus','haiwan')),
  aliran text,
  unsur text check (unsur in ('api','air','tanah','angin','petir')),
  icon text not null default '',
  atk int not null default 0,
  defense int not null default 0,
  hp int not null default 0,
  price bigint not null default 0 check (price >= 0),
  min_level int not null default 1 check (min_level >= 1),
  boss_drop boolean not null default false,
  is_active boolean not null default true
);

insert into public.item_definitions
(code,name,jenis,aliran,unsur,icon,atk,defense,hp,price,min_level,boss_drop)
values
('w_rotan','Kayu Rotan','senjata',null,null,'🥢',2,0,0,0,1,false),
('w_badik','Badik Tembaga','senjata',null,null,'🗡️',7,0,0,65,1,false),
('w_kerambit_helang','Kerambit Helang Kayangan','senjata',null,null,'🦅',14,2,10,135,2,false),
('w_keris','Keris Luk Tujuh','senjata',null,null,'⚔️',18,2,0,165,3,false),
('w_tombak_khadam','Tombak Mata Padi Berkhadam','senjata',null,null,'🔱',24,5,15,240,4,false),
('w_pedang','Pedang Halimunan','senjata',null,null,'🔪',28,3,0,295,5,false),
('w_keris_9_khadam','Keris 9 Besi Berkhadam','senjata',null,null,'🐉',39,8,30,440,7,false),
('w_rahsia_pasak','Cokmar Pasak Bumi','senjata',null,null,'🪨',22,10,25,0,1,true),
('w_rahsia_halilintar','Tombak Halilintar Sakti','senjata',null,null,'⚡',36,5,20,0,1,true),
('w_rahsia_api','Keris Bara Neraka Loka','senjata',null,null,'🔥',44,6,30,0,1,true),
('w_pusaka_bayu','Keris Pusaka Indera Bayu','senjata',null,null,'👑',52,12,45,0,1,true),
('wu_api_asas','Parang Bara','senjata',null,'api','🔥',16,1,5,145,2,false),
('wu_api_rare','Sundang Membara','senjata',null,'api','🗡️',31,3,15,345,5,false),
('wu_api_legend','Sundang Naga Api','senjata',null,'api','🐉',47,6,28,690,8,false),
('wu_air_asas','Keris Alur','senjata',null,'air','💧',14,3,10,140,2,false),
('wu_air_rare','Keris Luk Samudera','senjata',null,'air','🌊',29,6,22,335,5,false),
('wu_air_legend','Keris Naga Laut','senjata',null,'air','🐲',45,9,38,675,8,false),
('wu_tanah_asas','Tombak Bumi','senjata',null,'tanah','🔱',14,5,15,150,2,false),
('wu_tanah_rare','Cokmar Pasak','senjata',null,'tanah','🪨',28,9,30,355,5,false),
('wu_tanah_legend','Gada Gunung Sakti','senjata',null,'tanah','⛰️',44,13,48,700,8,false),
('wu_angin_asas','Kerambit Bayu','senjata',null,'angin','🌪️',15,1,4,140,2,false),
('wu_angin_rare','Badik Bayu Senja','senjata',null,'angin','🍃',30,3,12,340,5,false),
('wu_angin_legend','Kerambit Rajawali','senjata',null,'angin','🦅',46,6,24,680,8,false),
('wu_petir_asas','Lembing Kilat','senjata',null,'petir','⚡',15,2,5,145,2,false),
('wu_petir_rare','Keris Halilintar','senjata',null,'petir','🌩️',30,4,14,350,5,false),
('wu_petir_legend','Lembing Petir Kayangan','senjata',null,'petir','🌠',48,7,26,695,8,false),
('a_pelikat','Kain Pelikat Tebal','perisai',null,'air','🧥',0,2,10,0,1,false),
('a_nipah','Perisai Nipah','perisai',null,'air','🛡️',0,6,20,60,1,false),
('a_tanjak_paduka','Tanjak Beraura Paduka','perisai',null,'tanah','👑',5,10,25,130,2,false),
('a_rompi_hulubalang','Rompi Hulubalang','perisai',null,'tanah','🥋',3,16,45,195,4,false),
('a_selendang_kalimah','Selendang Rompi Kalimah','perisai',null,'air','📜',6,22,60,285,5,false),
('a_laksamana','Jubah Panglima Sakti','perisai',null,'petir','👘',8,28,80,380,7,false),
('a_lagenda_rimba','Jubah Raja Rimbaloka','perisai',null,'angin','🌿',7,24,75,0,1,true),
('a_lagenda_bayang','Mantel Bayang Siluman','perisai',null,'angin','🌑',12,26,70,0,1,true),
('a_lagenda_kayangan','Busana Dewa Alam Kayangan','perisai',null,'air','✨',15,36,110,0,1,true),
('s_cekak','Tangkap Kunci Cekak','jurus','Aliran Tempur Jarak Buah Pukul','api','✊',5,3,5,0,1,false),
('s_buahpukul','Hentaman Buah Pukul','jurus','Aliran Tempur Jarak Buah Pukul','api','💥',8,1,0,95,2,false),
('s_lian','Tangkisan Lian Padu','jurus','Aliran Tempur Jarak Buah Pukul','tanah','🛡️',7,5,10,145,4,false),
('s_sendeng','Kilasan Sendeng','jurus','Aliran Tempur Jarak Buah Pukul','petir','↩️',10,3,5,210,6,false),
('s_lincah','Langkah Lincah Kilat','jurus','Aliran Ketangkasan','angin','⚡',6,2,0,0,1,false),
('s_gayong','Kilas Gayong','jurus','Aliran Ketangkasan','angin','🌪️',8,4,8,115,2,false),
('s_terlak','Terlak Kalimah Sakti','jurus','Aliran Ketangkasan','air','✨',11,5,15,225,5,false),
('s_harimau','Terjah Harimau Belang','jurus','Aliran Unsur Alam Gerak Haiwan','tanah','🐅',8,2,5,0,1,false),
('s_helang','Sambar Rajawali','jurus','Aliran Unsur Alam Gerak Haiwan','angin','🦅',9,2,5,125,3,false),
('s_kurakura','Benteng Kura-Kura','jurus','Aliran Unsur Alam Gerak Haiwan','tanah','🐢',5,9,20,150,4,false),
('s_ular','Belitan Ular Sakti','jurus','Aliran Unsur Alam Gerak Haiwan','air','🐍',11,4,10,230,6,false),
('s_cimande','Kuncian Cimande','jurus','Aliran Pengaruh Wilayah','tanah','🔒',5,6,10,0,1,false),
('s_cikalong','Pukulan Cikalong','jurus','Aliran Pengaruh Wilayah','api','🥋',8,4,8,120,2,false),
('s_lintau','Langkah Lintau','jurus','Aliran Pengaruh Wilayah','air','🌀',9,5,10,170,4,false),
('s_minangkabau','Gelek Minangkabau','jurus','Aliran Pengaruh Wilayah','tanah','🏛️',9,7,15,205,5,false),
('s_kuntau','Tumbukan Kuntau Agung','jurus','Aliran Pengaruh Wilayah','api','🔥',13,6,20,275,7,false),
('s_bos_bayu','Amukan Pusaran Bayu Sakti','jurus','Aliran Ketangkasan','angin','🌪️',14,7,20,0,1,true),
('s_bos_petir','Sambar Petir Alam Ghaib','jurus','Aliran Tempur Jarak Buah Pukul','petir','⚡',16,6,15,0,1,true),
('s_bos_api','Ledakan Api Neraka Loka','jurus','Aliran Tempur Jarak Buah Pukul','api','🔥',18,8,25,0,1,true),
('p_tiada','Tiada Haiwan Sakti','haiwan',null,null,'🐾',0,0,0,0,1,false),
('p_harimau','Harimau Belang','haiwan',null,'tanah','🐅',9,4,25,120,2,false),
('p_singa','Singa Rimba','haiwan',null,'api','🦁',10,6,35,150,3,false),
('p_serigala','Serigala Malam','haiwan',null,'angin','🐺',11,5,20,135,2,false),
('p_helang','Helang Rajawali','haiwan',null,'angin','🦅',8,3,15,95,1,false),
('p_ular','Ular Tedung Sakti','haiwan',null,'air','🐍',12,3,18,140,3,false),
('p_beruang','Beruang Sakti','haiwan',null,'tanah','🐻',7,11,50,165,3,false),
('p_garuda','Garuda Emas','haiwan',null,'api','🪶',16,9,45,280,5,false),
('p_naga','Naga Sakti','haiwan',null,'petir','🐲',22,14,70,450,7,false),
('p_khadam_batu','Khadam Gergasi Batu','haiwan',null,'tanah','🗿',14,28,90,0,1,true),
('p_khadam_bayu','Khadam Indera Bayu','haiwan',null,'angin','👹',28,18,85,0,1,true),
('p_khadam_api','Khadam Raja Neraka Loka','haiwan',null,'api','😈',34,20,95,0,1,true),
('p_khadam_kayangan','Khadam Maharaja Kayangan','haiwan',null,'air','🌟',42,28,130,0,1,true)
on conflict (code) do update set
 name=excluded.name, jenis=excluded.jenis, aliran=excluded.aliran,
 unsur=excluded.unsur, icon=excluded.icon, atk=excluded.atk,
 defense=excluded.defense, hp=excluded.hp, price=excluded.price,
 min_level=excluded.min_level, boss_drop=excluded.boss_drop;

create table public.character_items (
  character_id uuid not null references public.characters(id) on delete cascade,
  item_code text not null references public.item_definitions(code),
  jenis text not null,
  equipped boolean not null default false,
  acquired_at timestamptz not null default now(),
  primary key (character_id, item_code)
);
-- Hanya SATU item dipakai bagi setiap jenis (senjata/perisai/jurus/haiwan)
create unique index character_items_one_equipped_per_jenis
  on public.character_items(character_id, jenis) where equipped;

alter table public.item_definitions enable row level security;
alter table public.character_items enable row level security;

create policy items_select_authenticated on public.item_definitions
  for select to authenticated using (is_active);
revoke insert, update, delete on public.item_definitions from authenticated;
grant select on public.item_definitions to authenticated;

create policy character_items_select_own on public.character_items
  for select to authenticated using (
    exists (select 1 from public.characters c
            where c.id=character_items.character_id and c.owner_id=auth.uid()));
revoke insert, update, delete on public.character_items from authenticated;
grant select on public.character_items to authenticated;

-- Helper dalaman: watak milik pengguna semasa
create or replace function public.my_character_id()
returns uuid language sql security definer set search_path=public stable as $$
  select id from public.characters where owner_id=auth.uid();
$$;
revoke all on function public.my_character_id() from public, authenticated;

-- Tuntut gear permulaan (selamat ditekan berulang kali)
create or replace function public.claim_starter_gear()
returns jsonb language plpgsql security definer set search_path=public as $$
declare v_char uuid := public.my_character_id();
begin
  if v_char is null then raise exception 'Watak belum dicipta'; end if;
  insert into public.character_items(character_id,item_code,jenis,equipped)
  select v_char, code, jenis, true from public.item_definitions
  where code in ('w_rotan','a_pelikat')
  on conflict (character_id,item_code) do nothing;
  return public.get_my_inventory();
end; $$;

-- Beli item: harga & level disemak SERVER, bukan client
create or replace function public.buy_item(p_item_code text)
returns jsonb language plpgsql security definer set search_path=public as $$
declare
  v_char public.characters; v_item public.item_definitions; v_coins bigint;
begin
  select * into v_char from public.characters where owner_id=auth.uid();
  if not found then raise exception 'Watak belum dicipta'; end if;
  select * into v_item from public.item_definitions
    where code=p_item_code and is_active;
  if not found then raise exception 'Item tidak wujud'; end if;
  if v_item.boss_drop or v_item.price <= 0 then
    raise exception 'Item ini tidak dijual di kedai';
  end if;
  if v_char.level < v_item.min_level then
    raise exception 'Perlu Level % untuk item ini', v_item.min_level;
  end if;
  if v_item.aliran is not null and v_item.aliran <> v_char.aliran then
    raise exception 'Jurus ini bukan untuk aliran anda';
  end if;
  if exists (select 1 from public.character_items
             where character_id=v_char.id and item_code=p_item_code) then
    raise exception 'Item sudah dimiliki';
  end if;

  select coins into v_coins from public.wallets
    where character_id=v_char.id for update;
  if v_coins < v_item.price then raise exception 'Syiling tidak mencukupi'; end if;

  update public.wallets set coins=coins-v_item.price, updated_at=now()
    where character_id=v_char.id returning coins into v_coins;
  insert into public.currency_ledger(character_id,currency,amount,balance_after,reason,reference_type,reference_id)
    values (v_char.id,'coins',-v_item.price,v_coins,'buy_item','item',p_item_code);
  insert into public.character_items(character_id,item_code,jenis)
    values (v_char.id,p_item_code,v_item.jenis);

  return jsonb_build_object('item',p_item_code,'coins',v_coins);
end; $$;

-- Pakai item yang dimiliki
create or replace function public.equip_item(p_item_code text)
returns jsonb language plpgsql security definer set search_path=public as $$
declare v_char uuid := public.my_character_id(); v_jenis text;
begin
  if v_char is null then raise exception 'Watak belum dicipta'; end if;
  select jenis into v_jenis from public.character_items
    where character_id=v_char and item_code=p_item_code;
  if not found then raise exception 'Item belum dimiliki'; end if;
  update public.character_items set equipped=false
    where character_id=v_char and jenis=v_jenis and equipped;
  update public.character_items set equipped=true
    where character_id=v_char and item_code=p_item_code;
  return public.get_my_inventory();
end; $$;

create or replace function public.get_my_inventory()
returns jsonb language sql security definer set search_path=public stable as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'code',d.code,'name',d.name,'jenis',d.jenis,'unsur',d.unsur,
    'icon',d.icon,'atk',d.atk,'defense',d.defense,'hp',d.hp,
    'equipped',ci.equipped,'acquired_at',ci.acquired_at
  ) order by d.jenis,d.name),'[]'::jsonb)
  from public.character_items ci
  join public.item_definitions d on d.code=ci.item_code
  join public.characters c on c.id=ci.character_id
  where c.owner_id=auth.uid();
$$;

revoke all on function public.claim_starter_gear() from public;
revoke all on function public.buy_item(text) from public;
revoke all on function public.equip_item(text) from public;
revoke all on function public.get_my_inventory() from public;
grant execute on function public.claim_starter_gear() to authenticated;
grant execute on function public.buy_item(text) to authenticated;
grant execute on function public.equip_item(text) to authenticated;
grant execute on function public.get_my_inventory() to authenticated;

commit;


-- ===== pendekar_arena_fasa3.sql =====
-- PENDEKAR ARENA FASA 3: Tenaga + Latihan + Misi Harian + Pulih HP
-- Jalankan SEKALI selepas Fasa 2.
begin;

alter table public.characters
  add column if not exists energy int not null default 60 check (energy >= 0),
  add column if not exists max_energy int not null default 100 check (max_energy > 0);
alter table public.characters
  add constraint characters_energy_lte_max check (energy <= max_energy);

create table public.training_definitions (
  code text primary key, name text not null, kategori text not null, icon text not null default '',
  base_coins int not null, base_energy int not null, base_hp int not null,
  add_atk int not null default 0, add_def int not null default 0,
  add_max_hp int not null default 0, add_xp int not null default 0,
  add_energy int not null default 0, add_max_energy int not null default 0,
  is_active boolean not null default true
);
insert into public.training_definitions values
('olah_pasak_hayat','Olah Nafas Pasak Hayat','hayat','❤️',55,20,12,0,0,30,18,0,0,true),
('tapa_urat_besi','Pertapaan Urat Besi Cakera','hayat','🩸',110,35,22,0,1,55,30,0,0,true),
('semedi_cakera_sukma','Semedi Cakera Sukma Agung','hayat','🪷',185,50,35,0,2,90,50,0,0,true),
('luaskan_wadah_jurus','Olah Wadah Tenaga Jurus','tenaga','⚡',75,30,18,0,0,0,24,15,8,true),
('tapa_arus_halilintar','Pertapaan Arus Halilintar','tenaga','🌩️',145,45,28,1,0,0,42,30,15,true),
('salur_batin_tenang','Salur Nafas Batin Tenang','tenaga','🌊',30,5,10,0,0,0,20,35,0,true),
('tempa_buah_pukul','Latihan Hentaman Buah Pukul','tempur','👊',60,25,16,3,0,0,18,0,0,true),
('kuda_pasak_bumi','Latihan Kuda-Kuda Pasak Bumi','tempur','🛡️',60,25,16,0,3,0,18,0,0,true),
('simulasi_tempur_batin','Simulasi Tempur Batin','tempur','📿',50,28,15,0,0,0,75,15,0,true),
('pertapaan_mahaguru_agung','Pertapaan Paripurna Mahaguru','tempur','👑',175,55,40,3,3,35,85,25,6,true)
on conflict (code) do nothing;

create table public.mission_definitions (
  code text primary key, title text not null, description text not null,
  target int not null check (target > 0),
  reward_coins bigint not null default 0, reward_xp int not null default 0,
  is_active boolean not null default true
);
insert into public.mission_definitions values
('win_2','Juara Gelanggang','Menangi 2 pertarungan.',2,55,65,true),
('train_1','Bertapa Mengasah Ilmu','Selesaikan 1 sesi latihan.',1,45,50,true),
('skill_1','Lancar Jurus Aliran','Gunakan Jurus Khas 1 kali.',1,50,60,true),
('boss_1','Cabaran Bos & Alam Lain','Menangi 1 pertarungan Bos.',1,150,180,true)
on conflict (code) do nothing;

create table public.character_daily_missions (
  character_id uuid not null references public.characters(id) on delete cascade,
  mission_code text not null references public.mission_definitions(code),
  mission_date date not null,
  progress int not null default 0 check (progress >= 0),
  claimed_at timestamptz,
  primary key (character_id, mission_code, mission_date)
);

alter table public.training_definitions enable row level security;
alter table public.mission_definitions enable row level security;
alter table public.character_daily_missions enable row level security;
create policy training_select on public.training_definitions for select to authenticated using (is_active);
create policy missions_select on public.mission_definitions for select to authenticated using (is_active);
create policy daily_missions_select_own on public.character_daily_missions
  for select to authenticated using (exists(
    select 1 from public.characters c where c.id=character_id and c.owner_id=auth.uid()));
revoke insert,update,delete on public.training_definitions,public.mission_definitions,public.character_daily_missions from authenticated;
grant select on public.training_definitions,public.mission_definitions,public.character_daily_missions to authenticated;

-- XP & naik tahap: formula sama seperti HTML lama
create or replace function public.xp_required(p_level int)
returns int language sql immutable as $$
  select round(greatest(1,p_level)*100*(1+greatest(0,p_level-1)*0.04))::int;
$$;

create or replace function public.apply_xp(p_character_id uuid, p_xp int)
returns void language plpgsql security definer set search_path=public as $$
declare c public.characters;
begin
  select * into c from public.characters where id=p_character_id for update;
  c.xp := c.xp + greatest(0,p_xp);
  while c.level < 100 and c.xp >= public.xp_required(c.level) loop
    c.xp := c.xp - public.xp_required(c.level);
    c.level := c.level + 1;
    c.max_hp := c.max_hp + 15; c.attack := c.attack + 3;
    c.defense := c.defense + 2; c.max_energy := c.max_energy + 4;
  end loop;
  update public.characters set xp=c.xp, level=c.level, max_hp=c.max_hp,
    attack=c.attack, defense=c.defense, max_energy=c.max_energy,
    hp=least(c.hp,c.max_hp), energy=least(c.energy,c.max_energy), updated_at=now()
  where id=p_character_id;
end; $$;
revoke all on function public.apply_xp(uuid,int) from public, authenticated;

create or replace function public.record_mission_progress(p_character_id uuid, p_code text, p_amount int default 1)
returns void language plpgsql security definer set search_path=public as $$
begin
  insert into public.character_daily_missions(character_id,mission_code,mission_date,progress)
  values (p_character_id,p_code,(now() at time zone 'Asia/Kuala_Lumpur')::date,greatest(0,p_amount))
  on conflict (character_id,mission_code,mission_date)
  do update set progress=public.character_daily_missions.progress+excluded.progress;
end; $$;
revoke all on function public.record_mission_progress(uuid,text,int) from public, authenticated;

create or replace function public.do_training(p_training_code text)
returns jsonb language plpgsql security definer set search_path=public as $$
declare c public.characters; t public.training_definitions;
  v_coins bigint; cost_coins int; cost_energy int; cost_hp int;
begin
  select * into c from public.characters where owner_id=auth.uid() for update;
  if not found then raise exception 'Watak belum dicipta'; end if;
  select * into t from public.training_definitions where code=p_training_code and is_active;
  if not found then raise exception 'Latihan tidak wujud'; end if;

  cost_coins  := round(t.base_coins  * (1+(c.level-1)*0.14));
  cost_energy := least(250, round(t.base_energy * (1+(c.level-1)*0.06)));
  cost_hp     := least(500, round(t.base_hp     * (1+(c.level-1)*0.05)));

  select coins into v_coins from public.wallets where character_id=c.id for update;
  if v_coins < cost_coins then raise exception 'Syiling tidak mencukupi'; end if;
  if c.energy < cost_energy then raise exception 'Tenaga tidak mencukupi'; end if;
  if c.hp <= cost_hp then raise exception 'HP terlalu rendah. Pulihkan HP dahulu'; end if;

  update public.wallets set coins=coins-cost_coins,updated_at=now()
    where character_id=c.id returning coins into v_coins;
  insert into public.currency_ledger(character_id,currency,amount,balance_after,reason,reference_type,reference_id)
    values(c.id,'coins',-cost_coins,v_coins,'training','training',p_training_code);

  update public.characters set
    attack=attack+t.add_atk, defense=defense+t.add_def,
    max_hp=max_hp+t.add_max_hp,
    hp=least(max_hp+t.add_max_hp, hp-cost_hp+t.add_max_hp),
    max_energy=max_energy+t.add_max_energy,
    energy=least(max_energy+t.add_max_energy, energy-cost_energy+t.add_energy),
    updated_at=now()
  where id=c.id;

  perform public.apply_xp(c.id,t.add_xp);
  perform public.record_mission_progress(c.id,'train_1',1);
  return jsonb_build_object('training',p_training_code,'cost_coins',cost_coins,
    'cost_energy',cost_energy,'cost_hp',cost_hp,'coins',v_coins,'dashboard',public.get_my_dashboard());
end; $$;

create or replace function public.heal_full()
returns jsonb language plpgsql security definer set search_path=public as $$
declare c public.characters; v_coins bigint; v_cost constant int := 15;
begin
  select * into c from public.characters where owner_id=auth.uid() for update;
  if not found then raise exception 'Watak belum dicipta'; end if;
  if c.hp >= c.max_hp then raise exception 'HP sudah penuh'; end if;
  select coins into v_coins from public.wallets where character_id=c.id for update;
  if v_coins < v_cost then raise exception 'Memerlukan 15 Syiling'; end if;
  update public.wallets set coins=coins-v_cost,updated_at=now()
    where character_id=c.id returning coins into v_coins;
  insert into public.currency_ledger(character_id,currency,amount,balance_after,reason)
    values(c.id,'coins',-v_cost,v_coins,'heal_full');
  update public.characters set hp=max_hp,updated_at=now() where id=c.id;
  return jsonb_build_object('coins',v_coins,'dashboard',public.get_my_dashboard());
end; $$;

create or replace function public.get_my_missions()
returns jsonb language sql security definer set search_path=public stable as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'code',m.code,'title',m.title,'description',m.description,'target',m.target,
    'progress',least(coalesce(d.progress,0),m.target),
    'reward_coins',m.reward_coins,'reward_xp',m.reward_xp,
    'claimed',d.claimed_at is not null,
    'claimable',coalesce(d.progress,0)>=m.target and d.claimed_at is null
  ) order by m.code),'[]'::jsonb)
  from public.mission_definitions m
  join public.characters c on c.owner_id=auth.uid()
  left join public.character_daily_missions d
    on d.character_id=c.id and d.mission_code=m.code
   and d.mission_date=(now() at time zone 'Asia/Kuala_Lumpur')::date
  where m.is_active;
$$;

create or replace function public.claim_mission(p_mission_code text)
returns jsonb language plpgsql security definer set search_path=public as $$
declare c public.characters; m public.mission_definitions;
  d public.character_daily_missions; v_coins bigint;
begin
  select * into c from public.characters where owner_id=auth.uid() for update;
  if not found then raise exception 'Watak belum dicipta'; end if;
  select * into m from public.mission_definitions where code=p_mission_code and is_active;
  if not found then raise exception 'Misi tidak wujud'; end if;
  select * into d from public.character_daily_missions
    where character_id=c.id and mission_code=p_mission_code
      and mission_date=(now() at time zone 'Asia/Kuala_Lumpur')::date for update;
  if not found or d.progress < m.target then raise exception 'Misi belum selesai'; end if;
  if d.claimed_at is not null then raise exception 'Ganjaran misi sudah dituntut'; end if;

  update public.character_daily_missions set claimed_at=now()
    where character_id=c.id and mission_code=p_mission_code and mission_date=d.mission_date;
  update public.wallets set coins=coins+m.reward_coins,updated_at=now()
    where character_id=c.id returning coins into v_coins;
  insert into public.currency_ledger(character_id,currency,amount,balance_after,reason,reference_type,reference_id,idempotency_key)
    values(c.id,'coins',m.reward_coins,v_coins,'mission_reward','mission',p_mission_code,
           'mission:'||c.id::text||':'||p_mission_code||':'||d.mission_date::text);
  perform public.apply_xp(c.id,m.reward_xp);
  return jsonb_build_object('mission',p_mission_code,'coins',v_coins,'dashboard',public.get_my_dashboard());
end; $$;

revoke all on function public.do_training(text) from public;
revoke all on function public.heal_full() from public;
revoke all on function public.get_my_missions() from public;
revoke all on function public.claim_mission(text) from public;
grant execute on function public.do_training(text) to authenticated;
grant execute on function public.heal_full() to authenticated;
grant execute on function public.get_my_missions() to authenticated;
grant execute on function public.claim_mission(text) to authenticated;

commit;


-- ===== pendekar_arena_fasa4.sql =====
-- PENDEKAR ARENA FASA 4: Pertarungan PvE/Boss dikira SERVER
begin;
create table public.enemy_definitions (
 code text primary key, name text not null, kind text not null check(kind in('npc','boss')),
 category text not null, level int not null, icon text not null default '',
 hp int not null, attack int not null, defense int not null,
 reward_coins bigint not null, reward_xp int not null, is_active boolean not null default true);
insert into public.enemy_definitions(code,name,kind,category,level,icon,hp,attack,defense,reward_coins,reward_xp) values
('b_1','Benteng Batu Sakti','boss','normal',2,'🗿',270,19,40,75,85),
('b_2','Raksasa Tanah Lembut','boss','normal',3,'🐗',457,25,9,90,105),
('b_3','Pendekar Bara Hangus','boss','normal',4,'🔥',381,32,17,110,125),
('b_4','Datuk Pasak Halimunan','boss','normal',4,'🌫️',416,35,22,120,135),
('b_5','Pawang Belut Kilat','boss','normal',5,'⚡',473,39,25,135,150),
('b_6','Sang Maha Sakti Indera Bayu','boss','medium',7,'👹',648,56,35,195,225),
('b_7','Penjaga Cengkerang Purba','boss','medium',8,'🐢',594,46,76,215,250),
('b_8','Gergasi Lumut Raksasa','boss','medium',8,'🌿',1044,53,18,235,270),
('b_9','Siluman Kabut Rimba','boss','medium',9,'🐺',711,68,38,260,300),
('b_10','Raja Ular Tedung Emas','boss','medium',10,'🐍',801,76,44,295,340),
('b_11','Maharaja Rimbaloka','boss','medium',11,'👑',918,85,51,335,385),
('b_12','Pahlawan Kristal Alam Sunyi','boss','hard',13,'💎',1008,76,115,410,470),
('b_13','Kolosus Magma Dimensi','boss','hard',14,'🌋',1728,94,29,465,530),
('b_14','Raja Api Neraka Loka','boss','hard',16,'😈',1242,123,65,535,610),
('b_15','Maharaja Petir Indera','boss','hard',18,'⛈️',1404,141,74,615,700),
('b_16','Maharaja Ghaib Alam Kayangan','boss','hard',20,'🌟',1692,162,88,740,850),
('npc_1','Orang Kebanyakan (Pengawal)','npc','normal',1,'🧑',62,12,3,18,34),
('npc_2','Kuncu Lorong Gelap','npc','normal',2,'🥷',85,15,5,25,46),
('npc_3','Penyamun Bukit Batu','npc','normal',3,'🗡️',112,19,7,34,60),
('npc_4','Kuncu Pasar Malam','npc','normal',4,'🥊',142,23,9,44,76),
('npc_5','Penyamun Rimba Tua','npc','normal',5,'🏹',175,28,12,56,94),
('npc_6','Jaguh Kampung Tengah','npc','medium',6,'💪',215,33,16,72,115),
('npc_7','Juara Gelanggang Daerah','npc','medium',7,'🏅',255,39,20,88,138),
('npc_8','Orang Berisi (Gergasi)','npc','medium',8,'🐻',315,44,25,105,165),
('npc_9','Jaguh Harimau Pesisir','npc','medium',9,'🐯',355,50,28,125,195),
('npc_10','Juara Silat Lembah','npc','medium',10,'🥋',405,57,33,150,230),
('npc_11','Pendekar & Panglima Bayang','npc','hard',11,'⚔️',465,65,38,180,270),
('npc_12','Hulubalang Samudera','npc','hard',12,'🛡️',530,73,45,215,315),
('npc_13','Laksamana Lautan Api','npc','hard',13,'⚓',600,82,51,255,365),
('npc_14','Petapa Gunung Sakti','npc','hard',14,'🧘',675,91,58,300,420),
('npc_15','Mahaguru Agung Persilatan','npc','hard',15,'👑',765,102,65,360,485)
on conflict(code) do nothing;

create table public.matches (
 id uuid primary key default gen_random_uuid(),
 character_id uuid not null references public.characters(id) on delete cascade,
 enemy_code text not null references public.enemy_definitions(code),
 status text not null default 'active' check(status in('active','won','lost','retreated')),
 turn int not null default 1,
 player_hp int not null, player_max_hp int not null, player_attack int not null, player_defense int not null,
 enemy_hp int not null, enemy_max_hp int not null, enemy_attack int not null, enemy_defense int not null,
 log jsonb not null default '[]'::jsonb,
 reward_coins bigint not null default 0, reward_xp int not null default 0,
 created_at timestamptz not null default now(), finished_at timestamptz);
create unique index matches_one_active_per_character on public.matches(character_id) where status='active';

alter table public.enemy_definitions enable row level security;
alter table public.matches enable row level security;
create policy enemies_select on public.enemy_definitions for select to authenticated using(is_active);
create policy matches_select_own on public.matches for select to authenticated using(
 exists(select 1 from public.characters c where c.id=character_id and c.owner_id=auth.uid()));
revoke insert,update,delete on public.enemy_definitions,public.matches from authenticated;
grant select on public.enemy_definitions,public.matches to authenticated;

create or replace function public.start_match(p_enemy_code text)
returns jsonb language plpgsql security definer set search_path=public as $$
declare c public.characters; e public.enemy_definitions; m public.matches;
 g_atk int; g_def int; g_hp int; v_cost int;
begin
 select * into c from public.characters where owner_id=auth.uid() for update;
 if not found then raise exception 'Watak belum dicipta'; end if;
 if exists(select 1 from public.matches where character_id=c.id and status='active') then
   raise exception 'Pertarungan lain sedang berjalan'; end if;
 select * into e from public.enemy_definitions where code=p_enemy_code and is_active;
 if not found then raise exception 'Musuh tidak wujud'; end if;
 v_cost:=case when e.kind='boss' then 20 else 10 end;
 if c.energy<v_cost then raise exception 'Tenaga tidak mencukupi (perlu %)',v_cost; end if;
 if c.hp<20 then raise exception 'HP terlalu rendah. Pulihkan HP dahulu'; end if;
 select coalesce(sum(d.atk),0),coalesce(sum(d.defense),0),coalesce(sum(d.hp),0) into g_atk,g_def,g_hp
 from public.character_items ci join public.item_definitions d on d.code=ci.item_code
 where ci.character_id=c.id and ci.equipped;
 update public.characters set energy=energy-v_cost,updated_at=now() where id=c.id;
 insert into public.matches(character_id,enemy_code,player_hp,player_max_hp,player_attack,player_defense,
   enemy_hp,enemy_max_hp,enemy_attack,enemy_defense,log)
 values(c.id,e.code,least(c.max_hp+g_hp,c.hp+g_hp),c.max_hp+g_hp,c.attack+g_atk,c.defense+g_def,
   e.hp,e.hp,e.attack,e.defense,jsonb_build_array('Pertarungan bermula melawan '||e.name||'.'))
 returning * into m;
 return to_jsonb(m);
end; $$;

create or replace function public.finish_match(m public.matches,p_status text)
returns public.matches language plpgsql security definer set search_path=public as $$
declare c public.characters; e public.enemy_definitions; v_coins bigint;
begin
 select * into c from public.characters where id=m.character_id for update;
 select * into e from public.enemy_definitions where code=m.enemy_code;
 if p_status='won' then
  m.reward_coins:=e.reward_coins; m.reward_xp:=e.reward_xp;
  update public.wallets set coins=coins+e.reward_coins,updated_at=now()
   where character_id=c.id returning coins into v_coins;
  insert into public.currency_ledger(character_id,currency,amount,balance_after,reason,reference_type,reference_id,idempotency_key)
   values(c.id,'coins',e.reward_coins,v_coins,'match_reward','match',m.id::text,'match:'||m.id::text);
  update public.characters set wins=wins+1,hp=greatest(1,least(max_hp,m.player_hp)),updated_at=now() where id=c.id;
  perform public.apply_xp(c.id,e.reward_xp);
  perform public.record_mission_progress(c.id,'win_2',1);
  if e.kind='boss' then perform public.record_mission_progress(c.id,'boss_1',1); end if;
 else
  m.reward_coins:=0; m.reward_xp:=case when p_status='lost' then 10 else 0 end;
  update public.characters set losses=losses+1,hp=greatest(20,floor(max_hp*0.45)::int),updated_at=now() where id=c.id;
  if m.reward_xp>0 then perform public.apply_xp(c.id,m.reward_xp); end if;
 end if;
 update public.matches set status=p_status,player_hp=m.player_hp,enemy_hp=m.enemy_hp,turn=m.turn,log=m.log,
  reward_coins=m.reward_coins,reward_xp=m.reward_xp,finished_at=now()
 where id=m.id returning * into m;
 return m;
end; $$;
revoke all on function public.finish_match(public.matches,text) from public,authenticated;

create or replace function public.act_in_match(p_match_id uuid,p_action text)
returns jsonb language plpgsql security definer set search_path=public as $$
declare m public.matches; dmg int; enemy_dmg int; is_crit boolean;
begin
 if p_action not in('attack','guard','retreat') then raise exception 'Tindakan tidak sah'; end if;
 select mt.* into m from public.matches mt join public.characters c on c.id=mt.character_id
  where mt.id=p_match_id and c.owner_id=auth.uid() for update of mt;
 if not found then raise exception 'Pertarungan tidak ditemui'; end if;
 if m.status<>'active' then raise exception 'Pertarungan sudah tamat'; end if;
 if p_action='retreat' then
  m.log:=m.log||jsonb_build_array('Anda berundur dari gelanggang.');
  m:=public.finish_match(m,'retreated');
  return to_jsonb(m)||jsonb_build_object('dashboard',public.get_my_dashboard());
 end if;
 if p_action='attack' then
  is_crit:=random()<0.12;
  dmg:=greatest(3,round((m.player_attack-m.enemy_defense*0.45)*(0.85+random()*0.30)));
  if is_crit then dmg:=round(dmg*1.6); end if;
  m.enemy_hp:=greatest(0,m.enemy_hp-dmg);
  m.log:=m.log||jsonb_build_array(case when is_crit then 'KRITIKAL! ' else '' end||'Anda memberi '||dmg||' kerosakan.');
 else
  m.log:=m.log||jsonb_build_array('Anda berkuda-kuda dan bertahan.');
  update public.characters set energy=least(max_energy,energy+8) where id=m.character_id;
 end if;
 if m.enemy_hp<=0 then
  m.log:=m.log||jsonb_build_array('Anda menang!');
  m:=public.finish_match(m,'won');
  return to_jsonb(m)||jsonb_build_object('dashboard',public.get_my_dashboard());
 end if;
 enemy_dmg:=greatest(2,round((m.enemy_attack-m.player_defense*0.45)*(0.85+random()*0.30)));
 if p_action='guard' then enemy_dmg:=greatest(1,ceil(enemy_dmg*0.45)::int); end if;
 m.player_hp:=greatest(0,m.player_hp-enemy_dmg);
 m.log:=m.log||jsonb_build_array('Musuh memberi '||enemy_dmg||' kerosakan.');
 m.turn:=m.turn+1;
 if m.player_hp<=0 then
  m.log:=m.log||jsonb_build_array('Anda tewas.');
  m:=public.finish_match(m,'lost');
  return to_jsonb(m)||jsonb_build_object('dashboard',public.get_my_dashboard());
 end if;
 update public.matches set player_hp=m.player_hp,enemy_hp=m.enemy_hp,turn=m.turn,log=m.log
  where id=m.id returning * into m;
 return to_jsonb(m);
end; $$;

revoke all on function public.start_match(text) from public;
revoke all on function public.act_in_match(uuid,text) from public;
grant execute on function public.start_match(text) to authenticated;
grant execute on function public.act_in_match(uuid,text) to authenticated;
commit;


-- ===== pendekar_arena_fasa4b.sql =====
-- PENDEKAR ARENA FASA 4B: Jurus Khas + kesan status dalam pertarungan server
begin;

alter table public.item_definitions
 add column if not exists skill_mult numeric,
 add column if not exists effect_type text,
 add column if not exists effect_chance int,
 add column if not exists effect_turns int,
 add column if not exists effect_value int;
update public.item_definitions set skill_mult=1.65,effect_type='stun',effect_chance=38,effect_turns=1,effect_value=0 where code='s_cekak';
update public.item_definitions set skill_mult=1.9,effect_type='weaken_def',effect_chance=52,effect_turns=2,effect_value=28 where code='s_buahpukul';
update public.item_definitions set skill_mult=1.75,effect_type='weaken_atk',effect_chance=52,effect_turns=2,effect_value=26 where code='s_lian';
update public.item_definitions set skill_mult=2.0,effect_type='paralyzed',effect_chance=46,effect_turns=1,effect_value=0 where code='s_sendeng';
update public.item_definitions set skill_mult=1.8,effect_type='paralyzed',effect_chance=42,effect_turns=1,effect_value=0 where code='s_lincah';
update public.item_definitions set skill_mult=1.9,effect_type='weaken_def',effect_chance=48,effect_turns=2,effect_value=24 where code='s_gayong';
update public.item_definitions set skill_mult=2.1,effect_type='sleep',effect_chance=40,effect_turns=1,effect_value=0 where code='s_terlak';
update public.item_definitions set skill_mult=1.9,effect_type='weaken_atk',effect_chance=45,effect_turns=2,effect_value=22 where code='s_harimau';
update public.item_definitions set skill_mult=2.0,effect_type='stun',effect_chance=42,effect_turns=1,effect_value=0 where code='s_helang';
update public.item_definitions set skill_mult=1.55,effect_type='sleep',effect_chance=42,effect_turns=1,effect_value=0 where code='s_kurakura';
update public.item_definitions set skill_mult=2.15,effect_type='poison',effect_chance=58,effect_turns=3,effect_value=16 where code='s_ular';
update public.item_definitions set skill_mult=1.65,effect_type='weaken_atk',effect_chance=48,effect_turns=2,effect_value=24 where code='s_cimande';
update public.item_definitions set skill_mult=1.85,effect_type='stun',effect_chance=40,effect_turns=1,effect_value=0 where code='s_cikalong';
update public.item_definitions set skill_mult=1.95,effect_type='weaken_def',effect_chance=50,effect_turns=2,effect_value=30 where code='s_lintau';
update public.item_definitions set skill_mult=1.95,effect_type='paralyzed',effect_chance=48,effect_turns=1,effect_value=0 where code='s_minangkabau';
update public.item_definitions set skill_mult=2.2,effect_type='burn',effect_chance=55,effect_turns=3,effect_value=20 where code='s_kuntau';
update public.item_definitions set skill_mult=2.3,effect_type='stun',effect_chance=52,effect_turns=1,effect_value=0 where code='s_bos_bayu';
update public.item_definitions set skill_mult=2.45,effect_type='paralyzed',effect_chance=56,effect_turns=1,effect_value=0 where code='s_bos_petir';
update public.item_definitions set skill_mult=2.55,effect_type='burn',effect_chance=62,effect_turns=3,effect_value=26 where code='s_bos_api';

alter table public.matches
 add column if not exists enemy_skip_turns int not null default 0,
 add column if not exists enemy_atk_mult numeric not null default 1,
 add column if not exists enemy_def_mult numeric not null default 1,
 add column if not exists enemy_dot int not null default 0,
 add column if not exists enemy_dot_turns int not null default 0;

-- Gear permulaan kini termasuk jurus awal mengikut aliran
create or replace function public.claim_starter_gear()
returns jsonb language plpgsql security definer set search_path=public as $$
declare v_char uuid := public.my_character_id(); v_aliran text; v_jurus text;
begin
  if v_char is null then raise exception 'Watak belum dicipta'; end if;
  select aliran into v_aliran from public.characters where id=v_char;
  v_jurus := case v_aliran
    when 'Aliran Tempur Jarak Buah Pukul' then 's_cekak'
    when 'Aliran Ketangkasan' then 's_lincah'
    when 'Aliran Unsur Alam Gerak Haiwan' then 's_harimau'
    when 'Aliran Pengaruh Wilayah' then 's_cimande' end;
  insert into public.character_items(character_id,item_code,jenis,equipped)
  select v_char, code, jenis, true from public.item_definitions
  where code in ('w_rotan','a_pelikat',v_jurus)
  on conflict (character_id,item_code) do nothing;
  -- pastikan jurus awal terpasang jika belum ada jurus terpasang
  update public.character_items set equipped=true
   where character_id=v_char and item_code=v_jurus
     and not exists(select 1 from public.character_items
       where character_id=v_char and jenis='jurus' and equipped);
  return public.get_my_inventory();
end; $$;

create or replace function public.act_in_match(p_match_id uuid,p_action text)
returns jsonb language plpgsql security definer set search_path=public as $$
declare m public.matches; c public.characters; j public.item_definitions;
 dmg int; enemy_dmg int; is_crit boolean; eff_roll boolean;
begin
 if p_action not in('attack','guard','retreat','skill') then raise exception 'Tindakan tidak sah'; end if;
 select mt.* into m from public.matches mt join public.characters ch on ch.id=mt.character_id
  where mt.id=p_match_id and ch.owner_id=auth.uid() for update of mt;
 if not found then raise exception 'Pertarungan tidak ditemui'; end if;
 if m.status<>'active' then raise exception 'Pertarungan sudah tamat'; end if;
 select * into c from public.characters where id=m.character_id for update;

 if p_action='retreat' then
  m.log:=m.log||jsonb_build_array('Anda berundur dari gelanggang.');
  m:=public.finish_match(m,'retreated');
  return to_jsonb(m)||jsonb_build_object('dashboard',public.get_my_dashboard());
 end if;

 if p_action='attack' then
  is_crit:=random()<0.12;
  dmg:=greatest(3,round((m.player_attack-m.enemy_defense*m.enemy_def_mult*0.45)*(0.85+random()*0.30)));
  if is_crit then dmg:=round(dmg*1.6); end if;
  m.enemy_hp:=greatest(0,m.enemy_hp-dmg);
  m.log:=m.log||jsonb_build_array(case when is_crit then 'KRITIKAL! ' else '' end||'Anda memberi '||dmg||' kerosakan.');

 elsif p_action='skill' then
  select d.* into j from public.character_items ci
   join public.item_definitions d on d.code=ci.item_code
   where ci.character_id=c.id and ci.jenis='jurus' and ci.equipped;
  if not found then raise exception 'Tiada jurus terpasang'; end if;
  if j.aliran is distinct from c.aliran then raise exception 'Jurus tidak sepadan dengan aliran'; end if;
  if c.energy<50 then raise exception 'Jurus memerlukan 50 Tenaga (ada %)',c.energy; end if;
  update public.characters set energy=energy-50,updated_at=now() where id=c.id;
  dmg:=greatest(3,round((m.player_attack-m.enemy_defense*m.enemy_def_mult*0.45)
        *(0.85+random()*0.30)*coalesce(j.skill_mult,1)));
  m.enemy_hp:=greatest(0,m.enemy_hp-dmg);
  m.log:=m.log||jsonb_build_array('⚡ Jurus '||j.icon||' '||j.name||' memberi '||dmg||' kerosakan!');
  perform public.record_mission_progress(c.id,'skill_1',1);
  eff_roll := random()*100 < coalesce(j.effect_chance,0);
  if eff_roll and m.enemy_hp>0 then
    if j.effect_type in('stun','paralyzed','sleep') then
      m.enemy_skip_turns:=greatest(m.enemy_skip_turns,coalesce(j.effect_turns,1));
      m.log:=m.log||jsonb_build_array('Musuh terkena kesan '||j.effect_type||'!');
    elsif j.effect_type='weaken_atk' then
      m.enemy_atk_mult:=least(m.enemy_atk_mult,1-coalesce(j.effect_value,0)/100.0);
      m.log:=m.log||jsonb_build_array('ATK musuh dilemahkan!');
    elsif j.effect_type='weaken_def' then
      m.enemy_def_mult:=least(m.enemy_def_mult,1-coalesce(j.effect_value,0)/100.0);
      m.log:=m.log||jsonb_build_array('DEF musuh dilemahkan!');
    elsif j.effect_type in('burn','poison') then
      m.enemy_dot:=greatest(m.enemy_dot,coalesce(j.effect_value,0));
      m.enemy_dot_turns:=greatest(m.enemy_dot_turns,coalesce(j.effect_turns,1));
      m.log:=m.log||jsonb_build_array('Musuh terkena kesan '||j.effect_type||'!');
    end if;
  end if;

 else -- guard
  m.log:=m.log||jsonb_build_array('Anda berkuda-kuda dan bertahan.');
  update public.characters set energy=least(max_energy,energy+8) where id=m.character_id;
 end if;

 if m.enemy_hp<=0 then
  m.log:=m.log||jsonb_build_array('Anda menang!');
  m:=public.finish_match(m,'won');
  return to_jsonb(m)||jsonb_build_object('dashboard',public.get_my_dashboard());
 end if;

 -- kesan berterusan pada musuh
 if m.enemy_dot_turns>0 and m.enemy_dot>0 then
  m.enemy_hp:=greatest(0,m.enemy_hp-m.enemy_dot);
  m.enemy_dot_turns:=m.enemy_dot_turns-1;
  m.log:=m.log||jsonb_build_array('Kesan berterusan memberi '||m.enemy_dot||' kerosakan kepada musuh.');
  if m.enemy_hp<=0 then
    m.log:=m.log||jsonb_build_array('Anda menang!');
    m:=public.finish_match(m,'won');
    return to_jsonb(m)||jsonb_build_object('dashboard',public.get_my_dashboard());
  end if;
 end if;

 if m.enemy_skip_turns>0 then
  m.enemy_skip_turns:=m.enemy_skip_turns-1;
  m.log:=m.log||jsonb_build_array('Musuh tidak dapat bergerak giliran ini!');
 else
  enemy_dmg:=greatest(2,round((m.enemy_attack*m.enemy_atk_mult-m.player_defense*0.45)*(0.85+random()*0.30)));
  if p_action='guard' then enemy_dmg:=greatest(1,ceil(enemy_dmg*0.45)::int); end if;
  m.player_hp:=greatest(0,m.player_hp-enemy_dmg);
  m.log:=m.log||jsonb_build_array('Musuh memberi '||enemy_dmg||' kerosakan.');
 end if;
 m.turn:=m.turn+1;

 if m.player_hp<=0 then
  m.log:=m.log||jsonb_build_array('Anda tewas.');
  m:=public.finish_match(m,'lost');
  return to_jsonb(m)||jsonb_build_object('dashboard',public.get_my_dashboard());
 end if;

 update public.matches set player_hp=m.player_hp,enemy_hp=m.enemy_hp,turn=m.turn,log=m.log,
  enemy_skip_turns=m.enemy_skip_turns,enemy_atk_mult=m.enemy_atk_mult,enemy_def_mult=m.enemy_def_mult,
  enemy_dot=m.enemy_dot,enemy_dot_turns=m.enemy_dot_turns
 where id=m.id returning * into m;
 return to_jsonb(m);
end; $$;

commit;


-- ===== pendekar_arena_fasa5.sql =====
-- PENDEKAR ARENA FASA 5: Duel Bayangan (PvP async selamat) + Rehat Pondok
begin;

alter table public.matches alter column enemy_code drop not null;
alter table public.matches
 add column if not exists kind text not null default 'pve' check(kind in('pve','shadow')),
 add column if not exists opponent_name text,
 add column if not exists opponent_level int,
 add column if not exists shadow_opponent_id uuid;
alter table public.characters add column if not exists last_rest_at timestamptz;

create table public.shadow_opponents (
 id uuid primary key default gen_random_uuid(),
 character_id uuid unique references public.characters(id) on delete cascade,
 name text not null, aliran text not null, level int not null,
 max_hp int not null, attack int not null, defense int not null,
 jurus_code text references public.item_definitions(code),
 is_bot boolean not null default false,
 updated_at timestamptz not null default now()
);
insert into public.shadow_opponents(name,aliran,level,max_hp,attack,defense,jurus_code,is_bot) values
('Bayangan Perantau Senja','Aliran Ketangkasan',1,105,15,6,'s_lincah',true),
('Bayangan Jaguh Muara','Aliran Tempur Jarak Buah Pukul',2,120,18,8,'s_cekak',true),
('Bayangan Pemburu Rimba','Aliran Unsur Alam Gerak Haiwan',3,140,22,10,'s_harimau',true),
('Bayangan Hulubalang Kota','Aliran Pengaruh Wilayah',4,160,26,13,'s_cimande',true),
('Bayangan Mahaguru Kabus','Aliran Ketangkasan',5,185,31,15,'s_gayong',true)
on conflict do nothing;

alter table public.shadow_opponents enable row level security;
create policy shadow_select on public.shadow_opponents for select to authenticated using(true);
revoke insert,update,delete on public.shadow_opponents from authenticated;
grant select on public.shadow_opponents to authenticated;

-- Snapshot bayangan diri: statistik semasa + gear terpasang
create or replace function public.refresh_my_shadow()
returns jsonb language plpgsql security definer set search_path=public as $$
declare c public.characters; g_atk int; g_def int; g_hp int; v_jurus text; s public.shadow_opponents;
begin
 select * into c from public.characters where owner_id=auth.uid();
 if not found then raise exception 'Watak belum dicipta'; end if;
 select coalesce(sum(d.atk),0),coalesce(sum(d.defense),0),coalesce(sum(d.hp),0) into g_atk,g_def,g_hp
 from public.character_items ci join public.item_definitions d on d.code=ci.item_code
 where ci.character_id=c.id and ci.equipped;
 select item_code into v_jurus from public.character_items
  where character_id=c.id and jenis='jurus' and equipped;
 insert into public.shadow_opponents(character_id,name,aliran,level,max_hp,attack,defense,jurus_code,is_bot)
 values(c.id,c.nickname,c.aliran,c.level,c.max_hp+g_hp,c.attack+g_atk,c.defense+g_def,v_jurus,false)
 on conflict(character_id) do update set name=excluded.name,aliran=excluded.aliran,level=excluded.level,
  max_hp=excluded.max_hp,attack=excluded.attack,defense=excluded.defense,jurus_code=excluded.jurus_code,updated_at=now()
 returning * into s;
 return to_jsonb(s);
end; $$;

create or replace function public.list_shadow_opponents()
returns jsonb language sql security definer set search_path=public stable as $$
 select coalesce(jsonb_agg(x order by x.level),'[]'::jsonb) from (
  select s.id,s.name,s.aliran,s.level,s.max_hp,s.attack,s.defense,s.is_bot,
   exists(select 1 from public.matches m join public.characters c on c.id=m.character_id
     where c.owner_id=auth.uid() and m.shadow_opponent_id=s.id
       and m.created_at>now()-interval '12 hours') as cooldown
  from public.shadow_opponents s
  join public.characters me on me.owner_id=auth.uid()
  where (s.character_id is null or s.character_id<>me.id)
    and s.level between greatest(1,me.level-3) and me.level+3
 ) x;
$$;

create or replace function public.rest_at_pondok()
returns jsonb language plpgsql security definer set search_path=public as $$
declare c public.characters;
begin
 select * into c from public.characters where owner_id=auth.uid() for update;
 if not found then raise exception 'Watak belum dicipta'; end if;
 if c.last_rest_at is not null and c.last_rest_at>now()-interval '6 hours' then
   raise exception 'Pondok rehat boleh digunakan semula selepas 6 jam'; end if;
 update public.characters set energy=least(max_energy,energy+40),last_rest_at=now(),updated_at=now()
  where id=c.id;
 return public.get_my_dashboard();
end; $$;

create or replace function public.start_shadow_duel(p_opponent_id uuid)
returns jsonb language plpgsql security definer set search_path=public as $$
declare c public.characters; s public.shadow_opponents; m public.matches;
 g_atk int; g_def int; g_hp int;
begin
 select * into c from public.characters where owner_id=auth.uid() for update;
 if not found then raise exception 'Watak belum dicipta'; end if;
 if exists(select 1 from public.matches where character_id=c.id and status='active') then
   raise exception 'Pertarungan lain sedang berjalan'; end if;
 select * into s from public.shadow_opponents where id=p_opponent_id;
 if not found then raise exception 'Bayangan tidak ditemui'; end if;
 if s.character_id=c.id then raise exception 'Tidak boleh lawan bayangan sendiri'; end if;
 if s.level not between greatest(1,c.level-3) and c.level+3 then
   raise exception 'Tahap bayangan terlalu jauh'; end if;
 if exists(select 1 from public.matches where character_id=c.id
     and shadow_opponent_id=s.id and created_at>now()-interval '12 hours') then
   raise exception 'Bayangan ini dalam tempoh rehat 12 jam. Pilih lawan lain'; end if;
 if c.energy<15 then raise exception 'Duel Bayangan memerlukan 15 Tenaga'; end if;
 if c.hp<20 then raise exception 'HP terlalu rendah. Pulihkan HP dahulu'; end if;
 select coalesce(sum(d.atk),0),coalesce(sum(d.defense),0),coalesce(sum(d.hp),0) into g_atk,g_def,g_hp
 from public.character_items ci join public.item_definitions d on d.code=ci.item_code
 where ci.character_id=c.id and ci.equipped;
 update public.characters set energy=energy-15,updated_at=now() where id=c.id;
 insert into public.matches(character_id,kind,shadow_opponent_id,opponent_name,opponent_level,
  player_hp,player_max_hp,player_attack,player_defense,enemy_hp,enemy_max_hp,enemy_attack,enemy_defense,log)
 values(c.id,'shadow',s.id,s.name,s.level,
  least(c.max_hp+g_hp,c.hp+g_hp),c.max_hp+g_hp,c.attack+g_atk,c.defense+g_def,
  s.max_hp,s.max_hp,s.attack,s.defense,
  jsonb_build_array('Duel Bayangan bermula melawan '||s.name||' (Tahap '||s.level||').'))
 returning * into m;
 return to_jsonb(m);
end; $$;

-- finish_match: tambah cabang shadow. Pemain yang dilawan TIDAK rugi apa-apa.
create or replace function public.finish_match(m public.matches,p_status text)
returns public.matches language plpgsql security definer set search_path=public as $$
declare c public.characters; e public.enemy_definitions; v_coins bigint; v_tokens bigint;
begin
 select * into c from public.characters where id=m.character_id for update;
 if p_status='won' and m.kind='shadow' then
  m.reward_coins:=30+12*coalesce(m.opponent_level,1);
  m.reward_xp:=45+15*coalesce(m.opponent_level,1);
  update public.wallets set coins=coins+m.reward_coins,arena_tokens=arena_tokens+1,updated_at=now()
   where character_id=c.id returning coins,arena_tokens into v_coins,v_tokens;
  insert into public.currency_ledger(character_id,currency,amount,balance_after,reason,reference_type,reference_id,idempotency_key)
   values(c.id,'coins',m.reward_coins,v_coins,'shadow_duel_reward','match',m.id::text,'match:'||m.id::text),
         (c.id,'arena_tokens',1,v_tokens,'shadow_duel_reward','match',m.id::text,'match-token:'||m.id::text);
  update public.characters set wins=wins+1,hp=greatest(1,least(max_hp,m.player_hp)),updated_at=now() where id=c.id;
  perform public.apply_xp(c.id,m.reward_xp);
  perform public.record_mission_progress(c.id,'win_2',1);
 elsif p_status='won' then
  select * into e from public.enemy_definitions where code=m.enemy_code;
  m.reward_coins:=e.reward_coins; m.reward_xp:=e.reward_xp;
  update public.wallets set coins=coins+e.reward_coins,updated_at=now()
   where character_id=c.id returning coins into v_coins;
  insert into public.currency_ledger(character_id,currency,amount,balance_after,reason,reference_type,reference_id,idempotency_key)
   values(c.id,'coins',e.reward_coins,v_coins,'match_reward','match',m.id::text,'match:'||m.id::text);
  update public.characters set wins=wins+1,hp=greatest(1,least(max_hp,m.player_hp)),updated_at=now() where id=c.id;
  perform public.apply_xp(c.id,e.reward_xp);
  perform public.record_mission_progress(c.id,'win_2',1);
  if e.kind='boss' then perform public.record_mission_progress(c.id,'boss_1',1); end if;
 else
  m.reward_coins:=0; m.reward_xp:=case when p_status='lost' then 10 else 0 end;
  update public.characters set losses=losses+1,hp=greatest(20,floor(max_hp*0.45)::int),updated_at=now() where id=c.id;
  if m.reward_xp>0 then perform public.apply_xp(c.id,m.reward_xp); end if;
 end if;
 update public.matches set status=p_status,player_hp=m.player_hp,enemy_hp=m.enemy_hp,turn=m.turn,log=m.log,
  reward_coins=m.reward_coins,reward_xp=m.reward_xp,finished_at=now()
 where id=m.id returning * into m;
 return m;
end; $$;
revoke all on function public.finish_match(public.matches,text) from public,authenticated;

revoke all on function public.refresh_my_shadow() from public;
revoke all on function public.list_shadow_opponents() from public;
revoke all on function public.rest_at_pondok() from public;
revoke all on function public.start_shadow_duel(uuid) from public;
grant execute on function public.refresh_my_shadow() to authenticated;
grant execute on function public.list_shadow_opponents() to authenticated;
grant execute on function public.rest_at_pondok() to authenticated;
grant execute on function public.start_shadow_duel(uuid) to authenticated;
commit;


-- ===== pendekar_arena_fasa6.sql =====
-- PENDEKAR ARENA FASA 6: Papan Pendahulu + nama musuh dalam pertarungan
begin;

create or replace function public.get_leaderboard(p_limit int default 20)
returns jsonb language sql security definer set search_path=public stable as $$
 select coalesce(jsonb_agg(x),'[]'::jsonb) from (
  select row_number() over(order by c.level desc,c.wins desc,c.xp desc)::int as rank,
   c.nickname,c.aliran,c.level,c.wins,c.losses,
   (c.owner_id=auth.uid()) as is_me
  from public.characters c
  order by c.level desc,c.wins desc,c.xp desc
  limit least(greatest(coalesce(p_limit,20),1),100)
 ) x;
$$;
revoke all on function public.get_leaderboard(int) from public;
grant execute on function public.get_leaderboard(int) to authenticated;

-- start_match: simpan nama & tahap musuh supaya client boleh paparkan
create or replace function public.start_match(p_enemy_code text)
returns jsonb language plpgsql security definer set search_path=public as $$
declare c public.characters; e public.enemy_definitions; m public.matches;
 g_atk int; g_def int; g_hp int; v_cost int;
begin
 select * into c from public.characters where owner_id=auth.uid() for update;
 if not found then raise exception 'Watak belum dicipta'; end if;
 if exists(select 1 from public.matches where character_id=c.id and status='active') then
   raise exception 'Pertarungan lain sedang berjalan'; end if;
 select * into e from public.enemy_definitions where code=p_enemy_code and is_active;
 if not found then raise exception 'Musuh tidak wujud'; end if;
 v_cost:=case when e.kind='boss' then 20 else 10 end;
 if c.energy<v_cost then raise exception 'Tenaga tidak mencukupi (perlu %)',v_cost; end if;
 if c.hp<20 then raise exception 'HP terlalu rendah. Pulihkan HP dahulu'; end if;
 select coalesce(sum(d.atk),0),coalesce(sum(d.defense),0),coalesce(sum(d.hp),0) into g_atk,g_def,g_hp
 from public.character_items ci join public.item_definitions d on d.code=ci.item_code
 where ci.character_id=c.id and ci.equipped;
 update public.characters set energy=energy-v_cost,updated_at=now() where id=c.id;
 insert into public.matches(character_id,kind,enemy_code,opponent_name,opponent_level,
  player_hp,player_max_hp,player_attack,player_defense,
  enemy_hp,enemy_max_hp,enemy_attack,enemy_defense,log)
 values(c.id,'pve',e.code,e.name,e.level,
  least(c.max_hp+g_hp,c.hp+g_hp),c.max_hp+g_hp,c.attack+g_atk,c.defense+g_def,
  e.hp,e.hp,e.attack,e.defense,
  jsonb_build_array('Pertarungan bermula melawan '||e.name||'.'))
 returning * into m;
 return to_jsonb(m);
end; $$;
commit;


-- ===== pendekar_arena_fasa7.sql =====
-- PENDEKAR ARENA FASA 7: Drop Boss
begin;
alter table public.matches add column if not exists drop_item_code text;
alter table public.matches add column if not exists drop_name text;

create table public.enemy_drops (
 enemy_code text not null references public.enemy_definitions(code),
 item_code text not null references public.item_definitions(code),
 chance numeric not null check(chance>0 and chance<=1),
 primary key(enemy_code,item_code)
);
insert into public.enemy_drops values
('b_1','w_rahsia_pasak',0.12),
('b_6','w_pusaka_bayu',0.08),
('b_6','s_bos_bayu',0.10),
('b_6','p_khadam_bayu',0.03),
('b_7','p_khadam_batu',0.08),
('b_9','a_lagenda_bayang',0.10),
('b_11','a_lagenda_rimba',0.10),
('b_14','w_rahsia_api',0.08),
('b_14','s_bos_api',0.10),
('b_14','p_khadam_api',0.03),
('b_15','w_rahsia_halilintar',0.08),
('b_15','s_bos_petir',0.10),
('b_16','a_lagenda_kayangan',0.10),
('b_16','p_khadam_kayangan',0.03)
on conflict do nothing;
alter table public.enemy_drops enable row level security;
create policy drops_select on public.enemy_drops for select to authenticated using(true);
revoke insert,update,delete on public.enemy_drops from authenticated;
grant select on public.enemy_drops to authenticated;

create or replace function public.finish_match(m public.matches,p_status text)
returns public.matches language plpgsql security definer set search_path=public as $$
declare c public.characters; e public.enemy_definitions; v_coins bigint; v_tokens bigint;
 d record; v_owned boolean;
begin
 select * into c from public.characters where id=m.character_id for update;
 if p_status='won' and m.kind='shadow' then
  m.reward_coins:=30+12*coalesce(m.opponent_level,1);
  m.reward_xp:=45+15*coalesce(m.opponent_level,1);
  update public.wallets set coins=coins+m.reward_coins,arena_tokens=arena_tokens+1,updated_at=now()
   where character_id=c.id returning coins,arena_tokens into v_coins,v_tokens;
  insert into public.currency_ledger(character_id,currency,amount,balance_after,reason,reference_type,reference_id,idempotency_key)
   values(c.id,'coins',m.reward_coins,v_coins,'shadow_duel_reward','match',m.id::text,'match:'||m.id::text),
         (c.id,'arena_tokens',1,v_tokens,'shadow_duel_reward','match',m.id::text,'match-token:'||m.id::text);
  update public.characters set wins=wins+1,hp=greatest(1,least(max_hp,m.player_hp)),updated_at=now() where id=c.id;
  perform public.apply_xp(c.id,m.reward_xp);
  perform public.record_mission_progress(c.id,'win_2',1);
 elsif p_status='won' then
  select * into e from public.enemy_definitions where code=m.enemy_code;
  m.reward_coins:=e.reward_coins; m.reward_xp:=e.reward_xp;
  update public.wallets set coins=coins+e.reward_coins,updated_at=now()
   where character_id=c.id returning coins into v_coins;
  insert into public.currency_ledger(character_id,currency,amount,balance_after,reason,reference_type,reference_id,idempotency_key)
   values(c.id,'coins',e.reward_coins,v_coins,'match_reward','match',m.id::text,'match:'||m.id::text);
  update public.characters set wins=wins+1,hp=greatest(1,least(max_hp,m.player_hp)),updated_at=now() where id=c.id;
  perform public.apply_xp(c.id,e.reward_xp);
  perform public.record_mission_progress(c.id,'win_2',1);
  if e.kind='boss' then
   perform public.record_mission_progress(c.id,'boss_1',1);
   -- undian drop di server, satu item maksimum setiap kemenangan
   for d in select ed.item_code,ed.chance,i.name,i.jenis
            from public.enemy_drops ed join public.item_definitions i on i.code=ed.item_code
            where ed.enemy_code=e.code order by ed.chance loop
     if random() < d.chance then
       select exists(select 1 from public.character_items
         where character_id=c.id and item_code=d.item_code) into v_owned;
       if v_owned then
         update public.wallets set coins=coins+75,updated_at=now()
          where character_id=c.id returning coins into v_coins;
         insert into public.currency_ledger(character_id,currency,amount,balance_after,reason,reference_type,reference_id,idempotency_key)
          values(c.id,'coins',75,v_coins,'duplicate_drop','match',m.id::text,'match-drop:'||m.id::text);
         m.log:=m.log||jsonb_build_array('🎁 Drop '||d.name||' sudah dimiliki, ditukar +75 syiling.');
       else
         insert into public.character_items(character_id,item_code,jenis,equipped)
          values(c.id,d.item_code,d.jenis,false);
         m.drop_item_code:=d.item_code; m.drop_name:=d.name;
         m.log:=m.log||jsonb_build_array('🎁 DROP! Anda memperoleh '||d.name||'!');
       end if;
       exit;
     end if;
   end loop;
  end if;
 else
  m.reward_coins:=0; m.reward_xp:=case when p_status='lost' then 10 else 0 end;
  update public.characters set losses=losses+1,hp=greatest(20,floor(max_hp*0.45)::int),updated_at=now() where id=c.id;
  if m.reward_xp>0 then perform public.apply_xp(c.id,m.reward_xp); end if;
 end if;
 update public.matches set status=p_status,player_hp=m.player_hp,enemy_hp=m.enemy_hp,turn=m.turn,log=m.log,
  reward_coins=m.reward_coins,reward_xp=m.reward_xp,drop_item_code=m.drop_item_code,drop_name=m.drop_name,
  finished_at=now()
 where id=m.id returning * into m;
 return m;
end; $$;
revoke all on function public.finish_match(public.matches,text) from public,authenticated;
commit;


-- ===== pendekar_arena_fasa8.sql =====
-- PENDEKAR ARENA FASA 8: Khadam menyerang bersama
begin;
alter table public.matches add column if not exists pet_name text;
alter table public.matches add column if not exists pet_atk int not null default 0;

create or replace function public.start_match(p_enemy_code text)
returns jsonb language plpgsql security definer set search_path=public as $$
declare c public.characters; e public.enemy_definitions; m public.matches;
 g_atk int; g_def int; g_hp int; v_pet_name text; v_pet_atk int; v_cost int;
begin
 select * into c from public.characters where owner_id=auth.uid() for update;
 if not found then raise exception 'Watak belum dicipta'; end if;
 if exists(select 1 from public.matches where character_id=c.id and status='active') then
   raise exception 'Pertarungan lain sedang berjalan'; end if;
 select * into e from public.enemy_definitions where code=p_enemy_code and is_active;
 if not found then raise exception 'Musuh tidak wujud'; end if;
 v_cost:=case when e.kind='boss' then 20 else 10 end;
 if c.energy<v_cost then raise exception 'Tenaga tidak mencukupi (perlu %)',v_cost; end if;
 if c.hp<20 then raise exception 'HP terlalu rendah. Pulihkan HP dahulu'; end if;
 select coalesce(sum(d.atk),0),coalesce(sum(d.defense),0),coalesce(sum(d.hp),0) into g_atk,g_def,g_hp
 from public.character_items ci join public.item_definitions d on d.code=ci.item_code
 where ci.character_id=c.id and ci.equipped;
 select d.name,d.atk into v_pet_name,v_pet_atk
 from public.character_items ci join public.item_definitions d on d.code=ci.item_code
 where ci.character_id=c.id and ci.jenis='haiwan' and ci.equipped and d.atk>0;
 update public.characters set energy=energy-v_cost,updated_at=now() where id=c.id;
 insert into public.matches(character_id,kind,enemy_code,opponent_name,opponent_level,
  player_hp,player_max_hp,player_attack,player_defense,
  enemy_hp,enemy_max_hp,enemy_attack,enemy_defense,pet_name,pet_atk,log)
 values(c.id,'pve',e.code,e.name,e.level,
  least(c.max_hp+g_hp,c.hp+g_hp),c.max_hp+g_hp,c.attack+g_atk,c.defense+g_def,
  e.hp,e.hp,e.attack,e.defense,v_pet_name,coalesce(v_pet_atk,0),
  jsonb_build_array('Pertarungan bermula melawan '||e.name||'.'))
 returning * into m;
 return to_jsonb(m);
end; $$;

create or replace function public.start_shadow_duel(p_opponent_id uuid)
returns jsonb language plpgsql security definer set search_path=public as $$
declare c public.characters; s public.shadow_opponents; m public.matches;
 g_atk int; g_def int; g_hp int; v_pet_name text; v_pet_atk int;
begin
 select * into c from public.characters where owner_id=auth.uid() for update;
 if not found then raise exception 'Watak belum dicipta'; end if;
 if exists(select 1 from public.matches where character_id=c.id and status='active') then
   raise exception 'Pertarungan lain sedang berjalan'; end if;
 select * into s from public.shadow_opponents where id=p_opponent_id;
 if not found then raise exception 'Bayangan tidak ditemui'; end if;
 if s.character_id=c.id then raise exception 'Tidak boleh lawan bayangan sendiri'; end if;
 if s.level not between greatest(1,c.level-3) and c.level+3 then
   raise exception 'Tahap bayangan terlalu jauh'; end if;
 if exists(select 1 from public.matches where character_id=c.id
     and shadow_opponent_id=s.id and created_at>now()-interval '12 hours') then
   raise exception 'Bayangan ini dalam tempoh rehat 12 jam. Pilih lawan lain'; end if;
 if c.energy<15 then raise exception 'Duel Bayangan memerlukan 15 Tenaga'; end if;
 if c.hp<20 then raise exception 'HP terlalu rendah. Pulihkan HP dahulu'; end if;
 select coalesce(sum(d.atk),0),coalesce(sum(d.defense),0),coalesce(sum(d.hp),0) into g_atk,g_def,g_hp
 from public.character_items ci join public.item_definitions d on d.code=ci.item_code
 where ci.character_id=c.id and ci.equipped;
 select d.name,d.atk into v_pet_name,v_pet_atk
 from public.character_items ci join public.item_definitions d on d.code=ci.item_code
 where ci.character_id=c.id and ci.jenis='haiwan' and ci.equipped and d.atk>0;
 update public.characters set energy=energy-15,updated_at=now() where id=c.id;
 insert into public.matches(character_id,kind,shadow_opponent_id,opponent_name,opponent_level,
  player_hp,player_max_hp,player_attack,player_defense,enemy_hp,enemy_max_hp,enemy_attack,enemy_defense,pet_name,pet_atk,log)
 values(c.id,'shadow',s.id,s.name,s.level,
  least(c.max_hp+g_hp,c.hp+g_hp),c.max_hp+g_hp,c.attack+g_atk,c.defense+g_def,
  s.max_hp,s.max_hp,s.attack,s.defense,v_pet_name,coalesce(v_pet_atk,0),
  jsonb_build_array('Duel Bayangan bermula melawan '||s.name||' (Tahap '||s.level||').'))
 returning * into m;
 return to_jsonb(m);
end; $$;


create or replace function public.act_in_match(p_match_id uuid,p_action text)
returns jsonb language plpgsql security definer set search_path=public as $$
declare m public.matches; c public.characters; j public.item_definitions;
 dmg int; enemy_dmg int; is_crit boolean; eff_roll boolean;
begin
 if p_action not in('attack','guard','retreat','skill') then raise exception 'Tindakan tidak sah'; end if;
 select mt.* into m from public.matches mt join public.characters ch on ch.id=mt.character_id
  where mt.id=p_match_id and ch.owner_id=auth.uid() for update of mt;
 if not found then raise exception 'Pertarungan tidak ditemui'; end if;
 if m.status<>'active' then raise exception 'Pertarungan sudah tamat'; end if;
 select * into c from public.characters where id=m.character_id for update;

 if p_action='retreat' then
  m.log:=m.log||jsonb_build_array('Anda berundur dari gelanggang.');
  m:=public.finish_match(m,'retreated');
  return to_jsonb(m)||jsonb_build_object('dashboard',public.get_my_dashboard());
 end if;

 if p_action='attack' then
  is_crit:=random()<0.12;
  dmg:=greatest(3,round((m.player_attack-m.enemy_defense*m.enemy_def_mult*0.45)*(0.85+random()*0.30)));
  if is_crit then dmg:=round(dmg*1.6); end if;
  m.enemy_hp:=greatest(0,m.enemy_hp-dmg);
  m.log:=m.log||jsonb_build_array(case when is_crit then 'KRITIKAL! ' else '' end||'Anda memberi '||dmg||' kerosakan.');

 elsif p_action='skill' then
  select d.* into j from public.character_items ci
   join public.item_definitions d on d.code=ci.item_code
   where ci.character_id=c.id and ci.jenis='jurus' and ci.equipped;
  if not found then raise exception 'Tiada jurus terpasang'; end if;
  if j.aliran is distinct from c.aliran then raise exception 'Jurus tidak sepadan dengan aliran'; end if;
  if c.energy<50 then raise exception 'Jurus memerlukan 50 Tenaga (ada %)',c.energy; end if;
  update public.characters set energy=energy-50,updated_at=now() where id=c.id;
  dmg:=greatest(3,round((m.player_attack-m.enemy_defense*m.enemy_def_mult*0.45)
        *(0.85+random()*0.30)*coalesce(j.skill_mult,1)));
  m.enemy_hp:=greatest(0,m.enemy_hp-dmg);
  m.log:=m.log||jsonb_build_array('⚡ Jurus '||j.icon||' '||j.name||' memberi '||dmg||' kerosakan!');
  perform public.record_mission_progress(c.id,'skill_1',1);
  eff_roll := random()*100 < coalesce(j.effect_chance,0);
  if eff_roll and m.enemy_hp>0 then
    if j.effect_type in('stun','paralyzed','sleep') then
      m.enemy_skip_turns:=greatest(m.enemy_skip_turns,coalesce(j.effect_turns,1));
      m.log:=m.log||jsonb_build_array('Musuh terkena kesan '||j.effect_type||'!');
    elsif j.effect_type='weaken_atk' then
      m.enemy_atk_mult:=least(m.enemy_atk_mult,1-coalesce(j.effect_value,0)/100.0);
      m.log:=m.log||jsonb_build_array('ATK musuh dilemahkan!');
    elsif j.effect_type='weaken_def' then
      m.enemy_def_mult:=least(m.enemy_def_mult,1-coalesce(j.effect_value,0)/100.0);
      m.log:=m.log||jsonb_build_array('DEF musuh dilemahkan!');
    elsif j.effect_type in('burn','poison') then
      m.enemy_dot:=greatest(m.enemy_dot,coalesce(j.effect_value,0));
      m.enemy_dot_turns:=greatest(m.enemy_dot_turns,coalesce(j.effect_turns,1));
      m.log:=m.log||jsonb_build_array('Musuh terkena kesan '||j.effect_type||'!');
    end if;
  end if;

 else -- guard
  m.log:=m.log||jsonb_build_array('Anda berkuda-kuda dan bertahan.');
  update public.characters set energy=least(max_energy,energy+8) where id=m.character_id;
 end if;

 -- khadam menyerang bersama (35% peluang, hanya selepas Serang/Jurus)
 if p_action in('attack','skill') and m.pet_atk>0 and m.enemy_hp>0 and random()<0.35 then
  dmg:=greatest(2,round(m.pet_atk*(0.8+random()*0.4)));
  m.enemy_hp:=greatest(0,m.enemy_hp-dmg);
  m.log:=m.log||jsonb_build_array('🐾 '||m.pet_name||' menyambar! '||dmg||' kerosakan.');
 end if;

 if m.enemy_hp<=0 then
  m.log:=m.log||jsonb_build_array('Anda menang!');
  m:=public.finish_match(m,'won');
  return to_jsonb(m)||jsonb_build_object('dashboard',public.get_my_dashboard());
 end if;

 -- kesan berterusan pada musuh
 if m.enemy_dot_turns>0 and m.enemy_dot>0 then
  m.enemy_hp:=greatest(0,m.enemy_hp-m.enemy_dot);
  m.enemy_dot_turns:=m.enemy_dot_turns-1;
  m.log:=m.log||jsonb_build_array('Kesan berterusan memberi '||m.enemy_dot||' kerosakan kepada musuh.');
  if m.enemy_hp<=0 then
    m.log:=m.log||jsonb_build_array('Anda menang!');
    m:=public.finish_match(m,'won');
    return to_jsonb(m)||jsonb_build_object('dashboard',public.get_my_dashboard());
  end if;
 end if;

 if m.enemy_skip_turns>0 then
  m.enemy_skip_turns:=m.enemy_skip_turns-1;
  m.log:=m.log||jsonb_build_array('Musuh tidak dapat bergerak giliran ini!');
 else
  enemy_dmg:=greatest(2,round((m.enemy_attack*m.enemy_atk_mult-m.player_defense*0.45)*(0.85+random()*0.30)));
  if p_action='guard' then enemy_dmg:=greatest(1,ceil(enemy_dmg*0.45)::int); end if;
  m.player_hp:=greatest(0,m.player_hp-enemy_dmg);
  m.log:=m.log||jsonb_build_array('Musuh memberi '||enemy_dmg||' kerosakan.');
 end if;
 m.turn:=m.turn+1;

 if m.player_hp<=0 then
  m.log:=m.log||jsonb_build_array('Anda tewas.');
  m:=public.finish_match(m,'lost');
  return to_jsonb(m)||jsonb_build_object('dashboard',public.get_my_dashboard());
 end if;

 update public.matches set player_hp=m.player_hp,enemy_hp=m.enemy_hp,turn=m.turn,log=m.log,
  enemy_skip_turns=m.enemy_skip_turns,enemy_atk_mult=m.enemy_atk_mult,enemy_def_mult=m.enemy_def_mult,
  enemy_dot=m.enemy_dot,enemy_dot_turns=m.enemy_dot_turns
 where id=m.id returning * into m;
 return to_jsonb(m);
end; $$;


commit;


-- ===== pendekar_arena_fasa9.sql =====
-- PENDEKAR ARENA FASA 9: Clan + had bonus tenaga Bertahan
begin;
alter table public.matches add column if not exists guard_count int not null default 0;

create table public.clans (
 code text primary key check(code ~ '^[A-Z0-9]{2,6}$'),
 name text not null check(char_length(trim(name)) between 3 and 40),
 leader_character_id uuid references public.characters(id) on delete set null,
 created_at timestamptz not null default now()
);
create unique index clans_name_lower_uidx on public.clans(lower(trim(name)));
create table public.clan_members (
 character_id uuid primary key references public.characters(id) on delete cascade,
 clan_code text not null references public.clans(code) on delete cascade,
 role text not null default 'ahli' check(role in('ketua','ahli')),
 joined_at timestamptz not null default now()
);
alter table public.clans enable row level security;
alter table public.clan_members enable row level security;
create policy clans_select on public.clans for select to authenticated using(true);
create policy clan_members_select on public.clan_members for select to authenticated using(true);
revoke insert,update,delete on public.clans,public.clan_members from authenticated;
grant select on public.clans,public.clan_members to authenticated;

create or replace function public.create_clan(p_code text,p_name text)
returns jsonb language plpgsql security definer set search_path=public as $$
declare c public.characters; v_coins bigint; v_code text:=upper(trim(p_code));
begin
 select * into c from public.characters where owner_id=auth.uid() for update;
 if not found then raise exception 'Watak belum dicipta'; end if;
 if exists(select 1 from public.clan_members where character_id=c.id) then
   raise exception 'Anda sudah berada dalam clan. Keluar dahulu'; end if;
 if v_code !~ '^[A-Z0-9]{2,6}$' then raise exception 'Kod clan mesti 2-6 aksara huruf/nombor'; end if;
 select coins into v_coins from public.wallets where character_id=c.id for update;
 if v_coins<200 then raise exception 'Menubuhkan clan memerlukan 200 syiling'; end if;
 insert into public.clans(code,name,leader_character_id) values(v_code,trim(p_name),c.id);
 insert into public.clan_members(character_id,clan_code,role) values(c.id,v_code,'ketua');
 update public.characters set clan_code=v_code where id=c.id;
 update public.wallets set coins=coins-200,updated_at=now() where character_id=c.id returning coins into v_coins;
 insert into public.currency_ledger(character_id,currency,amount,balance_after,reason,reference_type,reference_id)
  values(c.id,'coins',-200,v_coins,'create_clan','clan',v_code);
 return public.get_my_clan();
end; $$;

create or replace function public.join_clan(p_code text)
returns jsonb language plpgsql security definer set search_path=public as $$
declare c public.characters; v_code text:=upper(trim(p_code)); v_count int;
begin
 select * into c from public.characters where owner_id=auth.uid() for update;
 if not found then raise exception 'Watak belum dicipta'; end if;
 if exists(select 1 from public.clan_members where character_id=c.id) then
   raise exception 'Anda sudah berada dalam clan. Keluar dahulu'; end if;
 if not exists(select 1 from public.clans where code=v_code) then
   raise exception 'Clan tidak ditemui'; end if;
 select count(*) into v_count from public.clan_members where clan_code=v_code;
 if v_count>=30 then raise exception 'Clan sudah penuh (30 ahli)'; end if;
 insert into public.clan_members(character_id,clan_code) values(c.id,v_code);
 update public.characters set clan_code=v_code where id=c.id;
 return public.get_my_clan();
end; $$;

create or replace function public.leave_clan()
returns jsonb language plpgsql security definer set search_path=public as $$
declare c public.characters; v_code text; v_role text; v_next uuid;
begin
 select * into c from public.characters where owner_id=auth.uid() for update;
 select clan_code,role into v_code,v_role from public.clan_members where character_id=c.id;
 if not found then raise exception 'Anda tidak berada dalam clan'; end if;
 delete from public.clan_members where character_id=c.id;
 update public.characters set clan_code=null where id=c.id;
 if v_role='ketua' then
   select character_id into v_next from public.clan_members
    where clan_code=v_code order by joined_at limit 1;
   if v_next is null then
     delete from public.clans where code=v_code;
   else
     update public.clan_members set role='ketua' where character_id=v_next;
     update public.clans set leader_character_id=v_next where code=v_code;
   end if;
 end if;
 return jsonb_build_object('left',v_code);
end; $$;

create or replace function public.get_my_clan()
returns jsonb language sql security definer set search_path=public stable as $$
 select case when cl.code is null then null else jsonb_build_object(
  'code',cl.code,'name',cl.name,
  'members',(select coalesce(jsonb_agg(jsonb_build_object(
     'nickname',ch.nickname,'level',ch.level,'wins',ch.wins,'role',cm.role)
     order by cm.role,ch.level desc),'[]'::jsonb)
   from public.clan_members cm join public.characters ch on ch.id=cm.character_id
   where cm.clan_code=cl.code))
 end
 from public.characters c
 left join public.clan_members m on m.character_id=c.id
 left join public.clans cl on cl.code=m.clan_code
 where c.owner_id=auth.uid();
$$;

create or replace function public.list_clans()
returns jsonb language sql security definer set search_path=public stable as $$
 select coalesce(jsonb_agg(x order by x.total_wins desc),'[]'::jsonb) from (
  select cl.code,cl.name,count(cm.character_id)::int as members,
   coalesce(sum(ch.wins),0)::int as total_wins,
   coalesce(sum(ch.level),0)::int as total_level
  from public.clans cl
  left join public.clan_members cm on cm.clan_code=cl.code
  left join public.characters ch on ch.id=cm.character_id
  group by cl.code,cl.name
 ) x;
$$;

revoke all on function public.create_clan(text,text) from public;
revoke all on function public.join_clan(text) from public;
revoke all on function public.leave_clan() from public;
revoke all on function public.get_my_clan() from public;
revoke all on function public.list_clans() from public;
grant execute on function public.create_clan(text,text) to authenticated;
grant execute on function public.join_clan(text) to authenticated;
grant execute on function public.leave_clan() to authenticated;
grant execute on function public.get_my_clan() to authenticated;
grant execute on function public.list_clans() to authenticated;

create or replace function public.act_in_match(p_match_id uuid,p_action text)
returns jsonb language plpgsql security definer set search_path=public as $$
declare m public.matches; c public.characters; j public.item_definitions;
 dmg int; enemy_dmg int; is_crit boolean; eff_roll boolean;
begin
 if p_action not in('attack','guard','retreat','skill') then raise exception 'Tindakan tidak sah'; end if;
 select mt.* into m from public.matches mt join public.characters ch on ch.id=mt.character_id
  where mt.id=p_match_id and ch.owner_id=auth.uid() for update of mt;
 if not found then raise exception 'Pertarungan tidak ditemui'; end if;
 if m.status<>'active' then raise exception 'Pertarungan sudah tamat'; end if;
 select * into c from public.characters where id=m.character_id for update;

 if p_action='retreat' then
  m.log:=m.log||jsonb_build_array('Anda berundur dari gelanggang.');
  m:=public.finish_match(m,'retreated');
  return to_jsonb(m)||jsonb_build_object('dashboard',public.get_my_dashboard());
 end if;

 if p_action='attack' then
  is_crit:=random()<0.12;
  dmg:=greatest(3,round((m.player_attack-m.enemy_defense*m.enemy_def_mult*0.45)*(0.85+random()*0.30)));
  if is_crit then dmg:=round(dmg*1.6); end if;
  m.enemy_hp:=greatest(0,m.enemy_hp-dmg);
  m.log:=m.log||jsonb_build_array(case when is_crit then 'KRITIKAL! ' else '' end||'Anda memberi '||dmg||' kerosakan.');

 elsif p_action='skill' then
  select d.* into j from public.character_items ci
   join public.item_definitions d on d.code=ci.item_code
   where ci.character_id=c.id and ci.jenis='jurus' and ci.equipped;
  if not found then raise exception 'Tiada jurus terpasang'; end if;
  if j.aliran is distinct from c.aliran then raise exception 'Jurus tidak sepadan dengan aliran'; end if;
  if c.energy<50 then raise exception 'Jurus memerlukan 50 Tenaga (ada %)',c.energy; end if;
  update public.characters set energy=energy-50,updated_at=now() where id=c.id;
  dmg:=greatest(3,round((m.player_attack-m.enemy_defense*m.enemy_def_mult*0.45)
        *(0.85+random()*0.30)*coalesce(j.skill_mult,1)));
  m.enemy_hp:=greatest(0,m.enemy_hp-dmg);
  m.log:=m.log||jsonb_build_array('⚡ Jurus '||j.icon||' '||j.name||' memberi '||dmg||' kerosakan!');
  perform public.record_mission_progress(c.id,'skill_1',1);
  eff_roll := random()*100 < coalesce(j.effect_chance,0);
  if eff_roll and m.enemy_hp>0 then
    if j.effect_type in('stun','paralyzed','sleep') then
      m.enemy_skip_turns:=greatest(m.enemy_skip_turns,coalesce(j.effect_turns,1));
      m.log:=m.log||jsonb_build_array('Musuh terkena kesan '||j.effect_type||'!');
    elsif j.effect_type='weaken_atk' then
      m.enemy_atk_mult:=least(m.enemy_atk_mult,1-coalesce(j.effect_value,0)/100.0);
      m.log:=m.log||jsonb_build_array('ATK musuh dilemahkan!');
    elsif j.effect_type='weaken_def' then
      m.enemy_def_mult:=least(m.enemy_def_mult,1-coalesce(j.effect_value,0)/100.0);
      m.log:=m.log||jsonb_build_array('DEF musuh dilemahkan!');
    elsif j.effect_type in('burn','poison') then
      m.enemy_dot:=greatest(m.enemy_dot,coalesce(j.effect_value,0));
      m.enemy_dot_turns:=greatest(m.enemy_dot_turns,coalesce(j.effect_turns,1));
      m.log:=m.log||jsonb_build_array('Musuh terkena kesan '||j.effect_type||'!');
    end if;
  end if;

 else -- guard
  m.guard_count:=m.guard_count+1;
  if m.guard_count<=3 then
    m.log:=m.log||jsonb_build_array('Anda berkuda-kuda dan bertahan. (+8 tenaga)');
    update public.characters set energy=least(max_energy,energy+8) where id=m.character_id;
  else
    m.log:=m.log||jsonb_build_array('Anda berkuda-kuda dan bertahan.');
  end if;
 end if;

 -- khadam menyerang bersama (35% peluang, hanya selepas Serang/Jurus)
 if p_action in('attack','skill') and m.pet_atk>0 and m.enemy_hp>0 and random()<0.35 then
  dmg:=greatest(2,round(m.pet_atk*(0.8+random()*0.4)));
  m.enemy_hp:=greatest(0,m.enemy_hp-dmg);
  m.log:=m.log||jsonb_build_array('🐾 '||m.pet_name||' menyambar! '||dmg||' kerosakan.');
 end if;

 if m.enemy_hp<=0 then
  m.log:=m.log||jsonb_build_array('Anda menang!');
  m:=public.finish_match(m,'won');
  return to_jsonb(m)||jsonb_build_object('dashboard',public.get_my_dashboard());
 end if;

 -- kesan berterusan pada musuh
 if m.enemy_dot_turns>0 and m.enemy_dot>0 then
  m.enemy_hp:=greatest(0,m.enemy_hp-m.enemy_dot);
  m.enemy_dot_turns:=m.enemy_dot_turns-1;
  m.log:=m.log||jsonb_build_array('Kesan berterusan memberi '||m.enemy_dot||' kerosakan kepada musuh.');
  if m.enemy_hp<=0 then
    m.log:=m.log||jsonb_build_array('Anda menang!');
    m:=public.finish_match(m,'won');
    return to_jsonb(m)||jsonb_build_object('dashboard',public.get_my_dashboard());
  end if;
 end if;

 if m.enemy_skip_turns>0 then
  m.enemy_skip_turns:=m.enemy_skip_turns-1;
  m.log:=m.log||jsonb_build_array('Musuh tidak dapat bergerak giliran ini!');
 else
  enemy_dmg:=greatest(2,round((m.enemy_attack*m.enemy_atk_mult-m.player_defense*0.45)*(0.85+random()*0.30)));
  if p_action='guard' then enemy_dmg:=greatest(1,ceil(enemy_dmg*0.45)::int); end if;
  m.player_hp:=greatest(0,m.player_hp-enemy_dmg);
  m.log:=m.log||jsonb_build_array('Musuh memberi '||enemy_dmg||' kerosakan.');
 end if;
 m.turn:=m.turn+1;

 if m.player_hp<=0 then
  m.log:=m.log||jsonb_build_array('Anda tewas.');
  m:=public.finish_match(m,'lost');
  return to_jsonb(m)||jsonb_build_object('dashboard',public.get_my_dashboard());
 end if;

 update public.matches set player_hp=m.player_hp,enemy_hp=m.enemy_hp,turn=m.turn,log=m.log,
  enemy_skip_turns=m.enemy_skip_turns,enemy_atk_mult=m.enemy_atk_mult,enemy_def_mult=m.enemy_def_mult,
  enemy_dot=m.enemy_dot,enemy_dot_turns=m.enemy_dot_turns,guard_count=m.guard_count
 where id=m.id returning * into m;
 return to_jsonb(m);
end; $$;



commit;


-- ===== pendekar_arena_fasa10.sql =====
-- PENDEKAR ARENA FASA 10: Naik Taraf Item (Token Arena + Syiling)
-- Maksimum +5. Setiap tahap: +10% statistik asas item (minimum +1 bagi statistik > 0).
begin;
alter table public.character_items add column if not exists upgrade_level int not null default 0
 check (upgrade_level between 0 and 5);

create or replace function public.upgrade_cost(p_level int)
returns jsonb language sql immutable as $$
 select case p_level
  when 0 then jsonb_build_object('tokens',1,'coins',50)
  when 1 then jsonb_build_object('tokens',1,'coins',100)
  when 2 then jsonb_build_object('tokens',2,'coins',150)
  when 3 then jsonb_build_object('tokens',2,'coins',200)
  when 4 then jsonb_build_object('tokens',3,'coins',300)
  else null end;
$$;

create or replace function public.get_my_inventory()
returns jsonb language sql security definer set search_path=public stable as $$
 select coalesce(jsonb_agg(x order by x.jenis,x.name),'[]'::jsonb) from (
  select d.code,d.name,d.jenis,d.unsur,d.icon,ci.equipped,ci.upgrade_level,
   (d.atk+greatest(round(d.atk*0.10*ci.upgrade_level)::int,case when d.atk>0 then ci.upgrade_level else 0 end)) as atk, (d.defense+greatest(round(d.defense*0.10*ci.upgrade_level)::int,case when d.defense>0 then ci.upgrade_level else 0 end)) as defense, (d.hp+greatest(round(d.hp*0.10*ci.upgrade_level)::int,case when d.hp>0 then ci.upgrade_level else 0 end)) as hp,
   public.upgrade_cost(ci.upgrade_level) as next_cost
  from public.characters c
  join public.character_items ci on ci.character_id=c.id
  join public.item_definitions d on d.code=ci.item_code
  where c.owner_id=auth.uid()
 ) x;
$$;

create or replace function public.upgrade_item(p_item_code text)
returns jsonb language plpgsql security definer set search_path=public as $$
declare c public.characters; v_level int; v_tokens_cost int; v_coins_cost int;
 v_coins bigint; v_tokens bigint;
begin
 select * into c from public.characters where owner_id=auth.uid() for update;
 if not found then raise exception 'Watak belum dicipta'; end if;
 select upgrade_level into v_level from public.character_items
  where character_id=c.id and item_code=p_item_code for update;
 if not found then raise exception 'Item tidak dimiliki'; end if;
 if v_level>=5 then raise exception 'Item sudah maksimum +5'; end if;
 v_tokens_cost:=(public.upgrade_cost(v_level)->>'tokens')::int;
 v_coins_cost:=(public.upgrade_cost(v_level)->>'coins')::int;
 select coins,arena_tokens into v_coins,v_tokens from public.wallets
  where character_id=c.id for update;
 if v_tokens<v_tokens_cost then
   raise exception 'Token Arena tidak mencukupi (perlu %)',v_tokens_cost; end if;
 if v_coins<v_coins_cost then
   raise exception 'Syiling tidak mencukupi (perlu %)',v_coins_cost; end if;
 update public.wallets set coins=coins-v_coins_cost,
  arena_tokens=arena_tokens-v_tokens_cost,updated_at=now()
  where character_id=c.id returning coins,arena_tokens into v_coins,v_tokens;
 insert into public.currency_ledger(character_id,currency,amount,balance_after,reason,reference_type,reference_id)
  values(c.id,'arena_tokens',-v_tokens_cost,v_tokens,'upgrade_item','item',p_item_code),
        (c.id,'coins',-v_coins_cost,v_coins,'upgrade_item','item',p_item_code);
 update public.character_items set upgrade_level=upgrade_level+1
  where character_id=c.id and item_code=p_item_code;
 return public.get_my_inventory();
end; $$;

revoke all on function public.upgrade_item(text) from public;
revoke all on function public.get_my_inventory() from public;
grant execute on function public.upgrade_item(text) to authenticated;
grant execute on function public.get_my_inventory() to authenticated;

create or replace function public.start_match(p_enemy_code text)
returns jsonb language plpgsql security definer set search_path=public as $$
declare c public.characters; e public.enemy_definitions; m public.matches;
 g_atk int; g_def int; g_hp int; v_pet_name text; v_pet_atk int; v_cost int;
begin
 select * into c from public.characters where owner_id=auth.uid() for update;
 if not found then raise exception 'Watak belum dicipta'; end if;
 if exists(select 1 from public.matches where character_id=c.id and status='active') then
   raise exception 'Pertarungan lain sedang berjalan'; end if;
 select * into e from public.enemy_definitions where code=p_enemy_code and is_active;
 if not found then raise exception 'Musuh tidak wujud'; end if;
 v_cost:=case when e.kind='boss' then 20 else 10 end;
 if c.energy<v_cost then raise exception 'Tenaga tidak mencukupi (perlu %)',v_cost; end if;
 if c.hp<20 then raise exception 'HP terlalu rendah. Pulihkan HP dahulu'; end if;
 select coalesce(sum(d.atk+greatest(round(d.atk*0.10*ci.upgrade_level)::int,case when d.atk>0 then ci.upgrade_level else 0 end)),0),coalesce(sum(d.defense+greatest(round(d.defense*0.10*ci.upgrade_level)::int,case when d.defense>0 then ci.upgrade_level else 0 end)),0),coalesce(sum(d.hp+greatest(round(d.hp*0.10*ci.upgrade_level)::int,case when d.hp>0 then ci.upgrade_level else 0 end)),0) into g_atk,g_def,g_hp
 from public.character_items ci join public.item_definitions d on d.code=ci.item_code
 where ci.character_id=c.id and ci.equipped;
 select d.name,(d.atk+greatest(round(d.atk*0.10*ci.upgrade_level)::int,case when d.atk>0 then ci.upgrade_level else 0 end)) into v_pet_name,v_pet_atk
 from public.character_items ci join public.item_definitions d on d.code=ci.item_code
 where ci.character_id=c.id and ci.jenis='haiwan' and ci.equipped and d.atk>0;
 update public.characters set energy=energy-v_cost,updated_at=now() where id=c.id;
 insert into public.matches(character_id,kind,enemy_code,opponent_name,opponent_level,
  player_hp,player_max_hp,player_attack,player_defense,
  enemy_hp,enemy_max_hp,enemy_attack,enemy_defense,pet_name,pet_atk,log)
 values(c.id,'pve',e.code,e.name,e.level,
  least(c.max_hp+g_hp,c.hp+g_hp),c.max_hp+g_hp,c.attack+g_atk,c.defense+g_def,
  e.hp,e.hp,e.attack,e.defense,v_pet_name,coalesce(v_pet_atk,0),
  jsonb_build_array('Pertarungan bermula melawan '||e.name||'.'))
 returning * into m;
 return to_jsonb(m);
end; $$;

create or replace function public.start_shadow_duel(p_opponent_id uuid)
returns jsonb language plpgsql security definer set search_path=public as $$
declare c public.characters; s public.shadow_opponents; m public.matches;
 g_atk int; g_def int; g_hp int; v_pet_name text; v_pet_atk int;
begin
 select * into c from public.characters where owner_id=auth.uid() for update;
 if not found then raise exception 'Watak belum dicipta'; end if;
 if exists(select 1 from public.matches where character_id=c.id and status='active') then
   raise exception 'Pertarungan lain sedang berjalan'; end if;
 select * into s from public.shadow_opponents where id=p_opponent_id;
 if not found then raise exception 'Bayangan tidak ditemui'; end if;
 if s.character_id=c.id then raise exception 'Tidak boleh lawan bayangan sendiri'; end if;
 if s.level not between greatest(1,c.level-3) and c.level+3 then
   raise exception 'Tahap bayangan terlalu jauh'; end if;
 if exists(select 1 from public.matches where character_id=c.id
     and shadow_opponent_id=s.id and created_at>now()-interval '12 hours') then
   raise exception 'Bayangan ini dalam tempoh rehat 12 jam. Pilih lawan lain'; end if;
 if c.energy<15 then raise exception 'Duel Bayangan memerlukan 15 Tenaga'; end if;
 if c.hp<20 then raise exception 'HP terlalu rendah. Pulihkan HP dahulu'; end if;
 select coalesce(sum(d.atk+greatest(round(d.atk*0.10*ci.upgrade_level)::int,case when d.atk>0 then ci.upgrade_level else 0 end)),0),coalesce(sum(d.defense+greatest(round(d.defense*0.10*ci.upgrade_level)::int,case when d.defense>0 then ci.upgrade_level else 0 end)),0),coalesce(sum(d.hp+greatest(round(d.hp*0.10*ci.upgrade_level)::int,case when d.hp>0 then ci.upgrade_level else 0 end)),0) into g_atk,g_def,g_hp
 from public.character_items ci join public.item_definitions d on d.code=ci.item_code
 where ci.character_id=c.id and ci.equipped;
 select d.name,(d.atk+greatest(round(d.atk*0.10*ci.upgrade_level)::int,case when d.atk>0 then ci.upgrade_level else 0 end)) into v_pet_name,v_pet_atk
 from public.character_items ci join public.item_definitions d on d.code=ci.item_code
 where ci.character_id=c.id and ci.jenis='haiwan' and ci.equipped and d.atk>0;
 update public.characters set energy=energy-15,updated_at=now() where id=c.id;
 insert into public.matches(character_id,kind,shadow_opponent_id,opponent_name,opponent_level,
  player_hp,player_max_hp,player_attack,player_defense,enemy_hp,enemy_max_hp,enemy_attack,enemy_defense,pet_name,pet_atk,log)
 values(c.id,'shadow',s.id,s.name,s.level,
  least(c.max_hp+g_hp,c.hp+g_hp),c.max_hp+g_hp,c.attack+g_atk,c.defense+g_def,
  s.max_hp,s.max_hp,s.attack,s.defense,v_pet_name,coalesce(v_pet_atk,0),
  jsonb_build_array('Duel Bayangan bermula melawan '||s.name||' (Tahap '||s.level||').'))
 returning * into m;
 return to_jsonb(m);
end; $$;

commit;


-- ===== pendekar_arena_fasa11.sql =====
-- PENDEKAR ARENA FASA 11: Resonans Unsur
-- Senjata dan khadam unsur sama = ATK gear +15% (dikira server semasa pertarungan bermula)
-- PENTING: jalankan Fasa 10 dahulu.
begin;
update public.item_definitions set unsur='tanah'  where code='w_rahsia_pasak';
update public.item_definitions set unsur='petir'  where code='w_rahsia_halilintar';
update public.item_definitions set unsur='api'    where code='w_rahsia_api';
update public.item_definitions set unsur='angin'  where code='w_pusaka_bayu';

create or replace function public.start_match(p_enemy_code text)
returns jsonb language plpgsql security definer set search_path=public as $$
declare c public.characters; e public.enemy_definitions; m public.matches;
 g_atk int; g_def int; g_hp int; v_pet_name text; v_pet_atk int; v_w_unsur text; v_p_unsur text; v_res text; v_cost int;
begin
 select * into c from public.characters where owner_id=auth.uid() for update;
 if not found then raise exception 'Watak belum dicipta'; end if;
 if exists(select 1 from public.matches where character_id=c.id and status='active') then
   raise exception 'Pertarungan lain sedang berjalan'; end if;
 select * into e from public.enemy_definitions where code=p_enemy_code and is_active;
 if not found then raise exception 'Musuh tidak wujud'; end if;
 v_cost:=case when e.kind='boss' then 20 else 10 end;
 if c.energy<v_cost then raise exception 'Tenaga tidak mencukupi (perlu %)',v_cost; end if;
 if c.hp<20 then raise exception 'HP terlalu rendah. Pulihkan HP dahulu'; end if;
 select coalesce(sum(d.atk+greatest(round(d.atk*0.10*ci.upgrade_level)::int,case when d.atk>0 then ci.upgrade_level else 0 end)),0),coalesce(sum(d.defense+greatest(round(d.defense*0.10*ci.upgrade_level)::int,case when d.defense>0 then ci.upgrade_level else 0 end)),0),coalesce(sum(d.hp+greatest(round(d.hp*0.10*ci.upgrade_level)::int,case when d.hp>0 then ci.upgrade_level else 0 end)),0) into g_atk,g_def,g_hp
 from public.character_items ci join public.item_definitions d on d.code=ci.item_code
 where ci.character_id=c.id and ci.equipped;
 select d.name,(d.atk+greatest(round(d.atk*0.10*ci.upgrade_level)::int,case when d.atk>0 then ci.upgrade_level else 0 end)) into v_pet_name,v_pet_atk
 from public.character_items ci join public.item_definitions d on d.code=ci.item_code
 where ci.character_id=c.id and ci.jenis='haiwan' and ci.equipped and d.atk>0;
 select max(case when ci.jenis='senjata' then d.unsur end),
        max(case when ci.jenis='haiwan' then d.unsur end)
   into v_w_unsur,v_p_unsur
  from public.character_items ci join public.item_definitions d on d.code=ci.item_code
  where ci.character_id=c.id and ci.equipped;
 if v_w_unsur is not null and v_w_unsur=v_p_unsur then
   v_res:=v_w_unsur; g_atk:=round(g_atk*1.15);
 end if;
 update public.characters set energy=energy-v_cost,updated_at=now() where id=c.id;
 insert into public.matches(character_id,kind,enemy_code,opponent_name,opponent_level,
  player_hp,player_max_hp,player_attack,player_defense,
  enemy_hp,enemy_max_hp,enemy_attack,enemy_defense,pet_name,pet_atk,log)
 values(c.id,'pve',e.code,e.name,e.level,
  least(c.max_hp+g_hp,c.hp+g_hp),c.max_hp+g_hp,c.attack+g_atk,c.defense+g_def,
  e.hp,e.hp,e.attack,e.defense,v_pet_name,coalesce(v_pet_atk,0),
  jsonb_build_array('Pertarungan bermula melawan '||e.name||'.')||case when v_res is null then '[]'::jsonb else jsonb_build_array('✨ Resonans unsur '||v_res||' aktif! ATK gear +15%.') end)
 returning * into m;
 return to_jsonb(m);
end; $$;

create or replace function public.start_shadow_duel(p_opponent_id uuid)
returns jsonb language plpgsql security definer set search_path=public as $$
declare c public.characters; s public.shadow_opponents; m public.matches;
 g_atk int; g_def int; g_hp int; v_pet_name text; v_pet_atk int; v_w_unsur text; v_p_unsur text; v_res text;
begin
 select * into c from public.characters where owner_id=auth.uid() for update;
 if not found then raise exception 'Watak belum dicipta'; end if;
 if exists(select 1 from public.matches where character_id=c.id and status='active') then
   raise exception 'Pertarungan lain sedang berjalan'; end if;
 select * into s from public.shadow_opponents where id=p_opponent_id;
 if not found then raise exception 'Bayangan tidak ditemui'; end if;
 if s.character_id=c.id then raise exception 'Tidak boleh lawan bayangan sendiri'; end if;
 if s.level not between greatest(1,c.level-3) and c.level+3 then
   raise exception 'Tahap bayangan terlalu jauh'; end if;
 if exists(select 1 from public.matches where character_id=c.id
     and shadow_opponent_id=s.id and created_at>now()-interval '12 hours') then
   raise exception 'Bayangan ini dalam tempoh rehat 12 jam. Pilih lawan lain'; end if;
 if c.energy<15 then raise exception 'Duel Bayangan memerlukan 15 Tenaga'; end if;
 if c.hp<20 then raise exception 'HP terlalu rendah. Pulihkan HP dahulu'; end if;
 select coalesce(sum(d.atk+greatest(round(d.atk*0.10*ci.upgrade_level)::int,case when d.atk>0 then ci.upgrade_level else 0 end)),0),coalesce(sum(d.defense+greatest(round(d.defense*0.10*ci.upgrade_level)::int,case when d.defense>0 then ci.upgrade_level else 0 end)),0),coalesce(sum(d.hp+greatest(round(d.hp*0.10*ci.upgrade_level)::int,case when d.hp>0 then ci.upgrade_level else 0 end)),0) into g_atk,g_def,g_hp
 from public.character_items ci join public.item_definitions d on d.code=ci.item_code
 where ci.character_id=c.id and ci.equipped;
 select d.name,(d.atk+greatest(round(d.atk*0.10*ci.upgrade_level)::int,case when d.atk>0 then ci.upgrade_level else 0 end)) into v_pet_name,v_pet_atk
 from public.character_items ci join public.item_definitions d on d.code=ci.item_code
 where ci.character_id=c.id and ci.jenis='haiwan' and ci.equipped and d.atk>0;
 select max(case when ci.jenis='senjata' then d.unsur end),
        max(case when ci.jenis='haiwan' then d.unsur end)
   into v_w_unsur,v_p_unsur
  from public.character_items ci join public.item_definitions d on d.code=ci.item_code
  where ci.character_id=c.id and ci.equipped;
 if v_w_unsur is not null and v_w_unsur=v_p_unsur then
   v_res:=v_w_unsur; g_atk:=round(g_atk*1.15);
 end if;
 update public.characters set energy=energy-15,updated_at=now() where id=c.id;
 insert into public.matches(character_id,kind,shadow_opponent_id,opponent_name,opponent_level,
  player_hp,player_max_hp,player_attack,player_defense,enemy_hp,enemy_max_hp,enemy_attack,enemy_defense,pet_name,pet_atk,log)
 values(c.id,'shadow',s.id,s.name,s.level,
  least(c.max_hp+g_hp,c.hp+g_hp),c.max_hp+g_hp,c.attack+g_atk,c.defense+g_def,
  s.max_hp,s.max_hp,s.attack,s.defense,v_pet_name,coalesce(v_pet_atk,0),
  jsonb_build_array('Duel Bayangan bermula melawan '||s.name||' (Tahap '||s.level||').')||case when v_res is null then '[]'::jsonb else jsonb_build_array('✨ Resonans unsur '||v_res||' aktif! ATK gear +15%.') end)
 returning * into m;
 return to_jsonb(m);
end; $$;

commit;


-- ===== pendekar_arena_fasa12.sql =====
-- PENDEKAR ARENA FASA 12: Gerbang Tahap + imbangan DEF boss awal
begin;
update public.enemy_definitions set defense=20 where code='b_2';
update public.enemy_definitions set defense=24 where code='b_3';
update public.enemy_definitions set defense=28 where code='b_4';
update public.enemy_definitions set defense=32 where code='b_5';

create or replace function public.start_match(p_enemy_code text)
returns jsonb language plpgsql security definer set search_path=public as $$
declare c public.characters; e public.enemy_definitions; m public.matches;
 g_atk int; g_def int; g_hp int; v_pet_name text; v_pet_atk int; v_w_unsur text; v_p_unsur text; v_res text; v_cost int;
begin
 select * into c from public.characters where owner_id=auth.uid() for update;
 if not found then raise exception 'Watak belum dicipta'; end if;
 if exists(select 1 from public.matches where character_id=c.id and status='active') then
   raise exception 'Pertarungan lain sedang berjalan'; end if;
 select * into e from public.enemy_definitions where code=p_enemy_code and is_active;
 if not found then raise exception 'Musuh tidak wujud'; end if;
 if e.level>c.level+2 then
   raise exception 'Musuh ini terlalu kuat. Perlu Tahap % dahulu',e.level-2; end if;
 v_cost:=case when e.kind='boss' then 20 else 10 end;
 if c.energy<v_cost then raise exception 'Tenaga tidak mencukupi (perlu %)',v_cost; end if;
 if c.hp<20 then raise exception 'HP terlalu rendah. Pulihkan HP dahulu'; end if;
 select coalesce(sum(d.atk+greatest(round(d.atk*0.10*ci.upgrade_level)::int,case when d.atk>0 then ci.upgrade_level else 0 end)),0),coalesce(sum(d.defense+greatest(round(d.defense*0.10*ci.upgrade_level)::int,case when d.defense>0 then ci.upgrade_level else 0 end)),0),coalesce(sum(d.hp+greatest(round(d.hp*0.10*ci.upgrade_level)::int,case when d.hp>0 then ci.upgrade_level else 0 end)),0) into g_atk,g_def,g_hp
 from public.character_items ci join public.item_definitions d on d.code=ci.item_code
 where ci.character_id=c.id and ci.equipped;
 select d.name,(d.atk+greatest(round(d.atk*0.10*ci.upgrade_level)::int,case when d.atk>0 then ci.upgrade_level else 0 end)) into v_pet_name,v_pet_atk
 from public.character_items ci join public.item_definitions d on d.code=ci.item_code
 where ci.character_id=c.id and ci.jenis='haiwan' and ci.equipped and d.atk>0;
 select max(case when ci.jenis='senjata' then d.unsur end),
        max(case when ci.jenis='haiwan' then d.unsur end)
   into v_w_unsur,v_p_unsur
  from public.character_items ci join public.item_definitions d on d.code=ci.item_code
  where ci.character_id=c.id and ci.equipped;
 if v_w_unsur is not null and v_w_unsur=v_p_unsur then
   v_res:=v_w_unsur; g_atk:=round(g_atk*1.15);
 end if;
 update public.characters set energy=energy-v_cost,updated_at=now() where id=c.id;
 insert into public.matches(character_id,kind,enemy_code,opponent_name,opponent_level,
  player_hp,player_max_hp,player_attack,player_defense,
  enemy_hp,enemy_max_hp,enemy_attack,enemy_defense,pet_name,pet_atk,log)
 values(c.id,'pve',e.code,e.name,e.level,
  least(c.max_hp+g_hp,c.hp+g_hp),c.max_hp+g_hp,c.attack+g_atk,c.defense+g_def,
  e.hp,e.hp,e.attack,e.defense,v_pet_name,coalesce(v_pet_atk,0),
  jsonb_build_array('Pertarungan bermula melawan '||e.name||'.')||case when v_res is null then '[]'::jsonb else jsonb_build_array('✨ Resonans unsur '||v_res||' aktif! ATK gear +15%.') end)
 returning * into m;
 return to_jsonb(m);
end; $$;

commit;


-- ===== pendekar_arena_fasa13.sql =====
-- PENDEKAR ARENA FASA 13: Boss Clan (HP dikongsi seluruh clan)
begin;
create table public.clan_boss_instances (
 id uuid primary key default gen_random_uuid(),
 clan_code text not null references public.clans(code) on delete cascade,
 boss_name text not null, max_hp int not null, hp int not null,
 status text not null default 'active' check(status in('active','defeated')),
 summoned_by uuid references public.characters(id),
 created_at timestamptz not null default now(), defeated_at timestamptz
);
create unique index clan_boss_one_active on public.clan_boss_instances(clan_code) where status='active';
create table public.clan_boss_contributions (
 boss_id uuid not null references public.clan_boss_instances(id) on delete cascade,
 character_id uuid not null references public.characters(id) on delete cascade,
 damage bigint not null default 0, attacks int not null default 0,
 last_attack_at timestamptz,
 primary key(boss_id,character_id)
);
alter table public.clan_boss_instances enable row level security;
alter table public.clan_boss_contributions enable row level security;
revoke all on public.clan_boss_instances,public.clan_boss_contributions from authenticated;

create or replace function public.get_clan_boss()
returns jsonb language sql security definer set search_path=public stable as $$
 select case when b.id is null then null else jsonb_build_object(
  'id',b.id,'boss_name',b.boss_name,'hp',b.hp,'max_hp',b.max_hp,'status',b.status,
  'contributions',(select coalesce(jsonb_agg(jsonb_build_object(
     'nickname',ch.nickname,'damage',cb.damage,'attacks',cb.attacks)
     order by cb.damage desc),'[]'::jsonb)
   from public.clan_boss_contributions cb
   join public.characters ch on ch.id=cb.character_id where cb.boss_id=b.id))
 end
 from public.characters c
 left join public.clan_members m on m.character_id=c.id
 left join lateral (select * from public.clan_boss_instances
   where clan_code=m.clan_code order by created_at desc limit 1) b on true
 where c.owner_id=auth.uid();
$$;

create or replace function public.summon_clan_boss()
returns jsonb language plpgsql security definer set search_path=public as $$
declare c public.characters; v_code text; v_role text; v_members int; v_hp int;
 v_names text[]:=array['Sang Penunggu Gerbang Clover','Raksasa Akar Purba','Siluman Tasik Hitam','Gergasi Gunung Berapi Tidur'];
begin
 select * into c from public.characters where owner_id=auth.uid();
 select clan_code,role into v_code,v_role from public.clan_members where character_id=c.id;
 if not found then raise exception 'Anda tidak berada dalam clan'; end if;
 if v_role<>'ketua' then raise exception 'Hanya ketua clan boleh menyeru Boss Clan'; end if;
 if exists(select 1 from public.clan_boss_instances where clan_code=v_code and status='active') then
   raise exception 'Boss Clan masih hidup'; end if;
 select count(*) into v_members from public.clan_members where clan_code=v_code;
 v_hp:=1500+750*v_members;
 insert into public.clan_boss_instances(clan_code,boss_name,max_hp,hp,summoned_by)
  values(v_code,v_names[1+floor(random()*array_length(v_names,1))::int],v_hp,v_hp,c.id);
 return public.get_clan_boss();
end; $$;

create or replace function public.attack_clan_boss()
returns jsonb language plpgsql security definer set search_path=public as $$
declare c public.characters; b public.clan_boss_instances; g_atk int;
 v_w text; v_p text; v_dmg int; v_last timestamptz; r record; v_coins bigint; v_tokens bigint;
begin
 select * into c from public.characters where owner_id=auth.uid() for update;
 if not found then raise exception 'Watak belum dicipta'; end if;
 select bi.* into b from public.clan_boss_instances bi
  join public.clan_members m on m.clan_code=bi.clan_code
  where m.character_id=c.id and bi.status='active' for update of bi;
 if not found then raise exception 'Tiada Boss Clan aktif'; end if;
 select last_attack_at into v_last from public.clan_boss_contributions
  where boss_id=b.id and character_id=c.id;
 if v_last is not null and v_last>now()-interval '5 minutes' then
   raise exception 'Rehat dahulu. Serangan seterusnya dalam % saat',
     ceil(extract(epoch from (v_last+interval '5 minutes'-now())))::int; end if;
 if c.energy<20 then raise exception 'Tenaga tidak mencukupi (perlu 20)'; end if;
 select coalesce(sum(d.atk+greatest(round(d.atk*0.10*ci.upgrade_level)::int,case when d.atk>0 then ci.upgrade_level else 0 end)),0) into g_atk
  from public.character_items ci join public.item_definitions d on d.code=ci.item_code
  where ci.character_id=c.id and ci.equipped;
 select max(case when ci.jenis='senjata' then d.unsur end),
        max(case when ci.jenis='haiwan' then d.unsur end) into v_w,v_p
  from public.character_items ci join public.item_definitions d on d.code=ci.item_code
  where ci.character_id=c.id and ci.equipped;
 if v_w is not null and v_w=v_p then g_atk:=round(g_atk*1.15); end if;
 v_dmg:=greatest(10,round((c.attack+g_atk)*(2.2+random()*1.1)));
 if random()<0.15 then v_dmg:=round(v_dmg*1.6); end if;
 update public.characters set energy=energy-20,updated_at=now() where id=c.id;
 insert into public.clan_boss_contributions(boss_id,character_id,damage,attacks,last_attack_at)
  values(b.id,c.id,least(v_dmg,b.hp),1,now())
  on conflict(boss_id,character_id) do update
   set damage=public.clan_boss_contributions.damage+least(v_dmg,b.hp),
       attacks=public.clan_boss_contributions.attacks+1,last_attack_at=now();
 update public.clan_boss_instances set hp=greatest(0,hp-v_dmg) where id=b.id returning * into b;
 if b.hp<=0 then
   update public.clan_boss_instances set status='defeated',defeated_at=now() where id=b.id;
   for r in select cb.character_id,cb.damage from public.clan_boss_contributions cb where cb.boss_id=b.id loop
     update public.wallets set coins=coins+greatest(30,round(300.0*r.damage/b.max_hp)::int),
       arena_tokens=arena_tokens+1,updated_at=now()
      where character_id=r.character_id returning coins,arena_tokens into v_coins,v_tokens;
     insert into public.currency_ledger(character_id,currency,amount,balance_after,reason,reference_type,reference_id)
      values(r.character_id,'coins',greatest(30,round(300.0*r.damage/b.max_hp)::int),v_coins,'clan_boss_reward','clan_boss',b.id::text),
            (r.character_id,'arena_tokens',1,v_tokens,'clan_boss_reward','clan_boss',b.id::text);
   end loop;
 end if;
 return jsonb_build_object('damage',v_dmg,'boss',public.get_clan_boss());
end; $$;

revoke all on function public.get_clan_boss() from public;
revoke all on function public.summon_clan_boss() from public;
revoke all on function public.attack_clan_boss() from public;
grant execute on function public.get_clan_boss() to authenticated;
grant execute on function public.summon_clan_boss() to authenticated;
grant execute on function public.attack_clan_boss() to authenticated;
commit;


-- ===== pendekar_arena_fasa14.sql =====
-- PENDEKAR ARENA FASA 14: Papan Pendahulu dengan kod clan
begin;
create or replace function public.get_leaderboard(p_limit int default 20)
returns jsonb language sql security definer set search_path=public stable as $$
 select coalesce(jsonb_agg(x),'[]'::jsonb) from (
  select row_number() over(order by c.level desc,c.wins desc,c.xp desc)::int as rank,
   c.nickname,c.aliran,c.level,c.wins,c.losses,c.clan_code,
   (c.owner_id=auth.uid()) as is_me
  from public.characters c
  order by c.level desc,c.wins desc,c.xp desc
  limit least(greatest(coalesce(p_limit,20),1),100)
 ) x;
$$;
revoke all on function public.get_leaderboard(int) from public;
grant execute on function public.get_leaderboard(int) to authenticated;
commit;


-- ===== pendekar_arena_fasa15.sql =====
-- PENDEKAR ARENA FASA 15: Misi Clan Harian
begin;
create table public.clan_daily (
 clan_code text not null references public.clans(code) on delete cascade,
 day date not null,
 target_wins int not null, wins int not null default 0,
 primary key(clan_code,day)
);
create table public.clan_daily_claims (
 clan_code text not null, day date not null,
 character_id uuid not null references public.characters(id) on delete cascade,
 claimed_at timestamptz not null default now(),
 primary key(clan_code,day,character_id),
 foreign key(clan_code,day) references public.clan_daily(clan_code,day) on delete cascade
);
alter table public.clan_daily enable row level security;
alter table public.clan_daily_claims enable row level security;
revoke all on public.clan_daily,public.clan_daily_claims from authenticated;

create or replace function public.clan_today()
returns date language sql stable as $$
 select (now() at time zone 'Asia/Kuala_Lumpur')::date;
$$;

create or replace function public.record_clan_daily_win(p_character_id uuid)
returns void language plpgsql security definer set search_path=public as $$
declare v_code text; v_members int;
begin
 select clan_code into v_code from public.clan_members where character_id=p_character_id;
 if not found then return; end if;
 select count(*) into v_members from public.clan_members where clan_code=v_code;
 insert into public.clan_daily(clan_code,day,target_wins,wins)
  values(v_code,public.clan_today(),4+2*v_members,1)
  on conflict(clan_code,day) do update set wins=public.clan_daily.wins+1;
end; $$;

create or replace function public.get_clan_daily()
returns jsonb language plpgsql security definer set search_path=public stable as $$
declare c public.characters; v_code text; v_members int; d public.clan_daily; v_claimed boolean;
begin
 select * into c from public.characters where owner_id=auth.uid();
 select clan_code into v_code from public.clan_members where character_id=c.id;
 if not found then return null; end if;
 select count(*) into v_members from public.clan_members where clan_code=v_code;
 select * into d from public.clan_daily where clan_code=v_code and day=public.clan_today();
 select exists(select 1 from public.clan_daily_claims
   where clan_code=v_code and day=public.clan_today() and character_id=c.id) into v_claimed;
 return jsonb_build_object('day',public.clan_today(),
  'wins',coalesce(d.wins,0),
  'target_wins',coalesce(d.target_wins,4+2*v_members),
  'claimed',v_claimed,
  'claimable',coalesce(d.wins,0)>=coalesce(d.target_wins,4+2*v_members) and not v_claimed);
end; $$;

create or replace function public.claim_clan_daily()
returns jsonb language plpgsql security definer set search_path=public as $$
declare c public.characters; v_code text; d public.clan_daily; v_coins bigint;
begin
 select * into c from public.characters where owner_id=auth.uid() for update;
 select clan_code into v_code from public.clan_members where character_id=c.id;
 if not found then raise exception 'Anda tidak berada dalam clan'; end if;
 select * into d from public.clan_daily
  where clan_code=v_code and day=public.clan_today() for update;
 if not found or d.wins<d.target_wins then
   raise exception 'Misi clan hari ini belum siap'; end if;
 insert into public.clan_daily_claims(clan_code,day,character_id)
  values(v_code,d.day,c.id);
 update public.wallets set coins=coins+80,updated_at=now()
  where character_id=c.id returning coins into v_coins;
 insert into public.currency_ledger(character_id,currency,amount,balance_after,reason,reference_type,reference_id,idempotency_key)
  values(c.id,'coins',80,v_coins,'clan_daily_reward','clan_daily',v_code||':'||d.day::text,
         'clan-daily:'||v_code||':'||d.day::text||':'||c.id::text);
 return public.get_clan_daily();
end; $$;

revoke all on function public.get_clan_daily() from public;
revoke all on function public.claim_clan_daily() from public;
revoke all on function public.record_clan_daily_win(uuid) from public;
grant execute on function public.get_clan_daily() to authenticated;
grant execute on function public.claim_clan_daily() to authenticated;

create or replace function public.finish_match(m public.matches,p_status text)
returns public.matches language plpgsql security definer set search_path=public as $$
declare c public.characters; e public.enemy_definitions; v_coins bigint; v_tokens bigint;
 d record; v_owned boolean;
begin
 select * into c from public.characters where id=m.character_id for update;
 if p_status='won' and m.kind='shadow' then
  m.reward_coins:=30+12*coalesce(m.opponent_level,1);
  m.reward_xp:=45+15*coalesce(m.opponent_level,1);
  update public.wallets set coins=coins+m.reward_coins,arena_tokens=arena_tokens+1,updated_at=now()
   where character_id=c.id returning coins,arena_tokens into v_coins,v_tokens;
  insert into public.currency_ledger(character_id,currency,amount,balance_after,reason,reference_type,reference_id,idempotency_key)
   values(c.id,'coins',m.reward_coins,v_coins,'shadow_duel_reward','match',m.id::text,'match:'||m.id::text),
         (c.id,'arena_tokens',1,v_tokens,'shadow_duel_reward','match',m.id::text,'match-token:'||m.id::text);
  update public.characters set wins=wins+1,hp=greatest(1,least(max_hp,m.player_hp)),updated_at=now() where id=c.id;
  perform public.apply_xp(c.id,m.reward_xp);
  perform public.record_mission_progress(c.id,'win_2',1);
  perform public.record_clan_daily_win(c.id);
 elsif p_status='won' then
  select * into e from public.enemy_definitions where code=m.enemy_code;
  m.reward_coins:=e.reward_coins; m.reward_xp:=e.reward_xp;
  update public.wallets set coins=coins+e.reward_coins,updated_at=now()
   where character_id=c.id returning coins into v_coins;
  insert into public.currency_ledger(character_id,currency,amount,balance_after,reason,reference_type,reference_id,idempotency_key)
   values(c.id,'coins',e.reward_coins,v_coins,'match_reward','match',m.id::text,'match:'||m.id::text);
  update public.characters set wins=wins+1,hp=greatest(1,least(max_hp,m.player_hp)),updated_at=now() where id=c.id;
  perform public.apply_xp(c.id,e.reward_xp);
  perform public.record_mission_progress(c.id,'win_2',1);
  perform public.record_clan_daily_win(c.id);
  if e.kind='boss' then
   perform public.record_mission_progress(c.id,'boss_1',1);
   -- undian drop di server, satu item maksimum setiap kemenangan
   for d in select ed.item_code,ed.chance,i.name,i.jenis
            from public.enemy_drops ed join public.item_definitions i on i.code=ed.item_code
            where ed.enemy_code=e.code order by ed.chance loop
     if random() < d.chance then
       select exists(select 1 from public.character_items
         where character_id=c.id and item_code=d.item_code) into v_owned;
       if v_owned then
         update public.wallets set coins=coins+75,updated_at=now()
          where character_id=c.id returning coins into v_coins;
         insert into public.currency_ledger(character_id,currency,amount,balance_after,reason,reference_type,reference_id,idempotency_key)
          values(c.id,'coins',75,v_coins,'duplicate_drop','match',m.id::text,'match-drop:'||m.id::text);
         m.log:=m.log||jsonb_build_array('🎁 Drop '||d.name||' sudah dimiliki, ditukar +75 syiling.');
       else
         insert into public.character_items(character_id,item_code,jenis,equipped)
          values(c.id,d.item_code,d.jenis,false);
         m.drop_item_code:=d.item_code; m.drop_name:=d.name;
         m.log:=m.log||jsonb_build_array('🎁 DROP! Anda memperoleh '||d.name||'!');
       end if;
       exit;
     end if;
   end loop;
  end if;
 else
  m.reward_coins:=0; m.reward_xp:=case when p_status='lost' then 10 else 0 end;
  update public.characters set losses=losses+1,hp=greatest(20,floor(max_hp*0.45)::int),updated_at=now() where id=c.id;
  if m.reward_xp>0 then perform public.apply_xp(c.id,m.reward_xp); end if;
 end if;
 update public.matches set status=p_status,player_hp=m.player_hp,enemy_hp=m.enemy_hp,turn=m.turn,log=m.log,
  reward_coins=m.reward_coins,reward_xp=m.reward_xp,drop_item_code=m.drop_item_code,drop_name=m.drop_name,
  finished_at=now()
 where id=m.id returning * into m;
 return m;
end; $$;

commit;


-- ===== pendekar_arena_fasa16.sql =====
-- PENDEKAR ARENA FASA 16: Tenaga lebih mesra + Kedai Clan (tabung & buff)
begin;
alter table public.characters add column if not exists energy_updated_at timestamptz not null default now();
alter table public.clans add column if not exists treasury_coins bigint not null default 0 check(treasury_coins>=0);
create table public.clan_buffs (
 clan_code text not null references public.clans(code) on delete cascade,
 buff_type text not null check(buff_type in('xp','energy')),
 expires_at timestamptz not null,
 primary key(clan_code,buff_type)
);
alter table public.clan_buffs enable row level security;
revoke all on public.clan_buffs from authenticated;

-- Pemulihan pasif: 1 tenaga / 2 minit (30 sejam), 2x ganda dengan buff clan
create or replace function public.refresh_my_energy()
returns void language plpgsql security definer set search_path=public as $$
declare c public.characters; v_gain int; v_rate int:=120;
begin
 select * into c from public.characters where owner_id=auth.uid() for update;
 if not found then return; end if;
 if exists(select 1 from public.clan_members m
   join public.clan_buffs b on b.clan_code=m.clan_code
   where m.character_id=c.id and b.buff_type='energy' and b.expires_at>now()) then
   v_rate:=60;
 end if;
 v_gain:=floor(extract(epoch from (now()-c.energy_updated_at))/v_rate)::int;
 if v_gain>0 then
   update public.characters
    set energy=least(max_energy,energy+v_gain),
        energy_updated_at=energy_updated_at+(v_gain*v_rate)*interval '1 second',
        updated_at=now()
    where id=c.id;
 end if;
end; $$;
revoke all on function public.refresh_my_energy() from public;
grant execute on function public.refresh_my_energy() to authenticated;

create or replace function public.get_my_dashboard()
returns jsonb language plpgsql security definer set search_path=public as $$
begin
 perform public.refresh_my_energy();
 return (select jsonb_build_object('profile',to_jsonb(p),'character',to_jsonb(c),'wallet',to_jsonb(w))
  from public.characters c
  join public.wallets w on w.character_id=c.id
  left join public.profiles p on p.id=c.owner_id
  where c.owner_id=auth.uid());
end; $$;
revoke all on function public.get_my_dashboard() from public;
grant execute on function public.get_my_dashboard() to authenticated;

create or replace function public.donate_clan(p_amount int)
returns jsonb language plpgsql security definer set search_path=public as $$
declare c public.characters; v_code text; v_coins bigint;
begin
 if p_amount is null or p_amount<=0 then raise exception 'Jumlah tidak sah'; end if;
 select * into c from public.characters where owner_id=auth.uid() for update;
 select clan_code into v_code from public.clan_members where character_id=c.id;
 if not found then raise exception 'Anda tidak berada dalam clan'; end if;
 select coins into v_coins from public.wallets where character_id=c.id for update;
 if v_coins<p_amount then raise exception 'Syiling tidak mencukupi'; end if;
 update public.wallets set coins=coins-p_amount,updated_at=now()
  where character_id=c.id returning coins into v_coins;
 update public.clans set treasury_coins=treasury_coins+p_amount where code=v_code;
 insert into public.currency_ledger(character_id,currency,amount,balance_after,reason,reference_type,reference_id)
  values(c.id,'coins',-p_amount,v_coins,'clan_donate','clan',v_code);
 return public.get_clan_shop();
end; $$;

create or replace function public.get_clan_shop()
returns jsonb language sql security definer set search_path=public stable as $$
 select case when cl.code is null then null else jsonb_build_object(
  'treasury_coins',cl.treasury_coins,
  'buffs',(select coalesce(jsonb_agg(jsonb_build_object(
     'buff_type',b.buff_type,'expires_at',b.expires_at)),'[]'::jsonb)
   from public.clan_buffs b where b.clan_code=cl.code and b.expires_at>now()))
 end
 from public.characters c
 left join public.clan_members m on m.character_id=c.id
 left join public.clans cl on cl.code=m.clan_code
 where c.owner_id=auth.uid();
$$;

create or replace function public.buy_clan_buff(p_buff text)
returns jsonb language plpgsql security definer set search_path=public as $$
declare c public.characters; v_code text; v_role text; v_cost int; v_treasury bigint;
begin
 v_cost:=case p_buff when 'xp' then 300 when 'energy' then 200 else null end;
 if v_cost is null then raise exception 'Buff tidak wujud'; end if;
 select * into c from public.characters where owner_id=auth.uid();
 select clan_code,role into v_code,v_role from public.clan_members where character_id=c.id;
 if not found then raise exception 'Anda tidak berada dalam clan'; end if;
 if v_role<>'ketua' then raise exception 'Hanya ketua boleh membeli buff clan'; end if;
 select treasury_coins into v_treasury from public.clans where code=v_code for update;
 if v_treasury<v_cost then
   raise exception 'Tabung clan tidak mencukupi (perlu %)',v_cost; end if;
 update public.clans set treasury_coins=treasury_coins-v_cost where code=v_code;
 insert into public.clan_buffs(clan_code,buff_type,expires_at)
  values(v_code,p_buff,now()+interval '24 hours')
  on conflict(clan_code,buff_type) do update
   set expires_at=greatest(public.clan_buffs.expires_at,now())+interval '24 hours';
 return public.get_clan_shop();
end; $$;

revoke all on function public.donate_clan(int) from public;
revoke all on function public.get_clan_shop() from public;
revoke all on function public.buy_clan_buff(text) from public;
grant execute on function public.donate_clan(int) to authenticated;
grant execute on function public.get_clan_shop() to authenticated;
grant execute on function public.buy_clan_buff(text) to authenticated;

create or replace function public.act_in_match(p_match_id uuid,p_action text)
returns jsonb language plpgsql security definer set search_path=public as $$
declare m public.matches; c public.characters; j public.item_definitions;
 dmg int; enemy_dmg int; is_crit boolean; eff_roll boolean;
begin
 if p_action not in('attack','guard','retreat','skill') then raise exception 'Tindakan tidak sah'; end if;
 select mt.* into m from public.matches mt join public.characters ch on ch.id=mt.character_id
  where mt.id=p_match_id and ch.owner_id=auth.uid() for update of mt;
 if not found then raise exception 'Pertarungan tidak ditemui'; end if;
 if m.status<>'active' then raise exception 'Pertarungan sudah tamat'; end if;
 select * into c from public.characters where id=m.character_id for update;

 if p_action='retreat' then
  m.log:=m.log||jsonb_build_array('Anda berundur dari gelanggang.');
  m:=public.finish_match(m,'retreated');
  return to_jsonb(m)||jsonb_build_object('dashboard',public.get_my_dashboard());
 end if;

 if p_action='attack' then
  is_crit:=random()<0.12;
  dmg:=greatest(3,round((m.player_attack-m.enemy_defense*m.enemy_def_mult*0.45)*(0.85+random()*0.30)));
  if is_crit then dmg:=round(dmg*1.6); end if;
  m.enemy_hp:=greatest(0,m.enemy_hp-dmg);
  m.log:=m.log||jsonb_build_array(case when is_crit then 'KRITIKAL! ' else '' end||'Anda memberi '||dmg||' kerosakan.');

 elsif p_action='skill' then
  select d.* into j from public.character_items ci
   join public.item_definitions d on d.code=ci.item_code
   where ci.character_id=c.id and ci.jenis='jurus' and ci.equipped;
  if not found then raise exception 'Tiada jurus terpasang'; end if;
  if j.aliran is distinct from c.aliran then raise exception 'Jurus tidak sepadan dengan aliran'; end if;
  if c.energy<30 then raise exception 'Jurus memerlukan 30 Tenaga (ada %)',c.energy; end if;
  update public.characters set energy=energy-30,updated_at=now() where id=c.id;
  dmg:=greatest(3,round((m.player_attack-m.enemy_defense*m.enemy_def_mult*0.45)
        *(0.85+random()*0.30)*coalesce(j.skill_mult,1)));
  m.enemy_hp:=greatest(0,m.enemy_hp-dmg);
  m.log:=m.log||jsonb_build_array('⚡ Jurus '||j.icon||' '||j.name||' memberi '||dmg||' kerosakan!');
  perform public.record_mission_progress(c.id,'skill_1',1);
  eff_roll := random()*100 < coalesce(j.effect_chance,0);
  if eff_roll and m.enemy_hp>0 then
    if j.effect_type in('stun','paralyzed','sleep') then
      m.enemy_skip_turns:=greatest(m.enemy_skip_turns,coalesce(j.effect_turns,1));
      m.log:=m.log||jsonb_build_array('Musuh terkena kesan '||j.effect_type||'!');
    elsif j.effect_type='weaken_atk' then
      m.enemy_atk_mult:=least(m.enemy_atk_mult,1-coalesce(j.effect_value,0)/100.0);
      m.log:=m.log||jsonb_build_array('ATK musuh dilemahkan!');
    elsif j.effect_type='weaken_def' then
      m.enemy_def_mult:=least(m.enemy_def_mult,1-coalesce(j.effect_value,0)/100.0);
      m.log:=m.log||jsonb_build_array('DEF musuh dilemahkan!');
    elsif j.effect_type in('burn','poison') then
      m.enemy_dot:=greatest(m.enemy_dot,coalesce(j.effect_value,0));
      m.enemy_dot_turns:=greatest(m.enemy_dot_turns,coalesce(j.effect_turns,1));
      m.log:=m.log||jsonb_build_array('Musuh terkena kesan '||j.effect_type||'!');
    end if;
  end if;

 else -- guard
  m.guard_count:=m.guard_count+1;
  if m.guard_count<=3 then
    m.log:=m.log||jsonb_build_array('Anda berkuda-kuda dan bertahan. (+8 tenaga)');
    update public.characters set energy=least(max_energy,energy+8) where id=m.character_id;
  else
    m.log:=m.log||jsonb_build_array('Anda berkuda-kuda dan bertahan.');
  end if;
 end if;

 -- khadam menyerang bersama (35% peluang, hanya selepas Serang/Jurus)
 if p_action in('attack','skill') and m.pet_atk>0 and m.enemy_hp>0 and random()<0.35 then
  dmg:=greatest(2,round(m.pet_atk*(0.8+random()*0.4)));
  m.enemy_hp:=greatest(0,m.enemy_hp-dmg);
  m.log:=m.log||jsonb_build_array('🐾 '||m.pet_name||' menyambar! '||dmg||' kerosakan.');
 end if;

 if m.enemy_hp<=0 then
  m.log:=m.log||jsonb_build_array('Anda menang!');
  m:=public.finish_match(m,'won');
  return to_jsonb(m)||jsonb_build_object('dashboard',public.get_my_dashboard());
 end if;

 -- kesan berterusan pada musuh
 if m.enemy_dot_turns>0 and m.enemy_dot>0 then
  m.enemy_hp:=greatest(0,m.enemy_hp-m.enemy_dot);
  m.enemy_dot_turns:=m.enemy_dot_turns-1;
  m.log:=m.log||jsonb_build_array('Kesan berterusan memberi '||m.enemy_dot||' kerosakan kepada musuh.');
  if m.enemy_hp<=0 then
    m.log:=m.log||jsonb_build_array('Anda menang!');
    m:=public.finish_match(m,'won');
    return to_jsonb(m)||jsonb_build_object('dashboard',public.get_my_dashboard());
  end if;
 end if;

 if m.enemy_skip_turns>0 then
  m.enemy_skip_turns:=m.enemy_skip_turns-1;
  m.log:=m.log||jsonb_build_array('Musuh tidak dapat bergerak giliran ini!');
 else
  enemy_dmg:=greatest(2,round((m.enemy_attack*m.enemy_atk_mult-m.player_defense*0.45)*(0.85+random()*0.30)));
  if p_action='guard' then enemy_dmg:=greatest(1,ceil(enemy_dmg*0.45)::int); end if;
  m.player_hp:=greatest(0,m.player_hp-enemy_dmg);
  m.log:=m.log||jsonb_build_array('Musuh memberi '||enemy_dmg||' kerosakan.');
 end if;
 m.turn:=m.turn+1;

 if m.player_hp<=0 then
  m.log:=m.log||jsonb_build_array('Anda tewas.');
  m:=public.finish_match(m,'lost');
  return to_jsonb(m)||jsonb_build_object('dashboard',public.get_my_dashboard());
 end if;

 update public.matches set player_hp=m.player_hp,enemy_hp=m.enemy_hp,turn=m.turn,log=m.log,
  enemy_skip_turns=m.enemy_skip_turns,enemy_atk_mult=m.enemy_atk_mult,enemy_def_mult=m.enemy_def_mult,
  enemy_dot=m.enemy_dot,enemy_dot_turns=m.enemy_dot_turns,guard_count=m.guard_count
 where id=m.id returning * into m;
 return to_jsonb(m);
end; $$;

create or replace function public.rest_at_pondok()
returns jsonb language plpgsql security definer set search_path=public as $$
declare c public.characters;
begin
 select * into c from public.characters where owner_id=auth.uid() for update;
 if not found then raise exception 'Watak belum dicipta'; end if;
 if c.last_rest_at is not null and c.last_rest_at>now()-interval '3 hours' then
   raise exception 'Pondok rehat boleh digunakan semula selepas 3 jam'; end if;
 update public.characters set energy=least(max_energy,energy+60),last_rest_at=now(),updated_at=now()
  where id=c.id;
 return public.get_my_dashboard();
end; $$;

create or replace function public.attack_clan_boss()
returns jsonb language plpgsql security definer set search_path=public as $$
declare c public.characters; b public.clan_boss_instances; g_atk int;
 v_w text; v_p text; v_dmg int; v_last timestamptz; r record; v_coins bigint; v_tokens bigint;
begin
 select * into c from public.characters where owner_id=auth.uid() for update;
 if not found then raise exception 'Watak belum dicipta'; end if;
 select bi.* into b from public.clan_boss_instances bi
  join public.clan_members m on m.clan_code=bi.clan_code
  where m.character_id=c.id and bi.status='active' for update of bi;
 if not found then raise exception 'Tiada Boss Clan aktif'; end if;
 select last_attack_at into v_last from public.clan_boss_contributions
  where boss_id=b.id and character_id=c.id;
 if v_last is not null and v_last>now()-interval '5 minutes' then
   raise exception 'Rehat dahulu. Serangan seterusnya dalam % saat',
     ceil(extract(epoch from (v_last+interval '5 minutes'-now())))::int; end if;
 if c.energy<15 then raise exception 'Tenaga tidak mencukupi (perlu 15)'; end if;
 select coalesce(sum(d.atk+greatest(round(d.atk*0.10*ci.upgrade_level)::int,case when d.atk>0 then ci.upgrade_level else 0 end)),0) into g_atk
  from public.character_items ci join public.item_definitions d on d.code=ci.item_code
  where ci.character_id=c.id and ci.equipped;
 select max(case when ci.jenis='senjata' then d.unsur end),
        max(case when ci.jenis='haiwan' then d.unsur end) into v_w,v_p
  from public.character_items ci join public.item_definitions d on d.code=ci.item_code
  where ci.character_id=c.id and ci.equipped;
 if v_w is not null and v_w=v_p then g_atk:=round(g_atk*1.15); end if;
 v_dmg:=greatest(10,round((c.attack+g_atk)*(2.2+random()*1.1)));
 if random()<0.15 then v_dmg:=round(v_dmg*1.6); end if;
 update public.characters set energy=energy-15,updated_at=now() where id=c.id;
 insert into public.clan_boss_contributions(boss_id,character_id,damage,attacks,last_attack_at)
  values(b.id,c.id,least(v_dmg,b.hp),1,now())
  on conflict(boss_id,character_id) do update
   set damage=public.clan_boss_contributions.damage+least(v_dmg,b.hp),
       attacks=public.clan_boss_contributions.attacks+1,last_attack_at=now();
 update public.clan_boss_instances set hp=greatest(0,hp-v_dmg) where id=b.id returning * into b;
 if b.hp<=0 then
   update public.clan_boss_instances set status='defeated',defeated_at=now() where id=b.id;
   for r in select cb.character_id,cb.damage from public.clan_boss_contributions cb where cb.boss_id=b.id loop
     update public.wallets set coins=coins+greatest(30,round(300.0*r.damage/b.max_hp)::int),
       arena_tokens=arena_tokens+1,updated_at=now()
      where character_id=r.character_id returning coins,arena_tokens into v_coins,v_tokens;
     insert into public.currency_ledger(character_id,currency,amount,balance_after,reason,reference_type,reference_id)
      values(r.character_id,'coins',greatest(30,round(300.0*r.damage/b.max_hp)::int),v_coins,'clan_boss_reward','clan_boss',b.id::text),
            (r.character_id,'arena_tokens',1,v_tokens,'clan_boss_reward','clan_boss',b.id::text);
   end loop;
 end if;
 return jsonb_build_object('damage',v_dmg,'boss',public.get_clan_boss());
end; $$;

create or replace function public.apply_xp(p_character_id uuid, p_xp int)
returns void language plpgsql security definer set search_path=public as $$
declare c public.characters;
begin
  select * into c from public.characters where id=p_character_id for update;
  if exists(select 1 from public.clan_members m
   join public.clan_buffs b on b.clan_code=m.clan_code
   where m.character_id=p_character_id and b.buff_type='xp' and b.expires_at>now()) then
    p_xp:=round(p_xp*1.2);
  end if;
  c.xp := c.xp + greatest(0,p_xp);
  while c.level < 100 and c.xp >= public.xp_required(c.level) loop
    c.xp := c.xp - public.xp_required(c.level);
    c.level := c.level + 1;
    c.max_hp := c.max_hp + 15; c.attack := c.attack + 3;
    c.defense := c.defense + 2; c.max_energy := c.max_energy + 4;
  end loop;
  update public.characters set xp=c.xp, level=c.level, max_hp=c.max_hp,
    attack=c.attack, defense=c.defense, max_energy=c.max_energy,
    hp=least(c.hp,c.max_hp), energy=least(c.energy,c.max_energy), updated_at=now()
  where id=p_character_id;
end; $$;
revoke all on function public.apply_xp(uuid,int) from public, authenticated;
commit;


-- ===== pendekar_arena_fasa17.sql =====
-- PENDEKAR ARENA FASA 17: Sembang Clan
begin;
create table public.clan_messages (
 id uuid primary key default gen_random_uuid(),
 clan_code text not null references public.clans(code) on delete cascade,
 character_id uuid not null references public.characters(id) on delete cascade,
 body text not null check(char_length(trim(body)) between 1 and 300),
 created_at timestamptz not null default now()
);
create index clan_messages_clan_time_idx on public.clan_messages(clan_code,created_at desc);
alter table public.clan_messages enable row level security;
revoke all on public.clan_messages from authenticated;

create or replace function public.send_clan_message(p_body text)
returns jsonb language plpgsql security definer set search_path=public as $$
declare c public.characters; v_code text; v_last timestamptz;
begin
 if p_body is null or char_length(trim(p_body))<1 then
   raise exception 'Mesej kosong'; end if;
 if char_length(trim(p_body))>300 then
   raise exception 'Mesej terlalu panjang (maksimum 300 aksara)'; end if;
 select * into c from public.characters where owner_id=auth.uid();
 select clan_code into v_code from public.clan_members where character_id=c.id;
 if not found then raise exception 'Anda tidak berada dalam clan'; end if;
 select max(created_at) into v_last from public.clan_messages where character_id=c.id;
 if v_last is not null and v_last>now()-interval '3 seconds' then
   raise exception 'Terlalu laju. Tunggu sebentar'; end if;
 insert into public.clan_messages(clan_code,character_id,body)
  values(v_code,c.id,trim(p_body));
 return public.list_clan_messages();
end; $$;

create or replace function public.list_clan_messages()
returns jsonb language sql security definer set search_path=public stable as $$
 select coalesce(jsonb_agg(x order by x.created_at),'[]'::jsonb) from (
  select ch.nickname,msg.body,msg.created_at,
   (msg.character_id=c.id) as is_me
  from public.characters c
  join public.clan_members m on m.character_id=c.id
  join public.clan_messages msg on msg.clan_code=m.clan_code
  join public.characters ch on ch.id=msg.character_id
  where c.owner_id=auth.uid()
  order by msg.created_at desc limit 30
 ) x;
$$;

revoke all on function public.send_clan_message(text) from public;
revoke all on function public.list_clan_messages() from public;
grant execute on function public.send_clan_message(text) to authenticated;
grant execute on function public.list_clan_messages() to authenticated;
commit;


-- ===== pendekar_arena_fasa18b.sql =====
-- PENDEKAR ARENA FASA 18B: Pasar Pemain (selamat dijalankan semula)
begin;
create table if not exists public.market_listings (
 id uuid primary key default gen_random_uuid(),
 seller_character_id uuid not null references public.characters(id) on delete cascade,
 item_code text not null references public.item_definitions(code),
 price bigint not null check(price between 1 and 100000),
 status text not null default 'active' check(status in('active','sold','cancelled')),
 buyer_character_id uuid references public.characters(id),
 created_at timestamptz not null default now(), sold_at timestamptz
);
create unique index if not exists market_one_active_per_item
 on public.market_listings(seller_character_id,item_code) where status='active';
alter table public.market_listings enable row level security;
revoke all on public.market_listings from authenticated;

create or replace function public.list_market()
returns jsonb language sql security definer set search_path=public stable as $$
 select coalesce(jsonb_agg(x order by x.created_at desc),'[]'::jsonb) from (
  select l.id,l.price,l.created_at,s.nickname as seller,
   (l.seller_character_id=me.id) as is_mine,
   d.code,d.name,d.jenis,d.unsur,d.icon,ci.upgrade_level,
   (d.atk+greatest(round(d.atk*0.10*ci.upgrade_level)::int,case when d.atk>0 then ci.upgrade_level else 0 end)) as atk,(d.defense+greatest(round(d.defense*0.10*ci.upgrade_level)::int,case when d.defense>0 then ci.upgrade_level else 0 end)) as defense,(d.hp+greatest(round(d.hp*0.10*ci.upgrade_level)::int,case when d.hp>0 then ci.upgrade_level else 0 end)) as hp
  from public.market_listings l
  join public.characters s on s.id=l.seller_character_id
  join public.characters me on me.owner_id=auth.uid()
  join public.character_items ci
    on ci.character_id=l.seller_character_id and ci.item_code=l.item_code
  join public.item_definitions d on d.code=l.item_code
  where l.status='active'
 ) x;
$$;

create or replace function public.create_listing(p_item_code text,p_price int)
returns jsonb language plpgsql security definer set search_path=public as $$
declare c public.characters; v_equipped boolean;
begin
 if p_price is null or p_price<1 or p_price>100000 then
   raise exception 'Harga mesti antara 1 dan 100000 syiling'; end if;
 select * into c from public.characters where owner_id=auth.uid();
 select equipped into v_equipped from public.character_items
  where character_id=c.id and item_code=p_item_code;
 if not found then raise exception 'Item tidak dimiliki'; end if;
 if v_equipped then raise exception 'Tanggalkan item dahulu sebelum menjual'; end if;
 insert into public.market_listings(seller_character_id,item_code,price)
  values(c.id,p_item_code,p_price);
 return public.list_market();
end; $$;

create or replace function public.cancel_listing(p_listing_id uuid)
returns jsonb language plpgsql security definer set search_path=public as $$
declare c public.characters;
begin
 select * into c from public.characters where owner_id=auth.uid();
 update public.market_listings set status='cancelled'
  where id=p_listing_id and seller_character_id=c.id and status='active';
 if not found then raise exception 'Senarai jualan tidak ditemui'; end if;
 return public.list_market();
end; $$;

create or replace function public.buy_listing(p_listing_id uuid)
returns jsonb language plpgsql security definer set search_path=public as $$
declare buyer public.characters; l public.market_listings; d public.item_definitions;
 v_buyer_coins bigint; v_seller_coins bigint;
begin
 select * into buyer from public.characters where owner_id=auth.uid() for update;
 select * into l from public.market_listings where id=p_listing_id for update;
 if not found or l.status<>'active' then
   raise exception 'Item ini sudah tidak dijual'; end if;
 if l.seller_character_id=buyer.id then
   raise exception 'Ini jualan anda sendiri'; end if;
 select * into d from public.item_definitions where code=l.item_code;
 if d.aliran is not null and d.aliran<>buyer.aliran then
   raise exception 'Jurus ini bukan untuk aliran anda'; end if;
 if exists(select 1 from public.character_items
   where character_id=buyer.id and item_code=l.item_code) then
   raise exception 'Anda sudah memiliki item ini'; end if;
 if not exists(select 1 from public.character_items
   where character_id=l.seller_character_id and item_code=l.item_code and not equipped) then
   raise exception 'Item penjual tidak lagi tersedia'; end if;
 select coins into v_buyer_coins from public.wallets
  where character_id=buyer.id for update;
 if v_buyer_coins<l.price then raise exception 'Syiling tidak mencukupi'; end if;
 update public.wallets set coins=coins-l.price,updated_at=now()
  where character_id=buyer.id returning coins into v_buyer_coins;
 update public.wallets set coins=coins+l.price,updated_at=now()
  where character_id=l.seller_character_id returning coins into v_seller_coins;
 insert into public.currency_ledger(character_id,currency,amount,balance_after,reason,reference_type,reference_id,idempotency_key)
  values(buyer.id,'coins',-l.price,v_buyer_coins,'market_buy','listing',l.id::text,'market-buy:'||l.id::text),
        (l.seller_character_id,'coins',l.price,v_seller_coins,'market_sell','listing',l.id::text,'market-sell:'||l.id::text);
 update public.character_items set character_id=buyer.id,equipped=false,acquired_at=now()
  where character_id=l.seller_character_id and item_code=l.item_code;
 update public.market_listings set status='sold',buyer_character_id=buyer.id,sold_at=now()
  where id=l.id;
 return public.list_market();
end; $$;

revoke all on function public.list_market() from public;
revoke all on function public.create_listing(text,int) from public;
revoke all on function public.cancel_listing(uuid) from public;
revoke all on function public.buy_listing(uuid) from public;
grant execute on function public.list_market() to authenticated;
grant execute on function public.create_listing(text,int) to authenticated;
grant execute on function public.cancel_listing(uuid) to authenticated;
grant execute on function public.buy_listing(uuid) to authenticated;
commit;


-- ===== pendekar_arena_fasa19.sql =====
-- PENDEKAR ARENA FASA 19: Pencapaian
begin;
create table if not exists public.achievement_definitions(
 code text primary key, icon text not null, name text not null,
 description text not null, reward_coins int not null default 0, sort int not null);
create table if not exists public.character_achievements(
 character_id uuid not null references public.characters(id) on delete cascade,
 achievement_code text not null references public.achievement_definitions(code),
 unlocked_at timestamptz not null default now(),
 primary key(character_id,achievement_code));
alter table public.achievement_definitions enable row level security;
alter table public.character_achievements enable row level security;
revoke all on public.achievement_definitions,public.character_achievements from authenticated;
insert into public.achievement_definitions values
('win_1','⚔️','Darah Pertama','Menang pertarungan pertama',20,1),
('win_10','🔥','Pendekar Muda','Menang 10 pertarungan',75,2),
('win_50','👑','Lagenda Arena','Menang 50 pertarungan',300,3),
('boss_1','🐲','Pemburu Raksasa','Kalahkan boss pertama',50,4),
('boss_10','💀','Mimpi Ngeri Boss','Kalahkan 10 boss',250,5),
('level_5','🌱','Mula Bersinar','Capai Tahap 5',50,6),
('level_10','⭐','Bintang Meningkat','Capai Tahap 10',150,7),
('clan_1','🏰','Setia Kawan','Sertai sebuah clan',30,8),
('market_sell','🏪','Saudagar Arena','Jual item pertama di Pasar Pemain',40,9),
('market_buy','🛍️','Pembeli Bijak','Beli item pertama di Pasar Pemain',40,10),
('upgrade_3','🔨','Tukang Besi','Naik taraf item sehingga +3',100,11)
on conflict(code) do update set icon=excluded.icon,name=excluded.name,
 description=excluded.description,reward_coins=excluded.reward_coins,sort=excluded.sort;

create or replace function public.refresh_my_achievements()
returns void language plpgsql security definer set search_path=public as $$
declare c public.characters; r record; v_coins bigint;
begin
 select * into c from public.characters where owner_id=auth.uid() for update;
 if not found then return; end if;
 for r in
  select d.* from public.achievement_definitions d where
   (d.code='win_1' and c.wins>=1) or (d.code='win_10' and c.wins>=10)
   or (d.code='win_50' and c.wins>=50)
   or (d.code='level_5' and c.level>=5) or (d.code='level_10' and c.level>=10)
   or (d.code='clan_1' and exists(select 1 from public.clan_members where character_id=c.id))
   or (d.code='boss_1' and (select count(*) from public.matches m join public.enemy_definitions e on e.code=m.enemy_code where m.character_id=c.id and m.status='won' and e.kind='boss')>=1)
   or (d.code='boss_10' and (select count(*) from public.matches m join public.enemy_definitions e on e.code=m.enemy_code where m.character_id=c.id and m.status='won' and e.kind='boss')>=10)
   or (d.code='market_sell' and exists(select 1 from public.market_listings where seller_character_id=c.id and status='sold'))
   or (d.code='market_buy' and exists(select 1 from public.market_listings where buyer_character_id=c.id and status='sold'))
   or (d.code='upgrade_3' and exists(select 1 from public.character_items where character_id=c.id and upgrade_level>=3))
 loop
  insert into public.character_achievements(character_id,achievement_code)
   values(c.id,r.code) on conflict do nothing;
  if found and r.reward_coins>0 then
   update public.wallets set coins=coins+r.reward_coins,updated_at=now()
    where character_id=c.id returning coins into v_coins;
   insert into public.currency_ledger(character_id,currency,amount,balance_after,reason,reference_type,reference_id,idempotency_key)
    values(c.id,'coins',r.reward_coins,v_coins,'achievement','achievement',r.code,'achievement:'||c.id::text||':'||r.code)
    on conflict(idempotency_key) do nothing;
  end if;
 end loop;
end; $$;

create or replace function public.get_my_achievements()
returns jsonb language plpgsql security definer set search_path=public as $$
begin
 perform public.refresh_my_achievements();
 return (select coalesce(jsonb_agg(x order by x.sort),'[]'::jsonb) from (
  select d.icon,d.name,d.description,d.reward_coins,d.sort,
   (a.unlocked_at is not null) as unlocked,a.unlocked_at
  from public.characters c cross join public.achievement_definitions d
  left join public.character_achievements a
   on a.character_id=c.id and a.achievement_code=d.code
  where c.owner_id=auth.uid()) x);
end; $$;

create or replace function public.get_leaderboard(p_limit int default 20)
returns jsonb language sql security definer set search_path=public stable as $$
 select coalesce(jsonb_agg(x),'[]'::jsonb) from (
  select row_number() over(order by c.level desc,c.wins desc,c.xp desc)::int as rank,
   c.nickname,c.aliran,c.level,c.wins,c.losses,c.clan_code,
   (c.owner_id=auth.uid()) as is_me,
   (select count(*) from public.character_achievements a where a.character_id=c.id)::int as badges
  from public.characters c
  order by c.level desc,c.wins desc,c.xp desc
  limit least(greatest(coalesce(p_limit,20),1),100)) x;
$$;
revoke all on function public.refresh_my_achievements() from public;
revoke all on function public.get_my_achievements() from public;
revoke all on function public.get_leaderboard(int) from public;
grant execute on function public.refresh_my_achievements() to authenticated;
grant execute on function public.get_my_achievements() to authenticated;
grant execute on function public.get_leaderboard(int) to authenticated;
commit;


-- ===== pendekar_arena_fasa20.sql =====
-- PENDEKAR ARENA FASA 20: Gelaran
begin;
alter table public.characters add column if not exists title_code text
 references public.achievement_definitions(code) on delete set null;

create or replace function public.set_my_title(p_code text)
returns jsonb language plpgsql security definer set search_path=public as $$
declare c public.characters;
begin
 select * into c from public.characters where owner_id=auth.uid() for update;
 if not found then raise exception 'Watak belum dicipta'; end if;
 if p_code is not null and not exists(
   select 1 from public.character_achievements
   where character_id=c.id and achievement_code=p_code) then
   raise exception 'Pencapaian ini belum dibuka'; end if;
 update public.characters set title_code=p_code,updated_at=now() where id=c.id;
 return public.get_my_achievements();
end; $$;

create or replace function public.get_my_achievements()
returns jsonb language plpgsql security definer set search_path=public as $$
begin
 perform public.refresh_my_achievements();
 return (select coalesce(jsonb_agg(x order by x.sort),'[]'::jsonb) from (
  select d.code,d.icon,d.name,d.description,d.reward_coins,d.sort,
   (a.unlocked_at is not null) as unlocked,a.unlocked_at,
   (c.title_code=d.code) as is_title
  from public.characters c cross join public.achievement_definitions d
  left join public.character_achievements a
   on a.character_id=c.id and a.achievement_code=d.code
  where c.owner_id=auth.uid()) x);
end; $$;

create or replace function public.get_leaderboard(p_limit int default 20)
returns jsonb language sql security definer set search_path=public stable as $$
 select coalesce(jsonb_agg(x),'[]'::jsonb) from (
  select row_number() over(order by c.level desc,c.wins desc,c.xp desc)::int as rank,
   c.nickname,c.aliran,c.level,c.wins,c.losses,c.clan_code,
   (c.owner_id=auth.uid()) as is_me,
   (select count(*) from public.character_achievements a where a.character_id=c.id)::int as badges,
   t.icon as title_icon,t.name as title_name
  from public.characters c
  left join public.achievement_definitions t on t.code=c.title_code
  order by c.level desc,c.wins desc,c.xp desc
  limit least(greatest(coalesce(p_limit,20),1),100)) x;
$$;

create or replace function public.list_clan_messages()
returns jsonb language sql security definer set search_path=public stable as $$
 select coalesce(jsonb_agg(x order by x.created_at),'[]'::jsonb) from (
  select ch.nickname,msg.body,msg.created_at,
   (msg.character_id=c.id) as is_me,
   t.icon as title_icon,t.name as title_name
  from public.characters c
  join public.clan_members m on m.character_id=c.id
  join public.clan_messages msg on msg.clan_code=m.clan_code
  join public.characters ch on ch.id=msg.character_id
  left join public.achievement_definitions t on t.code=ch.title_code
  where c.owner_id=auth.uid()
  order by msg.created_at desc limit 30) x;
$$;

revoke all on function public.set_my_title(text) from public;
revoke all on function public.get_my_achievements() from public;
revoke all on function public.get_leaderboard(int) from public;
revoke all on function public.list_clan_messages() from public;
grant execute on function public.set_my_title(text) to authenticated;
grant execute on function public.get_my_achievements() to authenticated;
grant execute on function public.get_leaderboard(int) to authenticated;
grant execute on function public.list_clan_messages() to authenticated;
commit;


-- ===== pendekar_arena_fasa21.sql =====
-- PENDEKAR ARENA FASA 21: Peti Harta Harian
begin;
create table if not exists public.daily_claims(
 character_id uuid not null references public.characters(id) on delete cascade,
 claim_date date not null, streak int not null check(streak>=1),
 primary key(character_id,claim_date));
alter table public.daily_claims enable row level security;
revoke all on public.daily_claims from authenticated;

create or replace function public.daily_reward(p_day int)
returns jsonb language sql immutable as $$
 select case p_day
  when 1 then '{"coins":30,"tokens":0}'::jsonb
  when 2 then '{"coins":40,"tokens":0}'::jsonb
  when 3 then '{"coins":60,"tokens":1}'::jsonb
  when 4 then '{"coins":80,"tokens":0}'::jsonb
  when 5 then '{"coins":100,"tokens":0}'::jsonb
  when 6 then '{"coins":150,"tokens":1}'::jsonb
  else '{"coins":250,"tokens":2}'::jsonb end;
$$;

create or replace function public.get_daily_status()
returns jsonb language sql security definer set search_path=public stable as $$
 select jsonb_build_object(
  'claimed_today',exists(select 1 from public.daily_claims d
    where d.character_id=c.id
    and d.claim_date=(now() at time zone 'Asia/Kuala_Lumpur')::date),
  'streak',coalesce((select d.streak from public.daily_claims d
    where d.character_id=c.id order by d.claim_date desc limit 1),0),
  'rewards',(select jsonb_agg(public.daily_reward(g) order by g) from generate_series(1,7) g))
 from public.characters c where c.owner_id=auth.uid();
$$;

create or replace function public.claim_daily()
returns jsonb language plpgsql security definer set search_path=public as $$
declare c public.characters; v_today date:=(now() at time zone 'Asia/Kuala_Lumpur')::date;
 v_prev public.daily_claims; v_streak int; v_day int; v_reward jsonb;
 v_coins bigint; v_tokens bigint;
begin
 select * into c from public.characters where owner_id=auth.uid() for update;
 if not found then raise exception 'Watak belum dicipta'; end if;
 if exists(select 1 from public.daily_claims
   where character_id=c.id and claim_date=v_today) then
   raise exception 'Peti hari ini sudah dituntut. Kembali esok'; end if;
 select * into v_prev from public.daily_claims
  where character_id=c.id order by claim_date desc limit 1;
 v_streak:=case when v_prev.claim_date=v_today-1 then v_prev.streak+1 else 1 end;
 v_day:=((v_streak-1)%7)+1;
 v_reward:=public.daily_reward(v_day);
 insert into public.daily_claims(character_id,claim_date,streak)
  values(c.id,v_today,v_streak);
 update public.wallets set coins=coins+(v_reward->>'coins')::int,
  arena_tokens=arena_tokens+(v_reward->>'tokens')::int,updated_at=now()
  where character_id=c.id returning coins,arena_tokens into v_coins,v_tokens;
 insert into public.currency_ledger(character_id,currency,amount,balance_after,reason,reference_type,reference_id,idempotency_key)
  values(c.id,'coins',(v_reward->>'coins')::int,v_coins,'daily_chest','daily',v_today::text,
   'daily-coins:'||c.id::text||':'||v_today::text);
 if (v_reward->>'tokens')::int>0 then
  insert into public.currency_ledger(character_id,currency,amount,balance_after,reason,reference_type,reference_id,idempotency_key)
   values(c.id,'arena_tokens',(v_reward->>'tokens')::int,v_tokens,'daily_chest','daily',v_today::text,
    'daily-tokens:'||c.id::text||':'||v_today::text);
 end if;
 return jsonb_build_object('streak',v_streak,'day',v_day,'reward',v_reward,
  'status',public.get_daily_status());
end; $$;

revoke all on function public.daily_reward(int) from public;
revoke all on function public.get_daily_status() from public;
revoke all on function public.claim_daily() from public;
grant execute on function public.get_daily_status() to authenticated;
grant execute on function public.claim_daily() to authenticated;
commit;


-- ===== pendekar_arena_fasa22.sql =====
-- PENDEKAR ARENA FASA 22: Acara Mingguan (Boss hujung minggu)
begin;
insert into public.item_definitions
(code,name,jenis,aliran,unsur,icon,atk,defense,hp,price,min_level,boss_drop)
values('w_acara_gerhana','Keris Pusaka Gerhana','senjata',null,'petir','🌑',38,0,20,0,7,true)
on conflict(code) do nothing;
insert into public.enemy_definitions
(code,name,kind,category,level,icon,hp,attack,defense,reward_coins,reward_xp)
values('e_gerhana','Sang Gerhana, Penelan Cahaya','boss','acara',7,'🌑',650,55,30,400,250)
on conflict(code) do update set hp=excluded.hp,attack=excluded.attack,
 defense=excluded.defense,reward_coins=excluded.reward_coins,reward_xp=excluded.reward_xp;
insert into public.enemy_drops values('e_gerhana','w_acara_gerhana',0.25)
on conflict do nothing;

create or replace function public.get_event_status()
returns jsonb language sql security definer set search_path=public stable as $$
 select jsonb_build_object(
  'active',extract(dow from (now() at time zone 'Asia/Kuala_Lumpur')) in (0,6),
  'enemy',(select to_jsonb(e) from public.enemy_definitions e where e.code='e_gerhana'),
  'drop_name','Keris Pusaka Gerhana','drop_chance',25);
$$;
revoke all on function public.get_event_status() from public;
grant execute on function public.get_event_status() to authenticated;

create or replace function public.start_match(p_enemy_code text)
returns jsonb language plpgsql security definer set search_path=public as $$
declare c public.characters; e public.enemy_definitions; m public.matches;
 g_atk int; g_def int; g_hp int; v_pet_name text; v_pet_atk int; v_w_unsur text; v_p_unsur text; v_res text; v_cost int;
begin
 select * into c from public.characters where owner_id=auth.uid() for update;
 if not found then raise exception 'Watak belum dicipta'; end if;
 if exists(select 1 from public.matches where character_id=c.id and status='active') then
   raise exception 'Pertarungan lain sedang berjalan'; end if;
 select * into e from public.enemy_definitions where code=p_enemy_code and is_active;
 if not found then raise exception 'Musuh tidak wujud'; end if;
 if e.category='acara' and extract(dow from (now() at time zone 'Asia/Kuala_Lumpur')) not in (0,6) then
   raise exception 'Boss Acara hanya muncul pada Sabtu dan Ahad'; end if;
 if e.level>c.level+2 then
   raise exception 'Musuh ini terlalu kuat. Perlu Tahap % dahulu',e.level-2; end if;
 v_cost:=case when e.kind='boss' then 20 else 10 end;
 if c.energy<v_cost then raise exception 'Tenaga tidak mencukupi (perlu %)',v_cost; end if;
 if c.hp<20 then raise exception 'HP terlalu rendah. Pulihkan HP dahulu'; end if;
 select coalesce(sum(d.atk+greatest(round(d.atk*0.10*ci.upgrade_level)::int,case when d.atk>0 then ci.upgrade_level else 0 end)),0),coalesce(sum(d.defense+greatest(round(d.defense*0.10*ci.upgrade_level)::int,case when d.defense>0 then ci.upgrade_level else 0 end)),0),coalesce(sum(d.hp+greatest(round(d.hp*0.10*ci.upgrade_level)::int,case when d.hp>0 then ci.upgrade_level else 0 end)),0) into g_atk,g_def,g_hp
 from public.character_items ci join public.item_definitions d on d.code=ci.item_code
 where ci.character_id=c.id and ci.equipped;
 select d.name,(d.atk+greatest(round(d.atk*0.10*ci.upgrade_level)::int,case when d.atk>0 then ci.upgrade_level else 0 end)) into v_pet_name,v_pet_atk
 from public.character_items ci join public.item_definitions d on d.code=ci.item_code
 where ci.character_id=c.id and ci.jenis='haiwan' and ci.equipped and d.atk>0;
 select max(case when ci.jenis='senjata' then d.unsur end),
        max(case when ci.jenis='haiwan' then d.unsur end)
   into v_w_unsur,v_p_unsur
  from public.character_items ci join public.item_definitions d on d.code=ci.item_code
  where ci.character_id=c.id and ci.equipped;
 if v_w_unsur is not null and v_w_unsur=v_p_unsur then
   v_res:=v_w_unsur; g_atk:=round(g_atk*1.15);
 end if;
 update public.characters set energy=energy-v_cost,updated_at=now() where id=c.id;
 insert into public.matches(character_id,kind,enemy_code,opponent_name,opponent_level,
  player_hp,player_max_hp,player_attack,player_defense,
  enemy_hp,enemy_max_hp,enemy_attack,enemy_defense,pet_name,pet_atk,log)
 values(c.id,'pve',e.code,e.name,e.level,
  least(c.max_hp+g_hp,c.hp+g_hp),c.max_hp+g_hp,c.attack+g_atk,c.defense+g_def,
  e.hp,e.hp,e.attack,e.defense,v_pet_name,coalesce(v_pet_atk,0),
  jsonb_build_array('Pertarungan bermula melawan '||e.name||'.')||case when v_res is null then '[]'::jsonb else jsonb_build_array('✨ Resonans unsur '||v_res||' aktif! ATK gear +15%.') end)
 returning * into m;
 return to_jsonb(m);
end; $$;
commit;


-- ===== pendekar_arena_fasa23.sql =====
-- PENDEKAR ARENA FASA 23: Kawasan Baharu - Alam Kayangan
begin;
insert into public.enemy_definitions(code,name,kind,category,level,icon,hp,attack,defense,reward_coins,reward_xp) values
('npc_16','Penjaga Pintu Kayangan','npc','kayangan',16,'🪽',850,112,72,430,560),
('npc_17','Panglima Awan Sembilan','npc','kayangan',17,'☁️',950,122,80,500,650),
('npc_18','Srikandi Bintang Jatuh','npc','kayangan',18,'🌠',1060,133,88,580,750),
('npc_19','Datuk Seri Alam Atas','npc','kayangan',19,'🦚',1180,145,97,670,860),
('npc_20','Mahaguru Langit Ketujuh','npc','kayangan',20,'🔱',1320,158,106,770,990),
('b_17','Naga Sembilan Langit','boss','kayangan',22,'🐉',1900,180,98,900,1050),
('b_18','Dewi Gerhana Abadi','boss','kayangan',24,'🌕',2200,205,112,1100,1300),
('b_19','Sang Pencipta Bayang','boss','kayangan',26,'♾️',2600,235,128,1400,1600)
on conflict(code) do nothing;
insert into public.item_definitions
(code,name,jenis,aliran,unsur,icon,atk,defense,hp,price,min_level,boss_drop) values
('w_kayangan_cakra','Cakra Langit Ketujuh','senjata',null,'petir','☸️',52,0,30,0,20,true),
('a_kayangan_jubah','Jubah Awan Sembilan','perisai',null,'angin','🧥',0,34,80,0,20,true),
('p_khadam_naga','Anak Naga Sembilan Langit','haiwan',null,'petir','🐲',30,0,0,0,20,true)
on conflict(code) do nothing;
insert into public.enemy_drops values
('b_17','p_khadam_naga',0.03),
('b_18','a_kayangan_jubah',0.10),
('b_19','w_kayangan_cakra',0.08)
on conflict do nothing;
commit;


-- ===== pendekar_arena_fasa24_25.sql =====
-- PENDEKAR ARENA FASA 24+25: Sembang Realtime + Tutorial
begin;
-- FASA 24: benarkan ahli clan membaca mesej clan sendiri secara realtime
grant select on public.clan_messages to authenticated;
drop policy if exists clan_messages_member_select on public.clan_messages;
create policy clan_messages_member_select on public.clan_messages
 for select to authenticated using (
  exists(select 1 from public.clan_members m
   join public.characters c on c.id=m.character_id
   where c.owner_id=auth.uid() and m.clan_code=clan_messages.clan_code));
do $$ begin
 alter publication supabase_realtime add table public.clan_messages;
exception when duplicate_object then null; end $$;

-- FASA 25: tutorial
alter table public.characters add column if not exists tutorial_done boolean not null default false;
create or replace function public.complete_tutorial()
returns void language sql security definer set search_path=public as $$
 update public.characters set tutorial_done=true,updated_at=now()
 where owner_id=auth.uid();
$$;
revoke all on function public.complete_tutorial() from public;
grant execute on function public.complete_tutorial() to authenticated;
commit;


-- ===== pendekar_arena_fasa26_27.sql =====
-- PENDEKAR ARENA FASA 26+27: Profil Pemain + Liga Duel Bayangan
begin;
create or replace function public.get_player_profile(p_nickname text)
returns jsonb language sql security definer set search_path=public stable as $$
 select jsonb_build_object(
  'nickname',c.nickname,'aliran',c.aliran,'level',c.level,
  'wins',c.wins,'losses',c.losses,'clan_code',c.clan_code,
  'title_icon',t.icon,'title_name',t.name,
  'achievements',(select coalesce(jsonb_agg(jsonb_build_object(
     'icon',d.icon,'name',d.name) order by d.sort),'[]'::jsonb)
   from public.character_achievements a
   join public.achievement_definitions d on d.code=a.achievement_code
   where a.character_id=c.id),
  'equipped',(select coalesce(jsonb_agg(jsonb_build_object(
     'icon',d.icon,'name',d.name,'jenis',d.jenis,'upgrade_level',ci.upgrade_level)),'[]'::jsonb)
   from public.character_items ci
   join public.item_definitions d on d.code=ci.item_code
   where ci.character_id=c.id and ci.equipped))
 from public.characters c
 left join public.achievement_definitions t on t.code=c.title_code
 where lower(c.nickname)=lower(trim(p_nickname));
$$;

create table if not exists public.league_claims(
 character_id uuid not null references public.characters(id) on delete cascade,
 week_start date not null, rank int not null, reward_coins int not null,
 primary key(character_id,week_start));
alter table public.league_claims enable row level security;
revoke all on public.league_claims from authenticated;

create or replace function public.shadow_league(p_week_start date)
returns table(character_id uuid,nickname text,points int,wins int,losses int,rank int)
language sql security definer set search_path=public stable as $$
 select c.id,c.nickname,
  (count(*) filter(where m.status='won')*3+count(*) filter(where m.status='lost'))::int,
  count(*) filter(where m.status='won')::int,
  count(*) filter(where m.status='lost')::int,
  row_number() over(order by
   count(*) filter(where m.status='won')*3+count(*) filter(where m.status='lost') desc,
   count(*) filter(where m.status='won') desc)::int
 from public.matches m join public.characters c on c.id=m.character_id
 where m.kind='shadow' and m.status in('won','lost')
  and (m.finished_at at time zone 'Asia/Kuala_Lumpur')::date
      between p_week_start and p_week_start+6
 group by c.id,c.nickname;
$$;

create or replace function public.get_shadow_league()
returns jsonb language sql security definer set search_path=public stable as $$
 select jsonb_build_object(
  'week_start',date_trunc('week',(now() at time zone 'Asia/Kuala_Lumpur'))::date,
  'standings',(select coalesce(jsonb_agg(to_jsonb(l) order by l.rank),'[]'::jsonb)
   from public.shadow_league(
    date_trunc('week',(now() at time zone 'Asia/Kuala_Lumpur'))::date) l));
$$;

create or replace function public.claim_league_reward()
returns jsonb language plpgsql security definer set search_path=public as $$
declare c public.characters; v_week date; l record; v_reward int; v_coins bigint;
begin
 select * into c from public.characters where owner_id=auth.uid() for update;
 v_week:=date_trunc('week',(now() at time zone 'Asia/Kuala_Lumpur'))::date-7;
 select * into l from public.shadow_league(v_week) where character_id=c.id;
 if not found or l.rank>3 then
   raise exception 'Tiada ganjaran liga minggu lepas untuk dituntut'; end if;
 v_reward:=case l.rank when 1 then 300 when 2 then 200 else 100 end;
 insert into public.league_claims(character_id,week_start,rank,reward_coins)
  values(c.id,v_week,l.rank,v_reward);
 update public.wallets set coins=coins+v_reward,updated_at=now()
  where character_id=c.id returning coins into v_coins;
 insert into public.currency_ledger(character_id,currency,amount,balance_after,reason,reference_type,reference_id,idempotency_key)
  values(c.id,'coins',v_reward,v_coins,'league_reward','league',v_week::text,
   'league:'||c.id::text||':'||v_week::text);
 return jsonb_build_object('rank',l.rank,'reward_coins',v_reward);
exception when unique_violation then
 raise exception 'Ganjaran liga minggu lepas sudah dituntut';
end; $$;

revoke all on function public.get_player_profile(text) from public;
revoke all on function public.shadow_league(date) from public,authenticated;
revoke all on function public.get_shadow_league() from public;
revoke all on function public.claim_league_reward() from public;
grant execute on function public.get_player_profile(text) to authenticated;
grant execute on function public.get_shadow_league() to authenticated;
grant execute on function public.claim_league_reward() to authenticated;
commit;


-- ===== pendekar_arena_fasa28.sql =====
-- PENDEKAR ARENA FASA 28: Sistem Rujukan
begin;
alter table public.characters add column if not exists referral_code text unique;
alter table public.characters add column if not exists referred_by uuid references public.characters(id);
alter table public.characters add column if not exists referral_rewarded boolean not null default false;
update public.characters
 set referral_code=upper(substr(md5(id::text),1,6))
 where referral_code is null;

create or replace function public.set_referrer(p_code text)
returns jsonb language plpgsql security definer set search_path=public as $$
declare c public.characters; v_ref public.characters;
begin
 select * into c from public.characters where owner_id=auth.uid() for update;
 if c.referred_by is not null then
   raise exception 'Anda sudah menggunakan kod rujukan'; end if;
 if c.level>=5 then
   raise exception 'Kod rujukan hanya untuk pemain bawah Tahap 5'; end if;
 select * into v_ref from public.characters
  where referral_code=upper(trim(p_code));
 if not found then raise exception 'Kod rujukan tidak wujud'; end if;
 if v_ref.id=c.id then raise exception 'Tidak boleh merujuk diri sendiri'; end if;
 update public.characters set referred_by=v_ref.id,updated_at=now() where id=c.id;
 return public.get_referral_status();
end; $$;

create or replace function public.refresh_referral_rewards()
returns void language plpgsql security definer set search_path=public as $$
declare r record; v_coins bigint;
begin
 for r in select id,referred_by from public.characters
   where referred_by is not null and not referral_rewarded and level>=5
 loop
  update public.characters set referral_rewarded=true where id=r.id;
  update public.wallets set coins=coins+200,arena_tokens=arena_tokens+1,updated_at=now()
   where character_id=r.id returning coins into v_coins;
  insert into public.currency_ledger(character_id,currency,amount,balance_after,reason,reference_type,reference_id,idempotency_key)
   values(r.id,'coins',200,v_coins,'referral_reward','referral',r.referred_by::text,
    'referral-referee:'||r.id::text) on conflict(idempotency_key) do nothing;
  update public.wallets set coins=coins+200,arena_tokens=arena_tokens+1,updated_at=now()
   where character_id=r.referred_by returning coins into v_coins;
  insert into public.currency_ledger(character_id,currency,amount,balance_after,reason,reference_type,reference_id,idempotency_key)
   values(r.referred_by,'coins',200,v_coins,'referral_reward','referral',r.id::text,
    'referral-referrer:'||r.id::text) on conflict(idempotency_key) do nothing;
 end loop;
end; $$;

create or replace function public.get_referral_status()
returns jsonb language plpgsql security definer set search_path=public as $$
begin
 perform public.refresh_referral_rewards();
 return (select jsonb_build_object(
  'my_code',c.referral_code,
  'has_referrer',c.referred_by is not null,
  'level',c.level,
  'invited',(select count(*) from public.characters x where x.referred_by=c.id),
  'rewarded',(select count(*) from public.characters x
    where x.referred_by=c.id and x.referral_rewarded))
  from public.characters c where c.owner_id=auth.uid());
end; $$;

revoke all on function public.set_referrer(text) from public;
revoke all on function public.refresh_referral_rewards() from public,authenticated;
revoke all on function public.get_referral_status() from public;
grant execute on function public.set_referrer(text) to authenticated;
grant execute on function public.get_referral_status() to authenticated;
commit;


-- ===== pendekar_arena_fasa29b_pengukuhan.sql =====
-- PENDEKAR ARENA FASA 29B: PENGUKUHAN (selamat dijalankan semula)
begin;
do $$ declare r record; begin
 for r in select tablename from pg_tables where schemaname='public' loop
  execute format('alter table public.%I enable row level security',r.tablename);
  execute format('revoke all on public.%I from anon',r.tablename);
 end loop;
 for r in select p.oid::regprocedure as sig from pg_proc p
   join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' loop
  execute format('revoke all on function %s from anon',r.sig);
 end loop;
end $$;
commit;


-- ===== pendekar_arena_fasa29c.sql =====
-- PENDEKAR ARENA FASA 29C: Tutup kebenaran lalai
begin;
do $$ declare r record; begin
 -- Tarik kebenaran menulis jadual daripada authenticated dan anon
 for r in select tablename from pg_tables where schemaname='public' loop
  execute format('revoke insert,update,delete,truncate,references,trigger on public.%I from authenticated,anon',r.tablename);
 end loop;
 -- Tarik kebenaran function daripada public (anon mewarisinya)
 for r in select p.oid::regprocedure as sig from pg_proc p
   join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' loop
  execute format('revoke all on function %s from public,anon',r.sig);
 end loop;
end $$;
-- Kembalikan hanya bacaan yang client memang perlukan
grant select on public.enemy_definitions to authenticated;
grant select on public.item_definitions to authenticated;
grant select on public.clan_messages to authenticated;
commit;


-- ===== musim2_fasa1_admin =====
-- PENDEKAR ARENA MUSIM 2 FASA 1: Panel Admin
begin;
alter table public.characters add column if not exists is_admin boolean not null default false;
alter table public.characters add column if not exists is_banned boolean not null default false;
update public.characters set is_admin=true where lower(nickname)='khalid';

create or replace function public.require_admin()
returns public.characters language plpgsql security definer set search_path=public as $$
declare c public.characters;
begin
 select * into c from public.characters where owner_id=auth.uid();
 if not found or not c.is_admin then raise exception 'Akses admin sahaja'; end if;
 return c;
end; $$;

create or replace function public.admin_list_players()
returns jsonb language plpgsql security definer set search_path=public as $$
begin
 perform public.require_admin();
 return (select coalesce(jsonb_agg(x order by x.level desc),'[]'::jsonb) from (
  select c.nickname,c.level,c.wins,c.losses,c.clan_code,c.is_banned,w.coins,w.arena_tokens
  from public.characters c join public.wallets w on w.character_id=c.id) x);
end; $$;

create or replace function public.admin_adjust_coins(p_nickname text,p_amount int,p_reason text)
returns jsonb language plpgsql security definer set search_path=public as $$
declare a public.characters; t public.characters; v_coins bigint;
begin
 a:=public.require_admin();
 if p_amount is null or p_amount=0 or abs(p_amount)>100000 then
   raise exception 'Jumlah tidak sah'; end if;
 select * into t from public.characters where lower(nickname)=lower(trim(p_nickname)) for update;
 if not found then raise exception 'Pemain tidak ditemui'; end if;
 update public.wallets set coins=greatest(0,coins+p_amount),updated_at=now()
  where character_id=t.id returning coins into v_coins;
 insert into public.currency_ledger(character_id,currency,amount,balance_after,reason,reference_type,reference_id)
  values(t.id,'coins',p_amount,v_coins,'admin_adjust','admin',a.nickname||': '||coalesce(p_reason,''));
 return public.admin_list_players();
end; $$;

create or replace function public.admin_set_ban(p_nickname text,p_banned boolean)
returns jsonb language plpgsql security definer set search_path=public as $$
declare a public.characters;
begin
 a:=public.require_admin();
 if lower(trim(p_nickname))=lower(a.nickname) then
   raise exception 'Tidak boleh sekat akaun sendiri'; end if;
 update public.characters set is_banned=p_banned,updated_at=now()
  where lower(nickname)=lower(trim(p_nickname));
 if not found then raise exception 'Pemain tidak ditemui'; end if;
 return public.admin_list_players();
end; $$;

create or replace function public.get_my_dashboard()
returns jsonb language plpgsql security definer set search_path=public as $$
declare c public.characters;
begin
 select * into c from public.characters where owner_id=auth.uid();
 if found and c.is_banned then
   raise exception 'Akaun ini telah disekat. Hubungi pentadbir'; end if;
 perform public.refresh_my_energy();
 return (select jsonb_build_object('profile',to_jsonb(p),'character',to_jsonb(ch),'wallet',to_jsonb(w))
  from public.characters ch
  join public.wallets w on w.character_id=ch.id
  left join public.profiles p on p.id=ch.owner_id
  where ch.owner_id=auth.uid());
end; $$;

revoke all on function public.require_admin() from public,anon,authenticated;
revoke all on function public.admin_list_players() from public,anon;
revoke all on function public.admin_adjust_coins(text,int,text) from public,anon;
revoke all on function public.admin_set_ban(text,boolean) from public,anon;
revoke all on function public.get_my_dashboard() from public,anon;
grant execute on function public.admin_list_players() to authenticated;
grant execute on function public.admin_adjust_coins(text,int,text) to authenticated;
grant execute on function public.admin_set_ban(text,boolean) to authenticated;
grant execute on function public.get_my_dashboard() to authenticated;
commit;
