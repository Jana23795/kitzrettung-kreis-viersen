-- Kitzrettung Kreis Viersen: Datenbankschema, Phase 1
-- Zielsystem: Supabase (PostgreSQL), Region EU-West (Irland)
-- Reihenfolge: schema.sql, dann policies.sql, dann seed/*.sql
-- Status: ungetestet. Bitte zuerst im Testprojekt ausfuehren.

create table if not exists hegeringe (
  id          uuid primary key default gen_random_uuid(),
  name        text not null unique,
  kreis       text not null default 'Kreis Viersen',
  created_at  timestamptz not null default now()
);

create table if not exists reviere (
  id           uuid primary key default gen_random_uuid(),
  hegering_id  uuid not null references hegeringe(id) on delete cascade,
  name         text not null,
  farbe        text,
  geojson      jsonb not null,
  unique (hegering_id, name)
);

create table if not exists personen (
  id                    uuid primary key default gen_random_uuid(),
  user_id               uuid unique references auth.users(id) on delete set null,
  anzeigename           text not null,
  handynummer           text,
  handynummer_freigabe  boolean not null default false,
  heimat_hegering_id    uuid references hegeringe(id),
  rolle                 text not null default 'gast' check (rolle in ('admin', 'pilot', 'gast')),
  created_at            timestamptz not null default now()
);

create table if not exists hegering_admins (
  person_id    uuid not null references personen(id) on delete cascade,
  hegering_id  uuid not null references hegeringe(id) on delete cascade,
  primary key (person_id, hegering_id)
);

create table if not exists paechter (
  id           uuid primary key default gen_random_uuid(),
  hegering_id  uuid not null references hegeringe(id) on delete cascade,
  name         text not null,
  telefon      text,
  notiz        text
);

create table if not exists einsaetze (
  id               uuid primary key default gen_random_uuid(),
  hegering_id      uuid not null references hegeringe(id),
  revier_id        uuid references reviere(id),
  datum            date not null,
  einsatzort       text,
  flaeche_ha       numeric(6,1) check (flaeche_ha >= 0),
  flugzeit_min     integer check (flugzeit_min >= 0),
  wetter           text check (wetter in ('Sonnig', 'Bewoelkt', 'Nebel', 'Wind', 'Regen')),
  kitze_gerettet   integer not null default 0 check (kitze_gerettet >= 0),
  ricken           integer not null default 0 check (ricken >= 0),
  boecke           integer not null default 0 check (boecke >= 0),
  fasane           integer not null default 0 check (fasane >= 0),
  hasen            integer not null default 0 check (hasen >= 0),
  kaninchen        integer not null default 0 check (kaninchen >= 0),
  sonst_wild       integer not null default 0 check (sonst_wild >= 0),
  bemerkungen      text,
  erstellt_von     uuid references personen(id),
  erstellt_am      timestamptz not null default now(),
  bearbeitet_von   uuid references personen(id),
  bearbeitet_am    timestamptz
);

create table if not exists einsatz_piloten (
  einsatz_id  uuid not null references einsaetze(id) on delete cascade,
  person_id   uuid not null references personen(id),
  primary key (einsatz_id, person_id)
);

create table if not exists einsatz_paechter (
  einsatz_id   uuid not null references einsaetze(id) on delete cascade,
  paechter_id  uuid not null references paechter(id),
  primary key (einsatz_id, paechter_id)
);

create table if not exists kitzfunde (
  id                 uuid primary key default gen_random_uuid(),
  hegering_id        uuid not null references hegeringe(id),
  revier_id          uuid references reviere(id),
  einsatz_id         uuid references einsaetze(id) on delete set null,
  fund_datum         date not null,
  fund_uhrzeit       time,
  gemeldet_am        timestamptz not null default now(),
  lat                double precision not null check (lat between -90 and 90),
  lng                double precision not null check (lng between -180 and 180),
  typ                text not null check (typ in ('gesichert', 'rausgetrieben')),
  anzahl             integer not null default 1 check (anzahl > 0),
  notiz              text,
  gemeldet_von       uuid references personen(id),
  gemeldet_von_text  text,
  erstellt_von       uuid references personen(id),
  bearbeitet_von    uuid references personen(id),
  bearbeitet_am     timestamptz
);

create table if not exists audit_log (
  id            bigserial primary key,
  person_id     uuid references personen(id),
  hegering_id   uuid references hegeringe(id),
  aktion        text not null,
  tabelle       text not null,
  datensatz_id  uuid,
  zeitpunkt     timestamptz not null default now()
);

create index if not exists einsaetze_hegering_datum on einsaetze (hegering_id, datum);
create index if not exists kitzfunde_hegering_datum on kitzfunde (hegering_id, fund_datum);
