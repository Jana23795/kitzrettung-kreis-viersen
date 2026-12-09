#!/usr/bin/env python3
"""
Import Saison 2026, Hegering Alt-Willich, aus den Google-Sheet-CSV-Exporten.

Aufruf:
  python3 import/import_saison_2026.py              # Trockenlauf: nur pruefen und Kennzahlen zeigen
  python3 import/import_saison_2026.py --live       # schreibt in Supabase (idempotent, doppelte Laeufe sind sicher)

Voraussetzungen:
  - Exporte liegen in import/data/ (nicht im Repo, siehe .gitignore)
  - Abgestimmte Korrekturen liegen in import/data/korrekturen.json (nicht im Repo), Format siehe unten
  - Fuer --live: SUPABASE_URL und SUPABASE_SERVICE_ROLE_KEY in .env.local
  - schema.sql, policies.sql und seed/hegeringe.sql wurden ausgefuehrt

korrekturen.json (Beispielformat, Werte sind Platzhalter):
  {
    "namen_schreibweise": {"Falsch": "Richtig"},
    "vornamen_alias": {"Kurzname": "Vorname"},
    "einsatz_datum": [{"ort": "Einsatzort", "von": "YYYY-MM-DD", "auf": "YYYY-MM-DD"}],
    "anzahl": [{"gemeldet_am": "Zeitstempel aus dem Kitzfund-Export", "anzahl": 2}]
  }
"""
import argparse
import csv
import json
import re
import sys
from collections import Counter
from datetime import datetime
from pathlib import Path

HERE = Path(__file__).resolve().parent
DATA = HERE / "data"
EINSATZ_CSV = "Kitzrettung Hegering Alt-Willich - Einsatzprotokoll.csv"
KITZ_CSV = "Kitzrettung Hegering Alt-Willich - Kitzfunde.csv"
HEGERING = "Alt-Willich"

# Kennzahlen aus der Abstimmung. Abweichungen brechen den Import ab.
ERWARTET = {
    "einsaetze": 21, "einsatztage": 12, "kitze": 10, "hasen": 56,
    "flaeche": 80.3, "flugzeit": 1025, "kitzfunde": 9, "kitze_kitzfunde": 10,
}

# Abgestimmte Korrekturen. Personen- und datenbezogene Werte stehen nicht im Skript,
# sondern in import/data/korrekturen.json (nicht im Repo).
KORREKTUR_DATEI = DATA / "korrekturen.json"
KORREKTUREN = {"namen_schreibweise": {}, "vornamen_alias": {}, "einsatz_datum": [], "anzahl": []}
if KORREKTUR_DATEI.exists():
    KORREKTUREN.update(json.loads(KORREKTUR_DATEI.read_text(encoding="utf-8")))
EINSATZ_DATUM_KORREKTUR = {(k["ort"], k["von"]): k["auf"] for k in KORREKTUREN["einsatz_datum"]}
ANZAHL_KORREKTUR = {k["gemeldet_am"]: k["anzahl"] for k in KORREKTUREN["anzahl"]}
VORNAMEN_ALIAS = KORREKTUREN["vornamen_alias"]
TYP_MAPPING = {"Gefunden + gesichert": "gesichert", "Gefunden + rausgetrieben": "rausgetrieben"}

warnungen = []


def zahl(s):
    s = (s or "").strip().replace(",", ".")
    return float(s) if s else 0.0


def norm_name(n):
    n = n.strip(" ,")
    for falsch, richtig in KORREKTUREN["namen_schreibweise"].items():
        n = re.sub(re.escape(falsch), richtig, n)
    return n


def teile(zelle):
    return [t.strip() for t in re.split(r",| und |&", zelle or "") if t.strip()]


def lese_csv(pfad):
    with open(pfad, encoding="utf-8-sig", newline="") as f:
        return list(csv.DictReader(f))


