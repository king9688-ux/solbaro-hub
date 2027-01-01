-- 솔바로 소통센터: 회사별로 자기 내용만 보이게 하는 표와 보안 규칙
create table if not exists public.hub_orgs (
  id uuid primary key default gen_random_uuid(),
  name text not null unique,
  kind text not null check (kind in ('office','agency','factory')),
  memo text default '',
  created_at timestamptz not null default now()
);

create table if not exists public.hub_members (
  user_id uuid primary key references auth.users(id) on delete cascade,
  org_id uuid not null references public.hub_orgs(id) on delete cascade,
  login_id text not null unique,
  name text not null default '',
  created_at timestamptz not null default now()
);

create table if not exists public.hub_tickets (
  id bigint generated always as identity primary key,
  org_id uuid not null references public.hub_orgs(id) on delete cascade,
  type text not null default '기타',
  delivery_date date,
  school text default '',
  item text default '',
  qty text default '',
  sys text default '',
  chg_from text default '',
  chg_to text default '',
  body text default '',
  urgent boolean not null default false,
  status text not null default '접수' check (status in ('접수','처리중','보류','완료')),
  assignee text default '',
  created_by uuid default auth.uid(),
  created_name text default '',
  from_office boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  done_at timestamptz,
  unread_office boolean not null default true,
  unread_partner boolean not null default false,
  comment_count int not null default 0
);
create index if not exists hub_tickets_org_idx on public.hub_tickets(org_id, created_at desc);

create table if not exists public.hub_comments (
  id bigint generated always as identity primary key,
  ticket_id bigint not null references public.hub_tickets(id) on delete cascade,
  org_id uuid references public.hub_orgs(id) on delete cascade,
  body text default '',
  photo_path text,
  author uuid default auth.uid(),
  author_name text default '',
  from_office boolean not null default false,
  created_at timestamptz not null default now()
);
create index if not exists hub_comments_ticket_idx on public.hub_comments(ticket_id, created_at);

-- 내가 누구인지 알려주는 함수
create or replace function public.hub_my_org() returns uuid
language sql stable security definer set search_path = public as $$
  select org_id from hub_members where user_id = auth.uid()
$$;
create or replace function public.hub_is_office() returns boolean
language sql stable security definer set search_path = public as $$
  select exists(select 1 from hub_members m join hub_orgs o on o.id = m.org_id
                where m.user_id = auth.uid() and o.kind = 'office')
$$;
revoke all on function public.hub_my_org() from public, anon;
revoke all on function public.hub_is_office() from public, anon;
grant execute on function public.hub_my_org() to authenticated;
grant execute on function public.hub_is_office() to authenticated;

-- 요청 등록·수정 시 자동 처리
create or replace function public.hub_ticket_before() returns trigger
language plpgsql security definer set search_path = public as $$
declare off boolean := hub_is_office();
begin
  if tg_op = 'INSERT' then
    new.created_by := auth.uid();
    new.from_office := off;
    new.unread_office := not off;
    new.unread_partner := off;
    new.comment_count := 0;
    new.created_at := now();
  else
    new.org_id := old.org_id;            -- 다른 회사로 옮길 수 없음
    new.created_by := old.created_by;
    new.from_office := old.from_office;
    if not off then                      -- 업체는 담당자 지정 불가
      new.assignee := old.assignee;
    end if;
    if new.status = '완료' and old.status <> '완료' then new.done_at := now(); end if;
    if new.status <> '완료' then new.done_at := null; end if;
    if (new.status, new.urgent, new.body, new.qty, new.delivery_date, new.assignee)
       is distinct from (old.status, old.urgent, old.body, old.qty, old.delivery_date, old.assignee) then
      new.updated_at := now();
      if off then new.unread_partner := true; else new.unread_office := true; end if;
    end if;
  end if;
  return new;
end $$;
drop trigger if exists hub_ticket_before on public.hub_tickets;
create trigger hub_ticket_before before insert or update on public.hub_tickets
for each row execute function public.hub_ticket_before();

create or replace function public.hub_comment_before() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  select org_id into new.org_id from hub_tickets where id = new.ticket_id;
  new.author := auth.uid();
  new.from_office := hub_is_office();
  new.created_at := now();
  return new;
end $$;
drop trigger if exists hub_comment_before on public.hub_comments;
create trigger hub_comment_before before insert on public.hub_comments
for each row execute function public.hub_comment_before();

create or replace function public.hub_comment_after() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  update hub_tickets set
    comment_count = comment_count + 1,
    updated_at = now(),
    unread_office = unread_office or not new.from_office,
    unread_partner = unread_partner or new.from_office,
    status = case when new.from_office and status = '접수' then '처리중' else status end
  where id = new.ticket_id;
  return null;
end $$;
drop trigger if exists hub_comment_after on public.hub_comments;
create trigger hub_comment_after after insert on public.hub_comments
for each row execute function public.hub_comment_after();

-- 읽음 표시 (트리거의 '새 소식' 처리와 별도)
create or replace function public.hub_mark_read(tid bigint) returns void
language plpgsql security definer set search_path = public as $$
begin
  if hub_is_office() then
    update hub_tickets set unread_office = false where id = tid;
  else
    update hub_tickets set unread_partner = false where id = tid and org_id = hub_my_org();
  end if;
end $$;
revoke all on function public.hub_mark_read(bigint) from public, anon;
grant execute on function public.hub_mark_read(bigint) to authenticated;

-- 보안 규칙: 솔바로(사무실)는 전체, 업체는 자기 회사만
alter table public.hub_orgs enable row level security;
alter table public.hub_members enable row level security;
alter table public.hub_tickets enable row level security;
alter table public.hub_comments enable row level security;

drop policy if exists hub_orgs_read on public.hub_orgs;
create policy hub_orgs_read on public.hub_orgs for select to authenticated
  using (hub_is_office() or id = hub_my_org() or kind = 'office');
drop policy if exists hub_orgs_write on public.hub_orgs;
create policy hub_orgs_write on public.hub_orgs for all to authenticated
  using (hub_is_office()) with check (hub_is_office());

drop policy if exists hub_members_read on public.hub_members;
create policy hub_members_read on public.hub_members for select to authenticated
  using (user_id = auth.uid() or hub_is_office());

drop policy if exists hub_tickets_read on public.hub_tickets;
create policy hub_tickets_read on public.hub_tickets for select to authenticated
  using (hub_is_office() or org_id = hub_my_org());
drop policy if exists hub_tickets_ins on public.hub_tickets;
create policy hub_tickets_ins on public.hub_tickets for insert to authenticated
  with check (hub_is_office() or org_id = hub_my_org());
drop policy if exists hub_tickets_upd on public.hub_tickets;
create policy hub_tickets_upd on public.hub_tickets for update to authenticated
  using (hub_is_office() or org_id = hub_my_org())
  with check (hub_is_office() or org_id = hub_my_org());
drop policy if exists hub_tickets_del on public.hub_tickets;
create policy hub_tickets_del on public.hub_tickets for delete to authenticated
  using (hub_is_office());

drop policy if exists hub_comments_read on public.hub_comments;
create policy hub_comments_read on public.hub_comments for select to authenticated
  using (hub_is_office() or org_id = hub_my_org());
drop policy if exists hub_comments_ins on public.hub_comments;
create policy hub_comments_ins on public.hub_comments for insert to authenticated
  with check (hub_is_office() or exists(select 1 from public.hub_tickets t where t.id = ticket_id and t.org_id = hub_my_org()));

-- 실시간 알림
do $$ begin
  begin alter publication supabase_realtime add table public.hub_tickets; exception when others then null; end;
  begin alter publication supabase_realtime add table public.hub_comments; exception when others then null; end;
end $$;

-- 사진 저장소 (회사 폴더별 접근)
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('hub-photos','hub-photos', false, 10485760, array['image/jpeg','image/png','image/webp','image/gif','image/heic'])
on conflict (id) do nothing;

drop policy if exists hub_photos_read on storage.objects;
create policy hub_photos_read on storage.objects for select to authenticated
  using (bucket_id = 'hub-photos' and (public.hub_is_office() or (storage.foldername(name))[1] = public.hub_my_org()::text));
drop policy if exists hub_photos_ins on storage.objects;
create policy hub_photos_ins on storage.objects for insert to authenticated
  with check (bucket_id = 'hub-photos' and (public.hub_is_office() or (storage.foldername(name))[1] = public.hub_my_org()::text));

