-- UI Lock (Zen Mode) for mpv + material-osc
-- l -> Toggle Lock / Unlock UI (replaces default ab-loop)
-- Unlocked (Normal UI):
--   - Move mouse -> Lock icon pops up at top-center (away from title & window controls), auto-hides after 2.2s
--   - Click Lock icon (or press l) -> Locks UI
-- Locked:
--   - 100% clean screen (no UI, no static time, no seekbar, no cursor)
--   - Move mouse to top edge -> cursor appears & Unlock icon + dynamic "Current Time • Ends Time" fade in together
--   - Move mouse away -> icon, time & cursor fade away completely
--   - Click Unlock icon (or press l) -> Unlocks UI

local mp = require("mp")

local locked = false
local near_zone = false
local hovered = false
local unlocked_visible = false
local unlocked_hovered = false
local unlocked_click_bound = false

local prev_osd_level = nil
local prev_cursor_autohide = nil
local overlay = mp.create_osd_overlay("ass-events")

-- Smooth fade state (0.0 = invisible, 1.0 = visible)
local current_opacity = 0.0
local target_opacity = 0.0
local fade_timer = nil
local hide_timer = nil
local clock_timer = nil

-- Top-left corner
local BTN_SIZE = 34
local BTN_MARGIN_LEFT = 16
local BTN_Y = 14
local BTN_RADIUS = 10
local REVEAL_PAD = 95

-- Hold-to-peek remaining time overlay (keybind: t / T)
local peek_overlay = mp.create_osd_overlay("ass-events")
local peek_active = false
local peek_timer = nil

local BLOCKED_KEYS = {
    "MBTN_LEFT_DBL", "MBTN_RIGHT", "MBTN_MID",
    "WHEEL_UP", "WHEEL_DOWN", "WHEEL_LEFT", "WHEEL_RIGHT",
    "SPACE", "LEFT", "RIGHT", "UP", "DOWN", "PGUP", "PGDWN",
    "o", "O", "P", "i", "I", "TAB", "m",
    "[", "]", "{", "}", "BS",
    "kp4", "kp5", "kp6",
}

local function get_osd_dims()
    local w, h = mp.get_osd_size()
    if not w or w <= 0 then w = 1280 end
    if not h or h <= 0 then h = 720 end
    return w, h
end

local function get_button_rect()
    local w, h = get_osd_dims()
    local x1 = BTN_MARGIN_LEFT
    local y1 = BTN_Y
    local x2 = x1 + BTN_SIZE
    local y2 = y1 + BTN_SIZE
    return w, h, x1, y1, x2, y2
end

local function is_in_button(mx, my)
    if not mx or not my then return false end
    local _, _, x1, y1, x2, y2 = get_button_rect()
    return mx >= x1 and mx <= x2 and my >= y1 and my <= y2
end

local function is_in_reveal_zone(mx, my)
    if not mx or not my then return false end
    local _, _, _, _, x2, y2 = get_button_rect()
    return mx >= 0 and mx <= (x2 + REVEAL_PAD) and my >= 0 and my <= (y2 + REVEAL_PAD)
end

local function rounded_rect_ass(x1, y1, x2, y2, r)
    local c = r * 0.55
    return string.format(
        "m %d %d l %d %d b %d %d %d %d %d %d l %d %d b %d %d %d %d %d %d l %d %d b %d %d %d %d %d %d l %d %d b %d %d %d %d %d %d",
        x1 + r, y1,
        x2 - r, y1,
        x2 - r + c, y1, x2, y1 + r - c, x2, y1 + r,
        x2, y2 - r,
        x2, y2 - r + c, x2 - r + c, y2, x2 - r, y2,
        x1 + r, y2,
        x1 + r - c, y2, x1, y2 - r + c, x1, y2 - r,
        x1, y1 + r,
        x1, y1 + r - c, x1 + r - c, y1, x1 + r, y1
    )
end

local function alpha_hex(opacity, min_alpha)
    local a = math.floor(255 - (255 - min_alpha) * opacity + 0.5)
    if a < 0 then a = 0 elseif a > 255 then a = 255 end
    return string.format("%02X", a)
end

local function get_accent_bgr()
    local hex = "#00F5D4" -- Change this hex to match accent_color in material-osc.conf
    local r, g, b = hex:match("^#?(%x%x)(%x%x)(%x%x)$")
    if r then
        return (b .. g .. r):upper()
    end
    return "D4F500"
end

