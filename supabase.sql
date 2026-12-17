-- 모바일 청첩장 전체 SQL (청첩장 내용 · 관리자 · 사진 · 게스트 스냅 · 좋아요)
--
-- 1) Supabase > Authentication > Users > Add user 로 관리자 계정을 먼저 만듭니다. (Auto Confirm User 체크)
--    이메일: admin@example.com / 비밀번호: 원하는 비밀번호 (admin 페이지에서 입력할 비밀번호)
-- 2) Supabase > SQL Editor에 전체를 붙여넣고 Run 하세요. 여러 번 실행해도 입력한 내용은 지워지지 않습니다.
--
-- 테이블은 외부에서 직접 읽고 쓸 수 없고, 아래 함수로만 접근합니다.

create table if not exists public.wedding_messages (
  id uuid primary key default gen_random_uuid(),
  name text not null check (char_length(name) between 1 and 24),
  message text not null check (char_length(message) between 1 and 300),
  created_at timestamptz not null default now()
);
create table if not exists public.wedding_snaps (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  caption text not null default '',
  photo text not null,
  created_at timestamptz not null default now()
);
create table if not exists public.wedding_likes (
  visitor uuid primary key,
  created_at timestamptz not null default now()
);

alter table public.wedding_messages enable row level security;
alter table public.wedding_snaps enable row level security;
alter table public.wedding_likes enable row level security;
revoke all on public.wedding_messages, public.wedding_snaps, public.wedding_likes from anon, authenticated;

create or replace function public.wedding_private_ready()
returns boolean language sql stable security definer set search_path = '' as $$
  select true;
$$;