-- 유형별 담당자: 담당자마다 맡는 요청 유형 목록
alter table public.hub_staff add column if not exists types text[] not null default '{}';

-- 새 요청이 담당자 없이 들어오면 유형에 맞는 담당자를 자동 배정
create or replace function public.hub_ticket_assign() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if coalesce(new.assignee, '') = '' then
    begin
      select s.name into new.assignee from hub_staff s
       where new.type = any(s.types) order by s.sort limit 1;
    exception when others then
      null;  -- 배정 실패가 요청 등록을 막지 않도록
    end;
    new.assignee := coalesce(new.assignee, '');
  end if;
  return new;
end $$;
revoke all on function public.hub_ticket_assign() from public, anon, authenticated;
drop trigger if exists hub_ticket_assign on public.hub_tickets;
create trigger hub_ticket_assign before insert on public.hub_tickets
for each row execute function public.hub_ticket_assign();

-- 요청 상태를 '처리중'으로 바꾸면 담당자 앞으로 업무보드에 자동 등록 (요청당 한 번)
create or replace function public.hub_ticket_to_board() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  o record;
  k text; s text; chg text;
begin
  begin
    if new.status is distinct from '처리중' or old.status = '처리중' then return new; end if;
    if exists (select 1 from hub_board b where b.ticket_id = new.id) then return new; end if;
    select name, kind into o from hub_orgs where id = new.org_id;
    case new.type
      when '미입고·결품' then k := '미입고·파손'; s := '미입고';
      when '품질클레임'   then k := '미입고·파손'; s := '품질불량';
      when '수량·일자변경' then k := '주문변경';
        s := case when coalesce(new.chg_to, '') ~ '^\d{1,2}/\d{1,2}$' then '날짜변경' else '수량변경' end;
      when '수량변경'     then k := '주문변경';   s := '수량변경';
      when '취소'         then k := '주문변경';   s := '취소';
      when '일자변경'     then k := '주문변경';   s := '날짜변경';
      when '전산변경'     then k := '주문변경';   s := '전산이동';
      when '추가'         then k := '출고요청';   s := '출고준비';
      when '샘플요청'     then k := '샘플';       s := '샘플발송';
      when '입고·물류'    then k := '입고';       s := '정상입고';
      else k := '공지·기타'; s := '기타';
    end case;
    chg := case when coalesce(new.chg_from, '') <> '' or coalesce(new.chg_to, '') <> ''
                then coalesce(nullif(new.chg_from, ''), '?') || ' → ' || coalesce(nullif(new.chg_to, ''), '?') end;
    insert into hub_board (type, sub, item, qty, place, work_date, note, to_name, urgent, author, ticket_id, log)
    values (k, s, coalesce(new.item, ''), coalesce(new.qty, ''), coalesce(new.school, ''),
            coalesce(new.delivery_date, (now() at time zone 'Asia/Seoul')::date),
            '[' || coalesce(o.name, '') || '] ' || concat_ws(' / ', chg, nullif(new.body, '')),
            coalesce(new.assignee, ''), coalesce(new.urgent, false), '자동 등록', new.id,
            jsonb_build_array(jsonb_build_object('at', (extract(epoch from now()) * 1000)::bigint, 'by', '자동 등록', 'what', '처리중 전환으로 자동 등록')));
  exception when others then
    null;  -- 업무보드 등록 실패가 상태 변경을 막지 않도록
  end;
  return new;
end $$;
revoke all on function public.hub_ticket_to_board() from public, anon, authenticated;
drop trigger if exists hub_ticket_to_board on public.hub_tickets;
create trigger hub_ticket_to_board after update of status on public.hub_tickets
for each row execute function public.hub_ticket_to_board();

-- 제조원이 전달받은 샘플요청을 승인(완료)하면 원래 요청한 업체에 바로 통보하고 원래 요청도 완료 처리
create or replace function public.hub_sample_approved() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  p record;
  cid bigint;
begin
  begin
    if new.type is distinct from '샘플요청' or new.parent_id is null
       or new.status is distinct from '완료' or old.status = '완료' then return new; end if;
    select id, status into p from hub_tickets where id = new.parent_id;
    if p.id is null or p.status = '완료' then return new; end if;
    insert into hub_comments (ticket_id, body, author_name, from_office, internal)
    values (p.id, '제조원에서 샘플 요청을 승인했습니다. 준비되는 대로 보내드리겠습니다.', '솔바로 (자동 통보)', true, false)
    returning id into cid;
    update hub_comments set from_office = true where id = cid;
    update hub_tickets set status = '완료', unread_partner = true,
           last_actor_office = true, last_actor_name = '제조원 승인 자동 통보'
     where id = p.id;
  exception when others then
    null;  -- 통보 실패가 제조원의 승인을 막지 않도록
  end;
  return new;
end $$;
revoke all on function public.hub_sample_approved() from public, anon, authenticated;
drop trigger if exists hub_sample_approved on public.hub_tickets;
create trigger hub_sample_approved after update of status on public.hub_tickets
for each row execute function public.hub_sample_approved();

-- 직원 부서, 매입처 담당 직원, 유형별 부서 자동 배정
alter table public.hub_staff add column if not exists dept text not null default '';   -- 관리이사 / 관리팀 / 물류팀 / 영업팀 / 개발
alter table public.hub_orgs add column if not exists staff text not null default '';   -- 매입처 담당 직원 (관리팀)

-- 새 요청 자동 배정: 추가·취소·수량일자변경·품질클레임 → 관리팀(매입처 담당자가 있으면 그 사람),
-- 샘플요청 → 관리이사, 기타 → 미지정(모두 확인), 나머지 → 물류팀
create or replace function public.hub_ticket_assign() returns trigger
language plpgsql security definer set search_path = public as $$
declare s text;
begin
  begin
    if coalesce(new.assignee, '') <> '' then return new; end if;
    if new.type in ('추가', '취소', '수량·일자변경', '수량변경', '일자변경', '품질클레임') then
      select staff into s from hub_orgs where id = new.org_id;
      new.assignee := coalesce(nullif(s, ''), '관리팀');
    elsif new.type = '샘플요청' then
      select name into s from hub_staff where dept = '관리이사' order by sort limit 1;
      new.assignee := coalesce(s, '');
    elsif new.type = '기타' then
      new.assignee := '';
    else
      new.assignee := '물류팀';
    end if;
  exception when others then
    null;
  end;
  return new;
end $$;

-- 회원가입 신청: 계정은 신청할 때 만들어지고, 솔바로가 승인해야 hub_members에 들어가 로그인됨
-- (신청·승인·거절은 hub-admin 함수의 signup / signup_decide 가 처리)
create table if not exists public.hub_signups (
  id bigint generated always as identity primary key,
  user_id uuid not null unique references auth.users(id) on delete cascade,
  login_id text not null unique,
  kind text not null check (kind in ('office','agency','factory')),
  org_name text not null default '',
  biz_no text not null default '',
  name text not null default '',
  phone text not null default '',
  dept text not null default '',
  org_id uuid references public.hub_orgs(id) on delete set null,
  status text not null default 'pending' check (status in ('pending','approved')),
  created_at timestamptz not null default now(),
  decided_at timestamptz,
  decided_by text not null default ''
);
alter table public.hub_signups enable row level security;
revoke all on public.hub_signups from anon;
revoke insert, update, delete on public.hub_signups from authenticated;
grant select on public.hub_signups to authenticated;
drop policy if exists hub_signups_read on public.hub_signups;
create policy hub_signups_read on public.hub_signups for select to authenticated
  using (user_id = auth.uid() or hub_is_office());

-- 계정 관리 함수(hub-admin)가 쓰는 서버 전용 권한: 이 권한이 없으면 최초 관리자 등록·가입 신청이 실패함
grant select, insert on public.hub_orgs to service_role;
grant select, insert on public.hub_members to service_role;
grant select, insert, update on public.hub_signups to service_role;

-- 로그인한 사용자의 표 권한: 이 권한이 없으면 로그인 직후 화면이 멈춤.
-- 누가 어떤 줄을 볼 수 있는지는 위의 보안 규칙(RLS)이 정함 (사무실은 전체, 업체는 자기 회사만).
grant select on public.hub_members to authenticated;
grant select on public.hub_settings to authenticated;
grant select, insert, update, delete on public.hub_orgs to authenticated;
grant select, insert, update, delete on public.hub_tickets to authenticated;
grant select, insert on public.hub_comments to authenticated;

