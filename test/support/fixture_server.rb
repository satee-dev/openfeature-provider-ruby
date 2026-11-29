# frozen_string_literal: true

require "digest"
require "io/wait"
require "socket"

# A stand-in for the flag host: serves one key's file the way the contract in satee-app/docs/flag-file.md says.
class FixtureServer
  SDK_KEY = "satee_server_Fx7Tz3Qm9Kw2Rb5Nc8Hd4Pj6"
  PATH = "/v1/e87ce875c863429f8b36180a6e0c3ab3/flags.json"
  EXAMPLE = File.read(File.join(__dir__, "../fixtures/flags.example.json"))

  Request = Struct.new(:path, :headers, :abandoned)

  def self.etag_of(body) = %("#{Digest::SHA256.hexdigest(body)[0, 16]}")

  def initialize(body = EXAMPLE, port: 0)
    @requests = []
    @server = TCPServer.new("127.0.0.1", port)
    @base_url = "http://127.0.0.1:#{@server.addr[1]}"
    @connections = []
    @lock = Mutex.new
    serve(body)
    @acceptor = Thread.new { loop { accept(@server.accept) } }
  end

  attr_reader :base_url

  def serve(body, etag: self.class.etag_of(body), ignore_if_none_match: false, chunked: false)
    @behavior = {kind: :serve, body:, etag:, ignore_if_none_match:, chunked:}
  end

  def respond_with(status) = @behavior = {kind: :status, status:}

  # Sends the headers at once, then one body byte per interval until the client hangs up.
  def stream_endlessly(status: 200, etag: nil, every: 0.01) = @behavior = {kind: :stream, status:, etag:, every:}

  def respond_slowly(seconds) = @behavior = @behavior.merge(delay: seconds)

  def requests = @lock.synchronize { @requests.dup }

  def close
    @acceptor.kill.join
    @server.close
    @lock.synchronize { @connections.each(&:kill) }
  end

  private

  def accept(socket)
    @lock.synchronize { @connections << Thread.new { handle(socket) } }
  end

  def handle(socket)
    path = socket.gets.to_s.split[1]
    return unless path

    headers = {}
    while (line = socket.gets) && line != "\r\n"
      name, value = line.split(":", 2)
      headers[name.downcase] = value.strip
    end
    request = Request.new(path, headers, false)
    @lock.synchronize { @requests << request }
    behavior = @behavior
    return @lock.synchronize { request.abandoned = true } if behavior[:delay] && hung_up_within?(socket, behavior[:delay])
    return stream(socket, behavior) if behavior[:kind] == :stream

    socket.write(response(path, headers, behavior))
  rescue IOError, SystemCallError
  ensure
    socket.close
  end

  def hung_up_within?(socket, seconds)
    socket.wait_readable(seconds) && socket.read_nonblock(1, exception: false).nil?
  end

  def response(path, headers, behavior)
    return reply(403) unless path.match?(%r{\A/v1/[0-9a-f]{32}/flags\.json\z})
    return reply(404) unless path == PATH
    return reply(behavior[:status]) if behavior[:kind] == :status

    etag = behavior[:etag]
    return reply(304, "ETag" => etag) if !behavior[:ignore_if_none_match] && headers["if-none-match"] == etag
    return reply(200, {"ETag" => etag}, behavior[:body]) unless behavior[:chunked]

    body = behavior[:body].b
    chunks = (0...body.bytesize).step(64 * 1024).map do |offset|
      slice = body.byteslice(offset, 64 * 1024)
      "#{slice.bytesize.to_s(16)}\r\n#{slice}\r\n"
    end
    "HTTP/1.1 200 OK\r\nETag: #{etag}\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n#{chunks.join}0\r\n\r\n"
  end

  def stream(socket, behavior)
    etag = "ETag: #{behavior[:etag]}\r\n" if behavior[:etag]
    socket.write("HTTP/1.1 #{behavior[:status]} X\r\n#{etag}Connection: close\r\n\r\n")
    loop do
      socket.write(" ")
      sleep behavior[:every]
    end
  end

  def reply(status, headers = {}, body = "")
    head = headers.merge("Content-Length" => body.bytesize, "Connection" => "close")
    "HTTP/1.1 #{status} X\r\n#{head.map { |k, v| "#{k}: #{v}\r\n" }.join}\r\n#{body}"
  end
end
