-- Dynamic audio device switcher for mpv
-- a  -> cycle through connected audio output devices (skips "auto" unless no other device exists)
-- A  -> open mpv's interactive audio device picker (select/select-audio-device)

local function get_devices(skip_auto)
    local list = mp.get_property_native("audio-device-list") or {}
    if not skip_auto then return list end
    local real = {}
    for _, d in ipairs(list) do
        if d.name ~= "auto" then
            table.insert(real, d)
        end
    end
    return (#real > 0) and real or list
end

local function cycle_audio_device()
    local devices = get_devices(true)
    if #devices == 0 then
        mp.osd_message("No audio devices found", 2)
        return
    end

    local current = mp.get_property("audio-device", "auto")
    local idx = 0
    for i, d in ipairs(devices) do
        if d.name == current then
            idx = i
            break
        end
    end

    local next_idx = (idx % #devices) + 1
    local target = devices[next_idx]
    mp.set_property("audio-device", target.name)
    local label = (target.description and target.description ~= "") and target.description or target.name
    mp.osd_message(string.format("🔊 Audio (%d/%d): %s", next_idx, #devices, label), 2.5)
end

local function pick_audio_device()
    mp.command("script-binding select/select-audio-device")
end

mp.add_key_binding(nil, "cycle-audio-device", cycle_audio_device)
mp.add_key_binding(nil, "select-audio-device", pick_audio_device)