-- 사진뿐 아니라 모든 파일 첨부 (30MB까지)
update storage.buckets set allowed_mime_types = null, file_size_limit = 31457280 where id = 'hub-photos';
-- 공지 첨부 파일
alter table public.hub_notices add column if not exists files text[] not null default '{}';
-- 공지 첨부(notice/ 폴더)는 로그인한 누구나 읽을 수 있음 (올리는 것은 솔바로만: hub_photos_ins)
drop policy if exists hub_photos_notice_read on storage.objects;
create policy hub_photos_notice_read on storage.objects for select to authenticated
  using (bucket_id = 'hub-photos' and (storage.foldername(name))[1] = 'notice');

-- 회사 메일: 메일로 보내기에서 참조·받는 주소로 쓰임. 솔바로(사무실)만 고칠 수 있고, 이 칸만 고칠 수 있음
alter table public.hub_settings add column if not exists company_email text not null default '';
grant update (company_email) on public.hub_settings to authenticated;
drop policy if exists hub_settings_office_update on public.hub_settings;
create policy hub_settings_office_update on public.hub_settings for update to authenticated
  using (hub_is_office()) with check (hub_is_office());

-- 메인관리자: 개인 지정으로 가려진 업무까지 모두 보고 처리하는 직원 (이름으로 지정, 솔바로만 변경)
alter table public.hub_settings add column if not exists main_admin text not null default '';
grant update (main_admin) on public.hub_settings to authenticated;

-- 메인관리자는 '내 이름'이 아니라 로그인 계정(아이디)으로 정함. main_admin 에는 로그인 아이디가 들어감
-- 메인관리자 변경은 지금 메인관리자 계정만 할 수 있음 (비어 있을 때는 솔바로 누구나)
create or replace function public.hub_settings_guard() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.main_admin is distinct from old.main_admin and auth.uid() is not null and old.main_admin <> ''
     and not exists (select 1 from public.hub_members where user_id = auth.uid() and login_id = old.main_admin) then
    raise exception '메인관리자만 메인관리자를 바꿀 수 있습니다.';
  end if;
  return new;
end $$;
revoke all on function public.hub_settings_guard() from public, anon, authenticated;
drop trigger if exists hub_settings_guard on public.hub_settings;
create trigger hub_settings_guard before update on public.hub_settings for each row execute function public.hub_settings_guard();

-- 사무실 대화 읽음 표시: 직원(이름)마다 어디까지 읽었는지
create table if not exists public.hub_chat_reads (
  name text primary key,
  read_at timestamptz not null default now()
);
alter table public.hub_chat_reads enable row level security;
drop policy if exists hub_chat_reads_office on public.hub_chat_reads;
create policy hub_chat_reads_office on public.hub_chat_reads for all to authenticated
  using (hub_is_office()) with check (hub_is_office());
revoke all on public.hub_chat_reads from anon;
grant select, insert, update on public.hub_chat_reads to authenticated;
alter publication supabase_realtime add table public.hub_chat_reads;

-- ============ 지출결의서 전자결재 ============
-- 작성 계정(expense_writers)이 올리면 결재 계정(expense_approver, 대표이사)에게만 전달. 메인관리자는 모두 봄
alter table public.hub_settings add column if not exists expense_approver text not null default '';
alter table public.hub_settings add column if not exists expense_writers text[] not null default '{}';
-- 예) update public.hub_settings set expense_approver='대표이사아이디', expense_writers=array['아이디1','아이디2'] where id=1;

create or replace function public.hub_my_login() returns text
language sql stable security definer set search_path = public as $$
  select login_id from hub_members where user_id = auth.uid()
$$;
create or replace function public.hub_exp_role() returns text
language sql stable security definer set search_path = public as $$
  select case when l is null or not hub_is_office() then ''
              when l = s.expense_approver then 'approver'
              when l = s.main_admin and l = any(s.expense_writers) then 'admin'
              when l = any(s.expense_writers) then 'writer' else '' end
  from hub_settings s, (select hub_my_login() l) x where s.id = 1
$$;
revoke all on function public.hub_my_login() from public, anon;
revoke all on function public.hub_exp_role() from public, anon;
grant execute on function public.hub_my_login() to authenticated;
grant execute on function public.hub_exp_role() to authenticated;

create table if not exists public.hub_expense (
  id bigint generated always as identity primary key,
  no text not null default '',
  title text not null,
  payee text not null default '',
  pay_method text not null default '계좌이체',
  due_date date,
  items jsonb not null default '[]',
  total bigint not null default 0,
  memo text not null default '',
  bank text not null default '', acct text not null default '', holder text not null default '',
  files text[] not null default '{}',
  status text not null default '결재대기' check (status in ('결재대기','승인','반려','지급완료')),
  created_by uuid not null default auth.uid(),
  created_name text not null default '',
  created_at timestamptz not null default now(),
  decided_name text, decided_at timestamptz, reason text not null default '',
  paid_name text, paid_at timestamptz
);
alter table public.hub_expense enable row level security;
revoke all on public.hub_expense from anon;
grant select, insert, update, delete on public.hub_expense to authenticated;
drop policy if exists hub_expense_read on public.hub_expense;
create policy hub_expense_read on public.hub_expense for select to authenticated
  using (hub_exp_role() in ('approver','admin') or (hub_exp_role() = 'writer' and created_by = auth.uid()));
drop policy if exists hub_expense_ins on public.hub_expense;
create policy hub_expense_ins on public.hub_expense for insert to authenticated
  with check (hub_exp_role() <> '' and created_by = auth.uid() and status = '결재대기');
drop policy if exists hub_expense_upd on public.hub_expense;
create policy hub_expense_upd on public.hub_expense for update to authenticated
  using (created_by = auth.uid() and hub_exp_role() <> '' and status in ('결재대기','반려'))
  with check (created_by = auth.uid() and status = '결재대기');
drop policy if exists hub_expense_del on public.hub_expense;
create policy hub_expense_del on public.hub_expense for delete to authenticated
  using (created_by = auth.uid() and hub_exp_role() <> '' and status in ('결재대기','반려'));

-- 문서번호(지결-YYMMDD-NN)와 결재 칸은 서버가 채움
create or replace function public.hub_expense_biu() returns trigger
language plpgsql security definer set search_path = public as $$
declare d text := to_char(now() at time zone 'Asia/Seoul','YYMMDD'); n int;
begin
  if tg_op = 'INSERT' then
    perform pg_advisory_xact_lock(hashtext('hub_expense_no'));
    select coalesce(max(split_part(no,'-',3)::int),0)+1 into n from hub_expense where no like '지결-'||d||'-%';
    new.no := '지결-'||d||'-'||lpad(n::text,2,'0');
    new.status := '결재대기'; new.created_at := now();
    new.decided_name := null; new.decided_at := null; new.reason := ''; new.paid_name := null; new.paid_at := null;
  elsif coalesce(current_setting('hub.exp_fn', true),'') <> '1' then
    new.no := old.no; new.created_by := old.created_by; new.created_name := old.created_name; new.created_at := old.created_at;
    new.status := '결재대기'; new.decided_name := null; new.decided_at := null; new.reason := ''; new.paid_name := null; new.paid_at := null;
  end if;
  return new;
end $$;
revoke all on function public.hub_expense_biu() from public, anon, authenticated;
drop trigger if exists hub_expense_biu on public.hub_expense;
create trigger hub_expense_biu before insert or update on public.hub_expense for each row execute function public.hub_expense_biu();

-- 결재(승인·반려): 결재 계정만
create or replace function public.hub_expense_decide(p_id bigint, p_ok boolean, p_reason text default '') returns void
language plpgsql security definer set search_path = public as $$
declare nm text;
begin
  if hub_exp_role() <> 'approver' then raise exception '결재 권한이 없습니다.'; end if;
  if not p_ok and coalesce(trim(p_reason),'') = '' then raise exception '반려 사유를 적어주세요.'; end if;
  select name into nm from hub_members where user_id = auth.uid();
  perform set_config('hub.exp_fn','1',true);
  update hub_expense set status = case when p_ok then '승인' else '반려' end, decided_name = nm, decided_at = now(), reason = case when p_ok then '' else trim(p_reason) end
   where id = p_id and status = '결재대기';
  if not found then raise exception '이미 결재했거나 없는 문서입니다.'; end if;
