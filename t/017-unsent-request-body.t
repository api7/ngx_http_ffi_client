use Test::Nginx::Socket -Base;

repeat_each(1);
plan tests => repeat_each() * blocks() * 3;

our $HttpConfig = qq{
    lua_package_path "$ENV{TEST_NGINX_LUA_PACKAGE_PATH};;";
};

# /early answers before reading the body and then stops reading for a while,
# so the client gets a complete response with most of its body still unsent.
our $Config = q{
    location /early {
        content_by_lua_block {
            local b = "early\n"
            ngx.status = 404
            ngx.header["Content-Length"] = #b
            ngx.print(b)
            ngx.flush(true)
            ngx.sleep(0.5)
        }
    }

    location /id {
        content_by_lua_block {
            local b = "id"
            ngx.header["Content-Length"] = #b
            ngx.print(b)
        }
    }
};

no_long_string();
run_tests();

__DATA__

=== TEST 1: request_uri does not pool a connection with the body partly unsent
--- http_config eval: $::HttpConfig
--- config eval
$::Config . q{
    location /t {
        content_by_lua_block {
            local client = require "resty.ngx_http_ffi_client"

            local function call(method, path, body)
                return client.request_uri({
                    host = "127.0.0.1",
                    port = ngx.var.server_port,
                    method = method,
                    path = path,
                    body = body,
                    timeout = 2000,
                    keepalive = { idle_timeout = 60000, pool_size = 2 },
                })
            end

            local first = assert(call("POST", "/early",
                                      string.rep("a", 16 * 1024 * 1024)))
            local second, err = call("GET", "/id")
            if not second then
                ngx.say("second failed: ", err)
                return
            end

            ngx.say(first.status, " ", second.status, " ",
                    tostring(second.reused))
        }
    }
}
--- request
GET /t
--- response_body
404 200 false
--- no_error_log
[error]



=== TEST 2: set_keepalive refuses a connection with the body partly unsent (preread)
--- http_config eval: $::HttpConfig
--- config eval
$::Config . q{
    location /t {
        content_by_lua_block {
            local http = require "resty.ngx_http_ffi_client"
            local port = ngx.var.server_port

            local httpc = http.new()
            httpc:set_timeout(2000)
            assert(httpc:connect({ host = "127.0.0.1", port = port,
                                   pool = "unsent-preread" }))

            local res = assert(httpc:request({
                method = "POST",
                path = "/early",
                body = string.rep("a", 16 * 1024 * 1024),
                preread_body = true,
            }))
            assert(res:read_body() == "early\n")

            local ok, err = httpc:set_keepalive()
            ngx.say(res.status, " ", tostring(ok), " ", err)

            httpc = http.new()
            httpc:set_timeout(2000)
            assert(httpc:connect({ host = "127.0.0.1", port = port,
                                   pool = "unsent-preread" }))
            ngx.say("reused: ", httpc:get_reused_times())

            res = assert(httpc:request({ path = "/id" }))
            ngx.say(res.status, " ", res:read_body())
            httpc:close()
        }
    }
}
--- request
GET /t
--- response_body
404 nil connection not reusable
reused: 0
200 id
--- no_error_log
[error]



=== TEST 3: set_keepalive refuses a connection with the body partly unsent (streaming)
--- http_config eval: $::HttpConfig
--- config eval
$::Config . q{
    location /t {
        content_by_lua_block {
            local http = require "resty.ngx_http_ffi_client"
            local port = ngx.var.server_port

            local httpc = http.new()
            httpc:set_timeout(2000)
            assert(httpc:connect({ host = "127.0.0.1", port = port,
                                   pool = "unsent-stream" }))

            local res = assert(httpc:request({
                method = "POST",
                path = "/early",
                body = string.rep("a", 16 * 1024 * 1024),
            }))
            assert(res:read_body() == "early\n")

            local ok, err = httpc:set_keepalive()
            ngx.say(res.status, " ", tostring(ok), " ", err)

            httpc = http.new()
            httpc:set_timeout(2000)
            assert(httpc:connect({ host = "127.0.0.1", port = port,
                                   pool = "unsent-stream" }))
            ngx.say("reused: ", httpc:get_reused_times())

            res = assert(httpc:request({ path = "/id" }))
            ngx.say(res.status, " ", res:read_body())
            httpc:close()
        }
    }
}
--- request
GET /t
--- response_body
404 nil connection not reusable
reused: 0
200 id
--- no_error_log
[error]



=== TEST 4: a second request is refused on a connection with the body partly unsent
--- http_config eval: $::HttpConfig
--- config eval
$::Config . q{
    location /t {
        content_by_lua_block {
            local http = require "resty.ngx_http_ffi_client"

            local httpc = http.new()
            httpc:set_timeout(2000)
            assert(httpc:connect({ host = "127.0.0.1",
                                   port = ngx.var.server_port }))

            local res = assert(httpc:request({
                method = "POST",
                path = "/early",
                body = string.rep("a", 16 * 1024 * 1024),
            }))
            assert(res:read_body() == "early\n")

            local again, err = httpc:request({ path = "/id" })
            ngx.say(res.status, " ", tostring(again), " ", err)
            httpc:close()
        }
    }
}
--- request
GET /t
--- response_body
404 nil connection is closing
--- no_error_log
[error]