local function build_icon_ass(is_open_icon, opacity, is_hovered)
    if opacity <= 0.01 then return "" end

    local _, _, x1, y1, x2, y2 = get_button_rect()

    local bg_alpha = alpha_hex(opacity, is_hovered and 115 or 205)
    local border_alpha = alpha_hex(opacity, is_hovered and 60 or 235)
    local icon_alpha = alpha_hex(opacity, is_hovered and 20 or 130)
    local border_color = is_hovered and get_accent_bgr() or "FFFFFF"

    local pill_path = rounded_rect_ass(x1, y1, x2, y2, BTN_RADIUS)
    local pill = string.format(
        "{\\an7\\pos(0,0)\\bord1\\shad0\\1c&H101014&\\1a&H%s&\\3c&H%s&\\3a&H%s&\\p1}%s{\\p0}",
        bg_alpha, border_color, border_alpha, pill_path
    )

    local ix = math.floor((x1 + x2) / 2) - 11
    local iy = math.floor((y1 + y2) / 2) - 11

    local icon_path
    if is_open_icon then
        icon_path =
            "m 6 10 l 6 7 b 6 2 16 2 16 7 l 14 7 b 14 4 8 4 8 7 l 8 10 l 18 10 l 19 11 l 19 20 l 18 21 l 4 21 l 3 20 l 3 11 l 4 10 l 6 10 " ..
            "m 11 13 b 12 13 13 14 13 15 b 13 16 12 17 11 17 b 10 17 9 16 9 15 b 9 14 10 13 11 13"
    else
        icon_path =
            "m 6 10 l 6 7 b 6 2 16 2 16 7 l 16 10 l 18 10 l 19 11 l 19 20 l 18 21 l 4 21 l 3 20 l 3 11 l 4 10 l 6 10 " ..
            "m 8 10 l 14 10 l 14 7 b 14 4 8 4 8 7 l 8 10 " ..
            "m 11 13 b 12 13 13 14 13 15 b 13 16 12 17 11 17 b 10 17 9 16 9 15 b 9 14 10 13 11 13"
    end

    local icon = string.format(
        "{\\an7\\pos(%d,%d)\\fscx82\\fscy82\\bord0\\shad0\\1c&HFFFFFF&\\1a&H%s&\\p1}%s{\\p0}",
        ix + 2, iy + 2, icon_alpha, icon_path
    )

    return pill .. "\n" .. icon
end

local function build_clock_ass(opacity)
    if opacity <= 0.01 then return "" end

    local now_s = (os.date("%I:%M %p", os.time()):gsub("^0", ""))
    local rem = mp.get_property_number("time-remaining", nil)
    local spd = mp.get_property_number("speed", 1) or 1
    if spd <= 0 then spd = 1 end

    local text = now_s
    if rem and rem > 0 then
        local end_s = (os.date("%I:%M %p", os.time() + math.floor(rem / spd)):gsub("^0", ""))
        text = now_s .. "  •  Ends " .. end_s
    end

    local _, _, _, y1, x2, y2 = get_button_rect()
    local tx = x2 + 14
    local ty = math.floor((y1 + y2) / 2)

    local text_alpha = alpha_hex(opacity, 15)
    local bord_alpha = alpha_hex(opacity, 55)
    local shad_alpha = alpha_hex(opacity, 120)

    return string.format(
        "{\\an4\\pos(%d,%d)\\fnSegoe UI\\fs15\\b1\\bord1.2\\shad1\\1c&HFFFFFF&\\1a&H%s&\\3c&H000000&\\3a&H%s&\\4c&H000000&\\4a&H%s&}%s",
        tx, ty, text_alpha, bord_alpha, shad_alpha, text
    )
end

local function render_overlay()
    if current_opacity <= 0.01 then
        overlay:remove()
        return
    end

    local w, h = get_osd_dims()
    overlay.res_x = w
    overlay.res_y = h

    local parts = {}
    if locked then
        local icon_ass = build_icon_ass(hovered, current_opacity, hovered)
        if icon_ass ~= "" then table.insert(parts, icon_ass) end
        local clock_ass = build_clock_ass(current_opacity)
        if clock_ass ~= "" then table.insert(parts, clock_ass) end
    else
        local icon_ass = build_icon_ass(not unlocked_hovered, current_opacity, unlocked_hovered)
        if icon_ass ~= "" then table.insert(parts, icon_ass) end
    end

    if #parts == 0 then
        overlay:remove()
    else
        overlay.data = table.concat(parts, "\n")
        overlay:update()
    end
end

local function step_fade()
    local diff = target_opacity - current_opacity
    if math.abs(diff) < 0.05 then
        current_opacity = target_opacity
        render_overlay()
        if fade_timer then
            fade_timer:kill()
            fade_timer = nil
        end
        return
    end

    current_opacity = current_opacity + diff * 0.32
    render_overlay()
end

local function set_target_opacity(val)
    target_opacity = val
    if not fade_timer then
        fade_timer = mp.add_periodic_timer(0.016, step_fade)
    end
