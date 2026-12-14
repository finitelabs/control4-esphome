--- A device's extras: the settings its driver adds to its proxy, which a thermostat's Extras tab lists. The proxy gives
--- them as a setup, the objects in order and in sections, and a state that carries their values, each object known by
--- its id. A change is the object's own command, with its id and its new value.

--- @class C4XmlNode A node of the tree C4:ParseXml gives.
--- @field Name string The element's name.
--- @field Attributes table<string, string>|nil Its attributes, by name.
--- @field ChildNodes C4XmlNode[]|nil Its child elements, in order.
--- @field Value string|nil Its text.

--- @class Extra
--- @field id string The object's id, sent with every change.
--- @field type string In lower case: `button`, `checkbox`, `switch`, `list`, `number`, `slider`, `text` and the rest.
--- @field label string What its row says.
--- @field value string What it is set to now.
--- @field command string The command that changes it.
--- @field param string The parameter its value is sent in.
--- @field hidden boolean Left off the page.
--- @field password boolean Its value is a secret, shown as bullets.
--- @field buttontext string What a button says.
--- @field min number The lowest a number can be.
--- @field max number The highest a number can be.
--- @field step number How far one step moves a number.
--- @field items { text: string, value: string }[] A list's choices.
--- @field params { name: string, value: string, link: string }[] Sent with every change, a link as the value of the
--- object it names.

--- @class ExtraEntry One line of the extras: a section's label, or an object.
--- @field header? string The section's label.
--- @field object? Extra The object.

local Extras = {}

--- The types a panel shows. A type it has no way to show, such as a date, is left out.
Extras.SHOWN = {
  button = true,
  checkbox = true,
  switch = true,
  list = true,
  number = true,
  ranged_integer = true,
  ranged_float = true,
  slider = true,
  textfield = true,
  text = true,
  color = true,
}

--- The children of a node with a name, in order.
--- @param node C4XmlNode|nil The node.
--- @param name string The children's name.
--- @return C4XmlNode[] found Empty where it has none.
local function children(node, name)
  local found = {}
  for _, child in ipairs(node and node.ChildNodes or {}) do
    if child.Name == name then
      table.insert(found, child)
    end
  end
  return found
end

--- The `extra` node of a setup or state document.
--- @param xml string The document.
--- @param root string Its outer element's name, as `extras_setup`.
--- @return C4XmlNode|nil node Nil where the document has none.
local function extra(xml, root)
  if IsEmpty(xml) then
    return nil
  end
  local ok, tree = pcall(C4.ParseXml, C4, xml)
  if not ok or type(tree) ~= "table" then
    return nil
  end
  if tree.Name == root then
    return children(tree, "extra")[1]
  end
  return tree.Name == "extra" and tree or nil
end

--- An object as its node describes it.
--- @param node C4XmlNode The object's node.
--- @return Extra item The object.
local function object(node)
  local a = node.Attributes or {}
  local item = {
    id = tostring(a.id or ""),
    type = tostring(a.type or "text"):lower(),
    label = tostring(a.label or a.name or ""),
    value = tostring(a.value or ""),
    command = tostring(a.command or ""),
    param = tostring(not IsEmpty(a.param_name) and a.param_name or "value"),
    hidden = toboolean(a.hidden),
    password = toboolean(a.password) or tostring(a.mode or ""):lower() == "password",
    buttontext = tostring(a.buttontext or ""),
    min = tonumber(a.min or a.minimum) or 0,
    max = tonumber(a.max or a.maximum) or 100,
    step = tonumber(a.resolution or a.res) or 1,
    items = {},
    params = {},
  }
  if item.step <= 0 then
    item.step = 1
  end
  for _, list in ipairs(children(node, "list")) do
    for _, entry in ipairs(children(list, "item")) do
      local text = tostring((entry.Attributes or {}).text or "")
      local value = tostring((entry.Attributes or {}).value or "")
      table.insert(item.items, { text = text, value = value ~= "" and value or text })
    end
  end
  for _, group in ipairs(children(node, "extraparameters")) do
    for _, param in ipairs(children(group, "param")) do
      local p = param.Attributes or {}
      table.insert(item.params, {
        name = tostring(p.name or ""),
        value = tostring(p.value or ""),
        link = tostring(p.object_link_id or ""),
      })
    end
  end
  return item
end

