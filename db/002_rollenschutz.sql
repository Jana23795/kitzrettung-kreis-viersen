-- Korrektur Rollenschutz: Rollenaenderungen aus dem Server- und SQL-Editor-Kontext erlauben.
-- Hintergrund: Im SQL-Editor und bei Service-Role-Zugriffen ist auth.uid() leer, daher blockierte der Trigger jede Rollenaenderung.
-- Sicherheit: Angemeldete Nutzer haben immer eine uid und duerfen nur als Admin aendern.
-- anon hat keine Schreibrechte auf personen (siehe policies.sql, revoke all).
-- Voraussetzung: schema.sql und policies.sql wurden ausgefuehrt.
-- Status: ungetestet. Nach dem Ausfuehren Funktionsdefinition pruefen.

create or replace function public.guard_personen_update()
returns trigger language plpgsql set search_path = public as $$
begin
  if auth.uid() is not null
     and (new.rolle is distinct from old.rolle or new.user_id is distinct from old.user_id)
     and not public.ist_admin() then
    raise exception 'Nur Admins duerfen Rolle oder Konto aendern';
  end if;
  return new;
end;
$$;
