"""Superset uzerinden grafik veri surelerini olcer.

Hedef dataset, Apache Doris (dwh) veritabanindaki dwh.fact_satis tablosundan
bulunur. Birden fazla eslesme varsa ya da farkli bir dataset olcmek isterseniz
kimligi acikca verin:

    python3 olc-superset.py                    # dataset'i otomatik bul
    python3 olc-superset.py --dataset-id 7     # acik kimlik
    DATASET_ID=7 python3 olc-superset.py       # ayni sey, ortam degiskeniyle

Cikis kodu: 0 basarili, 1 API ya da sorgu hatasi, 2 dataset bulunamadi,
birden fazla eslesti ya da kimlik gecersiz.
"""
import argparse, json, os, sys, time, urllib.error, urllib.parse, urllib.request

VERITABANI_ADI = "Apache Doris (dwh)"
SEMA = "dwh"
TABLO = "fact_satis"


class Hata(Exception):
    def __init__(self, mesaj, kod=1):
        super().__init__(mesaj)
        self.kod = kod


def cagir(base, yol, veri=None, tok=None):
    r = urllib.request.Request(base + yol, data=json.dumps(veri).encode() if veri is not None else None,
                               method="POST" if veri is not None else "GET")
    r.add_header("Content-Type", "application/json")
    if tok:
        r.add_header("Authorization", "Bearer " + tok)
    try:
        with urllib.request.urlopen(r, timeout=300) as f:
            return json.loads(f.read().decode())
    except urllib.error.HTTPError as e:
        raise Hata("HTTP %d %s: %s" % (e.code, yol.split("?")[0], e.read().decode(errors="replace")[:200]))
    except (urllib.error.URLError, OSError) as e:
        raise Hata("Superset'e baglanilamadi (%s): %s" % (base, e))
    except ValueError as e:
        raise Hata("Gecersiz JSON yaniti %s: %s" % (yol.split("?")[0], e))


def dataset_bul(base, tok):
    """Hedef veritabani ve tablo icin tekil dataset kimligini dondurur."""
    q = "(filters:!((col:table_name,opr:eq,value:%s)),page_size:100)" % TABLO
    d = cagir(base, "/api/v1/dataset/?q=" + urllib.parse.quote(q, safe="(),:!"), tok=tok)
    adaylar = [x for x in d.get("result", [])
               if x.get("table_name") == TABLO
               and (x.get("database") or {}).get("database_name") == VERITABANI_ADI
               and (x.get("schema") in (SEMA, None, ""))]
    if not adaylar:
        raise Hata("%s veritabaninda %s.%s dataset'i bulunamadi. Once superset-kur.py calistirin "
                   "ya da --dataset-id verin." % (VERITABANI_ADI, SEMA, TABLO), 2)
    if len(adaylar) > 1:
        kimlikler = ", ".join(str(x["id"]) for x in adaylar)
        raise Hata("%s.%s icin birden fazla dataset var (kimlikler: %s). --dataset-id ile birini secin."
                   % (SEMA, TABLO, kimlikler), 2)
    return adaylar[0]["id"]


def dataset_dogrula(base, tok, kimlik):
    try:
        cagir(base, "/api/v1/dataset/%d" % kimlik, tok=tok)
    except Hata as e:
        raise Hata("dataset %d dogrulanamadi: %s" % (kimlik, e), 2)


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--dataset-id", type=int, default=(int(os.environ["DATASET_ID"]) if os.environ.get("DATASET_ID") else None))
    ap.add_argument("--url", default=os.environ.get("SUPERSET_URL", "http://localhost:8088"))
    a = ap.parse_args(argv)
    base = a.url.rstrip("/")

    # laboratuvarin herkese acik, README'de yazili varsayilan hesabi
    r = cagir(base, "/api/v1/security/login",
              {"username": "admin", "password": "labadmin123", "provider": "db", "refresh": True})  # parola-kapisi: sahte
    tok = r.get("access_token")
    if not tok:
        raise Hata("Superset girisi basarisiz: access_token donmedi")

    if a.dataset_id is not None:
        dataset_dogrula(base, tok, a.dataset_id)
        ds_id = a.dataset_id
        print("dataset id=%d (acik kimlik)" % ds_id)
    else:
        ds_id = dataset_bul(base, tok)
        print("dataset id=%d (%s, %s.%s)" % (ds_id, VERITABANI_ADI, SEMA, TABLO))

    ciro = {"expressionType": "SIMPLE", "column": {"column_name": "tutar", "type": "DECIMAL"},
            "aggregate": "SUM", "label": "Ciro"}
    sorgular = {
        "Toplam ciro (big number)": {"columns": [], "metrics": [ciro], "row_limit": 1},
        "Aylik ciro trendi": {"columns": [{"timeGrain": "P1M", "columnType": "BASE_AXIS", "sqlExpression": "tarih",
                                           "label": "ay", "expressionType": "SQL"}],
                              "metrics": [ciro], "row_limit": 1000},
        "Kanal kirilimi": {"columns": ["kanal"], "metrics": [ciro], "row_limit": 10},
        "Durum x kanal": {"columns": ["kanal", "durum"], "metrics": [ciro], "row_limit": 50},
    }
    print(f"{'Superset grafigi':28} {'1.':>8} {'2.':>8} {'3.':>8}  satir")
    print("-" * 62)
    hatali = 0
    for ad, q in sorgular.items():
        sureler = []; n = 0
        for _ in range(3):
            qc = {"datasource": {"id": ds_id, "type": "table"}, "force": True, "queries": [q],
                  "result_format": "json", "result_type": "full"}
            t0 = time.time()
            try:
                d = cagir(base, "/api/v1/chart/data", qc, tok)
            except Hata as e:
                print("  hata (%s): %s" % (ad, e), file=sys.stderr)
                sureler.append(None); hatali += 1
                break
            dt = time.time() - t0
            if not d.get("result"):
                print("  hata (%s): yanitta result yok" % ad, file=sys.stderr)
                sureler.append(None); hatali += 1
                break
            n = len(d["result"][0].get("data", []))
            sureler.append(dt)
        s = " ".join(f"{x:7.2f}s" if x else "   HATA" for x in sureler)
        print(f"{ad:28} {s}  {n}")
    if hatali:
        raise Hata("%d grafik sorgusu basarisiz oldu" % hatali)


if __name__ == "__main__":
    try:
        main()
    except Hata as e:
        print("HATA: %s" % e, file=sys.stderr)
        sys.exit(e.kod)
