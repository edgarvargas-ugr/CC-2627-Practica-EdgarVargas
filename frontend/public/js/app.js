import { api } from './api.js';
import { UMBRALES_GENERALES, construirPersona, contacto, fuera, mediciones, miembros, nombre, umbrales } from './fhir.js';
import { avisar, campo, cargar, constante, error, fecha, formulario, h, nota, tabla } from './ui.js';

const TIPOS = {
  pacientes: { recurso: 'Patient', uno: 'paciente', titulo: 'Pacientes' },
  cuidadores: { recurso: 'RelatedPerson', uno: 'cuidador', titulo: 'Cuidadores' },
  medicos: { recurso: 'Practitioner', uno: 'médico', titulo: 'Médicos' },
};
const seccionDe = (recurso) => Object.keys(TIPOS).find((k) => TIPOS[k].recurso === recurso);
const FORMATO_ID = { pattern: '(?=.*[A-Za-z])[A-Za-z0-9\\-.]{1,64}', title: 'Letras, números, guiones y puntos, con al menos una letra' };
const ir = (ruta) => { location.hash = ruta; };

// ---------- Personas consultadas en este navegador (los servicios no ofrecen un listado) ----------
const recientes = {
  leer(recurso) {
    try { return JSON.parse(localStorage.getItem(`recientes-${recurso}`)) ?? []; } catch { return []; }
  },
  guardar(recurso, lista) {
    try { localStorage.setItem(`recientes-${recurso}`, JSON.stringify(lista.slice(0, 30))); } catch { /* sin almacenamiento */ }
  },
  anotar(r) {
    recientes.guardar(r.resourceType, [{ id: r.id, nombre: nombre(r) }, ...recientes.leer(r.resourceType).filter((x) => x.id !== r.id)]);
  },
};

// ---------- Directorio: pacientes, cuidadores y médicos ----------
function directorio(seccion) {
  const { recurso, uno, titulo } = TIPOS[seccion];
  const lista = recientes.leer(recurso);
  return [
    h('h1', null, titulo),
    formulario({
      boton: 'Buscar', clase: 'rejilla',
      secundario: h('a', { class: 'boton secundario', href: `#/${seccion}/nuevo` }, `Registrar ${uno}`),
      async alEnviar({ id }) {
        const r = await api.buscar(recurso, id);
        if (!r) throw new Error(`No hay ningún ${uno} con el identificador ${id}. Revisa que esté escrito igual o regístralo.`);
        ir(`/${seccion}/${id}`);
      },
    }, campo(`Identificador del ${uno}`, 'id', { required: true, maxlength: 64, placeholder: 'DNI11111' })),
    h('h2', null, 'Consultados en este navegador'),
    lista.length
      ? h('ul', { class: 'lista' }, lista.map((p) => h('li', null,
        h('a', { href: `#/${seccion}/${p.id}` }, h('strong', null, p.nombre), p.id))))
      : h('p', { class: 'tenue' }, `Aquí aparecerán los ${titulo.toLowerCase()} que busques o registres.`),
    lista.length > 0 && h('button', { class: 'secundario', onclick: () => { recientes.guardar(recurso, []); pintar(); } }, 'Olvidar esta lista'),
  ];
}

