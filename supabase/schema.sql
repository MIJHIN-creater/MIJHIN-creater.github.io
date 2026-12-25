-- MIJHIN 韓国語学習サイト データベース（Supabase / PostgreSQL）
-- Supabase の「SQL Editor」にこのファイルの内容を貼り付けて、一度だけ実行してください。

-- ============ 会員プロフィール ============
create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  display_name text not null default '',
  role text not null default 'student' check (role in ('student','teacher')),
  plan text not null default 'free' check (plan in ('free','paid')),
  level text not null default 'beginner',
  created_at timestamptz not null default now()
);

-- 新規登録時にプロフィールを自動作成
create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into public.profiles (id, display_name)
  values (new.id, coalesce(new.raw_user_meta_data->>'display_name', split_part(new.email,'@',1)));
  return new;
end $$;
drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function public.handle_new_user();

-- 講師かどうか
create or replace function public.is_teacher() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.profiles where id = auth.uid() and role = 'teacher');
$$;

-- 有料会員（または講師）かどうか
create or replace function public.is_paid() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.profiles where id = auth.uid() and (plan = 'paid' or role = 'teacher'));
$$;

-- 生徒が自分の role / plan を書き換えられないようにする
create or replace function public.protect_profile_fields() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_teacher() and (new.role <> old.role or new.plan <> old.plan) then
    raise exception 'role と plan は講師のみ変更できます';
  end if;
  return new;
end $$;
drop trigger if exists protect_profile on public.profiles;
create trigger protect_profile before update on public.profiles
  for each row execute function public.protect_profile_fields();

-- ============ 学習コンテンツ ============
create table if not exists public.words (
  id bigint generated always as identity primary key,
  level text not null default 'beginner',
  topic text not null default '',
  ko text not null,
  ja text not null,
  example_ko text default '',
  example_ja text default '',
  tier text not null default 'free' check (tier in ('free','paid')),
  sort int not null default 0
);

create table if not exists public.grammar (
  id bigint generated always as identity primary key,
  level text not null default 'beginner',
  title text not null,
  pattern text not null default '',
  explanation text not null default '',
  examples jsonb not null default '[]',   -- [{"ko":"...","ja":"..."}]
  tier text not null default 'free' check (tier in ('free','paid')),
  sort int not null default 0
);

-- ============ 学習記録 ============
create table if not exists public.progress (
  user_id uuid not null references public.profiles(id) on delete cascade,
  item_type text not null check (item_type in ('word','grammar')),
  item_id bigint not null,
  status text not null default 'learning' check (status in ('learning','known')),
  updated_at timestamptz not null default now(),
  primary key (user_id, item_type, item_id)
);

create table if not exists public.quiz_results (
  id bigint generated always as identity primary key,
  user_id uuid not null references public.profiles(id) on delete cascade,
  kind text not null default 'words',
  score int not null,
  total int not null,
  created_at timestamptz not null default now()
);

-- ============ 講師メモ（個別管理） ============
create table if not exists public.teacher_notes (
  id bigint generated always as identity primary key,
  student_id uuid not null references public.profiles(id) on delete cascade,
  teacher_id uuid not null references public.profiles(id) on delete cascade,
  note text not null,
  shared boolean not null default false,  -- true なら生徒にも表示
  created_at timestamptz not null default now()
);

-- ============ アクセス制御（RLS） ============
alter table public.profiles enable row level security;
alter table public.words enable row level security;
alter table public.grammar enable row level security;
alter table public.progress enable row level security;
alter table public.quiz_results enable row level security;
alter table public.teacher_notes enable row level security;

drop policy if exists p_profiles_select on public.profiles;
create policy p_profiles_select on public.profiles for select using (id = auth.uid() or public.is_teacher());
drop policy if exists p_profiles_update on public.profiles;
create policy p_profiles_update on public.profiles for update using (id = auth.uid() or public.is_teacher());

drop policy if exists p_words_select on public.words;
create policy p_words_select on public.words for select to authenticated using (tier = 'free' or public.is_paid());
drop policy if exists p_words_write on public.words;
create policy p_words_write on public.words for all using (public.is_teacher()) with check (public.is_teacher());

drop policy if exists p_grammar_select on public.grammar;
create policy p_grammar_select on public.grammar for select to authenticated using (tier = 'free' or public.is_paid());
drop policy if exists p_grammar_write on public.grammar;
create policy p_grammar_write on public.grammar for all using (public.is_teacher()) with check (public.is_teacher());

drop policy if exists p_progress_own on public.progress;
create policy p_progress_own on public.progress for all using (user_id = auth.uid()) with check (user_id = auth.uid());
drop policy if exists p_progress_teacher on public.progress;
create policy p_progress_teacher on public.progress for select using (public.is_teacher());

drop policy if exists p_quiz_own on public.quiz_results;
create policy p_quiz_own on public.quiz_results for all using (user_id = auth.uid()) with check (user_id = auth.uid());
drop policy if exists p_quiz_teacher on public.quiz_results;
create policy p_quiz_teacher on public.quiz_results for select using (public.is_teacher());

drop policy if exists p_notes_teacher on public.teacher_notes;
create policy p_notes_teacher on public.teacher_notes for all using (public.is_teacher()) with check (public.is_teacher());
drop policy if exists p_notes_student on public.teacher_notes;
create policy p_notes_student on public.teacher_notes for select using (student_id = auth.uid() and shared);

-- ============ 最初の講師を設定 ============
-- 学習サイトで自分のメールアドレスで会員登録したあと、下の1行のメールアドレスを書き換えて実行してください。
-- update public.profiles set role = 'teacher' where id = (select id from auth.users where email = 'あなたのメールアドレス');
