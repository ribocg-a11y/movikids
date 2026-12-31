/* MOVI KIDS — Gestão de Pessoas (FASE 15) — bridge GAS */
(function (global) {
  'use strict';

  var GP_API_TIMEOUT_MS = {
    buscarPainelColaborador: 90000,
    buscarPainelColaboradorPreview: 90000,
    // I135 — lite ~50s / full ~90–110s; margem para Operadores Folha/Escala
    painelGestaoPessoasAdmin: 150000,
    alertasPontoGestaoAdmin: 45000,
    repararRhPlanilhaAdmin: 90000
  };

  function mkMetaLocNaData_(when) {
    var dt = when instanceof Date ? when : new Date();
    var y = dt.getFullYear();
    if (y >= 2027) return 35;
    return 20;
  }
  global.mkMetaLocNaData_ = mkMetaLocNaData_;

  function gpUnidadeParams_() {
    var uid = '';
    try {
      var q = new URLSearchParams(global.location && global.location.search || '');
      uid = q.get('unidade') || q.get('unit') || '';
    } catch (e) { /* ok */ }
    if (!uid && typeof global.mkUnidadeId_ === 'function') {
      try { uid = global.mkUnidadeId_(); } catch (e2) { /* ok */ }
    }
    uid = String(uid || '').trim().toLowerCase();
    if (!uid || uid === 'all') return {};
    return { unidadeId: uid };
  }

  function gpApi(action, params) {
    if (typeof global.api !== 'function') {
      return Promise.reject(new Error('mk-api.js não carregado'));
    }
    const payload = Object.assign({ action: action }, params || {});
    const timeoutMs = GP_API_TIMEOUT_MS[action] || 45000;
    return global.api(payload, timeoutMs).then(function (r) {
      if (r && r.ok === false) throw new Error(r.erro || r.error || 'Erro GAS');
      return r;
    });
  }

  function gpMapPainel(id, data) {
    const c = data.colaborador || {};
    const pg = data.pagamento || {};
    const hol = pg.holerite || {};
    const m = data.metas || {};
    const cad = c.cadastro || {};
    return {
      id: String(id),
      label: c.label || c.nome || 'Colaborador',
      letra: (c.label || 'C').charAt(0).toUpperCase(),
      owner: false,
      funcao: c.funcao || 'Colaborador',
      admissao: c.admissao || cad.admissao || '',
      turno: c.turno || '',
      cadastro: {
        nomeCompleto: cad.nomeCompleto || c.label || '',
        cpf: cad.cpf || '', nascimento: cad.nascimento || '', telefone: cad.telefone || '',
        email: cad.email || '', endereco: cad.endereco || '', emergencia: cad.emergencia || '',
        admissao: cad.admissao || c.admissao || '', pix: cad.pix || ''
      },
      cadastroPct: typeof c.cadastroPct === 'number' ? c.cadastroPct : (data.cadastroPct || 0),
      cadastroOk: c.cadastroOk === true || data.cadastroOk === true,
      statusHoje: (data.ponto && data.ponto.statusHoje) || 'fora',
      pontoHoje: (data.ponto && data.ponto.hoje) || null,
      folha: (data.ponto && data.ponto.folha) || [],
      jornada: (data.ponto && data.ponto.jornada) || null,
      meta: (typeof global.mkHolTemMeta_ === 'function' && !global.mkHolTemMeta_(id))
        ? null
        : (m.alvo ? {
        alvo: m.alvo, atual: m.atual, bonusValor: m.bonusValor || 100, bonusMin: m.bonusMin || ((typeof mkMetaLocNaData_ === 'function' ? mkMetaLocNaData_() : 20) + 1),
        admissao: c.admissao, diasMes: (m.diasMes || []).map(function (d) {
          return {
            data: d.data,
            dia: d.diaSemana || d.dia || '',
            loc: d.loc,
            bonusOk: d.bonusOk,
            bonusValor: d.bonusValor,
            juntas: !!d.juntas
          };
        })
      } : null),
      semMeta: (typeof global.mkHolTemMeta_ === 'function' && !global.mkHolTemMeta_(id)),
      escala: data.escala || [],
      bancoHoras: data.bancoHoras || '0h00',
      pagamento: {
        base: pg.base != null ? pg.base : 1621, bonus: pg.bonus || 0, faltas: pg.faltas || 0, dependentes: pg.dependentes || 0,
        competencia: pg.competencia, pagamentoEm: pg.pagamentoEm, diasTrabalhados: pg.diasTrabalhados,
        diasMes: pg.diasMes, obs: pg.obs,
        beneficios: pg.beneficios || {},
        holerite: hol
      },
      _holerite: hol,
      comunicados: data.comunicados || [],
      avaliacoes: data.avaliacoes || [],
      historicoDesempenho: data.historicoDesempenho || null,
      competenciaAtiva: data.competencia || (pg.competencia || '')
    };
  }

  function gpCompetenciasList_(nMonths) {
    nMonths = Math.min(24, Math.max(3, Number(nMonths) || 12));
    const list = [];
    const now = new Date();
    for (let i = 0; i < nMonths; i++) {
      const d = new Date(now.getFullYear(), now.getMonth() - i, 1);
      list.push(String(d.getMonth() + 1).padStart(2, '0') + '/' + d.getFullYear());
    }
    return list;
  }

  global.MK_GestaoPessoas = {
    competenciasList: gpCompetenciasList_,
    mesLabel: function (comp) {
      const m = parseInt(String(comp || '').slice(0, 2), 10);
      const names = ['Jan', 'Fev', 'Mar', 'Abr', 'Mai', 'Jun', 'Jul', 'Ago', 'Set', 'Out', 'Nov', 'Dez'];
      const pts = String(comp || '').split('/');
      return (names[m - 1] || String(comp || '').slice(0, 2)) + '/' + (pts[1] || '');
    },
    listarColaboradores: function () {
      var uParams = gpUnidadeParams_();
      var uidKey = uParams.unidadeId || 'all';
      var CACHE_KEY = 'mk_gp_list_colab_v2_' + uidKey;
      var CACHE_MS = 120000;
      try {
        var raw = sessionStorage.getItem(CACHE_KEY);
        if (raw) {
          var packed = JSON.parse(raw);
          if (packed && packed.at && (Date.now() - packed.at) < CACHE_MS && Array.isArray(packed.list) && packed.list.length) {
            // Refresh em background; devolve cache na hora (I115)
            gpApi('listarColaboradoresGestao', uParams).then(function (r) {
              var list = (r.colaboradores || r.operadores || []).filter(function (o) { return o.hasPin !== false; });
              try { sessionStorage.setItem(CACHE_KEY, JSON.stringify({ at: Date.now(), list: list })); } catch (e) { /* ok */ }
            }).catch(function () { /* ok */ });
            return Promise.resolve(packed.list);
          }
        }
      } catch (e) { /* ok */ }
      return gpApi('listarColaboradoresGestao', uParams).then(function (r) {
        var list = (r.colaboradores || r.operadores || []).filter(function (o) { return o.hasPin !== false; });
        try { sessionStorage.setItem(CACHE_KEY, JSON.stringify({ at: Date.now(), list: list })); } catch (e2) { /* ok */ }
        return list;
      });
    },
    loginPainel: function (operadorId, pin, opts) {
      const params = { operadorId: operadorId, pin: pin };
      if (opts && opts.competencia) params.competencia = String(opts.competencia).trim();
      // I129 — após bater ponto, força rebuild (evita cache 90s sem a batida)
      if (opts && (opts.force === true || opts.force === 1 || opts.force === '1')) params.force = '1';
      return gpApi('buscarPainelColaborador', params).then(function (r) {
        const mapped = gpMapPainel(operadorId, r);
        mapped.preview = false;
        try {
          sessionStorage.setItem('mk_gp_painel_' + String(operadorId), JSON.stringify({ at: Date.now(), mapped: mapped }));
        } catch (e) { /* ok */ }
        return mapped;
      });
    },
    loginPainelPreview: function (operadorId, adminPin, opts) {
      const params = { operadorId: operadorId, adminPin: adminPin };
      if (opts && opts.competencia) params.competencia = String(opts.competencia).trim();
      return gpApi('buscarPainelColaboradorPreview', params).then(function (r) {
        const mapped = gpMapPainel(operadorId, r);
        mapped.preview = true;
        return mapped;
      });
    },
    painelAdmin: function (pinParams, opts) {
      const payload = Object.assign({}, pinParams || {});
      if (opts && opts.competencia) payload.competencia = String(opts.competencia).trim();
      return gpApi('painelGestaoPessoasAdmin', payload);
    },
    listarColaboradoresPreview: function (adminPin) {
      return gpApi('listarColaboradoresGestaoPreview', Object.assign({ adminPin: adminPin }, gpUnidadeParams_())).then(function (r) {
        return (r.colaboradores || []).filter(function (o) { return o.hasPin !== false; });
      });
    },
    registrarPonto: function (operadorId, pin, tipo) {
      return gpApi('registrarPontoColaborador', { operadorId: operadorId, pin: pin, tipo: tipo });
    },
    statusAbas: function () {
      return gpApi('gestaoPessoasStatus');
    },
    alertasAdmin: function (pinParams) {
      return gpApi('alertasPontoGestaoAdmin', pinParams || {});
    },
    instalarAbasAdmin: function (pinParams) {
      return gpApi('instalarAbasGestaoPessoasAdmin', pinParams || {});
    },
    salvarComunicado: function (pinParams, data) {
      return gpApi('salvarComunicadoRhAdmin', Object.assign({}, pinParams || {}, data || {}));
    },
    salvarCadastro: function (operadorId, pin, cadastro) {
      return gpApi('salvarCadastroColaborador', Object.assign({ operadorId: operadorId, pin: pin }, cadastro || {}));
    },
    salvarCadastroAdmin: function (pinParams, data) {
      return gpApi('salvarCadastroRhAdmin', Object.assign({}, pinParams || {}, data || {}));
    },
    salvarContratoAdmin: function (pinParams, data) {
      return gpApi('salvarDadosContratuaisRhAdmin', Object.assign({}, pinParams || {}, data || {}));
    },
    exportarCadastroAdmin: function (pinParams, operadorId) {
      return gpApi('exportarCadastroRhAdmin', Object.assign({}, pinParams || {}, operadorId ? { operadorId: operadorId } : {}));
    },
    repararPlanilhaAdmin: function (pinParams, opts) {
      return gpApi('repararRhPlanilhaAdmin', Object.assign({}, pinParams || {}, opts || {}));
    },
    salvarAvaliacaoAdmin: function (pinParams, data) {
      return gpApi('salvarAvaliacaoRhAdmin', Object.assign({}, pinParams || {}, data || {}));
    }
  };
})(typeof window !== 'undefined' ? window : globalThis);
