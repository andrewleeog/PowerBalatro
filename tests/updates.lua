package.preload['powerbalatro.updates.json'] = function() return dofile('updates/json.lua') end
local U = dofile('updates/checker.lua')
assert(U.newer('v1.7.0', '1.6.1'))
assert(U.newer('v1.6.10', '1.6.9'))
assert(not U.newer('v1.6.1', '1.6.1'))
assert(not U.newer('v1.5.0', '1.6.1'))
assert(not U.newer('v1.7.0-beta', '1.6.1'))
assert(not U.newer('invalid', '1.6.1'))
print('Version comparison checks passed')
local now, starts, messages, saved = 0, 0, {}, nil
local channel = {pop = function() return table.remove(messages, 1) end, clear = function() messages = {} end}
love = {
    timer = {getTime = function() return now end},
    filesystem = {read = function() return saved end, write = function(_, body) saved = body; return true end},
    thread = {getChannel = function() return channel end, newThread = function()
        return {start = function() starts = starts + 1 end, getError = function() end, isRunning = function() return false end}
    end},
}
package.preload['powerbalatro.updates.network'] = function() return function() end end
G = {STAGES = {MAIN_MENU = 1, RUN = 2}, STAGE = 1, MAIN_MENU_UI = {}, FUNCS = {}, STATES = {BLIND_SELECT = 3}}
local opened = 0
U.open = function() opened = opened + 1 end
U.tick()
assert(starts == 1, 'startup must launch one background check')
U.tick()
assert(starts == 1, 'checking must not repeat every frame')
messages[1] = {status = 200, body = '{"tag_name":"v1.7.0","draft":false,"prerelease":false}'}
U.tick()
assert(U.available == 'v1.7.0' and opened == 1, 'new release must notify at main menu')
U.tick()
assert(opened == 1, 'do not notify twice for the same version')
print('Startup and notification checks passed')
local function response(body, status)
    now = now + 31
    assert(U.start(true))
    messages[1] = {status = status or 200, body = body}
    U.tick()
end
response('{"tag_name":"v1.6.1","draft":false,"prerelease":false}')
assert(not U.available and U.status == 'You are up to date.')
response('{"tag_name":"v99.0.0-beta","draft":false,"prerelease":true}')
assert(not U.available)
response('not JSON')
assert(not U.busy and U.status:find('Cannot check'))
response('{}', 403)
assert(not U.available and not U.busy)
now = now + 31; U.start(); now = now + 26; U.tick()
assert(not U.busy and U.status:find('timed out'))
saved = '{"startup_check":false}'
local disabled = dofile('updates/checker.lua')
local before = starts
disabled.tick()
assert(starts == before and not disabled.startup_check)
print('Offline, malformed, rate-limit, timeout and opt-out checks passed')
-- Exercise the real UI definition and callbacks, not only the scheduler.
U = dofile('updates/checker.lua')
G.UIT = {R = 1, T = 2}
G.C = {UI = {TEXT_LIGHT = {}}, BLUE = {}, GREEN = {}}
function UIBox_button(args) return {button = args.button, label = args.label} end
function create_UIBox_generic_options(args) return args end
G.FUNCS.overlay_menu = function(args) G.OVERLAY_MENU = {definition = args.definition, config = args.config or {}} end
G.FUNCS.exit_overlay_menu = function() G.OVERLAY_MENU = nil end
local game_calls = 0
Game = {update = function() game_calls = game_calls + 1; return 'original result' end}
local RS = {stats = function() return true end, show_menu = function() G.OVERLAY_MENU = 'stats' end}
U.attach(RS)
assert(RS.updater == U)
assert(Game:update() == 'original result' and game_calls == 1)
G.FUNCS.powerbalatro_updates()
assert(G.OVERLAY_MENU.definition.back_func == 'powerbalatro_close_updates')
G.FUNCS.powerbalatro_toggle_updates()
assert(U.startup_check and saved == '{"startup_check":true}')
G.FUNCS.powerbalatro_close_updates()
assert(G.OVERLAY_MENU == 'stats')
U.open(false); G.FUNCS.powerbalatro_close_updates(); assert(G.OVERLAY_MENU == nil)
U.attach(RS); Game:update(); assert(game_calls == 2, 'attach must be idempotent')
RS._return_screen = 'game_over'
G.FUNCS.powerbalatro_updates()
assert(G.OVERLAY_MENU.config.no_esc, 'result-screen Updates must not bypass protected navigation')
G.FUNCS.powerbalatro_toggle_updates()
assert(G.OVERLAY_MENU.config.no_esc, 'overlay rebuild must preserve result protection')
print('UI, settings and game-hook checks passed')
G.OVERLAY_MENU = nil
local run = dofile('updates/checker.lua')
run.attempted, run.available = true, 'v2.0.0'
G.STAGE, G.STATE, G.STATE_COMPLETE = G.STAGES.RUN, 999, true
local notices = 0
function attention_text() notices = notices + 1 end
run.tick(); assert(notices == 0, 'never interrupt an active hand')
G.STATE = G.STATES.BLIND_SELECT; G.OVERLAY_MENU = {}
run.tick(); assert(notices == 0, 'defer while another overlay is open')
G.OVERLAY_MENU = nil; run.tick(); run.tick()
assert(notices == 1, 'notify once at safe blind selection')
run.open(true)
local definition = run.definition
now = now + 31; run.start()
messages[1] = {status = 200, body = '{"tag_name":"v2.0.0","draft":false,"prerelease":false}'}
run.tick(); assert(run.definition ~= definition, 'refresh the open Updates overlay after a result')
G.OVERLAY_MENU = {definition = {other = true}}
local other = G.OVERLAY_MENU
now = now + 31; run.start()
messages[1] = {status = 200, body = '{"tag_name":"v2.1.0","draft":false,"prerelease":false}'}
run.tick(); assert(G.OVERLAY_MENU == other, 'never replace another overlay')
print('Safe in-run notification and asynchronous overlay refresh checks passed')
