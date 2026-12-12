local U = {version = '1.6.1', release_url = 'https://github.com/andrewleeog/PowerBalatro/releases/latest'}
local function version(text)
    if type(text) ~= 'string' then return end
    local a, b, c = text:match('^v?(%d+)%.(%d+)%.(%d+)$')
    if a then return {tonumber(a), tonumber(b), tonumber(c)} end
end
function U.newer(remote, installed)
    local a, b = version(remote), version(installed)
    if not a or not b then return false end
    for i = 1, 3 do if a[i] ~= b[i] then return a[i] > b[i] end end
    return false
end
local JSON = require('powerbalatro.updates.json')
U.status = 'Update check has not run yet.'
U.startup_check = true
local settings_file = 'PowerBalatroUpdateSettings.json'
local function clock() return love.timer.getTime() end

function U.start(manual)
    if U.busy then return false end
    if U.last_check and clock() - U.last_check < 30 then
        if manual then U.status = 'Please wait 30 seconds between checks.' end
        return false
    end
    U.last_check = clock()
    local ok = pcall(function()
        U.check_id = (U.check_id or 0) + 1
        local channel_name = 'powerbalatro-update-notifications-' .. U.check_id
        U.channel = love.thread.getChannel(channel_name)
        U.channel:clear()
        -- The worker has no upvalues: bytecode needs no mod paths or thread-local preloads.
        local worker = require('powerbalatro.updates.network')
        U.thread = love.thread.newThread(string.dump(worker))
        U.thread:start(channel_name)
    end)
    U.busy = ok
    U.status = ok and 'Checking GitHub...' or 'Update check unavailable. Use the release page.'
    return ok
end

function U.tick()
    if not G or not G.STAGES or not G.FUNCS then return end
    if not U.attempted then
        U.attempted = true
        local ok, settings = pcall(function() return JSON.decode(love.filesystem.read(settings_file) or '{}') end)
        if ok and type(settings) == 'table' and type(settings.startup_check) == 'boolean' then U.startup_check = settings.startup_check end
        if U.startup_check then U.start() end
    end
    local changed = false
    if U.busy then
        local result = U.channel:pop()
        if result then
            U.busy, changed = false, true
            local ok, release = pcall(JSON.decode, result.body or '')
            if result.status == 200 and ok and type(release) == 'table' and release.draft == false
                and release.prerelease == false and version(release.tag_name) then
                U.available = U.newer(release.tag_name, U.version) and release.tag_name or nil
                U.status = U.available and ('New version: ' .. U.available) or 'You are up to date.'
            else
                U.status = 'Cannot check GitHub right now. Try again later or open the release page.'
            end
        elseif U.thread:getError() or clock() - U.last_check > 25 then
            U.busy, changed = false, true
            U.status = 'Update check failed or timed out. Use the release page.'
        end
    end
    if changed and G.OVERLAY_MENU and G.OVERLAY_MENU.definition == U.definition then U.open() end
    if U.available and U.notified ~= U.available and not G.OVERLAY_MENU then
        if G.STAGE == G.STAGES.MAIN_MENU and G.MAIN_MENU_UI then
            U.notified = U.available
            U.open(false)
        elseif G.STAGE == G.STAGES.RUN and G.STATE_COMPLETE and G.STATE == G.STATES.BLIND_SELECT and attention_text then
            U.notified = U.available
            attention_text{text = 'PowerBalatro ' .. U.available .. ' available! See PowerBalatro > Updates',
                scale = 0.3, hold = 5, colour = G.C.BLUE, major = G.ROOM, align = 'cm', offset = {x = 0, y = -3}}
        end
    end
end
local function row(text)
    return {n = G.UIT.R, config = {align = 'cm', padding = 0.06}, nodes = {
        {n = G.UIT.T, config = {text = text, scale = 0.3, colour = G.C.UI.TEXT_LIGHT, shadow = false}},
    }}
end
function U.open(from_stats)
    if from_stats ~= nil then U.from_stats = from_stats end
    local contents = {row('PowerBalatro Updates'), row('Installed: ' .. U.version)}
    if U.available then contents[#contents + 1] = row('Update available: ' .. U.available) end
    -- Keep status lines short enough for the options overlay.
    local status = U.status
    while #status > 65 do
        local cut = status:sub(1, 65):match('^.*() ') or 65
        contents[#contents + 1] = row(status:sub(1, cut))
        status = status:sub(cut + 1)
    end
    contents[#contents + 1] = row(status)
    contents[#contents + 1] = UIBox_button{label = {U.busy and 'Checking...' or 'Check Now'},
        button = U.busy and 'nil' or 'powerbalatro_check_update', minw = 4, minh = 0.5, colour = G.C.BLUE}
    contents[#contents + 1] = UIBox_button{label = {'Open GitHub Release'}, button = 'powerbalatro_update_release',
        minw = 4, minh = 0.5, colour = G.C.GREEN}
    contents[#contents + 1] = UIBox_button{label = {'Startup checks: ' .. (U.startup_check and 'On' or 'Off')},
        button = 'powerbalatro_toggle_updates', minw = 4, minh = 0.5, colour = G.C.BLUE}
    contents[#contents + 1] = row('Updates are downloaded and installed manually.')
    U.definition = create_UIBox_generic_options{contents = contents, back_func = 'powerbalatro_close_updates'}
    G.FUNCS.overlay_menu{definition = U.definition,
        config = {no_esc = U.from_stats and U.RS and U.RS._return_screen ~= nil or false}}
end

function U.attach(RS)
    if U.attached then return end
    U.attached, U.RS, RS.updater = true, RS, U
    local original = Game.update
    Game.update = function(self, ...)
        local result = original(self, ...)
        local ok, err = pcall(U.tick)
        if not ok then
            U.attempted, U.busy = true, false
            U.status = 'Update check unavailable. Use the release page.'
            if not U.logged_error then print('[PowerBalatro updates] ' .. tostring(err)); U.logged_error = true end
        end
        return result
    end
    G.FUNCS.powerbalatro_updates = function() U.open(true) end
    G.FUNCS.powerbalatro_check_update = function() U.start(true); U.open() end
    G.FUNCS.powerbalatro_update_release = function() love.system.openURL(U.release_url) end
    G.FUNCS.powerbalatro_close_updates = function()
        if U.from_stats and RS.stats() then RS.show_menu() else G.FUNCS.exit_overlay_menu() end
    end
    G.FUNCS.powerbalatro_toggle_updates = function()
        U.startup_check = not U.startup_check
        local ok = love.filesystem.write(settings_file, JSON.encode({startup_check = U.startup_check}))
        if not ok then U.status = 'Could not save this setting; it applies for this session only.' end
        U.open()
    end
end
return U
