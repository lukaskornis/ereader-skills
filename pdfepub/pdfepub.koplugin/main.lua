--[[ Convert to EPUB: a long-press button that turns a PDF with a text layer into a reflowable EPUB
(a kepub on Kobo) next to it. Works in the file browser and in Shelf's book menu. ]]
local Device = require("device")
local InfoMessage = require("ui/widget/infomessage")
local Trapper = require("ui/trapper")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local lfs = require("libs/libkoreader-lfs")
local _ = require("gettext")

local DIR = debug.getinfo(1, "S").source:match("^@(.*/)") or "./"

local PdfEpub = WidgetContainer:extend{
    name = "pdfepub",
    is_doc_only = false,
}

local has_text = {} -- path .. mtime -> boolean, so a long-press opens each PDF once

local function convertModule()
    return dofile(DIR .. "convert.lua")
end

local function isPdf(path)
    return path:lower():match("%.pdf$") ~= nil
end

function PdfEpub.outPath(path)
    local base = path:gsub("%.[Pp][Dd][Ff]$", "")
    return base .. (Device:isKobo() and ".kepub.epub" or ".epub")
end

function PdfEpub.canConvert(path)
    if not path or not isPdf(path) then return false end
    local mtime = lfs.attributes(path, "modification")
    if not mtime then return false end
    local key = path .. mtime
    if has_text[key] == nil then has_text[key] = convertModule().hasText(path) end
    return has_text[key]
end

function PdfEpub:init()
    if not self.ui.addFileDialogButtons then return end
    self.ui:addFileDialogButtons("pdfepub", function(file, is_file)
        if not is_file or not PdfEpub.canConvert(file) then return nil end
        return { { text = _("Convert to EPUB"), callback = function()
            -- The long-press dialog belongs to the file chooser, history or collections, and is not passed in;
            -- it is the top widget while its button runs.
            UIManager:close(UIManager:getNthTopWidget(1))
            self:convert(file, function()
                if self.ui.file_chooser then self.ui.file_chooser:refreshPath() end
            end)
        end } }
    end)
end

-- The button row for a menu, or nil when the file is not a PDF with text. close shuts the menu first.
function PdfEpub:menuRow(path, close, on_done)
    if not PdfEpub.canConvert(path) then return nil end
    return { { text = _("Convert to EPUB"), callback = function()
        close()
        self:convert(path, on_done)
    end } }
end

-- Converts in a subprocess behind a cancellable message; on_done(out_path) runs after a success.
function PdfEpub:convert(path, on_done)
    local out_path = PdfEpub.outPath(path)
    Trapper:wrap(function()
        local completed, result, reason = Trapper:dismissableRunInSubprocess(function()
            return convertModule().run(path, out_path, Device:isKobo())
        end, _("Converting to EPUB…\nTap to cancel."))
        if not completed then
            os.remove(out_path .. ".tmp")
            return
        end
        if not result then
            UIManager:show(InfoMessage:new{ text = reason or _("Could not convert this PDF.") })
            return
        end
        UIManager:show(InfoMessage:new{ text = _("Saved as ") .. result:match("[^/]+$"), timeout = 3 })
        if on_done then on_done(result) end
    end)
end

return PdfEpub
