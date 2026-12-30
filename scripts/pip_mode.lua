-- Pinned Picture-in-Picture (PiP) mode toggle for mpv
-- Keybind: Ctrl+p (configured in input.conf as: script-binding pip_mode/toggle-pip)
-- Shrinks window to bottom-right (30%-24-24) and pins it always-on-top so clicking outside never hides it.

local pip_active = false
local restore = nil

local function set_pip(enabled)
    if enabled == pip_active then return end
    if enabled then
        restore = {
            fullscreen = mp.get_property_native("fullscreen") == true,
            maximized  = mp.get_property_native("window-maximized") == true,
            ontop      = mp.get_property_native("ontop") == true,
            scale      = mp.get_property_number("current-window-scale"),
            geometry   = mp.get_property("geometry"),
        }
        pip_active = true
        mp.set_property_bool("fullscreen", false)
        mp.set_property_bool("window-maximized", false)
        mp.set_property("geometry", "30%-24-24")
        mp.set_property_bool("ontop", true)
        mp.osd_message("📌 PiP Mode ON (Pinned on top)", 2)
    else
        local r = restore or {}
        pip_active = false
        restore = nil
        mp.set_property_bool("fullscreen", false)
        mp.set_property_bool("window-maximized", false)
        local target_geom = (r.geometry and r.geometry ~= "") and r.geometry or "50%:50%"
        mp.set_property("geometry", target_geom)
        if r.scale then
            mp.set_property_number("current-window-scale", r.scale)
        end
        if r.maximized then
            mp.set_property_bool("window-maximized", true)
        end
        if r.fullscreen then
            mp.set_property_bool("fullscreen", true)
        end
        mp.set_property_bool("ontop", r.ontop == true)
        mp.osd_message("PiP Mode OFF", 1.5)
    end
end

local function toggle_pip()
    set_pip(not pip_active)
end

-- Keep state clean if user manually re-enters fullscreen
mp.observe_property("fullscreen", "bool", function(_, is_fs)
    if pip_active and is_fs then
        pip_active = false
        if restore and not restore.ontop then
            mp.set_property_bool("ontop", false)
        end
        restore = nil
    end
end)

mp.add_key_binding(nil, "toggle-pip", toggle_pip)