end $$;
-- 지급 완료 표시: 작성자 본인, 메인관리자, 결재자
create or replace function public.hub_expense_paid(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare nm text; r text := hub_exp_role();
begin
  if r = '' then raise exception '권한이 없습니다.'; end if;
  select name into nm from hub_members where user_id = auth.uid();
  perform set_config('hub.exp_fn','1',true);
  update hub_expense set status = '지급완료', paid_name = nm, paid_at = now()
   where id = p_id and status = '승인' and (r in ('approver','admin') or created_by = auth.uid());
  if not found then raise exception '승인된 문서만 지급 완료로 바꿀 수 있습니다.'; end if;
end $$;
revoke all on function public.hub_expense_decide(bigint, boolean, text) from public, anon;
revoke all on function public.hub_expense_paid(bigint) from public, anon;
grant execute on function public.hub_expense_decide(bigint, boolean, text) to authenticated;
grant execute on function public.hub_expense_paid(bigint) to authenticated;
alter publication supabase_realtime add table public.hub_expense;

-- 첨부 파일(expense/<작성자 id>/…): 결재자·메인관리자·작성자 본인만
drop policy if exists hub_photos_read on storage.objects;
create policy hub_photos_read on storage.objects for select to authenticated
  using (bucket_id = 'hub-photos' and (storage.foldername(name))[1] <> 'expense'
         and (hub_is_office() or (storage.foldername(name))[1] = (hub_my_org())::text));
drop policy if exists hub_photos_expense_read on storage.objects;
create policy hub_photos_expense_read on storage.objects for select to authenticated
  using (bucket_id = 'hub-photos' and (storage.foldername(name))[1] = 'expense'
         and (hub_exp_role() in ('approver','admin') or (hub_exp_role() = 'writer' and (storage.foldername(name))[2] = auth.uid()::text)));
drop policy if exists hub_photos_ins on storage.objects;
create policy hub_photos_ins on storage.objects for insert to authenticated
  with check (bucket_id = 'hub-photos' and case when (storage.foldername(name))[1] = 'expense'
         then hub_exp_role() <> '' and (storage.foldername(name))[2] = auth.uid()::text
         else hub_is_office() or (storage.foldername(name))[1] = (hub_my_org())::text end);

-- ── 지출결의서 지급처 등록부 (한 번 올린 지급처의 계좌를 기억) ──
create table if not exists public.hub_payees(
  name text primary key check (char_length(name) between 1 and 60),
  bank text not null default '',
  acct text not null default '',
  holder text not null default '',
  updated_at timestamptz not null default now()
);
alter table public.hub_payees enable row level security;
drop policy if exists hub_payees_all on public.hub_payees;
create policy hub_payees_all on public.hub_payees for all to authenticated
  using (public.hub_exp_role() <> '') with check (public.hub_exp_role() <> '');
revoke all on public.hub_payees from anon;
grant select, insert, update, delete on public.hub_payees to authenticated;

-- ── 홍보방: 전체공지 · 홍보 대화방 · 카탈로그/레시피 자료실 · 제품 사양 문의 · 식판 공유 · 개발요청 아이디어 (솔바로 직원과 대리점만) ──
create or replace function public.hub_is_promo() returns boolean
language sql stable security definer set search_path to 'public' as $$
  select exists(select 1 from hub_members m join hub_orgs o on o.id = m.org_id
                where m.user_id = auth.uid() and o.kind in ('office','agency'))
$$;
revoke all on function public.hub_is_promo() from public, anon;
grant execute on function public.hub_is_promo() to authenticated;

create table if not exists public.hub_catalogs(
  id bigint generated always as identity primary key,
  kind text not null default '카탈로그' check (kind in ('카탈로그','레시피')),
  title text not null check (char_length(title) between 1 and 80),
  note text not null default '',
  path text not null,
  size bigint not null default 0,
  pages int not null default 0,
  created_name text not null default '',
  created_at timestamptz not null default now()
);
alter table public.hub_catalogs enable row level security;
create policy hub_catalogs_read on public.hub_catalogs for select to authenticated using (public.hub_is_promo());
create policy hub_catalogs_ins on public.hub_catalogs for insert to authenticated with check (public.hub_is_office());
create policy hub_catalogs_upd on public.hub_catalogs for update to authenticated using (public.hub_is_office()) with check (public.hub_is_office());
create policy hub_catalogs_del on public.hub_catalogs for delete to authenticated using (public.hub_is_office());
revoke all on public.hub_catalogs from anon;
grant select, insert, update, delete on public.hub_catalogs to authenticated;

create table if not exists public.hub_promo_msgs(
  id bigint generated always as identity primary key,
  room text not null default 'spec' check (room in ('notice','talk','spec','tray','idea')),
  body text not null default '' check (char_length(body) <= 2000),
  photo_path text,
  author_name text not null default '',
  org_name text not null default '',
  is_office boolean not null default false,
  user_id uuid not null default auth.uid(),
  created_at timestamptz not null default now()
);
create index if not exists hub_promo_msgs_room_idx on public.hub_promo_msgs(room, created_at);
alter table public.hub_promo_msgs enable row level security;
create policy hub_promo_msgs_read on public.hub_promo_msgs for select to authenticated using (public.hub_is_promo());
-- 전체공지 방은 본사만 글을 올린다
create policy hub_promo_msgs_ins on public.hub_promo_msgs for insert to authenticated
  with check (public.hub_is_promo() and user_id = auth.uid() and (room <> 'notice' or public.hub_is_office()));
create policy hub_promo_msgs_del on public.hub_promo_msgs for delete to authenticated using (user_id = auth.uid() or public.hub_is_office());
revoke all on public.hub_promo_msgs from anon;
grant select, insert, delete on public.hub_promo_msgs to authenticated;

-- 글쓴이의 업체명·본사 여부는 서버가 채운다
create or replace function public.hub_promo_msgs_bi() returns trigger
language plpgsql security definer set search_path to 'public' as $$
begin
  new.user_id := auth.uid();
  select o.name, o.kind = 'office' into new.org_name, new.is_office
    from hub_members m join hub_orgs o on o.id = m.org_id where m.user_id = auth.uid();
  new.created_at := now();
  return new;
end $$;
drop trigger if exists hub_promo_msgs_bi on public.hub_promo_msgs;
create trigger hub_promo_msgs_bi before insert on public.hub_promo_msgs
  for each row execute function public.hub_promo_msgs_bi();

alter publication supabase_realtime add table public.hub_catalogs, public.hub_promo_msgs;

-- 파일: promo/catalog 는 본사만 올리고 지움, promo/chat 은 홍보방 사람 누구나, 읽기는 홍보방 사람 모두. 파일 한도 50MB
create policy hub_photos_promo_read on storage.objects for select to authenticated
  using (bucket_id = 'hub-photos' and (storage.foldername(name))[1] = 'promo' and public.hub_is_promo());
create policy hub_photos_promo_del on storage.objects for delete to authenticated
  using (bucket_id = 'hub-photos' and (storage.foldername(name))[1] = 'promo' and (storage.foldername(name))[2] = 'catalog' and public.hub_is_office());
drop policy if exists hub_photos_ins on storage.objects;
create policy hub_photos_ins on storage.objects for insert to authenticated with check (
  bucket_id = 'hub-photos' and
  case
    when (storage.foldername(name))[1] = 'expense' then (public.hub_exp_role() <> '' and (storage.foldername(name))[2] = (auth.uid())::text)
    when (storage.foldername(name))[1] = 'promo' then (((storage.foldername(name))[2] = 'catalog' and public.hub_is_office()) or ((storage.foldername(name))[2] = 'chat' and public.hub_is_promo()))
    else (public.hub_is_office() or (storage.foldername(name))[1] = (public.hub_my_org())::text)
  end);
update storage.buckets set file_size_limit = 52428800 where id = 'hub-photos';

-- 홍보방: 자료 미리보기 그림, 글 하나에 여러 장 사진
alter table public.hub_catalogs add column if not exists thumb text;
alter table public.hub_promo_msgs add column if not exists photos text[] not null default '{}';

-- 대리점 공통 단가표 (한 벌). 본사가 엑셀로 올리고 고치며, 공개하면 대리점이 본다. 제조원·물류는 볼 수 없다
create table if not exists public.hub_price_sheet(
  id int primary key default 1 check (id = 1),
  title text not null default '',
  sheets jsonb not null default '[]'::jsonb,
  shared boolean not null default false,
  updated_name text not null default '',
  updated_at timestamptz not null default now()
);
insert into public.hub_price_sheet(id) values (1) on conflict do nothing;
alter table public.hub_price_sheet enable row level security;
create policy hub_price_read on public.hub_price_sheet for select to authenticated
  using (public.hub_is_office() or (shared and public.hub_is_promo()));
create policy hub_price_upd on public.hub_price_sheet for update to authenticated
  using (public.hub_is_office()) with check (public.hub_is_office());
revoke all on public.hub_price_sheet from anon;
grant select, update on public.hub_price_sheet to authenticated;
alter publication supabase_realtime add table public.hub_price_sheet;

-- 단가 작업(원가 포함): 지정된 로그인 아이디만 보고 고친다. 본사 다른 직원·메인관리자도 볼 수 없다
alter table public.hub_settings add column if not exists price_workers text[] not null default '{}';
-- update public.hub_settings set price_workers = array['아이디1','아이디2','아이디3'];

create or replace function public.hub_price_worker() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select public.hub_my_login() = any(price_workers) from hub_settings limit 1), false)
$$;
revoke all on function public.hub_price_worker() from public, anon;
grant execute on function public.hub_price_worker() to authenticated;

