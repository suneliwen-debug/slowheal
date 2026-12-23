-- ============================================================
-- SlowHeal 慢愈 · 数据库脚本
-- 用法：Supabase 项目 › SQL Editor › New query › 全部贴进来 › Run
-- 可以重复运行
-- ============================================================

-- ---------- 用户资料 ----------
create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  nickname text not null default '匿名' check (char_length(nickname) between 1 and 20),
  mode text not null default 'heal' check (mode in ('heal','daily')),
  created_at timestamptz not null default now()
);

-- 旧版升级用：补上模式栏位
alter table public.profiles add column if not exists mode text not null default 'heal';
alter table public.profiles add column if not exists care jsonb;
alter table public.profiles add column if not exists custom_moods jsonb not null default '[]'::jsonb;
alter table public.profiles drop constraint if exists profiles_care_check;
alter table public.profiles add constraint profiles_care_check check (care is null or (jsonb_typeof(care) = 'array' and jsonb_array_length(care) <= 5));
alter table public.profiles drop constraint if exists profiles_mode_check;
alter table public.profiles add constraint profiles_mode_check check (mode in ('heal','daily'));

-- 注册时自动建资料
create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  insert into public.profiles (id, nickname)
  values (new.id, left(coalesce(nullif(trim(new.raw_user_meta_data->>'nickname'), ''), nullif(trim(new.raw_user_meta_data->>'full_name'), ''), nullif(trim(new.raw_user_meta_data->>'name'), ''), '匿名'), 20))
  on conflict (id) do nothing;
  return new;
end $$;
drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function public.handle_new_user();

-- ---------- 私人：情绪打卡 ----------
create table if not exists public.moods (
  user_id uuid not null references public.profiles(id) on delete cascade default auth.uid(),
  day date not null,
  tags text[] not null default '{}',
  note text check (char_length(note) <= 500),
  score numeric(3,1) not null,
  primary key (user_id, day)
);

-- ---------- 私人：照顾自己打卡 ----------
alter table public.moods add column if not exists entries jsonb not null default '[]';
alter table public.moods drop constraint if exists moods_entries_check;
alter table public.moods add constraint moods_entries_check check (jsonb_typeof(entries) = 'array' and jsonb_array_length(entries) <= 50);

create table if not exists public.checkins (
  user_id uuid not null references public.profiles(id) on delete cascade default auth.uid(),
  day date not null,
  items int[] not null default '{}',
  primary key (user_id, day)
);

-- ---------- 私人：心事记录 ----------
-- kind: moment = 截图+感受 · reason = 不合适的理由 · want = 期待 · no = 不再接受 · joy = 开心的事 · selflove = 喜欢自己的地方 · goal = 目标显化 · wish = 生活愿望清单（慢观自我） · boundary = 旧版边界清单
create table if not exists public.records (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade default auth.uid(),
  kind text not null,
  text text check (char_length(text) <= 3000),
  images text[] not null default '{}',
  created_at timestamptz not null default now()
);
alter table public.records drop constraint if exists records_kind_check;
alter table public.records add constraint records_kind_check check (kind in ('moment','reason','boundary','want','no','joy','selflove','goal','wish'));
alter table public.records add column if not exists starred boolean not null default false;
alter table public.records add column if not exists tag text check (char_length(tag) <= 20);
create index if not exists records_user_idx on public.records (user_id, created_at desc);

-- ---------- 私人：发给他（只存在这里，不会发出） ----------
create table if not exists public.chat_contact (
  user_id uuid primary key references public.profiles(id) on delete cascade default auth.uid(),
  name text not null default 'TA' check (char_length(name) between 1 and 30),
  avatar text,
  style text not null default 'green' check (style in ('green','paper','gradient','sky'))
);
alter table public.chat_contact add column if not exists blur boolean not null default false;

-- ---------- 私人：冲动登记 / 情绪反扑日志 ----------
-- kind: peek = 想去看TA动态 · contact = 想联系TA · relapse = 情绪反扑
create table if not exists public.episodes (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade default auth.uid(),
  kind text not null check (kind in ('peek','contact','relapse')),
  intensity int check (intensity between 1 and 10),
  trigger text check (char_length(trigger) <= 300),
  thought text check (char_length(thought) <= 1000),
  created_at timestamptz not null default now()
);
create index if not exists episodes_user_idx on public.episodes (user_id, created_at desc);

