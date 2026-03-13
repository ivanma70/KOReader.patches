local BD = require("ui/bidi")
local Font = require("ui/font")
local TextBoxWidget = require("ui/widget/textboxwidget")
local VerticalGroup = require("ui/widget/verticalgroup")
local LeftContainer = require("ui/widget/container/leftcontainer")
local userpatch = require("userpatch")
local _ = require("gettext")

local MAX_TAGS = 3

local function getMenuItem(menu, ...)
    local function findItem(sub_items, texts)
        local find = {}
        local texts = type(texts) == "table" and texts or { texts }
        for _, text in ipairs(texts) do find[text] = true end
        for _, item in ipairs(sub_items) do
            local text = item.text or (item.text_func and item.text_func())
            if text and find[text] then return item end
        end
    end
    local sub_items, item
    for _, texts in ipairs { ... } do
        sub_items = (item or menu).sub_item_table
        if not sub_items then return end
        item = findItem(sub_items, texts)
        if not item then return end
    end
    return item
end

-- Derive font family name by stripping common style suffixes.
local function fontFamily(name)
    return (name
        :gsub("%s+Bold%s+Italic$", "")
        :gsub("%s+Italic%s+Bold$", "")
        :gsub("%s+Bold$",          "")
        :gsub("%s+Italic$",        "")
        :gsub("%s+Regular$",       "")
        :gsub("%s+Medium$",        "")
        :gsub("%s+Light$",         "")
        :gsub("%s+Thin$",          "")
        :gsub("%s+Black$",         "")
        :gsub("%s+SemiBold$",      "")
        :gsub("%s+ExtraBold$",     "")
    )
end

-- Given a base font path and desired bold/italic flags, return the best
-- matching path from FontList. Falls back to base_path if not found.
local function resolveVariant(base_path, want_bold, want_italic)
    if not base_path then return nil end
    want_bold   = want_bold   and true or false
    want_italic = want_italic and true or false
    if not want_bold and not want_italic then return base_path end

    local FontList = require("fontlist")
    FontList:getFontList()

    local base_entry = FontList.fontinfo[base_path]
    if not base_entry or not base_entry[1] then return base_path end
    local base_family = fontFamily(base_entry[1].name)

    for path, coll in pairs(FontList.fontinfo) do
        for _, v in ipairs(coll) do
            if v.name
                and fontFamily(v.name) == base_family
                and (v.bold   or false) == want_bold
                and (v.italic or false) == want_italic
            then
                return path
            end
        end
    end

    return base_path  -- no variant found, keep regular
end