create or replace function public.hub_settings_guard_pw() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.price_workers is distinct from old.price_workers and auth.uid() is not null
     and not coalesce(public.hub_my_login() = nullif(old.main_admin,''), false) then
    raise exception '단가작업 권한은 메인관리자만 바꿀 수 있습니다.';
  end if;
  return new;
end $$;
drop trigger if exists hub_settings_guard_pw on public.hub_settings;
create trigger hub_settings_guard_pw before update on public.hub_settings
  for each row execute function public.hub_settings_guard_pw();

create table if not exists public.hub_price_work(
  id int primary key default 1 check (id = 1),
  title text not null default '',
  sheets jsonb not null default '[]'::jsonb,
  updated_name text not null default '',
  updated_at timestamptz not null default now()
);
insert into public.hub_price_work(id) values (1) on conflict do nothing;
alter table public.hub_price_work enable row level security;
create policy hub_pwork_read on public.hub_price_work for select to authenticated using (public.hub_price_worker());
create policy hub_pwork_upd on public.hub_price_work for update to authenticated
  using (public.hub_price_worker()) with check (public.hub_price_worker());
revoke all on public.hub_price_work from anon, public;
grant select, update on public.hub_price_work to authenticated;
alter publication supabase_realtime add table public.hub_price_work;

-- 칸 하나만 고친다 (여럿이 동시에 고쳐도 서로 덮어쓰지 않게)
create or replace function public.hub_pw_cell(p_s int, p_r int, p_c int, p_v jsonb, p_who text) returns void
language plpgsql set search_path = public as $$
declare sh jsonb; rw jsonb;
begin
  if not public.hub_price_worker() then raise exception '권한이 없습니다.'; end if;
  if p_s < 0 or p_r < 0 or p_c < 0 or p_c > 300 or jsonb_typeof(p_v) not in ('string','number') then raise exception '잘못된 값입니다.'; end if;
  select sheets into sh from hub_price_work where id = 1 for update;
  rw := sh->p_s->'rows'->p_r;
  if rw is null then raise exception '줄이 없습니다. 새로고침해 주세요.'; end if;
  while jsonb_array_length(rw) <= p_c loop rw := rw || '""'::jsonb; end loop;
  rw := jsonb_set(rw, array[p_c::text], p_v);
  update hub_price_work set sheets = jsonb_set(sh, array[p_s::text,'rows',p_r::text], rw),
    updated_name = coalesce(p_who,''), updated_at = now() where id = 1;
end $$;

-- 줄 추가(add: p_r 아래에) · 삭제(del)
create or replace function public.hub_pw_row(p_s int, p_r int, p_op text, p_who text) returns void
language plpgsql set search_path = public as $$
declare sh jsonb; hd int;
begin
  if not public.hub_price_worker() then raise exception '권한이 없습니다.'; end if;
  select sheets into sh from hub_price_work where id = 1 for update;
  if p_s < 0 or p_r < 0 or sh->p_s->'rows'->p_r is null then raise exception '줄이 없습니다. 새로고침해 주세요.'; end if;
  hd := coalesce((sh->p_s->>'head')::int, 0);
  if p_op = 'add' then
    sh := jsonb_insert(sh, array[p_s::text,'rows',p_r::text], '[]'::jsonb, true);
  elsif p_op = 'del' then
    if p_r = hd then raise exception '제목 줄은 지울 수 없습니다.'; end if;
    sh := sh #- array[p_s::text,'rows',p_r::text];
    if p_r < hd then sh := jsonb_set(sh, array[p_s::text,'head'], to_jsonb(hd - 1)); end if;
  else raise exception '잘못된 요청입니다.'; end if;
  sh := jsonb_set(sh, array[p_s::text,'merges'], '[]'::jsonb);
  update hub_price_work set sheets = sh, updated_name = coalesce(p_who,''), updated_at = now() where id = 1;
end $$;
revoke all on function public.hub_pw_cell(int,int,int,jsonb,text), public.hub_pw_row(int,int,text,text) from public, anon;
grant execute on function public.hub_pw_cell(int,int,int,jsonb,text), public.hub_pw_row(int,int,text,text) to authenticated;

-- 단가작업 권한 열은 로그인한 사용자가 고칠 수 있게 하되, 위 트리거가 메인관리자만 통과시킨다
grant update (price_workers) on public.hub_settings to authenticated;

-- 개발자 계정: 본사 계정 가운데 '업체 화면으로 보기'를 쓸 수 있는 로그인 아이디 (DB 에서만 바꿈)
alter table public.hub_settings add column if not exists developers text[] not null default '{}';

-- 메인관리자 계정은 지정하지 않아도 단가작업을 보고 고칠 수 있다
create or replace function public.hub_price_worker() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select public.hub_my_login() = any(price_workers) or public.hub_my_login() = nullif(main_admin,'') from hub_settings limit 1), false)
$$;

-- 직원 공지: 업무보드에서 본사 직원끼리만 보는 공지 (target='office'). 읽기 정책상 본사 계정만 볼 수 있음
alter table hub_notices drop constraint if exists hub_notices_target_check;
alter table hub_notices add constraint hub_notices_target_check check (target in ('all','agency','factory','logistics','org','office'));

-- 근태 신청서: 본사 직원이 신청 → 관리이사(leave_director) 승인 → 대표이사(leave_ceo) 최종 승인
alter table public.hub_settings add column if not exists leave_director text not null default '';
alter table public.hub_settings add column if not exists leave_ceo text not null default '';
update public.hub_settings set leave_ceo = expense_approver where id = 1 and leave_ceo = '';
grant update (leave_director, leave_ceo) on public.hub_settings to authenticated;

create or replace function public.hub_settings_guard_pw() returns trigger
language plpgsql security definer set search_path to 'public' as $$
begin
  if auth.uid() is not null and not coalesce(public.hub_my_login() = nullif(old.main_admin,''), false) then
    if new.price_workers is distinct from old.price_workers then raise exception '단가작업 권한은 메인관리자만 바꿀 수 있습니다.'; end if;
    if new.leave_director is distinct from old.leave_director or new.leave_ceo is distinct from old.leave_ceo then raise exception '근태 결재자는 메인관리자만 바꿀 수 있습니다.'; end if;
  end if;
  return new;
end $$;

create or replace function public.hub_leave_role() returns text
language sql stable security definer set search_path to 'public' as $$
  select case when not hub_is_office() then ''
              when hub_my_login() = nullif(s.leave_ceo,'') then 'ceo'
              when hub_my_login() = nullif(s.leave_director,'') then 'director'
              when hub_my_login() = nullif(s.main_admin,'') then 'admin'
              else 'staff' end
    from hub_settings s where s.id = 1
$$;
revoke all on function public.hub_leave_role() from public, anon;
grant execute on function public.hub_leave_role() to authenticated;

