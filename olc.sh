#!/usr/bin/env bash
# Alti sorguyu Doris ve PostgreSQL'de ucer kez calistirir.
# Cikti: out/olcum.csv (makinece okunur, tum sureler ms), out/olcum-ham.txt,
# out/olcum-baglam.txt (surum, mimari, onbellek kosullari) ve ekrana ozet.
# Gecersiz ya da eksik bir kosu varsa sifirdan farkli kodla cikar.
set -u
cd "$(dirname "$0")"
# Her olcumden once gercek surumleri, imaj digest'lerini ve mimariyi out/ortam.json dosyasina kaydet
bash ./ortam-kaydet.sh || exit 1
# shellcheck source=olc-ortak.sh
. ./olc-ortak.sh
mkdir -p out
OLC_TXT=out/olcum-ham.txt; : > "$OLC_TXT"
olc_baslat doris pg

DORIS=(); while IFS= read -r l; do DORIS+=("$l"); done < <(grep -v '^--' sql/sorgular-doris.sql | grep -v '^$')
PGQ=();   while IFS= read -r l; do PGQ+=("$l");   done < <(grep -v '^--' sql/sorgular-pg.sql    | grep -v '^$')
if [ "${#DORIS[@]}" -ne "$OLC_SORGU_SAYISI" ] || [ "${#PGQ[@]}" -ne "$OLC_SORGU_SAYISI" ]; then
  echo "HATA: sorgu dosyalarinda $OLC_SORGU_SAYISI sorgu bekleniyordu (doris=${#DORIS[@]}, pg=${#PGQ[@]})" >&2
  exit 1
fi

dv=$(docker exec lab-doris-fe mysql -N -h127.0.0.1 -P9030 -uroot -e "SELECT @@version_comment" 2>/dev/null | tr -d '\r' | head -1)
pv=$(docker exec lab-postgres psql -U lab -d dwh -tA -c "SHOW server_version" 2>/dev/null | tr -d '\r' | head -1)
olc_baglam_yaz doris "tarih=$(date -u +%Y-%m-%dT%H:%M:%SZ)" "depo_commit=$(olc_commit)" \
  "imaj=$(docker inspect -f '{{.Config.Image}}' lab-doris-fe 2>/dev/null)" "surum=${dv:-bilinmiyor}" \
  "$(olc_mimari lab-doris-fe)" "birim=ms" \
  "onbellek=SQL onbellegi her sorguda kapatilir (enable_sql_cache=false), sayfa onbellegi kosular arasinda temizlenmez, ilk kosu sogukluk garantisi vermez"
olc_baglam_yaz pg "imaj=$(docker inspect -f '{{.Config.Image}}' lab-postgres 2>/dev/null)" "surum=${pv:-bilinmiyor}" \
  "$(olc_mimari lab-postgres)" "birim=ms" \
  "onbellek=shared_buffers ve isletim sistemi onbellegi kosular arasinda temizlenmez, ilk kosu sogukluk garantisi vermez"

for q in 0 1 2 3 4 5; do
  n=$((q+1))
  for r in 1 2 3; do
    # Doris: mysql -vvv "N rows in set (X.XX sec)" yazar, saniyeyi ms'ye ceviriyoruz
    raw=$(docker exec lab-doris-fe bash -lc "mysql -vvv -h127.0.0.1 -P9030 -uroot -e \"USE dwh; SET enable_sql_cache=false; ${DORIS[$q]}\"" 2>&1); rc=$?
    ozet=$(echo "$raw" | grep -oE '[0-9]+ rows? in set \([0-9]+\.[0-9]+ sec\)' | tail -1)
    if [ "$rc" -ne 0 ] || echo "$raw" | grep -q "^ERROR" || [ -z "$ozet" ]; then
      olc_kaydet doris "Q$n" "$r" "" "" hata "$(echo "$raw" | grep -m1 -E '^ERROR|.' )"
    else
      sat=$(echo "$ozet" | grep -oE '^[0-9]+')
      sn=$(echo "$ozet" | grep -oE '\([0-9]+\.[0-9]+' | tr -d '(')
      ms=$(python3 -c "print(round(float('$sn')*1000))")
      olc_kaydet doris "Q$n" "$r" "$ms" "$sat" ok
    fi
    praw=$(printf '\\timing on\n%s\n' "${PGQ[$q]}" | docker exec -i lab-postgres psql -U lab -d dwh -v ON_ERROR_STOP=1 2>&1); prc=$?
    pt=$(echo "$praw" | grep -oE 'Time: [0-9.]+ ms' | tail -1 | grep -oE '[0-9.]+')
    if [ "$prc" -ne 0 ] || echo "$praw" | grep -q "^ERROR" || [ -z "$pt" ]; then
      olc_kaydet pg "Q$n" "$r" "" "" hata "$(echo "$praw" | grep -m1 -E '^ERROR|.')"
    else
      psat=$(echo "$praw" | grep -oE '^\([0-9]+ rows?\)' | tail -1 | grep -oE '[0-9]+')
      pms=$(python3 -c "print(round(float('$pt')))")
      olc_kaydet pg "Q$n" "$r" "$pms" "${psat:-}" ok
    fi
  done
done

echo "Baglam: $OLC_BAGLAM"
olc_ozet doris pg
