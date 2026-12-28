import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { after, before, beforeEach, test } from 'node:test';
import { crearApp } from '../src/app.js';
import { leerConfig } from '../src/config.js';

// Un único servidor falso hace de APIM y de los cuatro servicios: guarda lo que recibe
let falso, base, recibidas, respuesta;
const abiertos = [];

const escuchar = (s) => new Promise((ok) => s.listen(0, '127.0.0.1', () => ok(`http://127.0.0.1:${s.address().port}`)));
async function portal(env) {
  const s = createServer(crearApp(leerConfig(env)));
  abiertos.push(s);
  return escuchar(s);
}
const apim = () => portal({ APIM_URL: `${base}/`, APIM_SUBSCRIPTION_KEY: 'clave-apim' });
const servicios = (extra) => portal({
  GESTION_URL: `${base}/g`, INGESTA_URL: `${base}/i/api/v1/`, ALERTAS_URL: `${base}/a`, EVALUACION_URL: `${base}/e`,
  FUNCTIONS_KEY: 'clave-functions', ...extra,
});
const enviar = (url, metodo, cuerpo) =>
  fetch(url, { method: metodo, headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(cuerpo) });
const paciente = (id = 'P1') => ({ resourceType: 'Patient', id, identifier: [{ value: id }] });

before(async () => {
  falso = createServer(async (req, res) => {
    let cuerpo = '';
    for await (const t of req) cuerpo += t;
    recibidas.push({ metodo: req.method, url: req.url, cabeceras: req.headers, cuerpo });
    const { estado = 200, datos = {}, cabeceras = {} } = respuesta(req);
    res.writeHead(estado, { 'Content-Type': 'application/json', ...cabeceras }).end(JSON.stringify(datos));
  });
  abiertos.push(falso);
  base = await escuchar(falso);
});
beforeEach(() => { recibidas = []; respuesta = () => ({}); });
after(() => abiertos.forEach((s) => { s.close(); s.closeAllConnections(); }));

test('la configuración avisa de lo que falta', () => {
  assert.throws(() => leerConfig({}), /GESTION_URL/);
  assert.throws(() => leerConfig({ APIM_URL: 'https://x' }), /APIM_SUBSCRIPTION_KEY/);
  assert.throws(() => leerConfig({ APIM_URL: 'x.azure-api.net', APIM_SUBSCRIPTION_KEY: 'k' }), /APIM_URL no es una URL/);
});

const OPERACIONES = [
  ['GET', '/Patient/P1', 'gestion', '/Patient/P1'],
  ['GET', '/CareTeam/P1', 'gestion', '/CareTeam/P1'],
  ['GET', '/Device/P1', 'gestion', '/Device/P1'],
  ['GET', '/Goal/P1', 'gestion', '/Goal/P1'],
  ['POST', '/Patient', 'gestion', '/Patient', paciente()],
  ['PUT', '/Patient/P1', 'gestion', '/Patient/P1', paciente()],
  ['POST', '/Patient/P1/related', 'gestion', '/Patient/P1/related', [{ reference: 'Practitioner/M1' }]],
  ['POST', '/Patient/P1/device', 'gestion', '/Patient/P1/device', { deviceId: 'r' }],
  ['POST', '/Patient/P1/thresholds', 'gestion', '/Patient/P1/thresholds', { spo2Min: 90 }],
  ['GET', '/Patient/P1/mediciones?desde=2026-01-01&otro=1', 'ingesta', '/Patient/P1/mediciones?desde=2026-01-01'],
  ['POST', '/mediciones/manual', 'ingesta', '/mediciones/manual', { spo2: 97 }],
  ['POST', '/mediciones/dispositivo', 'ingesta', '/mediciones/dispositivo', { spo2: 97 }],
  ['GET', '/Patient/P1/alertas?limite=5', 'alertas', '/Patient/P1/alertas?limite=5'],
];
const DIRECTO = { gestion: '/g/api/v1', ingesta: '/i/api/v1', alertas: '/a/api/v1' };

for (const [modo, crear, prefijo, cabecera, clave] of [
  ['APIM', apim, (s) => `/${s}`, 'ocp-apim-subscription-key', 'clave-apim'],
  ['servicios', servicios, (s) => DIRECTO[s], 'x-functions-key', 'clave-functions'],
]) {
  test(`modo ${modo}: cada operación llega a su servicio con la clave`, async () => {
    const url = await crear();
    for (const [metodo, ruta, servicio, destino, cuerpo] of OPERACIONES) {
      recibidas = [];
      const r = cuerpo ? await enviar(`${url}/api${ruta}`, metodo, cuerpo) : await fetch(`${url}/api${ruta}`);
      assert.equal(r.status, 200, ruta);
      assert.equal(recibidas.length, 1, ruta);
      assert.equal(`${recibidas[0].metodo} ${recibidas[0].url}`, `${metodo} ${prefijo(servicio)}${destino}`);
      assert.equal(recibidas[0].cabeceras[cabecera], clave);
      if (cuerpo) assert.deepEqual(JSON.parse(recibidas[0].cuerpo), cuerpo);
    }
  });

  test(`modo ${modo}: la clave y las direcciones no llegan al navegador`, async () => {
    const url = await crear();
    for (const ruta of ['/', '/js/app.js', '/api/config', '/api/estado', '/server.js', '/.env']) {
      const texto = await (await fetch(url + ruta)).text();
      assert.ok(!texto.includes(clave) && !texto.includes(base), ruta);
    }
  });
}

