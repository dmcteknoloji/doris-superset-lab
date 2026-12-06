"""olc-superset.py icin regresyon testi. Gercek Superset gerekmez: yerel bir
taklit sunucu login, dataset listesi ve chart/data uclarini yanitlar ve gelen
isteklerdeki datasource.id degerlerini kaydeder.

Kullanim: python3 -I tests/test-olc-superset.py [betik_yolu]
"""
import http.server, json, os, subprocess, sys, threading, unittest, urllib.parse

KOK = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BETIK = sys.argv.pop(1) if len(sys.argv) > 1 else os.path.join(KOK, "olc-superset.py")

DORIS = {"database_name": "Apache Doris (dwh)", "id": 2}
BASKA = {"database_name": "Baska Veritabani", "id": 3}


class Taklit(http.server.BaseHTTPRequestHandler):
    durum = {}

    def log_message(self, *a):
        pass

    def _yanit(self, kod, govde):
        b = json.dumps(govde).encode()
        self.send_response(kod); self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)

    def do_POST(self):
        n = int(self.headers.get("Content-Length", 0))
        veri = json.loads(self.rfile.read(n) or b"{}")
        d = Taklit.durum
        if self.path.startswith("/api/v1/security/login"):
            if d.get("login_hata"):
                return self._yanit(401, {"message": "Bad credentials"})
            return self._yanit(200, {"access_token": "tok", "refresh_token": "r"})
        if self.path.startswith("/api/v1/chart/data"):
            d["chart_istekleri"].append(veri["datasource"]["id"])
            if d.get("chart_hata"):
                return self._yanit(400, {"message": "boom"})
            return self._yanit(200, {"result": [{"data": [{"x": 1}, {"x": 2}]}]})
        self._yanit(404, {})

    def do_GET(self):
        d = Taklit.durum
        d["liste_istekleri"].append(self.path)
        if self.path.startswith("/api/v1/dataset/?q="):
            if d.get("liste_hata"):
                return self._yanit(500, {"message": "db down"})
            return self._yanit(200, {"result": d["liste"]})
        if self.path.startswith("/api/v1/dataset/"):
            kimlik = int(self.path.rsplit("/", 1)[1])
            if kimlik in d.get("var_olanlar", []):
                return self._yanit(200, {"result": {"id": kimlik}})
            return self._yanit(404, {"message": "Not found"})
        self._yanit(404, {})


class Test(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Taklit)
        cls.url = "http://127.0.0.1:%d" % cls.srv.server_port
        threading.Thread(target=cls.srv.serve_forever, daemon=True).start()

    @classmethod
    def tearDownClass(cls):
        cls.srv.shutdown()

    def kos(self, liste=None, *argumanlar, **durum):
        Taklit.durum = dict(durum, liste=liste or [], chart_istekleri=[], liste_istekleri=[])
        env = {k: v for k, v in os.environ.items() if k != "DATASET_ID"}
        env["SUPERSET_URL"] = self.url
        p = subprocess.run([sys.executable, "-I", BETIK, *argumanlar], capture_output=True, text=True, env=env, timeout=60)
        return p, Taklit.durum

    def test_otomatik_bulunan_kimlik_kullanilir(self):
        liste = [
            {"id": 1, "table_name": "baska_tablo", "schema": "dwh", "database": DORIS},
            {"id": 5, "table_name": "fact_satis", "schema": "dwh", "database": BASKA},
            {"id": 7, "table_name": "fact_satis", "schema": "dwh", "database": DORIS},
        ]
        p, d = self.kos(liste)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(d["chart_istekleri"], [7] * 12)

    def test_acik_kimlik(self):
        p, d = self.kos([], "--dataset-id", "42", var_olanlar=[42])
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(d["chart_istekleri"], [42] * 12)
        self.assertFalse([x for x in d["liste_istekleri"] if "?q=" in x], "acik kimlikte liste sorgulanmamali")

    def test_olmayan_acik_kimlik(self):
        p, d = self.kos([], "--dataset-id", "99", var_olanlar=[42])
        self.assertEqual(p.returncode, 2)
        self.assertIn("99", p.stderr)
        self.assertEqual(d["chart_istekleri"], [])

    def test_eslesme_yok(self):
        liste = [{"id": 5, "table_name": "fact_satis", "schema": "dwh", "database": BASKA}]
        p, d = self.kos(liste)
        self.assertEqual(p.returncode, 2)
        self.assertIn("bulunamadi", p.stderr)
        self.assertEqual(d["chart_istekleri"], [])

    def test_birden_fazla_eslesme(self):
        liste = [{"id": 7, "table_name": "fact_satis", "schema": "dwh", "database": DORIS},
                 {"id": 9, "table_name": "fact_satis", "schema": "dwh", "database": DORIS}]
        p, d = self.kos(liste)
        self.assertEqual(p.returncode, 2)
        self.assertIn("7, 9", p.stderr)
        self.assertEqual(d["chart_istekleri"], [])

    def test_liste_api_hatasi(self):
        p, d = self.kos([], liste_hata=True)
        self.assertEqual(p.returncode, 1)
        self.assertIn("HTTP 500", p.stderr)
        self.assertEqual(d["chart_istekleri"], [])

    def test_chart_sorgusu_basarisiz(self):
        liste = [{"id": 7, "table_name": "fact_satis", "schema": "dwh", "database": DORIS}]
        p, d = self.kos(liste, chart_hata=True)
        self.assertEqual(p.returncode, 1)
        self.assertIn("HTTP 400", p.stderr)

    def test_giris_hatasi(self):
        p, d = self.kos([], login_hata=True)
        self.assertEqual(p.returncode, 1)
        self.assertIn("HTTP 401", p.stderr)

    def test_sunucu_yok(self):
        env = dict(os.environ, SUPERSET_URL="http://127.0.0.1:9")
        p = subprocess.run([sys.executable, "-I", BETIK], capture_output=True, text=True, env=env, timeout=60)
        self.assertEqual(p.returncode, 1)
        self.assertIn("baglanilamadi", p.stderr)


if __name__ == "__main__":
    unittest.main(verbosity=2)
