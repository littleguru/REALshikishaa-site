/* Shikishaa shared helpers: one Supabase RPC call shape, one device id,
   one countdown formatter. Used by the room, the wall, the dashboard and the
   Experiences console so all four speak to the database the same way. */
(function () {
  var U = 'https://eygqsukulturxmbjhaxq.supabase.co';
  var K = 'sb_publishable_B6kaVm52eA4F7p8Nsu-tmw_K9cXrZVP';

  function lsGet(k) { try { return localStorage.getItem(k); } catch (e) { return null; } }
  function lsSet(k, v) { try { localStorage.setItem(k, v); } catch (e) {} }

  var DEV = (function () {
    var d = lsGet('tt_dev');
    if (!d || !/^[A-Za-z0-9_-]{8,64}$/.test(d)) {
      d = 'd' + Date.now().toString(36) + Math.random().toString(36).slice(2, 12);
      lsSet('tt_dev', d);
    }
    return d;
  })();

  var SHK = {
    url: U,
    key: K,
    DEV: DEV,
    token: '',
    lsGet: lsGet,
    lsSet: lsSet,
    async rpc(name, args, ms) {
      var c = typeof AbortController !== 'undefined' ? new AbortController() : null;
      var t = c ? setTimeout(function () { c.abort(); }, ms || 9000) : null;
      try {
        var r = await fetch(U + '/rest/v1/rpc/' + name, {
          method: 'POST',
          headers: {
            'Content-Type': 'application/json',
            apikey: K,
            Authorization: 'Bearer ' + (SHK.token || K)
          },
          body: JSON.stringify(args || {}),
          signal: c ? c.signal : undefined
        });
        var txt = await r.text();
        var d = null;
        try { d = txt ? JSON.parse(txt) : null; } catch (e) {}
        if (!r.ok) {
          var err = new Error((d && (d.message || d.hint)) || ('HTTP ' + r.status));
          err.status = r.status;
          err.code = d && d.code;
          throw err;
        }
        return d;
      } finally { if (t) clearTimeout(t); }
    },
    esc: function (s) {
      return String(s == null ? '' : s).replace(/[&<>"']/g, function (c) {
        return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c];
      });
    },
    kes: function (n) { return 'KSh ' + Math.round(Number(n) || 0).toLocaleString(); },
    left: function (sec) {
      sec = Math.max(0, Math.round(Number(sec) || 0));
      var m = Math.floor(sec / 60), s = sec % 60;
      return m + ':' + (s < 10 ? '0' : '') + s;
    },
    leftLong: function (sec) {
      sec = Math.max(0, Math.round(Number(sec) || 0));
      var h = Math.floor(sec / 3600), m = Math.floor((sec % 3600) / 60), s = sec % 60;
      if (h) return h + 'h ' + m + 'm';
      return m + 'm ' + (s < 10 ? '0' : '') + s + 's';
    }
  };
  window.SHK = SHK;
})();
