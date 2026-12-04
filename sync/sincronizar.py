"""
Sube los datos de tu programa a la base online (Supabase) para que la página web los muestre.

Uso:
    python sincronizar.py datos.json
    python sincronizar.py datos.json --regenerar "3° B"     (da un código nuevo a esa unidad)

Necesita un archivo .env junto a este script con:
    SUPABASE_URL=https://xxxx.supabase.co
    SUPABASE_SERVICE_KEY=la_clave_service_role   (SECRETA: no la subas a GitHub ni la compartas)

Los códigos de los propietarios NUEVOS se guardan en codigos_nuevos.csv (solo se ven esa vez).
"""
import csv, hashlib, json, os, secrets, sys
import requests

ALFABETO = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"   # sin 0/O/1/I para no confundirse


def leer_env():
    ruta = os.path.join(os.path.dirname(os.path.abspath(__file__)), ".env")
    if os.path.exists(ruta):
        for linea in open(ruta, encoding="utf-8"):
            linea = linea.strip()
            if linea and not linea.startswith("#") and "=" in linea:
                k, v = linea.split("=", 1)
                os.environ.setdefault(k.strip(), v.strip().strip('"'))
    url, key = os.environ.get("SUPABASE_URL"), os.environ.get("SUPABASE_SERVICE_KEY")
    if not url or not key:
        sys.exit("Falta SUPABASE_URL o SUPABASE_SERVICE_KEY en el archivo .env")
    return url.rstrip("/") + "/rest/v1", key


def nuevo_codigo():
    return "".join(secrets.choice(ALFABETO) for _ in range(8))


def huella(codigo):
    return hashlib.sha256(codigo.strip().upper().encode()).hexdigest()


class Api:
    def __init__(self, base, key):
        self.base = base
        self.h = {"apikey": key, "Authorization": "Bearer " + key, "Content-Type": "application/json"}

    def get(self, tabla, params):
        r = requests.get(f"{self.base}/{tabla}", headers=self.h, params=params, timeout=30)
        r.raise_for_status()
        return r.json()

    def upsert(self, tabla, filas, conflicto):
        if not filas:
            return
        h = dict(self.h, Prefer="resolution=merge-duplicates,return=minimal")
        r = requests.post(f"{self.base}/{tabla}", headers=h, params={"on_conflict": conflicto},
                          data=json.dumps(filas), timeout=60)
        if not r.ok:
            sys.exit(f"Error al subir {tabla}: {r.status_code} {r.text}")

    def borrar(self, tabla, filtro):
        r = requests.delete(f"{self.base}/{tabla}", headers=self.h, params=filtro, timeout=30)
        r.raise_for_status()


def main():
    args = sys.argv[1:]
    if not args:
        sys.exit(__doc__)
    archivo = args[0]
    regenerar = set()
    if "--regenerar" in args:
        regenerar = set(args[args.index("--regenerar") + 1:])

    datos = json.load(open(archivo, encoding="utf-8"))
    api = Api(*leer_env())
    cons = datos["consorcio"]

    api.upsert("consorcios", [{"nombre": cons}], "nombre")

    # Propietarios: los existentes conservan su código; los nuevos reciben uno.
    existentes = {p["unidad"] for p in api.get("propietarios", {"select": "unidad", "consorcio": f"eq.{cons}"})}
    nuevos, codigos = [], []
    for p in datos.get("propietarios", []):
        u = str(p["unidad"])
        if u in existentes and u not in regenerar:
            requests.patch(f"{api.base}/propietarios", headers=api.h,
                           params={"consorcio": f"eq.{cons}", "unidad": f"eq.{u}"},
                           data=json.dumps({"nombre": p["nombre"]}), timeout=30).raise_for_status()
        else:
            c = nuevo_codigo()
            nuevos.append({"consorcio": cons, "unidad": u, "nombre": p["nombre"], "codigo_hash": huella(c)})
            codigos.append((cons, u, p["nombre"], c))
    api.upsert("propietarios", nuevos, "consorcio,unidad")

    def con_consorcio(filas, extra=None):
        return [dict(f, consorcio=cons, **(extra or {})) for f in filas]

    api.upsert("expensas", con_consorcio([dict(f, unidad=str(f["unidad"])) for f in datos.get("expensas", [])]),
               "consorcio,unidad,periodo")

    # Deudas: se reemplazan por completo (si ya la pagó, desaparece).
    api.borrar("deudas", {"consorcio": f"eq.{cons}"})
    api.upsert("deudas", con_consorcio([dict(f, unidad=str(f["unidad"])) for f in datos.get("deudas", [])]),
               "consorcio,unidad,concepto")

    api.upsert("fondos", con_consorcio(datos.get("fondos", [])), "consorcio,periodo")

    # Facturas: por cada período enviado se reemplazan las que había.
    por_periodo = {}
    for f in datos.get("facturas", []):
        por_periodo.setdefault(f["periodo"], []).append(f)
    for periodo, filas in por_periodo.items():
        api.borrar("facturas", {"consorcio": f"eq.{cons}", "periodo": f"eq.{periodo}"})
        h = dict(api.h, Prefer="return=minimal")
        r = requests.post(f"{api.base}/facturas", headers=h, data=json.dumps(con_consorcio(filas)), timeout=60)
        if not r.ok:
            sys.exit(f"Error al subir facturas: {r.status_code} {r.text}")

    print("Listo. Datos sincronizados.")
    if codigos:
        ruta = os.path.join(os.path.dirname(os.path.abspath(__file__)), "codigos_nuevos.csv")
        with open(ruta, "a", newline="", encoding="utf-8-sig") as fh:
            w = csv.writer(fh)
            if fh.tell() == 0:
                w.writerow(["consorcio", "unidad", "propietario", "codigo"])
            w.writerows(codigos)
        print(f"{len(codigos)} código(s) nuevo(s) guardados en {ruta}. Entregá cada uno a su propietario.")


if __name__ == "__main__":
    main()
