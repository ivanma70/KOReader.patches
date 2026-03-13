local Device = require("device")
local Font = require("ui/font")
local userpatch = require("userpatch")
local _ = require("gettext")

local function getMenuItem(menu, ...)
    local function findItem(sub_items, texts)
        local find = {}
        texts = type(texts) == "table" and texts or { texts }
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

    return base_path
end

local function patchCoverBrowser(plugin)
    local BookInfoManager = require("bookinfomanager")
    local ListMenu = require("listmenu")

    local function getSetting(key)
        return BookInfoManager:getSetting("list_font_" .. key)
    end
    local function saveSetting(key, val)
        BookInfoManager:saveSetting("list_font_" .. key, val)
    end

    local ListMenuItem = userpatch.getUpValue(ListMenu._updateItemsBuildUI, "ListMenuItem")
    if not ListMenuItem then return end
    if ListMenuItem._fontpatch_applied then return end
    ListMenuItem._fontpatch_applied = true

    local original_update = ListMenuItem.update

    function ListMenuItem:update(...)
        local VerticalGroup = require("ui/widget/verticalgroup")
        local TextBoxWidget = require("ui/widget/textboxwidget")

        -- captured_bookinfo: { vgroup, wtitle, wauthors } — bookinfo path
        -- captured_dir:      first wide TextBoxWidget created for directories (wleft)
        -- captured_filename: last  wide TextBoxWidget created for files without bookinfo
        --                    (the repeat-loop creates several; the last one is the keeper)
        local captured_bookinfo = nil
        local captured_dir      = nil

        local orig_VG_new  = VerticalGroup.new
        local orig_TBW_new = TextBoxWidget.new

        VerticalGroup.new = function(klass, t, ...)
            local vg = orig_VG_new(klass, t, ...)
            if not captured_bookinfo and t and t[1] and type(t[1].text) == "string"
                and t[1].width and t[1].width > 100 then
                captured_bookinfo = { vgroup = vg, wtitle = t[1], wauthors = t[2] }
            end
            return vg
        end

        TextBoxWidget.new = function(klass, t, ...)
            local w = orig_TBW_new(klass, t, ...)
            if t and type(t.text) == "string" and t.width and t.width > 100 then
                if self.is_directory and not captured_dir then
                    captured_dir = w
                end
            end
            return w
        end

        original_update(self, ...)
        VerticalGroup.new = orig_VG_new
        TextBoxWidget.new = orig_TBW_new

        -- Rebuild a TextBoxWidget with a new font path/size.
        local function rebuildWidget(w, base_path, font_size, want_bold, want_italic)
            if not w then return end
            local cur_face = w.face
            local resolved
            if base_path then
                resolved = base_path
            else
                resolved = resolveVariant(cur_face and cur_face.ftname, want_bold, want_italic)
            end
            local new_size = font_size or (cur_face and cur_face.orig_size) or 18
            if resolved == (cur_face and cur_face.ftname)
                and new_size == (cur_face and cur_face.orig_size) then return end
            local new_face = resolved and Font:getFace(resolved, new_size)
            if not new_face or new_face == cur_face then return end
            w.face = new_face
            w:free(true)
            w:init()
        end

        -- Bookinfo found: apply title + authors fonts
        if captured_bookinfo and self.bookinfo_found and not self.is_directory then
            local tp = getSetting("title_path");   local ts = getSetting("title_size")
            local tb = getSetting("title_bold");   local ti = getSetting("title_italic")
            local ap = getSetting("authors_path"); local as = getSetting("authors_size")
            local ab = getSetting("authors_bold"); local ai = getSetting("authors_italic")
            if tp or ts or tb or ti or ap or as or ab or ai then
                rebuildWidget(captured_bookinfo.wtitle,   tp, ts, tb, ti)
                rebuildWidget(captured_bookinfo.wauthors, ap, as, ab, ai)
            end
        end

        -- Directory: apply folder font
        if captured_dir and self.is_directory then
            local fp = getSetting("folder_path")
            local fs = getSetting("folder_size")
            local fb = getSetting("folder_bold")
            local fi = getSetting("folder_italic")
            if fp or fs then
                rebuildWidget(captured_dir, fp, fs, fb, fi)
            end
        end
    end

    -- Menu
    local orig_addToMainMenu = plugin.addToMainMenu
    function plugin:addToMainMenu(menu_items)
        orig_addToMainMenu(self, menu_items)
        if menu_items.filebrowser_settings == nil then return end

        local item = getMenuItem(menu_items.filebrowser_settings, _("Mosaic and detailed list settings"))
        if not item then return end

        local function makeFontMenu(label, setting_path, setting_size, setting_bold, setting_italic, default_size)
            local FontList = require("fontlist")
            FontList:getFontList()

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
                        return _("Font size") .. ": " .. (getSetting(setting_size) or default_size)
                    end,
                    keep_menu_open = true,
                    callback = function()
                        local SpinWidget = require("ui/widget/spinwidget")
                        local UIManager  = require("ui/uimanager")
                        local spin = SpinWidget:new{
                            title_text = label .. " – " .. _("Font size"),
                            value      = getSetting(setting_size) or default_size,
                            value_min  = 8,
                            value_max  = 36,
                            value_step = 1,
                            ok_text    = _("Set"),
                            callback   = function(sw)
                                saveSetting(setting_size, sw.value)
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
                        saveSetting(setting_path,   nil)
                        saveSetting(setting_size,   nil)
                        saveSetting(setting_bold,   nil)
                        saveSetting(setting_italic, nil)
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
                        return getSetting(setting_path) == e.path
                    end,
                    keep_menu_open = true,
                    callback = function()
                        saveSetting(setting_path, e.path)
                        self.ui.file_chooser:updateItems()
                    end,
                })
            end

            return { text = label, sub_item_table = font_items }
        end

        local parent_text = _("Mosaic and detailed list settings")
        local entry_text  = _("List view font settings")
        if not getMenuItem(menu_items.filebrowser_settings, parent_text, entry_text) then
            item.sub_item_table[#item.sub_item_table].separator = true
            table.insert(item.sub_item_table, {
                text = entry_text,
                sub_item_table = {
                    makeFontMenu(_("Title font"),   "title_path",   "title_size",   "title_bold",   "title_italic",   24),
                    makeFontMenu(_("Authors font"),  "authors_path", "authors_size", "authors_bold", "authors_italic", 22),
                    makeFontMenu(_("Folder font"),   "folder_path",  "folder_size",  "folder_bold",  "folder_italic",  24),
                },
            })
        end
    end
end

userpatch.registerPatchPluginFunc("coverbrowser", patchCoverBrowser)
