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

El intervalo, el escenario y sus parámetros se pueden cambiar con la simulación en marcha.
Mensaje enviado: `{"pacienteId","deviceId","spo2","frecuenciaCardiaca","fecha"}`.
## 3. Gestión del proyecto
- **Estrategia de ramas:** `main` protegida; el trabajo se integra mediante *feature branches* (`feature/<servicio>-<descripcion>`) y Pull Requests.
- **Commits semánticos:** `feat:`, `fix:`, `docs:`, `refactor:`, con ámbito opcional, por ejemplo `feat(ingestion): valida lecturas fuera de rango`.
- **Tablero:** GitHub Projects con vistas agrupadas por Milestones.
- **Historias de usuario:** registradas como Issues con la etiqueta `user-story`, criterios de aceptación y checklist técnico.
- **Plantillas:** `.github/ISSUE_TEMPLATE/user_story.md` y `.github/PULL_REQUEST_TEMPLATE.md`.

---