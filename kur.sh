#!/usr/bin/env bash
# Laboratuvari sifirdan ayaga kaldirir: konteynerler, semalar, veri, indeksler.
# Kullanim:  bash kur.sh [satir_sayisi]     ornek: bash kur.sh 20000000
set -euo pipefail
SATIR="${1:-20000000}"
MSSQL_SA_PASSWORD="${MSSQL_SA_PASSWORD:-Lab_Parola_2026!}"
export MSSQL_SA_PASSWORD
trap 'echo "HATA: kur.sh $LINENO. satirdaki komut basarisiz oldu" >&2' ERR

bekle() { printf "  %s" "$1"; }
tamam() { echo " tamam"; }

# Hata yolu: servis adi ve nedenle birlikte sifirdan farkli kodla cik.
hata() { echo >&2; echo "HATA: $*" >&2; exit 1; }

# bekle_hazir "servis adi" deneme_sayisi aralik_sn komut...
# Komut basarili olana kadar tekrarlar. Sure dolarsa hata ile cikar.
bekle_hazir() {
  local ad="$1" deneme="$2" aralik="$3"; shift 3
  local i
  for i in $(seq 1 "$deneme"); do
    if "$@"; then return 0; fi
    sleep "$aralik"
  done
  hata "$ad hazir olmadi ($((deneme * aralik)) sn beklendi)"
}

# Stream Load yanitini dogrular: Status, yuklenen satir ve reddedilen satir.
# Kullanim: doris_yukleme_kontrol dosya.json tablo beklenen_satir
doris_yukleme_kontrol() {
  python3 - "$1" "$2" "$3" <<'PY' || hata "Doris Stream Load basarisiz: $2"
import json, sys
dosya, tablo, beklenen = sys.argv[1], sys.argv[2], int(sys.argv[3])
try:
    d = json.load(open(dosya))
except Exception as e:
    sys.exit("    yanit okunamadi (%s): %s" % (dosya, e))
yuklenen = int(d.get("NumberLoadedRows", 0))
reddedilen = int(d.get("NumberFilteredRows", 0))
print("    %s: %s, %s satir, %s reddedildi, %.1f sn" % (
    tablo, d.get("Status"), format(yuklenen, ","), reddedilen, d.get("LoadTimeMs", 0) / 1000))
if d.get("Status") not in ("Success", "Publish Timeout"):
    sys.exit("    Status=%s Message=%s" % (d.get("Status"), str(d.get("Message", ""))[:200]))
if reddedilen != 0 or yuklenen != beklenen:
    sys.exit("    beklenen %d satir, yuklenen %d, reddedilen %d" % (beklenen, yuklenen, reddedilen))
PY
}

doris_fe_hazir() {
  docker exec lab-doris-fe mysql -h127.0.0.1 -P9030 -uroot -e 'SHOW BACKENDS\G' 2>/dev/null | grep -q "Alive: true"
}
mssql_hazir() {
  docker exec lab-mssql /opt/mssql-tools18/bin/sqlcmd -S localhost -U sa -P "$MSSQL_SA_PASSWORD" -C -Q "SELECT 1" >/dev/null 2>&1
}
sqlcmd() {
  docker exec lab-mssql /opt/mssql-tools18/bin/sqlcmd -S localhost -U sa -P "$MSSQL_SA_PASSWORD" -C -b "$@"
}

echo "== 1/8  Doris icin kernel ayari"
docker run --rm --privileged alpine sysctl -w vm.max_map_count=2000000 >/dev/null
tamam

echo "== 2/8  Superset imaji derleniyor (PostgreSQL + Doris + SQL Server surucululeri)"
docker build -q -f Dockerfile.superset -t lab-superset:6.1.0-doris . >/dev/null
tamam

echo "== 3/8  Konteynerler baslatiliyor"
# Bind mount dizinlerini compose olusturursa Linux'ta root sahipli olur ve veri uretimi
# csv/ icine yazamaz. Once kullanici olarak olustur.
mkdir -p csv out data/fe-log data/be-log
docker compose up -d doris-fe postgres redis >/dev/null
sleep 30
docker compose up -d doris-be mssql superset >/dev/null
bekle "Doris BE kayit olana kadar bekleniyor"
bekle_hazir "Doris BE" 40 8 doris_fe_hazir
tamam

