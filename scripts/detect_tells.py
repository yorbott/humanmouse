#!/usr/bin/env python3
"""Meet de signalen waar gedragsmatige botdetectie naar kijkt, in je eigen opnames.

Dit is een detectie-hulpmiddel: het bouwt dezelfde kenmerken die een detector uit
muisbewegingen haalt, en laat zien welke daarvan 'mens' en 'gegenereerd' het sterkst
scheiden. Zo zie je waar een traject zichzelf verraadt.

Invoer: humanmouse-opnames (.json, "format":"humanmouse-recording") of CSV met
kolommen t,x,y (zoals `humanmouse record --csv`).

Twee manieren van gebruiken:

  # Eén set: samenvatting + bekende verdachte waarden (met voorbehoud)
  python3 scripts/detect_tells.py opname.json

  # Mens vs gegenereerd: welke kenmerken scheiden ze? (dit bouwt de detector)
  python3 scripts/detect_tells.py --human echt.json --bot humanmouse.json

Geen externe pakketten nodig; alleen de standaardbibliotheek.
"""
import argparse
import json
import math
import statistics as st
from pathlib import Path


# ---------------------------------------------------------------------------
# Inlezen
# ---------------------------------------------------------------------------

def load_trials(path):
    """Geeft een lijst van bewegingen terug: elk {t:[...], x:[...], y:[...],
    target:(x,y)|None, width:float|None, press:float|None}."""
    p = Path(path)
    text = p.read_text(encoding="utf-8", errors="replace")
    if p.suffix.lower() == ".json":
        data = json.loads(text)
        out = []
        for tr in data.get("trials", []):
            s = tr.get("samples", [])
            if len(s) < 4:
                continue
            out.append({
                "t": [float(k["t"]) for k in s],
                "x": [float(k["position"]["x"]) for k in s],
                "y": [float(k["position"]["y"]) for k in s],
                "target": (float(tr["target"]["x"]), float(tr["target"]["y"])) if "target" in tr else None,
                "width": float(tr["width"]) if tr.get("width") else None,
                "press": float(tr["pressTime"]) if tr.get("pressTime") is not None else None,
            })
        return out
    # CSV: t,x,y, één doorlopende opname -> in bewegingen knippen op stilstand-pauzes
    rows = []
    for line in text.splitlines():
        parts = line.replace(";", ",").split(",")
        if len(parts) < 3:
            continue
        try:
            rows.append((float(parts[0]), float(parts[1]), float(parts[2])))
        except ValueError:
            continue  # koprij o.i.d.
    return segment_csv(rows)


def segment_csv(rows, gap=0.4, min_dist=8.0, min_len=4):
    """Knipt een doorlopende opname in bewegingen: een pauze (geen verplaatsing >gap s)
    scheidt twee bewegingen."""
    trials, cur = [], []
    last_move_t = None
    for (t, x, y) in rows:
        if cur:
            moved = math.hypot(x - cur[-1][1], y - cur[-1][2]) > 0.5
            if moved:
                last_move_t = t
            elif last_move_t is not None and t - last_move_t > gap:
                trials.append(cur)
                cur = []
                last_move_t = None
                continue
        cur.append((t, x, y))
    if cur:
        trials.append(cur)
    out = []
    for seg in trials:
        if len(seg) < min_len:
            continue
        dist = math.hypot(seg[-1][1] - seg[0][1], seg[-1][2] - seg[0][2])
        if dist < min_dist:
            continue
        out.append({"t": [r[0] for r in seg], "x": [r[1] for r in seg],
                    "y": [r[2] for r in seg], "target": None, "width": None, "press": None})
    return out


# ---------------------------------------------------------------------------
# Kleine wiskunde-helpers
# ---------------------------------------------------------------------------

def diffs(a):
    return [a[i + 1] - a[i] for i in range(len(a) - 1)]


def finite_mean(a):
    a = [v for v in a if v is not None and math.isfinite(v)]
    return st.fmean(a) if a else float("nan")


def speeds(tr):
    out = []
    for i in range(len(tr["t"]) - 1):
        dt = tr["t"][i + 1] - tr["t"][i]
        if dt <= 0:
            continue
        d = math.hypot(tr["x"][i + 1] - tr["x"][i], tr["y"][i + 1] - tr["y"][i])
        out.append(d / dt)
    return out


def observed_times(tr):
    """De tijdstippen die één gemeenschappelijke waarnemer zou loggen: rond de cursor af op
    hele pixels en houd een sample alleen als die pixel verandert. Identiek toegepast op mens
    en bot haalt dit het verschil in opnamemethode eruit (mens op verandering bemonsterd, bot
    elk gepost sample), zodat de report-interval-kenmerken dezelfde lens vergelijken en geen
    meetartefact meer zijn. Trage fases laten bij beiden een gat vallen, snelle niet."""
    t, x, y = tr["t"], tr["x"], tr["y"]
    times = []
    last = None
    for i in range(len(t)):
        q = (round(x[i]), round(y[i]))
        if q != last:
            times.append(t[i])
            last = q
    return times


