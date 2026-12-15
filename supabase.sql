-- =========================================================
-- IPIRANGA CRM · estrutura do banco (rodar 1x no SQL Editor)
-- =========================================================

-- ---------- PERFIS ----------
create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  nome text not null default '',
  email text,
  papel text not null default 'corretor' check (papel in ('diretor','corretor')),
  ativo boolean not null default false,
  criado timestamptz not null default now()
);

-- Primeiro usuário cadastrado vira Diretor ativo; os demais entram como Corretor aguardando aprovação
create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
declare primeiro boolean;
begin
  select not exists(select 1 from public.profiles) into primeiro;
  insert into public.profiles(id, nome, email, papel, ativo)
  values (new.id,
          coalesce(new.raw_user_meta_data->>'nome', split_part(new.email,'@',1)),
          new.email,
          case when primeiro then 'diretor' else 'corretor' end,
          primeiro);
  return new;
end $$;
drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function public.handle_new_user();

create or replace function public.is_ativo() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select ativo from public.profiles where id = auth.uid()), false)
$$;
create or replace function public.is_diretor() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select ativo and papel = 'diretor' from public.profiles where id = auth.uid()), false)
$$;

-- ---------- IMÓVEIS (compartilhado) ----------
create table if not exists public.imoveis (
  id uuid primary key default gen_random_uuid(),
  codigo text,
  titulo text not null,
  tipo text,
  finalidade text default 'Venda',
  bairro text,
  endereco text,
  valor numeric,
  quartos int, suites int, vagas int, area numeric,
  status text not null default 'Disponível',
  proprietario text,
  tel_proprietario text,
  obs text,
  criado_por uuid references public.profiles(id) default auth.uid(),
  criado timestamptz not null default now(),
  atualizado timestamptz not null default now()
);

-- ---------- LEADS ----------
create table if not exists public.leads (
  id uuid primary key default gen_random_uuid(),
  corretor_id uuid not null references public.profiles(id) default auth.uid(),
  nome text not null,
  tel text,
  etapa text not null default 'novo',
  origem text,
  data date,
  hora text,
  busca text,
  notas jsonb not null default '[]'::jsonb,
  imovel_id uuid references public.imoveis(id) on delete set null,
  criado timestamptz not null default now(),
  atualizado timestamptz not null default now()
);
create index if not exists leads_corretor_idx on public.leads(corretor_id);

-- ---------- FINANCEIRO ----------
create table if not exists public.financeiro (
  id uuid primary key default gen_random_uuid(),
  tipo text not null check (tipo in ('pagar','receber')),
  descricao text not null,
  categoria text,
  valor numeric not null default 0,
  vencimento date,
  pago boolean not null default false,
  pago_em date,
  corretor_id uuid references public.profiles(id) on delete set null,
  imovel_id uuid references public.imoveis(id) on delete set null,
  obs text,
  criado_por uuid references public.profiles(id) default auth.uid(),
  criado timestamptz not null default now()
);

-- ---------- SEGURANÇA (RLS) ----------
alter table public.profiles   enable row level security;
alter table public.imoveis    enable row level security;
alter table public.leads      enable row level security;
alter table public.financeiro enable row level security;

-- perfis: cada um vê o próprio; ativos veem a equipe; só diretor altera
drop policy if exists p_sel on public.profiles;
create policy p_sel on public.profiles for select to authenticated
  using (id = auth.uid() or public.is_ativo());
drop policy if exists p_upd on public.profiles;
create policy p_upd on public.profiles for update to authenticated
  using (public.is_diretor()) with check (public.is_diretor());
drop policy if exists p_del on public.profiles;
create policy p_del on public.profiles for delete to authenticated
  using (public.is_diretor() and id <> auth.uid());

-- imóveis: todos ativos veem, cadastram e editam; só diretor exclui
drop policy if exists i_sel on public.imoveis;
create policy i_sel on public.imoveis for select to authenticated using (public.is_ativo());
drop policy if exists i_ins on public.imoveis;
create policy i_ins on public.imoveis for insert to authenticated with check (public.is_ativo());
drop policy if exists i_upd on public.imoveis;
create policy i_upd on public.imoveis for update to authenticated using (public.is_ativo()) with check (public.is_ativo());
drop policy if exists i_del on public.imoveis;
create policy i_del on public.imoveis for delete to authenticated using (public.is_diretor());

-- leads: corretor só os dele; diretor todos
drop policy if exists l_sel on public.leads;
create policy l_sel on public.leads for select to authenticated
  using (public.is_diretor() or (public.is_ativo() and corretor_id = auth.uid()));
drop policy if exists l_ins on public.leads;
create policy l_ins on public.leads for insert to authenticated
  with check (public.is_diretor() or (public.is_ativo() and corretor_id = auth.uid()));
drop policy if exists l_upd on public.leads;
create policy l_upd on public.leads for update to authenticated
  using (public.is_diretor() or (public.is_ativo() and corretor_id = auth.uid()))
  with check (public.is_diretor() or (public.is_ativo() and corretor_id = auth.uid()));
drop policy if exists l_del on public.leads;
create policy l_del on public.leads for delete to authenticated
  using (public.is_diretor() or (public.is_ativo() and corretor_id = auth.uid()));

-- financeiro: diretor tudo; corretor só vê os lançamentos marcados com o nome dele (comissões)
drop policy if exists f_sel on public.financeiro;
create policy f_sel on public.financeiro for select to authenticated
  using (public.is_diretor() or (public.is_ativo() and corretor_id = auth.uid()));
drop policy if exists f_ins on public.financeiro;
create policy f_ins on public.financeiro for insert to authenticated with check (public.is_diretor());
drop policy if exists f_upd on public.financeiro;
create policy f_upd on public.financeiro for update to authenticated using (public.is_diretor()) with check (public.is_diretor());
drop policy if exists f_del on public.financeiro;
create policy f_del on public.financeiro for delete to authenticated using (public.is_diretor());

-- ---------- TEMPO REAL (TV atualiza sozinha) ----------
do $$ begin
  begin alter publication supabase_realtime add table public.leads;      exception when others then null; end;
  begin alter publication supabase_realtime add table public.imoveis;    exception when others then null; end;
  begin alter publication supabase_realtime add table public.financeiro; exception when others then null; end;
end $$;

-- ---------- PERMISSÕES (Supabase novo vem trancado) ----------
grant usage on schema public to authenticated;
grant select, insert, update, delete on public.profiles, public.leads, public.imoveis, public.financeiro to authenticated;
grant execute on function public.is_ativo(), public.is_diretor() to authenticated;

-- ---------- CAMPOS DA IMPORTAÇÃO DO SISTEMA ANTIGO ----------
alter table public.imoveis add column if not exists origem_id text;
alter table public.imoveis add column if not exists descricao text;
alter table public.imoveis add column if not exists fotos jsonb not null default '[]'::jsonb;
alter table public.leads   add column if not exists origem_id text;
alter table public.leads   add column if not exists responsavel_origem text;
create unique index if not exists imoveis_origem_uk on public.imoveis(origem_id);
create unique index if not exists leads_origem_uk   on public.leads(origem_id);
-- Papel GERENTE: vê e gerencia os leads dos corretores (e os próprios); não vê financeiro nem leads de diretores
alter table public.profiles drop constraint if exists profiles_papel_check;
alter table public.profiles add constraint profiles_papel_check check (papel in ('diretor','gerente','corretor'));

create or replace function public.is_gerente() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select ativo and papel = 'gerente' from public.profiles where id = auth.uid()), false)
$$;
create or replace function public.papel_de(uid uuid) returns text
language sql stable security definer set search_path = public as $$
  select papel from public.profiles where id = uid
$$;
grant execute on function public.is_gerente(), public.papel_de(uuid) to authenticated;

