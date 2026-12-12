-- Serialized directly into a LÖVE thread: keep all dependencies inside.
return function(channel_name)
    local channel = require('love.thread').getChannel(channel_name)
    local ok, result = pcall(function()
        local ffi = require('ffi')
        -- libcurl invokes a Lua callback; never enter its perform call from JIT code.
        require('jit').off(true, true)
        local limit = 256 * 1024
        if ffi.os == 'Windows' then
            ffi.cdef[[
                void * __stdcall WinHttpOpen(const uint16_t *, uint32_t, const uint16_t *, const uint16_t *, uint32_t);
                void * __stdcall WinHttpConnect(void *, const uint16_t *, uint16_t, uint32_t);
                void * __stdcall WinHttpOpenRequest(void *, const uint16_t *, const uint16_t *, const uint16_t *, const uint16_t *, const uint16_t **, uint32_t);
                int __stdcall WinHttpSetTimeouts(void *, int, int, int, int);
                int __stdcall WinHttpSetOption(void *, uint32_t, void *, uint32_t);
                int __stdcall WinHttpSendRequest(void *, const uint16_t *, uint32_t, void *, uint32_t, uint32_t, uintptr_t);
                int __stdcall WinHttpReceiveResponse(void *, void *);
                int __stdcall WinHttpQueryHeaders(void *, uint32_t, const uint16_t *, void *, uint32_t *, uint32_t *);
                int __stdcall WinHttpQueryDataAvailable(void *, uint32_t *);
                int __stdcall WinHttpReadData(void *, void *, uint32_t, uint32_t *);
                int __stdcall WinHttpCloseHandle(void *);
                uint64_t __stdcall GetTickCount64(void);
                uint32_t __stdcall GetLastError(void);
            ]]
            local win, kernel = ffi.load('winhttp'), ffi.load('kernel32')
            local handles = {}
            local function wide(text)
                -- Every request string is fixed ASCII, so UTF-16 needs no codec.
                local out = ffi.new('uint16_t[?]', #text + 1)
                for i = 1, #text do out[i - 1] = text:byte(i) end
                return out
            end
            local function check(value, operation)
                if value == nil or value == 0 then
                    error(operation .. ' failed (Windows error ' .. tonumber(kernel.GetLastError()) .. ')')
                end
                return value
            end
            local function own(value, operation)
                check(value, operation)
                handles[#handles + 1] = value
                return value
            end
            local success, response = pcall(function()
                local deadline = tonumber(kernel.GetTickCount64()) + 15000
                local function budget(handle)
                    local left = deadline - tonumber(kernel.GetTickCount64())
                    assert(left > 0, 'HTTPS request timed out')
                    -- SendRequest can encompass DNS, connect, TLS and send; divide
                    -- the remaining budget rather than giving each a full 15s.
                    local slice = math.max(1, math.floor(left / 4))
                    check(win.WinHttpSetTimeouts(handle, slice, slice, slice, slice), 'WinHttpSetTimeouts')
                    local response_timeout = ffi.new('uint32_t[1]', slice)
                    check(win.WinHttpSetOption(handle, 7, response_timeout, 4), 'Bound response headers')
                end
                local session = own(win.WinHttpOpen(wide('PowerBalatro-UpdateChecker/1.0'), 1, nil, nil, 0), 'WinHttpOpen')
                budget(session)
                local connection = own(win.WinHttpConnect(session, wide('api.github.com'), 443, 0), 'WinHttpConnect')
                local request = own(win.WinHttpOpenRequest(connection, wide('GET'),
                    wide('/repos/andrewleeog/PowerBalatro/releases/latest'), nil, nil, nil, 0x00800000), 'WinHttpOpenRequest')
                local disabled = ffi.new('uint32_t[1]', 0)
                check(win.WinHttpSetOption(request, 88, disabled, 4), 'Disable redirects')
                local retries = ffi.new('uint32_t[1]', 1)
                check(win.WinHttpSetOption(request, 5, retries, 4), 'Bound connect attempts')
                -- WinHTTP defaults verify both the certificate chain and hostname;
                -- never set SECURITY_FLAGS to ignore certificate errors.
                budget(request)
                local headers = wide('Accept: application/vnd.github+json\r\n')
                check(win.WinHttpSendRequest(request, headers, 0xFFFFFFFF, nil, 0, 0, 0), 'WinHttpSendRequest')
                budget(request)
                check(win.WinHttpReceiveResponse(request, nil), 'WinHttpReceiveResponse')
                local status, size = ffi.new('uint32_t[1]'), ffi.new('uint32_t[1]', 4)
                check(win.WinHttpQueryHeaders(request, 0x20000013, nil, status, size, nil), 'WinHttpQueryHeaders')
                local buffer, received = ffi.new('char[16384]'), ffi.new('uint32_t[1]')
                local available = ffi.new('uint32_t[1]')
                local parts, total = {}, 0
                while true do
                    budget(request)
                    check(win.WinHttpQueryDataAvailable(request, available), 'WinHttpQueryDataAvailable')
                    if available[0] == 0 then break end
                    assert(tonumber(available[0]) <= limit - total, 'Response exceeds 256 KiB')
                    budget(request)
                    -- Do not wait for an entire 16 KiB buffer to fill: a slow
                    -- peer must yield control so the total deadline is checked.
                    check(win.WinHttpReadData(request, buffer, math.min(16384, tonumber(available[0])), received), 'WinHttpReadData')
                    local bytes = tonumber(received[0])
                    if bytes == 0 then break end
                    assert(bytes <= limit - total, 'Response exceeds 256 KiB')
                    total = total + bytes
                    parts[#parts + 1] = ffi.string(buffer, bytes)
                end
                assert(tonumber(kernel.GetTickCount64()) <= deadline, 'HTTPS request timed out')
                return {body = table.concat(parts), status = tonumber(status[0])}
            end)
            for i = #handles, 1, -1 do win.WinHttpCloseHandle(handles[i]) end
            if not success then error(response) end
            return response
        end
        ffi.cdef[[
            void *curl_easy_init(void);
            int curl_easy_setopt(void *, int, ...);
            int curl_easy_perform(void *);
            int curl_easy_getinfo(void *, int, ...);
            void curl_easy_cleanup(void *);
            const char *curl_easy_strerror(int);
        ]]
        local curl
        local names = ffi.os == 'OSX' and {'/usr/lib/libcurl.4.dylib', 'curl'}
            or {'libcurl.so.4', 'curl'}
        for _, name in ipairs(names) do
            local loaded, lib = pcall(ffi.load, name)
            if loaded then curl = lib; break end
        end
        assert(curl, 'Unable to load libcurl')
        local handle = curl.curl_easy_init()
        assert(handle ~= nil, 'curl_easy_init failed')
        local callback
        local success, response = pcall(function()
            local parts, size, callback_error = {}, 0, nil
            callback = ffi.cast('size_t (*)(char *, size_t, size_t, void *)', function(data, width, count)
                local ok_write, accepted = pcall(function()
                    local bytes = tonumber(width * count)
                    if bytes > limit - size then
                        callback_error = 'Response exceeds 256 KiB'
                        return 0
                    end
                    parts[#parts + 1] = ffi.string(data, bytes)
                    size = size + bytes
                    return bytes
                end)
                if not ok_write then callback_error = tostring(accepted); return 0 end
                return accepted
            end)
            local function option(key, value)
                assert(curl.curl_easy_setopt(handle, key, value) == 0, 'curl option failed: ' .. key)
            end
            local function number(key, value) option(key, ffi.cast('long', value)) end
            option(10002, 'https://api.github.com/repos/andrewleeog/PowerBalatro/releases/latest')
            option(10018, 'PowerBalatro-UpdateChecker/1.0')
            number(64, 1) -- CURLOPT_SSL_VERIFYPEER
            number(81, 2) -- CURLOPT_SSL_VERIFYHOST
            number(52, 0) -- CURLOPT_FOLLOWLOCATION
            number(99, 1) -- CURLOPT_NOSIGNAL (worker thread)
            number(155, 15000) -- CURLOPT_TIMEOUT_MS, includes connect and transfer
            number(156, 10000) -- CURLOPT_CONNECTTIMEOUT_MS
            option(20011, callback)
            local code = curl.curl_easy_perform(handle)
            assert(not callback_error, callback_error)
            if code ~= 0 then error('HTTPS request failed: ' .. ffi.string(curl.curl_easy_strerror(code))) end
            local status = ffi.new('long[1]')
            assert(curl.curl_easy_getinfo(handle, 0x200002, status) == 0, 'Cannot read HTTP status')
            return {body = table.concat(parts), status = tonumber(status[0])}
        end)
        -- The callback must remain alive until libcurl has released the handle.
        curl.curl_easy_cleanup(handle)
        if callback then callback:free() end
        if not success then error(response) end
        return response
    end)
    channel:push(ok and result or {error = tostring(result)})
end
