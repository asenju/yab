// An async function body called only by the reading sidebar, in Yab's world.
// Keep the page's text nodes as they are. Segmenter, Range and the offsets
// in each block all count UTF-16 code units.
const previous = window.__yabReadingGuide;
if (request.action !== "start") return previous?.handle(request) ?? null;
previous?.stop();
if (!request.token || !CSS.highlights || !window.Highlight || !window.StaticRange) return null;
const reader = window.__yabReader;
const article = reader.article();
if (!article) return null;

function guide() {
  const numbers = /(?<![\p{L}\p{N}])(?:[+$€£¥−-]\s*)?\d+(?:[.,]\d+)*(?:[–-]\d+(?:[.,]\d+)*)?(?:\s?(?:[%％]|°[CF]|percent\b|million\b|billion\b|trillion\b|km\b|kg\b|mg\b|ms\b|倍|件|人))?(?![\p{L}\p{N}])/gu;
  const finding = /\b(?:found (?:that|(?:a|no) (?:correlation|difference|relationship|change|effect|evidence))|finds? that|(?:study|trial|analysis|data|results?|researchers?|survey|experiment|audit|team)\s+(?:also\s+)?(?:found|finds?|shows?|showed|reports?|reported|observed|measured|reveal(?:ed|s)?|concluded|indicates?|demonstrated)|we (?:observed|found|measured)|reported (?:an? )?\d+(?:[.,]\d+)?\s?(?:%|percent)\s+(?:fewer|more|less|lower|higher|decline|increase|reduction|drop|decrease)|(?:rose|fell|increased|decreased|dropped|declined|grew|improved|reduced) by)\b|判明|明らかになった|わかった|示した/i;
  const caveat = /\b(?:however|but|although|despite|unless|only if|except|limitations?|limited to|caveats?|uncertain(?:ty)?|may not|might not|did not|does not|do not (?:prove|establish)|cannot|can't|no evidence|not (?:statistically )?significant|too small|small sample|correlation|observational|not necessarily|caution|excluded|subject to|lasted only)\b|ただし|限界|しかし|例外|懸念/i;
  const premise = /\b(?:assum(?:es?|ed|ing|ption(?:s)?)|presupposes?|hinges on|rests on|relies on|depends on (?:whether|the)|provided that|only (?:works?|holds?) if|takes? for granted)\b|前提|仮定/i;
  const objection = /\b(?:counter[- ]?argument|objections?|critics?|opponents?|skeptics?|detractors?|dispute[sd]?|challenges? (?:the|this)|contrary to|alternative explanation|(?:could|may|might) (?:also )?(?:explain|account for)|argue[ds]? (?:instead|against)|evidence against|failed to replicate|found (?:no (?:effect|difference)|the opposite))\b|反論|反対派|批判/i;
  const conclusion = /\b(?:i argue|we argue|my (?:claim|point|argument)|our (?:claim|argument|conclusion)|the (?:main|central) (?:claim|argument|point)|in conclusion|in short|therefore|we conclude|the takeaway|the case for|the bottom line)\b|結論|主張する/i;
  const recommendation = /\b(?:should|must|needs? to|recommend(?:s|ed)?|ought to)\b|べき|必要だ/i;
  const primaryText = /\b(?:(?:original|full|primary|official|raw|underlying|source) (?:study|paper|research|data|dataset|report|records?|text|transcript|source|documents?|filing)|dataset|data set|preprint|annual report|transcript|court (?:order|opinion)|regulatory filing|10-[kq]|form 8-k|trial registry|survey results)\b|原論文|原文|一次資料/i;

  function primaryLink({href, text}) {
    try {
      const url = new URL(href);
      if (!/^https?:$/.test(url.protocol)) return false;
      return (url.pathname !== "/" && /(^|\.)(doi\.org|arxiv\.org|clinicaltrials\.gov|data\.gov|pubmed\.ncbi\.nlm\.nih\.gov|zenodo\.org)$/i.test(url.hostname))
        || (/(^|\.)sec\.gov$/i.test(url.hostname) && /^\/(?:Archives|edgar)\//i.test(url.pathname))
        || primaryText.test(text);
    } catch { return false; }
  }

  function signals(text, links = []) {
    const marks = [];
    function add(kind, start, end) { marks.push({kind, start, end}); }
    for (const match of text.matchAll(numbers)) add("number", match.index, match.index + match[0].length);
    const result = finding.exec(text), limit = caveat.exec(text);
    if (result) add("finding", 0, limit && limit.index > result.index ? limit.index : text.length);
    if (limit) add("caveat", limit.index, text.length);
    for (const link of links) {
      if (link.text && text.startsWith(link.text, link.start) && primaryLink(link)) {
        add("source", link.start, link.start + link.text.length);
      }
    }
    return marks;
  }

  const block = 'p,li,blockquote,dd,dt,td,[data-block="true"]';
  const skip = 'script,style,template,noscript,iframe,svg,button,form,input,textarea,select,[contenteditable]:not([contenteditable="false"]),[role="textbox"],[role="button"],[hidden],[inert],[aria-hidden="true"],.yab-from';
  function visible(el) {
    if (el.closest(skip) || el.isContentEditable) return false;
    // display:contents has no box of its own, but its text may be visible.
    while (el && getComputedStyle(el).display === "contents") el = el.parentElement;
    return el?.checkVisibility({checkOpacity: true, checkVisibilityCSS: true});
  }

  // Keep separate runs for each inline text node. A hidden or editable
  // subtree breaks the passage, so no range can cross through it.
  const sentences = new Intl.Segmenter(undefined, {granularity: "sentence"});
  const words = new Intl.Segmenter(undefined, {granularity: "word"});
  const rows = [], blocks = [], seen = new Set();
  const common = /^(?:about|after|also|because|been|before|could|from|have|into|more|most|other|should|than|that|their|them|there|these|they|this|those|were|what|when|which|will|with|would)$/;
  function index(el, text, runs) {
    if (!text.trim()) return;
    const part = {el, text, runs};
    blocks.push(part);
    let cursor = 0;
    for (const {index, segment} of sentences.segment(text)) {
      if (rows.length >= 4000) break;
      const line = segment.trim();
      if (!line || line.length > 900) continue;
      const start = index + segment.indexOf(line), end = start + line.length;
      while (runs[cursor].end <= start) cursor++;
      const links = [];
      for (let i = cursor; i < runs.length && runs[i].start < end; i++) {
        const run = runs[i], anchor = run.node.parentElement.closest("a[href]");
        if (!anchor) continue;
        let last = links.at(-1);
        if (!last || last.anchor !== anchor) {
          last = {anchor, href: anchor.href, start: Math.max(0, run.start - start)};
          links.push(last);
        }
        last.text = line.slice(last.start, run.end - start);
      }
      const marks = signals(line, links);
      const terms = [];
      for (const word of words.segment(line)) if (word.isWordLike) terms.push(word.segment.toLowerCase());
      if (!terms.length) continue;
      const row = {id: "s" + (rows.length + 1), text: line, start, part, marks, count: terms.length,
        terms: new Set(terms.filter(t => t.length >= 4 && !common.test(t))), duplicate: seen.has(line)};
      seen.add(line);
      rows.push(row);
    }
  }

  // One walk preserves order even when a list item or quotation contains
  // another block with text of its own.
  let el, text = "", runs = [];
  function finish() {
    index(el, text, runs);
    text = "";
    runs = [];
  }
  const walker = document.createTreeWalker(article, NodeFilter.SHOW_TEXT | NodeFilter.SHOW_ELEMENT, {
    acceptNode(node) {
      if (node.nodeType === Node.TEXT_NODE) return NodeFilter.FILTER_ACCEPT;
      if (node.matches("br") || !visible(node) || (node.matches(block) && reader.around(node))) {
        finish();
        return NodeFilter.FILTER_REJECT;
      }
      return NodeFilter.FILTER_ACCEPT;
    }
  });
  let remaining = 250000, nodes = 20000;
  while (nodes-- > 0 && rows.length < 4000 && remaining > 0) {
    const node = walker.nextNode();
    if (!node) break;
    if (node.nodeType !== Node.TEXT_NODE) continue;
    const parent = node.parentElement.closest(block);
    if (parent !== el) {
      finish();
      el = parent;
    }
    if (!el || !node.length) continue;
    remaining -= node.length;
    if (remaining < 0) break;
    runs.push({node, start: text.length, end: text.length + node.length, value: node.data});
    text += node.data;
  }
  finish();
  if (!rows.length) return null;

  const title = new Set();
  const heading = article.querySelector("h1")?.innerText || document.title;
  for (const word of words.segment(heading.slice(0, 500))) title.add(word.segment.toLowerCase());
  const candidates = rows.filter(row => !row.duplicate);
  const frequency = new Map();
  for (const row of candidates) {
    for (const term of row.terms) frequency.set(term, (frequency.get(term) || 0) + 1);
  }
  for (const [i, row] of candidates.entries()) {
    const {text, marks} = row;
    const has = kind => marks.some(m => m.kind === kind);
    const limit = has("caveat"), assumes = premise.test(text), opposing = objection.test(text);
    const claim = conclusion.test(text) ? 12 : recommendation.test(text) ? 7 : 0;
    const evidence = (has("finding") ? 8 : 0) + (has("source") ? 5 : 0) + (has("number") ? 3 : 0);
    const counter = opposing ? 6 + (/\b(?:strongest|main|most serious|fundamental|biggest)\b/i.test(text) ? 8 : 0)
      + evidence + (/\b(?:because|explain|instead)\b/i.test(text) ? 2 : 0) : 0;
    let topic = 0;
    for (const term of row.terms) {
      if (title.has(term)) topic += 2;
      if (frequency.get(term) >= 2) topic += 0.5;
    }
    const position = i === 0 ? 2 : i === candidates.length - 1 ? 1 : 0;
    const base = position + Math.min(5, topic) - (row.count < 5 || /[?？]$/.test(text) ? 5 : 0);
    // A position in the article helps rank a passage but cannot by itself
    // make a narrative opening a thesis, or a date supporting evidence.
    row.thesis = !claim || assumes || opposing ? 0 : claim + base - (limit ? 8 : 0);
    row.counter = counter;
    const measured = marks.some(m => m.kind === "number" && /[%％$€£¥°\p{L}]/u.test(text.slice(m.start, m.end)));
    row.support = !limit && !assumes && !opposing && (has("finding") || has("source") || measured) ? evidence : 0;
    row.assumes = assumes && !opposing;
    row.limit = limit;
    row.score = base + claim + evidence + (limit ? 4 : 0) + (assumes ? 3 : 0) + counter;
  }
  function top(key) {
    return candidates.reduce((best, row) => row[key] > (best?.[key] || 0) ? row : best, null);
  }
  const thesis = top("thesis"), counter = top("counter");
  const assumption = candidates.find(c => c.assumes && c !== thesis);
  const supporting = candidates.filter(c => c !== thesis && c.support)
    .sort((a,b) => b.support - a.support || b.score - a.score).slice(0, 3);
  const priority = [thesis, supporting[0], counter, candidates.find(c => c.limit), assumption,
    candidates.findLast(c => c !== thesis && conclusion.test(c.text))].filter(Boolean);

  // Rank within each part of the article. Give each part a turn before
  // filling out a second round of sentences with the same score.
  const order = [], width = Math.ceil(candidates.length / 6);
  for (let i = 0; i < candidates.length; i += width) {
    const band = candidates.slice(i, i + width).sort((a, b) => b.score - a.score);
    for (const [rank, row] of band.entries()) order.push({rank, row});
  }
  order.sort((a,b) => a.rank - b.rank || b.row.score - a.row.score);
  const ranked = [...priority, ...order.map(item => item.row)];

  // Each longer read keeps the shorter one, adding only whole sentences.
  const durations = [30, 90, 300];
  function timed(seconds) {
    let used = 0;
    const picked = new Set();
    for (const duration of durations) {
      for (const row of ranked) {
        if (!picked.has(row) && used + row.count <= duration * 4) {
          picked.add(row);
          used += row.count;
        }
      }
      if (duration === seconds) break;
    }
    return candidates.filter(row => picked.has(row));
  }

  // All role references come from the same bounded sample, including on
  // pages with very long sentences. A missing role stays absent over IPC.
  const sample = new Set();
  let budget = 5000;
  function include(row) {
    if (!row || sample.has(row) || row.text.length > budget || sample.size >= 32) return;
    budget -= row.text.length;
    sample.add(row);
  }
  for (const row of [thesis, supporting[0], assumption, counter, ...supporting, ...ranked]) include(row);
  const passage = ({id, text}) => ({id, text});
  const samples = candidates.filter(row => sample.has(row)).map(passage);
  const map = {evidence: supporting.filter(row => sample.has(row)).map(passage)};
  if (sample.has(thesis)) map.thesis = passage(thesis);
  if (sample.has(assumption)) map.assumption = passage(assumption);
  if (sample.has(counter)) map.counter = passage(counter);

  function selection() {
    const chosen = getSelection();
    if (!chosen || chosen.isCollapsed || chosen.rangeCount !== 1 || document.activeElement?.closest(skip)) return null;
    const range = chosen.getRangeAt(0);
    if (!article.contains(range.commonAncestorContainer) || !range.getClientRects().length) return null;
    // A selection may have element endpoints. Restrict it to one continuous
    // stretch of approved article text, even if it crosses inline formatting.
    const part = blocks.find(b => b.el.contains(range.commonAncestorContainer) &&
      b.runs.some(r => range.intersectsNode(r.node)));
    if (!part) return null;
    const term = String(chosen).trim();
    if (!term || term.length > 160) return null;
    const first = part.runs.find(r => range.intersectsNode(r.node));
    const start = first.start + (first.node === range.startContainer ? range.startOffset : 0);
    const at = part.text.indexOf(term, start);
    if (at < 0 || part.text.slice(start, at).trim()) return null;
    const offset = Math.max(0, at - 550);
    const context = part.text.slice(offset, offset + 1400);
    const after = part.text.slice(at + term.length, at + term.length + 270);
    const gloss = after.match(/^(?:\s+(?:means|refers to|is defined as|stands for)\s+|,\s*meaning\s+)([^).!?]{3,220})[).!?]/i);
    const result = {term, context};
    if (gloss && !/[\p{L}\p{N}]$/u.test(part.text.slice(0, at))) result.definition = gloss[1].trim() + ".";
    return result;
  }

  function bounds(row, start = 0, end = row.text.length) {
    const runs = row.part.runs;
    const a = runs.find(r => r.end > row.start + start);
    const b = runs.find(r => r.end >= row.start + end);
    return {startContainer: a.node, startOffset: row.start + start - a.start,
      endContainer: b.node, endOffset: row.start + end - b.start};
  }
  const colors = {
    read: "#ffedac", finding: "#bfe9ce", caveat: "#ffd2aa",
    source: "#e6d1ff", number: "#c5e3ff", focus: "#ffc859"
  };
  const keys = Object.keys(colors);
  const name = kind => "yab-guide-" + kind;
  const sheet = new CSSStyleSheet();
  if (keys.some(key => CSS.highlights.has(name(key)))) return null;
  sheet.replaceSync(keys.map(key =>
    "::highlight(" + name(key) + "){background-color:" + colors[key] + ";color:#191a22}").join(""));
  const owned = new Map();
  function paint(kind, ranges) {
    const key = name(kind);
    const old = owned.get(key);
    // As in Find, clear the old Highlight to repaint on earlier WebKit.
    if (old) {
      old.clear();
      if (CSS.highlights.get(key) === old) CSS.highlights.delete(key);
      owned.delete(key);
    }
    if (!ranges?.length || CSS.highlights.has(key)) return;
    const highlight = new Highlight(...ranges);
    highlight.priority = keys.indexOf(kind) - keys.length;
    owned.set(key, highlight);
    CSS.highlights.set(key, highlight);
  }
  function evidence(on) {
    const groups = {finding: [], caveat: [], source: [], number: []};
    if (on) {
      let remaining = 3000;
      for (const row of rows) {
        for (const {kind, start, end} of row.marks) {
          if (--remaining < 0) break;
          groups[kind].push(new StaticRange(bounds(row, start, end)));
        }
        if (remaining <= 0) break;
      }
    }
    for (const key in groups) paint(key, groups[key]);
  }

  let picked = [], focus = null;
  function show(row) {
    focus = row;
    const b = bounds(row);
    paint("focus", [new StaticRange(b)]);
    const range = document.createRange();
    range.setStart(b.startContainer, b.startOffset);
    range.setEnd(b.endContainer, b.endOffset);
    b.startContainer.parentElement.scrollIntoView({block: "nearest", behavior: "instant"});
    const box = range.getBoundingClientRect();
    if (box.top < 50 || box.bottom > innerHeight - 20)
      window.scrollBy({top: box.top - innerHeight / 3, behavior: "instant"});
  }
  const url = location.href, reading = reader.on();
  function stop() {
    window.removeEventListener("pagehide", stop);
    for (const key of keys) paint(key);
    document.adoptedStyleSheets = document.adoptedStyleSheets.filter(item => item !== sheet);
    delete window.__yabReadingGuide;
    return null;
  }
  function handle(q) {
    if (q.token !== request.token) return null;
    if (q.action === "stop" || !article.isConnected || url !== location.href || reading !== reader.on()) return stop();
    if (q.action !== "start" && blocks.some(b => !article.contains(b.el) || !visible(b.el) ||
        b.runs.some(r => !b.el.contains(r.node) || r.node.data !== r.value ||
          (r.node.parentElement !== b.el && !visible(r.node.parentElement))))) return stop();
    if (q.action === "selection") return selection();
    if (q.action === "start" || q.action === "time") {
      picked = timed(durations.includes(q.seconds) ? q.seconds : 30);
      paint("read", picked.map(row => new StaticRange(bounds(row))));
      if (!picked.includes(focus)) {
        focus = null;
        paint("focus");
      }
    }
    if (q.action === "start" || q.action === "evidence") evidence(q.evidence);
    if (q.action === "step" && picked.length) {
      const delta = q.delta === -1 ? -1 : 1;
      const i = picked.indexOf(focus);
      const at = i < 0 && delta < 0 ? 0 : i;
      show(picked[(at + delta + picked.length) % picked.length]);
    }
    if (q.action === "jump") {
      const row = rows.find(row => row.id === q.id);
      if (!row) return null;
      show(row);
    }
    return {count: picked.length, index: picked.indexOf(focus),
      words: picked.reduce((sum, row) => sum + row.count, 0), map, samples};
  }
  document.adoptedStyleSheets = [...document.adoptedStyleSheets, sheet];
  window.addEventListener("pagehide", stop);
  window.__yabReadingGuide = {handle, stop};
  return handle(request);
}
try { return guide(); }
catch { return window.__yabReadingGuide?.stop() ?? null; }