// ---------- Crear y editar una persona ----------
function formPersona(seccion, { previo, paciente, alGuardar }) {
  const { recurso, uno } = TIPOS[seccion];
  return formulario({
    boton: previo ? 'Guardar cambios' : `Registrar ${uno}`,
    async alEnviar(datos) {
      if (!previo && await api.buscar(recurso, datos.id))
        throw new Error(`Ya existe un ${uno} con el identificador ${datos.id}. Búscalo para editarlo.`);
      if (recurso === 'RelatedPerson' && datos.paciente !== idPaciente(previo) && !await api.buscar('Patient', datos.paciente))
        throw new Error(`No hay ningún paciente con el identificador ${datos.paciente}.`);
      // Al editar se parte de la versión más reciente, por si cambió mientras tanto
      const base = previo && await api.leer(recurso, datos.id);
      const r = construirPersona(recurso, datos, base ?? undefined);
      await (previo ? api.actualizar(recurso, r) : api.crear(recurso, r));
      recientes.anotar(r);
      avisar(previo ? 'Cambios guardados' : `${uno[0].toUpperCase()}${uno.slice(1)} registrado`);
      await alGuardar(r);
    },
  },
  campo('Identificador', 'id', { required: true, readonly: Boolean(previo), valor: previo?.id, ...FORMATO_ID, ayuda: previo ? 'No se puede cambiar.' : 'Con al menos una letra. Por ejemplo, DNI11111.' }),
  campo('Nombre completo', 'nombre', { required: true, maxlength: 200, valor: previo ? nombre(previo) : '' }),
  campo('Correo electrónico', 'email', { type: 'email', valor: contacto(previo, 'email'), ayuda: 'Aquí llegan las alertas.' }),
  campo('Teléfono', 'telefono', { type: 'tel', maxlength: 40, valor: contacto(previo, 'phone') }),
  recurso !== 'Practitioner' && campo('Fecha de nacimiento', 'nacimiento', { type: 'date', valor: previo?.birthDate }),
  recurso === 'Patient' && campo('Sexo', 'sexo', { valor: previo?.gender ?? '', valores: [['', 'Sin indicar'], ['female', 'Mujer'], ['male', 'Hombre'], ['other', 'Otro'], ['unknown', 'Desconocido']] }),
  recurso === 'RelatedPerson' && campo('Paciente a su cargo', 'paciente', { required: true, valor: idPaciente(previo) || paciente, ...FORMATO_ID, ayuda: 'Identificador de un paciente ya registrado.' }),
  recurso === 'RelatedPerson' && campo('Relación con el paciente', 'parentesco', { maxlength: 80, valor: previo?.relationship?.[0]?.text ?? '', placeholder: 'Hija, vecino, cuidador…' }),
  recurso === 'Practitioner' && campo('Especialidad', 'especialidad', { maxlength: 80, valor: previo?.qualification?.[0]?.code?.text ?? '' }));
}
const idPaciente = (r) => r?.patient?.reference?.split('/').pop() ?? '';

function nuevaPersona(seccion, paciente) {
  const { recurso, uno } = TIPOS[seccion];
  const esContacto = recurso !== 'Patient';
  return [
    h('h1', null, `Registrar ${uno}`),
    esContacto && paciente && nota(`Al registrarlo se añadirá al grupo del paciente ${paciente} y recibirá sus alertas.`),
    formPersona(seccion, {
      paciente,
      async alGuardar(r) {
        if (!esContacto || !paciente) return ir(`/${seccion}/${r.id}`);
        try {
          await cambiarGrupo(paciente, (g) => [...g, `${recurso}/${r.id}`]);
        } catch (e) {
          throw new Error(`El ${uno} quedó registrado, pero no se pudo añadir al grupo: ${e.message} Añádelo desde la ficha del paciente.`);
        }
        ir(`/pacientes/${paciente}/grupo`);
      },
    }),
  ];
}

const persona = (seccion, id) => [cargar(async () => {
  const r = await api.buscar(TIPOS[seccion].recurso, id);
  if (!r) return noExiste(seccion, id);
  recientes.anotar(r);
  return [
    h('h1', null, nombre(r)),
    idPaciente(r) && h('p', null, 'A cargo de ', h('a', { href: `#/pacientes/${idPaciente(r)}/grupo` }, `el paciente ${idPaciente(r)}`)),
    formPersona(seccion, { previo: r, alGuardar: pintar }),
  ];
})];

const noExiste = (seccion, id) => [
  h('h1', null, `No hay ningún ${TIPOS[seccion].uno} con el identificador ${id}`),
  h('a', { class: 'boton', href: `#/${seccion}` }, 'Buscar otro'),
];

