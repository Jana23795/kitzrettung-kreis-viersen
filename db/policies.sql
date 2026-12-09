-- Kitzrettung Kreis Viersen: Row Level Security und Hilfsfunktionen
-- Voraussetzung: schema.sql wurde ausgefuehrt
-- Status: ungetestet. Testfaelle je Rolle vor dem Produktivbetrieb pruefen.
-- Hinweis: Neue Tabellen brauchen eigene grants und RLS-Policies.

-- ---------- Hilfsfunktionen ----------

create or replace function public.ist_bestaetigt()
returns boolean language sql stable security definer set search_path = public, auth as $$
  select exists (
    select 1 from auth.users u
    where u.id = auth.uid() and u.email_confirmed_at is not null
  );
$$;

create or replace function public.meine_person_id()
returns uuid language sql stable security definer set search_path = public as $$
  select p.id from personen p where p.user_id = auth.uid();
$$;

create or replace function public.ist_admin()
returns boolean language sql stable security definer set search_path = public as $$
  select public.ist_bestaetigt() and exists (
    select 1 from personen p where p.user_id = auth.uid() and p.rolle = 'admin'
  );
$$;

-- Aktiv = bestaetigte E-Mail und Rolle admin oder pilot. Gaeste haben keinen Datenzugriff.
create or replace function public.ist_aktiv()
returns boolean language sql stable security definer set search_path = public as $$
  select public.ist_bestaetigt() and exists (
    select 1 from personen p where p.user_id = auth.uid() and p.rolle in ('admin', 'pilot')
  );
$$;

