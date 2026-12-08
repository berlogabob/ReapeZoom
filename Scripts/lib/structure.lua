-- @noindex
-- Repetition graph, spectral hierarchy, and nested practice parts. Pure Lua 5.4.
local M = {}
local P = {
  neighbors = 2, embedding = 3, diagonal = 3, eigenvectors = 10,
  section_min = 4, section_target = 8, section_max = 32,
  part_min = 2, part_target = 4, part_max = 8,
  duration_weight = 0.35,
  novelty_threshold = 2.0, label_ratio = 0.5,
  section_clusters = 6, cluster_weight = 0.15, phrase_weight = 0.4, part_penalty = 0.5,
  cadence_target = 2, silence_drop = 8,
  section_duration_weight = 0.3, eigengap_weight = 2,
  part_mismatch_weight = 0.25, part_boundary_weight = 0.15,
}
M.parameters = P
local function zeros(n) local a = {}; for i=1,n do a[i]=0 end; return a end
local function median(a)
  local b = {table.unpack(a)}; table.sort(b)
  if #b == 0 then return 0 end
  return (b[(#b+1)//2]+b[(#b+2)//2])/2
end
local function distance(a,b)
  local s=0; for j=1,#a do s=s+(a[j]-b[j])^2 end; return s
end
local function normalize(a)
  local s=0; for _,v in ipairs(a) do s=s+v*v end
  s=math.sqrt(s); local b={}; for j,v in ipairs(a) do b[j]=s>1e-12 and v/s or 0 end
  return b
end
local function standardize(rows)
  local out={}; for i=1,#rows do out[i]={} end
  for j=1,#rows[1] do
    local mean=0; for i=1,#rows do mean=mean+rows[i][j] end; mean=mean/#rows
    local v=0; for i=1,#rows do v=v+(rows[i][j]-mean)^2 end
    local sd=math.sqrt(v/#rows)
    for i=1,#rows do out[i][j]=sd>1e-10 and (rows[i][j]-mean)/sd or 0 end
  end
  return out
end
function M.timbre(mags, binhz)
  assert(binhz>0, 'binhz must be positive')
  local edges={}; local lo,hi=2595*math.log(1+60/700,10),2595*math.log(1+10000/700,10)
  for j=0,21 do edges[j+1]=700*(10^((lo+(hi-lo)*j/21)/2595)-1) end
  local bands=zeros(20)
  for j=1,20 do
    for i=math.max(1,math.ceil(edges[j]/binhz)+1),math.min(#mags,math.floor(edges[j+2]/binhz)+1) do
      local hz=(i-1)*binhz
      local w=hz<edges[j+1] and (hz-edges[j])/(edges[j+1]-edges[j])
        or (edges[j+2]-hz)/(edges[j+2]-edges[j+1])
      bands[j]=bands[j]+math.max(0,w)*mags[i]^2
    end
    bands[j]=math.log(1e-6+bands[j])
  end
  local out={}
  for c=1,12 do
    local s=0; for j=1,20 do s=s+bands[j]*math.cos(math.pi*c*(j-0.5)/20) end
    out[c]=s*math.sqrt(2/20)
  end
  return out
end
-- Eigenvectors are columns: vectors[row][eigenvalue index]. Input is not changed.
function M.jacobi(A,n)
  n=n or #A
  local a,v={},{}
  for i=1,n do a[i]={table.unpack(A[i])}; v[i]=zeros(n); v[i][i]=1 end
  for sweep=1,100 do
    local largest=0
    for p=1,n-1 do for q=p+1,n do
      local apq=a[p][q]; largest=math.max(largest,math.abs(apq))
      if math.abs(apq)>1e-14 then
        local tau=(a[q][q]-a[p][p])/(2*apq)
        local t=(tau>=0 and 1 or -1)/(math.abs(tau)+math.sqrt(1+tau*tau))
        local c=1/math.sqrt(1+t*t); local s=t*c
        a[p][p],a[q][q]=a[p][p]-t*apq,a[q][q]+t*apq
        a[p][q],a[q][p]=0,0
        for r=1,n do
          if r~=p and r~=q then
            local x,y=a[r][p],a[r][q]
            a[r][p],a[p][r]=c*x-s*y,c*x-s*y
            a[r][q],a[q][r]=s*x+c*y,s*x+c*y
          end
          local x,y=v[r][p],v[r][q]
          v[r][p],v[r][q]=c*x-s*y,s*x+c*y
        end
      end
    end end
    if largest<1e-12 then break end
    assert(sweep<100,'Jacobi did not converge')
  end
  local order={}; for i=1,n do order[i]=i end
  table.sort(order,function(i,j) return a[i][i]<a[j][j] end)
  local values,vectors={},{}
  for i=1,n do
    values[i]=a[order[i]][order[i]]; vectors[i]={}
    for j=1,n do vectors[i][j]=v[i][order[j]] end
  end
  return values,vectors
end
function M.kmeans(rows,k)
  local n=#rows; assert(n>0 and k>=1 and k<=n,'invalid kmeans size')
  local seed=17
  local function random() seed=(1664525*seed+1013904223)%4294967296; return seed/4294967296 end
  local best,bestcost,bestcenters=nil,math.huge
  for trial=1,5 do
    local centers={{table.unpack(rows[math.floor(random()*n)+1])}}
    local ds={}
    for c=2,k do
      local total=0
      for i=1,n do
        ds[i]=math.huge; for _,center in ipairs(centers) do ds[i]=math.min(ds[i],distance(rows[i],center)) end
        total=total+ds[i]
      end
      local x=random()*total; local pick=n
      for i=1,n do x=x-ds[i]; if x<=0 then pick=i; break end end
      centers[c]={table.unpack(rows[pick])}
    end
    local labels={}
    for iteration=1,100 do
      local sums,counts={},zeros(k); for c=1,k do sums[c]=zeros(#rows[1]) end
      local changed=false
      for i,row in ipairs(rows) do
        local label,d=1,math.huge
        for c,center in ipairs(centers) do local dd=distance(row,center); if dd<d then label,d=c,dd end end
        if labels[i]~=label then changed=true end; labels[i]=label; counts[label]=counts[label]+1
        for j,x in ipairs(row) do sums[label][j]=sums[label][j]+x end
      end
      for c=1,k do
        if counts[c]>0 then for j=1,#rows[1] do centers[c][j]=sums[c][j]/counts[c] end
        else
          local far,dd=1,-1
          for i,row in ipairs(rows) do local d=distance(row,centers[labels[i]]); if d>dd then far,dd=i,d end end
          centers[c]={table.unpack(rows[far])}
        end
      end
      if not changed then break end
    end
    local cost=0; for i,row in ipairs(rows) do cost=cost+distance(row,centers[labels[i]]) end
    if cost<bestcost then best,bestcost,bestcenters=labels,cost,centers end
  end
  return best,bestcost,bestcenters
end
local function features(units)
  local harmonic,localrows={},{}
  for i,u in ipairs(units) do
    harmonic[i]={}; localrows[i]={}
    -- Chroma is a distribution; normalize before scaling columns.
    local ch=normalize(u.chroma)
    for _,row in ipairs({ch,u.timbre}) do for _,x in ipairs(row) do harmonic[i][#harmonic[i]+1]=x end end
    for _,row in ipairs({u.timbre,u.texture}) do for _,x in ipairs(row) do localrows[i][#localrows[i]+1]=x end end
  end
  harmonic,localrows=standardize(harmonic),standardize(localrows)
  local embedded={}
  for i=1,#units do
    local row={}
    for delay=0,P.embedding-1 do
      for _,x in ipairs(harmonic[math.max(1,i-delay)]) do row[#row+1]=x end
    end
    embedded[i]=normalize(row)
  end
  return embedded,localrows
end
local function graph(units)
  local n=#units; local embed,loc=features(units)
  local ds,neighbors={},{}
  local kn=math.min(n-1,1+P.neighbors*math.ceil(math.log(n,2)))
  for i=1,n do
    ds[i]={}; local order={}
    for j=1,n do ds[i][j]=distance(embed[i],embed[j])/2; if math.abs(i-j)>P.embedding then order[#order+1]=j end end
    table.sort(order,function(a,b) return ds[i][a]<ds[i][b] or (ds[i][a]==ds[i][b] and a<b) end)
    neighbors[i]={}; for k=1,math.min(kn,#order) do neighbors[i][order[k]]=true end
  end
  local r={}
  for i=1,n do r[i]=zeros(n)
    for j=1,n do if neighbors[i][j] and neighbors[j][i] then r[i][j]=math.exp(-ds[i][j]) end end
  end
  local filtered={}
  for i=1,n do filtered[i]=zeros(n)
    for j=1,n do
      local a={}
      for d=-(P.diagonal//2),P.diagonal//2 do if r[i+d] and r[i+d][j+d] then a[#a+1]=r[i+d][j+d] end end
      filtered[i][j]=median(a)
    end
  end
  local pathdist={}; for i=1,n-1 do pathdist[i]=distance(loc[i],loc[i+1]) end
  local scale=math.max(1e-12,median(pathdist)); local path=zeros(n)
  local degree=zeros(n)
  for i=1,n do for j=1,n do degree[i]=degree[i]+filtered[i][j] end end
  local edges={}; for i=1,n-1 do edges[i]=math.exp(-pathdist[i]/scale); path[i]=path[i]+edges[i]; path[i+1]=path[i+1]+edges[i] end
  -- McFee/Ellis: minimize degree variance relative to the combined degree vector.
  local numerator,denominator=0,0
  for i=1,n do local total=degree[i]+path[i]; numerator=numerator+path[i]*total; denominator=denominator+total*total end
  local mu=denominator>0 and numerator/denominator or 0.5
  local a,d={},zeros(n)
  for i=1,n do a[i]={}
    for j=1,n do
      a[i][j]=mu*filtered[i][j]+(1-mu)*(math.abs(i-j)==1 and edges[math.min(i,j)] or 0)
      d[i]=d[i]+a[i][j]
    end
  end
  local lap={}
  for i=1,n do lap[i]={}; for j=1,n do lap[i][j]=(i==j and 1 or 0)-(d[i]*d[j]>0 and a[i][j]/math.sqrt(d[i]*d[j]) or 0) end end
  local values,vectors=M.jacobi(lap,n)
  return values,vectors,mu
end
-- Semi-Markov smoothing: mismatch with spectral clusters plus a soft duration prior.
local function segment(labels,minimum,target,maximum)
  local n=#labels; local dp,back={[0]=0},{}
  local k=0; for _,l in ipairs(labels) do k=math.max(k,l) end
  for last=1,n do
    dp[last]=math.huge
    local counts=zeros(k); local dominant=0
    for length=1,math.min(last,maximum) do
      local l=labels[last-length+1]; counts[l]=counts[l]+1; dominant=math.max(dominant,counts[l])
      if length>=minimum or length==n then
        local first=last-length; local prior=P.duration_weight*((length-target)/target)^2
        local score=(dp[first] or math.huge)+(length-dominant)+prior
        if score<dp[last] then
          local best=1; for c=2,k do if counts[c]>counts[best] then best=c end end
          dp[last],back[last]=score,{first=first+1,last=last,label=best}
        end
      end
    end
  end
  if not back[n] then return {{first=1,last=n,label=labels[1]}},0 end
  local result={}; local i=n
  while i>0 do table.insert(result,1,back[i]); i=back[i].first-1 end
  -- Adjacent equal clusters are the same section; duration prior must not split them.
  local merged={}
  for _,s in ipairs(result) do
    if #merged>0 and merged[#merged].label==s.label then merged[#merged].last=s.last else merged[#merged+1]=s end
  end
  return merged,dp[n]/n
end
-- Reconcile spectral cuts with strong local changes. Ordered half-section
-- descriptors retain progression information when assigning repeated labels.
local function refine(sections,units,minimum,bars,anchored)
  local harmony,rows=features(units)
  local n=#units; local novelty={}; local population={}
  for cut=1,n-1 do
    local d=0
    for j=1,#rows[1] do
      local before,after=0,0
      local w=math.min(2,cut,n-cut)
      for t=0,w-1 do before=before+rows[cut-t][j]; after=after+rows[cut+t+1][j] end
      d=d+((after-before)/w)^2
    end
    novelty[cut]=math.sqrt(d/#rows[1]); population[#population+1]=novelty[cut]
  end
  local mean=0; for _,x in ipairs(population) do mean=mean+x end; mean=mean/math.max(1,#population)
  local variance=0; for _,x in ipairs(population) do variance=variance+(x-mean)^2 end
  local threshold=mean+P.novelty_threshold*math.sqrt(variance/math.max(1,#population))
  local candidates={}
  for i=2,#sections do
    local cut=sections[i].first-1
    -- Prefer the anchored eight-bar grid unless the half-phrase cut is stronger.
    if anchored and bars and cut%8==4 then
      local best=cut
      for _,t in ipairs({cut-4,cut+4}) do
        if t>=minimum and t<=n-minimum and novelty[t]>novelty[cut]
            and (best==cut or novelty[t]>novelty[best]) then best=t end
      end
      cut=best
    end
    candidates[cut]=true
  end
  for cut=minimum,n-minimum do
    if novelty[cut]>=threshold and novelty[cut]>=(novelty[cut-1] or 0) and novelty[cut]>=(novelty[cut+1] or 0) then
      -- Strong novelty can mark a two-bar piece inside a longer phrase.
      local snapped=bars and math.floor(cut/2+0.5)*2 or cut
      if snapped>=minimum and n-snapped>=minimum then candidates[snapped]=true end
    end
  end
  local order={}; for cut in pairs(candidates) do order[#order+1]=cut end
  table.sort(order,function(a,b) return novelty[a]>novelty[b] or (novelty[a]==novelty[b] and a<b) end)
  local cuts={0,n}
  for _,cut in ipairs(order) do
    local valid=true; for _,other in ipairs(cuts) do if math.abs(other-cut)<(bars and novelty[cut]>=threshold and 2 or minimum) then valid=false end end
    if valid then cuts[#cuts+1]=cut end
  end
  table.sort(cuts)
  local result,means={},{}
  for i=1,#cuts-1 do
    local first,last=cuts[i]+1,cuts[i+1]; local width=#rows[1]+#harmony[1]; local row=zeros(2*width)
    for t=first,last do
      local half=math.min(1,math.floor(2*(t-first)/(last-first+1)))
      for j,x in ipairs(rows[t]) do row[half*width+j]=row[half*width+j]+x*2/(last-first+1) end
      for j,x in ipairs(harmony[t]) do row[half*width+#rows[1]+j]=row[half*width+#rows[1]+j]+x*2/(last-first+1) end
    end
    means[i]=row; result[i]={first=first,last=last}
  end
  local distances={}
  for i=1,#means do for j=i+1,#means do distances[#distances+1]=math.sqrt(distance(means[i],means[j])/#means[i]) end end
  local limit=P.label_ratio*median(distances); local centers={}
  for i,row in ipairs(means) do
    local best,d=nil,math.huge
    for c,center in ipairs(centers) do local x=math.sqrt(distance(row,center)/#row); if x<d then best,d=c,x end end
    if not best or d>=limit then centers[#centers+1]=row; best=#centers end
    result[i].label=best
  end
  local merged={}
  for _,part in ipairs(result) do
    if #merged>0 and merged[#merged].label==part.label then merged[#merged].last=part.last else merged[#merged+1]=part end
  end
  return merged
end
local function merge_tail(sections,bars)
  if bars and #sections>=2 then
    local a,b=sections[#sections-1],sections[#sections]
    -- Keep a short terminal phrase together through its decay.
    if b.last-a.first+1<=P.section_target+1 then a.last=b.last; table.remove(sections) end
  end
  return sections
end
local function merge_pairs(sections)
  local count,pairs={},{}
  for i,s in ipairs(sections) do
    count[s.label]=(count[s.label] or 0)+1
    if i<#sections then
      local key=s.label..':'..sections[i+1].label
      pairs[key]=(pairs[key] or 0)+1
    end
  end
  local out={}; local i=1
  while i<=#sections do
    local a,b=sections[i],sections[i+1]
    if b and count[a.label]>=2 and count[a.label]==count[b.label]
        and pairs[a.label..':'..b.label]==count[a.label] then
      out[#out+1]={first=a.first,last=b.last,label=a.label..':'..b.label}; i=i+2
    else out[#out+1]=a; i=i+1 end
  end
  return out
end
-- Duration-constrained decoding inside each section, using the finer spectral
-- labels and local harmonic changes; a four-bar grid is scored as an alternative.
local function practice(sections,units,fine,stride,factor,bars)
  local parts={}; local n=#units
  local chroma={}; for i,u in ipairs(units) do chroma[i]=normalize(u.chroma) end
  local jumps={}; for i=2,n do jumps[i]=distance(chroma[i-1],chroma[i]) end
  local population={}; for _,x in pairs(jumps) do population[#population+1]=x end
  local scale=math.max(1e-9,median(population))
  local minimum=math.max(1,math.ceil(P.part_min*factor))
  local maximum=math.max(minimum,math.floor(P.part_max*factor))
  local target=math.max(minimum,P.part_target*factor)
  local occurrences={}
  for _,s in ipairs(sections) do occurrences[s.label]=(occurrences[s.label] or 0)+1 end
  for si,s in ipairs(sections) do
    local target=target
    if si==#sections and occurrences[s.label]==1 then target=math.max(minimum,P.cadence_target*factor) end
    local function valid_length(length,last)
      if not bars then return length>=minimum or length==s.last-s.first+1 end
      return length==2 or length==4 or length==8 or
        (last==s.last and (s.last-s.first+1)%2==1 and length%2==1 and length<=maximum)
    end
    local dp,back={[s.first-1]=0},{}
    for last=s.first,s.last do
      dp[last]=math.huge
      local counts={}; local dominant=0
      for length=1,math.min(maximum,last-s.first+1) do
        local first=last-length+1; local l=fine[(first-1)//stride+1]
        counts[l]=(counts[l] or 0)+1; dominant=math.max(dominant,counts[l])
        if valid_length(length,last) then
          local novelty=first>s.first and math.min(2,(jumps[first] or 0)/scale) or 0
          local prior=P.duration_weight*((length-target)/target)^2
          local cost=(dp[first-1] or math.huge)+P.part_penalty+P.part_mismatch_weight*(length-dominant)+prior-P.part_boundary_weight*novelty
          -- Half phrases remain possible, but a normal phrase gets a small prior.
          if bars and (first-s.first)%target~=0 then cost=cost+P.phrase_weight end
          if cost<dp[last] then dp[last],back[last]=cost,{first=first,last=last} end
        end
      end
    end
    local decoded={}; local last=s.last
    while last>=s.first and back[last] do table.insert(decoded,1,back[last]); last=back[last].first-1 end
    if #decoded==0 then decoded={{first=s.first,last=s.last}} end
    -- Explicitly score the fixed four-bar alternative using the same objective.
    local grid={}; local first=s.first
    while first<=s.last do
      local length=math.min(s.last-first+1,math.floor(target+0.5))
      if s.last-first+1-length<minimum then length=s.last-first+1 end
      grid[#grid+1]={first=first,last=first+length-1}; first=first+length
    end
    local function cost(plan)
      local value=0
      for _,p in ipairs(plan) do
        local counts,dominant={},0
        for i=p.first,p.last do local l=fine[(i-1)//stride+1]; counts[l]=(counts[l] or 0)+1; dominant=math.max(dominant,counts[l]) end
        local length=p.last-p.first+1
        if not valid_length(length,p.last) then return math.huge end
        value=value+P.part_penalty+P.part_mismatch_weight*(length-dominant)+P.duration_weight*((length-target)/target)^2
        if p.first>s.first then value=value-P.part_boundary_weight*math.min(2,(jumps[p.first] or 0)/scale) end
        if bars and (p.first-s.first)%target~=0 then value=value+P.phrase_weight end
      end
      return value
    end
    if cost(grid)<=cost(decoded) then decoded=grid end
    if si==#sections then
      for i=#decoded,2,-1 do
        if units[decoded[i].first].texture[1]<units[s.first].texture[1]-P.silence_drop
            and valid_length(decoded[i].last-decoded[i-1].first+1,decoded[i].last) then
          decoded[i-1].last=decoded[i].last; table.remove(decoded,i)
        end
      end
    end
    local letters,nextletter={},0
    for _,p in ipairs(decoded) do
      local votes,best={},nil
      for i=p.first,p.last do local l=fine[(i-1)//stride+1]; votes[l]=(votes[l] or 0)+1; if not best or votes[l]>votes[best] then best=l end end
      if not letters[best] then nextletter=nextletter+1; letters[best]=string.char(96+nextletter) end
      p.label,p.section=letters[best],si; parts[#parts+1]=p
    end
  end
  return parts
end
local function name_sections(sections,units)
  local count,energy,total={}, {},{}
  for _,s in ipairs(sections) do
    count[s.label]=(count[s.label] or 0)+1
    energy[s.label]=energy[s.label] or 0; total[s.label]=total[s.label] or 0
    for i=s.first,s.last do energy[s.label]=energy[s.label]+units[i].texture[1]; total[s.label]=total[s.label]+1 end
  end
  local chorus,highest=nil,-math.huge
  for l,c in pairs(count) do if c>1 and (energy[l]/total[l]>highest or (energy[l]/total[l]==highest and tostring(l)<tostring(chorus))) then chorus,highest=l,energy[l]/total[l] end end
  local verse,votes=nil,{}
  for i=2,#sections do if sections[i].label==chorus then local l=sections[i-1].label; if l~=chorus and count[l]>1 then votes[l]=(votes[l] or 0)+1 end end end
  for l,v in pairs(votes) do if not verse or v>votes[verse] or (v==votes[verse] and tostring(l)<tostring(verse)) then verse=l end end
  local originals={}; for i,s in ipairs(sections) do originals[i]=s.label end
  local names,letters,lettercount={},{},0
  for i,s in ipairs(sections) do
    local l=s.label; if not letters[l] then lettercount=lettercount+1; letters[l]=string.char(64+lettercount) end
    local name
    if l==chorus then name='Chorus'
    elseif l==verse then name='Verse'
    elseif i>1 and i<#sections and originals[i-1]==verse and originals[i+1]==chorus
        and s.last-s.first+1<=P.section_target then name='Pre-chorus'
    elseif count[l]==1 and i==1 then name='Intro'
    elseif count[l]==1 and i==#sections then name='Outro'
    elseif count[l]==1 and s.first>#units/2 then name='Bridge'
    else name='Part '..letters[l] end
    names[name]=(names[name] or 0)+1; s.name=name..' '..names[name]; s.label=letters[l]
  end
end
local function analyse(units,opts,anchored)
  opts=opts or {}; local n=#units
  if n==0 then return {sections={},parts={},levels={}} end
  assert((opts.unit_s or 2)>0,'unit_s must be positive')
  local factor=opts.bars and 1 or 2/(opts.unit_s or 2)
  local coarse=units; local stride=1
  while #coarse>256 do
    local paired={}
    for i=1,#coarse,2 do
      local u={}; for _,key in ipairs({'chroma','timbre','texture'}) do
        u[key]={}; for j,x in ipairs(coarse[i][key]) do u[key][j]=(x+coarse[math.min(i+1,#coarse)][key][j])/2 end
      end; paired[#paired+1]=u
    end
    coarse=paired; stride=stride*2
  end
  if #coarse==1 then return {sections={{first=1,last=n,label='A',name='Intro 1'}},parts={{first=1,last=n,label='a',section=1}},levels={}} end
  local eigen,vectors,mu=graph(coarse); local levels={}; local chosen,score=nil,math.huge
  local minlen=math.max(1,math.ceil(P.section_min*factor/stride))
  for k=2,math.min(P.eigenvectors,#coarse) do
    local rows={}
    for i=1,#coarse do local r={}; for j=1,k do r[j]=vectors[i][j] end; rows[i]=normalize(r) end
    local labels,inertia=M.kmeans(rows,k)
    local seg,cost=segment(labels,minlen,math.max(minlen,P.section_target*factor/stride),math.max(minlen,P.section_max*factor/stride))
    -- Avoid choosing a trivial two-way partition of a song. Eigengap rewards stable levels.
    local mean=#coarse/#seg
    local duration=math.abs(math.log(math.max(1,mean)/(P.section_target*factor/stride)))
    local gap=(eigen[k+1] or eigen[k])-eigen[k]
    local quality=cost+P.section_duration_weight*duration-P.eigengap_weight*gap+P.cluster_weight*math.abs(k-P.section_clusters)
    levels[#levels+1]={k=k,labels=labels,segments=seg,score=quality,inertia=inertia}
    if quality<score then chosen,score=#levels,quality end
  end
  local selected=levels[chosen]; local sections={}
  for _,s in ipairs(selected.segments) do sections[#sections+1]={first=(s.first-1)*stride+1,last=math.min(n,s.last*stride),label=s.label} end
  if opts.bars then
    local snapped={}
    for _,s in ipairs(sections) do
      local first=math.floor((s.first-1)/4+0.5)*4+1
      if first<=n and (#snapped==0 or first>snapped[#snapped].first) then snapped[#snapped+1]={first=first,label=s.label} end
    end
    for i,s in ipairs(snapped) do s.last=snapped[i+1] and snapped[i+1].first-1 or n end
    local function phrase_score(plan)
      local errors,phase=0,0
      for i,s in ipairs(plan) do
        for u=s.first,s.last do
          if selected.labels[(u-1)//stride+1]~=s.label then errors=errors+1 end
        end
        if i>1 then local p=(s.first-1)%4; phase=phase+math.min(p,4-p)/2 end
      end
      return errors/n+P.phrase_weight*phase/math.max(1,#plan-1)
    end
    if phrase_score(snapped)<=phrase_score(sections) then sections=snapped end
  end
  sections=refine(sections,units,math.max(1,math.ceil(P.section_min*factor)),opts.bars,anchored)
  sections=merge_tail(sections,opts.bars)
  sections=merge_pairs(sections)
  local fine=levels[#levels].labels
  local parts=practice(sections,units,fine,stride,factor,opts.bars)
  levels.section,levels.part=selected.k,levels[#levels].k
  if stride>1 then
    for _,level in ipairs(levels) do
      local expanded={}; for i=1,n do expanded[i]=level.labels[(i-1)//stride+1] end
      level.labels=expanded
      for _,s in ipairs(level.segments) do s.first,s.last=(s.first-1)*stride+1,math.min(n,s.last*stride) end
    end
  end
  return {sections=sections,parts=parts,levels=levels,chosen=selected.k,eigenvalues=eigen,mu=mu}
end
function M.analyse(units,opts)
  opts=opts or {}
  local offset=0
  if opts.bars and #units>0 then
    local energy,lo={},math.huge
    for i,u in ipairs(units) do
      energy[i]=u.texture[2]
      if i<=math.floor(#units/3) then lo=math.min(lo,energy[i]) end
    end
    local contrast=median(energy)-lo
    local threshold=lo+0.5*contrast
    for a,value in ipairs(energy) do
      if value>=threshold then
        -- Weak drum variation should not move the entire phrase grid.
        if contrast>=4 and a>=2 and a<=#units/3 then offset=a-1 end
        break
      end
    end
  end
  -- Slicing makes every phrase rule, including refine's snap, relative to drum entry.
  local body=units
  if offset>0 then
    body={}; for i=offset+1,#units do body[#body+1]=units[i] end
  end
  local result=analyse(body,opts,offset>0)
  if offset>0 then
    for _,s in ipairs(result.sections) do s.first,s.last=s.first+offset,s.last+offset end
    table.insert(result.sections,1,{first=1,last=offset,label=0})
    for _,p in ipairs(result.parts) do
      p.first,p.last,p.section=p.first+offset,p.last+offset,p.section+1
    end
    local intro={}; local first=1
    while first<=offset do
      local remaining=offset-first+1
      local length=math.min(8,remaining)
      if length==6 then length=4 end
      intro[#intro+1]={first=first,last=first+length-1,label='a',section=1}
      first=first+length
    end
    for i=#intro,1,-1 do table.insert(result.parts,1,intro[i]) end
    for _,level in ipairs(result.levels) do
      local labels={}; for i=1,offset do labels[i]=0 end
      for i,l in ipairs(level.labels) do labels[i+offset]=l end
      level.labels=labels
      for _,s in ipairs(level.segments) do s.first,s.last=s.first+offset,s.last+offset end
      table.insert(level.segments,1,{first=1,last=offset,label=0})
    end
  end
  name_sections(result.sections,units)
  return result
end
function M.selftest()
  local values,vectors=M.jacobi({{2,1,0},{1,2,0},{0,0,4}},3)
  for i,x in ipairs({1,3,4}) do assert(math.abs(values[i]-x)<1e-10,'known eigenvalues') end
  local seed=31
  local function noise() seed=(1664525*seed+1013904223)%4294967296; return seed/4294967296-0.5 end
  local a={}; for i=1,20 do a[i]={} end
  for i=1,20 do for j=i,20 do local x=noise(); a[i][j],a[j][i]=x,x end end
  values,vectors=M.jacobi(a,20)
  for i=1,20 do for j=1,20 do
    local av=0; for r=1,20 do av=av+a[i][r]*vectors[r][j] end
    assert(math.abs(av-values[j]*vectors[i][j])<1e-8,'random eigen residual')
  end end
  local units={}; local expected={1,2,1,2,3,2}; local starts={1,9,17,25,33,37}
  for _,kind in ipairs(expected) do
    for bar=1,(kind==3 and 4 or 8) do
      local u={chroma={},timbre={},texture={}}
      for j=1,12 do
        u.chroma[j]=(j==kind*3 and 4 or 0)+(j==(bar-1)%4+1 and 0.3 or 0)+0.002*noise()
        u.timbre[j]=kind*2+(bar-1)%4*0.1+j*kind*0.1+0.002*noise()
      end
      for j=1,6 do u.texture[j]=kind+0.002*noise() end
      u.texture[2]=20 -- Drums are present throughout the unprefixed fixture.
      units[#units+1]=u
    end
  end
  local result=M.analyse(units,{bars=true,unit_s=2})
  assert(#result.sections==6,'synthetic section count')
  for i,s in ipairs(result.sections) do assert(s.first==starts[i],'synthetic exact boundaries') end
  for i,s in ipairs(result.sections) do for j,t in ipairs(result.sections) do
    assert((s.label==t.label)==(expected[i]==expected[j]),'synthetic repetition labels')
  end end
  for i,p in ipairs(result.parts) do
    assert(p.first>=result.sections[p.section].first and p.last<=result.sections[p.section].last,'nested parts')
    assert(p.last-p.first+1>=P.part_min,'minimum part length')
    if i>1 then assert(p.first==result.parts[i-1].last+1,'parts cover without gaps') end
  end
  local prefixed={}
  for i=1,2 do
    prefixed[i]={chroma=zeros(12),timbre=zeros(12),texture={-10,-10,-10,-10,-10,-10}}
  end
  for i=1,2 do prefixed[i].texture[2]=10 end
  for _,u in ipairs(units) do prefixed[#prefixed+1]=u end
  local anchored=M.analyse(prefixed,{bars=true,unit_s=2})
  assert(#anchored.sections==7,'pre-intro section count')
  assert(anchored.sections[1].first==1 and anchored.sections[1].last==2,'two-bar pre-intro')
  assert(anchored.sections[1].name=='Intro 1','pre-intro naming')
  for i,s in ipairs(result.sections) do
    local t=anchored.sections[i+1]
    assert(t.first==s.first+2 and t.last==s.last+2,'drum-relative exact boundaries')
    assert((t.first-3)%4==0,'drum-relative four-bar phrases')
  end
  for i,p in ipairs(anchored.parts) do
    local s=anchored.sections[p.section]
    assert(p.first>=s.first and p.last<=s.last,'anchored nested parts')
    if i>1 then assert(p.first==anchored.parts[i-1].last+1,'anchored parts cover without gaps') end
  end
  prefixed[#prefixed+1]={chroma=zeros(12),timbre=zeros(12),texture=zeros(6)}
  local tailed=M.analyse(prefixed,{bars=true,unit_s=2})
  assert(tailed.sections[1].first==1 and tailed.sections[1].last==2,
    'silent final unit preserves two-bar pre-intro')
  table.remove(prefixed)
  local weak={}
  for i,u in ipairs(prefixed) do
    weak[i]={chroma=u.chroma,timbre=u.timbre,texture={table.unpack(u.texture)}}
    if i<=2 then weak[i].texture[2]=17 end
  end
  local unanchored=M.analyse(weak,{bars=true})
  assert(unanchored.levels[1].labels[1]~=0,'weak drum contrast preserves phrase grid')
  table.remove(prefixed,1)
  local short=M.analyse(prefixed,{bars=true})
  assert(short.sections[1].first==1 and short.sections[1].last==1,'one-bar pre-intro')
  assert(short.sections[2].first==2,'phrases start after one-bar pre-intro')
  local phrase={}
  for i=1,40 do
    local x=i<=16 and 1 or 6
    phrase[i]={chroma=i<=12 and {1,0} or {0,1},timbre={x,x},texture={x,x}}
  end
  local novelty_threshold=P.novelty_threshold
  P.novelty_threshold=100 -- Isolate relocation of an existing cut from new peak insertion.
  local aligned=refine({{first=1,last=12,label=1},{first=13,last=40,label=2}},phrase,4,true,true)
  local unaligned=refine({{first=1,last=12,label=1},{first=13,last=40,label=2}},phrase,4,true,false)
  assert(unaligned[1].last==12,'unanchored phrase grid stays unchanged')
  for i,u in ipairs(phrase) do
    local x=i<=12 and 1 or 6
    u.timbre,u.texture={x,x},{x,x}
  end
  local strong=refine({{first=1,last=12,label=1},{first=13,last=40,label=2}},phrase,4,true,true)
  assert(strong[1].last==12,'keep a stronger half-phrase boundary')
  P.novelty_threshold=novelty_threshold
  assert(#aligned==2 and aligned[1].last==16 and aligned[2].first==17,
    'anchored phrase boundary prefers stronger eight-bar cut')
  local shortphrase={}
  for i=1,24 do
    local x=i<=10 and 0 or i<=12 and 10 or 2
    shortphrase[i]={chroma={1,x},timbre={x,x},texture={x,x}}
  end
  local halves=refine({{first=1,last=8,label=1},{first=9,last=24,label=2}},shortphrase,4,true,false)
  assert(#halves==3 and halves[2].first==11 and halves[2].last==12,
    'strong novelty preserves a two-bar section')
  local tail=merge_tail({{first=1,last=16,label=1},{first=17,last=20,label=2},
    {first=21,last=25,label=3}},true)
  assert(#tail==2 and tail[2].first==17 and tail[2].last==25,'short final phrase stays whole')
  assert(#merge_tail({{first=1,last=16},{first=17,last=20},{first=21,last=28}},true)==3,
    'longer final phrase stays separate')
  local ending={}
  for kind,length in ipairs({16,4,5}) do for i=1,length do
    local x=kind*4
    ending[#ending+1]={chroma={kind,1},timbre={x,x},texture={x,20}}
  end end
  local whole=M.analyse(ending,{bars=true})
  assert(#whole.sections==2 and whole.sections[2].first==17 and whole.sections[2].last==25,
    'analysis keeps the short outro whole')
  -- Adversarial fine labels used to pull the decoder onto odd internal cuts.
  for length=1,33 do
    local sample,fine={},{}
    for i=1,length do
      sample[i]={chroma={i%3,1},timbre={0},texture={i>length-3 and -20 or 0,20}}
      fine[i]=(i//3)%3+1
    end
    local plan=practice({{first=1,last=length,label=1}},sample,fine,1,1,true)
    local nextfirst=1
    for _,p in ipairs(plan) do
      local size=p.last-p.first+1
      assert(p.first==nextfirst and p.last<=length,'quantized parts cover section')
      assert(size==2 or size==4 or size==8 or
        (length%2==1 and p.last==length and size%2==1 and size<=P.part_max),
        'parts are 2/4/8 bars with odd remainder last')
      nextfirst=p.last+1
    end
    assert(nextfirst==length+1,'quantized parts cover end')
  end
  for _,length in ipairs({6,9,14}) do
    local lead={}
    for i=1,length do lead[i]={chroma=zeros(12),timbre=zeros(12),texture={-10,10,0,0,0,0}} end
    for _,u in ipairs(units) do lead[#lead+1]=u end
    local r=M.analyse(lead,{bars=true})
    assert(r.sections[1].last==length,'long pre-intro anchor')
    for _,p in ipairs(r.parts) do if p.section==1 then
      local size=p.last-p.first+1
      assert(size==2 or size==4 or size==8 or (length%2==1 and p.last==length and size%2==1 and size<=8),
        'pre-intro parts are quantized too')
    end end
  end
  local part_target=P.part_target
  P.part_target=6
  local flat,fine={},{}
  for i=1,24 do flat[i]={chroma={1,0},texture={0,20}}; fine[i]=1 end
  local alternative=practice({{first=1,last=12,label=1},{first=13,last=24,label=1}},flat,fine,1,1,true)
  for _,p in ipairs(alternative) do
    assert(p.last-p.first+1==2 or p.last-p.first+1==4 or p.last-p.first+1==8,
      'grid alternative respects allowed part lengths')
  end
  P.part_target=part_target
  local mags=zeros(2049); local silent=M.timbre(mags,22050/4096)
  for _,v in ipairs(silent) do assert(math.abs(v)<1e-10,'flat log mel has no nonzero DCT coefficients') end
  mags[83]=1; local tone=M.timbre(mags,22050/4096)
  assert(#tone==12 and math.abs(tone[1])>1,'mel tone response')
  local labels,cost=M.kmeans({{0,0},{0,1},{9,9},{9,10}},2)
  assert(labels[1]==labels[2] and labels[3]==labels[4] and labels[1]~=labels[3] and math.abs(cost-1)<1e-10,'kmeans separated pairs')
  return true
end
if not reaper then assert(M.selftest()) print("ok") end
return M