// ---------- Ficha del paciente ----------
const PESTANAS = {
  mediciones: ['Mediciones', verMediciones],
  alertas: ['Alertas', (p) => verAlertas(p)],
  grupo: ['Cuidadores y médicos', (p) => verGrupo(p)],
  seguimiento: ['Reloj y umbrales', (p) => verSeguimiento(p)],
  datos: ['Datos personales', (p) => formPersona('pacientes', { previo: p, alGuardar: pintar })],
};

const paciente = (id, pestana = 'mediciones') => [cargar(async () => {
  const p = await api.buscar('Patient', id);
  if (!p) return noExiste('pacientes', id);
  recientes.anotar(p);
  const edad = p.birthDate && Math.floor((Date.now() - Date.parse(p.birthDate)) / 31_557_600_000);
  return [
    h('div', { class: 'ficha' },
      h('div', null, h('h1', null, nombre(p)), h('p', null, edad ? `${p.id}, ${edad} años` : p.id)),
      h('nav', { class: 'pestanas', 'aria-label': 'Ficha del paciente' }, Object.entries(PESTANAS).map(([clave, [texto]]) =>
        h('a', { href: `#/pacientes/${id}/${clave}`, 'aria-current': clave === pestana && 'page' }, texto)))),
    h('div', { class: 'pila ancho' }, (PESTANAS[pestana] ?? PESTANAS.mediciones)[1](p)),
  ];
})];

// Filtro por días del calendario local; los servicios trabajan en UTC
function porFechas(consulta) {
  const resultado = h('div', { class: 'pila ancho' });
  const buscar = ({ desde, hasta }) => {
    if (desde && hasta && desde > hasta) throw new Error('La fecha inicial no puede ser posterior a la final.');
    resultado.replaceChildren(cargar(() => consulta({
      desde: desde && new Date(`${desde}T00:00:00`).toISOString(),
      hasta: hasta && new Date(`${hasta}T23:59:59`).toISOString(),
      limite: 500,
    })));
  };
  buscar({});
  return [formulario({ boton: 'Filtrar', alEnviar: buscar },
    campo('Desde', 'desde', { type: 'date' }), campo('Hasta', 'hasta', { type: 'date' })), resultado];
}

// El servidor de historias repite durante un minuto la respuesta de una búsqueda idéntica, y no saldría una medición
// recién registrada. Con un límite distinto en cada consulta (5 min por delante: lo máximo que admite ingesta) sí sale.
let ultimoLimite = 0;
function hastaAhora(hasta) {
  ultimoLimite = Math.max(ultimoLimite + 1000, Date.now() + 300_000);
  return new Date(Math.min(ultimoLimite, hasta ? Date.parse(hasta) : Infinity)).toISOString();
}

function verMediciones(p) {
  return [
    ...porFechas(async (filtros) => {
      const [bundle, goal] = await Promise.all([api.mediciones(p.id, { ...filtros, hasta: hastaAhora(filtros.hasta) }), api.buscar('Goal', p.id)]);
      const filas = mediciones(bundle);
      const u = umbrales(goal) ?? UMBRALES_GENERALES;
      if (!filas.length) return h('p', null, 'No hay mediciones en estas fechas. Registra una más abajo o espera a que las envíe el reloj.');
      const tiempos = filas.map((m) => Date.parse(m.fecha));
      const serie = (clave) => filas.filter((m) => m[clave] != null).reverse()
        .map((m) => ({ t: Date.parse(m.fecha), v: m[clave], fuera: fuera(m, u)[clave] }));
      const eje = { desde: Math.min(...tiempos), hasta: Math.max(...tiempos) };
      const spo2 = serie('spo2');
      const fc = serie('fc');
      return [
        h('div', { class: 'hoja' },
          spo2.length > 0 && constante({ titulo: 'Oxígeno en sangre', unidad: '%', puntos: spo2, min: u.spo2Min, ...eje }),
          fc.length > 0 && constante({ titulo: 'Frecuencia cardiaca', unidad: 'lpm', puntos: fc, min: u.fcMin, max: u.fcMax, ...eje })),
        h('p', { class: 'tenue' }, goal ? 'La franja verde es el rango propio de este paciente.' : 'La franja verde es el rango general: este paciente no tiene umbrales propios.'),
        bundle.hayMas && nota('Hay más mediciones de las que se muestran. Acota las fechas para verlas.'),
        tabla(['Fecha', 'Oxígeno (%)', 'Frecuencia (lpm)', 'Origen'], filas.map((m) => {
          const f = fuera(m, u);
          return h('tr', null, h('td', null, fecha(m.fecha)),
            h('td', { class: f.spo2 && 'fuera' }, String(m.spo2 ?? 'Sin dato')),
            h('td', { class: f.fc && 'fuera' }, String(m.fc ?? 'Sin dato')),
            h('td', null, { manual: 'Manual', dispositivo: 'Reloj' }[m.origen] ?? 'Sin indicar'));
        })),
      ];
    }),
    h('h2', null, 'Registrar una medición'),
    formMedicion(p),
  ];
}