create or replace function public.ist_hegering_admin(h uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select public.ist_admin() or (
    public.ist_bestaetigt() and exists (
      select 1 from hegering_admins ha
      join personen p on p.id = ha.person_id
      where p.user_id = auth.uid() and ha.hegering_id = h
    )
  );
$$;

create or replace function public.darf_einsatz_bearbeiten(e uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from einsaetze x
    where x.id = e and (
      x.erstellt_von = public.meine_person_id()
      or public.ist_hegering_admin(x.hegering_id)
    )
  );
$$;

-- ---------- Trigger-Funktionen ----------

-- Setzt Ersteller und Bearbeiter automatisch. Beim Update bleibt der Ersteller unveraendert.
create or replace function public.setze_bearbeitung()
returns trigger language plpgsql set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    new.erstellt_von := coalesce(new.erstellt_von, public.meine_person_id());
  else
    new.erstellt_von := old.erstellt_von;
    new.bearbeitet_von := public.meine_person_id();
    new.bearbeitet_am := now();
  end if;
  return new;
end;
$$;

-- Schreibzugriffe in fremden Hegeringen ins Audit-Log schreiben.
create or replace function public.audit_schreibzugriff()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  h uuid;
  p uuid;
begin
  if tg_op = 'DELETE' then h := old.hegering_id; else h := new.hegering_id; end if;
  p := public.meine_person_id();
  if p is not null and not exists (
    select 1 from personen where id = p and heimat_hegering_id = h
  ) then
    insert into audit_log (person_id, hegering_id, aktion, tabelle, datensatz_id)
    values (p, h, tg_op, tg_table_name,
            case when tg_op = 'DELETE' then old.id else new.id end);
  end if;
  return null;
end;
$$;

-- Rolle und Konto-Zuordnung duerfen nur Admins aendern.
create or replace function public.guard_personen_update()
returns trigger language plpgsql set search_path = public as $$
begin
  if (new.rolle is distinct from old.rolle or new.user_id is distinct from old.user_id)
     and not public.ist_admin() then
    raise exception 'Nur Admins duerfen Rolle oder Konto aendern';
  end if;
  return new;
end;
$$;

-- Legt nach jeder Registrierung eine Person mit Rolle gast an.
create or replace function public.neue_person_bei_registrierung()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  insert into personen (user_id, anzeigename, rolle)
  values (
    new.id,
    coalesce(new.raw_user_meta_data ->> 'anzeigename', split_part(new.email, '@', 1)),
    'gast'
  );
  return new;
end;
$$;

drop trigger if exists neue_person_nach_registrierung on auth.users;
create trigger neue_person_nach_registrierung after insert on auth.users
  for each row execute function public.neue_person_bei_registrierung();

drop trigger if exists personen_rolle_schutz on personen;
create trigger personen_rolle_schutz before update on personen
  for each row execute function public.guard_personen_update();

drop trigger if exists einsaetze_bearbeitung on einsaetze;
create trigger einsaetze_bearbeitung before insert or update on einsaetze
  for each row execute function public.setze_bearbeitung();

drop trigger if exists kitzfunde_bearbeitung on kitzfunde;
create trigger kitzfunde_bearbeitung before insert or update on kitzfunde
  for each row execute function public.setze_bearbeitung();

drop trigger if exists einsaetze_audit on einsaetze;
create trigger einsaetze_audit after insert or update or delete on einsaetze
  for each row execute function public.audit_schreibzugriff();

drop trigger if exists kitzfunde_audit on kitzfunde;
create trigger kitzfunde_audit after insert or update or delete on kitzfunde
  for each row execute function public.audit_schreibzugriff();

-- ---------- Sichtbarkeit der Personen ----------

-- Telefonnummern nur fuer Admins, den Besitzer und Personen mit Freigabe.
-- Die View laeuft mit den Rechten des Besitzers und filtert selbst.
create or replace view personen_oeffentlich as
select
  p.id,
  p.anzeigename,
  p.heimat_hegering_id,
  p.rolle,
  case
    when p.handynummer_freigabe or p.user_id = auth.uid() or public.ist_admin()
    then p.handynummer
  end as handynummer
from personen p
where p.user_id = auth.uid() or public.ist_aktiv();

-- ---------- Grants: erst alles sperren, dann gezielt freigeben ----------

revoke all on all tables in schema public from anon, authenticated;

grant select, insert, update, delete on hegeringe, reviere, hegering_admins, paechter,
  einsaetze, einsatz_piloten, einsatz_paechter, kitzfunde to authenticated;
grant select on audit_log to authenticated;
grant select (id, user_id, anzeigename, heimat_hegering_id, rolle, handynummer_freigabe, created_at)
  on personen to authenticated;
grant update (anzeigename, handynummer, handynummer_freigabe, heimat_hegering_id, rolle)
  on personen to authenticated;
grant select on personen_oeffentlich to authenticated;

-- ---------- RLS aktivieren ----------

alter table hegeringe enable row level security;
alter table reviere enable row level security;
alter table personen enable row level security;
alter table hegering_admins enable row level security;
alter table paechter enable row level security;
alter table einsaetze enable row level security;
alter table einsatz_piloten enable row level security;
alter table einsatz_paechter enable row level security;
alter table kitzfunde enable row level security;
alter table audit_log enable row level security;

-- ---------- Policies ----------

-- hegeringe
create policy hegeringe_lesen on hegeringe for select to authenticated
  using (public.ist_aktiv());
create policy hegeringe_admin on hegeringe for all to authenticated
  using (public.ist_admin()) with check (public.ist_admin());

-- reviere
create policy reviere_lesen on reviere for select to authenticated
  using (public.ist_aktiv());
create policy reviere_schreiben on reviere for all to authenticated
  using (public.ist_hegering_admin(hegering_id))
  with check (public.ist_hegering_admin(hegering_id));

-- personen: eigene Zeile lesen, Admins alle; aendern nur eigene Zeile oder Admin
create policy personen_lesen on personen for select to authenticated
  using (user_id = auth.uid() or public.ist_aktiv());
create policy personen_aendern on personen for update to authenticated
  using (user_id = auth.uid() or public.ist_admin())
  with check (user_id = auth.uid() or public.ist_admin());

-- hegering_admins
create policy hegering_admins_lesen on hegering_admins for select to authenticated
  using (public.ist_aktiv());
create policy hegering_admins_schreiben on hegering_admins for all to authenticated
  using (public.ist_admin()) with check (public.ist_admin());

-- paechter: anlegen darf jeder aktive Pilot, aendern und loeschen nur Hegering-Admin
create policy paechter_lesen on paechter for select to authenticated
  using (public.ist_aktiv());
create policy paechter_anlegen on paechter for insert to authenticated
  with check (public.ist_aktiv());
create policy paechter_aendern on paechter for update to authenticated
  using (public.ist_hegering_admin(hegering_id))
  with check (public.ist_hegering_admin(hegering_id));
create policy paechter_loeschen on paechter for delete to authenticated
  using (public.ist_hegering_admin(hegering_id));

-- einsaetze
create policy einsaetze_lesen on einsaetze for select to authenticated
  using (public.ist_aktiv());
create policy einsaetze_anlegen on einsaetze for insert to authenticated
  with check (public.ist_aktiv() and erstellt_von = public.meine_person_id());
create policy einsaetze_aendern on einsaetze for update to authenticated
  using (public.ist_aktiv() and (erstellt_von = public.meine_person_id() or public.ist_hegering_admin(hegering_id)))
  with check (public.ist_aktiv() and (erstellt_von = public.meine_person_id() or public.ist_hegering_admin(hegering_id)));
create policy einsaetze_loeschen on einsaetze for delete to authenticated
  using (public.ist_hegering_admin(hegering_id));

-- einsatz_piloten und einsatz_paechter: Zuordnung folgt dem Einsatz
create policy einsatz_piloten_lesen on einsatz_piloten for select to authenticated
  using (public.ist_aktiv());
create policy einsatz_piloten_anlegen on einsatz_piloten for insert to authenticated
  with check (public.ist_aktiv() and public.darf_einsatz_bearbeiten(einsatz_id));
create policy einsatz_piloten_loeschen on einsatz_piloten for delete to authenticated
  using (public.ist_aktiv() and public.darf_einsatz_bearbeiten(einsatz_id));

create policy einsatz_paechter_lesen on einsatz_paechter for select to authenticated
  using (public.ist_aktiv());
create policy einsatz_paechter_anlegen on einsatz_paechter for insert to authenticated
  with check (public.ist_aktiv() and public.darf_einsatz_bearbeiten(einsatz_id));
create policy einsatz_paechter_loeschen on einsatz_paechter for delete to authenticated
  using (public.ist_aktiv() and public.darf_einsatz_bearbeiten(einsatz_id));

-- kitzfunde: gleiche Logik wie einsaetze
create policy kitzfunde_lesen on kitzfunde for select to authenticated
  using (public.ist_aktiv());
create policy kitzfunde_anlegen on kitzfunde for insert to authenticated
  with check (public.ist_aktiv() and erstellt_von = public.meine_person_id());
create policy kitzfunde_aendern on kitzfunde for update to authenticated
  using (public.ist_aktiv() and (erstellt_von = public.meine_person_id() or public.ist_hegering_admin(hegering_id)))
  with check (public.ist_aktiv() and (erstellt_von = public.meine_person_id() or public.ist_hegering_admin(hegering_id)));
create policy kitzfunde_loeschen on kitzfunde for delete to authenticated
  using (public.ist_hegering_admin(hegering_id));

-- audit_log: nur Admins lesen, Schreiben nur ueber Trigger
create policy audit_log_lesen on audit_log for select to authenticated
  using (public.ist_admin());