-- leads: diretor tudo · dono vê os seus · gerente vê os dos corretores
drop policy if exists l_sel on public.leads;
create policy l_sel on public.leads for select to authenticated using (
  public.is_diretor() or (public.is_ativo() and corretor_id = auth.uid())
  or (public.is_gerente() and public.papel_de(corretor_id) = 'corretor'));
drop policy if exists l_ins on public.leads;
create policy l_ins on public.leads for insert to authenticated with check (
  public.is_diretor() or (public.is_ativo() and corretor_id = auth.uid())
  or (public.is_gerente() and public.papel_de(corretor_id) = 'corretor'));
drop policy if exists l_upd on public.leads;
create policy l_upd on public.leads for update to authenticated
  using (public.is_diretor() or (public.is_ativo() and corretor_id = auth.uid())
         or (public.is_gerente() and public.papel_de(corretor_id) = 'corretor'))
  with check (public.is_diretor() or (public.is_ativo() and corretor_id = auth.uid())
         or (public.is_gerente() and public.papel_de(corretor_id) = 'corretor'));
drop policy if exists l_del on public.leads;
create policy l_del on public.leads for delete to authenticated using (
  public.is_diretor() or (public.is_ativo() and corretor_id = auth.uid())
  or (public.is_gerente() and public.papel_de(corretor_id) = 'corretor'));

-- financeiro: gerente não vê nada
drop policy if exists f_sel on public.financeiro;
create policy f_sel on public.financeiro for select to authenticated using (
  public.is_diretor() or (public.is_ativo() and corretor_id = auth.uid() and not public.is_gerente()));

-- ---------- WHATSAPP DOS USUÁRIOS ----------
alter table public.profiles add column if not exists whatsapp text;
create or replace function public.set_meu_whatsapp(numero text) returns void
language sql security definer set search_path = public as $$
  update public.profiles set whatsapp = numero where id = auth.uid()
$$;
grant execute on function public.set_meu_whatsapp(text) to authenticated;

-- ---------- LOCALIZAÇÃO DOS IMÓVEIS ----------
alter table public.imoveis add column if not exists cep text;
alter table public.imoveis add column if not exists condominio text;
alter table public.imoveis add column if not exists regiao text;
alter table public.imoveis add column if not exists lat double precision;
alter table public.imoveis add column if not exists lng double precision;
-- Privacidade entre diretores: cada diretor vê só os próprios leads e o próprio financeiro
create or replace function public.pode_ver_lead(dono uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select (public.is_ativo() and dono = auth.uid())
      or (public.is_diretor() and coalesce(public.papel_de(dono),'') <> 'diretor')
      or (public.is_gerente() and public.papel_de(dono) = 'corretor')
$$;
grant execute on function public.pode_ver_lead(uuid) to authenticated;

drop policy if exists l_sel on public.leads;
create policy l_sel on public.leads for select to authenticated using (public.pode_ver_lead(corretor_id));
drop policy if exists l_ins on public.leads;
create policy l_ins on public.leads for insert to authenticated with check (public.pode_ver_lead(corretor_id));
drop policy if exists l_upd on public.leads;
create policy l_upd on public.leads for update to authenticated
  using (public.pode_ver_lead(corretor_id)) with check (public.pode_ver_lead(corretor_id));
drop policy if exists l_del on public.leads;
create policy l_del on public.leads for delete to authenticated using (public.pode_ver_lead(corretor_id));

-- financeiro: cada diretor só vê e mexe no que ele lançou; corretor vê as comissões dele
drop policy if exists f_sel on public.financeiro;
create policy f_sel on public.financeiro for select to authenticated using (
  (public.is_diretor() and (criado_por = auth.uid() or corretor_id = auth.uid()))
  or (public.is_ativo() and corretor_id = auth.uid() and not public.is_gerente()));
drop policy if exists f_ins on public.financeiro;
create policy f_ins on public.financeiro for insert to authenticated with check (public.is_diretor() and criado_por = auth.uid());
drop policy if exists f_upd on public.financeiro;
create policy f_upd on public.financeiro for update to authenticated
  using (public.is_diretor() and criado_por = auth.uid()) with check (public.is_diretor() and criado_por = auth.uid());
drop policy if exists f_del on public.financeiro;
create policy f_del on public.financeiro for delete to authenticated using (public.is_diretor() and criado_por = auth.uid());

-- um diretor não pode alterar nem bloquear outro diretor
drop policy if exists p_upd on public.profiles;
create policy p_upd on public.profiles for update to authenticated
  using (public.is_diretor() and (id = auth.uid() or public.papel_de(id) <> 'diretor'))
  with check (public.is_diretor());
-- Diretor geral (João): vê tudo. Outros diretores: veem tudo, menos leads e financeiro do diretor geral
alter table public.profiles add column if not exists master boolean not null default false;
update public.profiles set master = true
 where id = (select id from public.profiles where papel = 'diretor' order by criado limit 1);

create or replace function public.is_master(uid uuid default auth.uid()) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select master and ativo from public.profiles where id = uid), false)
$$;
grant execute on function public.is_master(uuid) to authenticated;

create or replace function public.pode_ver_lead(dono uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select public.is_master()
      or (public.is_ativo() and dono = auth.uid())
      or (public.is_diretor() and not public.is_master(dono))
      or (public.is_gerente() and public.papel_de(dono) = 'corretor')
$$;

drop policy if exists f_sel on public.financeiro;
create policy f_sel on public.financeiro for select to authenticated using (
  public.is_master()
  or (public.is_diretor() and not public.is_master(criado_por))
  or (public.is_ativo() and corretor_id = auth.uid() and not public.is_gerente()));
drop policy if exists f_ins on public.financeiro;
create policy f_ins on public.financeiro for insert to authenticated with check (public.is_diretor() and criado_por = auth.uid());
drop policy if exists f_upd on public.financeiro;
create policy f_upd on public.financeiro for update to authenticated
  using (public.is_master() or (public.is_diretor() and not public.is_master(criado_por)))
  with check (public.is_master() or (public.is_diretor() and not public.is_master(criado_por)));
drop policy if exists f_del on public.financeiro;
create policy f_del on public.financeiro for delete to authenticated
  using (public.is_master() or (public.is_diretor() and not public.is_master(criado_por)));

drop policy if exists p_upd on public.profiles;
create policy p_upd on public.profiles for update to authenticated
  using (public.is_master() or (public.is_diretor() and (id = auth.uid() or public.papel_de(id) <> 'diretor')))
  with check (public.is_master() or (public.is_diretor() and not master));

select nome, email, papel, master from public.profiles where papel = 'diretor';
-- MÓDULO DE VENDAS
create table if not exists public.vendas (
  id uuid primary key default gen_random_uuid(),
  lead_id uuid references public.leads(id) on delete set null,
  imovel_id uuid references public.imoveis(id) on delete set null,
  imovel_desc text,
  corretor_id uuid not null references public.profiles(id),
  cliente text,
  tipo text not null default 'Venda',
  valor numeric not null default 0,
  data date not null default current_date,
  comissao_pct numeric,
  comissao numeric,
  obs text,
  criado_por uuid references public.profiles(id) default auth.uid(),
  criado timestamptz not null default now()
);
alter table public.vendas enable row level security;
grant select, insert, update, delete on public.vendas to authenticated;

-- mesma regra dos leads: quem vê o corretor vê a venda; corretor registra as dele; só diretor/gerente edita ou cancela
drop policy if exists v_sel on public.vendas;
create policy v_sel on public.vendas for select to authenticated using (public.pode_ver_lead(corretor_id));
drop policy if exists v_ins on public.vendas;
create policy v_ins on public.vendas for insert to authenticated with check (public.pode_ver_lead(corretor_id));
drop policy if exists v_upd on public.vendas;
create policy v_upd on public.vendas for update to authenticated
  using ((public.is_diretor() or public.is_gerente()) and public.pode_ver_lead(corretor_id))
  with check ((public.is_diretor() or public.is_gerente()) and public.pode_ver_lead(corretor_id));
drop policy if exists v_del on public.vendas;
create policy v_del on public.vendas for delete to authenticated
  using (public.is_diretor() and public.pode_ver_lead(corretor_id));

do $$ begin
  begin alter publication supabase_realtime add table public.vendas; exception when others then null; end;
end $$;
-- REGRAS DE COMISSÃO
alter table public.profiles add column if not exists creci_definitivo boolean not null default false;
alter table public.profiles add column if not exists split_pct numeric;  -- opcional: % especial de um corretor
alter table public.vendas add column if not exists comissao_corretor numeric;
alter table public.vendas add column if not exists pct_corretor numeric;
alter table public.vendas add column if not exists comissao_gerente numeric;
alter table public.vendas add column if not exists gerente_id uuid references public.profiles(id);
alter table public.vendas add column if not exists comissao_ipiranga numeric;
alter table public.vendas add column if not exists comissao_diretor boolean not null default false;

-- ---------- LIGA LANÇAMENTOS À VENDA ----------
alter table public.financeiro add column if not exists venda_id uuid references public.vendas(id) on delete set null;
-- Financeiro: diretor geral tudo · diretor (menos o do geral) · gerente vê repasses dele e dos corretores · corretor só os dele
drop policy if exists f_sel on public.financeiro;
create policy f_sel on public.financeiro for select to authenticated using (
  public.is_master()
  or (public.is_diretor() and not public.is_master(criado_por))
  or (public.is_ativo() and corretor_id = auth.uid())
  or (public.is_gerente() and public.papel_de(corretor_id) = 'corretor'));
-- PERFIL SECRETÁRIA + MÓDULO CAPTAÇÃO
alter table public.profiles drop constraint if exists profiles_papel_check;
alter table public.profiles add constraint profiles_papel_check check (papel in ('diretor','gerente','secretaria','corretor'));

create or replace function public.is_secretaria() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select ativo and papel = 'secretaria' from public.profiles where id = auth.uid()), false)
$$;
grant execute on function public.is_secretaria() to authenticated;