function formMedicion(p) {
  const ahora = new Date(Date.now() - new Date().getTimezoneOffset() * 60_000).toISOString().slice(0, 16);
  const origen = (valor, texto, marcado) => h('label', { class: 'opcion' }, h('input', { type: 'radio', name: 'origen', value: valor, checked: marcado }), texto);
  return formulario({
    boton: 'Registrar medición',
    async alEnviar(d) {
      // Si no se tocó la hora, se usa el instante exacto: dos mediciones seguidas no deben coincidir
      const momento = d.fecha === ahora ? new Date() : new Date(d.fecha);
      await api.medir(d.origen, { pacienteId: p.id, spo2: Number(d.spo2), frecuenciaCardiaca: Number(d.fc), fecha: momento.toISOString() });
      avisar('Medición registrada');
      pintar();
    },
  },
  campo('Oxígeno en sangre (%)', 'spo2', { type: 'number', min: 30, max: 100, step: 'any', required: true }),
  campo('Frecuencia cardiaca (lpm)', 'fc', { type: 'number', min: 20, max: 250, step: 1, required: true }),
  campo('Fecha y hora', 'fecha', { type: 'datetime-local', valor: ahora, required: true }),
  h('fieldset', null, h('legend', null, 'Origen'), origen('manual', 'Tomada a mano', true), origen('dispositivo', 'Del reloj')));
}

const verAlertas = (p) => porFechas(async (filtros) => {
  const { alertas } = await api.alertas(p.id, filtros);
  if (!alertas.length) return h('p', null, 'No se ha enviado ninguna alerta en estas fechas. Se envía una cuando hay 3 mediciones fuera de rango en 3 minutos.');
  return [
    h('p', null, h('strong', null, alertas.length === 1 ? '1 alerta enviada.' : `${alertas.length} alertas enviadas.`), ` La última, el ${fecha(alertas[0].fechaEnvio)}.`),
    alertas.length === 500 && nota('Se muestran las 500 más recientes. Acota las fechas para ver otras.'),
    tabla(['Enviada', 'Oxígeno (%)', 'Frecuencia (lpm)', 'Mediciones fuera de rango', 'Destinatarios'], alertas.map((a) => {
      const f = fuera({ spo2: a.spo2, fc: a.frecuenciaCardiaca }, a.umbrales);
      return h('tr', null, h('td', null, fecha(a.fechaEnvio)),
        h('td', { class: f.spo2 && 'fuera' }, `${a.spo2} (mínimo ${a.umbrales.spo2Min})`),
        h('td', { class: f.fc && 'fuera' }, `${a.frecuenciaCardiaca} (${a.umbrales.fcMin} a ${a.umbrales.fcMax})`),
        h('td', null, String(a.medicionesFueraDeRango)), h('td', null, String(a.destinatarios)));
    })),
  ];
});

