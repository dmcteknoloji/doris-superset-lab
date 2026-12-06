#!/usr/bin/env bash
# Calisan laboratuvari dogrular. kur.sh bittikten sonra calistirilir (CI icin yazildi,
# elle de kullanilabilir). Sure ya da performans esigi icermez, yalniz dogruluk bakar.
#   Doris, PostgreSQL, SQL Server: olgu ve boyut tablolarinin satir sayisi, join'li bir
#   sorgunun toplam satiri. Superset: saglik yaniti, dataset, bir grafik veri sorgusu.
# Kullanim: bash tests/canli-dogrulama.sh [satir_sayisi]
set -u
cd "$(dirname "$0")/.." || exit 1
SATIR="${1:-100000}"
MSSQL_SA_PASSWORD="${MSSQL_SA_PASSWORD:-Lab_Parola_2026!}"
gecen=0; kalan=0
kontrol() {  # ad beklenen bulunan
  if [ "$2" = "$3" ]; then echo "GECTI   $1 ($3)"; gecen=$((gecen+1))
  else echo "KALDI   $1 (beklenen $2, bulunan '$3')"; kalan=$((kalan+1)); fi
}
temiz() { tr -d '[:space:]'; }
sorgu_mssql() {
  docker exec lab-mssql /opt/mssql-tools18/bin/sqlcmd -S localhost -U sa -P "$MSSQL_SA_PASSWORD" -C -b -d dwh -h -1 -W -Q "SET NOCOUNT ON; $1" 2>&1
}

for kayit in "fact_satis:$SATIR" "dim_urun:5000" "dim_sube:120"; do
  t="${kayit%%:*}"; b="${kayit##*:}"
  kontrol "Doris $t satir sayisi" "$b" "$(docker exec lab-doris-fe mysql -N -h127.0.0.1 -P9030 -uroot -e "SELECT count(*) FROM dwh.$t" 2>&1 | temiz)"
  kontrol "PostgreSQL $t satir sayisi" "$b" "$(docker exec lab-postgres psql -U lab -d dwh -tA -c "SELECT count(*) FROM $t" 2>&1 | temiz)"
  kontrol "SQL Server $t satir sayisi" "$b" "$(sorgu_mssql "SELECT count(*) FROM $t" | temiz)"
done

# Join'li sorgu: her olgu satirinin 1..120 araliginda bir subesi var, toplam satir korunmali
JOIN="SELECT sum(adet) FROM (SELECT s.bolge, count(*) AS adet FROM FACT f JOIN dim_sube s ON f.sube_id=s.sube_id GROUP BY s.bolge) x"
kontrol "Doris join sorgusu toplami" "$SATIR" "$(docker exec lab-doris-fe mysql -N -h127.0.0.1 -P9030 -uroot -e "$(echo "$JOIN" | sed 's/FACT/dwh.fact_satis/; s/dim_sube/dwh.dim_sube/')" 2>&1 | temiz)"
kontrol "PostgreSQL join sorgusu toplami" "$SATIR" "$(docker exec lab-postgres psql -U lab -d dwh -tA -c "${JOIN/FACT/fact_satis}" 2>&1 | temiz)"
kontrol "SQL Server join sorgusu toplami" "$SATIR" "$(sorgu_mssql "${JOIN/FACT/fact_satis}" | temiz)"
# satir sonu sorunu (yedinci tuzak): durum alani tam 'tamamlandi' olmali
for m in doris pg mssql; do
  case $m in
    doris) v=$(docker exec lab-doris-fe mysql -N -h127.0.0.1 -P9030 -uroot -e "SELECT count(*) FROM dwh.fact_satis WHERE durum='tamamlandi'" 2>&1 | temiz) ;;
    pg)    v=$(docker exec lab-postgres psql -U lab -d dwh -tA -c "SELECT count(*) FROM fact_satis WHERE durum='tamamlandi'" 2>&1 | temiz) ;;
    mssql) v=$(sorgu_mssql "SELECT count(*) FROM fact_satis WHERE durum='tamamlandi'" | temiz) ;;
  esac
  if [ "${v:-0}" -gt 0 ] 2>/dev/null; then echo "GECTI   $m durum='tamamlandi' filtresi satir donduruyor ($v)"; gecen=$((gecen+1))
  else echo "KALDI   $m durum='tamamlandi' filtresi bos ya da hatali ('$v')"; kalan=$((kalan+1)); fi
done

# Superset
saglik=""
for _ in $(seq 1 30); do
  saglik=$(curl -s http://localhost:8088/health || true)
  [ "$saglik" = "OK" ] && break
  sleep 4
done
kontrol "Superset /health yaniti" "OK" "$saglik"

python3 superset-kur.py > /tmp/superset-kur.out 2>&1 || { cat /tmp/superset-kur.out; kalan=$((kalan+1)); echo "KALDI   superset-kur.py basarisiz"; }
DS=$(grep -oE 'dataset olustu id=[0-9]+' /tmp/superset-kur.out | grep -oE '[0-9]+$')
python3 -I - "${DS:-0}" "$SATIR" <<'PY'
import json, sys, urllib.request
ds, beklenen = int(sys.argv[1]), int(sys.argv[2])
def cagir(yol, veri=None, tok=None):
    r = urllib.request.Request("http://localhost:8088" + yol, data=json.dumps(veri).encode() if veri is not None else None,
                               method="POST" if veri is not None else "GET")
    r.add_header("Content-Type", "application/json")
    if tok: r.add_header("Authorization", "Bearer " + tok)
    return json.loads(urllib.request.urlopen(r, timeout=300).read().decode())
try:
    tok = cagir("/api/v1/security/login", {"username": "admin", "password": "labadmin123", "provider": "db"})["access_token"]  # parola-kapisi: sahte
    d = cagir("/api/v1/chart/data", {"datasource": {"id": ds, "type": "table"}, "force": True,
              "queries": [{"columns": [], "metrics": ["count"], "row_limit": 1}],
              "result_format": "json", "result_type": "full"}, tok)
    sonuc = d["result"][0]["data"][0]["count"]
except Exception as e:
    print("KALDI   Superset grafik veri sorgusu (dataset %d): %s" % (ds, e)); sys.exit(1)
if sonuc != beklenen:
    print("KALDI   Superset grafik veri sorgusu (beklenen %d, bulunan %s)" % (beklenen, sonuc)); sys.exit(1)
print("GECTI   Superset grafik veri sorgusu dataset %d (%d)" % (ds, sonuc))
PY
if [ $? -eq 0 ]; then gecen=$((gecen+1)); else kalan=$((kalan+1)); fi

echo "---"; echo "gecen: $gecen, kalan: $kalan"
[ "$kalan" -eq 0 ]