create table if not exists public.hub_leave (
  id bigserial primary key,
  no text not null default '',
  created_by uuid not null default auth.uid(),
  writer_name text not null default '',
  dept text not null default '',
  kind text not null default '연차' check (kind in ('연차','반차','조퇴','외출','출장','병가','결근','기타')),
  contact text not null default '',
  date_from date not null,
  date_to date not null,
  days numeric not null default 1,
  time_note text not null default '',
  reason text not null default '',
  status text not null default '결재대기' check (status in ('결재대기','이사승인','승인','반려')),
  dir_name text not null default '', dir_at timestamptz,
  ceo_name text not null default '', ceo_at timestamptz,
  reject_reason text not null default '', rejected_by text not null default '',
  created_at timestamptz not null default now(),
  check (date_to >= date_from)
);
alter table public.hub_leave enable row level security;
revoke all on public.hub_leave from anon;
grant select, insert, update, delete on public.hub_leave to authenticated;
grant usage, select on sequence public.hub_leave_id_seq to authenticated;
drop policy if exists hub_leave_read on public.hub_leave;
create policy hub_leave_read on public.hub_leave for select to authenticated
  using (hub_leave_role() in ('ceo','director','admin') or (hub_leave_role() = 'staff' and created_by = auth.uid()));
drop policy if exists hub_leave_ins on public.hub_leave;
create policy hub_leave_ins on public.hub_leave for insert to authenticated
  with check (hub_leave_role() <> '' and created_by = auth.uid());
drop policy if exists hub_leave_upd on public.hub_leave;
create policy hub_leave_upd on public.hub_leave for update to authenticated
  using (hub_leave_role() <> '' and created_by = auth.uid() and (status in ('결재대기','반려') or (status = '이사승인' and hub_leave_role() = 'director')))
  with check (created_by = auth.uid());
drop policy if exists hub_leave_del on public.hub_leave;
create policy hub_leave_del on public.hub_leave for delete to authenticated
  using (hub_leave_role() <> '' and created_by = auth.uid() and (status in ('결재대기','반려') or (status = '이사승인' and hub_leave_role() = 'director')));

-- 문서번호를 매기고, 결재 함수를 거치지 않은 저장은 결재 칸을 비워 처음 단계로 돌림 (직접 승인 상태로 바꿀 수 없게)
create or replace function public.hub_leave_biu() returns trigger
language plpgsql security definer set search_path to 'public' as $$
declare d text; n int;
begin
  if tg_op = 'INSERT' then
    d := to_char(now() at time zone 'Asia/Seoul','YYMMDD');
    perform pg_advisory_xact_lock(hashtext('hub_leave_no'));
    select coalesce(max(split_part(no,'-',3)::int),0)+1 into n from hub_leave where no like '근태-'||d||'-%';
    new.no := '근태-'||d||'-'||n; new.created_at := now();
  else
    new.no := old.no; new.created_by := old.created_by; new.created_at := old.created_at;
  end if;
  if coalesce(current_setting('hub.leave_fn', true),'') <> '1' and auth.uid() is not null then
    new.status := '결재대기'; new.dir_name := ''; new.dir_at := null; new.ceo_name := ''; new.ceo_at := null; new.reject_reason := ''; new.rejected_by := '';
    if hub_leave_role() = 'director' then
      new.status := '이사승인'; new.dir_at := now();
      select coalesce(name,'') into new.dir_name from hub_members where user_id = auth.uid();
    end if;
  end if;
  return new;
end $$;
revoke all on function public.hub_leave_biu() from public, anon, authenticated;
drop trigger if exists hub_leave_biu on public.hub_leave;
create trigger hub_leave_biu before insert or update on public.hub_leave for each row execute function public.hub_leave_biu();

create or replace function public.hub_leave_decide(p_id bigint, p_ok boolean, p_reason text default '') returns void
language plpgsql security definer set search_path to 'public' as $$
declare r text := hub_leave_role(); nm text; s text;
begin
  if r not in ('director','ceo') then raise exception '결재 권한이 없습니다.'; end if;
  if not p_ok and coalesce(trim(p_reason),'') = '' then raise exception '반려 사유를 적어주세요.'; end if;
  select status into s from hub_leave where id = p_id for update;
  if s is null then raise exception '없는 문서입니다.'; end if;
  if not ((r = 'director' and s = '결재대기') or (r = 'ceo' and s = '이사승인')) then
    raise exception '지금 결재할 차례가 아니거나 이미 결재한 문서입니다.';
  end if;
  select coalesce(name,'') into nm from hub_members where user_id = auth.uid();
  perform set_config('hub.leave_fn','1',true);
  if r = 'director' then
    update hub_leave set status = case when p_ok then '이사승인' else '반려' end, dir_name = case when p_ok then nm else '' end, dir_at = case when p_ok then now() end,
           reject_reason = case when p_ok then '' else trim(p_reason) end, rejected_by = case when p_ok then '' else '관리이사' end where id = p_id;
  else
    update hub_leave set status = case when p_ok then '승인' else '반려' end, ceo_name = case when p_ok then nm else '' end, ceo_at = case when p_ok then now() end,
           reject_reason = case when p_ok then '' else trim(p_reason) end, rejected_by = case when p_ok then '' else '대표이사' end where id = p_id;
  end if;
  perform set_config('hub.leave_fn','',true);
end $$;
revoke all on function public.hub_leave_decide(bigint, boolean, text) from public, anon;
grant execute on function public.hub_leave_decide(bigint, boolean, text) to authenticated;
alter publication supabase_realtime add table public.hub_leave;

-- 개발자 계정(hub_settings.developers)은 메인관리자처럼 본사의 모든 내용을 봄. 설정(권한·결재자·개발자 목록)은 메인관리자만 바꿈
create or replace function public.hub_leave_role() returns text
language sql stable security definer set search_path to 'public' as $$
  select case when not hub_is_office() then ''
              when hub_my_login() = nullif(s.leave_ceo,'') then 'ceo'
              when hub_my_login() = nullif(s.leave_director,'') then 'director'
              when hub_my_login() = nullif(s.main_admin,'') or hub_my_login() = any(s.developers) then 'admin'
              else 'staff' end
    from hub_settings s where s.id = 1
$$;
create or replace function public.hub_exp_role() returns text
language sql stable security definer set search_path to 'public' as $$
  select case when l is null or not hub_is_office() then ''
              when l = s.expense_approver then 'approver'
              when l = s.main_admin and l = any(s.expense_writers) then 'admin'
              when l = any(s.developers) then 'admin'
              when l = any(s.expense_writers) then 'writer' else '' end
  from hub_settings s, (select hub_my_login() l) x where s.id = 1
$$;
create or replace function public.hub_price_worker() returns boolean
language sql stable security definer set search_path to 'public' as $$
  select coalesce((select public.hub_my_login() = any(price_workers) or public.hub_my_login() = nullif(main_admin,'') or (public.hub_is_office() and public.hub_my_login() = any(developers)) from hub_settings limit 1), false)
$$;
create or replace function public.hub_settings_guard_pw() returns trigger
language plpgsql security definer set search_path to 'public' as $$
begin
  if auth.uid() is not null and not coalesce(public.hub_my_login() = nullif(old.main_admin,''), false) then
    if new.price_workers is distinct from old.price_workers then raise exception '단가작업 권한은 메인관리자만 바꿀 수 있습니다.'; end if;
    if new.leave_director is distinct from old.leave_director or new.leave_ceo is distinct from old.leave_ceo then raise exception '근태 결재자는 메인관리자만 바꿀 수 있습니다.'; end if;
    if new.developers is distinct from old.developers then raise exception '개발자 계정은 메인관리자만 바꿀 수 있습니다.'; end if;
  end if;
  return new;
end $$;

-- 홍보방: 동영상 홍보 방 추가
alter table public.hub_promo_msgs drop constraint if exists hub_promo_msgs_room_check;
alter table public.hub_promo_msgs add constraint hub_promo_msgs_room_check check (room in ('notice','talk','spec','tray','idea','video'));

-- 동영상 홍보: 동영상마다 붙는 글 (본사 영업팀·개발자만 고침)
alter table public.hub_promo_msgs add column if not exists caps jsonb not null default '{}'::jsonb;
create or replace function public.hub_promo_cap_ok() returns boolean
language sql stable security definer set search_path to 'public' as $$
  select public.hub_is_office() and (
    exists(select 1 from hub_members m join hub_staff s on s.name = m.name where m.user_id = auth.uid() and s.dept = '영업팀')
    or coalesce((select public.hub_my_login() = any(developers) from hub_settings limit 1), false))