# ---------------------------------------------------------------------------
# Kenmerken per beweging — de signalen waar detectoren op letten
# ---------------------------------------------------------------------------

def features(tr):
    t, x, y = tr["t"], tr["x"], tr["y"]
    n = len(t)
    f = {}

    # --- Kinematiek ---
    sp = speeds(tr)
    if not sp:
        return None
    duration = t[-1] - t[0]
    path = sum(math.hypot(x[i + 1] - x[i], y[i + 1] - y[i]) for i in range(n - 1))
    straight = math.hypot(x[-1] - x[0], y[-1] - y[0])
    f["duur_s"] = duration
    f["afstand_pt"] = straight
    f["rechtheid"] = straight / path if path > 0 else float("nan")  # 1 = kaarsrecht
    peak = max(sp)
    mean_sp = st.fmean(sp)
    f["piek_snelheid"] = peak
    f["piek_over_gem"] = peak / mean_sp if mean_sp > 0 else float("nan")  # ~1.8-2.2 bij mensen
    # waar in de beweging valt de piek (0=begin,1=eind)? mensen ~0.3-0.45
    cum = 0.0
    cumt = [0.0]
    for i in range(len(sp)):
        cum += t[i + 1] - t[i]
        cumt.append(cum)
    f["piek_positie"] = cumt[sp.index(peak)] / duration if duration > 0 else float("nan")

    # submovements / correcties: aantal snelheidsdalen (lokale minima onder 60% piek)
    subs = 0
    for i in range(1, len(sp) - 1):
        if sp[i] < sp[i - 1] and sp[i] < sp[i + 1] and sp[i] < 0.6 * peak:
            subs += 1
    f["correcties"] = subs

    # jerk (gladheid): genormaliseerde gemiddelde |jerk|; echte beweging is glad maar niet pérfect
    acc = [(sp[i + 1] - sp[i]) / max(t[i + 2] - t[i + 1], 1e-6) for i in range(len(sp) - 1)]
    jerk = diffs(acc)
    if jerk and duration > 0 and straight > 0:
        nj = math.sqrt(st.fmean([j * j for j in jerk])) * (duration ** 3) / straight
        f["jerk_genormaliseerd"] = nj

    # --- Bemonstering / timing (sterk signaal voor synthese) ---
    # Bekeken door dezelfde waarnemer-lens voor mens én bot (zie observed_times): de intervallen
    # meten dan één gemeenschappelijke observer, niet hoe elk signaal is opgenomen. Zonder dit is
    # dit een opname-artefact (mens op verandering, bot elk sample), geen echt botsignaal.
    obs = observed_times(tr)
    dt = [obs[i + 1] - obs[i] for i in range(len(obs) - 1) if obs[i + 1] - obs[i] > 0]
    if dt:
        md = st.fmean(dt)
        f["dt_gem_ms"] = md * 1000
        f["dt_variatie"] = (st.pstdev(dt) / md) if md > 0 and len(dt) > 1 else 0.0  # CV: echt ~0.2-0.6
    # subpixel: echte hardware rapporteert hele pixels; subpixelcoördinaten = synthese
    whole = sum(1 for v in x + y if abs(v - round(v)) < 1e-6)
    f["heel_pixel_fractie"] = whole / (2 * n)
    # unieke dt-waarden: een vaste modelstap geeft weinig unieke waarden
    if dt:
        f["dt_uniek_fractie"] = len(set(round(v, 5) for v in dt)) / len(dt)

    # --- Geometrie ---
    angs = []
    for i in range(n - 2):
        ax, ay = x[i + 1] - x[i], y[i + 1] - y[i]
        bx, by = x[i + 2] - x[i + 1], y[i + 2] - y[i + 1]
        la, lb = math.hypot(ax, ay), math.hypot(bx, by)
        if la > 1e-6 and lb > 1e-6:
            c = max(-1.0, min(1.0, (ax * bx + ay * by) / (la * lb)))
            angs.append(math.acos(c))
    if angs:
        f["hoekverandering_gem"] = st.fmean(angs)

    # --- Mikken (alleen met doel) ---
    if tr["target"] is not None:
        tx, ty = tr["target"]
        end_err = math.hypot(x[-1] - tx, y[-1] - ty)
        f["eind_fout_pt"] = end_err
        # overshoot: maximale afstand langs de bewegingsas voorbij het doel
        dirx, diry = tx - x[0], ty - y[0]
        L = math.hypot(dirx, diry)
        if L > 1e-6:
            dirx, diry = dirx / L, diry / L
            maxalong = max((x[i] - x[0]) * dirx + (y[i] - y[0]) * diry for i in range(n))
            f["overshoot_pt"] = max(0.0, maxalong - L)
        if tr["width"]:
            idx = math.log2(L / tr["width"] + 1) if L > 0 else 0  # Fitts' index of difficulty
            f["fitts_id"] = idx
    return f