-- secretária vê/cadastra leads dos corretores e do gerente (como o gerente)
create or replace function public.pode_ver_lead(dono uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select public.is_master()
      or (public.is_ativo() and dono = auth.uid())
      or (public.is_diretor() and not public.is_master(dono))
      or (public.is_gerente() and public.papel_de(dono) = 'corretor')
      or (public.is_secretaria() and public.papel_de(dono) in ('corretor','gerente'))
$$;

create table if not exists public.captacoes (
  id uuid primary key default gen_random_uuid(),
  link text, titulo text, tipo text, valor numeric, bairro text, quartos int, area numeric,
  proprietario text, tel text, texto text,
  status text not null default 'novo',
  data date,
  notas jsonb not null default '[]'::jsonb,
  imovel_id uuid references public.imoveis(id) on delete set null,
  responsavel_id uuid references public.profiles(id) default auth.uid(),
  criado timestamptz not null default now(),
  atualizado timestamptz not null default now()
);
alter table public.captacoes enable row level security;
grant select, insert, update, delete on public.captacoes to authenticated;
drop policy if exists c_all on public.captacoes;
drop policy if exists c_sel on public.captacoes;
create policy c_sel on public.captacoes for select to authenticated using (public.is_diretor() or public.is_gerente() or public.is_secretaria());
drop policy if exists c_ins on public.captacoes;
create policy c_ins on public.captacoes for insert to authenticated with check (public.is_diretor() or public.is_gerente() or public.is_secretaria());
drop policy if exists c_upd on public.captacoes;
create policy c_upd on public.captacoes for update to authenticated
  using (public.is_diretor() or public.is_gerente() or public.is_secretaria())
  with check (public.is_diretor() or public.is_gerente() or public.is_secretaria());
drop policy if exists c_del on public.captacoes;
create policy c_del on public.captacoes for delete to authenticated using (public.is_diretor() or responsavel_id = auth.uid());
do $$ begin
  begin alter publication supabase_realtime add table public.captacoes; exception when others then null; end;
end $$;
-- FOTOS: pasta pública "fotos" no Storage
insert into storage.buckets (id, name, public) values ('fotos', 'fotos', true) on conflict (id) do update set public = true;
drop policy if exists "fotos_envio" on storage.objects;
create policy "fotos_envio" on storage.objects for insert to authenticated with check (bucket_id = 'fotos' and public.is_ativo());
drop policy if exists "fotos_apagar" on storage.objects;
create policy "fotos_apagar" on storage.objects for delete to authenticated using (bucket_id = 'fotos' and (owner = auth.uid() or public.is_diretor()));
-- ROLETA DE LEADS
create table if not exists public.campanhas (
  id uuid primary key default gen_random_uuid(),
  nome text not null,
  origem text,
  ativa boolean not null default true,
  participantes uuid[] not null default '{}',
  pausados uuid[] not null default '{}',
  ponteiro int not null default 0,
  criado_por uuid references public.profiles(id) default auth.uid(),
  criado timestamptz not null default now()
);
alter table public.campanhas enable row level security;
grant select, insert, update, delete on public.campanhas to authenticated;
drop policy if exists cp_sel on public.campanhas;
create policy cp_sel on public.campanhas for select to authenticated using (public.is_diretor() or public.is_gerente() or public.is_secretaria());
drop policy if exists cp_ins on public.campanhas;
create policy cp_ins on public.campanhas for insert to authenticated with check (public.is_diretor() or public.is_gerente() or public.is_secretaria());
drop policy if exists cp_upd on public.campanhas;
create policy cp_upd on public.campanhas for update to authenticated
  using (public.is_diretor() or public.is_gerente() or public.is_secretaria())
  with check (public.is_diretor() or public.is_gerente() or public.is_secretaria());
drop policy if exists cp_del on public.campanhas;
create policy cp_del on public.campanhas for delete to authenticated using (public.is_diretor());

alter table public.leads add column if not exists campanha_id uuid references public.campanhas(id) on delete set null;

-- Sorteia o próximo da fila (em rodízio, pulando pausados e bloqueados) e já cria o lead para ele
create or replace function public.distribuir_lead(cid uuid, p_nome text, p_tel text default null, p_busca text default null, p_obs text default null)
returns json language plpgsql security definer set search_path = public as $$
declare c public.campanhas; lista uuid[]; n int; escolhido uuid; novo uuid;
begin
  if not (public.is_diretor() or public.is_gerente() or public.is_secretaria()) then raise exception 'Sem permissão para distribuir leads'; end if;
  select * into c from public.campanhas where id = cid for update;
  if not found then raise exception 'Campanha não encontrada'; end if;
  if not c.ativa then raise exception 'Campanha pausada'; end if;
  select array_agg(x order by ord) into lista
    from unnest(c.participantes) with ordinality as t(x, ord)
    join public.profiles p on p.id = t.x
   where p.ativo and not (t.x = any(c.pausados));
  n := coalesce(array_length(lista, 1), 0);
  if n = 0 then raise exception 'Nenhum corretor ativo na fila desta campanha'; end if;
  escolhido := lista[(c.ponteiro % n) + 1];
  update public.campanhas set ponteiro = ponteiro + 1 where id = cid;
  insert into public.leads (corretor_id, nome, tel, etapa, origem, busca, data, campanha_id, notas)
  values (escolhido, coalesce(nullif(trim(p_nome), ''), 'Lead sem nome'), p_tel, 'novo', coalesce(c.origem, c.nome), p_busca, current_date, cid,
          jsonb_build_array(jsonb_build_object('t', '🎯 Recebido pela roleta: ' || c.nome || coalesce(E'\n' || nullif(p_obs, ''), ''),
                                               'em', floor(extract(epoch from now()) * 1000), 'por', 'Roleta')))
  returning id into novo;
  return json_build_object('lead_id', novo, 'corretor_id', escolhido);
end $$;
grant execute on function public.distribuir_lead(uuid, text, text, text, text) to authenticated;

do $$ begin
  begin alter publication supabase_realtime add table public.campanhas; exception when others then null; end;
end $$;

-- ---------- CAPTADOR DO IMÓVEL ----------
alter table public.imoveis add column if not exists captador_id uuid references public.profiles(id) on delete set null;
alter table public.imoveis add column if not exists captador_nome text;
-- SITE PÚBLICO: vitrine de imóveis disponíveis (sem dados do proprietário) + formulário que vira lead
create or replace view public.site_imoveis as
  select id, codigo, titulo, tipo, finalidade, bairro, condominio, regiao, valor, quartos, suites, vagas, area,
         descricao, fotos, round(lat::numeric, 3)::float8 as lat, round(lng::numeric, 3)::float8 as lng, criado
    from public.imoveis
   where status = 'Disponível';
grant select on public.site_imoveis to anon, authenticated;

create or replace function public.site_lead(p_nome text, p_tel text, p_email text default null, p_msg text default null, p_codigo text default null)
returns json language plpgsql security definer set search_path = public as $$
declare v_imo public.imoveis; v_camp public.campanhas; lista uuid[]; n int; v_cor uuid; v_id uuid; v_txt text;
begin
  if length(coalesce(trim(p_nome), '')) < 2 or length(regexp_replace(coalesce(p_tel, ''), '\D', '', 'g')) < 10 then raise exception 'dados inválidos'; end if;
  if length(coalesce(p_msg, '')) > 2000 or length(p_nome) > 120 then raise exception 'texto muito longo'; end if;
  -- evita duplicado/robô: mesmo telefone nos últimos 10 minutos
  if exists (select 1 from public.leads where regexp_replace(coalesce(tel, ''), '\D', '', 'g') = regexp_replace(p_tel, '\D', '', 'g') and criado > now() - interval '10 minutes')
    then return json_build_object('ok', true, 'repetido', true); end if;
  if p_codigo is not null then select * into v_imo from public.imoveis where codigo = p_codigo or id::text = p_codigo limit 1; end if;
  -- roleta da campanha de origem "Site" (se existir e estiver ativa); senão vai para o diretor geral
  select * into v_camp from public.campanhas where ativa and (origem = 'Site' or nome ilike 'site%') order by criado limit 1 for update;
  if found then
    select array_agg(x order by ord) into lista from unnest(v_camp.participantes) with ordinality as t(x, ord)
      join public.profiles p on p.id = t.x where p.ativo and not (t.x = any(v_camp.pausados));
    n := coalesce(array_length(lista, 1), 0);
    if n > 0 then v_cor := lista[(v_camp.ponteiro % n) + 1]; update public.campanhas set ponteiro = ponteiro + 1 where id = v_camp.id; end if;
  end if;
  if v_cor is null then select id into v_cor from public.profiles where master and ativo order by criado limit 1; end if;
  if v_cor is null then select id into v_cor from public.profiles where papel = 'diretor' and ativo order by criado limit 1; end if;
  v_txt := '🌐 Contato pelo site' || coalesce(E'\nImóvel: ' || v_imo.codigo || ' – ' || v_imo.titulo, '') || coalesce(E'\nE-mail: ' || nullif(p_email, ''), '') || coalesce(E'\n' || nullif(p_msg, ''), '');
  insert into public.leads (corretor_id, nome, tel, etapa, origem, busca, data, imovel_id, campanha_id, notas)
  values (v_cor, trim(p_nome), trim(p_tel), 'novo', 'Site', v_imo.titulo, current_date, v_imo.id, v_camp.id,
          jsonb_build_array(jsonb_build_object('t', v_txt, 'em', floor(extract(epoch from now()) * 1000), 'por', 'Site')))
  returning id into v_id;
  return json_build_object('ok', true);
end $$;
revoke all on function public.site_lead(text, text, text, text, text) from public;
grant execute on function public.site_lead(text, text, text, text, text) to anon, authenticated;

-- IMPORTAÇÃO DE VENDAS DA JETIMOB (evita duplicar)
alter table public.vendas add column if not exists origem_id text;
create unique index if not exists vendas_origem_id_key on public.vendas (origem_id);

-- ÁREA DO TERRENO (além da área construída)
alter table public.imoveis add column if not exists area_terreno numeric;
create or replace view public.site_imoveis as
  select id, codigo, titulo, tipo, finalidade, bairro, condominio, regiao, valor, quartos, suites, vagas, area,
         descricao, fotos, round(lat::numeric, 3)::float8 as lat, round(lng::numeric, 3)::float8 as lng, criado, area_terreno
    from public.imoveis where status = 'Disponível';
grant select on public.site_imoveis to anon, authenticated;
-- TEMPO DE ATENDIMENTO: alerta em 15 min e repasse automático da roleta em 30 min
alter table public.leads add column if not exists atribuido_em timestamptz default now();
alter table public.leads add column if not exists atendido_em timestamptz;
alter table public.leads add column if not exists repasses int not null default 0;
-- leads que já existem contam como atendidos (o relógio vale só daqui pra frente)
update public.leads set atendido_em = coalesce(atualizado, criado, now()) where atendido_em is null;

create or replace function public.leads_atribuicao() returns trigger language plpgsql as $$
begin
  if tg_op = 'INSERT' then
    new.atribuido_em := now();
    -- importado, criado pelo próprio corretor ou já fora de "novo" = já atendido
    if new.origem_id is not null or new.corretor_id = auth.uid() or new.etapa <> 'novo' then
      new.atendido_em := now();
    else
      new.atendido_em := null;
    end if;
  elsif new.corretor_id is distinct from old.corretor_id then
    new.atribuido_em := now();
    new.atendido_em := case when new.corretor_id = auth.uid() then now() else null end;
  elsif old.atendido_em is null and (auth.uid() = new.corretor_id or new.etapa <> 'novo') then
    new.atendido_em := now();  -- o corretor mexeu no lead
  end if;
  return new;
end $$;
drop trigger if exists trg_leads_atribuicao on public.leads;
create trigger trg_leads_atribuicao before insert or update on public.leads
  for each row execute function public.leads_atribuicao();

-- repassa para o próximo da roleta o lead parado (seg a sáb, 8h às 20h; no máximo 2 repasses)
create or replace function public.repassar_leads_parados() returns int
language plpgsql security definer set search_path = public as $$
declare
  agora timestamp := now() at time zone 'America/Sao_Paulo';
  abre timestamptz := (date_trunc('day', now() at time zone 'America/Sao_Paulo') + interval '8 hours') at time zone 'America/Sao_Paulo';
  l record; c public.campanhas; lista uuid[]; n int; prox uuid; tot int := 0;
begin
  if extract(isodow from agora) = 7 or extract(hour from agora) < 8 or extract(hour from agora) >= 20 then return 0; end if;
  for l in select * from public.leads
           where etapa = 'novo' and atendido_em is null and campanha_id is not null and repasses < 2
             and greatest(atribuido_em, abre) < now() - interval '30 minutes'
           for update skip locked loop
    select * into c from public.campanhas where id = l.campanha_id and ativa for update;
    if not found then continue; end if;
    select array_agg(x order by ord) into lista
      from unnest(c.participantes) with ordinality as t(x, ord)
      join public.profiles p on p.id = t.x
     where p.ativo and not (t.x = any(coalesce(c.pausados, '{}'))) and t.x <> l.corretor_id;
    n := coalesce(array_length(lista, 1), 0);
    if n = 0 then continue; end if;
    prox := lista[(c.ponteiro % n) + 1];
    update public.campanhas set ponteiro = ponteiro + 1 where id = c.id;
    update public.leads set corretor_id = prox, repasses = repasses + 1, atualizado = now(),
      notas = notas || jsonb_build_array(jsonb_build_object(
        't', '↪️ Repassado automaticamente: ' || coalesce((select nome from public.profiles where id = l.corretor_id), '?') || ' não atendeu em 30 min',
        'em', floor(extract(epoch from now()) * 1000), 'por', 'Roleta'))
     where id = l.id;
    tot := tot + 1;
  end loop;
  return tot;
end $$;
revoke all on function public.repassar_leads_parados() from public, anon, authenticated;

-- roda sozinho a cada 5 minutos
create extension if not exists pg_cron;
select cron.unschedule('repassar-leads-parados') where exists (select 1 from cron.job where jobname = 'repassar-leads-parados');
select cron.schedule('repassar-leads-parados', '*/5 * * * *', 'select public.repassar_leads_parados()');
-- TEMPO DE ATENDIMENTO v2: 15 min, só seg a sex das 8h às 19h
create or replace function public.minutos_uteis(a timestamptz, b timestamptz) returns int
language plpgsql stable as $$
declare t timestamp := a at time zone 'America/Sao_Paulo'; fim timestamp := b at time zone 'America/Sao_Paulo';
  d date; ini timestamp; fe timestamp; tot interval := '0'; i int := 0;
begin
  while t < fim and i < 400 loop
    d := t::date;
    if extract(isodow from d) <= 5 then
      ini := greatest(t, d + time '08:00'); fe := least(fim, d + time '19:00');
      if fe > ini then tot := tot + (fe - ini); end if;
    end if;
    t := (d + 1)::timestamp; i := i + 1;
  end loop;
  return floor(extract(epoch from tot) / 60);
end $$;

create or replace function public.repassar_leads_parados() returns int
language plpgsql security definer set search_path = public as $$
declare
  agora timestamp := now() at time zone 'America/Sao_Paulo';
  l record; c public.campanhas; lista uuid[]; n int; prox uuid; tot int := 0;
begin
  if extract(isodow from agora) > 5 or agora::time < time '08:00' or agora::time >= time '19:00' then return 0; end if;
  for l in select * from public.leads
           where etapa = 'novo' and atendido_em is null and campanha_id is not null and repasses < 2
             and public.minutos_uteis(atribuido_em, now()) >= 15
           for update skip locked loop
    select * into c from public.campanhas where id = l.campanha_id and ativa for update;
    if not found then continue; end if;
    select array_agg(x order by ord) into lista
      from unnest(c.participantes) with ordinality as t(x, ord)
      join public.profiles p on p.id = t.x
     where p.ativo and not (t.x = any(coalesce(c.pausados, '{}'))) and t.x <> l.corretor_id;
    n := coalesce(array_length(lista, 1), 0);
    if n = 0 then continue; end if;
    prox := lista[(c.ponteiro % n) + 1];
    update public.campanhas set ponteiro = ponteiro + 1 where id = c.id;
    update public.leads set corretor_id = prox, repasses = repasses + 1, atualizado = now(),
      notas = notas || jsonb_build_array(jsonb_build_object(
        't', '↪️ Repassado automaticamente: ' || coalesce((select nome from public.profiles where id = l.corretor_id), '?') || ' não atendeu em 15 min',
        'em', floor(extract(epoch from now()) * 1000), 'por', 'Roleta'))
     where id = l.id;
    tot := tot + 1;
  end loop;
  return tot;
end $$;
revoke all on function public.repassar_leads_parados() from public, anon, authenticated;
-- REPASSE AUTOMÁTICO COMPLETO (pode rodar mais de uma vez sem problema)
alter table public.leads add column if not exists atribuido_em timestamptz default now();
alter table public.leads add column if not exists atendido_em timestamptz;
alter table public.leads add column if not exists repasses int not null default 0;
alter table public.campanhas add column if not exists padrao boolean not null default false;

create or replace function public.leads_atribuicao() returns trigger language plpgsql as $$
begin
  if tg_op = 'INSERT' then
    new.atribuido_em := now();
    if new.origem_id is not null or new.corretor_id = auth.uid() or new.etapa <> 'novo' then new.atendido_em := now();
    else new.atendido_em := null; end if;
  elsif new.corretor_id is distinct from old.corretor_id then
    new.atribuido_em := now();
    new.atendido_em := case when new.corretor_id = auth.uid() then now() else null end;
  elsif old.atendido_em is null and (auth.uid() = new.corretor_id or new.etapa <> 'novo') then
    new.atendido_em := now();
  end if;
  return new;
end $$;
drop trigger if exists trg_leads_atribuicao on public.leads;
create trigger trg_leads_atribuicao before insert or update on public.leads
  for each row execute function public.leads_atribuicao();

create or replace function public.minutos_uteis(a timestamptz, b timestamptz) returns int
language plpgsql stable as $$
declare t timestamp := a at time zone 'America/Sao_Paulo'; fim timestamp := b at time zone 'America/Sao_Paulo';
  d date; ini timestamp; fe timestamp; tot interval := '0'; i int := 0;
begin
  while t < fim and i < 400 loop
    d := t::date;
    if extract(isodow from d) <= 5 then
      ini := greatest(t, d + time '08:00'); fe := least(fim, d + time '19:00');
      if fe > ini then tot := tot + (fe - ini); end if;
    end if;
    t := (d + 1)::timestamp; i := i + 1;
  end loop;
  return floor(extract(epoch from tot) / 60);
end $$;

-- lead da campanha usa a fila da campanha; lead sem campanha usa a roleta marcada como padrão
create or replace function public.repassar_leads_parados() returns int
language plpgsql security definer set search_path = public as $$
declare
  agora timestamp := now() at time zone 'America/Sao_Paulo';
  l record; c public.campanhas; lista uuid[]; n int; prox uuid; tot int := 0;
begin
  if extract(isodow from agora) > 5 or agora::time < time '08:00' or agora::time >= time '19:00' then return 0; end if;
  for l in select * from public.leads
           where etapa = 'novo' and atendido_em is null and corretor_id is not null and repasses < 2
             and public.minutos_uteis(atribuido_em, now()) >= 15
           for update skip locked loop
    c := null;
    if l.campanha_id is not null then
      select * into c from public.campanhas where id = l.campanha_id and ativa for update;
    end if;
    if c.id is null then
      select * into c from public.campanhas where padrao and ativa order by criado limit 1 for update;
    end if;
    if c.id is null then continue; end if;
    select array_agg(x order by ord) into lista
      from unnest(c.participantes) with ordinality as t(x, ord)
      join public.profiles p on p.id = t.x
     where p.ativo and not (t.x = any(coalesce(c.pausados, '{}'))) and t.x <> l.corretor_id;
    n := coalesce(array_length(lista, 1), 0);
    if n = 0 then continue; end if;
    prox := lista[(c.ponteiro % n) + 1];
    update public.campanhas set ponteiro = ponteiro + 1 where id = c.id;
    update public.leads set corretor_id = prox, repasses = repasses + 1, atualizado = now(),
      notas = notas || jsonb_build_array(jsonb_build_object(
        't', '↪️ Repassado automaticamente (' || c.nome || '): ' || coalesce((select nome from public.profiles where id = l.corretor_id), '?') || ' não atendeu em 15 min',
        'em', floor(extract(epoch from now()) * 1000), 'por', 'Roleta'))
     where id = l.id;
    tot := tot + 1;
  end loop;
  return tot;
end $$;
revoke all on function public.repassar_leads_parados() from public, anon, authenticated;

create extension if not exists pg_cron;
select cron.unschedule('repassar-leads-parados') where exists (select 1 from cron.job where jobname = 'repassar-leads-parados');
select cron.schedule('repassar-leads-parados', '*/5 * * * *', 'select public.repassar_leads_parados()');
-- REPASSE AUTOMÁTICO v4 — só leads da roleta e do site; atendido = saiu da etapa "Novo lead"
alter table public.leads add column if not exists atribuido_em timestamptz default now();
alter table public.leads add column if not exists atendido_em timestamptz;
alter table public.leads add column if not exists repasses int not null default 0;
alter table public.leads add column if not exists ja_passou uuid[] not null default '{}';
alter table public.campanhas add column if not exists padrao boolean not null default false;

create or replace function public.leads_atribuicao() returns trigger language plpgsql as $$
begin
  if tg_op = 'INSERT' then
    new.atribuido_em := now();
    new.atendido_em := case when new.etapa <> 'novo' or new.origem_id is not null then now() else null end;
  elsif new.corretor_id is distinct from old.corretor_id then
    new.atribuido_em := now();
    new.atendido_em := case when new.etapa <> 'novo' then now() else null end;
  elsif old.atendido_em is null and new.etapa <> 'novo' then
    new.atendido_em := now();
  end if;
  return new;
end $$;
drop trigger if exists trg_leads_atribuicao on public.leads;
create trigger trg_leads_atribuicao before insert or update on public.leads
  for each row execute function public.leads_atribuicao();

-- leads que estão em "Novo" agora voltam a valer a regra (o relógio começa agora)
update public.leads set atendido_em = null, atribuido_em = now()
 where etapa = 'novo' and (campanha_id is not null or origem = 'Site') and atendido_em is not null;

create or replace function public.minutos_uteis(a timestamptz, b timestamptz) returns int
language plpgsql stable as $$
declare t timestamp := a at time zone 'America/Sao_Paulo'; fim timestamp := b at time zone 'America/Sao_Paulo';
  d date; ini timestamp; fe timestamp; tot interval := '0'; i int := 0;
begin
  while t < fim and i < 400 loop
    d := t::date;
    if extract(isodow from d) <= 5 then
      ini := greatest(t, d + time '08:00'); fe := least(fim, d + time '19:00');
      if fe > ini then tot := tot + (fe - ini); end if;
    end if;
    t := (d + 1)::timestamp; i := i + 1;
  end loop;
  return floor(extract(epoch from tot) / 60);
end $$;

create or replace function public.repassar_leads_parados() returns int
language plpgsql security definer set search_path = public as $$
declare
  agora timestamp := now() at time zone 'America/Sao_Paulo';
  l record; c public.campanhas; lista uuid[]; n int; prox uuid; tot int := 0;
begin
  if extract(isodow from agora) > 5 or agora::time < time '08:00' or agora::time >= time '19:00' then return 0; end if;
  for l in select * from public.leads
           where etapa = 'novo' and atendido_em is null and corretor_id is not null
             and (campanha_id is not null or origem = 'Site')
             and public.minutos_uteis(atribuido_em, now()) >= 15
           for update skip locked loop
    c := null;
    if l.campanha_id is not null then
      select * into c from public.campanhas where id = l.campanha_id and ativa for update;
    end if;
    if c.id is null and l.origem = 'Site' then
      select * into c from public.campanhas where ativa and (origem = 'Site' or nome ilike 'site%' or padrao)
       order by (origem = 'Site' or nome ilike 'site%') desc, criado limit 1 for update;
    end if;
    if c.id is null then continue; end if;
    -- próximo da fila que ainda não recebeu este lead
    select array_agg(x order by ord) into lista
      from unnest(c.participantes) with ordinality as t(x, ord)
      join public.profiles p on p.id = t.x
     where p.ativo and not (t.x = any(coalesce(c.pausados, '{}')))
       and t.x <> l.corretor_id and not (t.x = any(l.ja_passou));
    n := coalesce(array_length(lista, 1), 0);
    if n = 0 then continue; end if;   -- todos já tiveram a chance: fica com o atual
    prox := lista[(c.ponteiro % n) + 1];
    update public.campanhas set ponteiro = ponteiro + 1 where id = c.id;
    update public.leads set corretor_id = prox, campanha_id = c.id, repasses = repasses + 1,
      ja_passou = array_append(ja_passou, l.corretor_id), atualizado = now(),
      notas = notas || jsonb_build_array(jsonb_build_object(
        't', '↪️ Repassado automaticamente: ' || coalesce((select nome from public.profiles where id = l.corretor_id), '?') || ' não atendeu em 15 min',
        'em', floor(extract(epoch from now()) * 1000), 'por', 'Roleta'))
     where id = l.id;
    tot := tot + 1;
  end loop;
  return tot;
end $$;
revoke all on function public.repassar_leads_parados() from public, anon, authenticated;

-- lead do site entra na roleta de origem "Site" ou, se não houver, na roleta marcada ⭐
create or replace function public.site_lead(p_nome text, p_tel text, p_email text default null, p_msg text default null, p_codigo text default null)
returns json language plpgsql security definer set search_path = public as $$
declare v_imo public.imoveis; v_camp public.campanhas; lista uuid[]; n int; v_cor uuid; v_id uuid; v_txt text;
begin
  if length(coalesce(trim(p_nome), '')) < 2 or length(regexp_replace(coalesce(p_tel, ''), '\D', '', 'g')) < 10 then raise exception 'dados inválidos'; end if;
  if length(coalesce(p_msg, '')) > 2000 or length(p_nome) > 120 then raise exception 'texto muito longo'; end if;
  -- evita duplicado/robô: mesmo telefone nos últimos 10 minutos
  if exists (select 1 from public.leads where regexp_replace(coalesce(tel, ''), '\D', '', 'g') = regexp_replace(p_tel, '\D', '', 'g') and criado > now() - interval '10 minutes')
    then return json_build_object('ok', true, 'repetido', true); end if;
  if p_codigo is not null then select * into v_imo from public.imoveis where codigo = p_codigo or id::text = p_codigo limit 1; end if;
  -- roleta da campanha de origem "Site" (se existir e estiver ativa); senão vai para o diretor geral
  select * into v_camp from public.campanhas where ativa and (origem = 'Site' or nome ilike 'site%' or padrao)
    order by (origem = 'Site' or nome ilike 'site%') desc, criado limit 1 for update;
  if found then
    select array_agg(x order by ord) into lista from unnest(v_camp.participantes) with ordinality as t(x, ord)
      join public.profiles p on p.id = t.x where p.ativo and not (t.x = any(v_camp.pausados));
    n := coalesce(array_length(lista, 1), 0);
    if n > 0 then v_cor := lista[(v_camp.ponteiro % n) + 1]; update public.campanhas set ponteiro = ponteiro + 1 where id = v_camp.id; end if;
  end if;
  if v_cor is null then select id into v_cor from public.profiles where master and ativo order by criado limit 1; end if;
  if v_cor is null then select id into v_cor from public.profiles where papel = 'diretor' and ativo order by criado limit 1; end if;
  v_txt := '🌐 Contato pelo site' || coalesce(E'\nImóvel: ' || v_imo.codigo || ' – ' || v_imo.titulo, '') || coalesce(E'\nE-mail: ' || nullif(p_email, ''), '') || coalesce(E'\n' || nullif(p_msg, ''), '');
  insert into public.leads (corretor_id, nome, tel, etapa, origem, busca, data, imovel_id, campanha_id, notas)
  values (v_cor, trim(p_nome), trim(p_tel), 'novo', 'Site', v_imo.titulo, current_date, v_imo.id, v_camp.id,
          jsonb_build_array(jsonb_build_object('t', v_txt, 'em', floor(extract(epoch from now()) * 1000), 'por', 'Site')))
  returning id into v_id;
  return json_build_object('ok', true);
end $$;
revoke all on function public.site_lead(text, text, text, text, text) from public;
grant execute on function public.site_lead(text, text, text, text, text) to anon, authenticated;

create extension if not exists pg_cron;
select cron.unschedule('repassar-leads-parados') where exists (select 1 from cron.job where jobname = 'repassar-leads-parados');
select cron.schedule('repassar-leads-parados', '*/5 * * * *', 'select public.repassar_leads_parados()');

-- EXCLUIR CAMPANHA: diretor, gerente e secretária
drop policy if exists cp_del on public.campanhas;
create policy cp_del on public.campanhas for delete to authenticated
  using (public.is_diretor() or public.is_gerente() or public.is_secretaria());
-- CORRETOR SÓ MEXE NOS PRÓPRIOS LEADS: imóveis, fotos e vendas só diretor, gerente e secretária alteram
drop policy if exists i_ins on public.imoveis;
create policy i_ins on public.imoveis for insert to authenticated
  with check (public.is_diretor() or public.is_gerente() or public.is_secretaria());
drop policy if exists i_upd on public.imoveis;
create policy i_upd on public.imoveis for update to authenticated
  using (public.is_diretor() or public.is_gerente() or public.is_secretaria())
  with check (public.is_diretor() or public.is_gerente() or public.is_secretaria());

drop policy if exists "fotos_envio" on storage.objects;
create policy "fotos_envio" on storage.objects for insert to authenticated
  with check (bucket_id = 'fotos' and (public.is_diretor() or public.is_gerente() or public.is_secretaria()));

drop policy if exists v_ins on public.vendas;
create policy v_ins on public.vendas for insert to authenticated
  with check ((public.is_diretor() or public.is_gerente() or public.is_secretaria()) and public.pode_ver_lead(corretor_id));
drop policy if exists v_upd on public.vendas;
create policy v_upd on public.vendas for update to authenticated
  using ((public.is_diretor() or public.is_gerente() or public.is_secretaria()) and public.pode_ver_lead(corretor_id))
  with check ((public.is_diretor() or public.is_gerente() or public.is_secretaria()) and public.pode_ver_lead(corretor_id));
-- TRAVA DE TELEFONE REPETIDO NOS LEADS
create or replace function public.tel_chave(t text) returns text language plpgsql immutable as $$
declare d text := regexp_replace(coalesce(t, ''), '\D', '', 'g');
begin
  if length(d) >= 12 and left(d, 2) = '55' then d := substr(d, 3); end if;
  d := ltrim(d, '0');
  if length(d) < 10 then return null; end if;
  return left(d, 2) || right(d, 8);   -- DDD + 8 últimos dígitos (com ou sem o 9)
end $$;
create index if not exists leads_tel_chave_idx on public.leads (public.tel_chave(tel));

create or replace function public.leads_tel_unico() returns trigger language plpgsql security definer set search_path = public as $$
declare k text := public.tel_chave(new.tel); quem text;
begin
  if k is null then return new; end if;
  if tg_op = 'INSERT' and new.origem_id is not null then return new; end if;            -- importação
  if tg_op = 'UPDATE' and public.tel_chave(old.tel) is not distinct from k then return new; end if;
  select coalesce(p.nome, '?') into quem from public.leads l left join public.profiles p on p.id = l.corretor_id
   where public.tel_chave(l.tel) = k and l.id <> new.id limit 1;
  if found then raise exception 'TELEFONE_DUPLICADO: com %', quem using errcode = '23505'; end if;
  return new;
end $$;
drop trigger if exists trg_leads_tel_unico on public.leads;
create trigger trg_leads_tel_unico before insert or update of tel on public.leads
  for each row execute function public.leads_tel_unico();

-- consulta para o corretor saber que o telefone já existe (mesmo sendo lead de outro)
create or replace function public.lead_por_telefone(p_tel text, p_ignorar uuid default null) returns json
language plpgsql stable security definer set search_path = public as $$
declare r record;
begin
  if auth.uid() is null or not public.is_ativo() then return json_build_object('existe', false); end if;
  select l.id, l.nome, l.etapa, l.corretor_id, p.nome as corretor into r
    from public.leads l left join public.profiles p on p.id = l.corretor_id
   where public.tel_chave(l.tel) = public.tel_chave(p_tel) and (p_ignorar is null or l.id <> p_ignorar)
   order by l.criado desc limit 1;
  if not found then return json_build_object('existe', false); end if;
  if public.pode_ver_lead(r.corretor_id) then
    return json_build_object('existe', true, 'id', r.id, 'nome', r.nome, 'etapa', r.etapa, 'corretor', r.corretor);
  end if;
  return json_build_object('existe', true, 'corretor', r.corretor);   -- de outro corretor: sem dados do cliente
end $$;
revoke all on function public.lead_por_telefone(text, uuid) from public, anon;
grant execute on function public.lead_por_telefone(text, uuid) to authenticated;

-- site: telefone repetido não vira lead novo
create or replace function public.site_lead(p_nome text, p_tel text, p_email text default null, p_msg text default null, p_codigo text default null)
returns json language plpgsql security definer set search_path = public as $$
declare v_imo public.imoveis; v_camp public.campanhas; lista uuid[]; n int; v_cor uuid; v_id uuid; v_txt text;
begin
  if length(coalesce(trim(p_nome), '')) < 2 or length(regexp_replace(coalesce(p_tel, ''), '\D', '', 'g')) < 10 then raise exception 'dados inválidos'; end if;
  if length(coalesce(p_msg, '')) > 2000 or length(p_nome) > 120 then raise exception 'texto muito longo'; end if;
  -- evita duplicado/robô: mesmo telefone nos últimos 10 minutos
  -- telefone já cadastrado: não cria outro lead, só anota o novo contato no lead existente
  select id into v_id from public.leads where public.tel_chave(tel) = public.tel_chave(p_tel) order by criado desc limit 1;
  if v_id is not null then
    update public.leads set atualizado = now(), notas = notas || jsonb_build_array(jsonb_build_object(
      't', '🌐 Entrou em contato de novo pelo site' || coalesce(E'\n' || nullif(p_msg, ''), ''), 'em', floor(extract(epoch from now()) * 1000), 'por', 'Site'))
     where id = v_id;
    return json_build_object('ok', true, 'repetido', true);
  end if;
  if p_codigo is not null then select * into v_imo from public.imoveis where codigo = p_codigo or id::text = p_codigo limit 1; end if;
  -- roleta da campanha de origem "Site" (se existir e estiver ativa); senão vai para o diretor geral
  select * into v_camp from public.campanhas where ativa and (origem = 'Site' or nome ilike 'site%' or padrao)
    order by (origem = 'Site' or nome ilike 'site%') desc, criado limit 1 for update;
  if found then
    select array_agg(x order by ord) into lista from unnest(v_camp.participantes) with ordinality as t(x, ord)
      join public.profiles p on p.id = t.x where p.ativo and not (t.x = any(v_camp.pausados));
    n := coalesce(array_length(lista, 1), 0);
    if n > 0 then v_cor := lista[(v_camp.ponteiro % n) + 1]; update public.campanhas set ponteiro = ponteiro + 1 where id = v_camp.id; end if;
  end if;
  if v_cor is null then select id into v_cor from public.profiles where master and ativo order by criado limit 1; end if;
  if v_cor is null then select id into v_cor from public.profiles where papel = 'diretor' and ativo order by criado limit 1; end if;
  v_txt := '🌐 Contato pelo site' || coalesce(E'\nImóvel: ' || v_imo.codigo || ' – ' || v_imo.titulo, '') || coalesce(E'\nE-mail: ' || nullif(p_email, ''), '') || coalesce(E'\n' || nullif(p_msg, ''), '');
  insert into public.leads (corretor_id, nome, tel, etapa, origem, busca, data, imovel_id, campanha_id, notas)
  values (v_cor, trim(p_nome), trim(p_tel), 'novo', 'Site', v_imo.titulo, current_date, v_imo.id, v_camp.id,
          jsonb_build_array(jsonb_build_object('t', v_txt, 'em', floor(extract(epoch from now()) * 1000), 'por', 'Site')))
  returning id into v_id;
  return json_build_object('ok', true);
end $$;
revoke all on function public.site_lead(text, text, text, text, text) from public;
grant execute on function public.site_lead(text, text, text, text, text) to anon, authenticated;
-- DADOS DO PROPRIETÁRIO: só diretoria, gerência e secretaria veem
create table if not exists public.imoveis_proprietario (
  imovel_id uuid primary key references public.imoveis(id) on delete cascade,
  proprietario text,
  tel_proprietario text,
  atualizado timestamptz default now()
);
alter table public.imoveis_proprietario enable row level security;
grant select, insert, update, delete on public.imoveis_proprietario to authenticated;
drop policy if exists ip_all on public.imoveis_proprietario;
create policy ip_all on public.imoveis_proprietario for all to authenticated
  using (public.is_diretor() or public.is_gerente() or public.is_secretaria())
  with check (public.is_diretor() or public.is_gerente() or public.is_secretaria());

-- move o que já existe e apaga da tabela de imóveis (que o corretor lê)
insert into public.imoveis_proprietario (imovel_id, proprietario, tel_proprietario)
select id, proprietario, tel_proprietario from public.imoveis
 where proprietario is not null or tel_proprietario is not null
on conflict (imovel_id) do update set
  proprietario = coalesce(excluded.proprietario, imoveis_proprietario.proprietario),
  tel_proprietario = coalesce(excluded.tel_proprietario, imoveis_proprietario.tel_proprietario);
update public.imoveis set proprietario = null, tel_proprietario = null
 where proprietario is not null or tel_proprietario is not null;

-- se algum cadastro (importação, captação) mandar o proprietário na tabela de imóveis, ele é movido na hora
create or replace function public.imoveis_mover_proprietario() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.proprietario is not null or new.tel_proprietario is not null then
    insert into public.imoveis_proprietario (imovel_id, proprietario, tel_proprietario)
    values (new.id, new.proprietario, new.tel_proprietario)
    on conflict (imovel_id) do update set
      proprietario = coalesce(excluded.proprietario, imoveis_proprietario.proprietario),
      tel_proprietario = coalesce(excluded.tel_proprietario, imoveis_proprietario.tel_proprietario),
      atualizado = now();
    update public.imoveis set proprietario = null, tel_proprietario = null where id = new.id;
  end if;
  return null;
end $$;
drop trigger if exists trg_imoveis_proprietario on public.imoveis;
create trigger trg_imoveis_proprietario after insert or update of proprietario, tel_proprietario on public.imoveis
  for each row execute function public.imoveis_mover_proprietario();
-- PAPEL "VISUALIZADOR": aparece como Diretor, mas só enxerga os leads e as etapas (não altera nada)
alter table public.profiles drop constraint if exists profiles_papel_check;
alter table public.profiles add constraint profiles_papel_check
  check (papel in ('diretor','gerente','secretaria','corretor','visualizador'));

create or replace function public.is_visualizador() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.profiles where id = auth.uid() and ativo and papel = 'visualizador')
$$;
grant execute on function public.is_visualizador() to authenticated;

