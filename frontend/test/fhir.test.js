import assert from 'node:assert/strict';
import { test } from 'node:test';
import { construirPersona, fuera, mediciones, miembros, umbrales } from '../public/js/fhir.js';

test('crear una persona pone el mismo id en id e identifier', () => {
  const r = construirPersona('RelatedPerson', { id: 'DNI4', nombre: 'Ana', email: 'a@b.c', telefono: '', nacimiento: '', paciente: 'DNI1', parentesco: 'Hija' });
  assert.equal(r.id, 'DNI4');
  assert.equal(r.identifier[0].value, 'DNI4');
  assert.deepEqual(r.patient, { reference: 'Patient/DNI1' });
  assert.deepEqual(r.telecom, [{ system: 'email', value: 'a@b.c' }]);
  assert.ok(!('birthDate' in r));
});

test('editar conserva lo que el formulario no muestra', () => {
  const previo = {
    resourceType: 'Patient', id: 'P1', meta: { versionId: '3' }, identifier: [{ system: 'x', value: 'P1' }],
    name: [{ given: ['Luis'], family: 'Paz' }], address: [{ city: 'Granada' }], gender: 'male',
    telecom: [{ system: 'email', value: 'viejo@b.c', use: 'home' }, { system: 'fax', value: '1' }],
  };
  const r = construirPersona('Patient', { id: 'P1', nombre: 'Luis Paz', email: 'nuevo@b.c', telefono: '', nacimiento: '', sexo: 'male' }, previo);
  assert.deepEqual(r.address, previo.address);
  assert.deepEqual(r.name, previo.name);
  assert.deepEqual(r.telecom, [{ system: 'email', value: 'nuevo@b.c', use: 'home' }, { system: 'fax', value: '1' }]);
  assert.equal(previo.telecom[0].value, 'viejo@b.c');
  assert.ok(!r.meta);
});

test('los miembros del grupo no incluyen al paciente ni repetidos', () => {
  const p = (reference) => ({ member: { reference } });
  assert.deepEqual(miembros({ participant: [p('Patient/P1'), p('Practitioner/M1'), p('Practitioner/M1')] }, 'P1'), ['Practitioner/M1']);
  assert.deepEqual(miembros(null, 'P1'), []);
});

test('une SpO2 y frecuencia de la misma medición y ordena de reciente a antigua', () => {
  const o = (code, value, fecha) => ({ resource: { code: { coding: [{ code }] }, valueQuantity: { value }, effectiveDateTime: fecha } });
  const r = mediciones({ entry: [
    o('59408-5', 97, '2026-01-01T10:00:00Z'), o('8867-4', 70, '2026-01-01T10:00:00Z'),
    o('59408-5', 85, '2026-01-01T10:00:00Z'), o('8867-4', 120, '2026-01-01T10:00:00Z'), // misma hora, otra medición
    o('8867-4', 80, '2026-01-02T10:00:00Z'),
  ] });
  assert.deepEqual(r.map((m) => [m.spo2, m.fc]), [[undefined, 80], [97, 70], [85, 120]]);
  assert.deepEqual(fuera(r[2], { spo2Min: 92, fcMin: 50, fcMax: 110 }), { spo2: true, fc: true });
  assert.deepEqual(fuera(r[0], { spo2Min: 92, fcMin: 50, fcMax: 110 }), { spo2: false, fc: false });
});

test('sin Goal no hay umbrales propios; un límite 0 se respeta', () => {
  assert.equal(umbrales(null), null);
  const u = umbrales({ target: [{ measure: { coding: [{ code: '8867-4' }] }, detailRange: { low: { value: 0 }, high: { value: 100 } } }] });
  assert.deepEqual([u.spo2Min, u.fcMin, u.fcMax], [92, 0, 100]);
});
