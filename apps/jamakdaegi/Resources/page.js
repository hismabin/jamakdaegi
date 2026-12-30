// 자막대기 안에서 연 웹페이지에 넣는다. 페이지가 미리 받아 둔 소리와 자막을 앱에 건네고,
// 앱이 옮긴 자막을 영상에 심는다. 자막이 준비되지 않은 곳에서는 영상을 세워 둔다.
(function () {
  if (window.__jm) return;
  const say = (o) => { try { webkit.messageHandlers.jm.postMessage(o); } catch (e) {} };
  const key = () => new URLSearchParams(location.search).get('v') || location.href.split('#')[0];
  let main = null, wants = false, held = false, track = null, look = null, sent = '', all = [];

  // 1. 미리 받아 둔 소리
  const b64 = (buf) => {
    const a = ArrayBuffer.isView(buf) ? new Uint8Array(buf.buffer, buf.byteOffset, buf.byteLength) : new Uint8Array(buf);
    let s = '';
    for (let i = 0; i < a.length; i += 32768) s += String.fromCharCode.apply(null, a.subarray(i, i + 32768));
    return btoa(s);
  };
  let ids = 0;
  const hasSound = (m) => /^audio\/mp4|mp4a/i.test(m);
  const cannotRead = (m) => /webm|opus|ec-3|ac-3/i.test(m); // 아이폰이 따로 풀 수 없는 소리는 다른 형식으로 받게 한다
  for (const C of [window.MediaSource, window.ManagedMediaSource]) {
    if (!C) continue;
    const ok = C.isTypeSupported;
    C.isTypeSupported = function (m) { return !cannotRead(m || '') && ok.call(C, m); };
    const add = C.prototype.addSourceBuffer;
    C.prototype.addSourceBuffer = function (m) {
      const sb = add.call(this, m);
      if (!hasSound(m)) return sb;
      const id = ++ids, append = sb.appendBuffer.bind(sb), abort = sb.abort.bind(sb);
      sb.appendBuffer = function (d) {
        append(d);
        say({ k: 'sound', key: key(), id, offset: sb.timestampOffset || 0, data: b64(d) });
      };
      sb.abort = function () { abort(); say({ k: 'cut', key: key(), id }); };
      return sb;
    };
  }
  // 이 재생 방식은 소리를 엿볼 수 없다. 못 한다고 답하면 사이트가 위의 방식으로 바꿔 튼다.
  if (window.ManagedMediaSource || window.MediaSource) {
    const can = HTMLMediaElement.prototype.canPlayType;
    HTMLMediaElement.prototype.canPlayType = function (t) { return /mpegurl/i.test(t || '') ? '' : can.call(this, t); };
  }

  // 2. 유튜브가 스스로 받는 자막
  const caption = (url, text) => {
    const q = new URLSearchParams((String(url).split('?')[1] || ''));
    if (!text || q.get('tlang')) return;
    say({ k: 'caption', key: q.get('v') || key(), lang: q.get('lang') || '', auto: q.get('kind') === 'asr', text });
  };
  const isCaption = (u) => String(u).includes('timedtext');
  const get = window.fetch;
  window.fetch = function (u) {
    const p = get.apply(this, arguments), url = (u && u.url) || String(u);
    if (isCaption(url)) p.then((r) => r.clone().text()).then((t) => caption(url, t)).catch(() => {});
    return p;
  };
  const open = XMLHttpRequest.prototype.open;
  XMLHttpRequest.prototype.open = function (m, u) {
    if (isCaption(u)) this.addEventListener('load', () => {
      let t = ''; try { t = typeof this.response === 'string' ? this.response : JSON.stringify(this.response); } catch (e) {}
      caption(u, t);
    });
    return open.apply(this, arguments);
  };
  let asked = '';
  const askYouTube = (lang) => {
    const p = document.querySelector('#movie_player');
    if (!p || !p.getPlayerResponse || asked === key() + lang) return;
    let r; try { r = p.getPlayerResponse(); } catch (e) {}
    if (!r || !r.videoDetails || r.videoDetails.videoId !== key()) return;
    asked = key() + lang;
    const all = (((r.captions || {}).playerCaptionsTracklistRenderer || {}).captionTracks || []).filter((t) => t.languageCode.split('-')[0] === lang);
    const best = all.find((t) => t.kind !== 'asr') || all[0];
    say({ k: 'tracks', key: key(), found: !!best });
    if (!best) return;
    try { p.loadModule('captions'); p.setOption('captions', 'track', { languageCode: best.languageCode, kind: best.kind || '' }); } catch (e) {}
  };

  // 3. 재생을 따라가며 세우고 푼다
  const isAd = () => !!document.querySelector('#movie_player.ad-showing, #movie_player.ad-interrupting');
  const report = () => {
    const v = main; if (!v) return;
    let ahead = v.currentTime;
    for (let i = 0; i < v.buffered.length; i++)
      if (v.buffered.start(i) <= v.currentTime + 0.3 && v.buffered.end(i) > ahead) ahead = v.buffered.end(i);
    say({ k: 'time', key: key(), t: v.currentTime, ahead, length: isFinite(v.duration) ? v.duration : 0, wants, held, ad: isAd(), live: v.duration === Infinity });
  };
  const pick = () => {
    const videos = [...document.querySelectorAll('video')].filter((v) => v.readyState > 0 || v.currentSrc);
    const area = (v) => { const r = v.getBoundingClientRect(); return r.width * r.height; };
    const v = videos.sort((a, b) => area(b) - area(a))[0];
    if (!v) return;
    if (v !== main) {
      main = v; track = null; wants = !v.paused; held = false; plant(all);
      v.addEventListener('play', () => { wants = true; if (held) v.pause(); report(); });
      v.addEventListener('pause', () => { if (!held && !v.ended) wants = false; report(); });
      for (const e of ['seeking', 'seeked', 'timeupdate', 'loadedmetadata']) v.addEventListener(e, () => { if (v === main) report(); });
      v.addEventListener('encrypted', () => say({ k: 'locked', key: key() }));
    }
    const src = v.currentSrc || '';
    if (/^https?:/.test(src) && !/m3u8/i.test(src) && sent !== src && !isAd()) { sent = src; say({ k: 'file', key: key(), url: src }); }
    if (/m3u8/i.test(src) && sent !== src) { sent = src; say({ k: 'closed', key: key() }); }
  };
  let lang = '';
  setInterval(() => { pick(); report(); if (track && track.mode !== 'showing') track.mode = 'showing'; if (lang && !isAd()) askYouTube(lang); }, 200);

  const paint = () => {
    if (!look) return;
    let s = document.getElementById('jm-style');
    if (!s) { s = document.createElement('style'); s.id = 'jm-style'; (document.head || document.documentElement).appendChild(s); }
    const w = main ? main.getBoundingClientRect().width : innerWidth;
    s.textContent = 'video::cue{font-size:' + (w * look.font).toFixed(1) + 'px;line-height:1.3;color:#fff;background:#000;font-weight:700}' +
      '.caption-window,.ytp-caption-window-container{display:none!important}';
  };
  addEventListener('resize', paint);
  // 자막이 영상보다 먼저 올 수도 있고, 페이지가 영상을 갈아 끼울 수도 있다. 그래서 받은 자막을 모두 갖고 있는다.
  function plant(list) {
    if (!main) return;
    if (!track) { track = main.addTextTrack('captions', '자막대기', 'ko'); track.mode = 'showing'; list = all; }
    for (const c of list) {
      const q = new VTTCue(c.s, c.e, c.t);
      q.align = 'center'; q.size = Math.round(look ? look.width * 100 : 90);
      track.addCue(q);
    }
    paint();
  }
  window.__jm = {
    hold(on) {
      if (!main || held === on) return;
      held = on;
      if (on) { if (!main.paused) { wants = true; main.pause(); } } else if (wants && main.paused) main.play().catch(() => {});
      report();
    },
    cues(list, fresh) {
      if (fresh) { all = []; if (track) for (const c of [...(track.cues || [])]) track.removeCue(c); }
      all = all.concat(list);
      plant(list);
    },
    look(o) { look = o; if (track) for (const c of track.cues || []) c.size = Math.round(o.width * 100); paint(); },
    lang(l) { lang = l; asked = ''; },
    small() { if (main && main.webkitSetPresentationMode) main.webkitSetPresentationMode(main.webkitPresentationMode === 'picture-in-picture' ? 'inline' : 'picture-in-picture'); },
    now() { return main ? main.currentTime : -1; },
  };
  say({ k: 'hello', key: key() });
})();
