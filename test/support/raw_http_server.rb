# frozen_string_literal: true

require "openssl"
require "socket"

# A real HTTP server on localhost for what WebMock cannot show: a connection that ends
# before the body does. It answers each request with the next of `responses`, as raw
# bytes, then with the last one again.
module RawHttpServer
  # 40 bytes of a body announced as 100.
  CUT_SHORT = "HTTP/1.1 200 OK\r\nContent-Length: 100\r\n\r\n#{'x' * 40}".freeze
  WHOLE = "HTTP/1.1 200 OK\r\nContent-Length: 100\r\n\r\n#{'x' * 100}".freeze

  # Yields the server's port and the array its requests are recorded in. With `tls`, the
  # connection is cut without a TLS shutdown, and clients trust the certificate meanwhile.
  def with_raw_http_server(*responses, tls: false)
    server = TCPServer.new("127.0.0.1", 0)
    requests = []
    key, certificate = tls ? self_signed : nil
    thread = Thread.new do
      loop do
        raw = server.accept
        socket = tls ? tls_socket(raw, key, certificate) : raw
        requests << socket.gets
        while (line = socket.gets) && line != "\r\n"; end
        socket.write(responses[requests.size - 1] || responses.last)
        socket.flush
        raw.close
      end
    end
    return yield(server.addr[1], requests) unless tls

    trusting(certificate) { yield server.addr[1], requests }
  ensure
    thread&.kill
    server&.close
  end

  private

  def tls_socket(raw, key, certificate)
    context = OpenSSL::SSL::SSLContext.new
    context.key = key
    context.cert = certificate
    OpenSSL::SSL::SSLSocket.new(raw, context).tap(&:accept)
  end

  def self_signed
    key = OpenSSL::PKey::EC.generate("prime256v1")
    certificate = OpenSSL::X509::Certificate.new
    certificate.version = 2
    certificate.serial = 1
    certificate.subject = certificate.issuer = OpenSSL::X509::Name.parse("/CN=127.0.0.1")
    certificate.public_key = key
    certificate.not_before = 1.minute.ago
    certificate.not_after = 1.hour.from_now
    certificate.add_extension(OpenSSL::X509::ExtensionFactory.new.create_extension("subjectAltName", "IP:127.0.0.1"))
    certificate.sign(key, OpenSSL::Digest.new("SHA256"))
    [ key, certificate ]
  end

  def trusting(certificate)
    previous = ENV["SSL_CERT_FILE"]
    Tempfile.create("ca") do |file|
      file.write(certificate.to_pem)
      file.flush
      ENV["SSL_CERT_FILE"] = file.path
      yield
    end
  ensure
    ENV["SSL_CERT_FILE"] = previous
  end
end
