# frozen_string_literal: true

require "socket"

# A real HTTP server on localhost for what WebMock cannot show: a connection that ends
# before the body does. It answers each request with the next of `responses`, as raw
# bytes, then with the last one again.
module RawHttpServer
  # 40 bytes of a body announced as 100.
  CUT_SHORT = "HTTP/1.1 200 OK\r\nContent-Length: 100\r\n\r\n#{'x' * 40}".freeze
  WHOLE = "HTTP/1.1 200 OK\r\nContent-Length: 100\r\n\r\n#{'x' * 100}".freeze

  # Yields the server's port and the array its requests are recorded in.
  def with_raw_http_server(*responses)
    server = TCPServer.new("127.0.0.1", 0)
    requests = []
    thread = Thread.new do
      loop do
        socket = server.accept
        requests << socket.gets
        while (line = socket.gets) && line != "\r\n"; end
        socket.write(responses[requests.size - 1] || responses.last)
        socket.close
      end
    end
    yield server.addr[1], requests
  ensure
    thread&.kill
    server&.close
  end
end