--- What a state document says of its objects, merged into the setup's by id.
--- @param objects table<string, Extra> The setup's objects, by id.
--- @param state C4XmlNode|nil The state's `extra` node.
local function merge(objects, state)
  --- What the state says of one object, merged into the setup's.
  local function apply(node)
    local a = node.Attributes or {}
    local item = objects[tostring(a.id or "")]
    if item == nil then
      return
    end
    if a.value ~= nil then
      item.value = tostring(a.value)
    end
    if a.hidden ~= nil then
      item.hidden = toboolean(a.hidden)
    end
    if a.label ~= nil then
      item.label = tostring(a.label)
    end
    if a.buttontext ~= nil then
      item.buttontext = tostring(a.buttontext)
    end
    item.min = tonumber(a.min or a.minimum) or item.min
    item.max = tonumber(a.max or a.maximum) or item.max
    local step = tonumber(a.resolution or a.res)
    if step ~= nil and step > 0 then
      item.step = step
    end
    if #children(node, "list") > 0 then
      item.items = object(node).items
    end
  end
  for _, node in ipairs(children(state, "object")) do
    apply(node)
  end
  for _, section in ipairs(children(state, "section")) do
    for _, node in ipairs(children(section, "object")) do
      apply(node)
    end
  end
end

--- A device's extras as its proxy gives them: the objects at the top first, then each section's under its label.
--- Hidden objects are left out, with a section that has none left to show, and objects of a type a panel cannot show.
--- @param device integer The device.
--- @return ExtraEntry[] entries Empty where it has none to show.
function Extras.read(device)
  local setup = extra(tostring(SendUIRequest(device, "GET_EXTRAS_SETUP", {}) or ""), "extras_setup")
  if setup == nil then
    return {}
  end
  local state = extra(tostring(SendUIRequest(device, "GET_EXTRAS_STATE", {}) or ""), "extras_state")
  local objects, groups = {}, { { objects = {} } }
  for _, node in ipairs(children(setup, "object")) do
    local item = object(node)
    objects[item.id] = item
    table.insert(groups[1].objects, item)
  end
  for _, section in ipairs(children(setup, "section")) do
    local group = { label = tostring((section.Attributes or {}).label or ""), objects = {} }
    group.hidden = toboolean((section.Attributes or {}).hidden)
    for _, node in ipairs(children(section, "object")) do
      local item = object(node)
      objects[item.id] = item
      table.insert(group.objects, item)
    end
    table.insert(groups, group)
  end
  merge(objects, state)
  for _, section in ipairs(children(state, "section")) do
    local label = tostring((section.Attributes or {}).label or "")
    for _, group in ipairs(groups) do
      if group.label == label and (section.Attributes or {}).hidden ~= nil then
        group.hidden = toboolean(section.Attributes.hidden)
      end
    end
  end
  local entries = {}
  for _, group in ipairs(groups) do
    local shown = {}
    for _, item in ipairs(group.objects) do
      if not item.hidden and item.id ~= "" and Extras.SHOWN[item.type] then
        table.insert(shown, { object = item })
      end
    end
    if not group.hidden and #shown > 0 then
      if not IsEmpty(group.label) then
        table.insert(entries, { header = group.label })
      end
      for _, entry in ipairs(shown) do
        table.insert(entries, entry)
      end
    end
  end
  return entries
end

--- One of a device's extras by its id; nil when it shows none by that id.
--- @param device integer The device.
--- @param id string The object's id.
--- @return Extra|nil item The object.
--- @return ExtraEntry[] entries All the device's extras, as Extras.read gives them.
function Extras.find(device, id)
  local entries = Extras.read(device)
  for _, entry in ipairs(entries) do
    if entry.object ~= nil and entry.object.id == id then
      return entry.object, entries
    end
  end
  return nil, entries
end

--- The command and parameters that set an object to a value: its id, the value under its own parameter, and its extra
--- parameters, a linked one as the value of the object it names. Nil for an object with no command.
--- @param item Extra The object.
--- @param value string|nil None for a button.
--- @param entries ExtraEntry[] The extras it is among, for the objects its parameters link to.
--- @return string|nil command The object's command.
--- @return table<string, string> params The command's parameters.
--- @return boolean secret True where a parameter holds a password object's value.
function Extras.change(item, value, entries)
  if item.command == "" then
    return nil, {}, false
  end
  local params, secret = { id = item.id }, false
  if value ~= nil then
    params[item.param] = value
    secret = item.password
  end
  for _, param in ipairs(item.params) do
    if param.name ~= "" then
      local linked = param.value
      if param.link ~= "" then
        for _, entry in ipairs(entries) do
          if entry.object ~= nil and entry.object.id == param.link then
            linked = entry.object.value
            secret = secret or entry.object.password
          end
        end
      end
      params[param.name] = linked
    end
  end
  return item.command, params, secret
end

--- A number as an object takes it: whole where its limits and step are, else as written.
--- @param item Extra The object.
--- @param value number The number.
--- @return string text The number as the object takes it.
function Extras.number(item, value)
  local whole = item.min % 1 == 0 and item.max % 1 == 0 and item.step % 1 == 0
  if whole then
    return string.format("%d", math.floor(value + 0.5))
  end
  local text = string.format("%.4f", value):gsub("0+$", ""):gsub("%.$", "")
  return text
end

return Extras