end

local function on_osd_dimensions()
    if current_opacity > 0.01 then
        render_overlay()
    end
end

local lock_ui -- forward declaration
local unlock_ui -- forward declaration

local function set_unlocked_click_binding(enable)
    if enable and not unlocked_click_bound then
        mp.add_forced_key_binding("MBTN_LEFT", "ui_lock_unlocked_click", lock_ui)
        unlocked_click_bound = true
    elseif not enable and unlocked_click_bound then
        mp.remove_key_binding("ui_lock_unlocked_click")
        unlocked_click_bound = false
    end
end

local last_rearm_at = 0
local function arm_unlocked_hide_timer()
    local now = mp.get_time()
    if hide_timer and (now - last_rearm_at) < 0.30 then
        return
    end
    last_rearm_at = now
    if hide_timer then
        hide_timer:kill()
        hide_timer = nil
    end
    hide_timer = mp.add_timeout(2.2, function()
        hide_timer = nil
        if not locked and not unlocked_hovered then
            unlocked_visible = false
            set_target_opacity(0.0)
        end
    end)
end

local function on_unlocked_mouse_move(_, pos)
    if locked then return end
    if not pos or pos.x < 0 or pos.y < 0 then
        if unlocked_hovered then
            unlocked_hovered = false
            set_unlocked_click_binding(false)
            render_overlay()
        end
        return
    end

    local now_hovered = is_in_button(pos.x, pos.y)
    set_unlocked_click_binding(now_hovered)

    if not unlocked_visible then
        unlocked_visible = true
        set_target_opacity(1.0)
    end

    if now_hovered then
        if hide_timer then
            hide_timer:kill()
            hide_timer = nil
        end
    else
        arm_unlocked_hide_timer()
    end

    if now_hovered ~= unlocked_hovered then
        unlocked_hovered = now_hovered
        render_overlay()
    end
end

local function on_locked_mouse_move()
    if not locked then return end
    local pos = mp.get_property_native("mouse-pos")
    local now_near = pos and is_in_reveal_zone(pos.x, pos.y) or false
    local now_hovered = pos and is_in_button(pos.x, pos.y) or false

    if now_near ~= near_zone then
        near_zone = now_near
        if near_zone then
            mp.set_property("cursor-autohide", "no")
            set_target_opacity(1.0)
        else
            mp.set_property("cursor-autohide", "always")
            set_target_opacity(0.0)
        end
    end

    if now_hovered ~= hovered then
        hovered = now_hovered
        if current_opacity > 0.01 then
            render_overlay()
        end
    end
end

local function on_locked_mouse_leave()
    if not locked then return end
    near_zone = false
    hovered = false
    mp.set_property("cursor-autohide", "always")
    set_target_opacity(0.0)
end

local function on_locked_left_click()
    if not locked then return end
    local pos = mp.get_property_native("mouse-pos")
    if pos and is_in_button(pos.x, pos.y) then
        unlock_ui()
    end
end

local function noop() end

lock_ui = function()
    if locked then return end
    locked = true
    near_zone = false
    hovered = false
    unlocked_visible = false
    unlocked_hovered = false
    set_unlocked_click_binding(false)

    if hide_timer then
        hide_timer:kill()
        hide_timer = nil
    end
    if fade_timer then
        fade_timer:kill()
        fade_timer = nil
    end

    current_opacity = 0.0
    target_opacity = 0.0

    prev_osd_level = mp.get_property_number("osd-level", 1)
    prev_cursor_autohide = mp.get_property("cursor-autohide", "1000")

    mp.set_property_number("osd-level", 0)
    mp.set_property("cursor-autohide", "always")
    mp.commandv("script-message", "material-osc-lock")

    mp.add_forced_key_binding("l", "ui_lock_toggle_key", unlock_ui)
    mp.add_forced_key_binding("Ctrl+l", "ui_lock_toggle_key_upper", unlock_ui)
    mp.add_forced_key_binding("MOUSE_MOVE", "ui_lock_mouse_move", on_locked_mouse_move)
    mp.add_forced_key_binding("MOUSE_LEAVE", "ui_lock_mouse_leave", on_locked_mouse_leave)
    mp.add_forced_key_binding("MBTN_LEFT", "ui_lock_mbtn_left", on_locked_left_click)

    for idx, key in ipairs(BLOCKED_KEYS) do
        mp.add_forced_key_binding(key, "ui_lock_block_" .. idx, noop)
    end

    clock_timer = mp.add_periodic_timer(1.0, function()
        if locked and current_opacity > 0.01 then
            render_overlay()
        end
    end)

    overlay:remove()
end

