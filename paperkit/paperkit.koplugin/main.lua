-- Paper kit ships as a plugin so it installs and loads like the apps; the apps require paper.* from here.
local WidgetContainer = require("ui/widget/container/widgetcontainer")

return WidgetContainer:extend{ name = "paperkit", is_doc_only = false }