-- lê os leads da equipe (menos os do diretor geral, igual ao diretor Leonardo); não insere, não altera, não exclui
drop policy if exists l_sel on public.leads;
create policy l_sel on public.leads for select to authenticated
  using (public.pode_ver_lead(corretor_id) or (public.is_visualizador() and not public.is_master(corretor_id)));

-- ===== Secretária pode excluir imóveis (dez/2026) =====
drop policy if exists i_del on public.imoveis;
create policy i_del on public.imoveis for delete to authenticated using (public.is_diretor() or public.is_secretaria());
-- ===== Juntar imóveis duplicados (mesmo código) e impedir novos (dez/2026) =====
-- Fica o cadastro mais completo (com venda, localização, CEP, mais fotos, mais recente).
-- Leads, vendas, financeiro, captações e proprietário passam para ele; campos vazios são completados com os do duplicado.
do $$
declare g record; k uuid; o record; n int := 0;
begin
  for g in
    select upper(btrim(codigo)) cod, array_agg(i.id order by
             (exists(select 1 from public.vendas v where v.imovel_id=i.id)) desc,
             (i.lat is not null) desc, (i.cep is not null) desc,
             jsonb_array_length(coalesce(i.fotos,'[]'::jsonb)) desc, i.atualizado desc, i.criado) ids
      from public.imoveis i
     where nullif(btrim(codigo),'') is not null
     group by 1 having count(*) > 1
  loop
    k := g.ids[1];
    for o in select * from public.imoveis where id = any(g.ids[2:]) loop
      update public.leads      set imovel_id = k where imovel_id = o.id;
      update public.vendas     set imovel_id = k where imovel_id = o.id;
      update public.financeiro set imovel_id = k where imovel_id = o.id;
      update public.captacoes  set imovel_id = k where imovel_id = o.id;
      if exists(select 1 from public.imoveis_proprietario where imovel_id = k) then
        update public.imoveis_proprietario p set
          proprietario = coalesce(p.proprietario, (select proprietario from public.imoveis_proprietario where imovel_id = o.id)),
          tel_proprietario = coalesce(p.tel_proprietario, (select tel_proprietario from public.imoveis_proprietario where imovel_id = o.id))
         where p.imovel_id = k;
      else
        update public.imoveis_proprietario set imovel_id = k where imovel_id = o.id;
      end if;
      delete from public.imoveis where id = o.id;
      update public.imoveis i set
        codigo = btrim(i.codigo), titulo = coalesce(nullif(i.titulo,''), o.titulo), tipo = coalesce(i.tipo, o.tipo), finalidade = coalesce(i.finalidade, o.finalidade),
        bairro = coalesce(i.bairro, o.bairro), endereco = coalesce(i.endereco, o.endereco), valor = coalesce(i.valor, o.valor),
        quartos = coalesce(i.quartos, o.quartos), suites = coalesce(i.suites, o.suites), vagas = coalesce(i.vagas, o.vagas),
        area = coalesce(i.area, o.area), area_terreno = coalesce(i.area_terreno, o.area_terreno),
        proprietario = coalesce(i.proprietario, o.proprietario), tel_proprietario = coalesce(i.tel_proprietario, o.tel_proprietario),
        obs = coalesce(i.obs, o.obs), descricao = coalesce(i.descricao, o.descricao),
        cep = coalesce(i.cep, o.cep), condominio = coalesce(i.condominio, o.condominio), regiao = coalesce(i.regiao, o.regiao),
        lat = coalesce(i.lat, o.lat), lng = case when i.lat is null then o.lng else i.lng end,
        captador_id = coalesce(i.captador_id, o.captador_id), captador_nome = coalesce(i.captador_nome, o.captador_nome),
        origem_id = coalesce(i.origem_id, o.origem_id),
        fotos = case when jsonb_array_length(coalesce(i.fotos,'[]'::jsonb)) = 0 then o.fotos else i.fotos end,
        status = case when i.status = 'Disponível' and o.status in ('Vendido','Alugado') then o.status else i.status end,
        atualizado = now()
       where i.id = k;
      n := n + 1;
    end loop;
  end loop;
  raise notice 'Duplicados removidos: %', n;
end $$;

-- Impede cadastrar dois imóveis com o mesmo código
create unique index if not exists imoveis_codigo_uk on public.imoveis (upper(btrim(codigo))) where nullif(btrim(codigo),'') is not null;

-- Conferência: deve voltar 0 linhas
select min(codigo) codigo, count(*) from public.imoveis where nullif(btrim(codigo),'') is not null group by upper(btrim(codigo)) having count(*) > 1;
