#!/usr/bin/env bash
# olc.sh ve olc-mssql.sh icin regresyon testi. Docker gerekmez, docker komutu
# PATH uzerinde taklit edilir. Taklit, cagri sirasina gore hangi sorgu ve kosunun
# calistigini bilir (6 sorgu x 3 kosu) ve senaryoya gore hata ya da sure uretir.
# Kullanim: bash tests/test-olc-cikti.sh
set -u
KOK="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin" "$TMP/is"
cp -R "$KOK/olc.sh" "$KOK/olc-mssql.sh" "$KOK/sql" "$TMP/is/"
[ -f "$KOK/olc-ortak.sh" ] && cp "$KOK/olc-ortak.sh" "$TMP/is/"
# ortam-kaydet.sh (baska bir PR ile gelebilir) bu testin konusu degil: varsa etkisiz bir yedekle degistir
if [ -f "$KOK/ortam-kaydet.sh" ]; then printf '#!/usr/bin/env bash\nexit 0\n' > "$TMP/is/ortam-kaydet.sh"; fi

cat > "$TMP/bin/docker" <<'STUB'
#!/usr/bin/env bash
tum="$*"
sayac() {  # motor -> kosu numarasi (1..18), dosyada tutulur
  local f="$STUB_DIR/sayac-$1"; local n=0; [ -f "$f" ] && n=$(cat "$f"); n=$((n+1)); echo "$n" > "$f"; echo "$n"
}
hata_mi() {  # motor sira -> 0 ise bu cagri hatali olmali
  local q=$((($2-1)/3+1)) r=$((($2-1)%3+1))
  [[ ",${FAIL:-}," == *",$1:$q:$r,"* ]] || [[ ",${FAIL:-}," == *",$1:all,"* ]]
}
case "$1" in
  info) echo "${HOST_ARCH:-aarch64}"; exit 0 ;;
  inspect) echo "imaj:etiket"; exit 0 ;;
esac
[ "$1" = exec ] || exit 0
case "$tum" in
  *"uname -m"*)
    case "$tum" in *lab-mssql*) echo "${MSSQL_ARCH:-x86_64}" ;; *) echo "${HOST_ARCH:-aarch64}" ;; esac; exit 0 ;;
  *@@version_comment*) echo "Doris version doris-4.0.8"; exit 0 ;;
  *"SHOW server_version"*) echo "16.9"; exit 0 ;;
  *ProductVersion*) echo "17.0.4025.1 CU8"; exit 0 ;;
  *lab-doris-fe*"USE dwh"*)
    k=$(sayac doris); q=$((($k-1)/3+1)); r=$((($k-1)%3+1))
    if hata_mi doris "$k"; then
      [ "${FAIL:-}" = "doris:all" ] && exit 1
      echo "ERROR 1105 (HY000) at line 1: errCode = 2, detailMessage = boom"; exit 0
    fi
    sat=$((q*10)); [ "${ROWS_DRIFT:-0}" = 1 ] && [ "$q" = 2 ] && sat=$((sat+r))
    printf 'x\n%d rows in set (%d.%02d sec)\n' "$sat" "$q" "$((50+r*10))"; exit 0 ;;
  *lab-postgres*)
    k=$(sayac pg); q=$((($k-1)/3+1)); r=$((($k-1)%3+1)); cat >/dev/null
    if hata_mi pg "$k"; then
      [ "${FAIL:-}" = "pg:all" ] && exit 1
      echo "ERROR:  relation does not exist"; exit 3
    fi
    printf 'Timing is on.\n (x)\n(%d rows)\nTime: %d.123 ms\n' "$((q*10))" "$((q*1000+r*10))"; exit 0 ;;
  *lab-mssql*)
    k=$(sayac mssql); q=$((($k-1)/3+1)); r=$((($k-1)%3+1))
    if hata_mi mssql "$k"; then
      echo "Msg 207, Level 16, State 1: Invalid column name."; [[ "$tum" == *" -b "* ]] && exit 1; exit 0
    fi
    if [ "${NO_TIMING:-0}" = 1 ]; then printf '(%d rows affected)\n' "$((q*10))"; exit 0; fi
    printf '(%d rows affected)\n\n SQL Server Execution Times:\n   CPU time = 5 ms,  elapsed time = %d ms.\n' "$((q*10))" "$((q*2000+r*100))"; exit 0 ;;
esac
exit 0
STUB
chmod +x "$TMP/bin/docker"

