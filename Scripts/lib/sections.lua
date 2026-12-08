-- @noindex
-- Streaming texture features and section cuts for the ReapeZoom scripts.

local M = {}

----------------------------------------------------------------------
-- pure logic
----------------------------------------------------------------------

function M.new_state(sr)
  return {
    sr = sr, env = {},
    a1 = 1 - math.exp(-2 * math.pi * 200 / sr),
    a2 = 1 - math.exp(-2 * math.pi * 2500 / sr),
    lp1 = 0, lp2 = 0,
    block_energy = 0, block_count = 0, prev_level = 0, block_index = 0,
  }
end

function M.unit_features(state, buf, n)
  local lp1, lp2 = state.lp1, state.lp2
  local energy, count = state.block_energy, state.block_count
  local prev_level, block_index = state.prev_level, state.block_index
  local all, low, mid, high, crossings, hits, blocks = 0, 0, 0, 0, 0, 0, 0
  local previous
  for i = 1, n do
    -- Dart uses Int16 PCM: float-scale energy changes log(1 + energy).
    local s = buf[i] * 32768
    lp1 = lp1 + state.a1 * (s - lp1)
    lp2 = lp2 + state.a2 * (s - lp2)
    all = all + s * s
    low = low + lp1 * lp1
    mid = mid + (lp2 - lp1) * (lp2 - lp1)
    high = high + (s - lp2) * (s - lp2)
    if i > 1 and (s >= 0) ~= (previous >= 0) then crossings = crossings + 1 end
    previous = s

    energy = energy + s * s
    count = count + 1
    if count == 256 then
      local level = math.log(1 + energy / 256)
      local onset = block_index > 0 and math.max(0, level - prev_level) or 0
      hits = hits + onset
      state.env[#state.env + 1] = onset
      prev_level = level
      block_index = block_index + 1
      blocks = blocks + 1
      energy, count = 0, 0
    end
  end
  state.lp1, state.lp2 = lp1, lp2
  state.block_energy, state.block_count = energy, count
  state.prev_level, state.block_index = prev_level, block_index
  -- ponytail: completed-block hits can differ from Dart by one block at unit edges.
  local divisor = math.max(1, n)
  return {
    math.log(1 + all / divisor),
    math.log(1 + low / divisor),
    math.log(1 + mid / divisor),
    math.log(1 + high / divisor),
    crossings / divisor,
    hits / math.max(1, blocks),
  }
end

function M.window(unit_s, has_grid)
  return has_grid and math.max(1, math.ceil(6 / unit_s / 4)) * 4 or 4
end

local function standardize(features)
  local n = #features
  if n == 0 then return end
  for f = 1, #features[1] do
    local mean = 0
    for i = 1, n do mean = mean + features[i][f] end
    mean = mean / n
    local variance = 0
    for i = 1, n do
      local delta = features[i][f] - mean
      variance = variance + delta * delta
    end
    local sd = math.sqrt(variance / n)
    for i = 1, n do
      features[i][f] = sd == 0 and 0 or (features[i][f] - mean) / sd
    end
  end
end

local function normalized(vector)
  local sum, copy = 0, {}
  for i = 1, #vector do sum = sum + vector[i] ^ 2 end
  local norm = math.sqrt(sum)
  for i = 1, #vector do copy[i] = norm == 0 and 0 or vector[i] / norm end
  return copy
end

local function cosine_distance(a, b)
  local dot, aa, bb = 0, 0, 0
  for i = 1, #a do
    dot = dot + a[i] * b[i]
    aa, bb = aa + a[i] ^ 2, bb + b[i] ^ 2
  end
  if aa == 0 or bb == 0 then return 0 end
  return 1 - dot / math.sqrt(aa * bb)
end

function M.chroma(mags, binhz)
  local classes = {}
  for pc = 1, 12 do classes[pc] = 0 end
  for i = 1, #mags do
    local hz = (i - 1) * binhz
    if hz >= 80 and hz <= 5000 then
      local pc = (math.floor(12 * math.log(hz / 261.6256, 2) + 0.5) % 12) + 1
      classes[pc] = classes[pc] + mags[i] ^ 2
    end
  end
  return classes
end

-- Candidate texture and harmony changes, strongest first and at least a window apart.
-- ponytail: chroma covers harmony; a change with the same texture AND the same
-- chord set can still be missed, mark that one by ear.
function M.cuts(features, has_grid, window, chroma, chroma_weight)
  window = window or 4
  local n = #features
  if n < 2 * window + 1 then return {} end

  standardize(features)

  -- k stays zero-based: boundary k has exactly k units before it.
  local novelty = {}
  for k = 0, n - 1 do novelty[k] = 0 end
  for k = window, n - window do
    local d = 0
    for f = 1, #features[1] do
      local before, after = 0, 0
      for j = 0, window - 1 do
        before = before + features[k - j][f]
        after = after + features[k + j + 1][f]
      end
      d = d + ((after - before) / window) ^ 2
    end
    novelty[k] = math.sqrt(d)
  end
  if chroma then
    -- ponytail: calibration knob, tuned by ear on real songs
    chroma_weight = chroma_weight or 1.0
    local vectors, harmonic = {}, {}
    for i = 1, n do vectors[i] = normalized(chroma[i]) end
    for k = window, n - window do
      local before, after = {}, {}
      for pc = 1, 12 do
        before[pc], after[pc] = 0, 0
        for j = 0, window - 1 do
          before[pc] = before[pc] + vectors[k - j][pc]
          after[pc] = after[pc] + vectors[k + j + 1][pc]
        end
      end
      harmonic[k] = cosine_distance(before, after)
    end
    for _, values in ipairs({novelty, harmonic}) do
      local mean, count = 0, n - 2 * window + 1
      for k = window, n - window do mean = mean + values[k] end
      mean = mean / count
      local variance = 0
      for k = window, n - window do variance = variance + (values[k] - mean) ^ 2 end
      local sd = math.sqrt(variance / count)
      for k = window, n - window do
        values[k] = sd == 0 and 0 or (values[k] - mean) / sd
      end
    end
    for k = 0, n - 1 do
      novelty[k] = k >= window and k <= n - window
        and novelty[k] + chroma_weight * harmonic[k] or -math.huge
    end
  end
  if has_grid then
    -- Peaks only: a change's wide slopes would outvote its phase.
    local phase_score = { [0] = 0, 0, 0, 0 }
    for k = 1, n - 2 do
      if novelty[k] ~= -math.huge
          and novelty[k] >= novelty[k - 1] and novelty[k] >= novelty[k + 1] then
        phase_score[k % 4] = phase_score[k % 4] + novelty[k]
      end
    end
    local phase = 0
    for p = 1, 3 do
      if phase_score[p] > phase_score[phase] then phase = p end
    end
    for k = 0, n - 1 do
      if k % 4 ~= phase and novelty[k] ~= -math.huge then
        novelty[k] = novelty[k] * 0.6
      end
    end
  end

  local mean, scored_count = 0, n - 2 * window + 1
  for k = window, n - window do mean = mean + novelty[k] end
  mean = mean / scored_count
  local variance = 0
  for k = window, n - window do
    local delta = novelty[k] - mean
    variance = variance + delta * delta
  end
  local sd = math.sqrt(variance / scored_count)
  local peaks = {}
  for k = window, n - window do
    if novelty[k] >= novelty[k - 1]
        and (k + 1 >= n or novelty[k] >= novelty[k + 1]) then
      peaks[#peaks + 1] = k
    end
  end
  table.sort(peaks, function(a, b) return novelty[b] < novelty[a] end)
  local picked = {}
  for _, k in ipairs(peaks) do
    local spaced = true
    for _, cut in ipairs(picked) do
      if math.abs(cut.unit - k) < window then spaced = false; break end
    end
    if spaced then
      picked[#picked + 1] = {
        unit = k,
        strength = sd == 0 and 0 or (novelty[k] - mean) / sd,
      }
    end
  end
  return picked
end

function M.top(cuts, n)
  local units = {}
  for i = 1, math.min(n, #cuts) do units[i] = cuts[i].unit end
  table.sort(units)
  return units
end

function M.count(cuts, n_sections)
  if n_sections > 1 then return math.min(n_sections - 1, #cuts) end
  local count = 0
  for _, cut in ipairs(cuts) do
    if cut.strength >= 0.5 then count = count + 1 end
  end
  return count
end

-- ponytail: strongest onset, not a downbeat tracker; a loud fill just before the
-- downbeat can win. Upgrade: weight the low band (kick) or use lib/tempo.lua beats.
function M.snap(env, sr, t, radius_s)
  if #env == 0 then return t end
  local b = math.floor(t * sr / 256) + 1
  local r = math.floor(radius_s * sr / 256)
  local best
  for i = math.max(1, b - r), math.min(#env, b + r) do
    if not best or env[i] > env[best]
        or (env[i] == env[best] and math.abs(i - b) < math.abs(best - b)) then
      best = i
    end
  end
  return best and (best - 1) * 256 / sr or t
end

function M.labels(features, chroma, units, ratio)
  -- ponytail: calibration knob
  ratio = ratio or 0.6
  if #units == 0 then return {"A"} end
  local texture = {}
  for i, row in ipairs(features) do
    texture[i] = {}
    for f, value in ipairs(row) do texture[i][f] = value end
  end
  standardize(texture)
  local sections, first = {}, 1
  for i = 1, #units + 1 do
    local last = units[i] or #features
    local tex, ch = {}, {}
    for f = 1, #features[1] do tex[f] = 0 end
    for pc = 1, 12 do ch[pc] = 0 end
    for j = first, last do
      for f = 1, #tex do tex[f] = tex[f] + texture[j][f] end
      if chroma then
        local vector = normalized(chroma[j])
        for pc = 1, 12 do ch[pc] = ch[pc] + vector[pc] end
      end
    end
    for f = 1, #tex do tex[f] = tex[f] / (last - first + 1) end
    sections[i] = {tex = tex, ch = normalized(ch)}
    first = last + 1
  end
  local function distance(i, j)
    local a, b, sum = sections[i], sections[j], 0
    for f = 1, #a.tex do sum = sum + (a.tex[f] - b.tex[f]) ^ 2 end
    return math.sqrt(sum / #a.tex) + (chroma and cosine_distance(a.ch, b.ch) or 0)
  end
  local distances = {}
  for i = 1, #sections do
    for j = i + 1, #sections do distances[#distances + 1] = distance(i, j) end
  end
  table.sort(distances)
  local middle = (#distances + 1) // 2
  local median = #distances % 2 == 1 and distances[middle]
    or (distances[middle] + distances[middle + 1]) / 2
  local threshold = ratio * median
  local labels, representatives = {}, {}
  for i = 1, #sections do
    local closest, best = nil, math.huge
    for label, member in ipairs(representatives) do
      local d = distance(i, member)
      if d < best then closest, best = label, d end
    end
    if best >= threshold then
      representatives[#representatives + 1] = i
      closest = #representatives
    end
    labels[i] = closest <= 26 and string.char(64 + closest) or tostring(closest)
  end
  return labels
end

local function trim(text)
  return text:match("^%s*(.-)%s*$")
end

function M.parse_map(text)
  text = trim(text)
  if text == "" then return {kind = "auto"} end
  if text:find("=", 1, true) then
    local map = {}
    for pair in text:gmatch("[^,]+") do
      local key, value = pair:match("^(.-)=(.*)$")
      if key then
        key, value = trim(key):upper(), trim(value)
        if key ~= "" and value ~= "" then map[key] = value end
      end
    end
    return {kind = "rename", map = map}
  end
  local names = {}
  for entry in text:gmatch("[^,]+") do
    local name = trim(entry)
    if name ~= "" then names[#names + 1] = name end
  end
  return {kind = "list", names = names}
end

function M.region_names(spec, labels)
  local names, counts = {}, {}
  for i, label in ipairs(labels) do
    counts[label] = (counts[label] or 0) + 1
    if spec.kind == "list" then
      names[i] = spec.names[i] or ("%02d"):format(i)
    elseif spec.kind == "rename" and spec.map[label] then
      names[i] = spec.map[label] .. " " .. counts[label]
    else
      names[i] = label .. counts[label]
    end
  end
  return names
end

function M.plan(cuts, rows, chroma, spec, span_s)
  -- Not count(cuts, #names): count treats 1 as "no map", but one name means one part.
  -- Bound auto merging to one part per 40 s in either analysis mode.
  local minimum = math.min(#cuts, math.max(0, math.ceil(span_s / 40) - 1))
  local units = M.top(cuts, spec.kind == "list"
    and math.min(#spec.names - 1, #cuts) or math.max(minimum, M.count(cuts, 0)))
  if spec.kind ~= "list" then
    for _ = 1, 3 do
      local labels, removable, kept = M.labels(rows, chroma, units), {}, {}
      for i, unit in ipairs(units) do
        if labels[i] == labels[i + 1] then removable[unit] = true end
      end
      -- Relabeling can cascade: remove weakest matching cuts only down to the floor.
      local remaining = #units
      for i = #cuts, 1, -1 do
        local unit = cuts[i].unit
        if removable[unit] and remaining > minimum then
          remaining = remaining - 1
        else
          removable[unit] = nil
        end
      end
      for _, unit in ipairs(units) do
        if not removable[unit] then kept[#kept + 1] = unit end
      end
      if #kept == #units then break end
      units = kept
    end
  end
  local labels = M.labels(rows, chroma, units)
  return units, labels, M.region_names(spec, labels)
end

-- GUID ownership survives renumbering; legacy numbers require the old generated name.
function M.owns_region(entry, region, from, to)
  return region.isrgn and region.s >= from - 1e-6 and region.e <= to + 1e-6
    and ((tonumber(entry) ~= nil and tonumber(entry) == region.number
      and region.name:match("^[A-Z]%d+$") ~= nil)
      or (tonumber(entry) == nil and entry == region.guid))
end

----------------------------------------------------------------------
-- self-check
----------------------------------------------------------------------

function M.selftest()
  local owned = {isrgn = true, s = 10, e = 20, number = 7, name = "Verse 1", guid = "{abc}"}
  assert(M.owns_region("{abc}", owned, 10, 20), "GUID ownership ignores names and numbers")
  assert(not M.owns_region("7", owned, 10, 20), "legacy ownership protects renamed regions")
  owned.name = "A2"
  assert(M.owns_region("7", owned, 10, 20), "legacy generated region is owned")
  assert(not M.owns_region("8", owned, 10, 20)
    and not M.owns_region("{other}", owned, 10, 20), "ownership must match identity")
  assert(not M.owns_region("{abc}", owned, 11, 20)
    and not M.owns_region("7", owned, 10, 19), "only delete inside the span")
  owned.isrgn = false
  assert(not M.owns_region("{abc}", owned, 10, 20)
    and not M.owns_region("7", owned, 10, 20), "never delete markers")
  assert(M.window(2, true) == 4 and M.window(2, false) == 4
    and M.window(0.5, true) == 12, "section windows must span whole four-bar phrases")

  local rate, seed = 22050, 7
  local state, rows, buf = M.new_state(rate), {}, {}
  local bar_samples = 2 * rate
  for bar = 0, 47 do
    for j = 1, bar_samples do
      local i = bar * bar_samples + j - 1
      local sample
      if bar >= 16 and bar < 32 then
        seed = (seed * 1103515245 + 12345) % 2147483648
        local amplitude = i % (rate // 2) < 800 and 20000 or 6000
        local noise = (seed / 2147483648 * 2 - 1) * amplitude
        sample = noise < 0 and math.ceil(noise) or math.floor(noise)
      else
        local tone = math.sin(2 * math.pi * 220 * i / rate) * 1500
        sample = tone < 0 and math.ceil(tone - 0.5) or math.floor(tone + 0.5)
      end
      buf[j] = sample / 32768
    end
    rows[#rows + 1] = M.unit_features(state, buf, bar_samples)
  end
  local cuts = M.cuts(rows, true, M.window(2, true))
  local top = M.top(cuts, 2)
  assert(#top == 2 and top[1] == 16 and top[2] == 32,
    "quiet/loud/quiet transitions must be at units 16 and 32")
  assert(cuts[1].strength > 1, "strongest section cut must exceed one standard deviation")
  assert(M.count(cuts, 3) == 2, "three sections must select two cuts")
  assert(M.count(cuts, 0) >= 2, "automatic count must include both texture changes")
  local short = {}
  for i = 1, 8 do short[i] = rows[i] end
  assert(#M.cuts(short, true) == 0, "eight units are too short for a four-unit window")
  local example = { { unit = 1, strength = 0.6 }, { unit = 9, strength = 0.4 } }
  assert(M.count(example, 0) == 1, "automatic count must use the 0.5 strength threshold")
  assert(M.count(example, 5) == 2, "requested count must be capped at available cuts")
  local function same(actual, expected, message)
    assert(#actual == #expected, message)
    for i = 1, #expected do assert(actual[i] == expected[i], message) end
  end
  local function noise()
    seed = (seed * 1103515245 + 12345) % 2147483648
    return (seed / 2147483648 * 2 - 1) * 0.05
  end
  local function chord(pcs)
    local row = {}
    for pc = 1, 12 do row[pc] = 0.05 + noise() end
    for _, pc in ipairs(pcs) do row[pc] = 1 + noise() end
    return row
  end

  -- a: FFT bins use bin zero for DC, and pitch classes start at C.
  local mags, binhz = {}, rate / 4096
  for i = 1, 2049 do mags[i] = 0 end
  for _, example_pitch in ipairs({{440, 10}, {261.63, 1}, {40, 0}, {6000, 0}}) do
    local bin = math.floor(example_pitch[1] / binhz + 0.5) + 1
    mags[bin] = 3
    local classes = M.chroma(mags, binhz)
    local best = 1
    for pc = 2, 12 do if classes[pc] > classes[best] then best = pc end end
    if example_pitch[2] == 0 then
      for pc = 1, 12 do assert(classes[pc] == 0, "a: out-of-band bins must be ignored") end
    else
      assert(best == example_pitch[2] and classes[best] == 9,
        "a: chroma must use the correct pitch class and unnormalized power")
    end
    mags[bin] = 0
  end

  -- b: texture alone cannot reliably find a harmony-only change.
  local function harmony_rows()
    seed = 17
    local texture, harmony = {}, {}
    for unit = 0, 47 do
      texture[unit + 1] = {}
      for f = 1, 6 do texture[unit + 1][f] = 1 + noise() end
      harmony[unit + 1] = chord(unit >= 16 and unit < 32 and {6, 10, 1} or {1, 5, 8})
    end
    return texture, harmony
  end
  local texture, harmony = harmony_rows()
  same(M.top(M.cuts(texture, true, 4, harmony), 2), {16, 32},
    "b: chroma must find both harmony-only changes")
  texture = harmony_rows()
  local texture_top = M.top(M.cuts(texture, true, 4), 2)
  assert(not (#texture_top == 2 and texture_top[1] == 16 and texture_top[2] == 32),
    "b: texture noise must not masquerade as the harmony changes")

  -- c: boundary 13 has exactly thirteen rows before it, with no ramp.
  texture = {}
  for unit = 0, 29 do
    texture[unit + 1] = {}
    for f = 1, 6 do texture[unit + 1][f] = (unit < 13 and 0 or 3) + noise() end
  end
  same(M.top(M.cuts(texture, false, 4), 1), {13}, "c: step boundary must be zero-based")

  -- d: onset storage spans calls, and snapping chooses strength before proximity.
  local streaming = M.new_state(rate)
  local samples = {}
  for i = 1, 256 do samples[i] = 0.5 end
  M.unit_features(streaming, samples, 128)
  assert(streaming.sr == rate and #streaming.env == 0, "d: partial blocks must wait")
  M.unit_features(streaming, samples, 128)
  assert(#streaming.env == 1 and streaming.env[1] == 0, "d: first onset must be zero")
  for i = 1, 256 do samples[i] = 1 end
  local onset_row = M.unit_features(streaming, samples, 256)
  assert(#streaming.env == 2 and streaming.env[2] > 0
    and streaming.env[2] == onset_row[6], "d: envelope must retain the completed onset")
  local env, snap_rate = {}, 25600
  for i = 1, 220 do env[i] = 0 end
  env[200], env[190] = 5, 3
  local function block_time(b) return (b - 1) * 256 / snap_rate end
  assert(M.snap(env, snap_rate, block_time(195), 0.06) == block_time(200),
    "d: strongest onset in radius must win")
  assert(M.snap(env, snap_rate, block_time(194), 0.04) == block_time(190),
    "d: onset outside radius must be excluded")
  env[200] = 3
  assert(M.snap(env, snap_rate, block_time(194), 0.06) == block_time(190),
    "d: tied onsets must prefer the nearest block")
  assert(M.snap({}, snap_rate, 1.23, 0.1) == 1.23, "d: empty envelope must preserve time")

  -- e: repeated sections get the first matching label, regardless of call order.
  texture, harmony = {}, {}
  local pattern, chords = {1, 2, 1, 2, 3}, {{1, 5, 8}, {6, 10, 1}, {8, 12, 3}}
  for _, section in ipairs(pattern) do
    for _ = 1, 8 do
      local row = {}
      for f = 1, 6 do row[f] = section * f + noise() end
      texture[#texture + 1], harmony[#harmony + 1] = row, chord(chords[section])
    end
  end
  local units, expected = {8, 16, 24, 32}, {"A", "B", "A", "B", "C"}
  local original = texture[1][1]
  same(M.labels(texture, harmony, units), expected, "e: repeated sections must share labels")
  assert(texture[1][1] == original, "e: labels must not mutate texture")
  same(M.labels(texture, nil, units), expected, "e: texture-only labels must work")
  M.cuts(texture, true, 4, harmony)
  same(M.labels(texture, harmony, units), expected, "e: labels must be call-order independent")
  same(M.labels(texture, harmony, {}), {"A"}, "e: one section must be A")

  -- f: parsing and occurrence numbering are independent of display names.
  local auto = M.parse_map("  ")
  assert(auto.kind == "auto", "f: blank map must be automatic")
  same(M.region_names(auto, expected), {"A1", "B1", "A2", "B2", "C1"},
    "f: auto names must count occurrences")
  local rename = M.parse_map("a=Verse, B = Chorus")
  assert(rename.kind == "rename" and rename.map.A == "Verse" and rename.map.B == "Chorus",
    "f: rename map must trim and uppercase keys")
  same(M.region_names(rename, expected), {"Verse 1", "Chorus 1", "Verse 2", "Chorus 2", "C1"},
    "f: renamed labels must count occurrences and fall back to auto")
  local list = M.parse_map("Intro, Verse")
  assert(list.kind == "list", "f: names without equals must be a list")
  same(M.region_names(list, {"A", "B", "C"}), {"Intro", "Verse", "03"},
    "f: list names must fall back to padded indices")
  same(M.parse_map(" , Intro, , Verse, ").names, {"Intro", "Verse"},
    "f: empty list entries must be skipped")
  local sparse = M.parse_map(" =Skip, A= , , b = Chorus, invalid")
  assert(sparse.map.B == "Chorus" and sparse.map.A == nil and sparse.map[""] == nil,
    "f: empty rename pairs must be skipped")

  -- g: adjacent X X Y parts merge automatically, but an explicit list keeps cuts.
  texture, harmony = {}, {}
  for unit = 1, 24 do
    local section, row = unit <= 16 and 1 or 2, {}
    for f = 1, 6 do row[f] = section * f + noise() end
    texture[unit], harmony[unit] = row, chord(chords[section])
  end
  local strong = {{unit = 8, strength = 2}, {unit = 16, strength = 1.5}}
  local before = {}
  for i, row in ipairs(texture) do
    before[i] = {}
    for f, value in ipairs(row) do before[i][f] = value end
  end
  local planned, labels, names = M.plan(strong, texture, harmony, {kind = "auto"}, 48)
  same(planned, {16}, "g: automatic plan must drop the false cut between X and X")
  same(labels, {"A", "B"}, "g: merged plan must recompute labels")
  same(names, {"A1", "B1"}, "g: merged plan must name the kept parts")
  planned = M.plan(strong, texture, harmony,
    {kind = "list", names = {"Intro", "Verse", "Chorus"}}, 48)
  same(planned, {8, 16}, "g: explicit list must keep both strong cuts")
  planned = M.plan(strong, texture, harmony, {kind = "list", names = {"Song"}}, 48)
  same(planned, {}, "g: a one-name list is one part, not automatic")
  for i, row in ipairs(texture) do same(row, before[i], "g: plan must not mutate rows") end
  -- h: similar middle sections plus distinct bookends used to collapse to 2-3 parts.
  local mastered, candidates = {}, {}
  local levels, boundaries = {-3, 0, 0.05, -0.05, 0.03, 0, 3}, {8, 24, 40, 56, 72, 92}
  local section = 1
  for unit = 1, 100 do
    if unit > (boundaries[section] or 100) then section = section + 1 end
    mastered[unit] = {levels[section], levels[section] * 2}
  end
  for i, unit in ipairs(boundaries) do candidates[i] = {unit = unit, strength = 2 - i / 10} end
  planned = M.plan(candidates, mastered, nil, auto, 200)
  assert(#planned + 1 == 5, "h: mastered audio must retain at least one region per 40 seconds")
  local renamed = M.plan(candidates, mastered, nil, rename, 200)
  same(renamed, planned, "h: rename mode must use the same bounded merge")
  planned = M.plan(candidates, mastered, nil, list, 200)
  same(planned, {8}, "h: explicit list must bypass the automatic minimum")
  for _, cut in ipairs(candidates) do cut.strength = 0.1 end
  planned = M.plan(candidates, mastered, nil, auto, 200)
  assert(#planned + 1 == 5, "h: weak candidates must still supply the automatic minimum")
  local grid_rows, grid_cuts = {}, {}
  for i = 1, #mastered * 8 do grid_rows[i] = mastered[math.ceil(i / 8)] end
  for i, cut in ipairs(candidates) do
    grid_cuts[i] = {unit = cut.unit * 8, strength = cut.strength}
  end
  local grid_plan = M.plan(grid_cuts, grid_rows, nil, auto, 200)
  assert(#grid_plan == #planned, "h: eight times more grid rows for the same span must keep the same floor")
  planned = M.plan(candidates, mastered, nil, auto, 400)
  same(planned, boundaries, "h: time-based minimum must cap at available peaks")
  return true
end

if not reaper then
  assert(M.selftest())
  print("ok")
end

return M
