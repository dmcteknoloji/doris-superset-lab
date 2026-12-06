#!/usr/bin/env bash
# Konteynerleri ve volume'leri kaldirir. Uretilen CSV dosyalarini da siler.
set -u
docker compose down -v
rm -rf csv out jdbc
echo "Laboratuvar kaldirildi. Imajlar duruyor, silmek icin:"
echo "  docker compose config --images | xargs docker rmi"