gecen=0; kalan=0
# kos ad betik beklenen(0|1) "stderr'de aranacak" ENV=.. : sonuc dosyalari $TMP/is/out altinda
kos() {
  local ad="$1" betik="$2" beklenen="$3" aranan="$4"; shift 4
  rm -rf "$TMP/is/out" "$TMP/sayac-"*
  ( cd "$TMP/is" && env PATH="$TMP/bin:$PATH" STUB_DIR="$TMP" "$@" bash "$betik" ) >"$TMP/cikti" 2>"$TMP/hata"
  local kod=$? ok=1
  if [ "$beklenen" = 0 ]; then [ "$kod" -eq 0 ] || ok=0
  else [ "$kod" -ne 0 ] || ok=0; fi
  if [ -n "$aranan" ]; then grep -q -- "$aranan" "$TMP/hata" "$TMP/cikti" || ok=0; fi
  if [ "$ok" = 1 ]; then echo "GECTI   $ad (cikis=$kod)"; gecen=$((gecen+1))
  else echo "KALDI   $ad (cikis=$kod, aranan='$aranan')"; tail -3 "$TMP/hata" | sed 's/^/        /'; kalan=$((kalan+1)); fi
}
kontrol() {  # ad komut...
  local ad="$1"; shift
  if "$@"; then echo "GECTI   $ad"; gecen=$((gecen+1)); else echo "KALDI   $ad"; kalan=$((kalan+1)); fi
}
csv() { cat "$TMP/is/out/olcum.csv"; }

kos "olc.sh basarili koşu" olc.sh 0 "TOPLAM"
kontrol "csv: baslik ve 36 kayit (2 motor x 6 sorgu x 3 kosu)" bash -c "[ \$(wc -l < '$TMP/is/out/olcum.csv') -eq 37 ] && head -1 '$TMP/is/out/olcum.csv' | grep -q '^motor,sorgu,kosu,sure_ms,satir,durum,ayrinti\$'"
kontrol "birim: Doris 1.60 sn ms'ye cevrildi (1600)" grep -q '^doris,Q1,1,1600,10,ok' "$TMP/is/out/olcum.csv"
kontrol "birim: PostgreSQL 1010.123 ms (1010)" grep -q '^pg,Q1,1,1010,10,ok' "$TMP/is/out/olcum.csv"
kontrol "medyan Doris Q1 = 1700" bash -c "grep -E '^doris +Q1 ' '$TMP/cikti' | grep -q '  1700 '"
kontrol "baglam: motor, surum, mimari, onbellek yazildi" bash -c "grep -q '^\[doris\]' '$TMP/is/out/olcum-baglam.txt' && grep -q 'surum=Doris version doris-4.0.8' '$TMP/is/out/olcum-baglam.txt' && grep -q 'konteyner_mimari=' '$TMP/is/out/olcum-baglam.txt' && grep -q 'onbellek=SQL onbellegi' '$TMP/is/out/olcum-baglam.txt'"

kos "olc.sh Doris Q3 kosu 2 hata verir" olc.sh 1 "motor=doris sorgu=Q3 kosu=2" FAIL=doris:3:2
kontrol "hatali kosu csv'de durum=hata" grep -q '^doris,Q3,2,,,hata,' "$TMP/is/out/olcum.csv"
kos "olc.sh PostgreSQL Q5 kosu 1 hata verir" olc.sh 1 "motor=pg sorgu=Q5 kosu=1" FAIL=pg:5:1
kos "olc.sh docker komutu hep hata verir" olc.sh 1 "motor=doris sorgu=Q1 kosu=1" FAIL=doris:all
kontrol "36 hatali kosudan 18'i Doris icin raporlandi" bash -c "[ \$(grep -c 'motor=doris' '$TMP/hata') -ge 18 ]"
kos "olc.sh kosular arasi satir sayisi degisti" olc.sh 1 "satir sayisi degisti" ROWS_DRIFT=1

kos "olc-mssql.sh basarili" olc-mssql.sh 0 "TOPLAM"
kontrol "mssql csv: ms ve satir kaydi" grep -q '^mssql,Q1,1,2100,10,ok' "$TMP/is/out/olcum.csv"
kontrol "baglam: emulasyon=evet (amd64 konteyner, arm64 ana makine)" grep -q 'emulasyon=evet' "$TMP/is/out/olcum-baglam.txt"
kos "olc-mssql.sh native ortam (x86_64 ana makine)" olc-mssql.sh 0 "" HOST_ARCH=x86_64
kontrol "baglam: emulasyon=hayir" grep -q 'emulasyon=hayir' "$TMP/is/out/olcum-baglam.txt"
kos "olc-mssql.sh Q4 kosu 3 SQL hatasi" olc-mssql.sh 1 "motor=mssql sorgu=Q4 kosu=3" FAIL=mssql:4:3
kos "olc-mssql.sh sure satiri yok (NA)" olc-mssql.sh 1 "motor=mssql sorgu=Q1 kosu=1" NO_TIMING=1

echo "---"; echo "gecen: $gecen, kalan: $kalan"
[ "$kalan" -eq 0 ]
