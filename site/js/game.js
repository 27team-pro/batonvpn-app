/* BatonVPN footer mini-game. Defines window.BatonGame = { mount(root, options) }. */
(function () {
  'use strict';

  var POSES = ['idle', 'crouch', 'jump', 'peak', 'land', 'proud'];
  var PALETTE = ['#FF6A13', '#F27A8C', '#FFB938', '#3A1934'];
  var SVGNS = 'http://www.w3.org/2000/svg';

  // jump timing (ms)
  var J_CROUCH = 70, J_TOTAL = 720, J_LAND = 90, J_AIR = J_TOTAL - J_CROUCH - J_LAND;
  var J_APEX = 0.78;          // of sprite height (0.95 would leave the 46%-tall root at the top)
  var BUFFER = 120;           // early-press buffer
  var BEAT = 380;             // hop-walk beat
  var HIT_PAUSE = 1300;
  var PROUD_MS = 450;
  var WORD_MS = 1150;
  var SPRITE_W = 512 / 640;   // sprite width / height
  var CX = 245 / 512;         // character centre in sprite

  function el(tag, cls, parent) {
    var n = document.createElement(tag);
    if (cls) n.className = cls;
    if (parent) parent.appendChild(n);
    return n;
  }

  function rand(a, b) { return a + Math.random() * (b - a); }

  function mount(root, options) {
    options = options || {};
    var base = (options.assetBase || '/img/mana').replace(/\/$/, '');
    var spriteBase = options.spriteBase || base + '/baton/';
    var artBase = options.artBase || base + '/game/';

    var mqTouch = window.matchMedia('(hover: none), (pointer: coarse)');
    var mqReduce = window.matchMedia('(prefers-reduced-motion: reduce)');

    // ---------- DOM ----------
    root.classList.add('bg-game', 'is-idle');
    var prevRole = root.getAttribute('role');
    var prevLabel = root.getAttribute('aria-label');
    root.setAttribute('role', 'group');
    root.setAttribute('aria-label', 'Мини-игра: Батон прыгает через стены');

    var sky = el('div', 'bg-sky', root);
    sky.setAttribute('aria-hidden', 'true');

    var hill = document.createElementNS(SVGNS, 'svg');
    hill.setAttribute('class', 'bg-hill');
    hill.setAttribute('aria-hidden', 'true');
    hill.setAttribute('focusable', 'false');
    hill.setAttribute('viewBox', '0 0 2000 100');
    hill.setAttribute('preserveAspectRatio', 'none');
    var hillPath = document.createElementNS(SVGNS, 'path');
    hillPath.setAttribute('d', hillD());
    hill.appendChild(hillPath);
    root.appendChild(hill);

    var clouds = [];
    var cloudDefs = [
      { x: 0.07, y: 0.07, w: 1.0, v: 0.018 },
      { x: 0.60, y: 0.17, w: 0.78, v: 0.03 },
      { x: 0.86, y: 0.03, w: 0.62, v: 0.045 }
    ];
    cloudDefs.forEach(function (d) {
      var img = el('img', 'bg-cloud', sky);
      img.src = artBase + 'cloud.webp';
      img.alt = '';
      img.draggable = false;
      clouds.push({ img: img, fx: d.x, fy: d.y, fw: d.w, v: d.v, x: 0, w: 0 });
    });

    var ground = el('div', 'bg-ground', root);
    ground.setAttribute('aria-hidden', 'true');

    var wordBox = el('div', 'bg-wordbox', root);
    wordBox.setAttribute('aria-hidden', 'true');
    var word = el('p', 'bg-word', wordBox);

    var itemsLayer = el('div', 'bg-items', root);
    itemsLayer.setAttribute('aria-hidden', 'true');

    var hero = el('div', 'bg-hero', root);
    hero.setAttribute('aria-hidden', 'true');
    var heroIn = el('div', 'bg-hero-in', hero);
    var heroPose = el('div', 'bg-hero-pose', heroIn);
    var breathe = el('div', 'bg-breathe', heroPose);
    var sprites = {};
    var preloads = [];
    POSES.forEach(function (p) {
      var src = spriteBase + p + '.webp';
      var pre = new Image();
      pre.src = src;
      preloads.push(pre);
      var img = el('img', 'bg-sprite', breathe);
      img.src = src;
      img.alt = '';
      img.draggable = false;
      img.decoding = 'async';
      sprites[p] = img;
    });
    ['wall', 'carrot'].forEach(function (n) { var i = new Image(); i.src = artBase + n + '.webp'; preloads.push(i); });

    var keyWrap = el('div', 'bg-keywrap', root);
    var btn = el('button', 'bg-key', keyWrap);
    btn.type = 'button';
    var btnLabel = el('span', '', btn);

    var live = el('div', 'bg-sr', root);
    live.setAttribute('aria-live', 'polite');
    live.setAttribute('role', 'status');

    function setLabel() {
      btnLabel.textContent = mqTouch.matches ? 'Прыжок' : 'Пробел — прыжок';
    }
    setLabel();

    // ---------- state ----------
    var W = 0, H = 0, gy = 0, sh = 0, sw = 0, hx = 0;
    var state = 'idle';          // idle | run | hit
    var items = [];
    var hillOff = 0, hillW = 0;
    var runTime = 0;
    var spawnIn = 0, sinceSpawn = 99;
    var carrots = 0;
    var jumpT = -1;              // ms since jump start, -1 = grounded
    var buffered = -1;           // timestamp of buffered press
    var proudLeft = 0, proudPending = false;
    var pose = '';
    var rafId = 0, lastT = 0;
    var visible = false, visibleEnough = false;
    var hitTimer = 0, wordTimer = 0, pressTimer = 0, liveTimer = 0;
    var lastKeyAt = 0;
    var destroyed = false;

    setPose('idle');

    function setPose(p) {
      if (p === pose) return;
      if (pose) sprites[pose].classList.remove('is-on');
      sprites[p].classList.add('is-on');
      pose = p;
    }

    function hillD() {
      // two identical periods of 1000 units; integer harmonics keep the seam smooth
      var d = '', n = 400;
      for (var i = 0; i <= n; i++) {
        var x = i * 2000 / n;
        var t = (x % 1000) / 1000 * Math.PI * 2;
        var y = 55 - 26 * Math.sin(t + 0.6) - 12 * Math.sin(2 * t + 2.1) - 5 * Math.sin(3 * t + 0.4);
        d += (i ? 'L' : 'M') + x.toFixed(1) + ' ' + y.toFixed(2);
      }
      return d;
    }

    // ---------- sizing ----------
    function measure() {
      var r = root.getBoundingClientRect();
      W = r.width; H = r.height;
      if (!W || !H) return;
      var phone = W < 640;
      gy = Math.round(H * (phone ? 0.74 : 0.8));
      sh = Math.round(H * (phone ? 0.5 : 0.66));
      sw = sh * SPRITE_W;
      root.classList.toggle('is-narrow', phone);
      hx = Math.round(W * (phone ? 0.38 : 0.5));
      root.style.setProperty('--bg-gy', gy + 'px');
      root.style.setProperty('--bg-sh', sh + 'px');
      root.style.setProperty('--bg-hx', hx + 'px');
      root.style.setProperty('--bg-keygap', Math.round(Math.max(14, H * 0.035)) + 'px');
      var vw = window.innerWidth || document.documentElement.clientWidth || W;
      var fs = Math.min(vw * 0.162, H * 0.8, W / 3.6);
      root.style.setProperty('--bg-word', Math.floor(fs) + 'px');

      // hill: two periods, each one root wide
      hillW = Math.max(W, 900);
      var hh = Math.round(H * 0.2);
      hill.style.width = (hillW * 2) + 'px';
      hill.style.height = hh + 'px';
      hill.style.top = (gy - Math.round(H * 0.035) - hh) + 'px';

      var cwBase = Math.max(130, Math.min(250, W * 0.16));
      clouds.forEach(function (c) {
        var oldW = c.w;
        c.w = cwBase * c.fw;
        c.img.style.width = c.w + 'px';
        c.top = Math.round(H * c.fy);
        if (!oldW) c.x = W * c.fx;
      });

      items.forEach(function (it) { sizeItem(it); });
      render();
    }

    function sizeItem(it) {
      if (it.type === 'wall') {
        it.h = sh * 0.26; it.w = it.h * 112 / 80;
        it.y = gy - it.h;
      } else {
        it.h = sh * 0.3; it.w = it.h * 80 / 100;
        it.y = gy - sh * 0.85 - it.h;
      }
      it.img.style.width = it.w + 'px';
      it.img.style.height = it.h + 'px';
      if (it.fx != null) it.x = it.fx * W;
    }

    // ---------- loop ----------
    function speed() {
      var frac = Math.min(0.34 + 0.03 * carrots, 0.6);
      // floor tied to sprite size, so the wall is always clearable on narrow/tall roots
      return Math.max(frac * W, (frac / 0.34) * 1.6 * sh);
    }

    function wantLoop() { return state === 'run' && visible && !document.hidden && !destroyed; }

    function startLoop() {
      if (rafId || !wantLoop()) return;
      lastT = 0;
      rafId = requestAnimationFrame(frame);
    }
    function stopLoop() {
      if (rafId) cancelAnimationFrame(rafId);
      rafId = 0;
    }

    function frame(t) {
      rafId = 0;
      if (!wantLoop()) return;
      var dt = lastT ? Math.min(t - lastT, 50) : 16;
      lastT = t;
      step(dt, t);
      render();
      if (wantLoop()) rafId = requestAnimationFrame(frame);
    }

    function spawn() {
      var type = Math.random() < 0.65 ? 'wall' : 'carrot';
      var img = el('img', 'bg-item bg-item--' + type, itemsLayer);
      img.src = artBase + type + '.webp';
      img.alt = '';
      img.draggable = false;
      var it = { type: type, img: img, x: 0, y: 0, w: 0, h: 0 };
      sizeItem(it);
      it.x = W + 4;
      items.push(it);
    }

    function jumpHeight() {
      if (jumpT < J_CROUCH || jumpT >= J_CROUCH + J_AIR) return 0;
      var p = (jumpT - J_CROUCH) / J_AIR;
      return 4 * J_APEX * sh * p * (1 - p);
    }

    function step(dt, now) {
      runTime += dt;
      var v = speed();
      var dx = v * dt / 1000;

      hillOff = (hillOff + Math.max(W, 600) * 0.05 * dt / 1000) % hillW;
      clouds.forEach(function (c) {
        c.x -= W * c.v * dt / 1000;
        if (c.x < -c.w - 10) c.x = W + rand(10, W * 0.25);
      });

      // spawning
      sinceSpawn += dt / 1000;
      spawnIn -= dt / 1000;
      if (spawnIn <= 0 && sinceSpawn >= 1.2) {
        spawn();
        sinceSpawn = 0;
        spawnIn = rand(1.6, 2.6);
      }

      // jump progress
      if (jumpT >= 0) {
        var wasAir = jumpT < J_CROUCH + J_AIR;
        jumpT += dt;
        if (wasAir && jumpT >= J_CROUCH + J_AIR) {
          // touchdown: buffered press jumps straight away
          if (buffered >= 0 && now - buffered <= BUFFER) {
            buffered = -1;
            doJump();
          } else {
            buffered = -1;
          }
        }
        if (jumpT >= J_TOTAL) {
          jumpT = -1;
          if (proudPending) { proudPending = false; proudLeft = PROUD_MS; }
        }
      } else if (proudLeft > 0) {
        proudLeft -= dt;
      }

      // move items + collide
      var jh = jumpHeight();
      var bw = sw * 0.34;
      var bl = hx - bw / 2, br = hx + bw / 2;
      var bb = gy - jh, bt = bb - sh * 0.78;
      for (var i = items.length - 1; i >= 0; i--) {
        var it = items[i];
        it.x -= dx;
        if (it.x + it.w < -10) { removeItem(i); continue; }
        var l = it.x, r = it.x + it.w, tp = it.y, bo = it.y + it.h;
        if (it.type === 'wall') {
          var mx = it.w * 0.12, my = it.h * 0.12;
          l += mx; r -= mx; tp += my; bo -= my;
        }
        if (r > bl && l < br && bo > bt && tp < bb) {
          if (it.type === 'carrot') {
            removeItem(i);
            carrots++;
            proudPending = jumpT >= 0;
            if (!proudPending) proudLeft = PROUD_MS;
            flash('Хрум!');
            announce('Морковка!');
          } else {
            hit();
            return;
          }
        }
      }
    }

    function removeItem(i) {
      var it = items[i];
      if (it.img.parentNode) it.img.parentNode.removeChild(it.img);
      items.splice(i, 1);
    }

    function render() {
      // hero
      var y = 0, rot = 0;
      if (state === 'run' && jumpT >= 0) {
        y = -jumpHeight();
        if (jumpT < J_CROUCH) setPose('crouch');
        else if (jumpT < J_CROUCH + J_AIR) {
          var p = (jumpT - J_CROUCH) / J_AIR;
          setPose(p < 0.3 ? 'jump' : 'peak');
        } else setPose('land');
      } else if (state === 'run') {
        var ph = (runTime % (BEAT * 2)) / (BEAT * 2);
        var s = Math.sin(ph * Math.PI * 2);
        y = -Math.abs(s) * sh * 0.025;
        rot = mqReduce.matches ? 0 : 2 * s;
        setPose(proudLeft > 0 ? 'proud' : 'idle');
      } else if (state === 'idle') {
        setPose('idle');
      }
      hero.style.transform = 'translate3d(0,' + y.toFixed(2) + 'px,0)';
      heroPose.style.transform = rot ? 'rotate(' + rot.toFixed(2) + 'deg)' : '';

      hill.style.transform = 'translate3d(' + (-hillOff).toFixed(2) + 'px,0,0)';
      clouds.forEach(function (c) {
        c.img.style.transform = 'translate3d(' + c.x.toFixed(2) + 'px,' + c.top + 'px,0)';
      });
      items.forEach(function (it) {
        it.img.style.transform = 'translate3d(' + it.x.toFixed(2) + 'px,' + it.y.toFixed(2) + 'px,0)';
      });
    }

    // ---------- actions ----------
    function doJump() {
      jumpT = 0;
      pressKey();
    }

    function press() {
      if (destroyed) return;
      if (state === 'hit') return;
      if (state === 'idle') {
        state = 'run';
        root.classList.remove('is-idle');
        root.classList.add('is-running');
        runTime = 0;
        spawnIn = rand(1.0, 1.6);
        sinceSpawn = 99;
        carrots = 0;
        proudLeft = 0; proudPending = false;
        doJump();
        render();
        startLoop();
        return;
      }
      // running
      var grounded = jumpT < 0 || jumpT >= J_CROUCH + J_AIR;
      if (grounded) doJump();
      else { buffered = performance.now(); pressKey(); }
    }

    function pressKey() {
      btn.classList.add('is-pressed');
      clearTimeout(pressTimer);
      pressTimer = setTimeout(function () { btn.classList.remove('is-pressed'); }, 130);
    }

    function hit() {
      state = 'hit';
      stopLoop();
      jumpT = -1; buffered = -1; proudLeft = 0; proudPending = false;
      setPose('crouch');
      hero.style.transform = 'translate3d(0,0,0)';
      heroPose.style.transform = '';
      root.classList.remove('is-running');
      root.classList.add('is-hit');
      flash('Ой…');
      announce('Стена. Попробуйте ещё раз');
      hitTimer = setTimeout(reset, HIT_PAUSE);
    }

    function reset() {
      hitTimer = 0;
      for (var i = items.length - 1; i >= 0; i--) removeItem(i);
      state = 'idle';
      carrots = 0;
      root.classList.remove('is-hit', 'is-running');
      root.classList.add('is-idle');
      setPose('idle');
      render();
    }

    function flash(text) {
      clearTimeout(wordTimer);
      word.textContent = '';
      var chars = Array.from(text.toUpperCase());
      chars.forEach(function (ch, i) {
        var s = document.createElement('span');
        s.textContent = ch;
        s.style.setProperty('--bg-c', PALETTE[i % PALETTE.length]);
        s.style.animationDelay = (i * 60) + 'ms';
        word.appendChild(s);
      });
      wordTimer = setTimeout(function () { word.textContent = ''; }, WORD_MS + chars.length * 60 + 50);
    }

    function announce(msg) {
      live.textContent = '';
      clearTimeout(liveTimer);
      liveTimer = setTimeout(function () { live.textContent = msg; }, 30);
    }

    // ---------- input ----------
    function otherFieldFocused() {
      var a = document.activeElement;
      if (!a || a === document.body || a === btn) return false;
      if (a.isContentEditable) return true;
      var tag = a.tagName;
      return tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT' || tag === 'BUTTON';
    }

    function onKey(e) {
      if (e.defaultPrevented || e.altKey || e.ctrlKey || e.metaKey) return;
      var k = e.key;
      var isJumpKey = k === ' ' || k === 'Spacebar' || k === 'ArrowUp' || e.code === 'Space';
      if (!isJumpKey) return;
      if (!visibleEnough || otherFieldFocused()) return;
      e.preventDefault();
      lastKeyAt = Date.now();
      if (e.repeat) return;
      press();
    }

    function onPointerDown(e) {
      if (e.button != null && e.button > 0) return;
      press();
    }

    function onBtnClick(e) {
      // pointer presses are already handled by pointerdown; this is the keyboard (Enter) path
      if (e.detail === 0 && Date.now() - lastKeyAt > 300) press();
    }

    function onVisibility() {
      if (document.hidden) stopLoop(); else startLoop();
    }

    var io = null;
    if ('IntersectionObserver' in window) {
      io = new IntersectionObserver(function (entries) {
        entries.forEach(function (en) {
          visible = en.isIntersecting;
          visibleEnough = en.isIntersecting && en.intersectionRatio >= 0.4;
        });
        if (visible) startLoop(); else stopLoop();
      }, { threshold: [0, 0.4, 0.6, 1] });
      io.observe(root);
    } else {
      visible = visibleEnough = true;
    }

    var ro = null;
    if ('ResizeObserver' in window) {
      ro = new ResizeObserver(function () { measure(); });
      ro.observe(root);
    }
    function onResize() { measure(); }

    function onTouchMq() { setLabel(); }
    if (mqTouch.addEventListener) mqTouch.addEventListener('change', onTouchMq);
    else if (mqTouch.addListener) mqTouch.addListener(onTouchMq);

    window.addEventListener('keydown', onKey);
    window.addEventListener('resize', onResize);
    document.addEventListener('visibilitychange', onVisibility);
    root.addEventListener('pointerdown', onPointerDown);
    btn.addEventListener('click', onBtnClick);

    measure();

    return {
      destroy: function () {
        if (destroyed) return;
        destroyed = true;
        stopLoop();
        clearTimeout(hitTimer); clearTimeout(wordTimer); clearTimeout(pressTimer); clearTimeout(liveTimer);
        window.removeEventListener('keydown', onKey);
        window.removeEventListener('resize', onResize);
        document.removeEventListener('visibilitychange', onVisibility);
        root.removeEventListener('pointerdown', onPointerDown);
        btn.removeEventListener('click', onBtnClick);
        if (mqTouch.removeEventListener) mqTouch.removeEventListener('change', onTouchMq);
        else if (mqTouch.removeListener) mqTouch.removeListener(onTouchMq);
        if (io) io.disconnect();
        if (ro) ro.disconnect();
        [sky, hill, ground, wordBox, itemsLayer, hero, keyWrap, live].forEach(function (n) {
          if (n.parentNode === root) root.removeChild(n);
        });
        root.classList.remove('bg-game', 'is-idle', 'is-running', 'is-hit', 'is-narrow');
        ['--bg-gy', '--bg-sh', '--bg-hx', '--bg-keygap', '--bg-word'].forEach(function (p) { root.style.removeProperty(p); });
        if (prevRole == null) root.removeAttribute('role'); else root.setAttribute('role', prevRole);
        if (prevLabel == null) root.removeAttribute('aria-label'); else root.setAttribute('aria-label', prevLabel);
      },
      // test hooks (no effect on the game)
      _state: function () { return { state: state, items: items.length, jumpT: jumpT, carrots: carrots, pose: pose }; }
    };
  }

  window.BatonGame = { mount: mount };
})();