-- 10개씩 표시하고, 11번째 행은 '더 보기' 표시 여부 확인용
create or replace function public.wedding_messages_list(p_offset int default 0)
returns table (id uuid, name text, message text, created_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select m.id, m.name, m.message, m.created_at
  from public.wedding_messages m
  order by m.created_at desc, m.id
  limit 11 offset greatest(coalesce(p_offset, 0), 0);
$$;

create or replace function public.wedding_message_add(p_name text, p_message text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if (select count(*) from public.wedding_messages) >= 5000 then
    raise exception 'message limit reached';
  end if;
  insert into public.wedding_messages (name, message) values (btrim(p_name), btrim(p_message));
end;
$$;

-- 하객 사진: 저장만 가능하고 공개 조회 함수는 없음 (최대 800장)
create or replace function public.wedding_private_snap_add(p_name text, p_caption text, p_photo text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if p_photo is null or char_length(p_photo) > 450000
     or p_photo !~ '^data:image/jpeg;base64,[A-Za-z0-9+/=]+$' then
    raise exception 'invalid photo';
  end if;
  if (select count(*) from public.wedding_snaps) >= 800 then
    raise exception 'photo limit reached';
  end if;
  insert into public.wedding_snaps (name, caption, photo)
  values (left(coalesce(p_name, ''), 24), left(coalesce(p_caption, ''), 300), p_photo);
end;
$$;

create or replace function public.wedding_like_get(p_visitor uuid)
returns json language sql stable security definer set search_path = '' as $$
  select json_build_object(
    'count', (select count(*) from public.wedding_likes),
    'liked', exists (select 1 from public.wedding_likes l where l.visitor = p_visitor));
$$;

create or replace function public.wedding_like_set(p_visitor uuid, p_liked boolean)
returns json language plpgsql security definer set search_path = '' as $$
begin
  if p_liked then
    insert into public.wedding_likes (visitor) values (p_visitor) on conflict do nothing;
  else
    delete from public.wedding_likes l where l.visitor = p_visitor;
  end if;
  return public.wedding_like_get(p_visitor);
end;
$$;

grant execute on function
  public.wedding_private_ready(),
  public.wedding_messages_list(int),
  public.wedding_message_add(text, text),
  public.wedding_private_snap_add(text, text, text),
  public.wedding_like_get(uuid),
  public.wedding_like_set(uuid, boolean)
to anon, authenticated;

-- ───────────── 관리자 ─────────────

create table if not exists public.wedding_admins (
  user_id uuid primary key references auth.users (id) on delete cascade
);
alter table public.wedding_admins enable row level security;
revoke all on public.wedding_admins from anon, authenticated;

create or replace function public.wedding_is_admin()
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.wedding_admins a where a.user_id = auth.uid());
$$;

-- ───────────── 청첩장 내용 (항상 1행) ─────────────

create table if not exists public.wedding_site (
  id int primary key default 1 check (id = 1),
  data jsonb not null,
  updated_at timestamptz not null default now()
);
alter table public.wedding_site enable row level security;
revoke all on public.wedding_site from anon, authenticated;

-- 처음 한 번만 들어가는 기본값. 계좌·연락처·부모님 성함은 비워 두며 admin에서 입력합니다.
insert into public.wedding_site (id, data) values (1, jsonb_build_object(
  'groom', '김덕규', 'bride', '김서희', 'date', '2027-03-06T13:00',
  'venue', '아펠가모 공덕 라로브 홀', 'address', '마포대로 92 효성해링턴스퀘어 B동 7층',
  'groomParents', '', 'brideParents', '', 'groomPhone', '', 'bridePhone', '',
  'message', E'서로의 하루가 되어주던 두 사람이\n이제 평생을 함께 걸어가려 합니다.\n\n저희의 새로운 시작에 함께하시어\n따뜻한 마음으로 축복해 주세요.',
  'transit', '', 'parking', '', 'theme', 'film',
  'groomAccounts', '[]'::jsonb, 'brideAccounts', '[]'::jsonb,
  'hero', '', 'photos', '[]'::jsonb
)) on conflict (id) do nothing;

-- 하객 화면에서 읽기 (누구나)
create or replace function public.wedding_site_get()
returns jsonb language sql stable security definer set search_path = '' as $$
  select s.data from public.wedding_site s where s.id = 1;
$$;

-- 관리자 저장: 바뀐 항목만 받아 합치므로 신랑·신부가 서로 다른 항목을 고쳐도 덮어쓰지 않음
create or replace function public.wedding_site_save(p_patch jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  k text;
  v jsonb;
  result jsonb;
begin
  if not public.wedding_is_admin() then
    raise exception 'not allowed' using errcode = '42501';
  end if;
  if p_patch is null or jsonb_typeof(p_patch) <> 'object' or length(p_patch::text) > 100000 then
    raise exception 'invalid data';
  end if;
  for k, v in select e.key, e.value from jsonb_each(p_patch) e loop
    if k in ('groomAccounts', 'brideAccounts', 'photos') then
      if jsonb_typeof(v) <> 'array' or jsonb_array_length(v) > 12 then
        raise exception 'invalid field: %', k;
      end if;
      if k = 'photos' then
        if exists (select 1 from jsonb_array_elements(v) x where jsonb_typeof(x) <> 'string') then
          raise exception 'invalid field: %', k;
        end if;
      elsif exists (
        select 1 from jsonb_array_elements(v) x
        where jsonb_typeof(x -> 'name') is distinct from 'string'
           or jsonb_typeof(x -> 'bank') is distinct from 'string'
           or jsonb_typeof(x -> 'number') is distinct from 'string'
      ) then
        raise exception 'invalid field: %', k;
      end if;
    elsif k in ('groom', 'bride', 'date', 'venue', 'address', 'groomParents', 'brideParents',
                'message', 'groomPhone', 'bridePhone', 'transit', 'parking', 'theme', 'hero') then
      if jsonb_typeof(v) <> 'string' then
        raise exception 'invalid field: %', k;
      end if;
    else
      raise exception 'unknown field: %', k;
    end if;
  end loop;
  if p_patch ? 'date' and (p_patch ->> 'date') !~ '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}$' then
    raise exception 'invalid field: date';
  end if;
  if p_patch ? 'theme' and (p_patch ->> 'theme') not in ('film', 'letter') then
    raise exception 'invalid field: theme';
  end if;

  update public.wedding_site s
     set data = s.data || p_patch, updated_at = now()
   where s.id = 1
  returning s.data into result;
  return result;
end;
$$;

-- ───────────── 하객이 보낸 사진 보기·삭제 (관리자) ─────────────

create or replace function public.wedding_admin_snaps(p_offset int default 0)
returns table (id uuid, photo text, created_at timestamptz)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.wedding_is_admin() then
    raise exception 'not allowed' using errcode = '42501';
  end if;
  return query
    select s.id, s.photo, s.created_at from public.wedding_snaps s
    order by s.created_at desc, s.id
    limit 13 offset greatest(coalesce(p_offset, 0), 0);
end;
$$;

create or replace function public.wedding_admin_snap_delete(p_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not public.wedding_is_admin() then
    raise exception 'not allowed' using errcode = '42501';
  end if;
  delete from public.wedding_snaps s where s.id = p_id;
end;
$$;

grant execute on function public.wedding_site_get() to anon, authenticated;
revoke execute on function
  public.wedding_is_admin(),
  public.wedding_site_save(jsonb),
  public.wedding_admin_snaps(int),
  public.wedding_admin_snap_delete(uuid)
from public, anon;
grant execute on function
  public.wedding_is_admin(),
  public.wedding_site_save(jsonb),
  public.wedding_admin_snaps(int),
  public.wedding_admin_snap_delete(uuid)
to authenticated;

-- ───────────── 웨딩 사진 저장소 (보기는 누구나, 올리기·삭제는 관리자만) ─────────────

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('wedding', 'wedding', true, 5242880, array['image/jpeg'])
on conflict (id) do nothing;

drop policy if exists "wedding admin select" on storage.objects;
drop policy if exists "wedding admin insert" on storage.objects;
drop policy if exists "wedding admin delete" on storage.objects;
create policy "wedding admin select" on storage.objects for select to authenticated
  using (bucket_id = 'wedding' and (select public.wedding_is_admin()));
create policy "wedding admin insert" on storage.objects for insert to authenticated
  with check (bucket_id = 'wedding' and (select public.wedding_is_admin()));
create policy "wedding admin delete" on storage.objects for delete to authenticated
  using (bucket_id = 'wedding' and (select public.wedding_is_admin()));

-- ───────────── 관리자 등록 (supabase-config.js의 adminEmail과 같아야 함) ─────────────

insert into public.wedding_admins (user_id)
select u.id from auth.users u
where lower(u.email) = 'admin@example.com'
on conflict (user_id) do nothing;

-- 실행 결과에 admin@example.com 이 보이면 완료입니다. 안 보이면 1)번을 하고 다시 실행하세요.
select u.email as "등록된 관리자"
from public.wedding_admins a join auth.users u on u.id = a.user_id;
