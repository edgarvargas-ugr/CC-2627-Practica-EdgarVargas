import express from 'express';
import { fileURLToPath } from 'node:url';

const PERSONAS = ['Patient', 'Practitioner', 'RelatedPerson'];
const LEGIBLES = [...PERSONAS, 'CareTeam', 'Device', 'Goal'];
const ID = /^(?!\.+$)[A-Za-z0-9\-.]{1,64}$/; // formato de id de FHIR; solo puntos ("..") cambiaría la ruta

class ErrorApi extends Error {
  constructor(estado, mensaje) {
    super(mensaje);
    this.estado = estado;
  }
}

export function crearApp(config) {
  const app = express();
  app.disable('x-powered-by');
  app.use((req, res, next) => {
    res.set({
      'Content-Security-Policy': "default-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'",
      'X-Content-Type-Options': 'nosniff',
      'Referrer-Policy': 'no-referrer',
    });
    next();
  });

  app.get('/healthz', (req, res) => res.json({ estado: 'vivo' }));
  app.use(express.static(fileURLToPath(new URL('../public', import.meta.url))));

  const api = express.Router();
  app.use('/api', api);
  api.use((req, res, next) => {
    res.set('Cache-Control', 'no-store'); // datos de pacientes
    // Exigir JSON impide que otra web abierta en el navegador envíe formularios a esta aplicación
    if (['POST', 'PUT'].includes(req.method) && !req.is('application/json'))
      throw new ErrorApi(415, 'El contenido debe ser JSON.');
    next();
  });
  api.use(express.json({ limit: '200kb' }));

  api.param('id', (req, res, next, id) =>
    next(ID.test(id) ? undefined : new ErrorApi(400, 'El identificador solo admite letras, números, guiones y puntos (máximo 64).')));

  async function llamar(url, opciones = {}) {
    let resp;
    try {
      resp = await fetch(url, {
        method: opciones.metodo ?? 'GET',
        headers: { Accept: 'application/json', ...(opciones.cuerpo && { 'Content-Type': 'application/json' }), ...config.cabeceras },
        body: opciones.cuerpo && JSON.stringify(opciones.cuerpo),
        redirect: 'manual', // una redirección podría sacar la llamada (y la clave) de los servicios propios
        signal: AbortSignal.timeout(config.esperaMs),
      });
      const texto = await resp.text();
      let datos = null;
      try { datos = texto ? JSON.parse(texto) : null; } catch { /* respuesta sin JSON */ }
      return { estado: resp.status, datos };
    } catch (e) {
      throw e.name === 'TimeoutError'
        ? new ErrorApi(504, 'El servicio tardó demasiado en responder. Vuelve a intentarlo.')
        : new ErrorApi(502, 'No se pudo conectar con el servicio.');
    }
  }

  async function reenviar(res, servicio, ruta, opciones, transformar = (d) => d) {
    const { estado, datos } = await llamar(config.bases[servicio] + ruta, opciones);
    if (estado === 401 || estado === 403) throw new ErrorApi(502, 'El servicio rechazó la clave configurada en el servidor.');
    if (estado >= 300 && estado < 400) throw new ErrorApi(502, 'El servicio devolvió una redirección inesperada.');
    if (estado < 300 && datos === null) throw new ErrorApi(502, 'El servicio devolvió una respuesta que no se puede leer.');
    res.status(estado).json(estado < 300 ? transformar(datos) : (datos ?? { motivos: [`El servicio respondió con el error ${estado}.`] }));
  }

  api.get('/config', (req, res) => res.json({ modo: config.modo }));

  api.get('/estado', async (req, res) => {
    const consultar = async (url) => {
      if (!url) return { estado: 'no configurado' };
      try {
        const r = await llamar(url);
        if (r.estado === 401 || r.estado === 403) return { estado: 'clave rechazada' };
        return r.datos ?? { estado: 'sin respuesta' };
      } catch {
        return { estado: 'sin respuesta' };
      }
    };
    let servicios;
    if (config.modo === 'apim') {
      const r = await consultar(config.salud.apim);
      if (!r.servicios) throw new ErrorApi(502, `El APIM no informó del estado de los servicios (${r.estado ?? 'respuesta no válida'}).`);
      servicios = r.servicios;
    } else {
      servicios = Object.fromEntries(await Promise.all(
        Object.entries(config.salud).map(async ([nombre, url]) => [nombre, await consultar(url)])));
    }
    res.json({ modo: config.modo, servicios: Object.fromEntries(Object.entries(servicios).map(([n, s]) => [n, resumirSalud(s)])) });
  });

  // --- Mediciones y alertas (antes que las rutas genéricas /:recurso) ---
  api.get('/Patient/:id/mediciones', (req, res) =>
    reenviar(res, 'ingesta', `/Patient/${req.params.id}/mediciones${filtros(req)}`, {}, limpiarBundle));
  api.get('/Patient/:id/alertas', (req, res) =>
    reenviar(res, 'alertas', `/Patient/${req.params.id}/alertas${filtros(req)}`));
  api.post('/mediciones/:origen', (req, res, next) =>
    ['manual', 'dispositivo'].includes(req.params.origen)
      ? reenviar(res, 'ingesta', `/mediciones/${req.params.origen}`, { metodo: 'POST', cuerpo: req.body })
      : next());

  // --- Gestión de pacientes, cuidadores y médicos ---
  api.post('/Patient/:id/:accion', (req, res, next) =>
    ['related', 'device', 'thresholds'].includes(req.params.accion)
      ? reenviar(res, 'gestion', `/Patient/${req.params.id}/${req.params.accion}`, { metodo: 'POST', cuerpo: req.body })
      : next());
  api.get('/:recurso/:id', (req, res, next) =>
    LEGIBLES.includes(req.params.recurso) ? reenviar(res, 'gestion', `/${req.params.recurso}/${req.params.id}`) : next());
  api.post('/:recurso', (req, res, next) =>
    PERSONAS.includes(req.params.recurso)
      ? reenviar(res, 'gestion', `/${req.params.recurso}`, { metodo: 'POST', cuerpo: persona(req) })
      : next());
  api.put('/:recurso/:id', (req, res, next) =>
    PERSONAS.includes(req.params.recurso)
      ? reenviar(res, 'gestion', `/${req.params.recurso}/${req.params.id}`, { metodo: 'PUT', cuerpo: persona(req) })
      : next());

  api.use((req, res) => res.status(404).json({ motivos: ['Esa operación no existe.'] }));
  app.use((err, req, res, next) => {
    if (res.headersSent) return next(err);
    const estado = err.estado ?? err.status ?? 500;
    if (estado === 500) console.error(err);
    const mensaje = err.estado ? err.message : estado < 500 ? 'La petición no es válida.' : 'Error interno del portal.';
    res.status(estado).json({ motivos: [mensaje] });
  });
  return app;
}

