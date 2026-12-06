#!/usr/bin/env bash
# Imaj ve surucu surumlerinin sabitlendigini, ortam-kaydet.sh'nin ortam kaydini
# urettigini ve olcum betiklerinin onu cagirdigini dogrular. Docker daemon gerekmez
# (yalniz "docker compose config" kullanilir), ortam-kaydet.sh icin docker taklit edilir.
# Kullanim: bash tests/test-surumler.sh
set -u
KOK="$(cd "$(dirname "$0")/.." && pwd)"
cd "$KOK" || exit 1
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
gecen=0; kalan=0
kontrol() { if [ "$2" = 0 ]; then echo "GECTI   $1"; gecen=$((gecen+1)); else echo "KALDI   $1"; kalan=$((kalan+1)); fi; }

# 1. Compose imajlari digest ile sabit
HAM="$(docker compose config --images)"
SAYI=$(printf '%s\n' "$HAM" | grep -c .)
YEREL=$(printf '%s\n' "$HAM" | grep -c '^lab-superset:')
SABIT=$(printf '%s\n' "$HAM" | grep -cE '@sha256:[0-9a-f]{64}$')
[ "$SAYI" -eq 6 ] && [ $((SABIT + YEREL)) -eq "$SAYI" ]; kontrol "compose: 5 harici imaj digest ile sabit, 1 yerel imaj (toplam $SAYI)" $?
printf '%s\n' "$HAM" | grep -q ':latest\|2025-latest'; [ $? -ne 0 ]; kontrol "compose: latest etiketi yok" $?

# 2. Superset imaji
grep -qE '^FROM apache/superset:[0-9.]+@sha256:[0-9a-f]{64}$' Dockerfile.superset; kontrol "Dockerfile: taban imaj digest ile sabit" $?
grep -q 'uv pip install' Dockerfile.superset && grep -q -- '-r /tmp/requirements-superset.txt' Dockerfile.superset; kontrol "Dockerfile: suruculer requirements dosyasindan kuruluyor" $?
grep -vE '^\s*(#|$)' requirements-superset.txt | grep -qvE '^[A-Za-z0-9_.-]+==[0-9][0-9A-Za-z.+!-]*$'; [ $? -ne 0 ]; kontrol "requirements: her satir == ile sabit" $?
eksik=""
for p in psycopg2-binary pydoris pymssql; do grep -q "^$p==" requirements-superset.txt || eksik=1; done
[ -z "$eksik" ]; kontrol "requirements: uc veritabani surucusu var" $?

# 3. ortam-kaydet.sh
mkdir -p "$TMP/bin" "$TMP/is"
cp ortam-kaydet.sh "$TMP/is/"
cat > "$TMP/bin/docker" <<'STUB'
#!/usr/bin/env bash
case "$1" in
  version) echo "29.0.0"; exit 0 ;;
  info) echo "aarch64"; exit 0 ;;
  inspect)
    kon="${@: -1}"
    [ "${NONE:-0}" = 1 ] && exit 1
    [ "${EKSIK:-}" = "$kon" ] && exit 1
    echo "[{\"Image\":\"sha256:img-$kon\",\"Config\":{\"Image\":\"etiket-$kon@sha256:aaaa\"}}]"; exit 0 ;;
  image)
    echo "[{\"RepoDigests\":[\"repo@sha256:digest-${@: -1}\"],\"Architecture\":\"arm64\"}]"; exit 0 ;;
  exec)
    case "$*" in
      *"uname"*) echo "x86_64" ;;
      *version_comment*) echo "Doris version doris-4.0.8" ;;
      *server_version*) echo "16.16" ;;
      *ProductVersion*) echo "17.0.4025.1 CU8" ;;
      *redis-server*) echo "Redis server v=7.4.12" ;;
      *dpkg-query*) echo "libmariadb3=1:10.11.19" ;;
      *python*) printf 'apache-superset==6.1.0\npsycopg2-binary==2.9.13\npydoris==1.2.0\npymssql==2.4.7\nmysqlclient==2.3.2\n' ;;
    esac
    exit 0 ;;
esac
exit 0
STUB
chmod +x "$TMP/bin/docker"
( cd "$TMP/is" && env PATH="$TMP/bin:$PATH" bash ortam-kaydet.sh "$TMP/ortam.json" ) >"$TMP/cikti" 2>&1; KOD=$?
[ "$KOD" -eq 0 ]; kontrol "ortam-kaydet.sh basarili (cikis=$KOD)" $?
python3 -I - "$TMP/ortam.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
hata = []
if d["servisler"]["mssql"]["imaj_digestleri"] != ["repo@sha256:digest-sha256:img-lab-mssql"]: hata.append("mssql digest")
if d["servisler"]["doris-fe"]["konteyner_uname_m"] != "x86_64": hata.append("uname")
if d["motor_surumleri"]["sql_server"] != "17.0.4025.1 CU8": hata.append("sql server surumu")
if d["motor_surumleri"]["postgresql"] != "16.16": hata.append("pg surumu")
if d["superset_suruculeri"].get("pydoris") != "1.2.0": hata.append("pydoris")
if d["ana_makine"]["docker_mimari"] != "aarch64": hata.append("ana makine")
if not d["depo_commit"] or d["depo_degisiklik_var"] not in ("evet", "hayir"): hata.append("commit")
if len(d["servisler"]) != 6: hata.append("servis sayisi")
print("; ".join(hata) or "tamam"); sys.exit(1 if hata else 0)
PY
kontrol "ortam.json: digest, surumler, mimari, commit alanlari dolu" $?
( cd "$TMP/is" && env PATH="$TMP/bin:$PATH" EKSIK=lab-redis bash ortam-kaydet.sh "$TMP/ortam2.json" ) >/dev/null 2>&1
grep -q 'calismiyor ya da yok' "$TMP/ortam2.json"; kontrol "calismayan servis kayitta isaretleniyor" $?
( cd "$TMP/is" && env PATH="$TMP/bin:$PATH" NONE=1 bash ortam-kaydet.sh "$TMP/ortam3.json" ) >/dev/null 2>&1; KOD=$?
[ "$KOD" -ne 0 ] && [ ! -f "$TMP/ortam3.json" ]; kontrol "hic konteyner yoksa hata kodu ve dosya yok (cikis=$KOD)" $?

# 4. olcum betikleri ortam kaydini cagiriyor
grep -q 'ortam-kaydet.sh' olc.sh && grep -q 'ortam-kaydet.sh' olc-mssql.sh; kontrol "olc.sh ve olc-mssql.sh ortam-kaydet.sh cagiriyor" $?

echo "---"; echo "gecen: $gecen, kalan: $kalan"
[ "$kalan" -eq 0 ]
