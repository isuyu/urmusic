(function (root) {
  "use strict";

  function decodeHTMLEntities(input) {
    if (typeof input !== "string" || !input) return "";
    return input
      .replace(/&amp;/g, "&")
      .replace(/&lt;/g, "<")
      .replace(/&gt;/g, ">")
      .replace(/&quot;/g, '"')
      .replace(/&#39;|&apos;/g, "'")
      .replace(/&nbsp;/g, " ")
      .replace(/&#(\d+);/g, function (_, dec) {
        const code = parseInt(dec, 10);
        return Number.isFinite(code) ? String.fromCodePoint(code) : _;
      })
      .replace(/&#x([0-9a-fA-F]+);/g, function (_, hex) {
        const code = parseInt(hex, 16);
        return Number.isFinite(code) ? String.fromCodePoint(code) : _;
      })
      .trim();
  }

  function normalizeCoverURL(raw) {
    if (typeof raw !== "string") return null;
    const trimmed = raw.trim();
    if (!trimmed || trimmed.startsWith("data:")) return null;
    if (trimmed.startsWith("//")) return "https:" + trimmed;
    if (trimmed.startsWith("http://")) return "https://" + trimmed.slice(7);
    if (trimmed.startsWith("https://")) return trimmed;
    return null;
  }

  function parseDuration(raw) {
    if (raw === null || raw === undefined) return null;
    if (typeof raw === "number") {
      if (!Number.isFinite(raw) || raw <= 0) return null;
      return raw > 36000 ? Math.round(raw / 1000) : Math.round(raw);
    }
    if (typeof raw === "string") {
      const s = raw.trim();
      if (!s) return null;
      if (/^\d+$/.test(s)) {
        const n = parseInt(s, 10);
        return n > 0 ? (n > 36000 ? Math.round(n / 1000) : n) : null;
      }
      const parts = s.split(":").map(function (p) { return parseInt(p.trim(), 10); });
      if (parts.some(function (n) { return !Number.isFinite(n) || n < 0; })) return null;
      if (parts.length === 2) {
        return parts[0] * 60 + parts[1];
      }
      if (parts.length === 3) {
        return parts[0] * 3600 + parts[1] * 60 + parts[2];
      }
    }
    return null;
  }

  function normalizeArtistFromItem(item) {
    if (!item || typeof item !== "object") return "";
    if (Array.isArray(item.singer) && item.singer.length > 0) {
      return item.singer
        .map(function (s) {
          if (typeof s === "string") return decodeHTMLEntities(s);
          if (s && typeof s === "object") return decodeHTMLEntities(s.name || s.title || "");
          return "";
        })
        .filter(Boolean)
        .join(" / ");
    }
    if (Array.isArray(item.artists) && item.artists.length > 0) {
      return item.artists
        .map(function (s) {
          if (typeof s === "string") return decodeHTMLEntities(s);
          if (s && typeof s === "object") return decodeHTMLEntities(s.name || s.title || "");
          return "";
        })
        .filter(Boolean)
        .join(" / ");
    }
    const raw = item.singername || item.singerName || item.artist || item.author || "";
    return decodeHTMLEntities(String(raw));
  }

  function normalizeTrackObject(item) {
    if (!item || typeof item !== "object") return null;
    const title = decodeHTMLEntities(
      String(item.songname || item.songName || item.name || item.title || "")
    );
    if (!title) return null;

    const artist = normalizeArtistFromItem(item);
    let album = "";
    if (item.album && typeof item.album === "object") {
      album = decodeHTMLEntities(String(item.album.name || item.album.title || ""));
    } else {
      album = decodeHTMLEntities(String(item.albumname || item.albumName || item.albumTitle || ""));
    }

    const duration = parseDuration(
      item.interval !== undefined ? item.interval : (item.duration !== undefined ? item.duration : item.dt)
    );
    const rawID = item.songmid || item.mid || item.songid || item.id;
    const sourceTrackID = rawID !== undefined && rawID !== null && String(rawID).trim() ? String(rawID).trim() : null;

    return {
      title: title,
      artist: artist,
      album: album || null,
      duration: duration,
      sourceTrackID: sourceTrackID
    };
  }

  function collectInitialStateCandidates(win, doc) {
    const candidates = [];
    const globalKeys = ["__INITIAL_DATA__", "__NEXT_DATA__", "__NUXT__", "g_initialData", "songlistData"];
    for (let i = 0; i < globalKeys.length; i++) {
      if (win && win[globalKeys[i]] && typeof win[globalKeys[i]] === "object") {
        candidates.push(win[globalKeys[i]]);
      }
    }

    if (doc && typeof doc.querySelectorAll === "function") {
      const nextEl = doc.getElementById ? doc.getElementById("__NEXT_DATA__") : null;
      if (nextEl && nextEl.textContent) {
        try { candidates.push(JSON.parse(nextEl.textContent)); } catch (_) {}
      }
      const scripts = doc.querySelectorAll("script");
      const patterns = [
        /window\.__INITIAL_DATA__\s*=\s*(\{[\s\S]*?\})\s*;?\s*$/m,
        /(?:window\.|var\s+|let\s+|const\s+)g_initialData\s*=\s*(\{[\s\S]*?\})\s*;?\s*$/m
      ];
      for (let i = 0; i < scripts.length; i++) {
        const text = scripts[i].textContent || "";
        if (!text || text.length < 20) continue;
        for (let p = 0; p < patterns.length; p++) {
          const m = text.match(patterns[p]);
          if (m && m[1]) {
            try { candidates.push(JSON.parse(m[1])); } catch (_) {}
          }
        }
      }
    }
    return candidates;
  }

  function extractFromInitialData(win, doc) {
    const roots = collectInitialStateCandidates(win, doc);
    let playlistId = null;
    let title = "";
    let description = "";
    let coverURL = null;
    let expectedTotalCount = null;
    let bestTracks = [];

    function inspectMeta(obj) {
      if (!obj || typeof obj !== "object" || Array.isArray(obj)) return;
      if (!playlistId) {
        const pid = obj.disstid || obj.dissid || obj.tid;
        if (pid !== undefined && pid !== null && String(pid).trim()) {
          playlistId = String(pid).trim();
        }
      }
      if (!title) {
        const t = obj.dissname || obj.playlistName || obj.dirTitle;
        if (typeof t === "string" && t.trim()) title = decodeHTMLEntities(t);
      }
      if (!description) {
        const d = obj.desc || obj.introduction || obj.description;
        if (typeof d === "string" && d.trim()) {
          description = decodeHTMLEntities(d)
            .replace(/<br\s*\/?>/gi, "\n")
            .replace(/<\/p>/gi, "\n")
            .replace(/<[^>]+>/g, "")
            .replace(/\n{3,}/g, "\n\n")
            .trim();
        }
      }
      if (!coverURL) {
        coverURL = normalizeCoverURL(obj.logo || obj.pic || obj.picUrl || obj.picurl || obj.imgurl || obj.cover);
      }
      if (expectedTotalCount === null) {
        const countRaw = obj.total_song_num || obj.totalSongNum || obj.songnum || obj.songCount;
        if (typeof countRaw === "number" && Number.isFinite(countRaw) && countRaw > 0) {
          expectedTotalCount = countRaw;
        }
      }
    }

    function walk(node, depth, visited) {
      if (!node || typeof node !== "object" || depth > 10) return;
      if (visited.has(node)) return;
      visited.add(node);

      if (Array.isArray(node)) {
        if (node.length > 0 && typeof node[0] === "object" && node[0] !== null) {
          const parsed = [];
          for (let i = 0; i < node.length; i++) {
            const tr = normalizeTrackObject(node[i]);
            if (tr) parsed.push(tr);
          }
          if (parsed.length > bestTracks.length) {
            bestTracks = parsed;
          }
        }
        for (let i = 0; i < node.length; i++) {
          walk(node[i], depth + 1, visited);
        }
        return;
      }

      inspectMeta(node);

      const metaKeys = ["dirinfo", "cdinfo", "detail", "playlist"];
      for (let i = 0; i < metaKeys.length; i++) {
        if (node[metaKeys[i]] && typeof node[metaKeys[i]] === "object") {
          inspectMeta(node[metaKeys[i]]);
        }
      }
      if (Array.isArray(node.cdlist) && node.cdlist[0]) {
        inspectMeta(node.cdlist[0]);
      }

      const listKeys = ["songlist", "songList", "songs", "tracks", "list"];
      for (let i = 0; i < listKeys.length; i++) {
        const arr = node[listKeys[i]];
        if (Array.isArray(arr) && arr.length > 0) {
          const parsed = arr.map(normalizeTrackObject).filter(Boolean);
          if (parsed.length > bestTracks.length) {
            bestTracks = parsed;
          }
        }
      }

      const keys = Object.keys(node);
      for (let i = 0; i < keys.length; i++) {
        const child = node[keys[i]];
        if (child && typeof child === "object") {
          walk(child, depth + 1, visited);
        }
      }
    }

    const visited = new Set();
    for (let i = 0; i < roots.length; i++) {
      walk(roots[i], 0, visited);
    }

    return {
      playlistId: playlistId,
      title: title,
      description: description || null,
      coverURL: coverURL,
      expectedTotalCount: expectedTotalCount,
      tracks: bestTracks
    };
  }

  function firstText(el, selectors) {
    if (!el || typeof el.querySelector !== "function") return "";
    for (let i = 0; i < selectors.length; i++) {
      const target = el.querySelector(selectors[i]);
      if (target) {
        const txt = decodeHTMLEntities(target.textContent || target.getAttribute("title") || "");
        if (txt) return txt;
      }
    }
    return "";
  }

  function splitArtistAndAlbum(descText) {
    const cleaned = decodeHTMLEntities(descText || "");
    if (!cleaned) return { artist: "", album: null };
    const separators = [" · ", "·", " - ", " / "];
    for (let i = 0; i < separators.length; i++) {
      const sep = separators[i];
      const idx = cleaned.indexOf(sep);
      if (idx > 0) {
        const left = cleaned.slice(0, idx).trim();
        const right = cleaned.slice(idx + sep.length).trim();
        if (left && right && sep !== " / ") {
          return { artist: left, album: right };
        }
      }
    }
    return { artist: cleaned, album: null };
  }

  function extractFromDOM(doc) {
    if (!doc || typeof doc.querySelector !== "function") {
      return { title: "", coverURL: null, tracks: [] };
    }

    let title = firstText(doc, [
      ".mod_info__title",
      ".album__name",
      ".data__name_txt",
      ".playlist_title",
      ".detail_layout__tit",
      "h1"
    ]);
    if (!title) {
      const ogTitle = doc.querySelector('meta[property="og:title"]');
      if (ogTitle && ogTitle.getAttribute) {
        title = decodeHTMLEntities(ogTitle.getAttribute("content") || "");
      }
    }
    if (!title && doc.title) {
      title = decodeHTMLEntities(doc.title);
    }
    title = title.replace(/\s*[-_]\s*QQ音乐.*$/i, "").trim();

    let coverURL = null;
    const coverSelectors = [
      ".album__cover img",
      ".data__photo",
      ".mod_info__cover img",
      ".detail_layout__pic img"
    ];
    for (let i = 0; i < coverSelectors.length; i++) {
      const img = doc.querySelector(coverSelectors[i]);
      if (img && img.getAttribute) {
        coverURL = normalizeCoverURL(img.getAttribute("src") || img.getAttribute("data-src") || "");
        if (coverURL) break;
      }
    }
    if (!coverURL) {
      const ogImg = doc.querySelector('meta[property="og:image"]');
      if (ogImg && ogImg.getAttribute) {
        coverURL = normalizeCoverURL(ogImg.getAttribute("content") || "");
      }
    }

    const rowSelectorGroups = [
      ".song_list__item, .qui_list__item, li[data-songid], li[data-mid], .songlist__item, [class*='song_list__item'], [class*='songlist__item']",
      "[class*='song_list'] li, [class*='songlist'] li, [class*='song_item']"
    ];

    let rows = [];
    for (let g = 0; g < rowSelectorGroups.length; g++) {
      const found = doc.querySelectorAll(rowSelectorGroups[g]);
      if (found && found.length > 0) {
        rows = found;
        break;
      }
    }

    const tracks = [];
    for (let i = 0; i < rows.length; i++) {
      const row = rows[i];
      const songTitle = firstText(row, [
        ".song_list__tit",
        ".qui_list__tit",
        ".songlist__songname_txt",
        "[class*='song_name']",
        "[class*='songname']",
        "[class*='tit']",
        "a[title]"
      ]);
      if (!songTitle) continue;

      let artist = firstText(row, [
        ".songlist__artist",
        "[class*='singer']",
        "[class*='artist']"
      ]);
      let album = firstText(row, [
        ".songlist__album",
        "[class*='album']"
      ]);

      if (!artist) {
        const desc = firstText(row, [
          ".song_list__desc",
          ".qui_list__desc",
          "[class*='desc']",
          "[class*='subtitle']"
        ]);
        const split = splitArtistAndAlbum(desc);
        artist = split.artist;
        if (!album && split.album) album = split.album;
      }

      let durationText = firstText(row, [
        ".songlist__time",
        "[class*='duration']",
        "[class*='time']"
      ]);
      if (!durationText && row.textContent) {
        const dm = String(row.textContent).match(/\b(\d{1,2}:\d{2})\b/);
        if (dm) durationText = dm[1];
      }

      const rawID = row.getAttribute
        ? (row.getAttribute("data-mid") || row.getAttribute("data-songid") || row.getAttribute("data-id"))
        : null;

      tracks.push({
        title: songTitle,
        artist: artist,
        album: album || null,
        duration: parseDuration(durationText),
        sourceTrackID: rawID && String(rawID).trim() ? String(rawID).trim() : null
      });
    }

    return {
      title: title,
      coverURL: coverURL,
      tracks: tracks
    };
  }

  function trackDedupKey(track) {
    const t = String(track.title || "").toLowerCase().replace(/\s+/g, "");
    const a = String(track.artist || "").toLowerCase().replace(/\s+/g, "");
    return t + "|" + a;
  }

  function mergeAndDeduplicate(primaryTracks, secondaryTracks) {
    const primary = Array.isArray(primaryTracks) ? primaryTracks : [];
    const secondary = Array.isArray(secondaryTracks) ? secondaryTracks : [];
    const base = primary.length >= secondary.length ? primary : secondary;
    const extra = primary.length >= secondary.length ? secondary : primary;

    const byKey = new Map();
    for (let i = 0; i < extra.length; i++) {
      const tr = extra[i];
      const key = trackDedupKey(tr);
      if (!byKey.has(key)) byKey.set(key, tr);
    }

    const merged = [];
    const seen = new Set();

    function pushTrack(raw) {
      if (!raw || !raw.title) return;
      const key = trackDedupKey(raw);
      if (seen.has(key)) return;
      seen.add(key);
      const supplement = byKey.get(key);
      merged.push({
        title: raw.title,
        artist: raw.artist || (supplement ? supplement.artist : ""),
        album: raw.album || (supplement ? supplement.album : null) || null,
        duration: raw.duration !== null && raw.duration !== undefined
          ? raw.duration
          : (supplement ? supplement.duration : null),
        sourceTrackID: raw.sourceTrackID || (supplement ? supplement.sourceTrackID : null) || null
      });
    }

    for (let i = 0; i < base.length; i++) pushTrack(base[i]);
    for (let i = 0; i < extra.length; i++) pushTrack(extra[i]);

    return merged;
  }

  function postToNative(win, payload) {
    try {
      if (
        win &&
        win.webkit &&
        win.webkit.messageHandlers &&
        win.webkit.messageHandlers.qqPlaylistBridge &&
        typeof win.webkit.messageHandlers.qqPlaylistBridge.postMessage === "function"
      ) {
        win.webkit.messageHandlers.qqPlaylistBridge.postMessage(payload);
      }
    } catch (_) {}
  }

  function clickSafeLoadMore(doc) {
    if (!doc || typeof doc.querySelectorAll !== "function") return false;
    const allowedLabels = ["加载更多", "查看更多", "展开更多", "展开全部"];
    const forbiddenTokens = ["打开", "下载", "App", "app", "客户端"];
    const nodes = doc.querySelectorAll("button, a, div[role='button'], span[role='button']");
    for (let i = 0; i < nodes.length; i++) {
      const el = nodes[i];
      const txt = decodeHTMLEntities(el.textContent || "");
      if (!txt || txt.length > 20) continue;
      if (forbiddenTokens.some(function (f) { return txt.indexOf(f) !== -1; })) continue;
      if (allowedLabels.some(function (a) { return txt === a || txt.indexOf(a) !== -1; })) {
        try {
          if (typeof el.click === "function") {
            el.click();
            return true;
          }
        } catch (_) {}
      }
    }
    return false;
  }

  function scrollContainers(win, doc) {
    try {
      if (win && typeof win.scrollBy === "function") {
        const step = Math.max(win.innerHeight || 600, 500);
        win.scrollBy(0, step);
      }
      if (doc && doc.documentElement) {
        doc.documentElement.scrollTop = doc.documentElement.scrollHeight;
      }
      if (doc && typeof doc.querySelectorAll === "function" && win && typeof win.getComputedStyle === "function") {
        const all = doc.querySelectorAll("div, section, ul, main");
        for (let i = 0; i < all.length; i++) {
          const el = all[i];
          if (el.scrollHeight > el.clientHeight + 40) {
            const overflowY = win.getComputedStyle(el).overflowY;
            if (overflowY === "auto" || overflowY === "scroll") {
              el.scrollTop = el.scrollHeight;
            }
          }
        }
      }
    } catch (_) {}
  }

  function delay(ms) {
    return new Promise(function (resolve) { setTimeout(resolve, ms); });
  }

  function extractURLPlaylistId(win) {
    try {
      if (!win || !win.location || !win.location.href) return null;
      const href = String(win.location.href);
      const m = href.match(/(?:disstid=|id=|playlist\/)(\d{5,15})/);
      return m ? m[1] : null;
    } catch (_) {
      return null;
    }
  }

  async function runExtraction(options) {
    const win = root;
    const doc = root.document;
    const opts = options || {};
    const maxSteps = typeof opts.maxSteps === "number" ? opts.maxSteps : 22;
    const stepDelayMs = typeof opts.stepDelayMs === "number" ? opts.stepDelayMs : 380;
    const stableLimit = typeof opts.stableLimit === "number" ? opts.stableLimit : 3;

    win.__playlistBridgeAbort = false;

    const initial = extractFromInitialData(win, doc);
    const urlId = extractURLPlaylistId(win);

    if (
      initial.tracks.length > 0 &&
      (initial.expectedTotalCount === null || initial.tracks.length >= initial.expectedTotalCount)
    ) {
      const domMeta = extractFromDOM(doc);
      const immediatePayload = {
        status: "success",
        source: "initialData",
        playlistId: initial.playlistId || urlId,
        title: initial.title || domMeta.title || "QQ Music Playlist",
        description: initial.description,
        coverURL: initial.coverURL || domMeta.coverURL,
        tracks: initial.tracks
      };
      postToNative(win, immediatePayload);
      return immediatePayload;
    }

    let bestDom = extractFromDOM(doc);
    let lastCount = bestDom.tracks.length;
    let stableSteps = 0;

    for (let step = 1; step <= maxSteps; step++) {
      if (win.__playlistBridgeAbort) break;

      clickSafeLoadMore(doc);
      scrollContainers(win, doc);
      await delay(stepDelayMs);

      if (win.__playlistBridgeAbort) break;

      const latestDom = extractFromDOM(doc);
      if (latestDom.tracks.length >= bestDom.tracks.length) {
        bestDom = latestDom;
      }

      const currentTracks = mergeAndDeduplicate(initial.tracks, bestDom.tracks);
      postToNative(win, {
        status: "progress",
        extractedCount: currentTracks.length,
        scrollStep: step
      });

      if (initial.expectedTotalCount !== null && currentTracks.length >= initial.expectedTotalCount) {
        break;
      }

      if (bestDom.tracks.length > lastCount) {
        lastCount = bestDom.tracks.length;
        stableSteps = 0;
      } else {
        stableSteps += 1;
        if (stableSteps >= stableLimit) {
          break;
        }
      }
    }

    const finalTracks = mergeAndDeduplicate(initial.tracks, bestDom.tracks);
    const source = finalTracks.length === 0
      ? "empty"
      : (initial.tracks.length >= bestDom.tracks.length && initial.tracks.length > 0 ? "initialData" : "dom");

    const finalPayload = {
      status: finalTracks.length > 0 ? "success" : "empty",
      source: source,
      playlistId: initial.playlistId || urlId,
      title: initial.title || bestDom.title || "QQ Music Playlist",
      description: initial.description,
      coverURL: initial.coverURL || bestDom.coverURL,
      tracks: finalTracks
    };
    postToNative(win, finalPayload);
    return finalPayload;
  }

  root.__playlistBridgeExtract = runExtraction;

  if (typeof module !== "undefined" && module.exports) {
    module.exports = {
      decodeHTMLEntities: decodeHTMLEntities,
      normalizeCoverURL: normalizeCoverURL,
      parseDuration: parseDuration,
      extractFromInitialData: extractFromInitialData,
      extractFromDOM: extractFromDOM,
      mergeAndDeduplicate: mergeAndDeduplicate,
      runExtraction: runExtraction
    };
  }
})(typeof window !== "undefined" ? window : globalThis);
