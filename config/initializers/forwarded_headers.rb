# frozen_string_literal: true

# Rack reads the client's address, host and scheme from the RFC 7239 `Forwarded`
# header ahead of X-Forwarded-*. Nothing in front of the app sets or strips
# `Forwarded` — the load balancer appends the client's address to X-Forwarded-For
# only — so a client could write `Forwarded: for=…` and choose the address every
# per-address throttle in Rack::Attack counts. Rails' `remote_ip` reads the same list.
Rack::Request.forwarded_priority = [ :x_forwarded ]
