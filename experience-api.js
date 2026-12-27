/* Shikishaa Experience API (browser side).
   One client for the public Experience, Campaign, Sponsor and Digital Room RPCs.
   It builds on the night: an experience holds the room, a campaign attaches to it,
   a sponsor adds a prize to it, and every patron action can add a draw entry.
   No account is needed. The anonymous device id from tonight.js is the key.
   When the SQL in sql/2026-12-15_experience_api.sql has not been applied yet,
   reads and writes fall back to this phone and return local:true. */
(function () {
  var LS = {
    get: function (k) { try { return JSON.parse(localStorage.getItem(k) || 'null'); } catch (e) { return null; } },
    set: function (k, v) { try { localStorage.setItem(k, JSON.stringify(v)); } catch (e) {} }
  };
  function dev() { return (window.SHK && SHK.DEV) || 'local-device'; }
  function esc(s) {
    return String(s == null ? '' : s).replace(/[&<>"']/g, function (c) {
      return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c];
    });
  }
  function missing(e) {
    return !!e && (e.code === 'PGRST202' || e.status === 404 ||
      /could not find the function|schema cache|function .* does not exist/i.test(String(e.message || '')));
  }
  /* Old prize text may still say Coca-Cola in the database. Always show Street Colaa. */
  function brand(s) { return String(s == null ? '' : s).replace(/coca[\s-]?cola/gi, 'Street Colaa'); }
  function brandFields(o) {
    if (!o || typeof o !== 'object') return o;
    var c = Object.assign({}, o);
    ['sponsor', 'title', 'prize', 'terms', 'brief', 'experience'].forEach(function (k) {
      if (typeof c[k] === 'string') c[k] = brand(c[k]);
    });
    return c;
  }

  var FALLBACK_THEMES = [
    { theme: 'traphouse', label: 'Trap House Culture', blurb: 'The room Shikishaa was built in: drill, trap and dancehall, heavy low end, dark lights.', audience: '18–28 · Nairobi club crowd', energy: 92, palette: '#b026ff,#39ff14' },
    { theme: 'gengetone', label: 'Gengetone Ground Zero', blurb: 'Fast, loud and local. New acts, new slang, the floor moving as one.', audience: '18–26 · campus and estate crowd', energy: 88, palette: '#ff2e93,#ffd400' },
    { theme: 'drill', label: 'Drill & Dark', blurb: 'Slow menace, sparse beats, a room that listens before it moves.', audience: '18–27 · late-night crowd', energy: 74, palette: '#00e5ff,#1c2742' },
    { theme: 'afrohouse', label: 'Afro House Sunrise', blurb: 'Long builds and vocal drops for a room that came to dance until morning.', audience: '23–35 · after-hours crowd', energy: 71, palette: '#39ff14,#00e5ff' },
    { theme: 'bongo', label: 'Bongo Flava Room', blurb: 'Melody first. Tanzanian and Kenyan crossover, singalongs and dedications.', audience: '20–32 · mixed crowd', energy: 66, palette: '#ffd400,#ff2e93' },
    { theme: 'rnb', label: 'Slow Jams & R&B', blurb: 'Low lights, full tables, dedications doing the work.', audience: '24–38 · date-night and tables', energy: 48, palette: '#b026ff,#ff2e93' },
    { theme: 'diaspora', label: 'Diaspora Link-Up', blurb: 'The same night in two cities, streamed and tipped from abroad.', audience: 'All ages · diaspora rooms', energy: 61, palette: '#00e5ff,#b026ff' }
  ];
  function labelOf(id) {
    var t = FALLBACK_THEMES.filter(function (x) { return x.theme === id; })[0];
    return t ? t.label : String(id || 'Trap House Culture');
  }
  function paletteOf(id) {
    var t = FALLBACK_THEMES.filter(function (x) { return x.theme === id; })[0];
    return t ? t.palette : '#b026ff,#39ff14';
  }
  function sampleExp() {
    return {
      id: 'sample-exp', title: 'Trap House Launch Night', theme: 'traphouse', theme_label: 'Trap House Culture',
      blurb: 'The room picks the set.', palette: '#b026ff,#39ff14',       venue: 'The Trap House',
      business: 'The Trap House', sponsor: '',
      brief: 'Vote for the next track and join the night from anywhere.', status: 'live', code: 'LAUNCH',
      kind: 'promoter', is_sample: false, people: 0, campaigns: 0, local: true
    };
  }
  function localExps() {
    var all = LS.get('tt_exps') || [];
    if (!Array.isArray(all)) all = [];
    return all.map(function (x) {
      var theme = x.theme || (x.cultures && x.cultures[0]) || 'traphouse';
      return {
        id: x.id, title: x.title || x.name || 'Experience', theme: theme,
        theme_label: x.theme_label || labelOf(theme), palette: x.palette || paletteOf(theme),
        venue: x.venue || '', business: x.business || '', sponsor: x.sponsor || '',
        brief: x.brief || x.about || '', status: x.status || 'live', code: x.code || '',
        kind: x.kind || 'promoter', is_sample: false, people: x.people || 0,
        campaigns: x.campaigns || 0, starts_at: x.starts_at || x.when || null,
        ends_at: x.ends_at || null, local: true
      };
    });
  }
  function saveLocalExps(list) { LS.set('tt_exps', list); }
  function localEntries() { return LS.get('tt_sponsor_entries') || {}; }
  function localSponsors() {
    var all = LS.get('tt_sponsors') || [];
    var list = (Array.isArray(all) ? all : []).filter(function (s) { return s && !s.is_sample && !/\(example\)/i.test(String(s.sponsor || '')); });
    var en = localEntries();
    return list.map(function (s) {
      var refs = en[s.id] || [];
      return brandFields(Object.assign({}, s, { won: !!s.won, my_entries: refs.length, entries: (s.entries || 0) + refs.length }));
    });
  }

  async function call(name, args, fallback) {
    try {
      if (!window.SHK || typeof SHK.rpc !== 'function') throw new Error('rpc missing');
      return await SHK.rpc(name, args);
    } catch (e) {
      if (!missing(e)) throw e;
      API.localMode = true;
      if (fallback) return fallback();
      throw e;
    }
  }

  var API = {
    localMode: false,
    themes: function () {
      return call('shk_experience_themes_list', {}, function () { return FALLBACK_THEMES; })
        .then(function (d) { return Array.isArray(d) && d.length ? d : FALLBACK_THEMES; });
    },
    listLive: function () {
      return call('shk_experiences_live', {}, function () {
        return localExps().filter(function (x) { return x.status === 'live'; }).concat(sampleExp());
      }).then(function (d) { return (Array.isArray(d) && d.length ? d : [sampleExp()]).map(brandFields); });
    },
    create: function (data) {
      data = data || {};
      var theme = data.theme || 'traphouse';
      return call('shk_experience_create', {
        p_title: data.title, p_theme: theme, p_business: data.business || '',
        p_brief: data.brief || '', p_audience: data.audience || '',
        p_venue: data.venue || 'trap-house', p_sponsor: data.sponsor || '',
        p_budget: Number(data.budget) || 0,
        p_starts: data.starts || null, p_ends: data.ends || null,
        p_status: data.status || 'live', p_device: dev(), p_kind: data.kind || 'promoter'
      }, function () {
        var title = String(data.title || '').trim();
        if (title.length < 3) return { ok: false, why: 'title_too_short' };
        var list = localExps();
        var id = 'xp' + Date.now().toString(36) + Math.random().toString(36).slice(2, 5);
        var code = ('XP' + Math.random().toString(36).slice(2, 7)).toUpperCase();
        var row = {
          id: id, title: title, theme: theme, theme_label: labelOf(theme), palette: paletteOf(theme),
          venue: data.venue || 'The Trap House', business: data.business || '', sponsor: data.sponsor || '',
          brief: data.brief || '', status: data.status || 'live', code: code, kind: data.kind || 'promoter',
          is_sample: false, people: 0, campaigns: 0, starts_at: data.starts || new Date().toISOString(),
          ends_at: data.ends || null, local: true
        };
        list.unshift(row); saveLocalExps(list.slice(0, 40));
        return { ok: true, id: id, code: code, status: row.status, local: true };
      });
    },
    mine: function () {
      return call('shk_my_experiences', { p_device: dev() }, function () { return localExps(); })
        .then(function (d) { return Array.isArray(d) ? d : []; });
    },
    status: function (id, status) {
      return call('shk_experience_status', { p_id: id, p_device: dev(), p_status: status }, function () {
        var list = localExps(), hit = list.filter(function (x) { return x.id === id; })[0];
        if (!hit) return { ok: false, why: 'not_owner' };
        hit.status = status; saveLocalExps(list);
        return { ok: true, status: status, local: true };
      });
    },
    join: function (code, channel) {
      return call('shk_experience_join', {
        p_code: String(code || '').trim().toUpperCase(), p_device: dev(), p_channel: channel || 'in_app'
      }, function () {
        var key = String(code || '').trim().toUpperCase();
        var joined = LS.get('tt_xp_joined') || {};
        joined[key] = true; LS.set('tt_xp_joined', joined);
        return { ok: true, code: key, local: true, title: labelOf('traphouse') };
      });
    },
    signal: function (code, signal, value, meta) {
      return call('shk_experience_signal', {
        p_code: code, p_device: dev(), p_signal: signal, p_value: value || 1, p_meta: meta || {}
      }, function () { return { ok: true, local: true }; });
    },
    stats: function (id) {
      return call('shk_experience_stats', { p_id: id }, function () {
        var hit = localExps().filter(function (x) { return x.id === id; })[0] || {};
        return {
          ok: true, people: hit.people || 0, signals: 0, energy: 0, participation_rate: 0,
          by_signal: {}, by_hour: {}, peak_hour: '', campaigns: [], local: true
        };
      });
    },
    network: function () {
      return call('shk_experience_network', {}, function () {
        var ex = localExps();
        return { experiences: ex.length + 1, live_now: ex.filter(function (x) { return x.status === 'live'; }).length + 1,
          people: 0, signals: 0, repeat_people: 0, by_theme: {}, by_hour: {} };
      });
    },
    campaign: function (data) {
      data = data || {};
      return call('shk_campaign_create', {
        p_experience: data.experience, p_name: data.name, p_objective: data.objective || 'participation',
        p_kpi: data.kpi || 'entries', p_target: Number(data.target) || 0,
        p_budget: Number(data.budget) || 0, p_device: dev()
      }, function () {
        if (!data.experience) return { ok: false, why: 'no_experience' };
        var list = LS.get('tt_campaigns') || [];
        if (!Array.isArray(list)) list = [];
        var id = 'cmp' + Date.now().toString(36);
        list.unshift({
          id: id, experience_id: data.experience, experience: data.experienceTitle || '',
          name: data.name, objective: data.objective || 'participation', kpi: data.kpi || 'entries',
          target: Number(data.target) || 0, budget: Number(data.budget) || 0, status: 'live',
          local: true, created_at: new Date().toISOString()
        });
        LS.set('tt_campaigns', list.slice(0, 50));
        return { ok: true, campaign: id, status: 'live', local: true };
      });
    },
    campaigns: function () {
      return call('shk_my_campaigns', { p_device: dev() }, function () {
        var list = LS.get('tt_campaigns') || [];
        return Array.isArray(list) ? list : [];
      }).then(function (d) { return Array.isArray(d) ? d : []; });
    },
    sponsored: function () {
      return call('shk_sponsored_list', { p_device: dev() }, function () { return localSponsors(); })
        .then(function (d) {
          return (Array.isArray(d) ? d : localSponsors()).map(function (x) {
            var y = brandFields(x || {});
            y.won = !!(x && x.won);
            return y;
          });
        });
    },
    myWin: function (sponsoredId) {
      return call('shk_sponsored_my_win', { p_sponsored: sponsoredId, p_device: dev() }, function () {
        return { ok: true, won: false, local: true };
      }).then(function (d) { return d && d.won ? d : { ok: true, won: false }; });
    },
    enterSponsor: function (id, action, ref) {
      ref = String(ref || '').slice(0, 80);
      return call('shk_sponsor_enter', {
        p_sponsored: id, p_device: dev(), p_action: action, p_ref: ref
      }, function () {
        var en = localEntries(), refs = en[id] || [];
        var entered = refs.indexOf(action + ':' + ref) < 0;
        if (entered) { refs.push(action + ':' + ref); en[id] = refs; LS.set('tt_sponsor_entries', en); }
        return { ok: true, entered: entered, entries: refs.length, local: true };
      });
    },
    roomState: function () {
      return call('shk_digital_room_state', {}, function () {
        return { ok: true, open: true, stream_url: '', abroad: 0, countries: {}, guests: [], local: true };
      });
    },
    roomJoin: function (name, country) {
      return call('shk_digital_join', { p_device: dev(), p_name: name || 'Guest', p_country: country || '' }, function () {
        LS.set('tt_digital_guest', { name: name || 'Guest', country: country || '' });
        var saved = LS.get('tt_digital_guest') || {};
        return { ok: true, joined: true, local: true, name: saved.name, country: saved.country, open: true,
          stream_url: '', abroad: 1, countries: saved.country ? { [saved.country]: 1 } : {},
          guests: [{ name: saved.name, country: saved.country, joined_at: new Date().toISOString() }] };
      });
    },
    roomLeave: function () {
      try { localStorage.removeItem('tt_digital_guest'); } catch (e) {}
      return call('shk_digital_leave', { p_device: dev() }, function () { return { ok: true, local: true }; });
    }
  };
  window.ShkExperienceAPI = API;
})();