def baue(einsatz_pfad, kitz_pfad):
    ein_rows = lese_csv(einsatz_pfad)
    kitz_rows = lese_csv(kitz_pfad)

    # Bekannte volle Namen aus den Piloten- und Pächterspalten
    bekannt = set()
    for r in ein_rows:
        for n in teile(r["Piloten (Namen)"]) + teile(r["Pächter (anwesend)"]):
            n = norm_name(n)
            if " " in n:
                bekannt.add(n)

    def aufloesen(namen):
        out = []
        for n in namen:
            n = norm_name(n)
            if " " in n:
                out.append(n)
                continue
            vor = VORNAMEN_ALIAS.get(n, n)
            treffer = sorted({b for b in bekannt if b.split()[0] == vor})
            if len(treffer) == 1:
                out.append(treffer[0])
            else:
                warnungen.append(f"Name nicht eindeutig zuordenbar: '{n}' ({len(treffer)} Treffer)")
                out.append(n)
        return out

    einsaetze = []
    for r in ein_rows:
        ort = r["Einsatzort (Feldname/Beschreibung)"].strip()
        datum = EINSATZ_DATUM_KORREKTUR.get((ort, r["Datum"].strip()), r["Datum"].strip())
        einsaetze.append({
            "datum": datum,
            "revier": r["Revier"].strip(),
            "einsatzort": ort or None,
            "piloten": aufloesen(teile(r["Piloten (Namen)"])),
            "paechter": [norm_name(n) for n in teile(r["Pächter (anwesend)"])],
            "kitze": int(zahl(r["Kitze gerettet"])),
            "ricken": int(zahl(r["Ricken"])),
            "boecke": int(zahl(r["Böcke"])),
            "fasane": int(zahl(r["Fasane"])),
            "hasen": int(zahl(r["Hasen"])),
            "kaninchen": int(zahl(r["Kaninchen"])),
            "sonst_wild": int(zahl(r["Sonst. Wild"])),
            "flaeche_ha": zahl(r["Abges. Fläche (ha)"]),
            "flugzeit_min": int(zahl(r["Flugzeit (Min.)"])),
            "wetter": r["Wetter"].strip() or None,
            "bemerkungen": r["Bemerkungen"].strip() or None,
        })

    kitz = []
    for r in kitz_rows:
        z = r["Zeitstempel"].strip()
        typ = TYP_MAPPING.get(r["Typ"].strip())
        if typ is None:
            warnungen.append(f"Unbekannter Fundtyp: {r['Typ']}")
        melder = aufloesen(teile(r["Gemeldet von"]))
        kitz.append({
            "gemeldet_am": z,
            "fund_datum": r["Datum"].strip(),
            "fund_uhrzeit": r["Uhrzeit"].strip() or None,
            "lat": zahl(r["Lat"]),
            "lng": zahl(r["Lng"]),
            "revier": r["Revier"].strip(),
            "typ": typ,
            "anzahl": ANZAHL_KORREKTUR.get(z, 1),
            "notiz": r["Notiz"].strip() or None,
            "melder": melder,
            "melder_text": r["Gemeldet von"].strip(),
        })

    ergebnis = {
        "einsaetze": len(einsaetze),
        "einsatztage": len({e["datum"] for e in einsaetze}),
        "kitze": sum(e["kitze"] for e in einsaetze),
        "hasen": sum(e["hasen"] for e in einsaetze),
        "flaeche": round(sum(e["flaeche_ha"] for e in einsaetze), 1),
        "flugzeit": sum(e["flugzeit_min"] for e in einsaetze),
        "kitzfunde": len(kitz),
        "kitze_kitzfunde": sum(k["anzahl"] for k in kitz),
    }

    # Gegenprobe: Kitze pro Tag und Revier aus Protokoll und Kitzfunden
    ein_k = Counter()
    for e in einsaetze:
        ein_k[(e["datum"], e["revier"])] += e["kitze"]
    kf_k = Counter()
    for k in kitz:
        kf_k[(k["fund_datum"], k["revier"])] += k["anzahl"]
    for key in sorted(set(ein_k) | set(kf_k)):
        if ein_k[key] != kf_k[key]:
            warnungen.append(f"Kitze stimmen nicht: {key}, Protokoll {ein_k[key]}, Kitzfunde {kf_k[key]}")

    return {"einsaetze": einsaetze, "kitzfunde": kitz, "ergebnis": ergebnis}


def lade_env():
    env = {}
    p = HERE.parent / ".env.local"
    if p.exists():
        for zeile in p.read_text(encoding="utf-8").splitlines():
            if "=" in zeile and not zeile.lstrip().startswith("#"):
                k, v = zeile.split("=", 1)
                env[k.strip()] = v.strip()
    return env


def ts(s):
    return datetime.fromisoformat(s.replace("Z", "+00:00"))


