-- @noindex
-- Part of the ReapeZoom package. See the main script for metadata.
--
-- Finds where a song's texture or harmony changes, makes a region per part,
-- and labels parts that sound alike A, B, C.

local EXT = "ReapeZoom"
local BATCH = reaper.GetExtState(EXT, "batch") == "1"

local function MB(msg, title, kind)
  if not BATCH then return reaper.MB(msg, title, kind) end
  local _, proj = reaper.EnumProjects(-1)
  local log = io.open((proj:match("^(.*)[/\\]") or ".") .. "/reapezoom-batch.log", "a")
  if log then log:write(("[%s]\n%s\n\n"):format(title, msg)); log:close() end
  return 1
end

local SR, UNIT_S, FFT, SNAP_S, CHUNK_S = 22050, 2.0, 4096, 1.0, 0.05

local function require_lib(name)
  local dir = ({ reaper.get_action_context() })[2]:match("^(.*)[/\\]")
  local path = dir .. "/lib/" .. name
  local fh = io.open(path, "r")
  if not fh then
    reaper.MB(("Missing library:\n%s\n\nReinstall ReapeZoom via ReaPack, or if you are running " ..
      "from a symlink, make sure it points at the whole Scripts folder rather than a single file.")
      :format(path), "ReapeZoom", 0)
    return nil
  end
  fh:close()
  -- A mismatched or half-written library can load and return something that is
  -- not a module. Truthiness alone lets that through, and the failure then
  -- surfaces much later as "attempt to index a boolean" -- inside an undo
  -- block, in the worst case, leaving it unclosed.
  local ok, mod = pcall(dofile, path)
  if not ok or type(mod) ~= "table" then
    reaper.MB(("Library failed to load:\n%s\n\n%s\n\nReinstall ReapeZoom via ReaPack.")
      :format(path, ok and "It did not return a module." or tostring(mod)), "ReapeZoom", 0)
    return nil
  end
  return mod
end

local sections = require_lib("sections.lua")
if not sections then return end

local structure = require_lib("structure.lua")
if not structure then return end

