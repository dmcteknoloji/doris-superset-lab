#!/usr/bin/env bash
# Yayimlanan portlarin varsayilan olarak yalniz 127.0.0.1 uzerinde oldugunu ve
# uzak erisim dosyasinin bunu bilerek actigini dogrular. Docker daemon gerekmez,
# yalniz "docker compose config" kullanilir.
# Kullanim: bash tests/test-portlar.sh
set -u
KOK="$(cd "$(dirname "$0")/.." && pwd)"
cd "$KOK" || exit 1
gecen=0; kalan=0
kontrol() {  # ad kosul_sonucu
  if [ "$2" = 0 ]; then echo "GECTI   $1"; gecen=$((gecen+1)); else echo "KALDI   $1"; kalan=$((kalan+1)); fi
}
liste() {  # host_ip:published satirlari
  jq -r '.services[] | (.ports // [])[] | "\(.host_ip // "bos"):\(.published)"' | sort
}

VARSAYILAN="$(docker compose config --format json | liste)"
SAYI=$(printf '%s\n' "$VARSAYILAN" | grep -c .)
echo "varsayilan yayinlanan port sayisi: $SAYI"
[ "$SAYI" -eq 6 ]; kontrol "alti port yayimlaniyor" $?
printf '%s\n' "$VARSAYILAN" | grep -qv '^127\.0\.0\.1:'; [ $? -ne 0 ]
kontrol "varsayilanda her port 127.0.0.1 uzerinde" $?

UZAK="$(COMPOSE_FILE=docker-compose.yml:docker-compose.uzak.yml docker compose config --format json | liste)"
SAYI_UZAK=$(printf '%s\n' "$UZAK" | grep -c .)
[ "$SAYI_UZAK" -eq 6 ]; kontrol "uzak dosyada da alti port var, cift tanim yok" $?
printf '%s\n' "$UZAK" | grep -qv '^0\.0\.0\.0:'; [ $? -ne 0 ]
kontrol "uzak dosyada her port 0.0.0.0 uzerinde" $?

# Ayni port numaralari iki yapilandirmada da ayni olmali
A="$(printf '%s\n' "$VARSAYILAN" | cut -d: -f2 | sort | tr '\n' ' ')"
B="$(printf '%s\n' "$UZAK" | cut -d: -f2 | sort | tr '\n' ' ')"
[ "$A" = "$B" ]; kontrol "port numaralari iki yapilandirmada ayni ($A)" $?

echo "---"; echo "gecen: $gecen, kalan: $kalan"
[ "$kalan" -eq 0 ]