# ---------------------------------------------------------------------------
# Signalen over bewegingen heen — de sterkste verraders van een generator
# ---------------------------------------------------------------------------

def population_tells(trials, feats):
    out = {}
    # 1) Fitts: R^2 van bewegingstijd vs index of difficulty. Mensen ~0.6-0.9.
    pts = [(f["fitts_id"], f["duur_s"]) for f in feats if "fitts_id" in f and f["fitts_id"] > 0]
    if len(pts) >= 8:
        out["fitts_R2"] = r_squared([p[0] for p in pts], [p[1] for p in pts])

    # 2) Herhaalbaarheid: lijken bewegingen met gelijk doel te veel op elkaar?
    #    (sjabloon- of seed-hergebruik). Lage afstand = verdacht.
    labeled = [tr for tr in trials if tr["target"] is not None]
    rep = repeatability(labeled)
    if rep is not None:
        out["zelfgelijkenis"] = rep  # mediane genormaliseerde afstand tot de meest gelijkende; laag = verdacht

    # 3) Te lage spreiding: variatiecoëfficiënt van kerngetallen over de hele set.
    for key in ("piek_over_gem", "rechtheid", "piek_positie"):
        vals = [f[key] for f in feats if key in f and math.isfinite(f[key])]
        if len(vals) >= 8 and st.fmean(vals) != 0:
            out[f"spreiding[{key}]"] = st.pstdev(vals) / abs(st.fmean(vals))
    return out


def repeatability(labeled, bins=48):
    """Voor bewegingen met vergelijkbaar doel: mediane afstand tot de meest gelijkende
    andere beweging, na herbemonstering op gelijke lengte en schaling op de afstand.
    Laag = de generator herhaalt zichzelf (sjabloon/seed), een duidelijk botsignaal."""
    curves = {}
    for tr in labeled:
        tx, ty = tr["target"]
        key = (round((tx - tr["x"][0]) / 40), round((ty - tr["y"][0]) / 40))
        c = resample_norm(tr, bins)
        if c:
            curves.setdefault(key, []).append(c)
    dists = []
    for group in curves.values():
        if len(group) < 2:
            continue
        for i in range(len(group)):
            best = min(curve_dist(group[i], group[j]) for j in range(len(group)) if j != i)
            if math.isfinite(best):
                dists.append(best)
    return st.median(dists) if dists else None


def resample_norm(tr, bins):
    x, y = tr["x"], tr["y"]
    L = math.hypot(x[-1] - x[0], y[-1] - y[0])
    if L < 1e-6:
        return None
    # cumulatieve booglengte
    cl = [0.0]
    for i in range(len(x) - 1):
        cl.append(cl[-1] + math.hypot(x[i + 1] - x[i], y[i + 1] - y[i]))
    total = cl[-1]
    if total < 1e-6:
        return None
    pts = []
    for b in range(bins + 1):
        target = total * b / bins
        i = 0
        while i < len(cl) - 1 and cl[i + 1] < target:
            i += 1
        span = cl[i + 1] - cl[i] if i + 1 < len(cl) else 1e-6
        frac = (target - cl[i]) / span if span > 1e-6 else 0
        px = x[i] + (x[i + 1] - x[i]) * frac if i + 1 < len(x) else x[-1]
        py = y[i] + (y[i + 1] - y[i]) * frac if i + 1 < len(y) else y[-1]
        pts.append(((px - x[0]) / L, (py - y[0]) / L))  # geschaald op afstand
    return pts


def curve_dist(a, b):
    return st.fmean([math.hypot(a[i][0] - b[i][0], a[i][1] - b[i][1]) for i in range(len(a))])


def r_squared(xs, ys):
    n = len(xs)
    mx, my = st.fmean(xs), st.fmean(ys)
    sxx = sum((v - mx) ** 2 for v in xs)
    sxy = sum((xs[i] - mx) * (ys[i] - my) for i in range(n))
    if sxx == 0:
        return float("nan")
    b = sxy / sxx
    a = my - b * mx
    ss_res = sum((ys[i] - (a + b * xs[i])) ** 2 for i in range(n))
    ss_tot = sum((v - my) ** 2 for v in ys)
    return 1 - ss_res / ss_tot if ss_tot > 0 else float("nan")


# ---------------------------------------------------------------------------
# Scheidbaarheid: hoe goed splitst één kenmerk mens van bot? (AUC via rangen)
# ---------------------------------------------------------------------------

