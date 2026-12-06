#!/usr/bin/env bash
# olc.sh ve olc-mssql.sh icin ortak islevler. Dogrudan calistirilmaz, "source" edilir.
#
# Kayit bicimi (out/olcum.csv), tum motorlarda ayni birim:
#   motor,sorgu,kosu,sure_ms,satir,durum,ayrinti
# durum: ok ya da hata. Hatali kosuda sure_ms bos, ayrinti ilk hata satiridir.

OLC_CSV="${OLC_CSV:-out/olcum.csv}"
OLC_BAGLAM="${OLC_BAGLAM:-out/olcum-baglam.txt}"
OLC_KOSU_SAYISI="${OLC_KOSU_SAYISI:-3}"
OLC_SORGU_SAYISI="${OLC_SORGU_SAYISI:-6}"

# olc_baslat motor... : bu motorlarin eski satirlarini siler, basligi hazirlar.
olc_baslat() {
  mkdir -p "$(dirname "$OLC_CSV")"
  if [ ! -f "$OLC_CSV" ]; then
    echo "motor,sorgu,kosu,sure_ms,satir,durum,ayrinti" > "$OLC_CSV"
  fi
  local m tmp
  for m in "$@"; do
    tmp="$OLC_CSV.tmp"
    grep -v "^$m," "$OLC_CSV" > "$tmp" || true
    mv "$tmp" "$OLC_CSV"
  done
}

# olc_kaydet motor sorgu kosu sure_ms satir durum ayrinti
olc_kaydet() {
  local ayr="${7:-}"
  ayr="${ayr//,/;}"; ayr="${ayr//$'\r'/}"; ayr="${ayr//$'\n'/ }"
  echo "$1,$2,$3,$4,$5,$6,$ayr" >> "$OLC_CSV"
  local satir
  if [ "$6" = ok ]; then
    satir="$1 $2 run$3 $4 ms satir=$5"
  else
    satir="$1 $2 run$3 HATA"
    echo "HATA: motor=$1 sorgu=$2 kosu=$3: $ayr" >&2
  fi
  echo "$satir"
  [ -z "${OLC_TXT:-}" ] || echo "$satir" >> "$OLC_TXT"
}

# olc_baglam_yaz motor anahtar=deger ... : baglam dosyasinda motorun blogunu yeniler
olc_baglam_yaz() {
  local motor="$1"; shift
  mkdir -p "$(dirname "$OLC_BAGLAM")"
  [ -f "$OLC_BAGLAM" ] || : > "$OLC_BAGLAM"
  awk -v b="[$motor]" '/^\[/ { atla = ($0 == b) } !atla' "$OLC_BAGLAM" > "$OLC_BAGLAM.tmp" && mv "$OLC_BAGLAM.tmp" "$OLC_BAGLAM"
  { echo "[$motor]"; local kv; for kv in "$@"; do echo "$kv"; done; } >> "$OLC_BAGLAM"
}

# Docker konteynerinin mimarisi ve ana makine mimarisi, emulasyon var mi
olc_mimari() {  # konteyner
  local kon ana
  kon=$(docker exec "$1" uname -m 2>/dev/null | tr -d '\r') || kon=""
  ana=$(docker info --format '{{.Architecture}}' 2>/dev/null | tr -d '\r') || ana=""
  [ -n "$kon" ] || kon="bilinmiyor"
  [ -n "$ana" ] || ana="bilinmiyor"
  local emu="hayir"
  case "$kon/$ana" in
    x86_64/aarch64|x86_64/arm64|aarch64/x86_64|arm64/x86_64) emu="evet" ;;
    bilinmiyor/*|*/bilinmiyor) emu="bilinmiyor" ;;
  esac
  echo "konteyner_mimari=$kon docker_ana_makine_mimari=$ana emulasyon=$emu"
}

olc_commit() {
  git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --short HEAD 2>/dev/null || echo "bilinmiyor"
}

# olc_ozet motor... : her motor icin sorgu bazinda n, en iyi, medyan ve medyan toplamini
# yazar. Eksik ya da hatali kosu varsa HATA listesini stderr'e yazar ve 1 dondurur.
olc_ozet() {
  python3 - "$OLC_CSV" "$OLC_KOSU_SAYISI" "$OLC_SORGU_SAYISI" "$@" <<'PY'
import csv, statistics, sys
dosya, kosu_n, sorgu_n = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
motorlar = sys.argv[4:]
satirlar = list(csv.DictReader(open(dosya, newline="")))
hata = []
print()
print("Ozet (birim: ms, medyan %d kosu uzerinden, en iyi kosu yaninda)" % kosu_n)
print("%-8s %-5s %3s %10s %10s %7s" % ("motor", "sorgu", "n", "medyan", "en_iyi", "satir"))
for m in motorlar:
    toplam = 0.0
    for i in range(1, sorgu_n + 1):
        q = "Q%d" % i
        kayit = [r for r in satirlar if r["motor"] == m and r["sorgu"] == q]
        ok = [r for r in kayit if r["durum"] == "ok" and r["sure_ms"] != ""]
        for r in kayit:
            if r["durum"] != "ok":
                hata.append("motor=%s sorgu=%s kosu=%s: %s" % (m, q, r["kosu"], r["ayrinti"] or "hata"))
        if len(ok) != kosu_n:
            hata.append("motor=%s sorgu=%s: %d gecerli kosu var, %d bekleniyordu" % (m, q, len(ok), kosu_n))
        satirset = sorted(set(r["satir"] for r in ok))
        if len(satirset) > 1:
            hata.append("motor=%s sorgu=%s: kosular arasinda donen satir sayisi degisti (%s)" % (m, q, ", ".join(satirset)))
        if ok:
            ms = [float(r["sure_ms"]) for r in ok]
            med = statistics.median(ms); toplam += med
            print("%-8s %-5s %3d %10.0f %10.0f %7s" % (m, q, len(ok), med, min(ms), "/".join(satirset)))
        else:
            print("%-8s %-5s %3d %10s %10s %7s" % (m, q, 0, "HATA", "HATA", "-"))
    print("%-8s %-5s %3s %10.0f" % (m, "TOPLAM", "", toplam))
# motorlar arasi satir sayisi tutarliligi (uyari)
for i in range(1, sorgu_n + 1):
    q = "Q%d" % i
    s = {}
    for m in motorlar:
        v = sorted(set(r["satir"] for r in satirlar if r["motor"] == m and r["sorgu"] == q and r["durum"] == "ok"))
        if v: s[m] = "/".join(v)
    if len(set(s.values())) > 1:
        print("UYARI: %s motorlar arasi satir sayisi farkli: %s" % (q, s))
if hata:
    print(file=sys.stderr)
    for h in hata:
        print("HATA: " + h, file=sys.stderr)
    sys.exit(1)
PY
}