$$;
create or replace function public.hub_promo_cap(p_id bigint, p_key text, p_text text) returns void
language plpgsql security definer set search_path to 'public' as $$
begin
  if not public.hub_promo_cap_ok() then raise exception '동영상 글은 본사 영업팀만 고칠 수 있습니다.'; end if;
  if p_key is null or length(p_key) = 0 or length(p_key) > 400 then raise exception '잘못된 요청입니다.'; end if;
  update hub_promo_msgs set caps = caps || jsonb_build_object(p_key, left(coalesce(p_text,''), 500))
   where id = p_id and room = 'video';
  if not found then raise exception '글을 찾지 못했습니다.'; end if;
end $$;
revoke all on function public.hub_promo_cap(bigint,text,text) from public, anon;
revoke all on function public.hub_promo_cap_ok() from public, anon;
grant execute on function public.hub_promo_cap(bigint,text,text) to authenticated;
grant execute on function public.hub_promo_cap_ok() to authenticated;

-- 동영상 홍보: 한 글에 올린 동영상 중 하나만 지우기 (올린 사람·본사)
create or replace function public.hub_promo_item_del(p_id bigint, p_key text) returns void
language plpgsql security definer set search_path to 'public' as $$
declare r hub_promo_msgs; ph text[]; b text;
begin
  select * into r from hub_promo_msgs where id = p_id and room = 'video';
  if not found then raise exception '글을 찾지 못했습니다.'; end if;
  if not (r.user_id = auth.uid() or public.hub_is_office()) then raise exception '지울 권한이 없습니다.'; end if;
  if p_key is null or length(p_key) = 0 or length(p_key) > 400 then raise exception '잘못된 요청입니다.'; end if;
  ph := coalesce(r.photos, '{}'); b := coalesce(r.body, '');
  if ph = '{}' and r.photo_path is not null then ph := array[r.photo_path]; end if;
  if p_key ~ '^yt:[A-Za-z0-9_-]{11}$' then
    b := btrim(regexp_replace(b, '\S*' || substr(p_key, 4) || '\S*', '', 'g'));
  else
    ph := array_remove(ph, p_key);
  end if;
  if coalesce(array_length(ph, 1), 0) = 0 and b !~ '(youtube\.com|youtu\.be)' then
    delete from hub_promo_msgs where id = p_id;
  else
    update hub_promo_msgs set photos = ph, photo_path = ph[1], body = b, caps = caps - p_key where id = p_id;
  end if;
end $$;
revoke all on function public.hub_promo_item_del(bigint,text) from public, anon;
grant execute on function public.hub_promo_item_del(bigint,text) to authenticated;

-- 직원 공지 읽음: 계정·이름별로 서버에 남겨 PC·휴대폰 어느 쪽에서 읽어도 함께 읽음 처리
create table if not exists public.hub_snt_reads (
  login text not null,
  name text not null default '',
  notice_id bigint not null references public.hub_notices(id) on delete cascade,
  read_at timestamptz not null default now(),
  primary key (login, name, notice_id)
);
alter table public.hub_snt_reads enable row level security;
drop policy if exists hub_snt_reads_office on public.hub_snt_reads;
create policy hub_snt_reads_office on public.hub_snt_reads for all to authenticated
  using (hub_is_office()) with check (hub_is_office());
revoke all on public.hub_snt_reads from anon, authenticated;
grant select, insert, update, delete on public.hub_snt_reads to authenticated;
-- alter publication supabase_realtime add table public.hub_snt_reads;

-- 푸시 알림(앱을 닫아도 새 소식 알림·아이콘 숫자): 표 hub_push_cfg, hub_push_subs 와
-- 함수 hub_push_sub, hub_push_names, hub_push_fire, 트리거 hub_push_ticket/board/notice/chat 은
-- Supabase 마이그레이션 'hub_push' 에 들어 있고, 알림 발송은 서버 기능(Edge Function) 'hub-push' 가 맡는다.

-- 일일업무보고: 표 hub_daily_reports 와 함수 hub_dr_role, hub_dr_build, hub_dr_make_today, hub_dr_read, hub_dr_cron,
-- 매일 18:00·23:55(한국 시간) 예약 작업 hub_dr_evening, hub_dr_close 는 Supabase 마이그레이션 'hub_daily_reports' 에 들어 있다.

-- ============================================================
-- 2026-12-30 보안 점검 (migration hub_security_hardening_20261230)
-- · hub_settings_guard_pw: 본사 직원 누구나 메인관리자·지출 결재자/작성자를 바꾸거나 테스트 모드를 켤 수 있던 것을 막음.
--   main_admin·price_workers·leave_*·developers 는 메인관리자만, expense_approver·expense_writers 는 메인관리자와 개발자만.
--   test_mode 는 항상 false 로 고정 (테스트 모드 폐지).
-- · hub_test_* 정책(비로그인 접근) 모두 삭제. anon 은 hub_settings 읽기만 남김.
--   사이트가 새 버전으로 올라간 뒤에는 anon 이 읽는 열도 id, test_mode, company_email 로 좁힘.
-- · 트리거 함수와 hub_test() 는 API 로 부를 수 없게 execute 회수. hub_bsum/hub_tsum/sb_wht/sb_exp_clean_* 는 search_path 고정.
-- · Edge Function hub-admin v5: 본사 계정 만들기·비밀번호 바꾸기·지우기·가입 승인은 메인관리자와 개발자만.
-- ============================================================

-- 2026-12-30 지정 대화 서버 보호 (migration hub_office_msgs_private_rls)
-- hub_office_msgs.user_id (기본값 auth.uid()) 추가. hub_chat_can_see(mentions, body, author_name, user_id):
-- 지정이 없거나 '@전체' 면 본사 전원, 지정 대화는 보낸 사람·지정된 사람(이름은 띄어쓰기 무시, 포함 비교)·메인관리자·개발자만.
-- 정책: hub_office_msgs_read / _ins / _upd / _del (기존 hub_office_msgs_office 대체).

-- 2026-12-30 지출결의서·근태 신청서 알림 (migration hub_push_expense_leave)
-- hub_push_to_logins(logins, uid, title, body, go): 아이디나 사용자 번호로 직원 이름을 찾아 hub_push_fire 로 알림.
-- hub_push_expense (hub_expense insert / update of status): 결재대기 -> 결재자(expense_approver), 승인·반려 -> 작성자. 지급완료는 알림 없음.
-- hub_push_leave (hub_leave insert / update of status): 결재대기 -> 관리이사(leave_director), 이사승인 -> 대표이사(leave_ceo), 승인·반려 -> 신청자.

-- ============================================================
-- 솔바로 ERP 1단계 (발주 접수) — migration erp_stage1_tables, erp_mail_cron
-- 표: erp_mails(받은 메일·파일), erp_lines(주문 줄), erp_po(제조원 발주서),
--     erp_makers(제조원 정보), erp_item_maker(품목→제조원), erp_stock(재고), erp_cfg(메일함 읽은 위치)
-- 모두 RLS hub_is_office() — 본사 계정만. 비공개 보관함 erp-mail(원본 메일) 도 본사만.
-- Edge Function erp-mail: 회사 메일함(IMAP)에서 제목에 발주/원장/명세서/주문이 든 메일만 읽어 보관.
--   읽음 표시를 바꾸지 않고(PEEK, EXAMINE) 지우지 않음. 비밀값 ERP_IMAP_USER / ERP_IMAP_PASS 필요.
-- erp_mail_fire(): pg_cron 'erp_mail_fetch' 가 10분마다 호출 (x-hub-secret 으로 인증).
-- 화면은 erp-sian/ (아직 저장소에 올리지 않음).

