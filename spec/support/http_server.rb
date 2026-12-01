# frozen_string_literal: true

require "socket"
require "uri"

# A local HTTP/1.1 server on a real socket. Each request waits for the next queued answer.
class HttpServer
  Request = Data.define(:connection, :method, :path, :headers)

  def initialize
    @server = TCPServer.new("127.0.0.1", 0)
    @requests = Thread::Queue.new
    @answers = Thread::Queue.new
    @hang_ups = Thread::Queue.new
    @connections = 0
    @threads = []
    @acceptor = Thread.new do
      loop do
        socket = @server.accept
        @connections += 1
        connection = @connections
        @threads << Thread.new { serve(socket, connection) }
      end
    rescue IOError
      nil
    end
  end

  def uri(path = "/v1/0123456789abcdef0123456789abcdef/flags.json")
    URI("http://127.0.0.1:#{@server.addr[1]}#{path}")
  end

  def answer(status, headers = {}, body = "")
    @answers << [status, headers, body]
  end

  def hang
    @answers << :hang
  end

  def cut_off
    @answers << :cut_off
  end

  def announce_body(length, headers = {})
    @answers << [:announce, length, headers]
  end

  # With gzip, the dripped bytes extend a file name in the gzip header, which decodes to nothing.
  def drip_body(length, every:, gzip: false)
    @answers << [:drip, length, every, gzip]
  end

  def answer_without_http
    @answers << :not_http
  end

  def next_request(timeout: 5)
    @requests.pop(timeout:)
  end

  def next_hang_up(timeout: 5)
    @hang_ups.pop(timeout:)
  end

  def close
    @server.close
    @acceptor.join
    @threads.each(&:kill)
  end

  private

  def serve(socket, connection)
    while (line = socket.gets)
      method, path = line.split
      headers = {}
      while (header = socket.gets) && header != "\r\n"
        name, value = header.split(":", 2)
        headers[name.downcase] = value.strip
      end
      @requests << Request.new(connection:, method:, path:, headers:)
      respond(socket, @answers.pop)
    end
  rescue IOError, SystemCallError
    nil
  ensure
    socket.close
  end

  def respond(socket, answer)
    case answer
    in :hang then sleep
    in :not_http then socket.write("SSH-2.0-OpenSSH_9.6\r\n\r\n")
    in :cut_off then socket.write("HTTP/1.1 200 OK\r\nContent-Length: 100\r\n\r\n{") && socket.close
    in [:announce, length, headers]
      lines = headers.map { |name, value| "#{name}: #{value}\r\n" }
      socket.write("HTTP/1.1 200 OK\r\n#{lines.join}Content-Length: #{length}\r\n\r\n")
      socket.read
      @hang_ups << true
    in [:drip, length, every, gzip]
      encoding = gzip ? "Content-Encoding: gzip\r\n" : ""
      socket.write("HTTP/1.1 200 OK\r\n#{encoding}Content-Length: #{length}\r\n\r\n")
      socket.write([0x1f, 0x8b, 8, 0x08, 0, 0, 0, 0, 0, 3].pack("C*")) if gzip
      length.times { sleep(every) && socket.write("x") }
    in [status, headers, body]
      headers = headers.merge("Content-Length" => body.bytesize) unless headers.key?("Transfer-Encoding")
      lines = headers.map { |name, value| "#{name}: #{value}\r\n" }
      socket.write("HTTP/1.1 #{status} Status\r\n#{lines.join}\r\n#{body}")
    end
  end
end