// Gestión reemplaza el grupo entero: se relee justo antes de cambiarlo para no perder a nadie
async function cambiarGrupo(id, cambio) {
  const actuales = miembros(await api.buscar('CareTeam', id), id);
  await api.asociar(id, [...new Set(cambio(actuales))]);
}

const verGrupo = (p) => cargar(async () => {
  const careTeam = await api.buscar('CareTeam', p.id);
  const personas = await Promise.all(miembros(careTeam, p.id).map(async (ref) => {
    const [recurso, id] = ref.split('/');
    return { ref, recurso, id, r: seccionDe(recurso) ? await api.buscar(recurso, id) : null };
  }));
  const correos = [careTeam && p, ...personas.map((x) => x.r)].filter((r) => contacto(r, 'email'));
  const quitar = (x) => async (ev) => {
    ev.target.disabled = true;
    try {
      await cambiarGrupo(p.id, (g) => g.filter((ref) => ref !== x.ref));
      avisar(`${nombre(x.r) || x.id} ya no está en el grupo`);
      pintar();
    } catch (e) {
      ev.target.disabled = false;
      ev.target.closest('li').append(error(e));
    }
  };
  return [
    correos.length === 0 && h('div', { class: 'nota mal' }, careTeam
      ? 'Nadie recibirá las alertas: ninguna persona del grupo tiene correo.'
      : 'Nadie recibirá las alertas: este paciente todavía no tiene grupo. Añade un cuidador o un médico con correo.'),
    correos.length > 0 && h('p', null, `Las alertas llegan a ${correos.map(nombre).join(', ')}.`),
    personas.length > 0 && h('ul', { class: 'lista' }, personas.map((x) => h('li', null,
      h('div', null,
        h('a', { href: `#/${seccionDe(x.recurso) ?? 'pacientes'}/${x.id}` }, h('strong', null, x.r ? nombre(x.r) : x.id)),
        [x.recurso === 'Practitioner' ? 'Médico' : x.r?.relationship?.[0]?.text || 'Cuidador', contacto(x.r, 'email') || 'sin correo'].join(', ')),
      h('button', { class: 'secundario', onclick: quitar(x) }, 'Quitar del grupo')))),
    h('div', { class: 'fila' },
      h('a', { class: 'boton', href: `#/cuidadores/nuevo?paciente=${p.id}` }, 'Registrar cuidador'),
      h('a', { class: 'boton', href: `#/medicos/nuevo?paciente=${p.id}` }, 'Registrar médico')),
    h('h2', null, 'Añadir a alguien ya registrado'),
    formulario({
      boton: 'Añadir al grupo',
      async alEnviar({ recurso, id }) {
        const r = await api.buscar(recurso, id);
        if (!r) throw new Error(`No hay ningún ${TIPOS[seccionDe(recurso)].uno} con el identificador ${id}.`);
        if (recurso === 'RelatedPerson' && idPaciente(r) !== p.id)
          throw new Error(`${nombre(r)} está a cargo del paciente ${idPaciente(r)}. Cámbialo en su ficha o registra otro cuidador.`);
        await cambiarGrupo(p.id, (g) => [...g, `${recurso}/${id}`]);
        avisar(`${nombre(r)} se añadió al grupo`);
        pintar();
      },
    },
    campo('Tipo', 'recurso', { valores: [['RelatedPerson', 'Cuidador'], ['Practitioner', 'Médico']] }),
    campo('Identificador', 'id', { required: true, maxlength: 64 })),
  ];
});

