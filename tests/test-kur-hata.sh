#!/usr/bin/env bash
# kur.sh hata yollari icin regresyon testi. Docker gerekmez.
# docker, curl ve sleep komutlari PATH uzerinde taklit edilir. Taklit psql ve sqlcmd,
# gercek araclarin davranisini birebir izler: ON_ERROR_STOP ve -b verilmezse betik
# hatasinda bile 0 koduyla doner.
# Kullanim: bash tests/test-kur-hata.sh
set -u
KOK="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
SATIR=1000

mkdir -p "$TMP/bin" "$TMP/is"
cp -R "$KOK/kur.sh" "$KOK/uret-veri.py" "$KOK/uret-boyut.py" "$KOK/sql" "$KOK/Dockerfile.superset" "$TMP/is/"

cat > "$TMP/bin/sleep" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB

cat > "$TMP/bin/curl" <<'STUB'
#!/usr/bin/env bash
# Stream Load yanitini senaryoya gore uretir.
url="${@: -1}"
tablo="${url#*/api/dwh/}"; tablo="${tablo%%/*}"
case "$tablo" in
  fact_satis) mod="${LOAD_FACT:-ok}"; beklenen="${FACT_SATIR:-1000}" ;;
  dim_urun)   mod="${LOAD_DIM:-ok}";  beklenen=5000 ;;
  dim_sube)   mod="${LOAD_DIM:-ok}";  beklenen=120 ;;
esac
case "$mod" in
  ok)    echo "{\"Status\":\"Success\",\"NumberLoadedRows\":$beklenen,\"NumberFilteredRows\":0,\"LoadTimeMs\":900}" ;;
  fail)  echo '{"Status":"Fail","Message":"too many filtered rows","NumberLoadedRows":0,"NumberFilteredRows":0,"LoadTimeMs":10}' ;;
  short) echo "{\"Status\":\"Success\",\"NumberLoadedRows\":$((beklenen - 1)),\"NumberFilteredRows\":0,\"LoadTimeMs\":900}" ;;
  filtered) echo "{\"Status\":\"Success\",\"NumberLoadedRows\":$beklenen,\"NumberFilteredRows\":3,\"LoadTimeMs\":900}" ;;
  down)  exit 7 ;;
esac
exit 0
STUB

cat > "$TMP/bin/docker" <<'STUB'
#!/usr/bin/env bash
sayi() {  # tablo -> beklenen satir sayisi, senaryo ile ezilebilir
  case "$1" in fact_satis) echo "${2:-1000}" ;; dim_urun) echo "${2:-5000}" ;; dim_sube) echo "${2:-120}" ;; esac
}
tum="$*"
[ "${1:-}" = "exec" ] || exit 0     # run, build, compose, cp
case "$tum" in
  *lab-doris-fe*"SHOW BACKENDS"*) [ "${BE_UP:-1}" = 1 ] && echo "Alive: true"; exit 0 ;;
  *lab-doris-fe*"count(*) FROM dwh."*)
    t="${tum##*dwh.}"; t="${t%% *}"; t="${t%\"}"
    case "$t" in fact_satis) v="${CNT_DORIS_FACT:-}" ;; dim_urun) v="${CNT_DORIS_URUN:-}" ;; dim_sube) v="${CNT_DORIS_SUBE:-}" ;; esac
    sayi "$t" "$v"; exit 0 ;;
  *lab-doris-fe*) exit 0 ;;
  *lab-postgres*)
    if [[ "$tum" == *"-f /tmp/ddl.sql"* ]]; then
      if [ "${PG_DDL_ERR:-0}" = 1 ]; then
        echo 'psql:/tmp/ddl.sql:3: ERROR:  syntax error' >&2
        [[ "$tum" == *"ON_ERROR_STOP=1"* ]] && exit 3
      fi
      exit 0
    fi
    if [[ "$tum" == *"count(*) FROM "* ]]; then
      t="${tum##*FROM }"; t="${t%% *}"
      case "$t" in fact_satis) v="${CNT_PG_FACT:-}" ;; dim_urun) v="${CNT_PG_URUN:-}" ;; dim_sube) v="${CNT_PG_SUBE:-}" ;; esac
      sayi "$t" "$v"; exit 0
    fi
    if [[ "$tum" == *'\copy'* ]]; then
      cat >/dev/null
      if [ "${PG_COPY_ERR:-0}" = 1 ]; then
        echo 'ERROR:  invalid input syntax' >&2
        [[ "$tum" == *"ON_ERROR_STOP=1"* ]] && exit 3
      fi
    fi
    exit 0 ;;
  *lab-mssql*)
    hatali=0
    if [[ "$tum" == *"-Q SELECT 1"* ]]; then [ "${MSSQL_UP:-1}" = 1 ] && exit 0; exit 1; fi
    if [[ "$tum" == *"-i /tmp/ddl.sql"* ]] && [ "${MSSQL_DDL_ERR:-0}" = 1 ]; then hatali=1; fi
    if [[ "$tum" == *"BULK INSERT"* ]] && [ "${MSSQL_BULK_ERR:-0}" = 1 ]; then hatali=1; fi
    if [ "$hatali" = 1 ]; then
      echo 'Msg 4860, Level 16, State 1: Cannot bulk load.'
      [[ "$tum" == *" -b "* ]] && exit 1
      exit 0
    fi
    if [[ "$tum" == *"count(*) FROM "* ]]; then
      t="${tum##*FROM }"; t="${t%% *}"
      case "$t" in fact_satis) v="${CNT_MSSQL_FACT:-}" ;; dim_urun) v="${CNT_MSSQL_URUN:-}" ;; dim_sube) v="${CNT_MSSQL_SUBE:-}" ;; esac
      sayi "$t" "$v"; exit 0
    fi
    exit 0 ;;
