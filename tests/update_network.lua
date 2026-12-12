-- Run from repository root: luajit tests/update_network.lua [--live]
local function worker()
    local chunk, err = loadfile('updates/network.lua')
    assert(chunk, 'network worker must exist: ' .. tostring(err))
    local fn = chunk()
    assert(type(fn) == 'function', 'module must return worker function')
    assert(debug.getupvalue(fn, 1) == nil, 'worker must have no upvalues')
    return assert(loadstring(string.dump(fn)))
end
worker()
print('PASS worker survives bytecode serialization without upvalues')
local real_ffi = require('ffi')
local messages
package.preload['love.thread'] = function()
    return {getChannel = function(name)
        assert(name == 'network-test')
        return {push = function(_, value) messages[#messages + 1] = value end}
    end}
end
local function run(ffi_module)
    messages = {}
    package.loaded.ffi = ffi_module
    local ok, err = pcall(worker(), 'network-test')
    package.loaded.ffi = real_ffi
    assert(ok, 'worker escaped exception: ' .. tostring(err))
    assert(#messages == 1, 'worker must push exactly one result')
    return messages[1]
end
package.loaded.ffi = nil
package.preload.ffi = function() error('injected missing ffi') end
local result = run(nil)
package.preload.ffi = nil
assert(type(result.error) == 'string' and result.error:find('injected missing ffi', 1, true))
print('PASS dependency exceptions delivered once through channel')

local options, cleaned, callback
local fake = {}
function fake.curl_easy_init() return real_ffi.cast('void *', 1) end
function fake.curl_easy_setopt(_, option, value)
    options[option] = value
    if option == 20011 then callback = value end
    return 0
end
function fake.curl_easy_perform()
    local data = '{"tag_name":"v1.0"}'
    assert(tonumber(callback(real_ffi.cast('char *', data), 1, #data, nil)) == #data)
    return 0
end
function fake.curl_easy_getinfo(_, _, value) value[0] = 200; return 0 end
function fake.curl_easy_cleanup() cleaned = true end
local proxy = setmetatable({os = 'Linux', load = function() return fake end}, {__index = real_ffi})
options, cleaned = {}, false
result = run(proxy)
assert(result.body == '{"tag_name":"v1.0"}' and result.status == 200, result.error)
assert(cleaned, 'curl handle leaked')
assert(tonumber(options[64]) == 1 and tonumber(options[81]) == 2, 'TLS verification required')
assert(tonumber(options[52]) == 0, 'redirects must be disabled')
assert(tonumber(options[155]) == 15000, 'total timeout must be 15 seconds')
assert(real_ffi.string(options[10002]) == 'https://api.github.com/repos/andrewleeog/PowerBalatro/releases/latest')
print('PASS libcurl success, TLS, fixed URL, deadline, no redirects and cleanup')

local perform = fake.curl_easy_perform
local function curl_error_case(label, action, fragment)
    fake.curl_easy_perform = action
    options, cleaned = {}, false
    local failure = run(proxy)
    assert(type(failure.error) == 'string' and failure.error:find(fragment, 1, true), tostring(failure.error))
    assert(failure.body == nil and failure.status == nil, 'error result must not contain a response')
    assert(cleaned, 'curl handle leaked on ' .. label)
    print('PASS libcurl ' .. label .. ' reports once and cleans up')
end
curl_error_case('Lua exception', function() error('injected network exception') end, 'injected network exception')
function fake.curl_easy_strerror() return 'injected TLS/timeout error' end
curl_error_case('TLS failure', function() return 60 end, 'injected TLS/timeout error')
curl_error_case('timeout', function() return 28 end, 'injected TLS/timeout error')
curl_error_case('oversized response', function()
    local data = string.rep('x', 256 * 1024)
    assert(tonumber(callback(real_ffi.cast('char *', data), 1, #data, nil)) == #data)
    assert(tonumber(callback(real_ffi.cast('char *', 'x'), 1, 1, nil)) == 0)
    return 23
end, 'Response exceeds 256 KiB')
fake.curl_easy_perform = perform
local getinfo = fake.curl_easy_getinfo
fake.curl_easy_getinfo = function(_, _, value) value[0] = 302; return 0 end
options, cleaned = {}, false
result = run(proxy)
assert(result.status == 302 and result.body and cleaned, 'non-200 HTTP responses must retain their status')
fake.curl_easy_getinfo = getinfo
print('PASS libcurl preserves non-200 response for checker policy')
local unavailable = setmetatable({os = 'Linux', load = function() error('missing library') end}, {__index = real_ffi})
result = run(unavailable)
assert(result.error:find('Unable to load libcurl', 1, true))
print('PASS missing libcurl produces one error')

local closed, win_options, win_reads, clock = {}, {}, 0, 0
local win = {}
local function handle(n) return real_ffi.cast('void *', n) end
function win.GetTickCount64() return clock end
function win.GetLastError() return 12002 end
function win.WinHttpOpen() return handle(1) end
function win.WinHttpConnect() return handle(2) end
function win.WinHttpOpenRequest(_, verb, path, _, _, _, flags)
    assert(flags == 0x00800000, 'WinHTTP must use TLS')
    return handle(3)
end
function win.WinHttpSetTimeouts(_, resolve, connect, send, receive)
    assert(resolve > 0 and resolve <= 15000 and receive <= 15000)
    return 1
end
function win.WinHttpSetOption(_, key, value, size)
    win_options[key] = tonumber(real_ffi.cast('uint32_t *', value)[0])
    return 1
end
function win.WinHttpSendRequest() return 1 end
function win.WinHttpReceiveResponse() return 1 end
function win.WinHttpQueryHeaders(_, _, _, buffer) real_ffi.cast('uint32_t *', buffer)[0] = 200; return 1 end
function win.WinHttpQueryDataAvailable(_, available)
    available[0] = win_reads == 0 and 5 or 0
    return 1
end
function win.WinHttpReadData(_, buffer, size, count)
    if win_reads == 0 then
        real_ffi.copy(buffer, 'hello', 5); count[0] = 5
    else count[0] = 0 end
    win_reads = win_reads + 1
    return 1
end
function win.WinHttpCloseHandle(h) closed[#closed + 1] = tonumber(real_ffi.cast('intptr_t', h)); return 1 end
local windows = setmetatable({os = 'Windows', load = function() return win end}, {__index = real_ffi})
result = run(windows)
assert(result.body == 'hello' and result.status == 200, result.error)
assert(table.concat(closed, ',') == '3,2,1', 'WinHTTP handles leaked or cleanup order wrong')
assert(win_options[88] == 0, 'WinHTTP redirects must be disabled')
assert(win_options[31] == nil, 'certificate verification must not be relaxed')
assert(win_options[7] and win_options[7] <= 15000, 'response headers need an explicit total timeout')
print('PASS WinHTTP success, TLS defaults, no redirects, bounded waits and cleanup')

local read = win.WinHttpReadData
function win.WinHttpQueryDataAvailable(_, available)
    available[0] = win_reads == 0 and 5 or 0
    return 1
end
function win.WinHttpReadData(h, buffer, size, count)
    assert(size <= 5, 'must not wait to fill a buffer beyond available data')
    return read(h, buffer, size, count)
end
closed, win_reads = {}, 0
result = run(windows)
assert(result.body == 'hello', result.error)
print('PASS WinHTTP reads only available bytes to recheck the deadline')

local function win_error_case(label, fragment)
    closed, win_reads, clock = {}, 0, 0
    local failure = run(windows)
    assert(type(failure.error) == 'string' and failure.error:find(fragment, 1, true), tostring(failure.error))
    assert(table.concat(closed, ',') == '3,2,1', 'WinHTTP handles leaked on ' .. label)
    print('PASS WinHTTP ' .. label .. ' reports once and cleans up')
end
local send = win.WinHttpSendRequest
win.WinHttpSendRequest = function() return 0 end
win_error_case('native failure', 'Windows error 12002')
win.WinHttpSendRequest = function() error('injected Windows exception') end
win_error_case('Lua exception', 'injected Windows exception')
win.WinHttpSendRequest = function() clock = 15001; return 1 end
win_error_case('total deadline', 'HTTPS request timed out')
win.WinHttpSendRequest = send
local available = win.WinHttpQueryDataAvailable
win.WinHttpQueryDataAvailable = function(_, count) count[0] = 256 * 1024 + 1; return 1 end
win_error_case('oversized response', 'Response exceeds 256 KiB')
win.WinHttpQueryDataAvailable = available
clock = 0

-- Also exercise the macOS library selection without requiring a macOS host.
options, cleaned = {}, false
local loaded_names = {}
local mac = setmetatable({os = 'OSX', load = function(name)
    loaded_names[#loaded_names + 1] = name
    if #loaded_names == 1 then error('test fallback') end
    return fake
end}, {__index = real_ffi})
result = run(mac)
assert(result.status == 200 and cleaned, result.error)
assert(table.concat(loaded_names, ',') == '/usr/lib/libcurl.4.dylib,curl')
print('PASS macOS libcurl fallback')

if arg[1] == '--live' then
    local started = os.time()
    result = run(real_ffi)
    assert(type(result.body) == 'string', result.error)
    assert(result.status == 200, 'GitHub returned HTTP ' .. tostring(result.status) .. ': ' .. result.body)
    local json = dofile('updates/json.lua')
    local release = json.decode(result.body)
    assert(type(release.tag_name) == 'string')
    print(('PASS LIVE GitHub HTTP %d, %d bytes, release %s, %ds'):format(result.status, #result.body, release.tag_name, os.time() - started))
end