def auc(human_vals, bot_vals):
    """AUC van een enkel-kenmerk-classifier = kans dat een willekeurige bot hoger scoort
    dan een willekeurige mens. 0.5 = nutteloos, dichter bij 0 of 1 = sterk signaal."""
    hv = [v for v in human_vals if math.isfinite(v)]
    bv = [v for v in bot_vals if math.isfinite(v)]
    if not hv or not bv:
        return float("nan"), 0
    wins = 0.0
    for b in bv:
        for h in hv:
            if b > h:
                wins += 1
            elif b == h:
                wins += 0.5
    return wins / (len(hv) * len(bv)), min(len(hv), len(bv))


def summarize(feats):
    keys = sorted({k for f in feats for k in f})
    return {k: [f[k] for f in feats if k in f and math.isfinite(f[k])] for k in keys}


def main():
    ap = argparse.ArgumentParser(description="Meet botdetectie-signalen in je eigen opnames.")
    ap.add_argument("files", nargs="*", help="opname(s) voor één-set-analyse")
    ap.add_argument("--human", help="opname van echte bewegingen")
    ap.add_argument("--bot", help="opname van gegenereerde bewegingen")
    args = ap.parse_args()

    if args.human and args.bot:
        h = load_trials(args.human)
        b = load_trials(args.bot)
        hf = [x for x in (features(t) for t in h) if x]
        bf = [x for x in (features(t) for t in b) if x]
        print(f"Mens: {len(hf)} bewegingen   Gegenereerd: {len(bf)} bewegingen\n")
        hs, bs = summarize(hf), summarize(bf)
        rows = []
        for k in sorted(set(hs) | set(bs)):
            if k not in hs or k not in bs:
                continue
            a, nmin = auc(hs[k], bs[k])
            if not math.isfinite(a):
                continue
            rows.append((abs(a - 0.5), a, k, finite_mean(hs[k]), finite_mean(bs[k])))
        rows.sort(reverse=True)
        print(f"{'kenmerk':24} {'AUC':>6} {'mens':>12} {'bot':>12}   scheiding")
        print("-" * 74)
        for strength, a, k, hm, bm in rows:
            bar = "#" * int(strength * 40)
            print(f"{k:24} {a:6.2f} {hm:12.3f} {bm:12.3f}   {bar}")
        print("\nAUC ver van 0.50 = dit kenmerk verraadt de generator. "
              "Boven 0.5: bot heeft hogere waarden; onder 0.5: lagere.")
        # populatiesignalen naast elkaar
        pth, ptb = population_tells(h, hf), population_tells(b, bf)
        if pth or ptb:
            print(f"\n{'over de hele set':24} {'mens':>12} {'bot':>12}")
            print("-" * 52)
            def cell(d, k):
                v = d.get(k)
                return f"{v:12.3f}" if v is not None and math.isfinite(v) else f"{'—':>12}"
            for k in sorted(set(pth) | set(ptb)):
                print(f"{k:24} {cell(pth, k)} {cell(ptb, k)}")
        return

    if not args.files:
        ap.error("geef opname(s), of gebruik --human en --bot")
    trials = []
    for fpath in args.files:
        trials += load_trials(fpath)
    feats = [x for x in (features(t) for t in trials) if x]
    if not feats:
        print("Geen bruikbare bewegingen gevonden.")
        return
    print(f"{len(feats)} bewegingen.\n")
    s = summarize(feats)
    print(f"{'kenmerk':24} {'mediaan':>12} {'p10':>10} {'p90':>10}")
    print("-" * 60)
    for k in sorted(s):
        v = sorted(s[k])
        if not v:
            continue
        p10 = v[int(0.1 * (len(v) - 1))]
        p90 = v[int(0.9 * (len(v) - 1))]
        print(f"{k:24} {st.median(v):12.3f} {p10:10.3f} {p90:10.3f}")
    print("\nOver de hele set (botsignalen):")
    for k, val in population_tells(trials, feats).items():
        print(f"  {k:22} {val:.3f}")
    print(flag_text())


def flag_text():
    return (
        "\nVuistregels uit de literatuur (grof, niet als harde grens gebruiken):\n"
        "  rechtheid dicht bij 1.00, hoek_verandering ~0, correcties=0  -> te recht/te glad\n"
        "  piek_over_gem ver van ~1.8-2.2, piek_positie buiten ~0.3-0.45 -> onnatuurlijk profiel\n"
        "  dt_variatie < ~0.1 of dt_uniek_fractie laag                  -> te regelmatige bemonstering\n"
        "  heel_pixel_fractie < ~0.98                                   -> subpixelcoordinaten (synthese)\n"
        "  fitts_R2 heel hoog (>0.97) of heel laag (<0.2)               -> te perfect of geen Fitts-verband\n"
        "  zelfgelijkenis laag                                          -> bewegingen lijken te veel op elkaar\n"
    )


if __name__ == "__main__":
    main()
