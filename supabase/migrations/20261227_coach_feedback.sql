-- Applied to project health-hub on 27 Dec 2026 as migration "coach_feedback".
-- Weekly coach feedback on Sunday check-ins, written by a scheduled Claude task, shown in the app from Monday 11:00 Dubai, with an iPhone notification.
create extension if not exists pg_cron;
create extension if not exists pg_net;

create table public.coach_feedback (
  user_id uuid not null references auth.users(id) on delete cascade,
  week_end date not null check (extract(isodow from week_end) = 7),   -- the Sunday the feedback is about
  verdict text not null check (char_length(verdict) between 1 and 120),
  body text not null check (char_length(body) between 1 and 2500),
  orders jsonb not null default '[]' check (jsonb_typeof(orders) = 'array' and jsonb_array_length(orders) <= 5),
  ready_at timestamptz not null,
  notified_at timestamptz,
  created_at timestamptz not null default now(),
  primary key (user_id, week_end)
);
comment on table public.coach_feedback is 'Health Hub: weekly coach feedback. Each person can read their own once it is due; only the database owner writes it.';
alter table public.coach_feedback enable row level security;
revoke all on public.coach_feedback from anon, authenticated;
grant select on public.coach_feedback to authenticated;
create policy "Read own feedback once due" on public.coach_feedback for select to authenticated using ((select auth.uid()) = user_id and ready_at <= now());

-- One row per phone that asked for notifications. Only real push services are accepted as addresses.
create table public.push_subscriptions (
  endpoint text primary key check (char_length(endpoint) <= 1000 and endpoint ~ '^https://([a-z0-9-]+\.)*(push\.apple\.com|fcm\.googleapis\.com|push\.services\.mozilla\.com)/'),
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  p256dh text not null check (char_length(p256dh) <= 200),
  auth text not null check (char_length(auth) <= 100),
  updated_at timestamptz not null default now()
);
create index push_subscriptions_user on public.push_subscriptions (user_id);
comment on table public.push_subscriptions is 'Health Hub: phones that receive notifications. Owner-only.';
alter table public.push_subscriptions enable row level security;
revoke all on public.push_subscriptions from anon, authenticated;
grant select, insert, update, delete on public.push_subscriptions to authenticated;
create policy "Read own phones" on public.push_subscriptions for select to authenticated using ((select auth.uid()) = user_id);
create policy "Add own phones" on public.push_subscriptions for insert to authenticated with check ((select auth.uid()) = user_id);
create policy "Update own phones" on public.push_subscriptions for update to authenticated using ((select auth.uid()) = user_id) with check ((select auth.uid()) = user_id);
create policy "Remove own phones" on public.push_subscriptions for delete to authenticated using ((select auth.uid()) = user_id);

-- Notification signing keys (made by the Edge Function on its first run) and the secret the timer uses to call it. Service role only.
create table public.push_config (
  id boolean primary key default true check (id),
  cron_secret text not null default replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', ''),
  vapid_public text,
  vapid_private text
);
comment on table public.push_config is 'Health Hub: notification keys. No access for app users; read by the coach-push Edge Function only.';
alter table public.push_config enable row level security;
revoke all on public.push_config from anon, authenticated;
insert into public.push_config default values;

-- Helpers for the scheduled task. In their own schema, which the app's API does not expose.
create schema coach;
revoke all on schema coach from public, anon, authenticated;

create function coach.entries(p_user uuid, p_key text) returns setof jsonb language sql stable set search_path = '' as $$
  select e from public.health_data h, jsonb_array_elements(coalesce(h.data->'entries', '[]')) e where h.user_id = p_user and h.key = p_key
$$;