const verSeguimiento = (p) => cargar(async () => {
  const [device, goal] = await Promise.all([api.buscar('Device', p.id), api.buscar('Goal', p.id)]);
  const propios = umbrales(goal);
  const u = propios ?? UMBRALES_GENERALES;
  return [
    h('h2', null, 'Reloj'),
    formulario({
      boton: 'Guardar reloj',
      async alEnviar({ deviceId }) { await api.dispositivo(p.id, deviceId); avisar('Reloj guardado'); },
    }, campo('Identificador del reloj', 'deviceId', { required: true, maxlength: 100, valor: device?.identifier?.[0]?.value, ayuda: device ? undefined : 'Este paciente todavía no tiene reloj.' })),
    h('h2', null, 'Umbrales'),
    !propios && nota('Este paciente usa los umbrales generales. Guárdalos para fijar los suyos.'),
    formulario({
      boton: 'Guardar umbrales',
      async alEnviar(d) {
        const datos = { spo2Min: Number(d.spo2Min), heartRateMin: Number(d.fcMin), heartRateMax: Number(d.fcMax), condition: d.condicion || 'Sin condición indicada' };
        if (datos.heartRateMin >= datos.heartRateMax) throw new Error('La frecuencia mínima debe ser menor que la máxima.');
        await api.umbrales(p.id, datos);
        avisar('Umbrales guardados');
        pintar();
      },
    },
    campo('Oxígeno mínimo (%)', 'spo2Min', { type: 'number', min: 30, max: 100, step: 1, required: true, valor: u.spo2Min }),
    campo('Condición médica', 'condicion', { maxlength: 200, valor: propios?.condicion, placeholder: 'EPOC' }),
    campo('Frecuencia mínima (lpm)', 'fcMin', { type: 'number', min: 20, max: 250, step: 1, required: true, valor: u.fcMin }),
    campo('Frecuencia máxima (lpm)', 'fcMax', { type: 'number', min: 20, max: 250, step: 1, required: true, valor: u.fcMax })),
  ];
});

// ---------- Estado de los servicios ----------
const SERVICIOS = { gestion: 'Gestión de pacientes', ingesta: 'Registro de mediciones', evaluacion: 'Evaluación de mediciones', alertas: 'Alertas' };
const verEstado = () => [
  h('h1', null, 'Estado de los servicios'),
  cargar(async () => {
    const { modo, servicios } = await api.estado();
    return [
      h('p', null, modo === 'apim' ? 'El portal llega a los servicios a través del APIM.' : 'El portal llama directamente a cada servicio.'),
      h('div', { class: 'servicios' }, Object.entries(SERVICIOS).filter(([k]) => servicios[k]).map(([k, titulo]) => {
        const sv = servicios[k];
        return h('section', { class: 'servicio' }, h('h2', null, titulo),
          h('p', { class: { sano: 'ok', 'no configurado': 'tenue' }[sv.estado] ?? 'ko' }, sv.estado[0].toUpperCase() + sv.estado.slice(1)),
          h('ul', null, sv.comprobaciones.map((c) => h('li', { class: !c.ok && 'ko' }, `${c.nombre}: ${c.ok ? 'responde' : 'no responde'}`))));
      })),
      h('button', { class: 'secundario', onclick: pintar }, 'Comprobar de nuevo'),
    ];
  }),
];

// ---------- Rutas ----------
let rutaAnterior;
function pintar() {
  const [camino, consulta] = location.hash.slice(1).split('?');
  const [seccion = 'pacientes', id, pestana] = camino.split('/').filter(Boolean).map(decodeURIComponent);
  let vista;
  if (seccion === 'estado') vista = verEstado();
  else if (!TIPOS[seccion]) return ir('/pacientes');
  else if (!id) vista = directorio(seccion);
  else if (id === 'nuevo') vista = nuevaPersona(seccion, new URLSearchParams(consulta).get('paciente') ?? '');
  else vista = seccion === 'pacientes' ? paciente(id, pestana) : persona(seccion, id);

  const main = document.getElementById('contenido');
  main.replaceChildren(h('div', { class: 'pila' }, vista));
  for (const a of document.querySelectorAll('.panel nav a'))
    if (a.hash === `#/${seccion}`) a.setAttribute('aria-current', 'page'); else a.removeAttribute('aria-current');
  if (rutaAnterior !== undefined && rutaAnterior !== camino) main.focus();
  rutaAnterior = camino;
}
addEventListener('hashchange', pintar);
pintar();
