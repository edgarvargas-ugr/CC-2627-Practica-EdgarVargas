// Traducción entre los formularios y los recursos FHIR que manejan los servicios. Sin acceso a red ni a la página.
export const SPO2 = '59408-5';
export const FC = '8867-4';
// Los que aplica servicio-evaluacion-mediciones cuando el paciente no tiene umbrales propios
export const UMBRALES_GENERALES = { spo2Min: 92, fcMin: 50, fcMax: 110 };

export function nombre(r) {
  const n = r?.name?.[0];
  return n?.text || [...(n?.given ?? []), n?.family].filter(Boolean).join(' ') || r?.id || '';
}

export const contacto = (r, sistema) => r?.telecom?.find((t) => t.system === sistema)?.value ?? '';

// Parte del recurso ya guardado para no perder los campos que el formulario no muestra
export function construirPersona(tipo, datos, previo = {}) {
  const r = structuredClone(previo);
  delete r.meta;
  delete r.text;
  r.resourceType = tipo;
  r.id = datos.id;
  if (!r.identifier?.length) {
    r.identifier = [{
      type: { coding: [{ system: 'http://terminology.hl7.org/CodeSystem/v2-0203', code: 'NI' }] },
      system: 'urn:app-monitoreo:identificacion',
    }];
  }
  r.identifier[0].value = datos.id;
  if (datos.nombre !== nombre(previo)) r.name = [{ text: datos.nombre }, ...(r.name ?? []).slice(1)];

  const otros = (r.telecom ?? []).filter((t) => t !== r.telecom.find((x) => x.system === 'email') && t !== r.telecom.find((x) => x.system === 'phone'));
  const telecom = [];
  for (const [system, value] of [['email', datos.email], ['phone', datos.telefono]])
    if (value) telecom.push({ ...(previo.telecom?.find((t) => t.system === system)), system, value });
  poner(r, 'telecom', [...telecom, ...otros]);

  if (tipo !== 'Practitioner') poner(r, 'birthDate', datos.nacimiento);
  if (tipo === 'Patient') poner(r, 'gender', datos.sexo);
  if (tipo === 'RelatedPerson') {
    r.patient = { reference: `Patient/${datos.paciente}` };
    if (datos.parentesco !== (previo.relationship?.[0]?.text ?? '')) poner(r, 'relationship', datos.parentesco ? [{ text: datos.parentesco }] : []);
  }
  if (tipo === 'Practitioner' && datos.especialidad !== (previo.qualification?.[0]?.code?.text ?? ''))
    poner(r, 'qualification', datos.especialidad ? [{ code: { text: datos.especialidad } }] : []);
  return r;
}

function poner(objeto, campo, valor) {
  if (!valor || valor.length === 0) delete objeto[campo];
  else objeto[campo] = valor;
}

// Referencias del grupo sin el propio paciente: gestión lo añade siempre
export const miembros = (careTeam, pacienteId) =>
  [...new Set((careTeam?.participant ?? []).map((p) => p.member?.reference).filter((r) => r && r !== `Patient/${pacienteId}`))];

export function umbrales(goal) {
  if (!goal) return null;
  const rango = (codigo) => goal.target?.find((t) => t.measure?.coding?.[0]?.code === codigo)?.detailRange;
  return {
    spo2Min: rango(SPO2)?.low?.value ?? UMBRALES_GENERALES.spo2Min,
    fcMin: rango(FC)?.low?.value ?? UMBRALES_GENERALES.fcMin,
    fcMax: rango(FC)?.high?.value ?? UMBRALES_GENERALES.fcMax,
    condicion: goal.note?.[0]?.text ?? '',
  };
}

// Cada medición se guarda como dos Observation seguidas (SpO2 y frecuencia) con la misma fecha y origen
export function mediciones(bundle) {
  const filas = [];
  for (const { resource: o } of bundle.entry ?? []) {
    const campo = { [SPO2]: 'spo2', [FC]: 'fc' }[o?.code?.coding?.[0]?.code];
    if (!campo || !o.effectiveDateTime) continue;
    const origen = o.meta?.tag?.find((t) => t.system === 'urn:cloud-health-monitor:origen')?.code ?? '';
    let fila = filas.find((f) => f.fecha === o.effectiveDateTime && f.origen === origen && f[campo] === undefined);
    if (!fila) filas.push(fila = { fecha: o.effectiveDateTime, origen });
    fila[campo] = o.valueQuantity?.value;
  }
  return filas.sort((a, b) => Date.parse(b.fecha) - Date.parse(a.fecha));
}

export const fuera = (m, u) => ({ spo2: m.spo2 < u.spo2Min, fc: m.fc < u.fcMin || m.fc > u.fcMax });
