// Decide a dónde van las llamadas:
//   - con APIM_URL, todo pasa por esa única URL
//   - sin APIM_URL, se llama a cada servicio propio
// No hay ninguna opción para apuntar a FHIR: el front solo habla con los servicios.

function url(env, nombre, obligatoria = true) {
  const valor = env[nombre]?.trim();
  if (!valor) {
    if (obligatoria) throw new Error(`Falta la variable ${nombre}`);
    return null;
  }
  if (!URL.canParse(valor) || !/^https?:$/.test(new URL(valor).protocol))
    throw new Error(`${nombre} no es una URL válida: debe empezar por http:// o https://`);
  return valor.replace(/\/+$/, '');
}

function clave(env, nombre) {
  const valor = env[nombre]?.trim();
  if (!valor) throw new Error(`Falta la variable ${nombre}`);
  return valor;
}

const conApi = (base) => (base && !base.endsWith('/api/v1') ? `${base}/api/v1` : base);

export function leerConfig(env = process.env) {
  const comun = {
    host: env.HOST?.trim() || '127.0.0.1', // sin login: por defecto solo este equipo
    puerto: Number(env.PORT) || 3000,
    esperaMs: Number(env.ESPERA_MS) || 90_000, // en Azure los servicios se duermen y tardan en arrancar
  };

  const apim = url(env, 'APIM_URL', false);
  if (apim) {
    return {
      ...comun,
      modo: 'apim',
      cabeceras: { 'Ocp-Apim-Subscription-Key': clave(env, 'APIM_SUBSCRIPTION_KEY') },
      bases: { gestion: `${apim}/gestion`, ingesta: `${apim}/ingesta`, alertas: `${apim}/alertas` },
      salud: { apim: `${apim}/health` },
    };
  }

  const bases = {
    gestion: conApi(url(env, 'GESTION_URL')),
    ingesta: conApi(url(env, 'INGESTA_URL')),
    alertas: conApi(url(env, 'ALERTAS_URL')),
  };
  // Evaluación solo expone su salud; fuera del compose no publica puerto, por eso es opcional
  const evaluacion = conApi(url(env, 'EVALUACION_URL', false));
  return {
    ...comun,
    modo: 'servicios',
    cabeceras: { 'x-functions-key': clave(env, 'FUNCTIONS_KEY') },
    bases,
    salud: Object.fromEntries(
      Object.entries({ ...bases, evaluacion }).map(([nombre, base]) => [nombre, base && `${base}/health`]),
    ),
  };
}