-- Only replace regions this action owns, inside the processed span.
local function clear_own_regions(from, to)
  local _, csv = reaper.GetProjExtState(0, EXT, "sections")
  local removed, kept = 0, {}
  for entry in csv:gmatch("[^,]+") do
    local number = tonumber(entry)
    local handle
    if number then
      local i = 0
      while true do
        local candidate = reaper.GetRegionOrMarker(0, i, "")
        if not candidate then break end
        if reaper.GetRegionOrMarkerInfo_Value(0, candidate, "B_ISREGION") ~= 0
          and reaper.GetRegionOrMarkerInfo_Value(0, candidate, "I_NUMBER") == number then
          handle = candidate; break
        end
        i = i + 1
      end
    else
      handle = reaper.GetRegionOrMarker(0, -1, entry)
    end
    if handle then
      local _, name = reaper.GetSetRegionOrMarkerInfo_String(0, handle, "P_NAME", "", false)
      local _, guid = reaper.GetSetRegionOrMarkerInfo_String(0, handle, "GUID", "", false)
      local region = {isrgn = reaper.GetRegionOrMarkerInfo_Value(0, handle, "B_ISREGION") ~= 0,
        s = reaper.GetRegionOrMarkerInfo_Value(0, handle, "D_STARTPOS"),
        e = reaper.GetRegionOrMarkerInfo_Value(0, handle, "D_ENDPOS"),
        number = reaper.GetRegionOrMarkerInfo_Value(0, handle, "I_NUMBER"), name = name, guid = guid}
      if sections.owns_region(entry, region, from, to) then
        reaper.DeleteProjectMarker(0, region.number, true)
        removed = removed + 1
      elseif region.isrgn then
        kept[#kept + 1] = entry
      end
    end
  end
  reaper.SetProjExtState(0, EXT, "sections", table.concat(kept, ","))
  return removed, kept
end

local function owned_songs()
  local _, csv = reaper.GetProjExtState(0, EXT, "regions")
  local owned, songs = {}, {}
  for id in csv:gmatch("%d+") do owned[tonumber(id)] = true end
  local i = 0
  while true do
    local ok, isrgn, s, e, name, id = reaper.EnumProjectMarkers3(0, i)
    if ok == 0 then break end
    if isrgn and owned[id] then songs[#songs + 1] = {s = s, e = e, name = name, id = id} end
    i = i + 1
  end
  table.sort(songs, function(a, b) return a.s < b.s end)
  return songs
end

if reaper.CountSelectedMediaItems(0) == 0 then
  MB("Select the song item(s) first.", "Find sections", 0)
  return
end

local _, project_grid = reaper.GetProjExtState(0, EXT, "secGrid")
local has_grid = project_grid == "y" or reaper.GetExtState(EXT, "secGrid") == "y"
local songs, spans, jobs = owned_songs(), {}, {}
local function add_span(take, item_pos, s, e, name, song)
  local span = {take = take, item_pos = item_pos,
    s = s, e = e, name = name, song = song, unit_starts = {}, unit_ends = {}}
  spans[#spans + 1] = span
  if has_grid then
    local measure = select(2, reaper.TimeMap2_timeToBeats(0, s))
    while true do
      local a = reaper.TimeMap2_beatsToTime(0, 0, measure)
      local b = reaper.TimeMap2_beatsToTime(0, 0, measure + 1)
      if b <= a then error("Project measures do not advance in time.") end
      if b > e + 1e-6 then break end
      if a >= s - 1e-6 then
        span.unit_starts[#span.unit_starts + 1] = math.max(s, a)
        span.unit_ends[#span.unit_ends + 1] = math.min(e, b)
      end
      measure = measure + 1
    end
  else
    for i = 0, math.floor((e - s) / UNIT_S) - 1 do
      span.unit_starts[#span.unit_starts + 1] = s + i * UNIT_S
      span.unit_ends[#span.unit_ends + 1] = s + (i + 1) * UNIT_S
    end
  end
  local length = has_grid and #span.unit_starts > 0
    and span.unit_ends[1] - span.unit_starts[1] or UNIT_S
  span.window = sections.window(length, has_grid)
  local _, previous = reaper.GetProjExtState(0, EXT, "secMap:" .. name)
  span.map_text = BATCH and reaper.GetExtState(EXT, "secMap") or previous
  local structure_mode = has_grid and sections.parse_map(span.map_text).kind ~= "list"
  span.structure_mode = structure_mode
  if #span.unit_starts < (structure_mode and 1 or 2 * span.window + 1) then
    span.note = "too short"
  else
    span.rows, span.chroma, span.units, span.state = {}, {}, {}, sections.new_state(SR)
    span.stream_start, span.next_unit = s, 1
    jobs[#jobs + 1] = span
  end
end

for i = 0, reaper.CountSelectedMediaItems(0) - 1 do
  local item = reaper.GetSelectedMediaItem(0, i)
  local take = reaper.GetActiveTake(item)
  if take and not reaper.TakeIsMIDI(take) then
    local s = reaper.GetMediaItemInfo_Value(item, "D_POSITION")
    local e = s + reaper.GetMediaItemInfo_Value(item, "D_LENGTH")
    local found = false
    for _, song in ipairs(songs) do
      if song.s >= s - 1e-6 and song.e <= e + 1e-6 then
        add_span(take, s, song.s, song.e, song.name, true)
        found = true
      end
    end
    if not found then add_span(take, s, s, e, reaper.GetTakeName(take), false) end
  end
end

local hann = {}
for i = 1, FFT do hann[i] = 0.5 - 0.5 * math.cos(2 * math.pi * (i - 1) / (FFT - 1)) end
local frame = reaper.new_array(FFT)
local job_index, active, window_open = 1, nil, false

local function close_accessor()
  if active and active.acc then
    reaper.DestroyAudioAccessor(active.acc)
    active.acc = nil
  end
end

local function close_progress()
  if window_open then gfx.quit(); window_open = false end
end

local function read_unit(span, a, b, warmup)
  local first = math.floor((a - span.stream_start) * SR + 0.5)
  local last = math.floor((b - span.stream_start) * SR + 0.5)
  local n = last - first
  local buf, mono = reaper.new_array(n * 2), {}
  -- Take accessor time is item-relative: an item at 5 s measured an accessor start of 0.
  local t_project = span.stream_start + first / SR
  -- ponytail: one accessor read per unit; very long bars can exceed the defer time budget.
  local ok = reaper.GetAudioAccessorSamples(span.acc, SR, 2,
    t_project - span.item_pos + span.acc_start, n, buf)
  if ok < 0 then error("Could not read audio for " .. span.name) end
  -- Requesting one channel from stereo returns LEFT, so request two and average to mono.
  for i = 1, n do mono[i] = (buf[2 * i - 1] + buf[2 * i]) * 0.5 end
  local row = sections.unit_features(span.state, mono, n)
  if warmup then return end
  local chroma, structure_chroma, timbre = {}, {}, {}
  for pc = 1, 12 do chroma[pc], structure_chroma[pc], timbre[pc] = 0, 0, 0 end
  for offset = 0, n - FFT, has_grid and FFT // 2 or FFT do
    for i = 1, FFT do frame[i] = mono[offset + i] * hann[i] end
    frame.fft_real(FFT, true)
    local mags = {[1] = 0}
    -- Real FFT bin k>=1 is [2k+1],[2k+2], DC is [1]; its 2x magnitude scale cancels in normalized chroma.
    for k = 1, FFT // 2 - 1 do
      mags[k + 1] = math.sqrt(frame[2 * k + 1] ^ 2 + frame[2 * k + 2] ^ 2)
    end
    local vector = sections.chroma(mags, SR / FFT)
    local tone = has_grid and structure.timbre(mags, SR / FFT)
    for pc = 1, 12 do
      if offset % FFT == 0 then chroma[pc] = chroma[pc] + vector[pc] end
      structure_chroma[pc] = structure_chroma[pc] + vector[pc]
      if tone then timbre[pc] = timbre[pc] + tone[pc] end
    end
  end
  span.rows[#span.rows + 1], span.chroma[#span.chroma + 1] = row, chroma
  span.units[#span.units + 1] = {texture = row, chroma = structure_chroma, timbre = timbre}
end

-- Both the deferred UI and the headless runner use this same bounded step.
local function step()
  local started = reaper.time_precise()
  repeat
    active = jobs[job_index]
    if not active then return true end
    if not active.acc then
      active.acc = reaper.CreateTakeAudioAccessor(active.take)
      if not active.acc then error("Could not create audio accessor for " .. active.name) end
      active.acc_start = reaper.GetAudioAccessorStartTime(active.acc)
      if active.unit_starts[1] > active.stream_start then
        read_unit(active, active.stream_start, active.unit_starts[1], true)
        return false
      end
    end
    local i = active.next_unit
    read_unit(active, active.unit_starts[i], active.unit_ends[i], false)
    active.next_unit = i + 1
    if i == #active.unit_starts then
      close_accessor()
      job_index = job_index + 1
    end
  until reaper.time_precise() - started >= CHUNK_S
  return job_index > #jobs
end

local function clock(t)
  local seconds = math.floor(t)
  return ("%d:%02d"):format(seconds // 60, seconds % 60)
end

local function decide(span)
  local result
  local function analyse()
    if not result then
      local started = reaper.time_precise()
      result = structure.analyse(span.units, {bars = true,
        unit_s = span.unit_ends[1] - span.unit_starts[1]})
      if BATCH then MB(("structure: %d units, %.0f ms"):format(#span.units,
        (reaper.time_precise() - started) * 1000), "Find sections", 0) end
    end
    return result
  end
  local cuts, auto_labels
  local function old_plan()
    local copy = {}
    for i, row in ipairs(span.rows) do copy[i] = {table.unpack(row)} end
    cuts = sections.cuts(copy, has_grid, span.window, span.chroma)
    local ignored
    ignored, auto_labels = sections.plan(cuts, span.rows, span.chroma, {kind = "auto"}, span.e - span.s)
  end
  local text = span.map_text
  if not BATCH then
    local caption
    if span.structure_mode then
      local guesses, seen = {}, {}
      for _, section in ipairs(analyse().sections) do
        if not seen[section.label] then
          guesses[#guesses + 1] = section.label .. "=" .. section.name:gsub(" %d+$", "")
          seen[section.label] = true
        end
      end
      caption = "Found " .. table.concat(guesses, " ") .. ". Rename (B=Riff) or blank"
    else
      old_plan()
      caption = ("Found %s. Song map (blank = letters / A=Verse / a list)")
        :format(table.concat(auto_labels, " "))
    end
    -- Captions split on commas; separator=\n preserves commas in the map field.
    local got
    got, text = reaper.GetUserInputs("Find sections: " .. span.name, 1,
      caption .. ",extrawidth=300,separator=\n", text)
    if not got then span.note = "skipped"; return end
  end
  local spec = sections.parse_map(text)
  span.map_text, span.spec = text, spec
  if has_grid and spec.kind ~= "list" then
    local found = analyse()
    local counts = {}
    span.section_regions, span.parts = {}, {}
    local function bounds(segment)
      return segment.first == 1 and span.s or span.unit_starts[segment.first],
        segment.last == #span.units and span.e or span.unit_starts[segment.last + 1]
    end
    for i, section in ipairs(found.sections) do
      counts[section.label] = (counts[section.label] or 0) + 1
      local name = spec.kind == "rename" and spec.map[section.label]
      name = name and (name .. " " .. counts[section.label]) or section.name
      local s, e = bounds(section)
      span.section_regions[i] = {s = s, e = e, name = name, label = section.label}
    end
    for _, part in ipairs(found.parts) do
      local section = span.section_regions[part.section]
      local s, e = bounds(part)
      span.parts[#span.parts + 1] = {s = s, e = e,
        name = section.name .. " " .. part.label, label = section.label}
    end
    return
  end
  if not cuts then old_plan() end
  local units, labels, names = sections.plan(cuts, span.rows, span.chroma, spec, span.e - span.s)
  span.map_text = text
  if spec.kind == "list" and #spec.names > #units + 1 then
    local unused = {}
    for i = #units + 2, #spec.names do unused[#unused + 1] = spec.names[i] end
    span.note = ("found %d of %d cuts, unused: %s")
      :format(#units, #spec.names - 1, table.concat(unused, ", "))
  end
  span.parts = {{s = span.s, name = names[1], label = labels[1]}}
  for i, unit in ipairs(units) do
    local t = span.unit_starts[unit + 1]
    if not has_grid then
      t = sections.snap(span.state.env, SR, t - span.stream_start, SNAP_S) + span.stream_start
    end
    local previous = span.parts[#span.parts]
    if t > previous.s and t < span.e then
      previous.e = t
      span.parts[#span.parts + 1] = {s = t, name = names[i + 1], label = labels[i + 1]}
    end
  end
  span.parts[#span.parts].e = span.e
  span.spec = spec
end

local palette = {{230, 90, 80}, {80, 160, 230}, {100, 190, 115},
  {225, 180, 65}, {170, 110, 215}, {65, 190, 185}}

local function ruler_lane(name, position)
  local count = reaper.GetSetProjectInfo(0, "RULER_LANE_COUNT", 0, false)
  local index
  for lane = 0, count - 1 do
    local _, existing = reaper.GetSetProjectInfo_String(0, "RULER_LANE_NAME:" .. lane, "", false)
    if existing == name then index = lane; break end
  end
  if not index then
    reaper.GetSetProjectInfo(0, "RULER_LANE_COUNT", count + 1, true)
    reaper.GetSetProjectInfo_String(0, "RULER_LANE_NAME:" .. count, name, true)
    index = count
  end
  if index ~= position then
    reaper.GetSetProjectInfo(0, "RULER_LANE_ORDER:" .. index, position, true)
  end
  return position
end

local function finish()
  close_progress()
  local processed = {}
  for _, span in ipairs(spans) do
    if not span.note then decide(span) end
    if span.parts then processed[#processed + 1] = span end
  end
  local render_note
  if #processed > 0 then
    reaper.Undo_BeginBlock()
    reaper.PreventUIRefresh(1)
    local ok, err = xpcall(function()
      local ids
      -- Clear every span before adding, so each ownership read sees only retained regions.
      for _, span in ipairs(processed) do
        ids = select(2, clear_own_regions(span.s, span.e))
      end
      local named_colors, next_color = {}, 0
      for _, span in ipairs(processed) do
        reaper.SetProjExtState(0, EXT, "secMap:" .. span.name, span.map_text)
        local regions = {}
        if span.section_regions then
          local section_lane = ruler_lane("Sections", 0)
          local part_lane = ruler_lane("Parts", 1)
          for _, section in ipairs(span.section_regions) do
            section.lane = section_lane; regions[#regions + 1] = section
          end
          for _, part in ipairs(span.parts) do part.lane = part_lane end
        end
        for _, part in ipairs(span.parts) do regions[#regions + 1] = part end
        for _, part in ipairs(regions) do
          local index
          if span.spec.kind == "list" then
            if not named_colors[part.name] then
              next_color = next_color + 1
              named_colors[part.name] = next_color
            end
            index = named_colors[part.name]
          else
            index = part.label:byte() - 64
            if tonumber(part.label) then index = tonumber(part.label) end
          end
          local rgb = palette[(index - 1) % #palette + 1]
          local color = reaper.ColorToNative(rgb[1], rgb[2], rgb[3]) | 0x1000000
          local name = not span.section_regions and span.song and (span.name .. " " .. part.name) or part.name
          local number = reaper.AddProjectMarker2(0, true, part.s, part.e, name, -1, color)
          local i, handle = 0
          repeat
            handle = reaper.GetRegionOrMarker(0, i, "")
            i = i + 1
          until not handle or (reaper.GetRegionOrMarkerInfo_Value(0, handle, "B_ISREGION") ~= 0
            and reaper.GetRegionOrMarkerInfo_Value(0, handle, "I_NUMBER") == number)
          if not handle then error("Cannot find newly created region") end
          if part.lane then reaper.SetRegionOrMarkerInfo_Value(0, handle, "I_LANENUMBER", part.lane) end
          local _, guid = reaper.GetSetRegionOrMarkerInfo_String(0, handle, "GUID", "", false)
          ids[#ids + 1] = guid
        end
      end
      reaper.SetProjExtState(0, EXT, "sections", table.concat(ids, ","))
      local current_songs = owned_songs()
      if #current_songs > 0 then
        local settings = reaper.GetSetProjectInfo(0, "RENDER_SETTINGS", 0, false)
        reaper.GetSetProjectInfo(0, "RENDER_SETTINGS", math.floor(settings) | 8, true)
        -- Matrix entries use displayed region IDs; with settings &8 and bounds 3 only entries render.
        for _, song in ipairs(current_songs) do
          reaper.SetRegionRenderMatrix(0, song.id, reaper.GetMasterTrack(0), 1)
        end
      else
        render_note = "Section regions are regions: rendering 'All project regions' includes them."
      end
    end, debug.traceback)
    reaper.PreventUIRefresh(-1)
    reaper.Undo_EndBlock("Split song into section regions", -1)
    reaper.UpdateArrange()
    if not ok then error(err) end
  end
  local report = {}
  for _, span in ipairs(spans) do
    local parts = {}
    for _, part in ipairs(span.parts or {}) do parts[#parts + 1] = part.name .. " " .. clock(part.s) end
    if span.note then parts[#parts + 1] = span.note end
    report[#report + 1] = span.name .. ": " .. table.concat(parts, ", ")
  end
  if #processed == 0 then report[#report + 1] = "Nothing processed." end
  if render_note then report[#report + 1] = render_note end
  MB(table.concat(report, "\n"), "Find sections", 0)
end

local function run()
  if not BATCH then
    local key = gfx.getchar()
    if key == 27 or key < 0 then
      close_accessor()
      close_progress()
      return
    end
  end
  local done = step()
  if done then finish(); return end
  if not BATCH then
    local span = jobs[job_index]
    local percent = (span.next_unit - 1) / #span.unit_starts
    gfx.set(0.12, 0.12, 0.12, 1)
    gfx.rect(0, 0, gfx.w, gfx.h, true)
    gfx.set(1, 1, 1, 1)
    gfx.x, gfx.y = 10, 8
    gfx.drawstr(("%s (%d/%d)"):format(span.name, job_index, #jobs))
    gfx.set(0.25, 0.65, 0.85, 1)
    gfx.rect(10, 36, (gfx.w - 20) * percent, 22, true)
    gfx.set(1, 1, 1, 1)
    gfx.x, gfx.y = 15, 39
    gfx.drawstr(("%d%%"):format(math.floor(percent * 100)))
    gfx.update()
  end
  return true
end

local function tick()
  local ok, again = xpcall(run, debug.traceback)
  if not ok then
    close_accessor()
    close_progress()
    MB(again, "Find sections", 0)
    return false
  end
  if again and not BATCH then reaper.defer(tick) end
  return again
end

if BATCH then
  while tick() do end
else
  gfx.init("Find sections", 380, 70)
  window_open = true
  tick()
end
