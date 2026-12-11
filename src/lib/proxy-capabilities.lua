--- A driver's proxy and the static capabilities its driver.xml declares for it, read at runtime.

local ProxyCapabilities = {}

--- The driver's proxy device ids, whichever form C4:GetProxyDevices gives them in.
--- @return any[]
local function proxyIds()
  local ids = {}
  for _, v in ipairs({ C4:GetProxyDevices() }) do
    if type(v) == "table" then
      local n = #v
      for k, w in pairs(v) do
        local listed = type(k) == "number" and k >= 1 and k <= n and k % 1 == 0
        ids[#ids + 1] = listed and w or k
      end
    else
      for id in tostring(v):gmatch("[^,%s]+") do
        ids[#ids + 1] = tonumber(id) or id
      end
    end
  end
  return ids
end

--- A reader of one proxy's capabilities as driver.xml declares them, "" for one it lacks. Among several proxies,
--- the one that declares `marker` is read.
--- @param marker string A capability only the wanted proxy declares.
--- @return fun(key: string): string
function ProxyCapabilities.reader(marker)
  -- Some supported Directors (OS 3.4.3 among them) have no GetCapabilityById. GetCapability reads the same
  -- capabilities from the driver's own driver.xml, which declares one block for all its proxies.
  if C4.GetCapabilityById == nil then
    return function(key)
      return tostring(C4:GetCapability(key) or "")
    end
  end
  local ids = proxyIds()
  local id = ids[1] or 0
  if #ids > 1 then
    for _, candidate in ipairs(ids) do
      if tostring(C4:GetCapabilityById(candidate, marker) or "") ~= "" then
        id = candidate
        break
      end
    end
  end
  return function(key)
    return tostring(C4:GetCapabilityById(id, key) or "")
  end
end

return ProxyCapabilities
