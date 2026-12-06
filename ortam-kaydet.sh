#!/usr/bin/env bash
# Calisan laboratuvarin gercek surumlerini out/ortam.json dosyasina yazar:
# depo commit'i, ana makine ve konteyner mimarisi, her servisin imaj etiketi,
# imaj kimligi ve digest'i, motor ve Superset surucu surumleri.
# Kullanim: bash ortam-kaydet.sh [cikti_dosyasi]
# Hicbir servis calismiyorsa sifirdan farkli kodla cikar.
# Konteyner adi oneki LAB_ONEK ortam degiskeniyle degistirilebilir (varsayilan lab-).
set -u
cd "$(dirname "$0")"
CIKTI="${1:-out/ortam.json}"
mkdir -p "$(dirname "$CIKTI")"
MSSQL_SA_PASSWORD="${MSSQL_SA_PASSWORD:-Lab_Parola_2026!}"
export MSSQL_SA_PASSWORD
COMMIT=$(git rev-parse HEAD 2>/dev/null || echo "bilinmiyor")
if [ -n "$(git status --porcelain 2>/dev/null)" ]; then DEGISIK=evet; else DEGISIK=hayir; fi
LAB_ONEK="${LAB_ONEK:-lab-}"
export COMMIT DEGISIK CIKTI LAB_ONEK

python3 - <<'PY'
import datetime, json, os, platform, subprocess, sys

def calistir(*args):
    p = subprocess.run(args, capture_output=True, text=True)
    return p.returncode, p.stdout.strip(), p.stderr.strip()

def inspect_json(*args):
    rc, out, _ = calistir("docker", *args)
    if rc != 0:
        return None
    try:
        return json.loads(out)[0]
    except Exception:
        return None

def ilk_satir(rc_out):
    rc, out, _ = rc_out
    return out.splitlines()[0].strip() if rc == 0 and out else "bilinmiyor"

sifre = os.environ["MSSQL_SA_PASSWORD"]
O = os.environ["LAB_ONEK"]
_, dv, _ = calistir("docker", "version", "--format", "{{.Server.Version}}")
_, da, _ = calistir("docker", "info", "--format", "{{.Architecture}}")
kayit = {
    "tarih": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    "depo_commit": os.environ["COMMIT"],
    "depo_degisiklik_var": os.environ["DEGISIK"],
    "ana_makine": {"uname_m": platform.machine(), "docker_mimari": da or "bilinmiyor",
                   "docker_surum": dv or "bilinmiyor"},
    "servisler": {},
    "motor_surumleri": {},
    "superset_suruculeri": {},
}
bulunan = 0
for servis in ("doris-fe", "doris-be", "postgres", "mssql", "redis", "superset"):
    kon = O + servis
    c = inspect_json("inspect", "--type", "container", kon)
    if c is None:
        kayit["servisler"][servis] = {"durum": "calismiyor ya da yok"}
        continue
    bulunan += 1
    im = inspect_json("image", "inspect", c.get("Image", "")) or {}
    rc, kmim, _ = calistir("docker", "exec", kon, "uname", "-m")
    kayit["servisler"][servis] = {
        "konteyner": kon,
        "imaj_etiketi": (c.get("Config") or {}).get("Image", "bilinmiyor"),
        "imaj_kimligi": c.get("Image", "bilinmiyor"),
        "imaj_digestleri": im.get("RepoDigests", []),
        "imaj_mimarisi": im.get("Architecture", "bilinmiyor"),
        "konteyner_uname_m": kmim if rc == 0 and kmim else "bilinmiyor",
    }

kayit["motor_surumleri"] = {
    "doris": ilk_satir(calistir("docker", "exec", O + "doris-fe", "mysql", "-N", "-h127.0.0.1", "-P9030",
                                "-uroot", "-e", "SELECT @@version_comment")),
    "postgresql": ilk_satir(calistir("docker", "exec", O + "postgres", "psql", "-U", "lab", "-d", "dwh",
                                     "-tA", "-c", "SHOW server_version")),
    "sql_server": ilk_satir(calistir("docker", "exec", O + "mssql", "/opt/mssql-tools18/bin/sqlcmd", "-S",
                                     "localhost", "-U", "sa", "-P", sifre, "-C", "-h", "-1", "-W", "-Q",
                                     "SET NOCOUNT ON; SELECT CAST(SERVERPROPERTY('ProductVersion') AS varchar(40)) "
                                     "+ ' ' + CAST(SERVERPROPERTY('ProductUpdateLevel') AS varchar(40))")),
    "redis": ilk_satir(calistir("docker", "exec", O + "redis", "redis-server", "--version")),
}
py = ("import importlib.metadata as m\n"
      "for n in ('apache-superset','psycopg2-binary','pydoris','pymssql','mysqlclient'):\n"
      "    print(n + '==' + m.version(n))")
rc, out, _ = calistir("docker", "exec", O + "superset", "/app/.venv/bin/python", "-c", py)
if rc == 0:
    for satir in out.splitlines():
        ad, _, surum = satir.partition("==")
        kayit["superset_suruculeri"][ad] = surum
rc, out, _ = calistir("docker", "exec", O + "superset", "dpkg-query", "-W", "-f", "${Package}=${Version}\n", "libmariadb3")
if rc == 0:
    kayit["superset_suruculeri"]["debian_libmariadb3"] = out.partition("=")[2]

if bulunan == 0:
    print("HATA: calisan laboratuvar konteyneri bulunamadi, ortam kaydi yazilmadi", file=sys.stderr)
    sys.exit(1)
with open(os.environ["CIKTI"], "w") as f:
    json.dump(kayit, f, indent=2, ensure_ascii=False)
    f.write("\n")
print("ortam kaydi: %s (%d servis)" % (os.environ["CIKTI"], bulunan))
PY
