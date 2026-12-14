--- Reading the XML that Director, its agents and the devices answer with, as lib.utils' ParseXml gives it: each
--- element by its name, a repeated one as a list, an empty one as an empty table, and one with attributes as a table
--- holding its text at 1.

require("lib.utils")

local Xml = {}

--- A document's tree.
--- @param xml any The document.
--- @return table<string, any> tree Each element by its name; empty where it is not a document.
function Xml.parse(xml)
  local ok, tree = pcall(ParseXml, tostring(xml or ""))
  return ok and type(tree) == "table" and tree or {}
end

--- What a document holds under its outer element, whatever that is named.
--- @param xml any The document.
--- @return any root Its elements by their names, or the text of one that holds only text; nil for none.
function Xml.root(xml)
  local _, root = next(Xml.parse(xml))
  return root
end

--- An element's text, the first one's where it repeats.
--- @param node any The element, as ParseXml gives it.
--- @return string|nil text Empty for an element with no text; nil where there is no element.
function Xml.text(node)
  if type(node) == "table" then
    if next(node) == nil then
      return ""
    end
    node = node[1]
  end
  return type(node) == "string" and node or nil
end

--- The elements of a tag that can repeat, a lone one as a list of one.
--- @param node any The element or elements, as ParseXml gives them.
--- @return any[] elements In their order; empty where there are none.
function Xml.list(node)
  if node == nil then
    return {}
  end
  return IsList(node) and node or { node }
end

return Xml
