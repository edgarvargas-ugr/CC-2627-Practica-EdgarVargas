"""Simulador web del reloj: envia mediciones (SpO2 y frecuencia cardiaca) al Event Hub.

Ejecucion:  pip install -r requirements.txt && python app.py   ->  http://localhost:5000
La cadena de conexion se toma de EVENTHUB_CONNECTION_STRING (o de .env) o se pega en la pagina.
"""
import json
import os
import random
import threading
import time
from collections import deque
from datetime import datetime, timezone

from azure.eventhub import EventData, EventHubProducerClient, TransportType
from flask import Flask, jsonify, render_template, request


def cargar_env(ruta=".env"):
    """Lee un .env sencillo (CLAVE=valor) sin dependencias extra."""
    ruta = os.path.join(os.path.dirname(os.path.abspath(__file__)), ruta)
    if os.path.exists(ruta):
        for linea in open(ruta, encoding="utf-8"):
            linea = linea.strip()
            if linea and not linea.startswith("#") and "=" in linea:
                k, v = linea.split("=", 1)
                os.environ.setdefault(k.strip(), v.strip())


cargar_env()
app = Flask(__name__)

ESCENARIOS = {
    "estable": "Estable (todo normal)",
    "caida_subita": "Caída súbita (SpO2 baja y FC sube de golpe)",
    "descenso_gradual": "Descenso gradual de oxigenación",
    "taquicardia": "Taquicardia (FC alta, SpO2 normal)",
}

lock = threading.Lock()
estado = {
    "ejecutando": False,
    "enviados": 0,
    "errores": 0,
    "ultima": None,         # ultima medicion enviada
    "fase": "—",            # normal | anomalia
    "log": deque(maxlen=60),
    "config": {
        "nombre": "Marta Lucía Ortega Rincón",
        "pacienteId": "paciente-prueba-001",
        "deviceId": "reloj-demo-001",
        "intervalo": 5,          # segundos entre mediciones (editable en caliente)
        "escenario": "estable",
        "okAntes": 5,            # mediciones normales antes de la anomalia
        "duracion": 6,           # mediciones que dura la anomalia (0 = hasta detener)
        "recuperar": True,       # volver a valores normales al terminar
    },
}
hilo = None
parar = threading.Event()


def ahora():
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def log(texto, nivel="info"):
    with lock:
        estado["log"].appendleft({"hora": datetime.now().strftime("%H:%M:%S"), "nivel": nivel, "texto": texto})


def medicion(n, c):
    """Valores (spo2, fc, fase) de la medicion numero n (0, 1, 2...) segun el escenario."""
    normal = (random.randint(96, 99), random.randint(62, 85))
    esc, ok, dur = c["escenario"], c["okAntes"], c["duracion"]
    if esc == "estable" or n < ok:
        return (*normal, "normal")
    k = n - ok  # posicion dentro de la anomalia
    if dur > 0 and k >= dur and c["recuperar"]:
        return (*normal, "normal")
    if esc == "caida_subita":
        return random.randint(84, 90), random.randint(115, 145), "anomalia"
    if esc == "descenso_gradual":
        pasos = dur if dur > 0 else 10
        avance = min(k + 1, pasos) / pasos
        return round(97 - 11 * avance) + random.randint(-1, 1), random.randint(75, 95) + round(25 * avance), "anomalia"
    if esc == "taquicardia":
        return random.randint(96, 99), random.randint(120, 150), "anomalia"
    return (*normal, "normal")


def cadena_conexion(pegada):
    return (pegada or "").strip() or os.environ.get("EVENTHUB_CONNECTION_STRING", "").strip()


def bucle(cadena):
    cliente = None
    try:
        # WebSockets (443): funciona aunque la red bloquee el puerto AMQP 5671
        if cadena != "SOLO-PROBAR":  # "SOLO-PROBAR" simula sin enviar nada (para ensayar la pantalla)
            cliente = EventHubProducerClient.from_connection_string(cadena, transport_type=TransportType.AmqpOverWebsocket)
        n = 0
        while not parar.is_set():
            with lock:
                c = dict(estado["config"])
            spo2, fc, fase = medicion(n, c)
            cuerpo = {"pacienteId": c["pacienteId"], "deviceId": c["deviceId"], "spo2": spo2,
                      "frecuenciaCardiaca": fc, "fecha": ahora()}
            try:
                if cliente:
                    lote = cliente.create_batch()
                    lote.add(EventData(json.dumps(cuerpo)))
                    cliente.send_batch(lote)
                with lock:
                    estado["enviados"] += 1
                    estado["ultima"] = {**cuerpo, "hora": datetime.now().strftime("%H:%M:%S")}
                    estado["fase"] = fase
                log(f"#{n + 1}  SpO2={spo2}%  FC={fc} lpm  [{fase}]", "alerta" if fase == "anomalia" else "ok")
            except Exception as e:  # noqa: BLE001 - se informa en pantalla y se sigue intentando
                with lock:
                    estado["errores"] += 1
                log(f"Error al enviar: {e}", "error")
            n += 1
            with lock:
                espera = max(1, int(estado["config"]["intervalo"]))  # intervalo vigente (editable en caliente)
            parar.wait(espera)
    except Exception as e:  # noqa: BLE001
        log(f"No se pudo conectar al Event Hub: {e}", "error")
    finally:
        if cliente:
            cliente.close()
        with lock:
            estado["ejecutando"] = False
        log("Simulación detenida.")


def actualizar_config(datos):
    c = estado["config"]
    for k in ("nombre", "pacienteId", "deviceId", "escenario"):
        if k in datos and str(datos[k]).strip():
            c[k] = str(datos[k]).strip()
    if c["escenario"] not in ESCENARIOS:
        c["escenario"] = "estable"
    for k, minimo in (("intervalo", 1), ("okAntes", 0), ("duracion", 0)):
        if k in datos:
            try:
                c[k] = max(minimo, int(datos[k]))
            except (TypeError, ValueError):
                pass
    if "recuperar" in datos:
        c["recuperar"] = bool(datos["recuperar"])


@app.get("/")
def inicio():
    return render_template("index.html", escenarios=ESCENARIOS, hay_cadena=bool(cadena_conexion(None)))


@app.get("/api/estado")
def api_estado():
    with lock:
        return jsonify({**{k: v for k, v in estado.items() if k != "log"}, "log": list(estado["log"])})


@app.post("/api/config")
def api_config():
    with lock:
        actualizar_config(request.get_json(silent=True) or {})
        return jsonify(estado["config"])


@app.post("/api/iniciar")
def api_iniciar():
    global hilo
    datos = request.get_json(silent=True) or {}
    with lock:
        if estado["ejecutando"]:
            return jsonify(error="Ya está en ejecución."), 409
        actualizar_config(datos)
    cadena = cadena_conexion(datos.get("cadena"))
    if cadena != "SOLO-PROBAR" and ("Endpoint=" not in cadena or "EntityPath=" not in cadena):
        return jsonify(error="Falta la cadena de conexión del Event Hub (con Endpoint y EntityPath)."), 400
    with lock:
        estado.update(ejecutando=True, enviados=0, errores=0, ultima=None, fase="—")
        estado["log"].clear()
    parar.clear()
    log("Simulación iniciada.")
    hilo = threading.Thread(target=bucle, args=(cadena,), daemon=True)
    hilo.start()
    return jsonify(ok=True)


@app.post("/api/detener")
def api_detener():
    parar.set()
    return jsonify(ok=True)


if __name__ == "__main__":
    app.run(host="127.0.0.1", port=int(os.environ.get("PORT", 5000)), debug=False)
