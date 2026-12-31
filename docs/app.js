(function () {
  "use strict";

  const REPO = "Mobil0010/AURA-mac";
  const FALLBACK_VERSION = "0.1.0";
  const FALLBACK_DMG = "AURA-macOS-0.1.0.dmg";
  const FALLBACK_SHA256 = "52fed9537314709a90125cbe69210c5f5565b0611b697c26e60f64116c248ddd";

  const EQ_PRESETS = {
    harman: [
      { f: 65, g: 3.8, q: 0.7 },
      { f: 220, g: -1.6, q: 1.1 },
      { f: 1800, g: 1.4, q: 1.2 },
      { f: 4200, g: 2.6, q: 1.6 },
      { f: 9500, g: -1.2, q: 1.4 }
    ],
    warm: [
      { f: 80, g: 5.2, q: 0.8 },
      { f: 260, g: 2.2, q: 1.0 },
      { f: 3500, g: -1.4, q: 1.2 },
      { f: 10000, g: -1.8, q: 0.9 }
    ],
    vocal: [
      { f: 90, g: -1.5, q: 0.9 },
      { f: 1200, g: 2.8, q: 1.3 },
      { f: 3000, g: 4.2, q: 1.4 },
      { f: 8500, g: 1.8, q: 1.2 }
    ],
    flat: []
  };

  let currentEqPreset = "harman";

  // 1. Theme Persistence (follows system prefers-color-scheme unless overridden)
  const root = document.documentElement;
  const themeBtn = document.getElementById("themeToggle");
  let savedTheme = null;
  try { savedTheme = localStorage.getItem("aura.site.theme"); } catch {}
  const systemLight = window.matchMedia && window.matchMedia("(prefers-color-scheme: light)").matches;

  function applyTheme(theme) {
    if (theme === "light") {
      root.setAttribute("data-theme", "light");
    } else {
      root.removeAttribute("data-theme");
    }
    drawEqCurve(currentEqPreset);
  }

  applyTheme(savedTheme || (systemLight ? "light" : "dark"));

  if (themeBtn) {
    themeBtn.addEventListener("click", () => {
      const next = root.getAttribute("data-theme") === "light" ? "dark" : "light";
      try { localStorage.setItem("aura.site.theme", next); } catch {}
      applyTheme(next);
    });
  }

  // 2. Interactive Hero macOS Preview Tabs & Sample Rate Toggle
  const tabs = document.querySelectorAll(".preview-tab");
  const panes = document.querySelectorAll(".preview-pane");
  const sidebarItems = document.querySelectorAll(".sb-item[data-sb]");

  function activatePreviewTab(name) {
    tabs.forEach((t) => {
      const on = t.dataset.tab === name;
      t.classList.toggle("active", on);
      t.setAttribute("aria-selected", on ? "true" : "false");
    });
    panes.forEach((p) => p.classList.toggle("active", p.dataset.pane === name));
    sidebarItems.forEach((s) => s.classList.toggle("active", s.dataset.sb === name));
    if (name === "eq") {
      requestAnimationFrame(() => drawEqCurve(currentEqPreset));
    }
  }

  tabs.forEach((tab) => {
    tab.addEventListener("click", () => activatePreviewTab(tab.dataset.tab));
  });

  sidebarItems.forEach((item) => {
    item.style.cursor = "pointer";
    item.addEventListener("click", () => {
      const target = item.dataset.sb;
      if (target && target !== "home") activatePreviewTab(target);
      else activatePreviewTab("library");
    });
  });

  document.querySelectorAll("#previewRateSeg .rate-btn").forEach((btn) => {
    btn.addEventListener("click", () => {
      document.querySelectorAll("#previewRateSeg .rate-btn").forEach((b) => b.classList.toggle("active", b === btn));
      const outEl = document.getElementById("previewExtOutRate");
      if (outEl) outEl.textContent = `외장 헤드폰 · ${btn.dataset.rate}`;
    });
  });

  // 3. Interactive 64-bit EQ Response Curve Preview Canvas

  function drawEqCurve(presetKey) {
    const canvas = document.getElementById("eqPreviewCanvas");
    if (!canvas) return;
    const ctx = canvas.getContext("2d");
    const dpr = window.devicePixelRatio || 1;
    const cssW = canvas.clientWidth || 520;
    const cssH = canvas.clientHeight || 145;
    if (canvas.width !== Math.round(cssW * dpr) || canvas.height !== Math.round(cssH * dpr)) {
      canvas.width = Math.round(cssW * dpr);
      canvas.height = Math.round(cssH * dpr);
    }
    ctx.save();
    ctx.scale(dpr, dpr);
    ctx.clearRect(0, 0, cssW, cssH);

    const isLight = root.getAttribute("data-theme") === "light";
    const gridColor = isLight ? "rgba(16,42,29,0.12)" : "rgba(255,255,255,0.10)";
    const zeroColor = isLight ? "rgba(16,42,29,0.28)" : "rgba(255,255,255,0.24)";
    const accent = isLight ? "#156c3f" : "#9ce2b6";
    const mint = isLight ? "#0f6338" : "#b8e6cc";

    const yFor = (db) => ((12 - db) / 24) * cssH;
    const xFor = (freq) => (Math.log(freq / 20) / Math.log(1000)) * cssW;

    // Grid
    ctx.lineWidth = 1;
    [-6, 0, 6].forEach((db) => {
      const y = Math.round(yFor(db)) + 0.5;
      ctx.strokeStyle = db === 0 ? zeroColor : gridColor;
      ctx.beginPath();
      ctx.moveTo(0, y);
      ctx.lineTo(cssW, y);
      ctx.stroke();
    });

    [60, 125, 250, 500, 1000, 2000, 4000, 8000, 16000].forEach((f) => {
      const x = Math.round(xFor(f)) + 0.5;
      ctx.strokeStyle = gridColor;
      ctx.beginPath();
      ctx.moveTo(x, 0);
      ctx.lineTo(x, cssH);
      ctx.stroke();
    });

    const bands = EQ_PRESETS[presetKey] || [];
    const evalDb = (freq) => {
      let sum = 0;
      for (const b of bands) {
        const oct = Math.log2(freq / b.f);
        sum += b.g * Math.exp(-(oct * oct) * (b.q * b.q * 2.1));
      }
      return sum;
    };

    // Soft area fill
    ctx.beginPath();
    const steps = 160;
    for (let i = 0; i <= steps; i++) {
      const frac = i / steps;
      const freq = 20 * Math.pow(1000, frac);
      const x = frac * cssW;
      const y = yFor(evalDb(freq));
      if (i === 0) ctx.moveTo(x, y);
      else ctx.lineTo(x, y);
    }
    ctx.strokeStyle = accent;
    ctx.lineWidth = 2.4;
    ctx.lineJoin = "round";
    ctx.stroke();

    ctx.lineTo(cssW, yFor(0));
    ctx.lineTo(0, yFor(0));
    ctx.closePath();
    const grad = ctx.createLinearGradient(0, 0, 0, cssH);
    grad.addColorStop(0, isLight ? "rgba(21,108,63,0.22)" : "rgba(156,226,182,0.24)");
    grad.addColorStop(1, "rgba(156,226,182,0.01)");
    ctx.fillStyle = grad;
    ctx.fill();

    // Control nodes
    bands.forEach((b, idx) => {
      const cx = xFor(b.f);
      const cy = yFor(evalDb(b.f));
      ctx.beginPath();
      ctx.arc(cx, cy, idx === 0 ? 5 : 3.8, 0, Math.PI * 2);
      ctx.fillStyle = idx === 0 ? mint : accent;
      ctx.fill();
    });

    ctx.restore();
  }

  document.querySelectorAll(".eq-chip").forEach((chip) => {
    chip.addEventListener("click", () => {
      currentEqPreset = chip.dataset.eq;
      document.querySelectorAll(".eq-chip").forEach((c) => c.classList.toggle("active", c === chip));
      drawEqCurve(currentEqPreset);
    });
  });

  // 4. Interactive 5-Stage Audio Signal Path Visualizer
  const SIGNAL_MODES = {
    dsp: [
      { stage: "STAGE 01", title: "무손실 디코딩", desc: "FLAC / ALAC / WAV / DSD(.dsf·.dff)를 64-bit 정밀도 버퍼로 디코딩합니다." },
      { stage: "STAGE 02", title: "ReplayGain · 프리앰프", desc: "EBU R128 음량 평준화와 EQ 최대 증폭 +1 dB 자동 헤드룸 보정을 적용합니다." },
      { stage: "STAGE 03", title: "64-bit Biquad DSP", desc: "20밴드 파라메트릭·7밴드 EQ, 다이내믹 베이스, 크로스피드, 밸런스를 처리합니다." },
      { stage: "STAGE 04", title: "libsoxr VHQ & 리미터", desc: "64-bit 위상·컷오프 제어 리샘플링, 소프트 리미터, TPDF/셰이핑 디더링을 수행합니다." },
      { stage: "STAGE 05", title: "CoreAudio DAC 출력", desc: "선택한 오디오 장치의 하드웨어 샘플레이트를 일치시켜 깨끗하게 출력합니다." }
    ],
    bitperfect: [
      { stage: "STAGE 01", title: "원본 PCM 디코딩", desc: "음원 파일의 원본 샘플레이트와 비트 깊이를 변환 없이 그대로 읽습니다." },
      { stage: "STAGE 02", title: "DSP 완전 우회", desc: "EQ, 프리앰프, 베이스, 크로스피드, 리샘플링, 디더링을 모두 바이패스합니다." },
      { stage: "STAGE 03", title: "유니티 볼륨 유지", desc: "AURA 앱 음량 100%에서 디지털 감쇠 없이 원본 샘플 값을 그대로 보존합니다." },
      { stage: "STAGE 04", title: "자동 샘플레이트 일치", desc: "곡이 바뀔 때마다 외장 DAC의 하드웨어 클럭을 음원 원본 레이트로 전환합니다." },
      { stage: "STAGE 05", title: "독점(Hog) CoreAudio 출력", desc: "시스템 믹서 개입을 최소화한 독점 모드로 DAC에 직접 전송합니다." }
    ],
    external: [
      { stage: "STAGE 01", title: "CoreAudio Process Tap", desc: "macOS 14.2+ 공식 API로 Spotify · Apple Music 프로세스 오디오를 직접 캡처합니다." },
      { stage: "STAGE 02", title: "원본 앱 자동 음소거", desc: "이중 출력을 방지하고 별도 가상 드라이버 설치 없이 깔끔하게 신호를 가로챕니다." },
      { stage: "STAGE 03", title: "64-bit AURA DSP", desc: "로컬 음악과 동일한 64-bit EQ, AutoEQ, 베이스, 크로스피드, 리미터를 실시간 적용합니다." },
      { stage: "STAGE 04", title: "출력 샘플레이트 선택", desc: "44.1 / 48 / 96 kHz 등 원하는 하드웨어 샘플레이트를 직접 지정할 수 있습니다." },
      { stage: "STAGE 05", title: "통합 제어 · 실시간 가사", desc: "AURA와 Wi-Fi 리모컨에서 재생, 탐색, 셔플, 반복, 앨범아트, 가사까지 함께 제어합니다." }
    ]
  };

  const signalContainer = document.getElementById("signalSteps");
  function renderSignalMode(modeKey) {
    if (!signalContainer) return;
    const steps = SIGNAL_MODES[modeKey] || SIGNAL_MODES.dsp;
    signalContainer.innerHTML = steps
      .map(
        (s) => `
      <div class="sig-step">
        <span class="sig-stage">${s.stage}</span>
        <div class="sig-title">${s.title}</div>
        <div class="sig-desc">${s.desc}</div>
      </div>`
      )
      .join("");
  }

  document.querySelectorAll(".signal-mode").forEach((btn) => {
    btn.addEventListener("click", () => {
      document.querySelectorAll(".signal-mode").forEach((b) => b.classList.toggle("active", b === btn));
      renderSignalMode(btn.dataset.mode);
    });
  });
  renderSignalMode("dsp");

  // 5. Copy SHA-256 Checksum
  const toastEl = document.getElementById("toast");
  let toastTimer = null;
  function showToast(msg) {
    if (!toastEl) return;
    toastEl.textContent = msg;
    toastEl.classList.add("show");
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => toastEl.classList.remove("show"), 2200);
  }

  const copyShaBtn = document.getElementById("copyShaBtn");
  if (copyShaBtn) {
    copyShaBtn.addEventListener("click", async () => {
      const code = document.getElementById("sha256Value")?.textContent?.trim() || FALLBACK_SHA256;
      try {
        await navigator.clipboard.writeText(code);
        showToast("SHA-256 체크섬을 클립보드에 복사했습니다.");
      } catch {
        showToast("체크섬을 선택해 복사해 주세요.");
      }
    });
  }

  // 6. Live GitHub Releases API Hydration (Mobil0010/AURA-mac)
  function formatBytes(bytes) {
    if (!bytes || bytes <= 0) return "약 5.2 MB";
    return (bytes / (1024 * 1024)).toFixed(1) + " MB";
  }

  function formatDateKR(iso) {
    if (!iso) return "";
    const d = new Date(iso);
    if (Number.isNaN(d.getTime())) return "";
    return `${d.getFullYear()}년 ${d.getMonth() + 1}월 ${d.getDate()}일 릴리스`;
  }

  function renderReleaseNotesMarkdown(md) {
    if (!md || !md.trim()) return null;
    const lines = md
      .split(/\r?\n/)
      .map((l) => l.trim())
      .filter((l) => l && !l.startsWith("#"));
    const bullets = lines.filter((l) => /^[-*•]\s+/.test(l));
    if (bullets.length > 0) {
      const ul = document.createElement("ul");
      bullets.slice(0, 12).forEach((b) => {
        const li = document.createElement("li");
        li.textContent = b.replace(/^[-*•]\s+/, "");
        ul.appendChild(li);
      });
      return ul;
    }
    const p = document.createElement("p");
    p.textContent = lines.slice(0, 4).join(" ");
    return p;
  }

  async function hydrateLatestRelease() {
    try {
      const res = await fetch(`https://api.github.com/repos/${REPO}/releases/latest`, {
        headers: { Accept: "application/vnd.github+json" }
      });
      if (!res.ok) return;
      const rel = await res.json();
      const tag = rel.tag_name || `v${FALLBACK_VERSION}`;
      const cleanVer = tag.replace(/^v/i, "");
      const assets = Array.isArray(rel.assets) ? rel.assets : [];
      const dmg = assets.find((a) => /\.dmg$/i.test(a.name || ""));
      const shaAsset = assets.find((a) => /sha256/i.test(a.name || ""));

      const heroVer = document.getElementById("heroVersionBadge");
      const dlVer = document.getElementById("dlVersionText");
      const heroSize = document.getElementById("heroFileSize");
      const heroBtn = document.getElementById("heroDownloadBtn");
      const navBtn = document.getElementById("navDownloadBtn");
      const primaryBtn = document.getElementById("primaryDownloadBtn");
      const primaryLabel = document.getElementById("primaryDownloadLabel");
      const relMeta = document.getElementById("dlReleaseMeta");
      const clTitle = document.getElementById("changelogTitle");
      const clDate = document.getElementById("changelogDate");
      const clLink = document.getElementById("changelogGithubLink");
      const clBody = document.getElementById("changelogBody");

      if (heroVer) heroVer.textContent = `v${cleanVer} · Apple Silicon & Intel Universal`;
      if (dlVer) dlVer.textContent = `v${cleanVer}`;
      if (clTitle) clTitle.textContent = rel.name || `AURA for macOS v${cleanVer}`;
      if (clDate && rel.published_at) clDate.textContent = formatDateKR(rel.published_at);
      if (clLink && rel.html_url) clLink.href = rel.html_url;

      if (dmg && dmg.browser_download_url) {
        if (heroBtn) heroBtn.href = dmg.browser_download_url;
        if (navBtn) navBtn.href = dmg.browser_download_url;
        if (primaryBtn) primaryBtn.href = dmg.browser_download_url;
        if (primaryLabel) primaryLabel.textContent = `${dmg.name} 다운로드`;
        if (heroSize) heroSize.textContent = `${formatBytes(dmg.size)} (.dmg)`;
        if (relMeta) {
          relMeta.textContent = `${formatBytes(dmg.size)} · Apple Silicon (M1–M4) & Intel (x86_64) 유니버설`;
        }
      }

      const rendered = renderReleaseNotesMarkdown(rel.body);
      if (rendered && clBody) {
        clBody.innerHTML = "";
        clBody.appendChild(rendered);
      }

      if (shaAsset && shaAsset.browser_download_url) {
        try {
          const shaRes = await fetch(shaAsset.browser_download_url);
          if (shaRes.ok) {
            const text = await shaRes.text();
            const m = text.match(/([a-fA-F0-9]{64})/);
            const shaEl = document.getElementById("sha256Value");
            if (m && shaEl) shaEl.textContent = m[1].toLowerCase();
          }
        } catch {
          // Cross-origin redirect on GitHub release assets may block direct fetch; keep fallback checksum
        }
      }
    } catch {
      // Offline or repo not published yet — gracefully keep built-in v0.1.0 defaults
    }
  }

  hydrateLatestRelease();
  window.addEventListener("resize", () => drawEqCurve(currentEqPreset));
})();
