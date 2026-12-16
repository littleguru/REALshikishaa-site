/* Shikishaa · Coca-Cola vibe simulation.
   A won Coca-Cola experience plays on the patron phone: the patron vibes to a
   catchy loop, dances, and drinks a cold Coca-Cola. Nothing is charged and no
   real music is downloaded. The loop is made on the phone with WebAudio. */
(function () {
  var playing = false, ctx = null, nodes = [], timer = null, sipCount = 0, closeTimer = null;

  function esc(s) {
    return String(s == null ? '' : s).replace(/[&<>"']/g, function (c) {
      return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c];
    });
  }

  function css() {
    if (document.getElementById('cokeVibeCss')) return;
    var st = document.createElement('style');
    st.id = 'cokeVibeCss';
    st.textContent = ''
      + '#cokeVibe{position:fixed;inset:0;z-index:200;display:none;place-items:center;padding:18px;background:radial-gradient(60% 55% at 50% 25%,#7a0710 0,#2a0306 55%,#080203 100%);color:#fff;font:15px/1.45 system-ui,-apple-system,Segoe UI,Roboto,sans-serif;overflow:hidden}'
      + '#cokeVibe.on{display:grid;animation:cvIn .35s ease-out}@keyframes cvIn{from{opacity:0;transform:scale(.98)}to{opacity:1;transform:none}}'
      + '#cokeVibe .cvcard{width:min(430px,94vw);max-height:94vh;overflow:auto;background:linear-gradient(180deg,#c8102e,#8f0a1f 55%,#5a0612);border:1px solid #ff7b88;border-radius:24px;padding:20px 18px;text-align:center;box-shadow:0 24px 80px -24px #000}'
      + '#cokeVibe .brand{font:900 13px system-ui;letter-spacing:2px;color:#ffe3e6;text-transform:uppercase}'
      + '#cokeVibe h2{margin:6px 0 2px;font:900 clamp(25px,8vw,38px)/1 Impact,"Arial Black",sans-serif;text-transform:uppercase;letter-spacing:.5px}'
      + '#cokeVibe .sub{color:#ffe3e6;font-size:13px;margin:0 0 12px}'
      + '.cvstage{position:relative;height:235px;border-radius:18px;background:radial-gradient(60% 70% at 50% 40%,#ff4353 0,#a30b21 62%,#5a0612 100%);overflow:hidden;display:grid;place-items:center}'
      + '.cvstage .ring{position:absolute;width:190px;height:190px;border-radius:50%;border:2px dashed rgba(255,255,255,.35);animation:cvSpin 9s linear infinite}'
      + '@keyframes cvSpin{to{transform:rotate(360deg)}}'
      + '.cvstage .bubbles{position:absolute;inset:0;pointer-events:none}'
      + '.cvstage .bubbles i{position:absolute;bottom:-12px;width:8px;height:8px;border-radius:50%;background:rgba(255,255,255,.55);animation:cvBubble 2.6s linear infinite}'
      + '@keyframes cvBubble{to{transform:translateY(-270px);opacity:0}}'
      + '.cvdancer{position:relative;z-index:2;font-size:96px;line-height:1;transform-origin:50% 90%;animation:cvDance .52s ease-in-out infinite alternate;filter:drop-shadow(0 12px 18px rgba(0,0,0,.35))}'
      + '.cvdancer small{display:block;font:900 12px system-ui;letter-spacing:1.5px;color:#ffe3e6;margin-top:4px}'
      + '@keyframes cvDance{from{transform:rotate(-9deg) translateY(2px)}to{transform:rotate(9deg) translateY(-8px)}}'
      + '.cvcan{position:absolute;right:18px;bottom:14px;z-index:3;width:58px;height:92px;border-radius:8px 8px 10px 10px;background:linear-gradient(90deg,#b3071d,#e11b31 45%,#8f0616);border:2px solid #ffd5da;box-shadow:inset 0 8px 0 #c9ccd2,0 8px 18px rgba(0,0,0,.35);transform-origin:70% 90%;animation:cvCan 2.4s ease-in-out infinite}'
      + '.cvcan:before{content:"Coca-Cola";position:absolute;left:50%;top:50%;transform:translate(-50%,-50%) rotate(-90deg);white-space:nowrap;font:900 12px Georgia,serif;font-style:italic;letter-spacing:.3px}'
      + '.cvcan.drink{animation:cvDrink 1.1s ease-in-out}'
      + '@keyframes cvCan{50%{transform:rotate(-5deg) translateY(-3px)}}'
      + '@keyframes cvDrink{50%{transform:rotate(-38deg) translate(-10px,-18px) scale(1.03)}}'
      + '.cvsip{min-height:22px;font-weight:800;color:#ffd400;margin:10px 0 2px;font-size:13px}'
      + '.cvbtns{display:flex;gap:8px;margin-top:12px}'
      + '.cvbtns button{flex:1;border:1px solid rgba(255,255,255,.4);background:rgba(0,0,0,.25);color:#fff;padding:12px;border-radius:12px;font:800 14px system-ui;cursor:pointer}'
      + '.cvbtns button.pri{background:#fff;color:#9c0a1e;border-color:#fff}'
      + '.cvfoot{font-size:11px;color:#ffd5da;margin:10px 0 0}'
      + '#cokeVibe .x{position:absolute;top:12px;right:14px;background:rgba(0,0,0,.28);border:1px solid rgba(255,255,255,.4);color:#fff;border-radius:99px;padding:7px 12px;font:800 12px system-ui;cursor:pointer}';
    document.head.appendChild(st);
  }

  function ensureBox() {
    css();
    var b = document.getElementById('cokeVibe');
    if (b) return b;
    b = document.createElement('div');
    b.id = 'cokeVibe';
    b.setAttribute('role', 'dialog');
    b.setAttribute('aria-modal', 'true');
    b.setAttribute('aria-label', 'Coca-Cola vibe simulation');
    document.body.appendChild(b);
    return b;
  }

  /* A short catchy loop: four bars of bright synth chords with a simple hook. */
  function startMusic() {
    try {
      var AC = window.AudioContext || window.webkitAudioContext;
      if (!AC) return;
      ctx = ctx || new AC();
      if (ctx.state === 'suspended') ctx.resume();
      var master = ctx.createGain(); master.gain.value = 0.16; master.connect(ctx.destination);
      nodes.push(master);
      var bpm = 112, beat = 60 / bpm, bar = beat * 4, t0 = ctx.currentTime + 0.05;
      var chords = [[261.63, 329.63, 392.00], [220.00, 261.63, 329.63], [246.94, 293.66, 369.99], [196.00, 246.94, 293.66]];
      var hook = [523.25, 659.25, 783.99, 659.25, 587.33, 783.99, 880.00, 783.99];
      var sched = function (start, bars) {
        for (var b = 0; b < bars; b++) {
          var bt = start + b * bar;
          var ch = chords[b % chords.length];
          for (var c = 0; c < ch.length; c++) {
            var o = ctx.createOscillator(), g = ctx.createGain();
            o.type = c === 0 ? 'triangle' : 'sine'; o.frequency.value = ch[c];
            g.gain.setValueAtTime(0.0001, bt);
            g.gain.exponentialRampToValueAtTime(0.10, bt + 0.04);
            g.gain.exponentialRampToValueAtTime(0.0001, bt + bar * 0.92);
            o.connect(g); g.connect(master); o.start(bt); o.stop(bt + bar);
          }
          for (var k = 0; k < 8; k++) {
            var n = hook[(b * 8 + k) % hook.length];
            var oo = ctx.createOscillator(), gg = ctx.createGain();
            oo.type = 'square'; oo.frequency.value = n;
            var kt = bt + k * (beat / 2);
            gg.gain.setValueAtTime(0.0001, kt);
            gg.gain.exponentialRampToValueAtTime(0.045, kt + 0.015);
            gg.gain.exponentialRampToValueAtTime(0.0001, kt + beat * 0.42);
            oo.connect(gg); gg.connect(master); oo.start(kt); oo.stop(kt + beat * 0.45);
          }
          for (var d = 0; d < 4; d++) {
            var kick = ctx.createOscillator(), kg = ctx.createGain();
            var kt2 = bt + d * beat;
            kick.frequency.setValueAtTime(120, kt2);
            kick.frequency.exponentialRampToValueAtTime(48, kt2 + 0.12);
            kg.gain.setValueAtTime(0.28, kt2);
            kg.gain.exponentialRampToValueAtTime(0.0001, kt2 + 0.18);
            kick.connect(kg); kg.connect(master); kick.start(kt2); kick.stop(kt2 + 0.2);
          }
        }
      };
      sched(t0, 2);
      var loop = function () {
        if (!playing || !ctx) return;
        var next = ctx.currentTime + 0.08;
        sched(next, 1);
        timer = setTimeout(loop, bar * 1000);
      };
      timer = setTimeout(loop, bar * 2000 - 120);
    } catch (e) {}
  }

  function stopMusic() {
    clearTimeout(timer); timer = null;
    nodes.forEach(function (g) { try { g.disconnect(); } catch (e) {} });
    nodes = [];
    try { if (ctx && ctx.state === 'running') ctx.suspend(); } catch (e) {}
  }

  function paint(box, prize) {
    var bubbles = '';
    for (var i = 0; i < 14; i++) {
      bubbles += '<i style="left:' + (6 + i * 6.4) + '%;animation-delay:' + (i * 0.18).toFixed(2) + 's;animation-duration:' + (2.2 + (i % 4) * 0.35).toFixed(2) + 's"></i>';
    }
    box.innerHTML = '<div class="cvcard" style="position:relative">'
      + '<button class="x" type="button" data-cv="close">× Close</button>'
      + '<div class="brand">Coca-Cola · Shikishaa prize</div>'
      + '<h2>You won the vibe</h2>'
      + '<p class="sub">' + esc(prize || 'Vibe to a catchy song and drink a cold Coca-Cola.') + '</p>'
      + '<div class="cvstage"><span class="ring"></span><div class="bubbles">' + bubbles + '</div>'
      + '<div class="cvdancer" id="cvDancer">🕺<small>FEEL THE BEAT</small></div>'
      + '<div class="cvcan" id="cvCan" aria-label="Cold Coca-Cola can"></div></div>'
      + '<p class="cvsip" id="cvSip">Tap start. Let the song play. Sip when you are ready.</p>'
      + '<div class="cvbtns"><button type="button" class="pri" data-cv="sip">🥤 Take a sip</button><button type="button" data-cv="beat">🔊 Play the catchy song</button></div>'
      + '<p class="cvfoot">Simulation only. You are not charged. The song is made on your phone and is not a recording.</p>'
      + '</div>';
  }

  function sip(box) {
    var can = box.querySelector('#cvCan'), msg = box.querySelector('#cvSip');
    if (!can) return;
    sipCount++;
    can.classList.remove('drink'); void can.offsetWidth; can.classList.add('drink');
    var lines = ['Fizz. Cold. Refreshing. 🥤', 'That first sip hits. Vibes rising.', 'Cold Coca-Cola + a catchy song = the night.', 'One more sip, then back to the floor.'];
    if (msg) msg.textContent = lines[(sipCount - 1) % lines.length];
    try {
      if (navigator.vibrate) navigator.vibrate(30);
    } catch (e) {}
  }

  function play(opts) {
    opts = opts || {};
    var box = ensureBox();
    if (playing) { box.classList.add('on'); return; }
    playing = true; sipCount = 0;
    paint(box, opts.prize);
    box.classList.add('on');
    startMusic();
    if (box._cvHandler) box.removeEventListener('click', box._cvHandler);
    box._cvHandler = function (e) {
      var b = e.target.closest('[data-cv]');
      if (!b) return;
      var a = b.dataset.cv;
      if (a === 'close') stop();
      else if (a === 'sip') sip(box);
      else if (a === 'beat') {
        if (!ctx) startMusic(); else if (ctx.state === 'suspended') ctx.resume();
        var msg = box.querySelector('#cvSip'); if (msg) msg.textContent = '🎵 Catchy song playing. Dance a little.';
      }
    };
    box.addEventListener('click', box._cvHandler);
    if (opts.autoSip) {
      clearTimeout(closeTimer);
      closeTimer = setTimeout(function () {
        if (playing) sip(box);
      }, 2600);
    }
    try {
      if (opts.code) SHK.rpc('shk_experience_signal', {
        p_code: opts.code, p_device: SHK.DEV, p_signal: 'coke_vibe', p_value: 1, p_meta: { kind: 'simulation' }
      }).catch(function () {});
    } catch (e) {}
  }

  function stop() {
    playing = false; clearTimeout(closeTimer);
    stopMusic();
    var box = document.getElementById('cokeVibe');
    if (box) box.classList.remove('on');
  }

  window.CokeVibe = { play: play, stop: stop };
})();