echo "== 4/8  Superset ilk kurulum"
docker exec lab-superset /app/.venv/bin/superset db upgrade >/dev/null 2>&1
docker exec lab-superset /app/.venv/bin/superset fab create-admin \
  --username admin --firstname Lab --lastname Admin \
  --email admin@lab.local --password labadmin123 >/dev/null 2>&1 || true
docker exec lab-superset /app/.venv/bin/superset init >/dev/null 2>&1
tamam

echo "== 5/8  Veri uretiliyor ($SATIR satir)"
mkdir -p csv out
python3 uret-veri.py "$SATIR" csv/fact_satis.csv
python3 uret-boyut.py

echo "== 6/8  Semalar"
docker cp sql/doris-ddl.sql lab-doris-fe:/tmp/ddl.sql >/dev/null
docker exec lab-doris-fe bash -lc "mysql -h127.0.0.1 -P9030 -uroot < /tmp/ddl.sql"
docker exec lab-postgres psql -U lab -d superset -c "CREATE DATABASE dwh OWNER lab;" >/dev/null 2>&1 || true
docker cp sql/pg-ddl.sql lab-postgres:/tmp/ddl.sql >/dev/null
docker exec lab-postgres psql -U lab -d dwh -v ON_ERROR_STOP=1 -f /tmp/ddl.sql >/dev/null
bekle "SQL Server acilana kadar bekleniyor"
bekle_hazir "SQL Server" 40 10 mssql_hazir
tamam
docker cp sql/mssql-ddl.sql lab-mssql:/tmp/ddl.sql >/dev/null
cikti=$(sqlcmd -i /tmp/ddl.sql 2>&1) || { echo "$cikti" >&2; hata "SQL Server DDL calistirilamadi"; }

echo "== 7/8  Veri yukleniyor"
echo "  Doris (Stream Load, BE portuna)"
for tablo in dim_urun dim_sube; do
  case $tablo in
    dim_urun) K="urun_id,urun_adi,kategori,marka" ;;
    dim_sube) K="sube_id,sube_adi,sehir,bolge" ;;
  esac
  curl -s --location-trusted -u root: -H "Expect:100-continue" -H "column_separator:," \
    -H "format:csv" -H "columns:$K" -T "csv/$tablo.csv" \
    "http://localhost:8040/api/dwh/$tablo/_stream_load" > "out/doris-load-$tablo.json" \
    || hata "Doris Stream Load istegi gonderilemedi: $tablo"
  case $tablo in dim_urun) BEKLENEN=5000 ;; dim_sube) BEKLENEN=120 ;; esac
  doris_yukleme_kontrol "out/doris-load-$tablo.json" "$tablo" "$BEKLENEN"
done
curl -s --location-trusted -u root: -H "Expect:100-continue" -H "column_separator:," -H "format:csv" \
  -H "columns:satis_id,tarih,musteri_id,urun_id,sube_id,kanal,adet,birim_fiyat,tutar,indirim,durum" \
  -T csv/fact_satis.csv "http://localhost:8040/api/dwh/fact_satis/_stream_load" > out/doris-load.json \
  || hata "Doris Stream Load istegi gonderilemedi: fact_satis"
doris_yukleme_kontrol out/doris-load.json fact_satis "$SATIR"

echo "  PostgreSQL (COPY)"
docker exec -i lab-postgres psql -U lab -d dwh -v ON_ERROR_STOP=1 -c "\copy dim_urun FROM STDIN WITH (FORMAT csv)" < csv/dim_urun.csv >/dev/null
docker exec -i lab-postgres psql -U lab -d dwh -v ON_ERROR_STOP=1 -c "\copy dim_sube FROM STDIN WITH (FORMAT csv)" < csv/dim_sube.csv >/dev/null
docker exec -i lab-postgres psql -U lab -d dwh -v ON_ERROR_STOP=1 -c "\copy fact_satis FROM STDIN WITH (FORMAT csv)" < csv/fact_satis.csv

