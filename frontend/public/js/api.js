// Todas las llamadas van al servidor del portal, que las reenvía al APIM o a cada servicio
export class ErrorApi extends Error {
  constructor(estado, mensaje) {
    super(mensaje);
    this.estado = estado;
  }
}

async function pedir(ruta, metodo = 'GET', cuerpo) {
  let resp;
  try {
    resp = await fetch(`/api${ruta}`, {
      method: metodo,
      headers: cuerpo && { 'Content-Type': 'application/json' },
      body: cuerpo && JSON.stringify(cuerpo),
    });
  } catch {
    throw new ErrorApi(0, 'No hay conexión con el portal. Comprueba que sigue en marcha.');
  }
  const datos = await resp.json().catch(() => null);
  if (resp.ok) return datos;
  // Cada servicio informa del error a su manera: motivos, error u OperationOutcome
  const motivo = datos?.motivos?.join(' ') || (typeof datos?.error === 'string' && datos.error)
    || datos?.issue?.map((i) => i.diagnostics).filter(Boolean).join(' ');
  throw new ErrorApi(resp.status, motivo || `El servicio respondió con el error ${resp.status}.`);
}

const consulta = (filtros) => new URLSearchParams(Object.entries(filtros).filter(([, v]) => v));

export const api = {
  config: () => pedir('/config'),
  estado: () => pedir('/estado'),
  leer: (recurso, id) => pedir(`/${recurso}/${encodeURIComponent(id)}`),
  // null si no existe (404) o se eliminó (410); cualquier otro error se propaga
  buscar: (recurso, id) => api.leer(recurso, id).catch((e) => {
    if (e.estado === 404 || e.estado === 410) return null;
    throw e;
  }),
  crear: (recurso, datos) => pedir(`/${recurso}`, 'POST', datos),
  actualizar: (recurso, datos) => pedir(`/${recurso}/${encodeURIComponent(datos.id)}`, 'PUT', datos),
  asociar: (id, referencias) => pedir(`/Patient/${id}/related`, 'POST', referencias.map((reference) => ({ reference }))),
  dispositivo: (id, deviceId) => pedir(`/Patient/${id}/device`, 'POST', { deviceId }),
  umbrales: (id, datos) => pedir(`/Patient/${id}/thresholds`, 'POST', datos),
  mediciones: (id, filtros) => pedir(`/Patient/${id}/mediciones?${consulta(filtros)}`),
  medir: (origen, datos) => pedir(`/mediciones/${origen}`, 'POST', datos),
  alertas: (id, filtros) => pedir(`/Patient/${id}/alertas?${consulta(filtros)}`),
};
