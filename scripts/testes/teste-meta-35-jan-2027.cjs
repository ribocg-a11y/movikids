#!/usr/bin/env node
/** Meta turno: 20 até 31/12/2026 · 35 a partir de 01/01/2027. Bônus = loc > meta. */
'use strict';

function dateToCmp(s) {
  const p = String(s).split('/');
  if (p.length < 3) return '';
  return p[2] + p[1].padStart(2, '0') + p[0].padStart(2, '0');
}

function metaLocTurnoNaData(dataStr) {
  const cmp = dateToCmp(dataStr);
  return cmp >= '20270101' ? 35 : 20;
}

function metaLocAlvoDia(dataStr, metaAlvo) {
  const padrao = metaLocTurnoNaData(dataStr);
  const informado = Number(metaAlvo) || 0;
  if (padrao >= 35) return Math.max(informado, padrao);
  return padrao;
}

function bonusSozinha(dataStr, n, metaAlvo) {
  const meta = metaLocAlvoDia(dataStr, metaAlvo);
  return n > meta ? 100 : 0;
}

const checks = [];
function eq(name, got, exp) {
  const ok = got === exp;
  checks.push({ name, ok, got, exp });
  if (!ok) console.error('FAIL', name, 'got', got, 'exp', exp);
}

eq('dez/2026', metaLocTurnoNaData('31/12/2026'), 20);
eq('jan/2027', metaLocTurnoNaData('01/01/2027'), 35);
eq('fev/2027', metaLocTurnoNaData('15/02/2027'), 35);
eq('rh20 em jan vira 35', metaLocAlvoDia('02/01/2027', 20), 35);
eq('rh40 em jan fica 40', metaLocAlvoDia('02/01/2027', 40), 40);
eq('rh20 em dez fica 20', metaLocAlvoDia('30/12/2026', 20), 20);
eq('bonus 21 em dez', bonusSozinha('30/12/2026', 21, 20), 100);
eq('bonus 21 em jan ainda nao', bonusSozinha('02/01/2027', 21, 20), 0);
eq('bonus 35 em jan ainda nao', bonusSozinha('02/01/2027', 35, 20), 0);
eq('bonus 36 em jan', bonusSozinha('02/01/2027', 36, 20), 100);

const fail = checks.filter((c) => !c.ok).length;
console.log(JSON.stringify({ test: 'meta-35-jan-2027', ok: fail === 0, fail, checks }, null, 2));
process.exit(fail ? 1 : 0);