test('lo que no está en la lista no se reenvía', async () => {
  const url = await servicios();
  const intentos = [
    fetch(`${url}/api/Observation/1`), fetch(`${url}/api/metadata`), fetch(`${url}/api/Patient`),
    fetch(`${url}/api/Patient/..%2FObservation`), fetch(`${url}/api/Patient/P1%3F_x=1`),
    fetch(`${url}/api/Patient/P1`, { method: 'DELETE' }),
    enviar(`${url}/api/Patient`, 'POST', paciente('..')),
    enviar(`${url}/api/CareTeam`, 'POST', {}), enviar(`${url}/api/mediciones/otra`, 'POST', {}), enviar(`${url}/api/Patient/P1/otra`, 'POST', {}),
    enviar(`${url}/api/Patient`, 'POST', paciente('../Observation/1')),
    enviar(`${url}/api/Patient/P2`, 'PUT', paciente('P1')),
    fetch(`${url}/api/Patient`, { method: 'POST', body: JSON.stringify(paciente()), headers: { 'Content-Type': 'text/plain' } }),
  ];
  for (const r of await Promise.all(intentos)) assert.ok(r.status >= 400 && r.status < 500, `${r.url} ${r.status}`);
  assert.equal(recibidas.length, 0);
});

test('las URLs del servidor FHIR se quitan de las mediciones', async () => {
  respuesta = () => ({ datos: {
    resourceType: 'Bundle', link: [{ relation: 'next', url: 'http://fhir-service:8080/fhir?_getpages=1' }],
    entry: [{ fullUrl: 'http://fhir-service:8080/fhir/Observation/1', resource: { id: '1' } }],
  } });
  const r = await (await fetch(`${await servicios()}/api/Patient/P1/mediciones`)).json();
  assert.deepEqual(r, { resourceType: 'Bundle', hayMas: true, entry: [{ resource: { id: '1' } }] });
});

test('errores: conserva el del servicio, oculta la clave rechazada y no sigue redirecciones', async () => {
  const url = await servicios();
  respuesta = () => ({ estado: 422, datos: { motivos: ['spo2 fuera de rango'] } });
  let r = await enviar(`${url}/api/mediciones/manual`, 'POST', {});
  assert.deepEqual([r.status, await r.json()], [422, { motivos: ['spo2 fuera de rango'] }]);

  respuesta = () => ({ estado: 401 });
  assert.equal((await fetch(`${url}/api/Patient/P1`)).status, 502);

  recibidas = [];
  respuesta = () => ({ estado: 302, cabeceras: { Location: `${base}/otro` } });
  assert.equal((await fetch(`${url}/api/Patient/P1`)).status, 502);
  assert.equal(recibidas.length, 1);
});

test('servicio apagado da 502 y servicio lento da 504', async () => {
  const apagado = await servicios({ GESTION_URL: 'http://127.0.0.1:1' });
  assert.equal((await fetch(`${apagado}/api/Patient/P1`)).status, 502);
  const mudo = createServer(() => {});
  abiertos.push(mudo);
  const lento = await servicios({ GESTION_URL: await escuchar(mudo), ESPERA_MS: '100' });
  assert.equal((await fetch(`${lento}/api/Patient/P1`)).status, 504);
});

test('estado: agrega los cuatro servicios o usa el resumen del APIM', async () => {
  respuesta = (req) => req.url.startsWith('/a/')
    ? { estado: 503, datos: { estado: 'degradado', comprobaciones: [{ destino: 'http://127.0.0.1:8080/api/v1/health/registro', ok: false }] } }
    : { datos: { estado: 'sano', comprobaciones: [{ destino: 'http://fhir-service:8080/fhir/metadata', ok: true }] } };
  let r = await (await fetch(`${await servicios()}/api/estado`)).json();
  assert.deepEqual(Object.keys(r.servicios).sort(), ['alertas', 'evaluacion', 'gestion', 'ingesta']);
  assert.deepEqual(r.servicios.alertas, { estado: 'degradado', comprobaciones: [{ nombre: 'Base de datos de alertas', ok: false }] });
  assert.ok(!JSON.stringify(r).includes('http://'));

  recibidas = [];
  respuesta = () => ({ estado: 503, datos: { estado: 'degradado', servicios: { gestion: { estado: 'sin respuesta' } } } });
  r = await (await fetch(`${await apim()}/api/estado`)).json();
  assert.deepEqual(recibidas.map((p) => p.url), ['/health']);
  assert.deepEqual(r.servicios.gestion, { estado: 'sin respuesta', comprobaciones: [] });
});
