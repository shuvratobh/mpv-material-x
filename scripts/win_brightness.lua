-- win_brightness.lua — Adjust Windows system/display backlight brightness from inside mpv (WMI).

local mp = require('mp')
local msg = require('mp.msg')

local STEP = 5
local cached_brightness = nil
local apply_timer = nil
local busy = false
local queued_target = nil

local function clamp(val, lo, hi)
    if val < lo then return lo end
    if val > hi then return hi end
    return val
end

local function fetch_brightness(cb)
    mp.command_native_async({
        name = 'subprocess',
        playback_only = false,
        capture_stdout = true,
        capture_stderr = true,
        args = {
            'powershell.exe', '-NoProfile', '-WindowStyle', 'Hidden', '-Command',
            '(Get-CimInstance -Namespace root/WMI -ClassName WmiMonitorBrightness | Select-Object -First 1 -ExpandProperty CurrentBrightness)',
        },
    }, function(ok, res)
        local num = ok and res and res.status == 0 and tonumber((res.stdout or ''):match('%d+'))
        if num then
            cached_brightness = clamp(num, 0, 100)
        end
        if cb then cb(cached_brightness) end
    end)
end

local function apply_brightness(val)
    if busy then
        queued_target = val
        return
    end
    busy = true
    local cmd = string.format(
        'Get-CimInstance -Namespace root/WMI -ClassName WmiMonitorBrightnessMethods | ForEach-Object { Invoke-CimMethod -InputObject $_ -MethodName WmiSetBrightness -Arguments @{Timeout=1; Brightness=%d} | Out-Null }',
        val
    )
    mp.command_native_async({
        name = 'subprocess',
        playback_only = false,
        capture_stdout = true,
        capture_stderr = true,
        args = { 'powershell.exe', '-NoProfile', '-WindowStyle', 'Hidden', '-Command', cmd },
    }, function(ok, res)
        busy = false
        if not ok or not res or res.status ~= 0 then
            msg.warn('Failed to set Windows display brightness')
        end
        if queued_target ~= nil then
            local next_val = queued_target
            queued_target = nil
            if next_val ~= val then
                apply_brightness(next_val)
            end
        end
    end)
end

local function adjust_brightness(delta)
    local function step_with(base)
        if not base then
            mp.osd_message('Display Brightness: unsupported on this monitor', 2.5)
            return
        end
        local target = clamp(base + delta, 0, 100)
        cached_brightness = target
        mp.osd_message(string.format('Display Brightness: %d%%', target), 1.5)

        if apply_timer then apply_timer:kill() end
        apply_timer = mp.add_timeout(0.08, function()
            apply_brightness(target)
        end)
    end

    if cached_brightness ~= nil then
        step_with(cached_brightness)
    else
        fetch_brightness(step_with)
    end
end

-- Prime cache on startup so the first keypress responds instantaneously
fetch_brightness()

mp.add_key_binding(nil, 'brightness-up', function() adjust_brightness(STEP) end, { repeatable = true })
mp.add_key_binding(nil, 'brightness-down', function() adjust_brightness(-STEP) end, { repeatable = true })