echo "  SQL Server (BULK INSERT, ROWTERMINATOR 0x0d0a)"
sqlcmd -d dwh -Q "
BULK INSERT fact_satis FROM '/csv/fact_satis.csv' WITH (FIELDTERMINATOR=',', ROWTERMINATOR='0x0d0a', TABLOCK, BATCHSIZE=500000);
BULK INSERT dim_urun   FROM '/csv/dim_urun.csv'   WITH (FIELDTERMINATOR=',', ROWTERMINATOR='0x0d0a', TABLOCK);
BULK INSERT dim_sube   FROM '/csv/dim_sube.csv'   WITH (FIELDTERMINATOR=',', ROWTERMINATOR='0x0d0a', TABLOCK);" | tail -2

echo "== 8/8  Indeksler ve istatistikler"
for ix in "ix_fact_tarih ON fact_satis(tarih)" "ix_fact_urun ON fact_satis(urun_id)" "ix_fact_sube ON fact_satis(sube_id)"; do
  docker exec lab-postgres psql -U lab -d dwh -c "CREATE INDEX $ix;" >/dev/null
done
docker exec lab-postgres psql -U lab -d dwh -c "VACUUM ANALYZE fact_satis;" >/dev/null
docker exec lab-postgres psql -U lab -d dwh -c "ANALYZE dim_urun;" >/dev/null
docker exec lab-postgres psql -U lab -d dwh -c "ANALYZE dim_sube;" >/dev/null
sqlcmd -d dwh -Q "
CREATE INDEX ix_fact_tarih ON fact_satis(tarih);
CREATE INDEX ix_fact_urun  ON fact_satis(urun_id);
CREATE INDEX ix_fact_sube  ON fact_satis(sube_id);
UPDATE STATISTICS fact_satis WITH FULLSCAN;
UPDATE STATISTICS dim_urun; UPDATE STATISTICS dim_sube;" >/dev/null

echo "== Dogrulama  (Doris, PostgreSQL, SQL Server satir sayilari)"
sayi_kontrol() {  # motor tablo gercek beklenen
  local g="${3//[[:space:]]/}"
  if [ "$g" != "$4" ]; then
    hata "$1 $2 tablosunda satir sayisi beklenenden farkli: bulunan '${3:-bos}', beklenen $4"
  fi
  echo "    $1 $2: $g"
}
for kayit in "fact_satis:$SATIR" "dim_urun:5000" "dim_sube:120"; do
  tablo="${kayit%%:*}"; beklenen="${kayit##*:}"
  d=$(docker exec lab-doris-fe mysql -N -h127.0.0.1 -P9030 -uroot -e "SELECT count(*) FROM dwh.$tablo") \
    || hata "Doris $tablo satir sayisi okunamadi"
  sayi_kontrol Doris "$tablo" "$d" "$beklenen"
  p=$(docker exec lab-postgres psql -U lab -d dwh -tA -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM $tablo") \
    || hata "PostgreSQL $tablo satir sayisi okunamadi"
  sayi_kontrol PostgreSQL "$tablo" "$p" "$beklenen"
  m=$(sqlcmd -d dwh -h -1 -W -Q "SET NOCOUNT ON; SELECT count(*) FROM $tablo") \
    || hata "SQL Server $tablo satir sayisi okunamadi"
  sayi_kontrol "SQL Server" "$tablo" "$m" "$beklenen"
done

cat <<'SON'

Laboratuvar hazir.

  Superset       http://localhost:8088     admin / labadmin123
  Doris (MySQL)  localhost:9030            kullanici root, parola yok
  PostgreSQL     localhost:55432           lab / labpass, veritabani dwh
  SQL Server     localhost:11433           sa / $MSSQL_SA_PASSWORD, veritabani dwh

Siradaki adimlar:
  bash olc.sh                 alti sorgu, Doris ve PostgreSQL
  bash olc-mssql.sh           ayni alti sorgu, SQL Server
  python3 superset-kur.py     Superset baglantisi, dataset, dort grafik, dashboard
  bash sqlserver-katalog.sh   Doris'ten SQL Server'a federasyon
SON
