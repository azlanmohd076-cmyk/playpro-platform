/* ============================================================
   PlayPro Shared Dashboard Components v1.0
   Used by: coach, club, parent, player command centers
   ============================================================ */

'use strict';

/* ── MOCK DATA LAYER ────────────────────────────────────────── */
/* In production, replace these with Supabase RPC calls:
   supabase.rpc('function_name', { param: value })
   supabase.from('table').select('*').eq('col', val)
*/

const PP = {

  /* ── Data Store ─────────────────────────────────────────── */
  /* Supabase is the only source of production player, club and activity data. */
  data: {
    user: null,
    players: [],
    club: null,
    recent_events: [],
    upcoming_sessions: [],
    passport_history: [],
    dna_history: [],
    attr_history: {},
    _ready: false
  },

  /* ── Navigation ─────────────────────────────────────────── */
  currentPage: null,

  initNav(tabs, pages, defaultPage) {
    tabs.forEach(t => {
      t.addEventListener('click', () => {
        const page = t.dataset.page;
        tabs.forEach(x => x.classList.remove('active'));
        t.classList.add('active');
        pages.forEach(p => p.classList.toggle('active', p.id === 'page-' + page));
        PP.currentPage = page;
      });
    });
    // activate default
    const dt = [...tabs].find(t => t.dataset.page === defaultPage);
    if (dt) dt.click();
  },

  initSidebarNav(items) {
    items.forEach(item => {
      item.addEventListener('click', () => {
        items.forEach(x => x.classList.remove('active'));
        item.classList.add('active');
        const page = item.dataset.page;
        document.querySelectorAll('.page').forEach(p => {
          p.classList.toggle('active', p.id === 'page-' + page);
        });
      });
    });
  },

  /* ── Toast ──────────────────────────────────────────────── */
  toast(msg, duration=2400) {
    let t = document.getElementById('pp-toast');
    if (!t) {
      t = document.createElement('div');
      t.id = 'pp-toast';
      t.className = 'toast';
      document.body.appendChild(t);
    }
    t.textContent = msg;
    t.classList.add('show');
    clearTimeout(t._timer);
    t._timer = setTimeout(() => t.classList.remove('show'), duration);
  },

  /* ── Modal ──────────────────────────────────────────────── */
  modal: { bg: null, box: null },
  openModal(html) {
    let bg = document.getElementById('pp-modal-bg');
    if (!bg) {
      bg = document.createElement('div');
      bg.className = 'modal-bg';
      bg.id = 'pp-modal-bg';
      bg.innerHTML = '<div class="modal-box" id="pp-modal-box"></div>';
      bg.addEventListener('click', e => { if (e.target === bg) PP.closeModal(); });
      document.body.appendChild(bg);
    }
    document.getElementById('pp-modal-box').innerHTML = html;
    bg.classList.add('open');
  },
  closeModal() {
    const bg = document.getElementById('pp-modal-bg');
    if (bg) bg.classList.remove('open');
  },

  /* ── SVG Chart: Line ────────────────────────────────────── */
  lineChart(data, opts={}) {
    const {
      w=280, h=80, color='var(--green)', showDots=true, showLabels=false,
      labels=[], yMin=null, yMax=null, showArea=true
    } = opts;
    const pad = { t:14, r:8, b:18, l:8 };
    const cw = w - pad.l - pad.r;
    const ch = h - pad.t - pad.b;
    const mn = yMin ?? Math.min(...data) - 2;
    const mx = yMax ?? Math.max(...data) + 2;
    const range = mx - mn || 1;
    const xs = data.map((_, i) => pad.l + (i / (data.length - 1)) * cw);
    const ys = data.map(v => pad.t + ch - ((v - mn) / range) * ch);
    const path = xs.map((x,i) => `${i===0?'M':'L'}${x.toFixed(1)},${ys[i].toFixed(1)}`).join(' ');
    const area = `M${xs[0].toFixed(1)},${(pad.t+ch).toFixed(1)} ` +
      xs.map((x,i)=>`L${x.toFixed(1)},${ys[i].toFixed(1)}`).join(' ') +
      ` L${xs[xs.length-1].toFixed(1)},${(pad.t+ch).toFixed(1)} Z`;
    const gradId = 'grad_' + Math.random().toString(36).slice(2,7);
    return `<svg viewBox="0 0 ${w} ${h}" style="width:100%;height:${h}px">
      <defs>
        <linearGradient id="${gradId}" x1="0" y1="0" x2="0" y2="1">
          <stop offset="0%" stop-color="${color}" stop-opacity=".25"/>
          <stop offset="100%" stop-color="${color}" stop-opacity="0"/>
        </linearGradient>
      </defs>
      ${showArea ? `<path d="${area}" fill="url(#${gradId})"/>` : ''}
      <path d="${path}" fill="none" stroke="${color}" stroke-width="2.5" stroke-linejoin="round" stroke-linecap="round"/>
      ${showDots ? xs.map((x,i)=>`<circle cx="${x.toFixed(1)}" cy="${ys[i].toFixed(1)}" r="3.5" fill="${color}"/>
        <text x="${x.toFixed(1)}" y="${(ys[i]-7).toFixed(1)}" text-anchor="middle" font-size="10" font-weight="700" fill="var(--grey-700)">${data[i]}</text>`).join('') : ''}
      ${showLabels ? labels.map((l,i)=>`<text x="${xs[i].toFixed(1)}" y="${(h-2).toFixed(1)}" text-anchor="middle" font-size="9" fill="var(--grey-400)">${l}</text>`).join('') : ''}
    </svg>`;
  },

  /* ── SVG Chart: Bar ─────────────────────────────────────── */
  barChart(data, labels, opts={}) {
    const { w=280, h=80, color='var(--green)', highlightLast=true } = opts;
    const pad = { t:14, r:6, b:18, l:6 };
    const cw = w - pad.l - pad.r;
    const ch = h - pad.t - pad.b;
    const max = Math.max(...data, 1);
    const barW = cw / data.length * 0.6;
    const barGap = cw / data.length;
    return `<svg viewBox="0 0 ${w} ${h}" style="width:100%;height:${h}px">
      ${data.map((v,i) => {
        const bh = (v / max) * ch;
        const x = pad.l + i * barGap + (barGap - barW)/2;
        const y = pad.t + ch - bh;
        const isLast = highlightLast && i === data.length - 1;
        const col = isLast ? color : 'var(--grey-200)';
        return `<rect x="${x.toFixed(1)}" y="${y.toFixed(1)}" width="${barW.toFixed(1)}" height="${bh.toFixed(1)}" fill="${col}" rx="3"/>
          <text x="${(x+barW/2).toFixed(1)}" y="${(y-4).toFixed(1)}" text-anchor="middle" font-size="10" font-weight="700" fill="${isLast?color:'var(--grey-400)'}">${v}</text>
          ${labels ? `<text x="${(x+barW/2).toFixed(1)}" y="${(h-2).toFixed(1)}" text-anchor="middle" font-size="9" fill="var(--grey-400)">${labels[i]||''}</text>` : ''}`;
      }).join('')}
    </svg>`;
  },

  /* ── SVG: Ring / Donut ──────────────────────────────────── */
  ring(value, max=100, opts={}) {
    const { size=64, stroke=7, color='var(--green)', label='', sublabel='' } = opts;
    const r = (size - stroke) / 2;
    const circ = 2 * Math.PI * r;
    const pct = Math.max(0, Math.min(1, value / max));
    const dash = circ * pct;
    const cx = size / 2;
    return `<svg viewBox="0 0 ${size} ${size}" width="${size}" height="${size}">
      <circle cx="${cx}" cy="${cx}" r="${r}" fill="none" stroke="var(--grey-200)" stroke-width="${stroke}"/>
      <circle cx="${cx}" cy="${cx}" r="${r}" fill="none" stroke="${color}" stroke-width="${stroke}"
        stroke-dasharray="${dash.toFixed(2)} ${circ.toFixed(2)}"
        stroke-linecap="round" transform="rotate(-90 ${cx} ${cx})"/>
      <text x="${cx}" y="${cx + (sublabel?-3:5)}" text-anchor="middle" font-size="${sublabel?14:16}" font-weight="800" fill="var(--grey-800)">${label}</text>
      ${sublabel ? `<text x="${cx}" y="${cx+14}" text-anchor="middle" font-size="9" fill="var(--grey-400)">${sublabel}</text>` : ''}
    </svg>`;
  },

  /* ── SVG: Radar (5-axis) ────────────────────────────────── */
  radar(values, labels, opts={}) {
    // values: array of 0–100, labels: same length
    const { size=160, color='var(--green)' } = opts;
    const n = values.length;
    const cx = size / 2, cy = size / 2, r = size / 2 - 20;
    const angle = i => (i / n) * 2 * Math.PI - Math.PI / 2;
    const px = (i, rad) => cx + rad * Math.cos(angle(i));
    const py = (i, rad) => cy + rad * Math.sin(angle(i));
    const gridLevels = [0.25, 0.5, 0.75, 1.0];
    const grid = gridLevels.map(l => {
      const pts = Array.from({length:n},(_,i)=>`${px(i,r*l).toFixed(1)},${py(i,r*l).toFixed(1)}`).join(' ');
      return `<polygon points="${pts}" fill="none" stroke="var(--grey-200)" stroke-width="1"/>`;
    }).join('');
    const spokes = Array.from({length:n},(_,i)=>
      `<line x1="${cx}" y1="${cy}" x2="${px(i,r).toFixed(1)}" y2="${py(i,r).toFixed(1)}" stroke="var(--grey-200)" stroke-width="1"/>`
    ).join('');
    const pts = values.map((v,i) => {
      const rad = (Math.max(0,Math.min(100,v)) / 100) * r;
      return `${px(i,rad).toFixed(1)},${py(i,rad).toFixed(1)}`;
    }).join(' ');
    const lbls = labels.map((l,i) => {
      const lr = r + 14;
      const lx = px(i,lr), ly = py(i,lr);
      const anchor = Math.abs(lx - cx) < 5 ? 'middle' : lx < cx ? 'end' : 'start';
      return `<text x="${lx.toFixed(1)}" y="${(ly+4).toFixed(1)}" text-anchor="${anchor}" font-size="10" fill="var(--grey-500)">${l}</text>`;
    }).join('');
    return `<svg viewBox="0 0 ${size} ${size}" width="${size}" height="${size}">
      ${grid}${spokes}
      <polygon points="${pts}" fill="${color}" fill-opacity=".2" stroke="${color}" stroke-width="2"/>
      ${lbls}
    </svg>`;
  },

  /* ── Helpers ────────────────────────────────────────────── */
  bandColor(band) {
    return { elite:'var(--gold)', advanced:'var(--green)', developing:'var(--blue)',
             emerging:'var(--grey-500)', beginner:'var(--grey-400)' }[band] || 'var(--grey-400)';
  },
  bandBadge(band) {
    const map = { elite:'badge-gold', advanced:'badge-green', developing:'badge-blue',
                  emerging:'badge-grey', beginner:'badge-grey' };
    const labels = { elite:'Elite', advanced:'Advanced', developing:'Developing',
                     emerging:'Emerging', beginner:'Beginner' };
    return `<span class="badge ${map[band]||'badge-grey'}">${labels[band]||band}</span>`;
  },
  posLabel(pos) {
    return { goalkeeper:'GK', defender:'DEF', midfielder:'MID', forward:'FWD' }[pos] || pos.toUpperCase();
  },
  trendIcon(t) {
    return { rapidly_improving:'↑↑', improving:'↑', stable:'→', declining:'↓', rapidly_declining:'↓↓', insufficient_data:'—' }[t] || '—';
  },
  trendColor(t) {
    return { rapidly_improving:'var(--green)', improving:'var(--green)', stable:'var(--grey-500)',
             declining:'var(--gold)', rapidly_declining:'var(--red)', insufficient_data:'var(--grey-400)' }[t];
  },
  potLabel(cat) {
    return { elite_prospect:'Elite Prospect', national_prospect:'National Prospect',
             regional_prospect:'Regional Prospect', development_prospect:'Development',
             recreational:'Recreational' }[cat] || cat;
  },
  moraleBadge(band) {
    return `<div class="morale-indicator morale-${band}"><div class="morale-dot"></div><div class="morale-text">${band.charAt(0).toUpperCase()+band.slice(1)}</div></div>`;
  },
  riskBadge(risk) {
    const r = risk||'low';
    return `<span class="badge risk-${r.replace('_','_')}">${r.replace('_',' ').replace(/\b\w/g,c=>c.toUpperCase())}</span>`;
  },
  fmtMyr(v) {
    if (!v) return 'MYR —';
    if (v >= 1000000) return `MYR ${(v/1000000).toFixed(2)}M`;
    if (v >= 1000) return `MYR ${(v/1000).toFixed(1)}K`;
    return `MYR ${v}`;
  },
  initials(name) { return (name||'?').split(' ').slice(0,2).map(w=>w[0]).join('').toUpperCase(); },
  ago(n) { return n===0?'Today':n===1?'Yesterday':n+' days ago'; },

  /* ── DNA Bar Component ──────────────────────────────────── */
  dnaBar(label, value, colorVar='var(--green)') {
    return `<div class="dna-row">
      <div class="dna-label">${label}</div>
      <div class="dna-track"><div class="dna-fill" style="width:${value}%;background:${colorVar}"></div></div>
      <div class="dna-val">${value}</div>
    </div>`;
  },

  /* ── Attribute Dots ─────────────────────────────────────── */
  attrDots(name, value, cls='') {
    const dots = Array.from({length:20},(_,i)=>`<div class="attr-dot ${i<value?'on '+cls:''}"></div>`).join('');
    return `<div class="attr-dots-row">
      <div class="attr-dot-name">${name}</div>
      <div class="attr-dots">${dots}</div>
      <div class="attr-dot-val">${value}</div>
    </div>`;
  },

  /* ── Player Card Mini ───────────────────────────────────── */
  playerRowHTML(p, onClick='') {
    const trend = PP.trendIcon(p.trend);
    const tColor = PP.trendColor(p.trend);
    return `<div class="player-row" onclick="${onClick}">
      <div class="player-avatar" style="background:${PP.bandColor(p.dna.band)}15;color:${PP.bandColor(p.dna.band)}">${PP.initials(p.name)}</div>
      <div class="player-info">
        <div class="player-name">${p.preferred||p.name}</div>
        <div class="player-meta">${PP.posLabel(p.pos)} · #${p.jersey} · ${p.age}y</div>
      </div>
      <div style="text-align:right;flex-shrink:0">
        <div style="font-size:20px;font-weight:800;color:${PP.bandColor(p.dna.band)}">${p.dna.overall}</div>
        <div style="font-size:11px;font-weight:600;color:${tColor}">${trend} ${p.trend?.replace(/_/g,' ')?.replace(/\b\w/g,c=>c.toUpperCase())||''}</div>
      </div>
    </div>`;
  },

  /* ── Fitness mini ───────────────────────────────────────── */
  fitClass(v) { return v>=80?'fit-100':v>=60?'fit-75':v>=40?'fit-50':'fit-low'; },

  /* ── Form strip (W/D/L) ─────────────────────────────────── */
  formStrip(results) {
    return results.map(r => {
      const c = r==='W'?'background:var(--green)':r==='D'?'background:var(--gold)':'background:var(--red)';
      return `<div style="width:22px;height:22px;border-radius:4px;${c};color:white;font-size:11px;font-weight:800;display:flex;align-items:center;justify-content:center">${r}</div>`;
    }).join('');
  }
};

// Expose the shared UI helpers to classic scripts without exposing demo data.
window.PP = PP;
