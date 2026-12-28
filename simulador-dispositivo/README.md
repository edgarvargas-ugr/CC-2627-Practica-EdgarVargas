# App de monitoreo y alertas diarias de mediciones personalizada de Salud - Simulador-Dispositivo

**Autor:** _Edgar Camilo Vargas Aldana_ · **Asignatura:** Cloud Computing: Fundamentos e Infraestructuras <br>

---

## 1. Arquitectura

Aparece en la arquitectura simulando el reloj de envío de datos

### Componentes

| Componente | Responsabilidad | Almacenamiento |
|---|---|---|
| `simulador-dispositivo-medicion` | Genera datos sintéticos del reloj (herramienta de pruebas, no es un microservicio) en Python| — |


## 2. Uso

App web (Flask + `azure-eventhub`) con un reloj en pantalla: se configura el usuario, cada cuánto enviar y el escenario, y al pulsar **Ejecutar** envía mediciones al Event Hub hasta pulsar **Parar**.

```powershell
cd simulador-dispositivo
pip install -r requirements.txt
copy .env.example .env      # y pega la cadena de envío (o pégala en la página)
python app.py               # http://localhost:5000
```

La cadena sale de Terraform: `terraform -chdir=../infrastructure output -raw eventhub_send_connection_string`
(regla `dispositivo-envia`, solo puede enviar). Con la cadena `SOLO-PROBAR` simula sin enviar nada.

**Escenarios** (todos con N mediciones normales al inicio y, opcionalmente, vuelta a la normalidad):

| Escenario | Qué envía |
|---|---|
| Estable | SpO₂ 96–99 %, FC 62–85 lpm |
| Caída súbita | SpO₂ 84–90 %, FC 115–145 lpm |
| Descenso gradual | SpO₂ baja de 97 % a ~86 % y la FC sube de forma progresiva |
| Taquicardia | FC 120–150 lpm con SpO₂ normal |

> **Pendiente:** `servicio-ingesta-mediciones` todavía no lee el Event Hub, así que estas mediciones aún no llegan a los pacientes.

El intervalo, el escenario y sus parámetros se pueden cambiar con la simulación en marcha.
Mensaje enviado: `{"pacienteId","deviceId","spo2","frecuenciaCardiaca","fecha"}`.

### En Azure

Se publica en una Web App gratuita (App Service F1), con la cadena del Event Hub ya configurada por Terraform. Es pública y no tiene login; límites en [infraestructura](../infrastructure/README.md#portal-y-simulador-app-service).

- **Hay que dejar la página abierta mientras envía.** Sin visitas, el plan gratuito duerme la app y la simulación se detiene.
- Hay una sola simulación, compartida por todos los que abran la página: el estado está en memoria. Por eso se ejecuta con un único proceso.

## 3. Gestión del proyecto
- **Estrategia de ramas:** `main` protegida; el trabajo se integra mediante *feature branches* (`feature/<servicio>-<descripcion>`) y Pull Requests.
- **Commits semánticos:** `feat:`, `fix:`, `docs:`, `refactor:`, con ámbito opcional, por ejemplo `feat(ingestion): valida lecturas fuera de rango`.
- **Tablero:** GitHub Projects con vistas agrupadas por Milestones.
- **Historias de usuario:** registradas como Issues con la etiqueta `user-story`, criterios de aceptación y checklist técnico.
- **Plantillas:** `.github/ISSUE_TEMPLATE/user_story.md` y `.github/PULL_REQUEST_TEMPLATE.md`.

---