-- ============================================================
-- 대리점 직접 주문 — migration erp_agency_orders
-- erp_mails.org_id 추가. 대리점은 erp_* 표를 직접 못 보고 아래 함수로만 넣고 본다(모두 security definer).
--   erp_order_org(p_org)            : 대리점 계정은 자기 업체, 본사 계정은 고른 대리점
--   erp_order_submit(p_lines,p_memo,p_org) : 주문 넣기 (품목·수량>0·납품일 오늘 이후, 300줄까지) → erp_mails(source 'hub') + erp_lines
--   erp_my_orders(p_org)            : 내 업체가 보낸 주문(90일), 제조원 정보는 주지 않음
--   erp_order_cancel(p_mail,p_org)  : 제조원 발주 전의 내 주문만 취소
--   erp_item_list(p_org)            : 품목 이름 도우미
-- Edge Function erp-photo: 카톡 사진을 AI로 읽어 주문 줄로 돌려줌(본사만, 저장은 화면에서 사람이 확인 후).

-- migration erp_admin_dev_only: ERP 표·보관함은 erp_can()(메인관리자·개발자)만. hub_settings.erp_agency_open 을 true 로 바꾸기 전에는 대리점 주문하기가 닫혀 있다(메뉴도 안 보임).

-- migration erp_push_agency_order: erp_mails 에 source=hub 주문이 들어오면 erp_push_order() 가 메인관리자·개발자에게 알림.

-- ============================================================
-- ERP 메일 연결 설정 (2026-12-31, migration erp_mail_account)
-- erp_mail_acct(id=1, host, login, pass, updated_name, updated_at): RLS 켬 + 정책 없음 → 화면에서는 읽을 수 없고 서버 함수(erp-mail)만 읽는다.
-- erp_mail_info()  : 서버 주소·아이디·비밀번호 유무만 돌려줌 (erp_can)
-- erp_mail_set(p_host,p_user,p_pass) : 저장. 비밀번호를 비우면 기존 값 유지. 계정이 바뀌면 erp_cfg 의 읽은 위치를 초기화 (erp_can)
-- erp_mail_clear() : 연결 끊기 (erp_can)
-- 서버 함수 erp-mail v2: 위 표의 계정을 먼저 쓰고 없으면 비밀값(ERP_IMAP_*)을 쓴다. 화면에서 부를 때 권한은 erp_can.
-- ============================================================

-- ============================================================
-- ERP PDF 읽기 (2026-12-31)
-- erp_mails.ledger jsonb (migration erp_mail_ledger_json): PDF 거래원장을 AI가 읽은 결과. 엑셀 원장은 원본을 다시 읽으므로 비어 있음.
-- 서버 함수 erp-photo v3: 사진과 함께 PDF(pdfs)도 받는다. mode "ledger" 는 거래원장을 거래 줄로 돌려준다. 권한은 erp_can.
-- ============================================================

-- ============================================================
-- AI 사용 횟수 기록 (2027-01-01, migration hub_ai_log)
-- hub_ai_log(at, kind report|erp|ledger, who, tok_in, tok_out): RLS 켬, 정책 없음(함수로만 쓴다).
-- hub_ai_note(p_kind, p_in, p_out): ERP 화면이 AI를 부른 뒤 한 줄 남김 (erp_can).
-- hub_dr_ai_save: 일일업무보고를 저장할 때 'report' 한 줄을 함께 남김.
-- hub_ai_usage(): 이번 달·오늘·지난달 횟수와 토큰 합계 (개발자 계정만, migration hub_ai_usage_dev_only). 관리 화면 "이번 달 AI로 읽은 횟수"가 쓴다.
-- ============================================================

-- ============================================================
-- ERP 품목 등록·단가 관리 (2027-01-01, migration erp_items)
-- erp_items(code, category, name, spec, unit, origin, maker, storage, shelf, box_qty, status,
--           cost 매입가, p_agency 대리점가, p_bidder 업체가, p_school 학교가, price_at, memo)
-- RLS: erp_can() 인 계정만 읽고 씀. ERP 화면의 "품목 등록", "단가 관리"가 쓴다.
-- 서버 함수 erp-photo v4: 학교와 함께 적힌 업체는 입찰업체(bidder)로 돌려준다.
-- ============================================================

-- ============================================================
-- ERP 매입처·상품정보 연결 (2027-01-01, migration erp_items_link)
-- erp_makers + full_name, owner, biz_no, addr, send_how, src_name(쓰던 전산의 관리상호)
-- erp_items  + deadline(발주마감), tax(부가세), descr(식품설명); code 는 쓰던 전산 코드 그대로(빈 값 말고는 겹칠 수 없음)
-- erp_lines  + code : 주문 줄에 이어 둔 솔바로 품목 코드
-- 자료: 매입처 155곳(+상품에만 있던 8곳), 상품 1,988개를 ERP 화면의 엑셀 올리기로 넣음
-- ============================================================

-- ============================================================
-- ERP 주문 줄 ↔ 솔바로 품목 자동 연결 (2027-01-01, migration erp_item_link)
-- erp_item_link(item, spec, code, how user|ai, note, at) PK(item,spec), RLS erp_can()
--   주문서 품명·규격마다 이어 둔 품목 코드. code 가 빈 값이면 AI가 찾아봤지만 확실하지 않아 잇지 않은 것(note 에 이유와 후보).
-- 서버 함수 erp-match v1: 발주가능 품목 목록(코드·품명·규격·단위·원산지·보관·매입처, 단가 제외)에서 주문에 맞는 품목을 찾는다.
-- erp_lines_bak_link: 자동 연결 전 주문 줄의 제조원·코드 백업(2027-01-01). 문제없으면 지워도 됨.
-- ============================================================

-- ============================================================
-- 현황보드 '전산 반영' → ERP (2027-01-01, migration hub_ticket_to_erp)
-- hub_tickets 의 handling 이 'system' 으로 바뀌면(대리점이 올린 수량·일자변경 요청만) 트리거 hub_ticket_to_erp 가
-- erp_mails(source='board', msg_key='board:<요청 번호>') 와 erp_lines(kind='change', due=바뀐 날, due0=원래 납품일, qty/qty0, memo='현황보드 #번호 …') 를 넣는다.
-- ERP 화면이 같은 납품일에서 대리점·품목이 맞는 주문 줄이 하나뿐이면 그 줄을 바꿔 보여 주고, 아니면 '원래 발주 못 찾음'으로 올린다.
-- ============================================================
-- 업무보드 '전산(ERP) 반영 완료' 체크도 같은 길로 넘긴다 (migration hub_board_erp_to_erp, _fix).
-- hub_board(주문변경 · 수량변경/날짜변경)의 erp 가 true 로 바뀌면 트리거 hub_board_to_erp 가 erp_put_change() 를 부른다.
-- 요청에 이어진 업무는 그 요청 내용으로(msg_key 'board:<요청 번호>'), 직접 적은 업무는 메모의 "[업체] A → B" 를 읽어('wb:<업무 번호>') 넣는다.
-- 체크를 풀면 아직 제조원 발주에 안 들어간 변경 줄은 지운다. hub_ticket_to_erp 도 erp_put_change() 를 쓰고 업체 종류를 가리지 않는다.

-- 주문하기 품목 인식 (2027-01-01, migrations erp_goods_for_orders, erp_goods_list_json)
-- erp_goods_list(p_org) → jsonb [{code,name,spec,unit}] : 발주가능 품목만. 단가·매입처는 내주지 않는다.
-- erp_order_submit 은 줄마다 code 를 받아, 발주가능 품목이면 erp_lines.code 와 maker 를 함께 넣는다.

-- 거래명세표 (2027-01-01, migration erp_cfg_biz): erp_cfg.biz jsonb 에 공급자(솔바로) 등록번호·상호·대표·주소·업태·종목·전화·팩스를 둔다.

-- erp_goods_list: 주문하기 화면에 원산지·보관도 보이도록 origin, storage 를 함께 준다 (값·매입처는 여전히 주지 않음)

-- migration erp_items_partner_price: erp_items + p_partner(제휴출고가). 품목 등록 화면은 쓰던 전산의 상품정보 엑셀과 같은 칸 순서로 모두 보여 준다

-- edge function erp-match v2: 기본 품목 규칙 추가. 주문이 일반 품명에 원산지 정도만 밝혔으면 그 원산지의 기본 품목을 고른다(예: 콩나물 + 무농약·국산 → 국산콩나물). 기본 품목이 없으면 전처럼 사람이 고르게 둔다

-- migration erp_cfg_match_rules: erp_cfg.match_rules(담당자가 정한 품목별 규칙, 한 줄에 하나). erp-match v3 가 지시문 뒤에 덧붙여 쓴다. 예: 용도 없는 3kg 두부 → 그 원산지의 부침용 두부