esac
exit 0
STUB
chmod +x "$TMP/bin/"*

gecen=0; kalan=0
# kos "ad" beklenen_sonuc(0|fail) "stderr'de aranacak metin" ENV=DEGER ...
kos() {
  local ad="$1" beklenen="$2" aranan="$3"; shift 3
  rm -rf "$TMP/is/csv" "$TMP/is/out"
  ( cd "$TMP/is" && env PATH="$TMP/bin:$PATH" "$@" bash kur.sh "$SATIR" ) >"$TMP/cikti" 2>"$TMP/hata"
  local kod=$?
  local ok=1
  if [ "$beklenen" = 0 ]; then
    [ "$kod" -eq 0 ] && grep -q "Laboratuvar hazir." "$TMP/cikti" || ok=0
  else
    [ "$kod" -ne 0 ] || ok=0
    grep -q "Laboratuvar hazir." "$TMP/cikti" && ok=0
    grep -q "$aranan" "$TMP/hata" "$TMP/cikti" || ok=0
  fi
  if [ "$ok" = 1 ]; then echo "GECTI   $ad (cikis=$kod)"; gecen=$((gecen+1))
  else echo "KALDI   $ad (cikis=$kod, aranan='$aranan')"; sed 's/^/        /' "$TMP/hata" | tail -3; kalan=$((kalan+1)); fi
}

kos "tum adimlar basarili"                         0 ""
kos "Doris BE hazir olmuyor (sure doluyor)"        1 "Doris BE hazir olmadi"      BE_UP=0
kos "SQL Server hazir olmuyor (sure doluyor)"      1 "SQL Server hazir olmadi"    MSSQL_UP=0
kos "Doris fact Stream Load Status=Fail"           1 "fact_satis"                 LOAD_FACT=fail
kos "Doris fact eksik satir yukledi"               1 "beklenen 1000 satir"        LOAD_FACT=short
kos "Doris boyut Stream Load Status=Fail"          1 "dim_urun"                   LOAD_DIM=fail
kos "Doris boyut satir reddetti"                   1 "reddedilen 3"               LOAD_DIM=filtered
kos "Doris Stream Load istegi gonderilemedi"       1 "istegi gonderilemedi"       LOAD_DIM=down
kos "PostgreSQL DDL hatasi"                        1 "ERROR"                      PG_DDL_ERR=1
kos "PostgreSQL COPY hatasi"                       1 "ERROR"                      PG_COPY_ERR=1
kos "SQL Server DDL hatasi"                        1 "SQL Server DDL calistirilamadi"                   MSSQL_DDL_ERR=1
kos "SQL Server BULK INSERT hatasi"                1 "Msg 4860"                   MSSQL_BULK_ERR=1
kos "Doris olgu tablosunda eksik satir"            1 "Doris fact_satis"           CNT_DORIS_FACT=999
kos "Doris boyut tablosunda eksik satir"           1 "Doris dim_sube"             CNT_DORIS_SUBE=0
kos "PostgreSQL olgu tablosunda eksik satir"       1 "PostgreSQL fact_satis"      CNT_PG_FACT=500
kos "PostgreSQL boyut tablosunda eksik satir"      1 "PostgreSQL dim_urun"        CNT_PG_URUN=4999
kos "SQL Server olgu tablosunda eksik satir"       1 "SQL Server fact_satis"      CNT_MSSQL_FACT=0
kos "SQL Server boyut tablosunda eksik satir"      1 "SQL Server dim_sube"        CNT_MSSQL_SUBE=119

echo "---"
echo "gecen: $gecen, kalan: $kalan"
[ "$kalan" -eq 0 ]