// gestión guarda en {recurso}/{identifier.value}: se comprueba aquí para que ese valor no apunte a otro sitio
function persona(req) {
  const cuerpo = req.body;
  const id = cuerpo?.identifier?.[0]?.value;
  if (cuerpo?.resourceType !== req.params.recurso || typeof id !== 'string' || !ID.test(id) || cuerpo.id !== id
    || (req.params.id && req.params.id !== id))
    throw new ErrorApi(400, 'El tipo o el identificador no coinciden con los datos enviados.');
  return cuerpo;
}

function filtros(req) {
  const q = new URLSearchParams();
  for (const nombre of ['desde', 'hasta', 'limite'])
    if (typeof req.query[nombre] === 'string' && req.query[nombre]) q.set(nombre, req.query[nombre]);
  return q.size ? `?${q}` : '';
}

// El Bundle trae URLs del servidor FHIR (link, fullUrl): no salen de aquí
export function limpiarBundle(bundle) {
  return {
    resourceType: 'Bundle',
    hayMas: (bundle.link ?? []).some((l) => l.relation === 'next'),
    entry: (bundle.entry ?? []).map((e) => ({ resource: e.resource })),
  };
}

const DEPENDENCIAS = [
  [/health\/registro/, 'Base de datos de alertas'],
  [/fhir/i, 'Servidor de historias clínicas'],
  [/gestion-pacientes/, 'Gestión de pacientes'],
  [/redis/, 'Memoria de mediciones recientes'],
  [/azurite|queue\.core/, 'Cola de mensajes'],
  [/servicebus/, 'Entrada de los relojes'],
  [/smtp|:587|:465|:25\b/, 'Servidor de correo'],
  [/127\.0\.0\.1:8080\/?$/, 'El propio servicio'],
];

// Nombres comprensibles en lugar de direcciones internas
function resumirSalud(s) {
  return {
    estado: s.estado ?? 'sin respuesta',
    comprobaciones: (s.comprobaciones ?? []).map((c) => ({
      nombre: DEPENDENCIAS.find(([patron]) => patron.test(c.destino))?.[1] ?? 'Otra dependencia',
      ok: c.ok === true,
    })),
  };
}