-- ---------- 私人：时间胶囊 ----------
create table if not exists public.capsules (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade default auth.uid(),
  text text not null check (char_length(text) between 1 and 5000),
  unlock_at timestamptz not null,
  created_at timestamptz not null default now()
);
create index if not exists capsules_user_idx on public.capsules (user_id, unlock_at);
create table if not exists public.letters (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade default auth.uid(),
  text text check (char_length(text) <= 3000),
  images text[] not null default '{}',
  created_at timestamptz not null default now(),
  check (coalesce(char_length(text),0) > 0 or cardinality(images) > 0)
);
create index if not exists letters_user_idx on public.letters (user_id, created_at);

-- ---------- 私人：疗愈档案（每段感情一份，同一时间只能有一份进行中） ----------
create table if not exists public.cases (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade default auth.uid(),
  name text not null default 'TA' check (char_length(name) between 1 and 30),
  avatar text,
  style text not null default 'green' check (style in ('green','paper','gradient','sky')),
  blur boolean not null default false,
  status text not null default 'active' check (status in ('active','archived')),
  started_at timestamptz not null default now(),
  archived_at timestamptz,
  created_at timestamptz not null default now()
);
create unique index if not exists cases_one_active on public.cases (user_id) where status = 'active';
create index if not exists cases_user_idx on public.cases (user_id, started_at);
alter table public.records  add column if not exists case_id uuid references public.cases(id) on delete cascade;
alter table public.letters  add column if not exists case_id uuid references public.cases(id) on delete cascade;
alter table public.episodes add column if not exists case_id uuid references public.cases(id) on delete cascade;
create index if not exists records_case_idx on public.records (case_id);
create index if not exists letters_case_idx on public.letters (case_id);
create index if not exists episodes_case_idx on public.episodes (case_id);

-- 删除自己的账号（Google Play 要求能在 App 内删除账号）
create or replace function public.delete_my_account()
returns void language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null then raise exception 'not signed in'; end if;
  delete from auth.users where id = auth.uid();
end $$;
revoke all on function public.delete_my_account() from public, anon;
grant execute on function public.delete_my_account() to authenticated;
revoke all on function public.handle_new_user() from public, anon, authenticated;

-- ============================================================
-- 权限（RLS）
-- ============================================================
alter table public.profiles enable row level security;
alter table public.moods    enable row level security;
alter table public.checkins enable row level security;
alter table public.records  enable row level security;
alter table public.chat_contact enable row level security;
alter table public.letters  enable row level security;
alter table public.cases    enable row level security;
alter table public.episodes enable row level security;
alter table public.capsules enable row level security;

-- profiles：只看得到、改得到自己的
drop policy if exists profiles_read on public.profiles;
create policy profiles_read on public.profiles for select to authenticated using (id = (select auth.uid()));
drop policy if exists profiles_update on public.profiles;
create policy profiles_update on public.profiles for update to authenticated
  using (id = (select auth.uid())) with check (id = (select auth.uid()));

-- 私人表：只有自己
drop policy if exists moods_own on public.moods;
create policy moods_own on public.moods for all to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));
drop policy if exists checkins_own on public.checkins;
create policy checkins_own on public.checkins for all to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));
drop policy if exists records_own on public.records;
create policy records_own on public.records for all to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));

drop policy if exists chat_contact_own on public.chat_contact;
create policy chat_contact_own on public.chat_contact for all to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));
drop policy if exists letters_own on public.letters;
create policy letters_own on public.letters for all to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));

drop policy if exists episodes_own on public.episodes;
create policy episodes_own on public.episodes for all to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));
drop policy if exists capsules_own on public.capsules;
create policy capsules_own on public.capsules for all to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));

drop policy if exists cases_own on public.cases;
create policy cases_own on public.cases for all to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));

-- ============================================================

-- ============================================================
-- 照片存储：私密 bucket，路径 = 用户id/文件名，只有自己看得到
-- ============================================================
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('photos', 'photos', false, 5242880, array['image/jpeg','image/png','image/webp'])
on conflict (id) do update set public = false, file_size_limit = 5242880,
  allowed_mime_types = array['image/jpeg','image/png','image/webp'];

drop policy if exists photos_insert_own on storage.objects;
create policy photos_insert_own on storage.objects for insert to authenticated
  with check (bucket_id = 'photos' and (storage.foldername(name))[1] = (select auth.uid())::text);
drop policy if exists photos_delete_own on storage.objects;
create policy photos_delete_own on storage.objects for delete to authenticated
  using (bucket_id = 'photos' and (storage.foldername(name))[1] = (select auth.uid())::text);
drop policy if exists photos_read on storage.objects;
create policy photos_read on storage.objects for select to authenticated
  using (bucket_id = 'photos' and (storage.foldername(name))[1] = (select auth.uid())::text);