-- The week's facts, with all sums and targets worked out the same way the app does
create function coach.brief(p_user uuid, p_sunday date) returns jsonb language sql stable set search_path = '' as $$
  with g as (select data->'goals' goals from public.health_data where user_id = p_user and key = 'settings'),
  m(metric, list, field) as (values ('volume_kg','lifts','volume'), ('running_km','runs','km'), ('steps','steps','steps')),
  gm as (select m.*, case m.metric when 'volume_kg' then g.goals->'volume' when 'running_km' then g.goals->'distance' else g.goals->'steps' end goal from m, g),
  wk as (select (p_sunday - 7 * i) sun from generate_series(0, 5) i),
  tot as (
    select wk.sun, gm.metric,
      coalesce((select sum((e->>gm.field)::numeric) from coach.entries(p_user, gm.list) e where (e->>'date')::date between wk.sun - 6 and wk.sun), 0) total,
      (select count(*) from coach.entries(p_user, gm.list) e where (e->>'date')::date between wk.sun - 6 and wk.sun) entries,
      case when jsonb_typeof(gm.goal) = 'object' then
        (gm.goal->>'startValue')::numeric + ((gm.goal->>'target')::numeric - (gm.goal->>'startValue')::numeric) *
        least(1, greatest(0, ((wk.sun - 6) - date_trunc('week', (gm.goal->>'startDate')::timestamp)::date)::numeric /
          nullif(date_trunc('week', (gm.goal->>'targetDate')::timestamp)::date - date_trunc('week', (gm.goal->>'startDate')::timestamp)::date, 0))) end target,
      (gm.goal->>'startDate')::date start_date
    from wk, gm),
  w as (select (e->>'date')::date d, (e->>'kg')::numeric kg, e->>'id' id from coach.entries(p_user, 'weights') e),
  c as (select (e->>'date')::date d, e->>'summary' summary, coalesce((select w.kg from w where w.id = e->>'weightId' and w.d = (e->>'date')::date), (e->>'kg')::numeric) kg from coach.entries(p_user, 'checkins') e)
  select jsonb_build_object(
    'week', jsonb_build_object('monday', p_sunday - 6, 'sunday', p_sunday),
    'checkin', (select jsonb_build_object('date', d, 'kg', kg, 'their_words', summary) from c where d = p_sunday),
    'last_checkin_before', (select jsonb_build_object('date', d, 'kg', kg, 'their_words', summary) from c where d < p_sunday order by d desc limit 1),
    'weeks_newest_first', (select jsonb_agg(x.o order by x.sun desc) from (
        select sun, jsonb_build_object('week_ending', sun) || jsonb_object_agg(metric, jsonb_build_object('total', total, 'entries', entries, 'target', round(target, 1), 'hit', total >= target)) o
        from tot where sun >= start_date group by sun) x),
    'sessions_this_week', (select jsonb_agg(jsonb_build_object('date', e->>'date', 'name', e->>'name', 'volume', e->'volume', 'sets', e->'sets', 'minutes', e->'durationMin', 'notes', e->>'notes', 'exercises', (select jsonb_agg(x->>'n') from jsonb_array_elements(coalesce(e->'exercises','[]')) x)) order by e->>'date') from coach.entries(p_user, 'lifts') e where (e->>'date')::date between p_sunday - 6 and p_sunday),
    'weigh_ins_newest_first', (select jsonb_agg(jsonb_build_object('date', d, 'kg', kg) order by d desc) from (select * from w where d <= p_sunday + 1 order by d desc limit 10) q),
    'weight_goal', (select goals->'weight' from g),
    'weight_plan_on_sunday', (select round((t->>'startKg')::numeric + ((t->>'targetKg')::numeric - (t->>'startKg')::numeric) * least(1, greatest(0, (p_sunday - (t->>'startDate')::date)::numeric / nullif((t->>'targetDate')::date - (t->>'startDate')::date, 0))), 1) from (select goals->'weight' t from g) q where jsonb_typeof(t) = 'object'),
    'previous_feedback', (select jsonb_agg(jsonb_build_object('week_end', week_end, 'verdict', verdict, 'orders', orders) order by week_end desc) from (select * from public.coach_feedback where user_id = p_user and week_end < p_sunday order by week_end desc limit 2) f)
  )
$$;

-- Saves one week's feedback. It shows, and the phone buzzes, at 11:00 Dubai on the Monday (or straight away if that has passed). Never rewrites feedback already announced.
create function coach.post(p_user uuid, p_sunday date, p_verdict text, p_body text, p_orders jsonb) returns text language plpgsql set search_path = '' as $$
declare r timestamptz;
begin
  insert into public.coach_feedback as f (user_id, week_end, verdict, body, orders, ready_at)
  values (p_user, p_sunday, p_verdict, p_body, p_orders, greatest(now(), ((p_sunday + 1) + time '11:00') at time zone 'Asia/Dubai'))
  on conflict (user_id, week_end) do update set verdict = excluded.verdict, body = excluded.body, orders = excluded.orders where f.notified_at is null
  returning ready_at into r;
  return case when r is null then 'already announced, left unchanged' else 'saved, shows at ' || to_char(r at time zone 'Asia/Dubai', 'Dy DD Mon HH24:MI') || ' Dubai' end;
end $$;
revoke all on all functions in schema coach from public, anon, authenticated;

-- Every 5 minutes: if feedback has come due and nobody has been told, call the Edge Function
select cron.schedule('coach-push', '*/5 * * * *', $$
  select net.http_post(url := 'https://tldbofbnqdloddgivktk.supabase.co/functions/v1/coach-push',
    headers := jsonb_build_object('content-type', 'application/json', 'x-cron-secret', (select cron_secret from public.push_config)), body := '{}'::jsonb, timeout_milliseconds := 30000)
  where exists (select 1 from public.coach_feedback where notified_at is null and ready_at <= now() and ready_at > now() - interval '2 days')
$$);