local function patchCoverBrowser(plugin)
    local ListMenu = require("listmenu")
    local ListMenuItem = userpatch.getUpValue(ListMenu._updateItemsBuildUI, "ListMenuItem")
    if not ListMenuItem then return end
    if ListMenuItem._yeartags_patch_applied then return end
    ListMenuItem._yeartags_patch_applied = true

    local BookInfoManager = require("bookinfomanager")

    local function getSetting()
        return not BookInfoManager:getSetting("hide_year_tags_line")
    end
    local function toggleSetting()
        BookInfoManager:toggleSetting("hide_year_tags_line")
    end

    local original_update = ListMenuItem.update

    function ListMenuItem:update(...)
        local captured = nil

        local orig_VG_new = VerticalGroup.new
        VerticalGroup.new = function(klass, t, ...)
            local vg = orig_VG_new(klass, t, ...)
            if not captured and t and t[1] and type(t[1].text) == "string"
                and t[1].width and t[1].width > 100 then
                local ref = t[2] or t[1]
                captured = {
                    vgroup   = vg,
                    face     = ref.face,
                    fgcolor  = ref.fgcolor,
                    width    = t[1].width,
                }
            end
            return vg
        end

        original_update(self, ...)

        VerticalGroup.new = orig_VG_new

        if not getSetting() then return end
        if not captured or not self.bookinfo_found or self.is_directory then return end

        local bookinfo = BookInfoManager:getBookInfo(self.filepath, false)
        if not bookinfo then return end

        if not bookinfo.keywords or bookinfo.keywords == "" then return end
        local tags = {}
        for tag in bookinfo.keywords:gmatch("[^,\n]+") do
            tag = tag:match("^%s*(.-)%s*$")
            if tag ~= "" then
                table.insert(tags, tag)
                if #tags >= MAX_TAGS then break end
            end
        end
        if #tags == 0 then return end

        local line_text = table.concat(tags, "  ·  ")

        -- Resolve font path with bold/italic variant lookup
        local tags_path   = BookInfoManager:getSetting("list_font_tags_path")
        local tags_size   = BookInfoManager:getSetting("list_font_tags_size")
        local tags_bold   = BookInfoManager:getSetting("list_font_tags_bold")
        local tags_italic = BookInfoManager:getSetting("list_font_tags_italic")

        -- If the user explicitly chose a font path, use it directly (it already
        -- encodes the variant). Only apply bold/italic toggles when no explicit
        -- path is set (operate on top of the inherited authors face).
        local resolved_path
        if tags_path then
            resolved_path = tags_path
        else
            local fallback = captured.face and captured.face.ftname
            resolved_path = resolveVariant(fallback, tags_bold, tags_italic)
        end

        local tags_face
        if resolved_path or tags_size then
            local path = resolved_path or (captured.face and captured.face.ftname) or "cfont"
            local size = tags_size or (captured.face and captured.face.orig_size) or 14
            tags_face = Font:getFace(path, size)
        end
        if not tags_face then
            local authors_size = captured.face and captured.face.orig_size or 14
            tags_face = Font:getFace(
                captured.face and captured.face.ftname or "cfont",
                math.max(8, authors_size - 2)
            )
        end

        local wtags = TextBoxWidget:new{
            text     = BD.auto(line_text),
            face     = tags_face,
            width    = captured.width,
            height_adjust = true,
            height_overflow_show_ellipsis = true,
            alignment = "left",
            fgcolor  = captured.fgcolor,
        }

        local used_h = 0
        for i = 1, #captured.vgroup do
            local w = captured.vgroup[i]
            if w and w.getSize then
                used_h = used_h + w:getSize().h
            end
        end
        local available_h = self.height - used_h
        if wtags:getSize().h > available_h then
            local tags_h = math.max(wtags:getLineHeight(), available_h)
            wtags:free()
            wtags = TextBoxWidget:new{
                text     = BD.auto(line_text),
                face     = tags_face,
                width    = captured.width,
                height   = tags_h,
                height_adjust = true,
                height_overflow_show_ellipsis = true,
                alignment = "left",
                fgcolor  = captured.fgcolor,
            }
        end

        table.insert(captured.vgroup, wtags)
    end

    -- Menu
    local orig_addToMainMenu = plugin.addToMainMenu
    function plugin:addToMainMenu(menu_items)
        orig_addToMainMenu(self, menu_items)
        if menu_items.filebrowser_settings == nil then return end

        local item = getMenuItem(menu_items.filebrowser_settings, _("Mosaic and detailed list settings"))
        if not item then return end

        -- Toggle show/hide
        local setting_text = _("Show tags line")
        if not getMenuItem(menu_items.filebrowser_settings,
            _("Mosaic and detailed list settings"), setting_text) then
            table.insert(item.sub_item_table, {
                text = setting_text,
                checked_func = function() return getSetting() end,
                callback = function()
                    toggleSetting()
                    self.ui.file_chooser:updateItems()
                end,
            })
        end

        -- Font picker for tags
        local font_entry_text = _("Tags font")
        if not getMenuItem(menu_items.filebrowser_settings,
            _("Mosaic and detailed list settings"), font_entry_text) then

            local FontList = require("fontlist")
            FontList:getFontList()

            -- List all faces: regular, bold, italic, bold+italic
            local font_entries = {}
            for path, coll in pairs(FontList.fontinfo) do
                for _, v in ipairs(coll) do
                    if v.name then
                        table.insert(font_entries, { path = path, name = v.name, faceindex = v.faceindex })
                    end
                end
            end
            table.sort(font_entries, function(a, b) return a.name < b.name end)

            local function sizeItem()
                return {
                    text_func = function()
                        return _("Font size") .. ": " .. (BookInfoManager:getSetting("list_font_tags_size") or 18)
                    end,
                    keep_menu_open = true,
                    callback = function()
                        local SpinWidget = require("ui/widget/spinwidget")
                        local UIManager  = require("ui/uimanager")
                        local spin = SpinWidget:new{
                            title_text = font_entry_text .. " – " .. _("Font size"),
                            value      = BookInfoManager:getSetting("list_font_tags_size") or 18,
                            value_min  = 8,
                            value_max  = 36,
                            value_step = 1,
                            ok_text    = _("Set"),
                            callback   = function(sw)
                                BookInfoManager:saveSetting("list_font_tags_size", sw.value)
                                self.ui.file_chooser:updateItems()
                            end,
                        }
                        UIManager:show(spin)
                    end,
                }
            end

            local function resetItem()
                return {
                    text = _("Reset to default"),
                    callback = function()
                        BookInfoManager:saveSetting("list_font_tags_path",   nil)
                        BookInfoManager:saveSetting("list_font_tags_size",   nil)
                        BookInfoManager:saveSetting("list_font_tags_bold",   nil)
                        BookInfoManager:saveSetting("list_font_tags_italic", nil)
                        self.ui.file_chooser:updateItems()
                    end,
                }
            end

            local font_items = { sizeItem(), resetItem() }
            for _, entry in ipairs(font_entries) do
                local e = entry
                table.insert(font_items, {
                    text = e.name,
                    font_func = function(size)
                        return Font:getFace(e.path, size, e.faceindex)
                    end,
                    radio = true,
                    checked_func = function()
                        return BookInfoManager:getSetting("list_font_tags_path") == e.path
                    end,
                    keep_menu_open = true,
                    callback = function()
                        BookInfoManager:saveSetting("list_font_tags_path", e.path)
                        self.ui.file_chooser:updateItems()
                    end,
                })
            end

            table.insert(item.sub_item_table, {
                text = font_entry_text,
                sub_item_table = font_items,
            })
        end
    end
end

userpatch.registerPatchPluginFunc("coverbrowser", patchCoverBrowser)