def schreibe(d):
    import httpx

    env = lade_env()
    key = env.get("SUPABASE_SERVICE_ROLE_KEY")
    url = env.get("SUPABASE_URL")
    if not key or not url:
        sys.exit("SUPABASE_URL oder SUPABASE_SERVICE_ROLE_KEY fehlt in .env.local")
    c = httpx.Client(base_url=url.rstrip("/") + "/rest/v1", timeout=30, headers={
        "apikey": key, "Authorization": f"Bearer {key}", "Content-Type": "application/json"})

    def get(pfad):
        r = c.get(pfad)
        r.raise_for_status()
        return r.json()

    def post(tabelle, zeilen):
        r = c.post(f"/{tabelle}", json=zeilen, headers={"Prefer": "return=representation"})
        r.raise_for_status()
        return r.json()

    hid = get(f"/hegeringe?name=eq.{HEGERING}&select=id")[0]["id"]
    reviere = {r["name"]: r["id"] for r in get(f"/reviere?hegering_id=eq.{hid}&select=id,name")}
    if len(reviere) != 6:
        sys.exit("Reviere fehlen. Zuerst db/seed/hegeringe.sql ausfuehren.")

    # Personen ohne Login anlegen, falls noch nicht vorhanden
    alle_personen = set()
    for e in d["einsaetze"]:
        alle_personen |= set(e["piloten"])
    for k in d["kitzfunde"]:
        alle_personen |= set(k["melder"])
    personen = {p["anzeigename"]: p["id"] for p in get("/personen?select=id,anzeigename")}
    neu = [{"anzeigename": n, "heimat_hegering_id": hid, "rolle": "gast"}
           for n in sorted(alle_personen - set(personen))]
    if neu:
        for p in post("personen", neu):
            personen[p["anzeigename"]] = p["id"]

    # Pächter als Kontakte
    alle_paechter = {n for e in d["einsaetze"] for n in e["paechter"]}
    paechter = {p["name"]: p["id"] for p in get(f"/paechter?hegering_id=eq.{hid}&select=id,name")}
    neu = [{"hegering_id": hid, "name": n} for n in sorted(alle_paechter - set(paechter))]
    if neu:
        for p in post("paechter", neu):
            paechter[p["name"]] = p["id"]

    # Einsaetze, Schluessel: Datum, Revier, Einsatzort
    vorhanden = {(e["datum"], e["revier_id"], e["einsatzort"]) for e in
                 get(f"/einsaetze?hegering_id=eq.{hid}&select=datum,revier_id,einsatzort")}
    neu_einsaetze = 0
    for e in d["einsaetze"]:
        rid = reviere[e["revier"]]
        if (e["datum"], rid, e["einsatzort"]) in vorhanden:
            continue
        zeile = {k: e[k] for k in ("datum", "einsatzort", "kitze", "ricken", "boecke", "fasane",
                                   "hasen", "kaninchen", "sonst_wild", "flaeche_ha",
                                   "flugzeit_min", "wetter", "bemerkungen")}
        zeile.update({"hegering_id": hid, "revier_id": rid, "kitze_gerettet": zeile.pop("kitze")})
        eid = post("einsaetze", [zeile])[0]["id"]
        if e["piloten"]:
            post("einsatz_piloten", [{"einsatz_id": eid, "person_id": personen[n]} for n in e["piloten"]])
        if e["paechter"]:
            post("einsatz_paechter", [{"einsatz_id": eid, "paechter_id": paechter[n]} for n in e["paechter"]])
        neu_einsaetze += 1

    # Kitzfunde, Schluessel: Meldezeitpunkt
    vorh_kf = {ts(k["gemeldet_am"]) for k in get(f"/kitzfunde?hegering_id=eq.{hid}&select=gemeldet_am")}
    neu_kf = 0
    for k in d["kitzfunde"]:
        if ts(k["gemeldet_am"]) in vorh_kf:
            continue
        post("kitzfunde", [{
            "hegering_id": hid,
            "revier_id": reviere[k["revier"]],
            "fund_datum": k["fund_datum"],
            "fund_uhrzeit": k["fund_uhrzeit"],
            "gemeldet_am": k["gemeldet_am"],
            "lat": k["lat"],
            "lng": k["lng"],
            "typ": k["typ"],
            "anzahl": k["anzahl"],
            "notiz": k["notiz"],
            "gemeldet_von": personen.get(k["melder"][0]) if k["melder"] else None,
            "gemeldet_von_text": k["melder_text"],
        }])
        neu_kf += 1

    print(f"Live: {neu_einsaetze} Einsaetze und {neu_kf} Kitzfunde neu angelegt.")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--live", action="store_true", help="in Supabase schreiben")
    ap.add_argument("--data-dir", default=str(DATA))
    args = ap.parse_args()

    dd = Path(args.data_dir)
    d = baue(dd / EINSATZ_CSV, dd / KITZ_CSV)

    if not KORREKTUR_DATEI.exists():
        sys.exit(f"Abbruch: {KORREKTUR_DATEI} fehlt. Ohne Korrekturen stimmen die Kennzahlen nicht. Nichts geschrieben.")

    print("Kennzahlen (Soll / Ist):")
    fehler = []
    for key, soll in ERWARTET.items():
        ist = d["ergebnis"][key]
        ok = abs(ist - soll) < 0.01
        print(f"  {key:16} {soll:>8} / {ist:<8} {'OK' if ok else 'ABWEICHUNG'}")
        if not ok:
            fehler.append(key)
    if warnungen:
        print("Warnungen:")
        for w in warnungen:
            print("  -", w)
    if fehler or warnungen:
        sys.exit("Abbruch: Kennzahlen oder Gegenprobe stimmen nicht. Nichts geschrieben.")

    if not args.live:
        print("Trockenlauf erfolgreich. Mit --live in die Datenbank schreiben.")
        return
    schreibe(d)


if __name__ == "__main__":
    main()