unlock_ui = function()
    if not locked then return end
    locked = false
    near_zone = false
    hovered = false
    current_opacity = 0.0
    target_opacity = 0.0

    if fade_timer then
        fade_timer:kill()
        fade_timer = nil
    end
    if clock_timer then
        clock_timer:kill()
        clock_timer = nil
    end

    overlay:remove()

    mp.remove_key_binding("ui_lock_toggle_key")
    mp.remove_key_binding("ui_lock_toggle_key_upper")
    mp.remove_key_binding("ui_lock_mouse_move")
    mp.remove_key_binding("ui_lock_mouse_leave")
    mp.remove_key_binding("ui_lock_mbtn_left")
    for idx = 1, #BLOCKED_KEYS do
        mp.remove_key_binding("ui_lock_block_" .. idx)
    end

    if prev_osd_level ~= nil then
        mp.set_property_number("osd-level", prev_osd_level)
        prev_osd_level = nil
    else
        mp.set_property_number("osd-level", 1)
    end

    if prev_cursor_autohide ~= nil then
        mp.set_property("cursor-autohide", prev_cursor_autohide)
        prev_cursor_autohide = nil
    else
        mp.set_property("cursor-autohide", "1000")
    end

    mp.commandv("script-message", "material-osc-unlock")
    mp.osd_message("UI Unlocked", 1.2)
end

local function toggle_ui_lock()
    if locked then
        unlock_ui()
    else
        lock_ui()
    end
end

mp.observe_property("osd-dimensions", "native", on_osd_dimensions)
mp.observe_property("mouse-pos", "native", on_unlocked_mouse_move)

mp.add_key_binding("l", "toggle", toggle_ui_lock)
mp.add_key_binding("Ctrl+l", "toggle-upper", toggle_ui_lock)

-- Hold 't' to dynamically peek remaining minutes + end time (top-center pill)
local function render_peek_remaining()
    if not peek_active then
        peek_overlay:remove()
        return
    end

    local rem = mp.get_property_number("time-remaining", nil)
    if not rem then
        peek_overlay:remove()
        return
    end

    local spd = mp.get_property_number("speed", 1) or 1
    if spd <= 0 then spd = 1 end
    local real_rem = math.max(0, math.floor((rem / spd) + 0.5))
    local hrs = math.floor(real_rem / 3600)
    local mins = math.floor((real_rem % 3600) / 60)
    local secs = real_rem % 60

    local rem_str
    if hrs > 0 then
        rem_str = string.format("%dh %dm left", hrs, mins)
    elseif mins > 0 then
        rem_str = string.format("%dm %02ds left", mins, secs)
    else
        rem_str = string.format("%ds left", secs)
    end

    local end_s = (os.date("%I:%M %p", os.time() + real_rem):gsub("^0", ""))
    local spd_str = (math.abs(spd - 1.0) > 0.01) and string.format("  •  %.2gx", spd) or ""
    local text = rem_str .. "  •  Ends " .. end_s .. spd_str

    local w, h = get_osd_dims()
    peek_overlay.res_x = w
    peek_overlay.res_y = h

    local pw = math.max(220, #text * 9 + 34)
    local ph = 38
    local px1 = math.floor((w - pw) / 2)
    local py1 = 16
    local px2 = px1 + pw
    local py2 = py1 + ph
    local bgr = get_accent_bgr()
    local pill = string.format(
        "{\\an7\\pos(0,0)\\bord1.2\\shad0\\1c&H101414&\\1a&H%s&\\3c&H%s&\\3a&H65&\\p1}%s{\\p0}",
        "38", bgr, rounded_rect_ass(px1, py1, px2, py2, 19)
    )
    local label = string.format(
        "{\\an5\\pos(%d,%d)\\fnSegoe UI\\fs16\\b1\\bord0\\shad0\\1c&H%s&\\1a&H00&}%s",
        math.floor(w / 2), math.floor((py1 + py2) / 2), bgr, text
    )
    peek_overlay.data = pill .. "\n" .. label
    peek_overlay:update()
end

local function on_peek_remaining_key(event)
    local kind = event and event.event
    if kind == "down" or kind == "press" then
        if not peek_active then
            peek_active = true
            render_peek_remaining()
            if peek_timer then peek_timer:kill() end
            peek_timer = mp.add_periodic_timer(0.5, render_peek_remaining)
        end
    elseif kind == "up" or kind == "canceled" then
        peek_active = false
        if peek_timer then
            peek_timer:kill()
            peek_timer = nil
        end
        peek_overlay:remove()
    end
end

mp.add_forced_key_binding("t", "peek-remaining", on_peek_remaining_key, {complex = true, repeatable = false})
mp.add_forced_key_binding("T", "peek-remaining-upper", on_peek_remaining_key, {complex = true, repeatable = false})
