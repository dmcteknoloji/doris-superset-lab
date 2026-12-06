#!/usr/bin/env bash
# Alti sorguyu SQL Server'da ucer kez calistirir. Sureler ms cinsinden out/olcum.csv
# dosyasina, baglam bilgisi out/olcum-baglam.txt dosyasina yazilir.
# SQL Server imaji yalniz amd64. Apple Silicon gibi arm64 bir ana makinede emulasyonla
# calisir ve burada yazilan sureler emulasyon dahil OLCULEN degerlerdir. Native sonuc
# icin ayni betigi x86 bir Linux makinede calistirin.
# Gecersiz ya da eksik bir kosu varsa sifirdan farkli kodla cikar.
set -u
cd "$(dirname "$0")"
# Her olcumden once gercek surumleri, imaj digest'lerini ve mimariyi out/ortam.json dosyasina kaydet
bash ./ortam-kaydet.sh || exit 1
# shellcheck source=olc-ortak.sh
. ./olc-ortak.sh
MSSQL_SA_PASSWORD="${MSSQL_SA_PASSWORD:-Lab_Parola_2026!}"
mkdir -p out
OLC_TXT=out/olcum-mssql.txt; : > "$OLC_TXT"
olc_baslat mssql

SQ=(); while IFS= read -r l; do [ -z "$l" ] || SQ+=("$l"); done < sql/sorgular-mssql.sql
if [ "${#SQ[@]}" -ne "$OLC_SORGU_SAYISI" ]; then
  echo "HATA: sql/sorgular-mssql.sql dosyasinda $OLC_SORGU_SAYISI sorgu bekleniyordu (${#SQ[@]} var)" >&2
  exit 1
fi

sqlcmd() { docker exec lab-mssql /opt/mssql-tools18/bin/sqlcmd -S localhost -U sa -P "$MSSQL_SA_PASSWORD" -C -b "$@"; }

mv_=$(sqlcmd -d dwh -h -1 -W -Q "SET NOCOUNT ON; SELECT CAST(SERVERPROPERTY('ProductVersion') AS varchar(40)) + ' ' + CAST(SERVERPROPERTY('ProductUpdateLevel') AS varchar(40))" 2>/dev/null | tr -d '\r' | head -1)
olc_baglam_yaz mssql "tarih=$(date -u +%Y-%m-%dT%H:%M:%SZ)" "depo_commit=$(olc_commit)" \
  "imaj=$(docker inspect -f '{{.Config.Image}}' lab-mssql 2>/dev/null)" "surum=${mv_:-bilinmiyor}" \
  "$(olc_mimari lab-mssql)" "birim=ms" \
  "onbellek=buffer pool kosular arasinda temizlenmez, ilk kosu sogukluk garantisi vermez"

n=0
for q in "${SQ[@]}"; do
  n=$((n+1))
  for r in 1 2 3; do
    cikti=$(sqlcmd -d dwh -Q "SET STATISTICS TIME ON; $q" 2>&1); rc=$?
    ms=$(echo "$cikti" | grep -oE "elapsed time = [0-9]+ ms" | tail -1 | grep -oE "[0-9]+")
    sat=$(echo "$cikti" | grep -oE "\([0-9]+ rows affected\)" | tail -1 | grep -oE "[0-9]+")
    if [ "$rc" -ne 0 ] || [ -z "$ms" ] || [ -z "$sat" ]; then
      olc_kaydet mssql "Q$n" "$r" "" "" hata "$(echo "$cikti" | grep -m1 -E '^Msg|^Sqlcmd|.')"
    else
      olc_kaydet mssql "Q$n" "$r" "$ms" "$sat" ok
    fi
  done
done

echo "Baglam: $OLC_BAGLAM"
olc_ozet mssql
