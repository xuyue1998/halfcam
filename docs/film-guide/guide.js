(() => {
  const $ = selector => document.querySelector(selector);
  const language = () => document.documentElement.dataset.siteLang === "en" ? 1 : 0;
  const t = (zh, en) => [zh, en][language()];
  const paperFor = id => papers.find(p => p.id === id);
  const paperName = id => paperFor(id)?.name || t("直扫", "Direct scan");
  const grain = f => ({
    0.45: t("细颗粒", "Fine grain"),
    0.9: t("中颗粒", "Medium grain"),
    1.5: t("粗颗粒", "Coarse grain")
  })[f.grain];
  const groups = {
    color: ["彩色", "Color"], slide: ["反转片", "Slide"],
    cine: ["电影", "Cinema"], bw: ["黑白", "B&W"]
  };
  const views = {
    skin: ["肤色", "Skin", 0, 120, 480, 600],
    city: ["城市", "City", 540, 0, 600, 360],
    room: ["窗边", "Window", 710, 360, 480, 360],
    lamp: ["灯光", "Lamp", 1080, 720, 120, 80],
    full: ["全图", "Full", 0, 0, 1200, 800]
  };
  const presets = [
    ["同卷换纸", "Two papers", "PORTRA 400", "PORTRA 400", "skin", "Premier"],
    ["人像选卷", "Portraits", "PORTRA 400", "PRO 400H", "skin"],
    ["推两档", "Push +2", "PORTRA 800", "PORTRA 800 +2", "skin"],
    ["反转片", "Slides", "PROVIA 100F", "VELVIA 100", "city"],
    ["灯光红晕", "Lamp glow", "VISION3 500T", "CINESTILL 800T", "lamp"],
    ["电影印片", "Print film", "VISION3 250D", "VISION3 250D", "room", "2393"],
    ["黑白灰阶", "B&W", "ACROS 100 II", "T-MAX 100", "full"]
  ];
  let view = "skin", group = "color", choices = [];
  function choose(film, print) {
    return {film, print: film.prints.find(p => p.id === print || paperName(p.id) === print) || film.prints[0]};
  }
  function preset(index) {
    const [, , a, b, detail, stock] = presets[index];
    choices = [choose(films.find(f => f.name === a)), choose(films.find(f => f.name === b), stock)];
    view = detail;
    render();
  }
  function button(parent, text, action, active, label) {
    const b = document.createElement("button");
    b.textContent = text;
    if (active !== undefined) b.setAttribute("aria-pressed", active);
    if (label) b.setAttribute("aria-label", label);
    b.onclick = action;
    parent.append(b);
  }
  function selector(parent, label, items, selected, update) {
    const el = document.createElement("select");
    el.setAttribute("aria-label", label);
    items.forEach(([name, id]) => el.add(new Option(name, id)));
    el.value = selected;
    el.disabled = items.length === 1;
    el.onchange = () => {
      update(el.value);
      render();
      document.getElementById(el.id).focus({preventScroll: true});
    };
    el.id = label.replaceAll(" ", "-");
    parent.append(el);
  }
  function panel({film, print}, i) {
    const side = "AB"[i], paper = paperFor(print.id);
    const el = document.createElement("article");
    el.innerHTML = `<div class="controls"><b>${side}</b></div>
      <div class="photo"><img alt=""></div><strong>${film.name}</strong>
      <p>${film.note[language()]}</p><p>${paperName(print.id)} · ${grain(film)}</p>
      <p>${paper ? paper.note[language()] : t("直接扫描反转片，无需相纸。", "Scanned directly without paper.")}</p>
      <div class="swatches" aria-hidden="true"></div><div class="values"></div>`;
    const controls = el.querySelector(".controls");
    selector(controls, side + t("胶片", " film"), films.map(f => [f.name, f.id]), film.id, id => {
      choices[i] = choose(films.find(f => f.id === id), print.id);
    });
    selector(controls, side + t("印相", " print"), film.prints.map(p => [paperName(p.id), p.id]),
      print.id, id => { choices[i] = choose(film, id); });
    const img = el.querySelector("img");
    const [, , x, y, w, h] = views[view];
    img.src = `film-guide/prints/${film.id}--${print.id}.webp`;
    img.alt = [film.name, paperName(print.id), views[view][language()]].join(" · ");
    img.parentElement.style.aspectRatio = `${w} / ${h}`;
    Object.assign(img.style, {width: `${120000 / w}%`, left: `${-100 * x / w}%`, top: `${-100 * y / h}%`});
    const tones = print.values.slice(0, 3);
    for (const v of tones) {
      const s = document.createElement("span");
      s.style.backgroundColor = `rgb(${v},${v},${v})`;
      el.querySelector(".swatches").append(s);
    }
    el.querySelector(".values").textContent = tones.join(" / ") + " · " + t("彩度 ", "Color ") + print.values[3];
    $(".pair").append(el);
  }
  function entry(container, title, sub, text) {
    const row = document.createElement("div");
    row.className = "entry";
    row.innerHTML = `<div><strong>${title}</strong><small>${sub}</small></div><span>${text}</span><div class="actions"></div>`;
    $(container).append(row);
    return row.lastChild;
  }
  function jump() {
    render();
    $("#compare").scrollIntoView();
    $(".controls select").focus({preventScroll: true});
  }
  function render() {
    for (const id of ["#cases", "#views", ".pair", "#groups", "#stock-list", "#paper-list"]) $(id).replaceChildren();
    presets.forEach(([zh, en, a, b, detail, stock], i) => {
      const active = choices[0].film.name === a && choices[1].film.name === b &&
        choices[0].print === choices[0].film.prints[0] &&
        choices[1].print === choose(choices[1].film, stock).print;
      button($("#cases"), t(zh, en), () => preset(i), active);
    });
    for (const [id, [zh, en]] of Object.entries(views)) {
      button($("#views"), t(zh, en), () => { view = id; render(); }, id === view);
    }
    choices.forEach(panel);
    $(".caption").textContent = t("灰阶条依次为暗部、中灰、亮部。样片采用默认颗粒，无黑白滤镜。右下灯点为模拟强光。",
      "The strip shows shadows, midtones and highlights. Default grain, no B&W filter. The bright dot simulates a lamp.");
    for (const [id, label] of Object.entries(groups)) {
      button($("#groups"), t(...label), () => { group = id; render(); }, group === id);
    }
    for (const f of films.filter(f => f.group === group)) {
      const actions = entry("#stock-list", f.name, `${paperName(f.prints[0].id)} · ${grain(f)}`, f.note[language()]);
      choices.forEach((choice, i) => button(actions, "AB"[i], () => {
        choices[i] = choose(f);
        jump();
      }, choice.film === f && choice.print === f.prints[0], `${"AB"[i]} · ${f.name}`));
    }
    for (const p of papers) {
      const f = films.find(f => f.id === p.example);
      const chosen = choose(f, p.id);
      const actions = entry("#paper-list", p.name, `${f.name} · ${chosen.print.values.slice(0, 3).join(" / ")}`, p.note[language()]);
      if (f.prints.length === 1) {
        actions.textContent = t("固定", "Fixed");
      } else {
        button(actions, t("对比", "Compare"), () => {
          const other = f.prints.find(stock => stock !== chosen.print);
          choices = [choose(f, other.id), chosen];
          view = f.group === "cine" ? "room" : "skin";
          jump();
        }, undefined, t("对比 ", "Compare ") + p.name);
      }
    }
  }
  new MutationObserver(render).observe(document.documentElement, {attributes: true, attributeFilter: ["data-site-lang"]});
  preset(0);
})();
