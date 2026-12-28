// Piezas de la página. Todo el texto entra como nodo de texto (nunca como HTML): los datos no pueden inyectar código.
const SVG = 'http://www.w3.org/2000/svg';

function rellenar(nodo, atributos, hijos) {
  for (const [k, v] of Object.entries(atributos ?? {})) {
    if (k.startsWith('on')) nodo.addEventListener(k.slice(2), v);
    else if (v === true) nodo.setAttribute(k, '');
    else if (v !== false && v != null) nodo.setAttribute(k, v);
  }
  nodo.append(...hijos.flat(Infinity).filter((x) => x != null && x !== false));
  return nodo;
}
export const h = (etiqueta, atributos, ...hijos) => rellenar(document.createElement(etiqueta), atributos, hijos);
const s = (etiqueta, atributos, ...hijos) => rellenar(document.createElementNS(SVG, etiqueta), atributos, hijos);

export const fecha = (iso) => new Date(iso).toLocaleString('es', { dateStyle: 'medium', timeStyle: 'short' });

let reloj;
export function avisar(texto) {
  const caja = document.getElementById('avisos');
  caja.textContent = texto;
  clearTimeout(reloj);
  reloj = setTimeout(() => { caja.textContent = ''; }, 5000);
}

export const nota = (...contenido) => h('div', { class: 'nota' }, ...contenido);
export const error = (e) => h('div', { class: 'nota mal', role: 'alert' }, e.message);

export function campo(etiqueta, nombre, opciones = {}) {
  const { ayuda, valores, valor = '', ...resto } = opciones;
  const id = `c-${nombre}`;
  const atributos = { id, name: nombre, 'aria-describedby': ayuda && `${id}-ayuda`, ...resto };
  const control = valores
    ? h('select', atributos, valores.map(([v, t]) => h('option', { value: v, selected: v === valor }, t)))
    : h('input', { autocomplete: 'off', ...atributos, value: valor });
  return h('div', { class: 'campo' }, h('label', { for: id }, etiqueta), control, ayuda && h('small', { id: `${id}-ayuda` }, ayuda));
}

// Formulario que bloquea el botón mientras guarda y muestra el error junto a él
export function formulario({ boton, secundario, alEnviar, clase = 'rejilla' }, ...campos) {
  const enviar = h('button', { type: 'submit' }, boton);
  const mensaje = h('div', { class: 'ancho' });
  return h('form', {
    class: 'pila ancho',
    onsubmit: async (ev) => {
      ev.preventDefault();
      const datos = Object.fromEntries([...new FormData(ev.target)].map(([k, v]) => [k, v.trim()]));
      enviar.disabled = true;
      mensaje.replaceChildren();
      const lento = avisoLento(mensaje);
      try {
        await alEnviar(datos);
        lento();
        mensaje.replaceChildren();
      } catch (e) {
        lento();
        mensaje.replaceChildren(error(e));
      } finally {
        enviar.disabled = false;
      }
    },
  }, h('div', { class: clase }, ...campos), mensaje, h('div', { class: 'fila' }, enviar, secundario));
}

function avisoLento(caja) {
  const t = setTimeout(() => caja.replaceChildren(nota('El servicio se está despertando. Puede tardar hasta 90 segundos.')), 4000);
  return () => clearTimeout(t);
}

// Caja que muestra la espera, el resultado o el error de una consulta
export function cargar(consulta, clase = 'pila ancho') {
  const caja = h('div', { class: clase, 'aria-busy': 'true' }, h('p', { class: 'tenue' }, 'Cargando…'));
  const lento = avisoLento(caja);
  consulta()
    .then((contenido) => { lento(); caja.replaceChildren(...[contenido].flat().filter(Boolean)); })
    .catch((e) => {
      lento();
      caja.replaceChildren(error(e), h('button', { class: 'secundario', onclick: () => caja.replaceWith(cargar(consulta, clase)) }, 'Volver a intentarlo'));
    })
    .finally(() => caja.removeAttribute('aria-busy'));
  return caja;
}

export const tabla = (columnas, filas) => h('div', { class: 'tabla' }, h('table', null,
  h('thead', null, h('tr', null, columnas.map((c) => h('th', { scope: 'col' }, c)))),
  h('tbody', null, filas)));

// Gráfica de una constante sobre su rango normal. puntos: [{ t, v, fuera }] de antiguo a reciente
export function constante({ titulo, unidad, puntos, min, max, desde, hasta }) {
  const [W, H, izq, der, arr, aba] = [800, 190, 40, 12, 12, 26];
  const ultimo = puntos.at(-1);
  const valores = [...puntos.map((p) => p.v), min, ...(max == null ? [100] : [max])];
  const margen = max == null ? 2 : 10;
  const y0 = Math.min(...valores) - margen;
  const y1 = max == null ? 101 : Math.max(...valores) + margen;
  const x = (t) => izq + (hasta === desde ? 0.5 : (t - desde) / (hasta - desde)) * (W - izq - der);
  const y = (v) => arr + ((y1 - v) / (y1 - y0)) * (H - arr - aba);
  const techo = max ?? 100;
  const hora = (t) => new Date(t).toLocaleString('es', { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' });
  const nFuera = puntos.filter((p) => p.fuera).length;

  return h('section', { class: 'constante' },
    h('div', null,
      h('h3', null, titulo),
      h('p', { class: `valor ${ultimo.fuera ? 'fuera' : ''}` }, String(ultimo.v), h('small', null, ` ${unidad}`)),
      h('p', { class: ultimo.fuera ? 'fuera' : 'tenue' }, ultimo.fuera ? 'Fuera de rango' : 'En rango')),
    s('svg', { viewBox: `0 0 ${W} ${H}`, role: 'img', 'aria-label': `${titulo}: ${puntos.length} mediciones, ${nFuera} fuera de rango. Última: ${ultimo.v} ${unidad}.` },
      s('rect', { class: 'rango', x: izq, y: y(techo), width: W - izq - der, height: y(min) - y(techo) }),
      [min, max].filter((v) => v != null).map((v) => [
        s('line', { class: 'limite', x1: izq, x2: W - der, y1: y(v), y2: y(v) }),
        s('text', { x: izq - 6, y: y(v) + 4, 'text-anchor': 'end' }, String(v))]),
      s('polyline', { class: 'traza', points: puntos.map((p) => `${x(p.t)},${y(p.v)}`).join(' ') }),
      // Fuera de rango cambia también la forma, no solo el color
      puntos.map((p) => {
        const [cx, cy] = [x(p.t), y(p.v)];
        const texto = s('title', null, `${hora(p.t)}: ${p.v} ${unidad}${p.fuera ? ' (fuera de rango)' : ''}`);
        return p.fuera
          ? s('path', { class: 'punto fuera', d: `M${cx} ${cy - 7}l7 7-7 7-7-7z` }, texto)
          : s('circle', { class: 'punto', cx, cy, r: 4 }, texto);
      }),
      s('text', { x: izq, y: H - 7 }, hora(desde)),
      hasta !== desde && s('text', { x: W - der, y: H - 7, 'text-anchor': 'end' }, hora(hasta))));
}
